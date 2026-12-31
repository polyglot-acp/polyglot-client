import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/services/acpd_engine_bridge.dart';

/// Lazy golden-fixture wire schema cache used by [FakeAcpdEngineBridge] to
/// assert emitted envelopes and `session.delta` op shapes stay aligned with
/// `test/fixtures/hub_protocol_v1_golden.json` and `HubMessageType` /
/// `HubSessionMapper`.
final class _WireParityRegistry {
  _WireParityRegistry._({
    required this.knownTypes,
    required this.knownDeltaOps,
    required this.goldenRequiredDeltaOpKeys,
  });

  static _WireParityRegistry? _instance;

  static _WireParityRegistry get instance =>
      _instance ??= _WireParityRegistry._load();

  final Set<String> knownTypes;
  final Set<String> knownDeltaOps;
  final Map<String, Set<String>> goldenRequiredDeltaOpKeys;

  static const Set<String> _baseEnvelopeTypes = <String>{
    HubMessageType.ack,
    HubMessageType.error,
    HubMessageType.nodeRegister,
    HubMessageType.nodeHeartbeat,
    HubMessageType.nodeInventory,
    HubMessageType.nodePresence,
    HubMessageType.nodeSessionsList,
    HubMessageType.nodeSkillsList,
    HubMessageType.nodeFileRead,
    HubMessageType.nodeFileWrite,
    HubMessageType.nodeFileTransferInit,
    HubMessageType.nodeFileTransferChunk,
    HubMessageType.nodeFileTransferCommit,
    HubMessageType.nodeFileTransferAbort,
    HubMessageType.nodeMcpCall,
    HubMessageType.sessionCreate,
    HubMessageType.sessionUpdate,
    HubMessageType.sessionConfigSet,
    HubMessageType.sessionSwitchProvider,
    HubMessageType.sessionCompact,
    HubMessageType.sessionMainlineReset,
    HubMessageType.sessionMainlineResetResult,
    HubMessageType.sessionMainlineUndoReset,
    HubMessageType.sessionBranchDispose,
    HubMessageType.sessionBranchDisposed,
    HubMessageType.sessionBranchBroadcast,
    HubMessageType.sessionBranchBroadcastResult,
    HubMessageType.sessionBranchFork,
    HubMessageType.sessionBranchLand,
    HubMessageType.sessionBranchLandResult,
    HubMessageType.sessionBranchLandBatch,
    HubMessageType.sessionBranchLandBatchResult,
    HubMessageType.sessionBranchCancel,
    HubMessageType.sessionBranchPrune,
    HubMessageType.sessionBranchPeek,
    HubMessageType.sessionBranchPeekResult,
    HubMessageType.sessionBranchSend,
    HubMessageType.sessionBranchUpdate,
    HubMessageType.sessionBranchRestore,
    HubMessageType.sessionShell,
    HubMessageType.shellHighlight,
    HubMessageType.shellComplete,
    HubMessageType.sessionSubscribe,
    HubMessageType.sessionUnsubscribe,
    HubMessageType.sessionEntriesPage,
    HubMessageType.sessionSnapshot,
    HubMessageType.sessionDelta,
    HubMessageType.promptSend,
    HubMessageType.promptCancel,
    HubMessageType.promptQueueControl,
    HubMessageType.sessionBackgroundTaskCancel,
    HubMessageType.approvalRequested,
    HubMessageType.approvalDecide,
    HubMessageType.approvalResolved,
    HubMessageType.sendToSession,
    HubMessageType.sendToSessionResult,
    HubMessageType.orchestrationChildCompleted,
    HubMessageType.orchestrationWakeupControl,
    HubMessageType.hostHookInvoke,
    HubMessageType.hostHookResult,
    'providers.upsert',
    'providers.remove',
    'provider.probe',
    'provider.auth',
    'provider.auth.cancel',
    'provider.logout',
    'provider.query',
    'session.hydrate',
    'session.disconnect',
    'session.evicted',
    'engine.lagged',
    'session.delete',
    'session.entry.append',
    'session.goal.control',
  };

  static const Set<String> _baseDeltaOps = <String>{
    'entry_append',
    'entry_update',
    'text_append',
    'entry_finalize',
    'tool_call_patch',
    'goal_update',
    'usage_update',
    'config_options_replace',
    'commands_replace',
    'title_update',
    'status_update',
    'queue_replace',
    'affinities_replace',
    'steer_state_update',
    'background_tasks_replace',
    'mainline_reset',
    'mainline_undo_reset',
    'side_branches_replace',
    'branch_handles_replace',
  };

  static const Map<String, Set<String>> _requiredDeltaKeys =
      <String, Set<String>>{
        'entry_append': <String>{'op', 'entry'},
        'entry_update': <String>{'op', 'entryId', 'entry'},
        'text_append': <String>{'op', 'entryId', 'delta'},
        'entry_finalize': <String>{'op', 'entryId'},
        'tool_call_patch': <String>{'op', 'entryId'},
        'goal_update': <String>{'op', 'goal'},
        'usage_update': <String>{'op', 'usage'},
        'config_options_replace': <String>{'op', 'configOptions'},
        'commands_replace': <String>{'op', 'availableCommands'},
        'title_update': <String>{'op', 'title'},
        'status_update': <String>{'op'},
        'queue_replace': <String>{'op', 'queuedPrompts'},
      };

