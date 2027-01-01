import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:acp/acp.dart' show ToolCallDiffContent;
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart' show SessionDiffEntry;

import '../../infra/hub_protocol.dart';
import '../../session/hub_session_mapper.dart';
import '../../session/session_controller.dart';
import '../../session/session_manager.dart';
import '../../session/transcript_models.dart' hide SessionDiffEntry;

/// Desktop Host adapter around [HubWireSessionBridge] and
/// [HubOutboundFrameScheduler] enforcing all `ADR 0007` wire invariants:
///
/// - Strict `<= 256 KiB` outer-envelope catalog snapshots, pages, deltas,
///   details, diffs, and paginated approvals.
/// - Strictly contiguous per-session `wireSeq` across snapshots, throttled
///   flushes, and multi-frame delta splits; suppressed updates consume 0 seq.
/// - Same-session snapshots strictly emitted before subsequent deltas while
///   control frames (approvals, acks, errors) preempt bulk traffic.
/// - Bounded window pagination and single-entry detail lookups without cloning
///   or hydrating entire sessions.
/// - One-shot throttle flush timer armed only when a running entry is deferred
///   (zero background polling).
final class RelayHostCatalogBridge {
  RelayHostCatalogBridge({
    required this.getSessionManager,
    required this.getLocalIdentity,
    required this.serializeSessionHeader,
    required this.sendEnvelope,
    this.sendRoutedEnvelope,
    this.getActiveApprovalPayloads,
    this.isConnected,
    HubWireSessionBridge? bridge,
    HubOutboundFrameScheduler? scheduler,
    DateTime Function()? clock,
  }) : _bridge = bridge ?? HubWireSessionBridge(clock: clock),
       _scheduler = scheduler ?? HubOutboundFrameScheduler(),
       _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  static const int defaultMaxCharsPerDiff = 16000;
  static const int hardMaxCharsPerDiff = 64000;

  final SessionManager Function() getSessionManager;
  final LocalNodeIdentity Function() getLocalIdentity;
  final Map<String, Object?> Function(SessionController controller)
  serializeSessionHeader;
  final void Function(HubEnvelope envelope) sendEnvelope;

  /// Optional target-aware envelope sink used by [HostPeerRouter] so targeted
  /// `fromSeq` delta replays and link-scoped snapshots never fan out to
  /// unrelated peer links (`PLG-41`).
  final void Function(HubEnvelope envelope, {String? targetLinkId})?
  sendRoutedEnvelope;
  final List<Map<String, Object?>> Function()? getActiveApprovalPayloads;
  final bool Function()? isConnected;

  final HubWireSessionBridge _bridge;
  final HubOutboundFrameScheduler _scheduler;
  final DateTime Function() _clock;

  Timer? _throttleTimer;
  bool _disposed = false;
  bool _isFlushing = false;
  final Queue<({HubRoutedFrames routed, String? targetLinkId})>
  _pendingFlushBatches =
      Queue<({HubRoutedFrames routed, String? targetLinkId})>();

  HubWireSessionBridge get wireBridge => _bridge;
  HubOutboundFrameScheduler get outboundScheduler => _scheduler;

  /// Returns the current host process-level monotonic `wireSeq` for
  /// [sessionId], or `null` if no baseline or delta has been emitted yet.
  int? currentWireSeq(String sessionId) => _bridge.currentWireSeq(sessionId);

  String get _effectiveNodeId => getLocalIdentity().pairedDeviceId;

  bool get _canSend => !_disposed && (isConnected?.call() ?? true);

  /// Handles `session.subscribe(fromSeq)` wire delta replay when possible.
  ///
  /// Returns `true` when the request was fully satisfied (`up_to_date` or
  /// replayed wire deltas), or `false` when the caller must emit a fresh
  /// baseline snapshot. When [targetLinkId] is supplied, replay deltas and
  /// control acks are delivered exclusively to that requesting link.
  bool tryHandleSubscribeReplay(HubEnvelope env, {String? targetLinkId}) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final rawFromSeq = env.payload['fromSeq'];
    if (sessionId.isEmpty || rawFromSeq is! num) return false;
    final fromSeq = rawFromSeq.toInt();
    final corr = _requestCorrelationId(env);
    final nodeId = _effectiveNodeId;

