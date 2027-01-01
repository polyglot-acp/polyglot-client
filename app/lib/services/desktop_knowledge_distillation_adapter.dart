import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../agents/agent_profile.dart';
import '../agents/agent_registry.dart';
import '../infra/hub_protocol.dart';
import '../knowledge/knowledge_distillation_service.dart';
import '../session/polyglot_db.dart';
import '../session/session_controller.dart';
import '../session/session_manager.dart';
import '../session/transcript_models.dart';
import 'acpd_engine_bridge.dart';

/// Desktop production transport implementing [DistillationSessionForkPort]
/// (Path A: native ephemeral `session.branch.fork` reusing a warm Rust
/// `acpd-core` session) and [DistillationFallbackPort] (Path B: ephemeral
/// read-only session over a bounded SQLite cold-read transcript excerpt)
/// (`ADR 0016 Stage 2` + `ADR 0007 §3.4` + `ADR 0015`).
///
/// Architectural invariants:
/// - Lives in `app/lib/services/` so `app/lib/knowledge/` stays free of
///   `polyglot_db.dart` and runtime bridge dependencies (`ADR 0003` / `ADR 0010`).
/// - Cold-read excerpt loading NEVER hydrates cold [SessionController] RAM
///   or mutates `PolyglotDatabase._persistedTracks` (reads a bounded tail page
///   via `loadSessionEntriesPage`, per `ADR 0015`).
/// - Subscribes to [AcpdEngineBridge.rawEvents] BEFORE dispatching prompt RPCs
///   so immediate deltas are never missed, defers completion until the entire
///   coalesced `ops` batch is processed, and guarantees disposal of both Path A
///   branches (`pruneBranch`) and Path B ephemeral sessions
///   (`disconnectSession(evict: true)` + `deleteSession`).
final class DesktopKnowledgeDistillationAdapter
    implements
        DistillationHostTurnPort,
        DistillationSessionForkPort,
        DistillationFallbackPort {
  DesktopKnowledgeDistillationAdapter({
    required this.acpdEngineBridge,
    required this.getSessionManager,
    this.database,
    this.agentRegistry,
    required this.scratchWorkspacePath,
    this.turnTimeout = defaultTurnTimeout,
  });

  /// Shared deadline across RPC setup + single distillation turn, leaving 3 s
  /// headroom inside [DistillationRequest.defaultTimeout] (25 s) so this
  /// adapter's `finally` block always tears down ephemeral Rust resources
  /// before an outer caller timeout fires (`ADR 0007 §3.4`).
  static const Duration defaultTurnTimeout = Duration(seconds: 22);

  /// Maximum reverse-chronological entries read per cold-read lookup so
  /// distillation never deserializes full historical transcripts into RAM.
  static const int _coldReadEntryPageLimit = 80;

  final AcpdEngineBridge acpdEngineBridge;
  final SessionManager? Function() getSessionManager;
  final PolyglotDatabase? database;
  final AgentRegistry? agentRegistry;
  final String scratchWorkspacePath;
  final Duration turnTimeout;

  final Map<String, ({String sessionId, String branchId})> _activeForks =
      <String, ({String sessionId, String branchId})>{};
  final Map<String, Completer<String>> _inFlightForkTurns =
      <String, Completer<String>>{};
  int _ephemeralSeq = 0;

  @override
  Future<bool> supportsHostTurn(String sessionId) async {
    if (!acpdEngineBridge.isAvailable) return false;
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return false;
    final controller = getSessionManager()?.sessionById(trimmed);
    if (controller == null ||
        !controller.isRustEngineBacked ||
        !controller.isConnectedLocally ||
        controller.state.isBusy) {
      return false;
    }
    return _findLatestMainlineAnchorEntryId(trimmed, controller) != null;
  }

  @override
  Future<String> promptHostTurn({
    required String sessionId,
    required String prompt,
    required HostTurnMeta turnMeta,
  }) async {
    if (!acpdEngineBridge.isAvailable) {
      throw StateError('AcpdEngineBridge is unavailable for host turn.');
    }
    final trimmed = sessionId.trim();
    final expectedHostTurnId = turnMeta.hostTurnId?.trim();
    if (trimmed.isEmpty ||
        expectedHostTurnId == null ||
        expectedHostTurnId.isEmpty) {
      throw ArgumentError('sessionId and turnMeta.hostTurnId must be non-empty.');
    }

    final deadline = Stopwatch()..start();
    final completer = Completer<String>();
    unawaited(completer.future.then((_) {}, onError: (_) {}));

    final bufferByEntryId = <String, StringBuffer>{};
    final entryOrder = <String>[];
    var sawOurHostTurn = false;
    var ourTurnActive = false;
    var ourTurnSettled = false;

    void finishIfReady() {
      if (completer.isCompleted) return;
      final joined = entryOrder
          .map((id) => bufferByEntryId[id]?.toString() ?? '')
          .where((s) => s.trim().isNotEmpty)
          .join('\n')
          .trim();
      completer.complete(joined);
    }

    // Subscribe BEFORE dispatching `prompt.send` so immediate deltas are never lost.
    final sub = acpdEngineBridge.rawEvents.listen(
      (env) {
        if (completer.isCompleted) return;
        if (env['type'] != HubMessageType.sessionDelta) return;
        final payload = _asStringMap(env['payload']);
        if (payload == null || payload['sessionId'] != trimmed) return;
        final ops = payload['ops'];
        if (ops is! List) return;

        var shouldFinish = false;
        Object? terminalError;

        for (final rawOp in ops) {
          final op = _asStringMap(rawOp);
          if (op == null) continue;
          switch (op['op']) {
            case 'entry_append':
            case 'entry_update':
              final entry = _asStringMap(op['entry']);
              if (entry == null ||
                  entry['branchId'] != null ||
                  entry['subagentId'] != null) {
                break;
              }
              final entryTurnMeta = _asStringMap(entry['turnMeta']);
              if (entryTurnMeta?['hostTurnId'] != expectedHostTurnId) break;
              sawOurHostTurn = true;
              if (entry['type'] == 'assistant_message') {
                final entryId =
                    (op['entryId'] as String?) ?? (entry['id'] as String?) ?? '';
                if (entryId.isNotEmpty) {
                  final buf = bufferByEntryId.putIfAbsent(entryId, () {
                    entryOrder.add(entryId);
                    return StringBuffer();
                  });
                  final text = entry['text'] as String?;
                  if (text != null) {
                    buf
                      ..clear()
                      ..write(text);
                  }
                }
              }
            case 'text_append':
              final entryId = op['entryId'] as String?;
              final delta = op['delta'] as String?;
              if (entryId != null &&
                  delta != null &&
                  bufferByEntryId.containsKey(entryId)) {
                sawOurHostTurn = true;
                bufferByEntryId[entryId]!.write(delta);
              }
            case 'status_update':
              if (!sawOurHostTurn) break;
              final status = (op['status'] as String?)?.trim();
              switch (status) {
                case 'needsPermission':
                case 'needs_permission':
                case 'awaitingApproval':
                  terminalError ??= StateError(
                    'Host maintenance distillation turn requested interactive permission.',
                  );
                case 'error':
                  ourTurnActive = false;
                  ourTurnSettled = true;
                  terminalError ??= StateError(
                    'Host maintenance distillation turn failed.',
                  );
                case 'idle':
                  ourTurnActive = false;
                  ourTurnSettled = true;
                  final stopReason =
                      (op['lastStopReason'] as String?)?.trim().toLowerCase();
                  if (stopReason == 'cancelled') {
                    terminalError ??= TimeoutException(
                      'Host maintenance distillation turn was cancelled.',
                    );
                  } else {
                    shouldFinish = true;
                  }
              }
          }
        }

        if (terminalError != null) {
          if (!completer.isCompleted) {
            completer.completeError(terminalError);
          }
        } else if (shouldFinish) {
          finishIfReady();
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.completeError(
            StateError('AcpdEngineBridge event stream closed mid-host-turn.'),
          );
        }
      },
    );

    try {
      final ack = await acpdEngineBridge
          .sendPrompt(
            sessionId: trimmed,
            prompt: prompt,
            dispatchMode: 'normal',
            turnMeta: turnMeta,
          )
          .timeout(_remainingBudget(deadline));
      final detail = (ack['detail'] as String?)?.trim().toLowerCase();
      if (detail == 'queued' || detail == 'enqueued') {
        final queuedId =
            (ack['itemId'] as String?)?.trim() ??
            (ack['queuedItemId'] as String?)?.trim();
        if (queuedId != null && queuedId.isNotEmpty) {
          try {
            await acpdEngineBridge
                .controlQueue(
                  sessionId: trimmed,
                  action: 'remove',
                  itemId: queuedId,
                )
                .timeout(const Duration(seconds: 2));
          } catch (_) {
            // Best-effort cleanup so a stale distillation prompt does not linger.
          }
        }
        throw StateError(
          'Host maintenance distillation turn was queued behind an active turn.',
        );
      }
      if (ack['ok'] == false ||
          (detail != null && detail.isNotEmpty && detail != 'accepted')) {
        throw StateError(
          'Host maintenance distillation turn was not accepted (${detail ?? ack['error'] ?? 'unknown'}).',
        );
      }
      if (!ourTurnSettled) {
        ourTurnActive = true;
      }
      return await completer.future.timeout(_remainingBudget(deadline));
    } finally {
      await sub.cancel();
      if (ourTurnActive) {
        // Abort only our own active host turn on timeout or interactive permission wedge.
        acpdEngineBridge.cancelTurn(trimmed);
      }
    }
  }

  @override
  Future<bool> supportsFork(String sessionId) async {
    if (!acpdEngineBridge.isAvailable) return false;
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return false;
    final controller = getSessionManager()?.sessionById(trimmed);
    if (controller == null ||
        !controller.isRustEngineBacked ||
        !controller.isConnectedLocally) {
      return false;
    }
    return _findLatestMainlineAnchorEntryId(trimmed, controller) != null;
  }

  @override
  Future<EphemeralForkHandle?> forkForCuration({
    required String sessionId,
    required String branchPurpose,
  }) async {
    if (!acpdEngineBridge.isAvailable) return null;
    final trimmed = sessionId.trim();
    final controller = getSessionManager()?.sessionById(trimmed);
    if (controller == null ||
        !controller.isRustEngineBacked ||
        !controller.isConnectedLocally) {
      return null;
    }
    final anchorEntryId = _findLatestMainlineAnchorEntryId(trimmed, controller);
    if (anchorEntryId == null) return null;

    final response = await acpdEngineBridge.forkBranch(
      sessionId: trimmed,
      anchorEntryId: anchorEntryId,
      agentProfileId: controller.profile.id,
      title: 'KB Distillation ($branchPurpose)',
      bypassPermissions: false,
      autoLand: false,
      returnPolicy: BranchReturnPolicy.manual,
      mcpServers: const <Map<String, Object?>>[],
    );
    final branchId = _extractBranchId(response);
    if (branchId == null || branchId.isEmpty) return null;

    final forkedKey = '$trimmed::$branchId';
    _activeForks[forkedKey] = (sessionId: trimmed, branchId: branchId);
    return EphemeralForkHandle(forkedSessionId: forkedKey);
  }

  @override
  Future<String> promptFork({
    required EphemeralForkHandle handle,
    required String prompt,
  }) async {
    final active = _activeForks[handle.forkedSessionId];
    if (active == null) {
      throw StateError(
        'Unknown or already-disposed fork handle "${handle.forkedSessionId}".',
      );
    }
    if (!acpdEngineBridge.isAvailable) {
      throw StateError('AcpdEngineBridge is unavailable for fork prompt.');
    }

    final deadline = Stopwatch()..start();
    final completer = Completer<String>();
    // Prevent unhandled zone errors if completeError fires while sendBranchPrompt
    // is still awaiting its RPC acknowledgment.
    unawaited(completer.future.then((_) {}, onError: (_) {}));
    _inFlightForkTurns[handle.forkedSessionId] = completer;

    final bufferByEntryId = <String, StringBuffer>{};
    final entryOrder = <String>[];
    var sawBranchTurnActivity = false;
    var sawFinalizedAssistantEntry = false;

    void finishIfReady() {
      if (completer.isCompleted) return;
      final joined = entryOrder
          .map((id) => bufferByEntryId[id]?.toString() ?? '')
          .where((s) => s.trim().isNotEmpty)
          .join('\n')
          .trim();
      completer.complete(joined);
    }

    // Subscribe BEFORE dispatching `session.branch.send` so immediate deltas
    // emitted by embedded Rust `acpd-core` are never lost.
    final sub = acpdEngineBridge.rawEvents.listen(
      (env) {
        if (completer.isCompleted) return;
        if (env['type'] != HubMessageType.sessionDelta) return;
        final payload = _asStringMap(env['payload']);
        if (payload == null || payload['sessionId'] != active.sessionId) return;
        final ops = payload['ops'];
        if (ops is! List) return;

        var shouldFinish = false;
        Object? terminalError;

        for (final rawOp in ops) {
          final op = _asStringMap(rawOp);
          if (op == null) continue;
          switch (op['op']) {
            case 'entry_append':
            case 'entry_update':
              final entry = _asStringMap(op['entry']);
              if (entry != null &&
                  entry['type'] == 'assistant_message' &&
                  entry['branchId'] == active.branchId) {
                final entryId =
                    (op['entryId'] as String?) ?? (entry['id'] as String?) ?? '';
                if (entryId.isNotEmpty) {
                  sawBranchTurnActivity = true;
                  final buf = bufferByEntryId.putIfAbsent(entryId, () {
                    entryOrder.add(entryId);
                    return StringBuffer();
                  });
                  final text = entry['text'] as String?;
                  if (text != null) {
                    buf
                      ..clear()
                      ..write(text);
                  }
                  if (entry['isStreaming'] == false) {
                    sawFinalizedAssistantEntry = true;
                  }
                }
              }
            case 'text_append':
              final entryId = op['entryId'] as String?;
              final delta = op['delta'] as String?;
              if (entryId != null &&
                  delta != null &&
                  bufferByEntryId.containsKey(entryId)) {
                sawBranchTurnActivity = true;
                bufferByEntryId[entryId]!.write(delta);
              }
            case 'entry_finalize':
              final entryId = op['entryId'] as String?;
              if (entryId != null && bufferByEntryId.containsKey(entryId)) {
                sawBranchTurnActivity = true;
                sawFinalizedAssistantEntry = true;
              }
            case 'side_branches_replace':
              final branches = op['sideBranches'];
              if (branches is! List) break;
              for (final rawBranch in branches) {
                final branch = _asStringMap(rawBranch);
                if (branch == null || branch['branchId'] != active.branchId) {
                  continue;
                }
                final status = SideBranchStatus.fromWire(
                  branch['status'] as String?,
                );
                if (status == SideBranchStatus.detached) {
                  terminalError ??= StateError(
                    'Distillation fork branch ${active.branchId} was detached.',
                  );
                  break;
                }
                final turnStatus = BranchTurnStatus.tryFromWire(
                  branch['turnStatus'] as String?,
                );
                if (turnStatus == BranchTurnStatus.running) {
                  sawBranchTurnActivity = true;
                } else if (turnStatus == BranchTurnStatus.error) {
                  terminalError ??= StateError(
                    'Distillation fork branch ${active.branchId} terminated with error.',
                  );
                } else if ((turnStatus == BranchTurnStatus.idle &&
                        sawBranchTurnActivity) ||
                    (turnStatus == null && sawFinalizedAssistantEntry)) {
                  shouldFinish = true;
                }
              }
          }
        }

        if (terminalError != null) {
          if (!completer.isCompleted) {
            completer.completeError(terminalError);
          }
        } else if (shouldFinish) {
          finishIfReady();
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.completeError(
            StateError('AcpdEngineBridge event stream closed mid-distillation.'),
          );
        }
      },
    );

    try {
      await acpdEngineBridge
          .sendBranchPrompt(
            sessionId: active.sessionId,
            branchId: active.branchId,
            prompt: prompt,
            bypassPermissions: false,
            mcpServers: const <Map<String, Object?>>[],
          )
          .timeout(_remainingBudget(deadline));
      return await completer.future.timeout(_remainingBudget(deadline));
    } finally {
      _inFlightForkTurns.remove(handle.forkedSessionId);
      await sub.cancel();
    }
  }

  @override
  Future<void> cancelFork(EphemeralForkHandle handle) async {
    final inFlight = _inFlightForkTurns.remove(handle.forkedSessionId);
    if (inFlight != null && !inFlight.isCompleted) {
      inFlight.completeError(
        TimeoutException('Distillation fork cancelled: ${handle.forkedSessionId}'),
      );
    }
    final active = _activeForks[handle.forkedSessionId];
    if (active == null || !acpdEngineBridge.isAvailable) return;
    try {
      await acpdEngineBridge.cancelBranch(
        sessionId: active.sessionId,
        branchId: active.branchId,
      );
    } catch (error) {
      debugPrint('cancelFork(${active.branchId}) ignored error: $error');
    }
  }

  @override
  Future<void> disposeFork(EphemeralForkHandle handle) async {
    final inFlight = _inFlightForkTurns.remove(handle.forkedSessionId);
    if (inFlight != null && !inFlight.isCompleted) {
      inFlight.completeError(
        StateError('Distillation fork disposed: ${handle.forkedSessionId}'),
      );
    }
    final active = _activeForks.remove(handle.forkedSessionId);
    if (active == null || !acpdEngineBridge.isAvailable) return;
    try {
      await acpdEngineBridge.pruneBranch(
        sessionId: active.sessionId,
        branchId: active.branchId,
        reason: BranchDisposalReason.pruned,
      );
    } catch (error) {
      debugPrint('disposeFork(${active.branchId}) ignored error: $error');
    }
  }

  /// Cold-reads a bounded mainline transcript excerpt for [sessionId] without
  /// hydrating cold [SessionController] RAM or mutating `_persistedTracks`
  /// (`ADR 0015`).
  Future<String> loadBoundedTranscriptExcerpt(
    String sessionId, {
    required int maxChars,
  }) async {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty || maxChars <= 0) return '';
    final controller = getSessionManager()?.sessionById(trimmed);
    final entries = _readTailEntriesColdSafe(trimmed, controller);
    if (entries.isEmpty) return '';

    final lines = <String>[];
    for (final entry in entries) {
      if (entry.detached || entry.branchId != null || entry.subagentId != null) {
        continue;
      }
      if (entry is UserPromptEntry) {
        final text = entry.text.trim();
        if (text.isNotEmpty) lines.add('[User]: $text');
      } else if (entry is AssistantMessageEntry) {
        final text = entry.text.trim();
        if (text.isNotEmpty) lines.add('[Assistant]: $text');
      }
    }
    if (lines.isEmpty) return '';
    return KnowledgeDistillationService.boundTranscriptExcerpt(
      lines.join('\n\n'),
      maxChars: maxChars,
    );
  }

  @override
  Future<String> distillFromExcerpt({
    required String sessionId,
    required String boundedExcerpt,
    required String prompt,
  }) async {
    if (!acpdEngineBridge.isAvailable) {
      throw StateError(
        'AcpdEngineBridge is unavailable for excerpt distillation.',
      );
    }

    final deadline = Stopwatch()..start();
    final agentId = _resolveFallbackAgentId(sessionId);
    final workspacePath = _ensureScratchWorkspaceDir();
    final ephemeralSessionId =
        'kb-distill-${DateTime.now().microsecondsSinceEpoch}-${_ephemeralSeq++}';
    final completer = Completer<String>();
    // Prevent unhandled zone errors if completeError fires while createSession
    // or sendPrompt is awaiting its RPC acknowledgment.
    unawaited(completer.future.then((_) {}, onError: (_) {}));

    final bufferByEntryId = <String, StringBuffer>{};
    final entryOrder = <String>[];
    var sawTurnActivity = false;
    var attemptedCreate = false;

    void finishIfReady() {
      if (completer.isCompleted) return;
      final joined = entryOrder
          .map((id) => bufferByEntryId[id]?.toString() ?? '')
          .where((s) => s.trim().isNotEmpty)
          .join('\n')
          .trim();
      completer.complete(joined);
    }

    final sub = acpdEngineBridge.rawEvents.listen(
      (env) {
        if (completer.isCompleted) return;
        if (env['type'] != HubMessageType.sessionDelta) return;
        final payload = _asStringMap(env['payload']);
        if (payload == null || payload['sessionId'] != ephemeralSessionId) {
          return;
        }
        final ops = payload['ops'];
        if (ops is! List) return;

        var shouldFinish = false;
        Object? terminalError;

        for (final rawOp in ops) {
          final op = _asStringMap(rawOp);
          if (op == null) continue;
          switch (op['op']) {
            case 'entry_append':
            case 'entry_update':
              final entry = _asStringMap(op['entry']);
              if (entry != null &&
                  entry['type'] == 'assistant_message' &&
                  entry['branchId'] == null &&
                  entry['subagentId'] == null) {
                final entryId =
                    (op['entryId'] as String?) ?? (entry['id'] as String?) ?? '';
                if (entryId.isNotEmpty) {
                  sawTurnActivity = true;
                  final buf = bufferByEntryId.putIfAbsent(entryId, () {
                    entryOrder.add(entryId);
                    return StringBuffer();
                  });
                  final text = entry['text'] as String?;
                  if (text != null) {
                    buf
                      ..clear()
                      ..write(text);
                  }
                }
              }
            case 'text_append':
              final entryId = op['entryId'] as String?;
              final delta = op['delta'] as String?;
              if (entryId != null &&
                  delta != null &&
                  bufferByEntryId.containsKey(entryId)) {
                sawTurnActivity = true;
                bufferByEntryId[entryId]!.write(delta);
              }
            case 'status_update':
              // Match canonical Hub Protocol v1 `status_update.status` wire values.
              final status = (op['status'] as String?)?.trim();
              switch (status) {
                case 'running':
                case 'connecting':
                  sawTurnActivity = true;
                case 'needsPermission':
                case 'needs_permission':
                case 'awaitingApproval':
                  terminalError ??= StateError(
                    'Ephemeral excerpt distillation session requested interactive permission.',
                  );
                case 'error':
                  terminalError ??= StateError(
                    'Ephemeral excerpt distillation session failed.',
                  );
                case 'idle':
                  final stopReason =
                      (op['lastStopReason'] as String?)?.trim().toLowerCase();
                  if (stopReason == 'cancelled') {
                    terminalError ??= TimeoutException(
                      'Ephemeral excerpt distillation session was cancelled.',
                    );
                  } else if (sawTurnActivity) {
                    shouldFinish = true;
                  }
              }
          }
        }

        if (terminalError != null) {
          if (!completer.isCompleted) {
            completer.completeError(terminalError);
          }
        } else if (shouldFinish) {
          finishIfReady();
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.completeError(
            StateError('AcpdEngineBridge event stream closed mid-distillation.'),
          );
        }
      },
    );

    try {
      attemptedCreate = true;
      await acpdEngineBridge
          .createSession(
            sessionId: ephemeralSessionId,
            agentId: agentId,
            workspacePath: workspacePath,
            title: 'KB Distillation (Ephemeral)',
            mcpServers: const <Map<String, Object?>>[],
            bypassPermissions: false,
          )
          .timeout(_remainingBudget(deadline));

      final combinedPrompt =
          '<transcript_excerpt>\n$boundedExcerpt\n</transcript_excerpt>\n\n$prompt';
      await acpdEngineBridge
          .sendPrompt(
            sessionId: ephemeralSessionId,
            prompt: combinedPrompt,
            bypassPermissions: false,
            mcpServers: const <Map<String, Object?>>[],
          )
          .timeout(_remainingBudget(deadline));
      return await completer.future.timeout(_remainingBudget(deadline));
    } finally {
      await sub.cancel();
      if (attemptedCreate) {
        if (!completer.isCompleted) {
          acpdEngineBridge.cancelTurn(ephemeralSessionId);
        }
        await acpdEngineBridge.disconnectSession(
          ephemeralSessionId,
          evict: true,
        );
        await acpdEngineBridge.deleteSession(ephemeralSessionId);
      }
    }
  }

  Duration _remainingBudget(Stopwatch elapsed) {
    final remaining = turnTimeout - elapsed.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException(
        'Distillation turn exceeded ${turnTimeout.inSeconds}s deadline.',
      );
    }
    return remaining;
  }

  String _ensureScratchWorkspaceDir() {
    final trimmed = scratchWorkspacePath.trim();
    if (trimmed.isNotEmpty) {
      try {
        final dir = Directory(trimmed);
        if (!dir.existsSync()) {
          dir.createSync(recursive: true);
        }
        return dir.path;
      } catch (error) {
        debugPrint(
          'Failed to prepare scratch workspace "$trimmed" ($error); falling back to system temp.',
        );
      }
    }
    return Directory.systemTemp.path;
  }

  List<TranscriptEntry> _readTailEntriesColdSafe(
    String sessionId,
    SessionController? controller,
  ) {
    if (controller != null) {
      final st = controller.state;
      if (st.entriesLoaded && st.entries.isNotEmpty) {
        return st.entries;
      }
    }
    final db = database ?? controller?.database;
    if (db != null) {
      // Bounded indexed tail page: never hydrates controller RAM and never
      // mutates `PolyglotDatabase._persistedTracks`.
      return db
          .loadSessionEntriesPage(sessionId, limit: _coldReadEntryPageLimit)
          .entries;
    }
    return controller?.state.entries ?? const <TranscriptEntry>[];
  }

  String? _findLatestMainlineAnchorEntryId(
    String sessionId,
    SessionController controller,
  ) {
    final entries = _readTailEntriesColdSafe(sessionId, controller);
    for (var i = entries.length - 1; i >= 0; i--) {
      final entry = entries[i];
      if (!entry.detached &&
          entry.branchId == null &&
          entry.subagentId == null &&
          entry.id.isNotEmpty) {
        return entry.id;
      }
    }
    return null;
  }

  String _resolveFallbackAgentId(String sessionId) {
    final controller = getSessionManager()?.sessionById(sessionId.trim());
    if (controller != null && controller.profile.id.trim().isNotEmpty) {
      return controller.profile.id.trim();
    }
    final reg = agentRegistry;
    if (reg != null) {
      final preferred = reg.settingsService.settings.defaultAgentId.trim();
      if (preferred.isNotEmpty && reg.adapterById(preferred) != null) {
        return preferred;
      }
      if (reg.adapters.isNotEmpty) {
        return reg.adapters.first.id;
      }
    }
    return AgentPresets.agy().id;
  }

  static String? _extractBranchId(Map<String, Object?> response) {
    final rawBranch = _asStringMap(response['branch']);
    final fromBranch = rawBranch?['branchId'];
    if (fromBranch is String && fromBranch.trim().isNotEmpty) {
      return fromBranch.trim();
    }
    final rawBranches = response['branches'];
    if (rawBranches is List && rawBranches.isNotEmpty) {
      final first = _asStringMap(rawBranches.first);
      final fromFirst = first?['branchId'];
      if (fromFirst is String && fromFirst.trim().isNotEmpty) {
        return fromFirst.trim();
      }
    }
    return null;
  }

  static Map<String, Object?>? _asStringMap(Object? raw) {
    if (raw is! Map) return null;
    return raw.map((k, v) => MapEntry(k.toString(), v));
  }
}