  factory _WireParityRegistry._load() {
    final types = Set<String>.of(_baseEnvelopeTypes);
    final ops = Set<String>.of(_baseDeltaOps);
    final opKeys = <String, Set<String>>{
      for (final entry in _requiredDeltaKeys.entries)
        entry.key: Set<String>.of(entry.value),
    };
    final candidates = <String>[
      p.join('test', 'fixtures', 'hub_protocol_v1_golden.json'),
      p.join('app', 'test', 'fixtures', 'hub_protocol_v1_golden.json'),
    ];
    for (final candidate in candidates) {
      final file = File(candidate);
      if (!file.existsSync()) continue;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) break;
      final cases = decoded['cases'];
      if (cases is! Map) break;
      for (final rawCase in cases.values) {
        if (rawCase is! Map) continue;
        final type = rawCase['type'];
        if (type is String && type.isNotEmpty) {
          types.add(type);
        }
        if (type == HubMessageType.sessionDelta) {
          final payload = rawCase['payload'];
          if (payload is Map && payload['ops'] is List) {
            for (final rawOp in payload['ops']! as List<Object?>) {
              if (rawOp is Map && rawOp['op'] is String) {
                ops.add(rawOp['op']! as String);
              }
            }
          }
        }
      }
      break;
    }
    return _WireParityRegistry._(
      knownTypes: types,
      knownDeltaOps: ops,
      goldenRequiredDeltaOpKeys: opKeys,
    );
  }

  void validateEnvelope(Map<String, Object?> raw) {
    final env = HubEnvelope.fromJson(raw);
    if (env.version != kHubProtocolVersion) {
      throw StateError(
        'Wire parity violation: expected version $kHubProtocolVersion, '
        'got ${env.version} for type "${env.type}".',
      );
    }
    if (env.id.isEmpty) {
      throw StateError(
        'Wire parity violation: envelope "${env.type}" missing non-empty id.',
      );
    }
    if (!knownTypes.contains(env.type)) {
      throw StateError(
        'Wire parity violation: unknown Hub Protocol v1 envelope type '
        '"${env.type}".',
      );
    }
    if (env.type == HubMessageType.sessionDelta) {
      final sessionId = env.payload['sessionId'];
      final seq = env.payload['seq'];
      final rawOps = env.payload['ops'];
      if (sessionId is! String || sessionId.isEmpty) {
        throw StateError(
          'Wire parity violation: session.delta missing non-empty sessionId.',
        );
      }
      if (seq is! num) {
        throw StateError(
          'Wire parity violation: session.delta missing numeric seq.',
        );
      }
      if (rawOps is! List) {
        throw StateError(
          'Wire parity violation: session.delta missing ops list.',
        );
      }
      for (final rawOp in rawOps) {
        if (rawOp is! Map) {
          throw StateError(
            'Wire parity violation: session.delta op must be a JSON object.',
          );
        }
        final opName = rawOp['op'];
        if (opName is! String || !knownDeltaOps.contains(opName)) {
          throw StateError(
            'Wire parity violation: unknown session.delta op "$opName".',
          );
        }
        final requiredKeys = goldenRequiredDeltaOpKeys[opName];
        if (requiredKeys != null) {
          for (final key in requiredKeys) {
            if (!rawOp.containsKey(key)) {
              throw StateError(
                'Wire parity violation: session.delta op "$opName" missing '
                'required key "$key".',
              );
            }
          }
        }
      }
    } else if (env.type == HubMessageType.sessionSnapshot) {
      if (env.payload['sessionId'] is! String ||
          env.payload['header'] is! Map ||
          env.payload['entries'] is! List) {
        throw StateError(
          'Wire parity violation: session.snapshot missing sessionId/header/entries.',
        );
      }
    }
  }
}

/// In-memory session record maintained by [FakeAcpdEngineBridge].
final class FakeRustSession {
  FakeRustSession({
    required this.id,
    required this.agentId,
    required this.workspacePath,
    this.title = 'Session',
    List<Map<String, Object?>>? entries,
    List<Map<String, Object?>>? configOptions,
    List<Map<String, Object?>>? availableCommands,
    List<Map<String, Object?>>? queuedPrompts,
    this.seq = 0,
  }) : entries = entries ?? <Map<String, Object?>>[],
       configOptions = configOptions ?? <Map<String, Object?>>[],
       availableCommands = availableCommands ?? <Map<String, Object?>>[],
       queuedPrompts = queuedPrompts ?? <Map<String, Object?>>[];

  final String id;
  String agentId;
  String workspacePath;
  String title;
  bool pinned = false;
  bool bypassPermissions = false;
  String status = 'idle';
  String activityState = 'idle';
  int seq;
  String? acpSessionId;
  bool isColdRestored = false;
  bool isQueuePaused = false;
  String? queuePauseReason;
  final List<String> participatingAgentIds = <String>[];
  final Map<String, Map<String, Object?>> providerAffinities =
      <String, Map<String, Object?>>{};
  final List<Map<String, Object?>> entries;
  final List<Map<String, Object?>> configOptions;
  final List<Map<String, Object?>> availableCommands;
  final List<Map<String, Object?>> queuedPrompts;
  Map<String, Object?>? activeGoal;
}