    switch (_bridge.checkSubscribeReplay(sessionId, fromSeq)) {
      case HubWireReplayUpToDate(:final seq):
        _enqueueAndFlush(
          HubRoutedFrames(
            controlFrames: <HubEnvelope>[
              HubEnvelope(
                type: HubMessageType.ack,
                nodeId: nodeId.isNotEmpty ? nodeId : null,
                correlationId: corr,
                payload: <String, Object?>{
                  'ok': true,
                  'detail': 'up_to_date',
                  'upToDate': true,
                  'sessionId': sessionId,
                  'seq': seq,
                },
              ),
            ],
          ),
          targetLinkId: targetLinkId,
        );
        return true;
      case HubWireReplayDeltas(:final deltas):
        final frames = <HubEnvelope>[
          for (final d in deltas)
            HubEnvelope(
              type: HubMessageType.sessionDelta,
              nodeId: nodeId.isNotEmpty ? nodeId : null,
              payload: d.toJson(),
            ),
        ];
        final latestSeq = deltas.isNotEmpty ? deltas.last.seq : fromSeq;
        _enqueueAndFlush(
          HubRoutedFrames(
            deltaFrames: frames,
            controlFrames: <HubEnvelope>[
              HubEnvelope(
                type: HubMessageType.ack,
                nodeId: nodeId.isNotEmpty ? nodeId : null,
                correlationId: corr,
                payload: <String, Object?>{
                  'ok': true,
                  'detail': 'replayed',
                  'replayed': deltas.length,
                  'sessionId': sessionId,
                  'seq': latestSeq,
                },
              ),
            ],
          ),
          targetLinkId: targetLinkId,
        );
        return true;
      case HubWireReplayNeedSnapshot():
        return false;
    }
  }

  /// Projects and emits a raw `session.snapshot` payload (from embedded Rust
  /// `acpd-core` or local Desktop state) through [HubWireSessionBridge] and
  /// [HubOutboundFrameScheduler].
  void emitSnapshotFromRaw({
    required Map<String, Object?> rawSnapshot,
    String? envelopeId,
    String? timestamp,
    String? correlationId,
    int windowBaseSeq = 0,
    int? totalEntryCountOverride,
    String? targetLinkId,
  }) {
    if (!_canSend) return;
    final identity = getLocalIdentity();
    final effectiveNodeId = identity.pairedDeviceId;
    final prepared = _prepareOutboundSnapshotRaw(rawSnapshot, identity);
    final routed = _bridge.translateSnapshot(
      rawSnapshot: prepared,
      effectiveNodeId: effectiveNodeId,
      envelopeId: envelopeId,
      timestamp: timestamp,
      correlationId: correlationId,
      windowBaseSeq: windowBaseSeq,
      totalEntryCountOverride: totalEntryCountOverride,
    );
    _enqueueAndFlush(routed, targetLinkId: targetLinkId);
    _armThrottleTimerIfNeeded();
  }

  /// Builds and emits a bounded catalog `session.snapshot` directly from a
  /// local [SessionController] (used for cold-restored SQLite sessions and
  /// emergency resyncs) without cloning or hydrating the entire session.
  void emitLocalSnapshot({
    required SessionController controller,
    String? correlationId,
    int? maxEntries,
    String? targetLinkId,
  }) {
    if (!_canSend) return;
    final st = controller.state;
    final db = controller.database;
    final safeLimit = (maxEntries ?? kDefaultCatalogPageMaxEntries).clamp(
      1,
      kHardCatalogPageMaxEntries,
    );
    final List<Map<String, Object?>> windowEntries;
    final int windowBaseSeq;
    final int totalEntryCount;

    if (!st.entriesLoaded && db != null) {
      final page = db.loadSessionEntriesPage(st.id, limit: safeLimit);
      windowEntries = <Map<String, Object?>>[
        for (var i = 0; i < page.entries.length; i++)
          HubSessionMapper.entryToJson(page.entries[i]),
      ];
      windowBaseSeq = page.seqs.isNotEmpty ? page.seqs.first : 0;
      totalEntryCount = page.totalEntryCount;
    } else {
      final all = st.entries;
      totalEntryCount = all.length;
      windowBaseSeq = totalEntryCount > safeLimit
          ? totalEntryCount - safeLimit
          : 0;
      windowEntries = <Map<String, Object?>>[
        for (var i = windowBaseSeq; i < totalEntryCount; i++)
          HubSessionMapper.entryToJson(all[i]),
      ];
    }

    final rawSnapshot = <String, Object?>{
      'header': serializeSessionHeader(controller),
      'seq': controller.lastRustSeq,
      'mainlineEpoch': st.mainlineEpoch,
      'entries': windowEntries,
      'plan': st.plan.map((p) => p.toJson()).toList(growable: false),
      'usage': <String, Object?>{
        'contextUsed': st.usage.contextUsed,
        'contextSize': st.usage.contextSize,
      },
      'configOptions': st.configOptions
          .map((c) => c.toJson())
          .toList(growable: false),
      'availableCommands': st.availableCommands
          .map((c) => c.toJson())
          .toList(growable: false),
      'sideBranches': st.sideBranches
          .map((b) => b.toJson())
          .toList(growable: false),
      'branchHandles': st.branchHandles
          .map((h) => h.toJson())
          .toList(growable: false),
      if (st.subagents.isNotEmpty)
        'subagents': st.subagents
            .map((s) => s.toJson())
            .toList(growable: false),
      'bypassPermissions': st.bypassPermissions,
      'queuedPrompts': st.queuedPrompts
          .map((q) => q.toJson())
          .toList(growable: false),
      'isQueuePaused': st.isQueuePaused,
      if (st.queuePauseReason != PromptQueuePauseReason.none)
        'queuePauseReason': st.queuePauseReason.name,
      'pendingApprovals': <Map<String, Object?>>[
        ...?getActiveApprovalPayloads?.call().where(
          (a) => a['sessionId'] == st.id,
        ),
      ],
    };

    emitSnapshotFromRaw(
      rawSnapshot: rawSnapshot,
      correlationId: correlationId,
      windowBaseSeq: windowBaseSeq,
      totalEntryCountOverride: totalEntryCount,
      targetLinkId: targetLinkId,
    );
  }

  /// Projects and emits a raw `session.delta` from embedded `acpd-core`,
  /// preserving pre-projection O(1) running-entry throttling and strict wire
  /// sequence continuity.
  ///
  /// When [recordOnlyWhenDisconnected] is `true` and no link is currently open,
  /// the delta is still projected into the host process-level `wireSeq` and
  /// 256-frame `deltaRing` without transmitting frames, allowing a peer
  /// reconnecting over another transport with `fromSeq` to receive lossless
  /// incremental replay instead of a full snapshot (`PLG-41`).
  void emitDeltaFromRaw({
    required Map<String, Object?> rawDelta,
    String? envelopeId,
    String? timestamp,
    bool recordOnlyWhenDisconnected = false,
  }) {
    if (_disposed) return;
    if (!_canSend && !recordOnlyWhenDisconnected) return;
    final sessionId = (rawDelta['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final engineSeq = rawDelta['seq'] is num
        ? (rawDelta['seq']! as num).toInt()
        : 0;
    final coalesceWindowMs = rawDelta['coalesceWindowMs'] is num
        ? (rawDelta['coalesceWindowMs']! as num).toInt()
        : 16;
    final rawOpsList = rawDelta['ops'];
    final rawOps = rawOpsList is List
        ? rawOpsList
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => _rewriteChildCompletionOp(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                  getLocalIdentity(),
                ),
              )
              .toList(growable: false)
        : const <Map<String, Object?>>[];

    final routed = _bridge.translateDelta(
      sessionId: sessionId,
      engineSeq: engineSeq,
      rawOps: rawOps,
      effectiveNodeId: _effectiveNodeId,
      coalesceWindowMs: coalesceWindowMs,
      envelopeId: envelopeId,
      timestamp: timestamp,
      lookupEntry: (entryId) => _lookupRawEntryWithSeq(sessionId, entryId),
    );
    if (_canSend) {
      _enqueueAndFlush(routed);
      _armThrottleTimerIfNeeded();
    } else if (_bridge.nextThrottleDeadline != null) {
      // A running-entry update was deferred into `_pendingDirty` while zero
      // links are open (so no throttle flush timer will run). Mark the affected
      // session with a wire gap via `resetConnection(preserveSessionSeq: true)`
      // so a subsequent `fromSeq` subscribe never gets a false `up_to_date`.
      _bridge.resetConnection(preserveSessionSeq: true);
    }
  }

  /// Projects and emits an `approval.requested` event in strict paginated wire
  /// format (`PendingQuestionPayload` for `question`, bounded inline page +
  /// cursor for `permission` / `cross_session_dispatch`).
  void emitApprovalRequestedFromRaw({
    required Map<String, Object?> rawApproval,
    String? envelopeId,
    String? timestamp,
    String? correlationId,
    String? targetLinkId,
  }) {
    if (!_canSend) return;
    final routed = _bridge.translateApprovalRequested(
      rawApproval: rawApproval,
      effectiveNodeId: _effectiveNodeId,
      envelopeId: envelopeId,
      timestamp: timestamp,
      correlationId: correlationId,
    );
    _enqueueAndFlush(routed, targetLinkId: targetLinkId);
  }

  /// Projects and emits a `session.branch.peek.result` strictly bounded to
  /// `<= 256 KiB`.
  void emitBranchPeekResultFromRaw({
    required Map<String, Object?> rawPayload,
    String? envelopeId,
    String? timestamp,
    String? correlationId,
  }) {
    if (!_canSend) return;
    final routed = _bridge.translateBranchPeekResult(
      rawPayload: rawPayload,
      effectiveNodeId: _effectiveNodeId,
      envelopeId: envelopeId,
      timestamp: timestamp,
      correlationId: correlationId,
    );
    _enqueueAndFlush(routed);
  }

  /// Handles `session.entries.page` strictly per `ADR 0007 §4.3`, fetching
  /// only the bounded requested window without cloning the full session.
  void handleSessionEntriesPage(HubEnvelope env, {String? targetLinkId}) {
    if (!_canSend) return;
    final corr = _requestCorrelationId(env);
    final nodeId = _effectiveNodeId;

    late final SessionEntriesPageRequest req;
    try {
      req = SessionEntriesPageRequest.fromJson(env.payload);
    } on FormatException catch (err) {
      _emitError(
        correlationId: corr,
        code: CatalogErrorCode.invalidPayload,
        message: 'Invalid session.entries.page payload: ${err.message}',
        targetLinkId: targetLinkId,
      );
      return;
    }

    final controller = getSessionManager().sessionById(req.sessionId);
    if (controller == null) {
      _emitError(
        correlationId: corr,
        code: CatalogErrorCode.sessionNotFound,
        message: 'Session "${req.sessionId}" not found.',
        targetLinkId: targetLinkId,
      );
      return;
    }

    final st = controller.state;
    final db = controller.database;
    final limit = (req.maxEntries ?? kDefaultCatalogPageMaxEntries).clamp(
      1,
      kHardCatalogPageMaxEntries,
    );
    final identity = getLocalIdentity();

    final int totalEntryCount;
    final int windowBaseSeq;
    final List<Map<String, Object?>> windowEntries;

    if (!st.entriesLoaded && db != null) {
      final before = req.beforeCursor;
      final inclusive = before != null && before.textEndByte != null;
      final page = db.loadSessionEntriesPage(
        req.sessionId,
        limit: inclusive ? 1 : limit,
        beforeSeq: before?.entrySeq,
        inclusive: inclusive,
      );
      totalEntryCount = page.totalEntryCount;
      windowBaseSeq = page.seqs.isNotEmpty ? page.seqs.first : 0;
      windowEntries = <Map<String, Object?>>[
        for (final entry in page.entries)
          _rewriteChildCompletionEntry(
            HubSessionMapper.entryToJson(entry),
            identity,
          ),
      ];
    } else {
      final all = st.entries;
      totalEntryCount = all.length;
      final before = req.beforeCursor;
      if (before != null && before.textEndByte != null) {
        final idx = before.entrySeq;
        if (idx >= 0 && idx < totalEntryCount) {
          windowBaseSeq = idx;
          windowEntries = <Map<String, Object?>>[
            _rewriteChildCompletionEntry(
              HubSessionMapper.entryToJson(all[idx]),
              identity,
            ),
          ];
        } else {
          windowBaseSeq = 0;
          windowEntries = const <Map<String, Object?>>[];
        }
      } else {
        final endExclusive = before == null
            ? totalEntryCount
            : before.entrySeq.clamp(0, totalEntryCount);
        final start = (endExclusive - limit).clamp(0, endExclusive);
        windowBaseSeq = start;
        windowEntries = <Map<String, Object?>>[
          for (var i = start; i < endExclusive; i++)
            _rewriteChildCompletionEntry(
              HubSessionMapper.entryToJson(all[i]),
              identity,
            ),
        ];
      }
    }

    final routed = _bridge.handleEntriesPageFromWindow(
      requestEnvelope: env,
      effectiveNodeId: nodeId,
      totalEntryCount: totalEntryCount,
      windowBaseSeq: windowBaseSeq,
      windowEntries: windowEntries,
    );
    _enqueueAndFlush(routed, targetLinkId: targetLinkId);
  }

  /// Handles `session.entry.detail.get` strictly per `ADR 0007 §4.5`, serving
  /// paginated `entry` (including `landedTrace`) and `approval` details.
  void handleSessionEntryDetailGet(HubEnvelope env, {String? targetLinkId}) {
    if (!_canSend) return;
    final routed = _bridge.handleEntryDetailGet(
      requestEnvelope: env,
      effectiveNodeId: _effectiveNodeId,
      sessionExists: (sid) => getSessionManager().sessionById(sid) != null,
      resolveSource: (req) {
        switch (req.target) {
          case EntryDetailTarget(:final entryId, :final traceEntryId):
            final raw = resolveRawEntryForAsset(
              sessionId: req.sessionId,
              entryId: entryId,
              traceEntryId: traceEntryId,
            );
            if (raw == null) return null;
            return EntryDetailSource(
              rawEntry: raw,
              entryId: entryId,
              traceEntryId: traceEntryId,
            );
          case ApprovalDetailTarget(:final approvalId):
            final approvals =
                getActiveApprovalPayloads?.call() ??
                const <Map<String, Object?>>[];
            for (final appr in approvals) {
              if (appr['approvalId'] == approvalId &&
                  appr['sessionId'] == req.sessionId) {
                return ApprovalDetailSource(rawApproval: appr);
              }
            }
            return null;
        }
      },
    );
    _enqueueAndFlush(routed, targetLinkId: targetLinkId);
  }

  /// Handles `session.diffs.read` on demand (`ADR 0007 §3.2`) by aggregating
  /// consolidated file diffs from the session's tool calls without embedding
  /// them inside `session.snapshot`.
  void handleSessionDiffsRead(HubEnvelope env, {String? targetLinkId}) {
    if (!_canSend) return;
    final corr = _requestCorrelationId(env);
    final nodeId = _effectiveNodeId;

    late final SessionDiffsReadRequest req;
    try {
      req = SessionDiffsReadRequest.fromJson(env.payload);
    } on FormatException catch (err) {
      _emitError(
        correlationId: corr,
        code: CatalogErrorCode.invalidPayload,
        message: 'Invalid session.diffs.read payload: ${err.message}',
        targetLinkId: targetLinkId,
      );
      return;
    }

    final controller = getSessionManager().sessionById(req.sessionId);
    if (controller == null) {
      _emitError(
        correlationId: corr,
        code: CatalogErrorCode.sessionNotFound,
        message: 'Session "${req.sessionId}" not found.',
        targetLinkId: targetLinkId,
      );
      return;
    }

    final st = controller.state;
    final List<ToolCallEntry> toolCalls;
    if (st.entriesLoaded) {
      toolCalls = st.entries.whereType<ToolCallEntry>().toList(growable: false);
    } else if (controller.database != null) {
      toolCalls = controller.database!.loadSessionToolCallEntries(
        req.sessionId,
      );
    } else {
      toolCalls = const <ToolCallEntry>[];
    }

    final maxChars = (req.maxCharsPerDiff ?? defaultMaxCharsPerDiff).clamp(
      256,
      hardMaxCharsPerDiff,
    );
    final workspace = st.workspacePath;
    final consolidated = <String, SessionDiffEntry>{};

    for (final tc in toolCalls) {
      if (tc.detached || tc.branchId != null) continue;
      for (final block in tc.content) {
        if (block is! ToolCallDiffContent) continue;
        final rawPath = block.path.trim();
        if (rawPath.isEmpty) continue;
        final displayPath = _displayPathForWorkspace(rawPath, workspace);
        final prev = consolidated[rawPath];
        final effectiveOld = prev != null ? prev.oldText : block.oldText;
        final counts = _countDiffLines(effectiveOld, block.newText);
        final status = effectiveOld == null ? 'added' : 'modified';
        final totalChars = (effectiveOld?.length ?? 0) + block.newText.length;

        String? wireOld;
        String wireNew;
        var truncated = false;
        if (!req.includeContent) {
          wireOld = null;
          wireNew = '';
          truncated = totalChars > 0;
        } else {
          final halfCap = maxChars ~/ 2;
          if (effectiveOld != null && effectiveOld.length > halfCap) {
            wireOld = effectiveOld.substring(0, halfCap);
            truncated = true;
          } else {
            wireOld = effectiveOld;
          }
          if (block.newText.length > halfCap) {
            wireNew = block.newText.substring(0, halfCap);
            truncated = true;
          } else {
            wireNew = block.newText;
          }
        }

        consolidated[rawPath] = SessionDiffEntry(
          id: 'diff-${tc.id}-${rawPath.hashCode.toRadixString(16)}',
          toolCallId: tc.toolCallId,
          path: rawPath,
          displayPath: displayPath,
          oldText: wireOld,
          newText: wireNew,
          status: status,
          addedLines: counts.added,
          removedLines: counts.removed,
          timestamp: tc.timestamp.toUtc().toIso8601String(),
          truncated: truncated,
          totalChars: totalChars,
        );
      }
    }

    final diffs = consolidated.values.toList(growable: false);
    final shell = HubEnvelopeShell(
      id: generateHubMessageId(),
      type: HubMessageType.sessionDiffsResult,
      timestamp: _clock().toIso8601String(),
      nodeId: nodeId.isNotEmpty ? nodeId : null,
      correlationId: corr,
    );

    var result = SessionDiffsResult(
      sessionId: st.id,
      sessionTitle: st.displayTitle,
      workspacePath: workspace,
      diffCount: diffs.length,
      diffs: diffs,
    );

    // Ensure the response envelope stays strictly <= 256 KiB by shedding inline
    // diff bodies first if the consolidated set is very large.
    if (shell.encodedByteLength(result.toJson()) > kMaxWirePageBytes &&
        req.includeContent) {
      final headerOnlyDiffs = <SessionDiffEntry>[
        for (final d in diffs)
          SessionDiffEntry(
            id: d.id,
            toolCallId: d.toolCallId,
            path: d.path,
            displayPath: d.displayPath,
            oldText: null,
            newText: '',
            status: d.status,
            addedLines: d.addedLines,
            removedLines: d.removedLines,
            timestamp: d.timestamp,
            truncated: true,
            totalChars: d.totalChars,
          ),
      ];
      result = SessionDiffsResult(
        sessionId: st.id,
        sessionTitle: st.displayTitle,
        workspacePath: workspace,
        diffCount: headerOnlyDiffs.length,
        diffs: headerOnlyDiffs,
      );
    }
    if (shell.encodedByteLength(result.toJson()) > kMaxWirePageBytes) {
      final bounded = List<SessionDiffEntry>.of(result.diffs);
      while (bounded.isNotEmpty &&
          shell.encodedByteLength(
                SessionDiffsResult(
                  sessionId: st.id,
                  sessionTitle: st.displayTitle,
                  workspacePath: workspace,
                  diffCount: diffs.length,
                  diffs: bounded,
                ).toJson(),
              ) >
              kMaxWirePageBytes) {
        bounded.removeLast();
      }
      result = SessionDiffsResult(
        sessionId: st.id,
        sessionTitle: st.displayTitle,
        workspacePath: workspace,
        diffCount: diffs.length,
        diffs: bounded,
      );
    }

    _enqueueAndFlush(
      HubRoutedFrames(pageFrames: <HubEnvelope>[shell.wrap(result.toJson())]),
      targetLinkId: targetLinkId,
    );
  }

  /// Resolves a single raw transcript entry JSON map by `(sessionId, entryId,
  /// traceEntryId)` for `session.entry.detail.get` and `entry_asset` HTTP
  /// streaming without cloning the full session.
  Map<String, Object?>? resolveRawEntryForAsset({
    required String sessionId,
    required String entryId,
    String? traceEntryId,
  }) {
    final found = _lookupRawEntryWithSeq(sessionId, entryId);
    if (found == null) return null;
    if (traceEntryId == null || traceEntryId.isEmpty) {
      return found.entry;
    }
    final rawTrace = found.entry['landedTrace'];
    if (rawTrace is! List) return null;
    for (final item in rawTrace) {
      if (item is Map && item['id'] == traceEntryId) {
        return item.map((k, v) => MapEntry(k.toString(), v));
      }
    }
    return null;
  }

  /// Forces an immediate flush of any due deferred running-entry updates
  /// (exposed for deterministic unit tests and internal one-shot timer).
  void flushDueThrottled({DateTime? now}) {
    if (!_canSend) return;
    final frames = _bridge.flushDueThrottled(
      lookupEntry: _lookupRawEntryWithSeq,
      now: now,
    );
    if (frames.isNotEmpty) {
      _enqueueAndFlush(HubRoutedFrames(deltaFrames: frames));
    }
    _armThrottleTimerIfNeeded();
  }

  void evictSession(String sessionId) {
    _bridge.evictSession(sessionId);
    _armThrottleTimerIfNeeded();
  }

  void resetConnection({bool preserveSessionSeq = true}) {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _pendingFlushBatches.clear();
    _bridge.resetConnection(preserveSessionSeq: preserveSessionSeq);
    _scheduler.clear();
  }

  void dispose() {
    _disposed = true;
    resetConnection(preserveSessionSeq: false);
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  ({Map<String, Object?> entry, int seq})? _lookupRawEntryWithSeq(
    String sessionId,
    String entryId,
  ) {
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) return null;
    final st = controller.state;
    final identity = getLocalIdentity();
    if (st.entriesLoaded) {
      final entries = st.entries;
      for (var i = entries.length - 1; i >= 0; i--) {
        if (entries[i].id == entryId) {
          return (
            entry: _rewriteChildCompletionEntry(
              HubSessionMapper.entryToJson(entries[i]),
              identity,
            ),
            seq: i,
          );
        }
      }
      return null;
    }
    final db = controller.database;
    if (db == null) return null;
    final found = db.loadSessionEntryById(sessionId, entryId);
    if (found == null) return null;
    return (
      entry: _rewriteChildCompletionEntry(
        HubSessionMapper.entryToJson(found.entry),
        identity,
      ),
      seq: found.seq,
    );
  }

  void _enqueueAndFlush(HubRoutedFrames routed, {String? targetLinkId}) {
    if (routed.isEmpty || !_canSend) return;
    _pendingFlushBatches.addLast((routed: routed, targetLinkId: targetLinkId));
    if (_isFlushing) return;
    _isFlushing = true;
    try {
      while (_pendingFlushBatches.isNotEmpty && _canSend) {
        final batch = _pendingFlushBatches.removeFirst();
        _scheduler.enqueueRouted(batch.routed);
        final drained = _scheduler.drainAll();
        for (final frame in drained) {
          if (!_canSend) break;
          final routedSink = sendRoutedEnvelope;
          if (routedSink != null) {
            routedSink(frame, targetLinkId: batch.targetLinkId);
          } else {
            sendEnvelope(frame);
          }
        }
      }
    } finally {
      _isFlushing = false;
    }
  }

  void _emitError({
    required String correlationId,
    required CatalogErrorCode code,
    required String message,
    String? targetLinkId,
  }) {
    final nodeId = _effectiveNodeId;
    _enqueueAndFlush(
      HubRoutedFrames(
        controlFrames: <HubEnvelope>[
          HubEnvelope(
            type: HubMessageType.error,
            nodeId: nodeId.isNotEmpty ? nodeId : null,
            correlationId: correlationId,
            payload: <String, Object?>{
              'code': code.wireName,
              'message': message,
              'retryable': code.retryable,
            },
          ),
        ],
      ),
      targetLinkId: targetLinkId,
    );
  }

  void _armThrottleTimerIfNeeded() {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    if (_disposed) return;
    final deadline = _bridge.nextThrottleDeadline;
    if (deadline == null) return;
    final delay = deadline.difference(_clock());
    final effectiveDelay = delay.isNegative ? Duration.zero : delay;
    _throttleTimer = Timer(effectiveDelay, () {
      _throttleTimer = null;
      flushDueThrottled();
    });
  }

  static String _requestCorrelationId(HubEnvelope env) {
    final corr = env.correlationId?.trim();
    if (corr != null && corr.isNotEmpty) return corr;
    return env.id;
  }

  static Map<String, Object?> _prepareOutboundSnapshotRaw(
    Map<String, Object?> rawSnapshot,
    LocalNodeIdentity identity,
  ) {
    final copy = Map<String, Object?>.of(rawSnapshot);
    final localNodeId = identity.pairedDeviceId;
    if (localNodeId.isNotEmpty && copy['header'] is Map) {
      final header = (copy['header']! as Map).map(
        (k, v) => MapEntry(k.toString(), v),
      );
      header['nodeId'] = localNodeId;
      copy['header'] = header;
    }
    if (identity.isPaired && copy['entries'] is List) {
      final rawEntries = copy['entries']! as List;
      copy['entries'] = <Object?>[
        for (final item in rawEntries)
          item is Map
              ? _rewriteChildCompletionEntry(
                  item.map((k, v) => MapEntry(k.toString(), v)),
                  identity,
                )
              : item,
      ];
    }
    return copy;
  }

  static Map<String, Object?> _rewriteChildCompletionOp(
    Map<String, Object?> op,
    LocalNodeIdentity identity,
  ) {
    if (!identity.isPaired) return op;
    final kind = op['op'];
    if (kind != 'entry_append' && kind != 'entry_update') return op;
    final rawEntry = op['entry'];
    if (rawEntry is! Map || rawEntry['type'] != 'child_completion') return op;
    final rewritten = _rewriteChildCompletionEntry(
      rawEntry.map((k, v) => MapEntry(k.toString(), v)),
      identity,
    );
    return Map<String, Object?>.of(op)..['entry'] = rewritten;
  }

  static Map<String, Object?> _rewriteChildCompletionEntry(
    Map<String, Object?> entry,
    LocalNodeIdentity identity,
  ) {
    if (!identity.isPaired || entry['type'] != 'child_completion') {
      return entry;
    }
    final source = entry['sourceNodeId'] as String?;
    if (!identity.isLocal(source)) return entry;
    return Map<String, Object?>.of(entry)
      ..['sourceNodeId'] = identity.pairedDeviceId;
  }

  static String _displayPathForWorkspace(String path, String workspacePath) {
    if (workspacePath.trim().isEmpty) return path;
    try {
      final rel = p.relative(path, from: workspacePath);
      if (!rel.startsWith('..')) return rel.replaceAll('\\', '/');
    } catch (_) {
      // Keep original path on cross-drive paths.
    }
    return path;
  }

  static ({int added, int removed}) _countDiffLines(
    String? oldText,
    String newText,
  ) {
    final oldLines = (oldText == null || oldText.isEmpty)
        ? const <String>[]
        : const LineSplitter().convert(oldText);
    final newLines = newText.isEmpty
        ? const <String>[]
        : const LineSplitter().convert(newText);
    if (oldLines.isEmpty) return (added: newLines.length, removed: 0);
    if (newLines.isEmpty) return (added: 0, removed: oldLines.length);
    final oldCounts = <String, int>{};
    for (final line in oldLines) {
      oldCounts[line] = (oldCounts[line] ?? 0) + 1;
    }
    var common = 0;
    for (final line in newLines) {
      final rem = oldCounts[line] ?? 0;
      if (rem > 0) {
        oldCounts[line] = rem - 1;
        common++;
      }
    }
    return (
      added: newLines.length - common,
      removed: oldLines.length - common,
    );
  }
}