/// Deterministic in-memory Hub Protocol v1 engine backing [AcpdEngineBridge.custom]
/// for unit and widget tests without requiring the native `acpd_ffi` library.
final class FakeAcpdEngineBridge {
  FakeAcpdEngineBridge({
    this.onPrompt,
    this.onPromptCancel,
    this.onConfigSet,
    this.onProbe,
    this.onAuth,
    this.onLogout,
    this.onQuery,
    this.onGoalControl,
    this.onSwitchProvider,
    this.onCompact,
    this.autoEchoPrompt = true,
    this.validateWireParity = true,
  }) {
    bridge = AcpdEngineBridge.custom(
      events: _events.stream,
      sendEnvelope: _handleEnvelope,
    );
  }

  /// Optional custom handler invoked on `prompt.send` (when `dispatchMode != 'enqueue'`).
  /// Return a [Future] that completes once the simulated turn settles (or throws
  /// to emit an engine `error`).
  final Future<void> Function(
    FakeAcpdEngineBridge engine,
    FakeRustSession session,
    Map<String, Object?> payload,
    String corrId,
  )?
  onPrompt;

  final void Function(FakeAcpdEngineBridge engine, FakeRustSession session)?
  onPromptCancel;

  final Future<Map<String, Object?>?> Function(
    FakeAcpdEngineBridge engine,
    FakeRustSession session,
    String configId,
    String value,
  )?
  onConfigSet;

  final Future<Map<String, Object?>> Function(Map<String, Object?> payload)?
  onProbe;
  final Future<Map<String, Object?>> Function(Map<String, Object?> payload)?
  onAuth;
  final Future<Map<String, Object?>> Function(Map<String, Object?> payload)?
  onLogout;
  final Future<Map<String, Object?>> Function(Map<String, Object?> payload)?
  onQuery;
  final Future<void> Function(
    FakeAcpdEngineBridge engine,
    FakeRustSession session,
    Map<String, Object?> payload,
  )?
  onGoalControl;
  final Future<void> Function(
    FakeAcpdEngineBridge engine,
    FakeRustSession session,
    Map<String, Object?> payload,
  )?
  onSwitchProvider;
  final Future<void> Function(
    FakeAcpdEngineBridge engine,
    FakeRustSession session,
    Map<String, Object?> payload,
  )?
  onCompact;

  final bool autoEchoPrompt;
  final bool validateWireParity;

  final StreamController<Map<String, Object?>> _events =
      StreamController<Map<String, Object?>>.broadcast();
  late final AcpdEngineBridge bridge;

  final List<Map<String, Object?>> sentEnvelopes = <Map<String, Object?>>[];
  final Map<String, FakeRustSession> sessions = <String, FakeRustSession>{};
  final Set<String> createdSessionIds = <String>{};
  final Set<String> hydratedSessionIds = <String>{};
  final Set<String> disconnectedSessionIds = <String>{};
  final Set<String> evictedSessionIds = <String>{};
  final Set<String> deletedSessionIds = <String>{};
  final Map<String, Completer<Map<String, Object?>>> _pendingApprovals =
      <String, Completer<Map<String, Object?>>>{};
  final Map<String, Map<String, Object?>> _pendingApprovalPayloads =
      <String, Map<String, Object?>>{};
  final Set<String> _idempotencyIds = <String>{};
  int _entryCounter = 0;
  int _approvalCounter = 0;
  int _queueCounter = 0;
  bool _disposed = false;

  void emit(Map<String, Object?> envelope) {
    if (_disposed || _events.isClosed) return;
    if (validateWireParity) {
      _WireParityRegistry.instance.validateEnvelope(envelope);
    }
    _events.add(envelope);
  }

  void emitAck(String corrId, [Map<String, Object?> payload = const {}]) {
    emit(<String, Object?>{
      'version': kHubProtocolVersion,
      'id': generateHubMessageId(),
      'type': HubMessageType.ack,
      'correlationId': corrId,
      'payload': <String, Object?>{'ok': true, ...payload},
    });
  }

  void emitError(String corrId, String code, String message) {
    emit(<String, Object?>{
      'version': kHubProtocolVersion,
      'id': generateHubMessageId(),
      'type': HubMessageType.error,
      'correlationId': corrId,
      'payload': <String, Object?>{'code': code, 'message': message},
    });
  }

  int emitDelta(String sessionId, List<Map<String, Object?>> ops) {
    final sess = sessions[sessionId];
    final nextSeq = sess != null ? ++sess.seq : 1;
    emit(<String, Object?>{
      'version': kHubProtocolVersion,
      'id': generateHubMessageId(),
      'type': HubMessageType.sessionDelta,
      'payload': <String, Object?>{
        'sessionId': sessionId,
        'seq': nextSeq,
        'coalesceWindowMs': 16,
        'ops': ops,
      },
    });
    return nextSeq;
  }

  void emitSnapshot(String sessionId, {String? correlationId}) {
    final sess = sessions[sessionId];
    if (sess == null) return;
    emit(<String, Object?>{
      'version': kHubProtocolVersion,
      'id': generateHubMessageId(),
      'type': HubMessageType.sessionSnapshot,
      'correlationId': ?correlationId,
      'payload': <String, Object?>{
        'sessionId': sess.id,
        'seq': sess.seq,
        'header': <String, Object?>{
          'id': sess.id,
          'agentId': sess.agentId,
          'workspacePath': sess.workspacePath,
          'title': sess.title,
          'pinned': sess.pinned,
          'status': sess.status,
          'activityState': sess.activityState,
          'isColdRestored': sess.isColdRestored,
          if (sess.participatingAgentIds.isNotEmpty)
            'participatingAgentIds': List<String>.of(sess.participatingAgentIds),
          'bypassPermissions': sess.bypassPermissions,
          'queuedPromptCount': sess.queuedPrompts.length,
        },
        if (sess.acpSessionId != null) 'acpSessionId': sess.acpSessionId,
        if (sess.providerAffinities.isNotEmpty)
          'providerAffinities': Map<String, Object?>.of(
            sess.providerAffinities,
          ),
        'entries': List<Map<String, Object?>>.of(sess.entries),
        'configOptions': List<Map<String, Object?>>.of(sess.configOptions),
        'availableCommands': List<Map<String, Object?>>.of(
          sess.availableCommands,
        ),
        'queuedPrompts': List<Map<String, Object?>>.of(sess.queuedPrompts),
        'isQueuePaused': sess.isQueuePaused,
        if (sess.queuePauseReason != null)
          'queuePauseReason': sess.queuePauseReason,
        if (sess.activeGoal != null) 'goal': sess.activeGoal,
        'pendingApprovals': _pendingApprovalPayloads.values
            .where((p) => p['sessionId'] == sess.id)
            .map((p) => Map<String, Object?>.of(p))
            .toList(growable: false),
      },
    });
  }

  /// Emits an `approval.requested` event and returns a [Future] resolving with
  /// the outcome map passed to `approval.decide`.
  Future<Map<String, Object?>> requestApproval({
    required String sessionId,
    required String kind,
    Map<String, Object?>? permission,
    Map<String, Object?>? question,
  }) {
    final aid = 'fake-apr-${++_approvalCounter}';
    final completer = Completer<Map<String, Object?>>();
    _pendingApprovals[aid] = completer;
    final payload = <String, Object?>{
      'approvalId': aid,
      'sessionId': sessionId,
      'kind': kind,
      'receivedAt': DateTime.now().toUtc().toIso8601String(),
      'permission': ?permission,
      'question': ?question,
    };
    _pendingApprovalPayloads[aid] = payload;
    emit(<String, Object?>{
      'version': kHubProtocolVersion,
      'id': generateHubMessageId(),
      'type': HubMessageType.approvalRequested,
      'payload': payload,
    });
    return completer.future;
  }

  void _emitQueueReplace(FakeRustSession sess) {
    emitDelta(sess.id, <Map<String, Object?>>[
      <String, Object?>{
        'op': 'queue_replace',
        'queuedPrompts': List<Map<String, Object?>>.of(sess.queuedPrompts),
        'isPaused': sess.isQueuePaused,
        if (sess.queuePauseReason != null)
          'pauseReason': sess.queuePauseReason,
      },
    ]);
  }

  void completeTurn(
    FakeRustSession sess, {
    required String assistantText,
    String stopReason = 'end_turn',
  }) {
    final entryId = '${sess.id}-a-${++_entryCounter}';
    final entry = <String, Object?>{
      'id': entryId,
      'type': 'assistant_message',
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'text': assistantText,
      'isStreaming': false,
      'agentId': sess.agentId,
    };
    sess.entries.add(entry);
    sess.status = 'idle';
    sess.activityState = 'done';
    emitDelta(sess.id, <Map<String, Object?>>[
      <String, Object?>{'op': 'entry_append', 'entry': entry},
      <String, Object?>{
        'op': 'status_update',
        'status': 'idle',
        'activityState': 'done',
        'lastStopReason': stopReason,
      },
    ]);
    if (stopReason == 'end_turn' &&
        !sess.isQueuePaused &&
        sess.queuedPrompts.isNotEmpty) {
      final next = sess.queuedPrompts.removeAt(0);
      _emitQueueReplace(sess);
      scheduleMicrotask(() {
        _runPrompt(sess, <String, Object?>{
          'sessionId': sess.id,
          'prompt': next['text'] ?? '',
          'dispatchMode': 'normal',
        }, generateHubMessageId());
      });
    }
  }

  bool _handleEnvelope(Map<String, Object?> env) {
    if (_disposed) return false;
    sentEnvelopes.add(env);
    final type = env['type'] as String? ?? '';
    final corrId = (env['correlationId'] as String?) ?? (env['id'] as String?) ?? '';
    final rawPayload = env['payload'];
    final payload = rawPayload is Map
        ? rawPayload.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};

    scheduleMicrotask(() => _dispatch(type, corrId, payload));
    return true;
  }

  Future<void> _dispatch(
    String type,
    String corrId,
    Map<String, Object?> payload,
  ) async {
    if (_disposed) return;
    switch (type) {
      case 'providers.upsert':
      case 'providers.remove':
        emitAck(corrId, const {'detail': 'ok'});
      case 'session.create':
        final sid = payload['sessionId'] as String? ?? 'sess-fake';
        final sess = FakeRustSession(
          id: sid,
          agentId: payload['agentId'] as String? ?? 'agy',
          workspacePath: payload['workspacePath'] as String? ?? '',
          title: payload['title'] as String? ?? 'New Session',
          configOptions: _castMapList(payload['configOptions']),
          availableCommands: _castMapList(payload['availableCommands']),
        )..bypassPermissions = payload['bypassPermissions'] == true;
        sess.participatingAgentIds.add(sess.agentId);
        sessions[sid] = sess;
        createdSessionIds.add(sid);
        disconnectedSessionIds.remove(sid);
        emitAck(corrId, {'detail': 'session_created', 'sessionId': sid});
      case 'session.hydrate':
        final sid = payload['sessionId'] as String? ?? 'sess-fake';
        final sess = FakeRustSession(
          id: sid,
          agentId: payload['agentId'] as String? ?? 'agy',
          workspacePath: payload['workspacePath'] as String? ?? '',
          title: payload['title'] as String? ?? 'Session',
          entries: _castMapList(payload['entries']),
          configOptions: _castMapList(payload['configOptions']),
          availableCommands: _castMapList(payload['availableCommands']),
          seq: (payload['initialSeq'] as num?)?.toInt() ?? 0,
        )..bypassPermissions = payload['bypassPermissions'] == true;
        final rawAff = payload['providerAffinities'];
        if (rawAff is Map) {
          for (final e in rawAff.entries) {
            if (e.value is Map) {
              sess.providerAffinities[e.key.toString()] = (e.value as Map).map(
                (k, v) => MapEntry(k.toString(), v),
              );
            }
          }
          sess.acpSessionId =
              sess.providerAffinities[sess.agentId]?['acpSessionId'] as String?;
        }
        final rawParticipants = payload['participatingAgentIds'];
        if (rawParticipants is List) {
          sess.participatingAgentIds.addAll(
            rawParticipants.whereType<String>(),
          );
        }
        if (!sess.participatingAgentIds.contains(sess.agentId)) {
          sess.participatingAgentIds.add(sess.agentId);
        }
        sessions[sid] = sess;
        hydratedSessionIds.add(sid);
        disconnectedSessionIds.remove(sid);
        emitAck(corrId, {'detail': 'session_hydrated', 'sessionId': sid});
      case 'session.subscribe':
        final sid = payload['sessionId'] as String? ?? '';
        if (!sessions.containsKey(sid)) {
          emitError(corrId, 'session_not_found', 'Session not found: $sid');
          return;
        }
        emitSnapshot(sid, correlationId: corrId);
      case 'session.unsubscribe':
        emitAck(corrId, const {'detail': 'unsubscribed'});
      case 'session.disconnect':
        final sid = payload['sessionId'] as String? ?? '';
        disconnectedSessionIds.add(sid);
        if (payload['evict'] == true) {
          evictedSessionIds.add(sid);
          sessions.remove(sid);
        }
        emitAck(corrId, {'detail': 'disconnected', 'sessionId': sid});
      case 'session.delete':
        final sid = payload['sessionId'] as String? ?? '';
        deletedSessionIds.add(sid);
        sessions.remove(sid);
        emitAck(corrId, {'detail': 'deleted', 'sessionId': sid});
      case 'session.update':
        final sid = payload['sessionId'] as String? ?? '';
        final sess = sessions[sid];
        if (sess != null) {
          if (payload['title'] is String) sess.title = payload['title']! as String;
          if (payload['pinned'] is bool) sess.pinned = payload['pinned']! as bool;
          if (payload['workspacePath'] is String) {
            sess.workspacePath = payload['workspacePath']! as String;
          }
        }
        emitAck(corrId, const {'detail': 'updated'});
      case 'session.entry.append':
        final sid = payload['sessionId'] as String? ?? '';
        final sess = sessions[sid];
        final rawEntry = payload['entry'];
        if (sess != null && rawEntry is Map) {
          final entry = rawEntry.map((k, v) => MapEntry(k.toString(), v));
          final entryId = entry['id'] as String? ?? '';
          final idx = sess.entries.indexWhere((e) => e['id'] == entryId);
          if (idx >= 0 && payload['upsert'] == true) {
            sess.entries[idx] = entry;
            emitDelta(sid, [
              {'op': 'entry_update', 'entryId': entryId, 'entry': entry},
            ]);
          } else {
            sess.entries.add(entry);
            emitDelta(sid, [
              {'op': 'entry_append', 'entry': entry},
            ]);
          }
        }
        emitAck(corrId, const {'detail': 'entry_appended'});
      case 'session.config.set':
        final sid = payload['sessionId'] as String? ?? '';
        final configId = payload['configId'] as String? ?? '';
        final value = payload['value'] as String? ?? '';
        final sess = sessions[sid];
        if (sess == null) {
          emitError(corrId, 'session_not_found', 'Session not found: $sid');
          return;
        }
        if (onConfigSet != null) {
          final extra = await onConfigSet!(this, sess, configId, value);
          emitAck(corrId, {'detail': 'config_updated', ...?extra});
          return;
        }
        if (configId == 'mode' && value == 'bypass-permissions') {
          sess.bypassPermissions = true;
        } else {
          if (configId == 'mode') sess.bypassPermissions = false;
          for (var i = 0; i < sess.configOptions.length; i++) {
            if (sess.configOptions[i]['id'] == configId) {
              sess.configOptions[i] = {
                ...sess.configOptions[i],
                'currentValue': value,
              };
            }
          }
          emitDelta(sid, [
            {
              'op': 'config_options_replace',
              'configOptions': List<Map<String, Object?>>.of(sess.configOptions),
            },
          ]);
        }
        emitAck(corrId, const {'detail': 'config_updated'});
      case 'session.switch_provider':
        final sid = payload['sessionId'] as String? ?? '';
        final sess = sessions[sid];
        if (sess != null) {
          final fromId = sess.agentId;
          final toId = payload['targetAgentId'] as String? ?? fromId;
          final toName = payload['targetAgentName'] as String? ?? toId;
          sess.agentId = toId;
          final targetAff = sess.providerAffinities[toId];
          sess.acpSessionId = targetAff?['acpSessionId'] as String?;
          sess.isColdRestored = targetAff != null;
          if (onSwitchProvider != null) {
            await onSwitchProvider!(this, sess, payload);
          } else {
            final last = sess.entries.isNotEmpty ? sess.entries.last : null;
            if (last != null &&
                last['type'] == 'provider_handoff' &&
                last['fromAgentId'] == toId) {
              sess.entries.removeLast();
              sess.participatingAgentIds
                ..clear()
                ..addAll(
                  sess.entries
                      .map((e) => e['agentId'] as String?)
                      .whereType<String>()
                      .toSet(),
                );
              if (!sess.participatingAgentIds.contains(toId)) {
                sess.participatingAgentIds.add(toId);
              }
              sess.seq++;
              emitSnapshot(sid);
            } else {
              if (!sess.participatingAgentIds.contains(toId)) {
                sess.participatingAgentIds.add(toId);
              }
              final handoffEntry = <String, Object?>{
                'id': '$sid-handoff-${++_entryCounter}',
                'type': 'provider_handoff',
                'timestamp': DateTime.now().toUtc().toIso8601String(),
                'fromAgentId': fromId,
                'toAgentId': toId,
                'toAgentName': toName,
                if (payload['targetModelLabel'] is String)
                  'toModelLabel': payload['targetModelLabel'],
              };
              sess.entries.add(handoffEntry);
              emitDelta(sid, [
                {'op': 'entry_append', 'entry': handoffEntry},
              ]);
            }
          }
        }
        emitAck(corrId, const {'detail': 'provider_switched'});
      case HubMessageType.sessionCompact:
        final sid = payload['sessionId'] as String? ?? '';
        final sess = sessions[sid];
        if (sess == null) {
          emitError(corrId, 'session_not_found', 'Session not found: $sid');
          return;
        }
        if (onCompact != null) {
          await onCompact!(this, sess, payload);
        } else {
          final trigger = (payload['trigger'] as String?) ?? 'manual';
          final instructions = (payload['instructions'] as String?)?.trim();
          final compactionEntry = <String, Object?>{
            'type': 'compaction',
            'id': '$sid-compact-${++_entryCounter}',
            'timestamp': DateTime.now().toUtc().toIso8601String(),
            'status': 'completed',
            'trigger': trigger,
            'summary': (instructions != null && instructions.isNotEmpty)
                ? 'Compacted context ($instructions)'
                : 'Compacted session context.',
            'tokensBefore': 180000,
            'tokensAfter': 24000,
          };
          sess.entries.add(compactionEntry);
          emitDelta(sid, <Map<String, Object?>>[
            <String, Object?>{'op': 'entry_append', 'entry': compactionEntry},
            <String, Object?>{
              'op': 'usage_update',
              'usage': <String, Object?>{
                'contextUsed': 24000,
                'contextSize': 1000000,
                'effectiveCompactLimit': 250000,
                'compactionInProgress': false,
                'contextUsagePendingRefresh': false,
              },
            },
          ]);
        }
        emitAck(corrId, <String, Object?>{
          'detail': 'compacted',
          'sessionId': sid,
        });
      case 'session.goal.control':
        final sid = payload['sessionId'] as String? ?? '';
        final sess = sessions[sid];
        if (sess != null) {
          if (onGoalControl != null) {
            await onGoalControl!(this, sess, payload);
          } else {
            final action = payload['action'] as String? ?? '';
            if (action == 'clear' || action == 'cancel' || action == 'stop') {
              sess.activeGoal = null;
            } else if (action == 'pause') {
              sess.activeGoal = {
                ...?sess.activeGoal,
                'status': 'paused',
              };
            } else if (action == 'resume') {
              sess.activeGoal = {
                ...?sess.activeGoal,
                'status': 'active',
              };
            } else if (action == 'set') {
              sess.activeGoal = {
                'status': 'active',
                if (payload['objective'] != null)
                  'objective': payload['objective'],
                if (payload['tokenBudget'] != null)
                  'tokenBudget': payload['tokenBudget'],
              };
            }
            emitDelta(sid, [
              {'op': 'goal_update', 'goal': sess.activeGoal},
            ]);
          }
        }
        emitAck(corrId, const {'detail': 'goal_updated'});
      case 'prompt.send':
        final sid = payload['sessionId'] as String? ?? '';
        final sess = sessions[sid];
        if (sess == null) {
          emitError(corrId, 'session_not_found', 'Session not found: $sid');
          return;
        }
        final cmid = payload['clientMessageId'] as String?;
        if (cmid != null && cmid.isNotEmpty && !_idempotencyIds.add(cmid)) {
          emitAck(corrId, {
            'detail': 'duplicate_ignored',
            'clientMessageId': cmid,
          });
          return;
        }
        final mode = (payload['dispatchMode'] as String?) ?? 'normal';
        if (mode == 'enqueue' || (sess.status == 'running' && mode == 'queue')) {
          final qItem = <String, Object?>{
            'id': 'q_${++_queueCounter}',
            'text': payload['prompt'] ?? '',
            if (payload['workflowModeName'] != null)
              'workflowModeName': payload['workflowModeName'],
            if (payload['sourceSessionId'] != null)
              'sourceSessionId': payload['sourceSessionId'],
            if (payload['sourceSessionTitle'] != null)
              'sourceSessionTitle': payload['sourceSessionTitle'],
            if (payload['delegationChain'] is List)
              'delegationChain': payload['delegationChain'],
            'createdAt': DateTime.now().toUtc().toIso8601String(),
          };
          sess.queuedPrompts.add(qItem);
          _emitQueueReplace(sess);
          emitAck(corrId, {'detail': 'enqueued', 'itemId': qItem['id']});
          if (sess.status == 'idle' && !sess.isQueuePaused) {
            final next = sess.queuedPrompts.removeAt(0);
            _emitQueueReplace(sess);
            unawaited(
              _runPrompt(sess, {
                ...payload,
                'prompt': next['text'] ?? '',
                'dispatchMode': 'normal',
              }, generateHubMessageId()),
            );
          }
          return;
        }
        await _runPrompt(sess, payload, corrId);
      case 'prompt.cancel':
        final sid = payload['sessionId'] as String? ?? '';
        final sess = sessions[sid];
        if (sess != null) {
          if (sess.queuedPrompts.isNotEmpty) {
            sess.isQueuePaused = true;
            sess.queuePauseReason = 'cancelled';
            _emitQueueReplace(sess);
          }
          if (onPromptCancel != null) {
            onPromptCancel!(this, sess);
          } else if (sess.status == 'running') {
            sess.status = 'idle';
            sess.activityState = 'idle';
            emitDelta(sid, [
              {
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
                'lastStopReason': 'cancelled',
              },
            ]);
          }
        }
      case HubMessageType.sessionBackgroundTaskCancel:
        final sid = (payload['sessionId'] as String?)?.trim() ?? '';
        final taskId = (payload['taskId'] as String?)?.trim() ?? '';
        final sess = sessions[sid];
        if (sid.isEmpty || taskId.isEmpty) {
          emitError(
            corrId,
            'invalid_payload',
            'session.background_task.cancel requires sessionId and taskId.',
          );
        } else if (sess == null) {
          emitError(corrId, 'session_not_found', 'Session not found: $sid');
        } else {
          emitAck(corrId, <String, Object?>{
            'detail': 'background_task_cancelled',
            'sessionId': sid,
            'taskId': taskId,
          });
        }
      case HubMessageType.orchestrationWakeupControl:
        emitAck(corrId, <String, Object?>{'detail': 'wakeup_control_ok'});
      case 'prompt.queue.control':
        final sid = payload['sessionId'] as String? ?? '';
        final sess = sessions[sid];
        if (sess != null) {
          final action = payload['action'] as String? ?? '';
          final itemId = payload['itemId'] as String?;
          switch (action) {
            case 'update':
              for (var i = 0; i < sess.queuedPrompts.length; i++) {
                if (sess.queuedPrompts[i]['id'] == itemId) {
                  sess.queuedPrompts[i] = {
                    ...sess.queuedPrompts[i],
                    if (payload['text'] is String) 'text': payload['text'],
                    if (payload['workflowModeName'] is String)
                      'workflowModeName':
                          (payload['workflowModeName']! as String).isEmpty
                              ? null
                              : payload['workflowModeName'],
                  };
                  break;
                }
              }
            case 'remove':
              sess.queuedPrompts.removeWhere((q) => q['id'] == itemId);
            case 'clear':
              sess.queuedPrompts.clear();
              sess.isQueuePaused = false;
              sess.queuePauseReason = null;
            case 'pause':
              sess.isQueuePaused = true;
              sess.queuePauseReason =
                  (payload['pauseReason'] as String?) ?? 'manual';
            case 'resume':
              sess.isQueuePaused = false;
              sess.queuePauseReason = null;
              if (sess.status == 'idle' && sess.queuedPrompts.isNotEmpty) {
                final next = sess.queuedPrompts.removeAt(0);
                _emitQueueReplace(sess);
                emitAck(corrId, const {'detail': 'queue_updated'});
                await _runPrompt(sess, {
                  'sessionId': sid,
                  'prompt': next['text'] ?? '',
                  'dispatchMode': 'normal',
                }, generateHubMessageId());
                return;
              }
          }
          _emitQueueReplace(sess);
        }
        emitAck(corrId, const {'detail': 'queue_updated'});
      case 'approval.decide':
        final aid = payload['approvalId'] as String? ?? '';
        final sid = payload['sessionId'] as String? ?? '';
        final rawOutcome = payload['outcome'];
        final outcome = rawOutcome is Map
            ? rawOutcome.map((k, v) => MapEntry(k.toString(), v))
            : const <String, Object?>{};
        final waiter = _pendingApprovals.remove(aid);
        _pendingApprovalPayloads.remove(aid);
        if (waiter != null && !waiter.isCompleted) {
          waiter.complete(outcome);
        }
        emit(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': generateHubMessageId(),
          'type': HubMessageType.approvalResolved,
          'payload': <String, Object?>{
            'approvalId': aid,
            'sessionId': sid,
          },
        });
        emitAck(corrId, const {'detail': 'resolved'});
      case 'provider.probe':
        if (onProbe != null) {
          try {
            emitAck(corrId, await onProbe!(payload));
          } catch (e) {
            emitError(corrId, 'provider_probe_failed', e.toString());
          }
        } else {
          emitAck(corrId, const {'protocolVersion': 1});
        }
      case 'provider.auth':
        if (onAuth != null) {
          try {
            emitAck(corrId, await onAuth!(payload));
          } catch (e) {
            emitError(corrId, 'provider_auth_failed', e.toString());
          }
        } else {
          emitAck(corrId, const {'detail': 'authenticated'});
        }
      case 'provider.auth.cancel':
        emitAck(corrId, const {'detail': 'auth_cancel_sent'});
      case 'provider.logout':
        if (onLogout != null) {
          try {
            emitAck(corrId, await onLogout!(payload));
          } catch (e) {
            emitError(corrId, 'provider_logout_failed', e.toString());
          }
        } else {
          emitAck(corrId, const {'detail': 'logged_out'});
        }
      case 'provider.query':
        if (onQuery != null) {
          try {
            emitAck(corrId, await onQuery!(payload));
          } catch (e) {
            emitError(corrId, 'provider_query_failed', e.toString());
          }
        } else {
          emitAck(corrId, const {'detail': 'queried'});
        }
      default:
        emitAck(corrId, const {'detail': 'ok'});
    }
  }

  Future<void> _runPrompt(
    FakeRustSession sess,
    Map<String, Object?> payload,
    String corrId,
  ) async {
    final text = payload['prompt'] as String? ?? '';
    final isSteered = payload['dispatchMode'] == 'steer';
    if (onPrompt != null) {
      try {
        await onPrompt!(this, sess, payload, corrId);
      } catch (e) {
        emitError(corrId, 'prompt_failed', e.toString());
      }
      return;
    }

    final userEntry = <String, Object?>{
      'id': '${sess.id}-u-${++_entryCounter}',
      'type': 'user_prompt',
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'text': text,
      if (isSteered) 'isSteered': true,
      if (payload['invokedSkillLabel'] is String)
        'invokedSkillLabel': payload['invokedSkillLabel'],
      if (payload['compatNotice'] is String)
        'compatNotice': payload['compatNotice'],
      if (payload['senderDeviceName'] is String)
        'senderDeviceName': payload['senderDeviceName'],
      if (payload['sourceSessionId'] is String)
        'sourceSessionId': payload['sourceSessionId'],
      if (payload['sourceSessionTitle'] is String)
        'sourceSessionTitle': payload['sourceSessionTitle'],
      if (payload['delegationDepth'] is num)
        'delegationDepth': (payload['delegationDepth']! as num).toInt(),
    };
    sess.entries.add(userEntry);
    sess.status = 'running';
    sess.activityState = 'thinking';
    emitAck(corrId, {
      'detail': isSteered ? 'steered' : 'accepted',
      'sessionId': sess.id,
      if (payload['clientMessageId'] != null)
        'clientMessageId': payload['clientMessageId'],
    });
    emitDelta(sess.id, [
      {'op': 'entry_append', 'entry': userEntry},
      {
        'op': 'status_update',
        'status': 'running',
        'activityState': 'thinking',
      },
    ]);
    if (autoEchoPrompt) {
      Timer.run(() {
        if (!_disposed) {
          completeTurn(sess, assistantText: 'Echo: $text');
        }
      });
    }
  }

  static List<Map<String, Object?>> _castMapList(Object? raw) {
    if (raw is! List) return <Map<String, Object?>>[];
    return raw
        .whereType<Map<Object?, Object?>>()
        .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    bridge.dispose();
    if (!_events.isClosed) {
      unawaited(_events.close());
    }
  }
}
