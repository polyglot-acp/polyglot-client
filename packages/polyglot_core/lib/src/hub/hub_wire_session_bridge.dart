import 'dart:collection';
import 'dart:convert';

import 'package:meta/meta.dart';

import 'hub_catalog_pager.dart';
import 'hub_catalog_projection_helpers.dart';
import 'hub_catalog_types.dart';
import 'hub_protocol_types.dart';

const int _kMaxThrottleTrackedEntries = 4096;
const int _kMaxWireSessions = 1024;
const int _kMaxWireDeltaRingFrames = 256;
const int _kMaxWireDeltaRingBytes = 2 * 1024 * 1024;

Map<String, Object?> _asMap(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) return raw.map((k, v) => MapEntry(k.toString(), v));
  return const <String, Object?>{};
}

List<Map<String, Object?>> _asMapList(Object? raw) {
  if (raw is! List) return const <Map<String, Object?>>[];
  final out = <Map<String, Object?>>[];
  for (final item in raw) {
    if (item is Map) out.add(_asMap(item));
  }
  return out;
}

String _str(Object? raw, [String fallback = '']) =>
    raw is String ? raw : fallback;

String? _optStr(Object? raw) => raw is String ? raw : null;

int? _optInt(Object? raw) =>
    raw is int ? raw : (raw is num ? raw.toInt() : null);

bool _isRunningToolStatus(String status) {
  final s = status.trim().toLowerCase();
  return s == 'pending' || s == 'in_progress';
}

/// Output of translating an outbound host event or inbound paginated request
/// split across the three priority/ordering lanes (`ADR 0007 §4.4`).
@immutable
final class HubRoutedFrames {
  const HubRoutedFrames({
    this.controlFrames = const <HubEnvelope>[],
    this.deltaFrames = const <HubEnvelope>[],
    this.pageFrames = const <HubEnvelope>[],
  });

  static const HubRoutedFrames empty = HubRoutedFrames();

  /// Urgent control-lane frames (heartbeats, acks, errors, approvals).
  final List<HubEnvelope> controlFrames;

  /// Per-session `session.delta` frames ordered strictly AFTER any queued
  /// `session.snapshot` for the same session.
  final List<HubEnvelope> deltaFrames;

  /// Bulk page-lane frames (`session.snapshot`, `session.entries.page.result`,
  /// `session.entry.detail.result`, `session.branch.peek.result`).
  final List<HubEnvelope> pageFrames;

  bool get isEmpty =>
      controlFrames.isEmpty && deltaFrames.isEmpty && pageFrames.isEmpty;
}

/// Replay check outcome for `session.subscribe(fromSeq)`.
sealed class HubWireReplayDecision {
  const HubWireReplayDecision();
}

final class HubWireReplayUpToDate extends HubWireReplayDecision {
  const HubWireReplayUpToDate(this.seq);
  final int seq;
}

final class HubWireReplayDeltas extends HubWireReplayDecision {
  const HubWireReplayDeltas(this.deltas);
  final List<CatalogSessionDelta> deltas;
}

final class HubWireReplayNeedSnapshot extends HubWireReplayDecision {
  const HubWireReplayNeedSnapshot();
}

enum _TrackedRunningCategory { toolCall, thought, localShell }

final class _RunningEntryThrottleState {
  const _RunningEntryThrottleState({
    required this.category,
    required this.lastEmittedAt,
    this.toolStatus,
    this.isPortalTool = false,
  });

  final _TrackedRunningCategory category;
  final DateTime lastEmittedAt;
  final String? toolStatus;
  final bool isPortalTool;
}

final class _PendingDirtyEntry {
  _PendingDirtyEntry({
    required this.sessionId,
    required this.entryId,
    required this.coalesceWindowMs,
    required this.nodeId,
    required this.dueAt,
  });

  final String sessionId;
  final String entryId;
  final int coalesceWindowMs;
  final String? nodeId;
  DateTime dueAt;
}

final class _WireDeltaRingEntry {
  const _WireDeltaRingEntry(this.delta, this.wireBytes);
  final CatalogSessionDelta delta;
  final int wireBytes;
}

final class _SessionWireSeqState {
  int currentSeq = 0;
  bool hasEmittedBaseline = false;
  int? lastEngineSeq;
  bool pendingGapBeforeNextDelta = false;
  final Queue<_WireDeltaRingEntry> ring = Queue<_WireDeltaRingEntry>();
  int ringBytes = 0;

  int stampSnapshot(int engineSeq, {required bool isCorrelated}) {
    final hadBaseline = hasEmittedBaseline;
    final stale = lastEngineSeq != null && engineSeq < lastEngineSeq!;
    final correlatedSkippedEngine =
        hadBaseline &&
        isCorrelated &&
        lastEngineSeq != null &&
        engineSeq > lastEngineSeq!;
    final clearRing =
        !hadBaseline || !isCorrelated || stale || correlatedSkippedEngine;

    if (!hadBaseline) {
      if (engineSeq > currentSeq) currentSeq = engineSeq;
      hasEmittedBaseline = true;
    }
    if (clearRing) {
      ring.clear();
      ringBytes = 0;
    }

    if (stale) {
      // Snapshot predates an already-observed engine delta: never let
      // subsequent deltas appear contiguous after this stale baseline, and
      // never regress `lastEngineSeq`.
      pendingGapBeforeNextDelta = true;
    } else if (correlatedSkippedEngine) {
      // Unicast snapshot jumped past unseen engine deltas: already-subscribed
      // peers on this connection missed them, so force a visible gap on the
      // next emitted delta.
      lastEngineSeq = engineSeq;
      pendingGapBeforeNextDelta = true;
    } else {
      lastEngineSeq = engineSeq;
      if (!hadBaseline || !isCorrelated) {
        pendingGapBeforeNextDelta = false;
      }
    }
    return currentSeq;
  }

  /// Tracks engine sequence continuity BEFORE `affinities_replace` filtering
  /// or running-entry throttle deferral (`ADR 0007 §4.4`).
  bool observeEngineDelta(int engineSeq) {
    final prev = lastEngineSeq;
    if (prev != null) {
      if (engineSeq != prev + 1) {
        pendingGapBeforeNextDelta = true;
        ring.clear();
        ringBytes = 0;
      }
      if (engineSeq > prev) {
        lastEngineSeq = engineSeq;
      }
    } else {
      lastEngineSeq = engineSeq;
    }
    return pendingGapBeforeNextDelta;
  }

  int nextDeltaSeq() {
    if (pendingGapBeforeNextDelta) {
      pendingGapBeforeNextDelta = false;
      ring.clear();
      ringBytes = 0;
      // Burn one wire seq so strict `seq == last + 1` receivers observe a
      // visible gap and trigger standard `session.subscribe` resync.
      currentSeq += 1;
    }
    currentSeq += 1;
    return currentSeq;
  }

  void recordEmittedDelta(CatalogSessionDelta delta, int wireBytes) {
    ring.addLast(_WireDeltaRingEntry(delta, wireBytes));
    ringBytes += wireBytes;
    while (ring.length > _kMaxWireDeltaRingFrames ||
        ringBytes > _kMaxWireDeltaRingBytes) {
      final evicted = ring.removeFirst();
      ringBytes -= evicted.wireBytes;
    }
  }

  HubWireReplayDecision replaySince(int fromSeq) {
    if (!hasEmittedBaseline || pendingGapBeforeNextDelta) {
      return const HubWireReplayNeedSnapshot();
    }
    if (fromSeq == currentSeq) {
      return HubWireReplayUpToDate(currentSeq);
    }
    if (fromSeq > currentSeq || ring.isEmpty) {
      return const HubWireReplayNeedSnapshot();
    }
    if (ring.first.delta.seq > fromSeq + 1) {
      return const HubWireReplayNeedSnapshot();
    }
    var expected = fromSeq + 1;
    final missed = <CatalogSessionDelta>[];
    for (final item in ring) {
      if (item.delta.seq <= fromSeq) continue;
      if (item.delta.seq != expected) {
        return const HubWireReplayNeedSnapshot();
      }
      missed.add(item.delta);
      expected += 1;
    }
    if (expected != currentSeq + 1) {
      return const HubWireReplayNeedSnapshot();
    }
    return HubWireReplayDeltas(List<CatalogSessionDelta>.unmodifiable(missed));
  }
}

/// Pure-Dart Host wire bridge enforcing all `ADR 0007 §4.4` invariants for
/// Desktop and Mobile host connections:
/// - Strict `<= 256 KiB` outer-envelope pagination.
/// - Contiguous per-session `wireSeq` across snapshots, throttled flushes, and
///   multi-frame delta splits; suppressed updates consume 0 `wireSeq`.
/// - Engine-side dropped/out-of-order deltas or stale snapshots manifest as
///   receiver-visible `wireSeq` gaps (never silently masked).
/// - O(1) pre-projection `250 ms` running-entry throttle executed BEFORE
///   fetching/cloning/hashing transcript entries.
final class HubWireSessionBridge {
  HubWireSessionBridge({
    CatalogProjectionState? projector,
    this.throttleWindow = const Duration(
      milliseconds: kRunningCatalogThrottleMs,
    ),
    DateTime Function()? clock,
  }) : _projector = projector ?? CatalogProjectionState(),
       _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  final CatalogProjectionState _projector;
  final Duration throttleWindow;
  final DateTime Function() _clock;

  final Map<String, _RunningEntryThrottleState> _runningThrottle =
      <String, _RunningEntryThrottleState>{};
  final Map<String, _PendingDirtyEntry> _pendingDirty =
      <String, _PendingDirtyEntry>{};
  final Map<String, _SessionWireSeqState> _wireSessions =
      <String, _SessionWireSeqState>{};

  CatalogProjectionState get projector => _projector;

  /// Returns the earliest deadline among deferred running-entry markers, or
  /// `null` when idle (zero background polling).
  DateTime? get nextThrottleDeadline {
    DateTime? earliest;
    for (final p in _pendingDirty.values) {
      if (earliest == null || p.dueAt.isBefore(earliest)) {
        earliest = p.dueAt;
      }
    }
    return earliest;
  }

  /// Clears per-connection throttle/pending dirty state on reconnect or link
  /// reset.
  ///
  /// When [preserveSessionSeq] is `false` (default, backward compatible), all
  /// per-session wire sequence state and delta replay rings are also cleared.
  /// When [preserveSessionSeq] is `true` (`PLG-41`), host process-level
  /// per-session monotonic `wireSeq` and bounded 256-frame `deltaRing` entries
  /// are preserved so clients switching across transports (LAN ↔ P2P ↔ Relay)
  /// can resume losslessly via `session.subscribe(fromSeq)`. If any session had
  /// unflushed throttled updates discarded from `_pendingDirty`, that session
  /// is explicitly marked with a wire gap (forcing snapshot fallback) so
  /// deferred engine deltas are never silently lost.
  void resetConnection({bool preserveSessionSeq = false}) {
    if (preserveSessionSeq && _pendingDirty.isNotEmpty) {
      final affectedSessions = <String>{
        for (final entry in _pendingDirty.values) entry.sessionId,
      };
      for (final sessionId in affectedSessions) {
        final ws = _wireSessions[sessionId];
        if (ws != null) {
          ws.pendingGapBeforeNextDelta = true;
          ws.ring.clear();
          ws.ringBytes = 0;
        }
      }
    }
    _runningThrottle.clear();
    _pendingDirty.clear();
    if (!preserveSessionSeq) {
      _wireSessions.clear();
    }
  }

  /// Returns the current host-monotonic wire sequence number for [sessionId],
  /// or `null` if no baseline or delta has been emitted yet.
  int? currentWireSeq(String sessionId) => _wireSessions[sessionId]?.currentSeq;

  /// Evicts tracking state for a deleted or closed session.
  void evictSession(String sessionId) {
    _projector.evictSession(sessionId);
    _wireSessions.remove(sessionId);
    final prefix = '$sessionId/';
    _runningThrottle.removeWhere((k, _) => k.startsWith(prefix));
    _pendingDirty.removeWhere((k, _) => k.startsWith(prefix));
  }

  /// Evaluates whether a `session.subscribe(fromSeq)` can be satisfied from
  /// the per-connection wire delta ring or requires a fresh baseline snapshot.
  HubWireReplayDecision checkSubscribeReplay(String sessionId, int fromSeq) {
    final ws = _wireSessions[sessionId];
    if (ws == null) return const HubWireReplayNeedSnapshot();
    return ws.replaySince(fromSeq);
  }

  /// Flushes all running-entry dirty markers whose `250 ms` coalesce deadline
  /// has elapsed, fetching and projecting each due entry **once** and stamping
  /// strictly contiguous `wireSeq`.
  List<HubEnvelope> flushDueThrottled({
    required ({Map<String, Object?> entry, int seq})? Function(
      String sessionId,
      String entryId,
    )
    lookupEntry,
    DateTime? now,
  }) {
    final currentNow = now ?? _clock();
    final dueKeys = <String>[];
    for (final entry in _pendingDirty.entries) {
      if (!entry.value.dueAt.isAfter(currentNow)) {
        dueKeys.add(entry.key);
      }
    }
    if (dueKeys.isEmpty) return const <HubEnvelope>[];

    final bySession =
        <
          String,
          ({
            int coalesceWindowMs,
            String? nodeId,
            List<Map<String, Object?>> ops,
          })
        >{};

    for (final key in dueKeys) {
      final pending = _pendingDirty.remove(key);
      if (pending == null) continue;
      final found = lookupEntry(pending.sessionId, pending.entryId);
      if (found == null) {
        _runningThrottle.remove(key);
        continue;
      }
      final op = _projector.projectSingleRunningPatch(
        sessionId: pending.sessionId,
        rawEntry: found.entry,
        seq: found.seq,
      );
      if (op == null) {
        _runningThrottle.remove(key);
        continue;
      }
      _updateRunningThrottleFromCatalogOp(pending.sessionId, op, currentNow);
      final slot = bySession.putIfAbsent(
        pending.sessionId,
        () => (
          coalesceWindowMs: pending.coalesceWindowMs,
          nodeId: pending.nodeId,
          ops: <Map<String, Object?>>[],
        ),
      );
      slot.ops.add(op);
    }

    final out = <HubEnvelope>[];
    for (final entry in bySession.entries) {
      final sessionId = entry.key;
      final slot = entry.value;
      if (slot.ops.isEmpty) continue;
      final sizingSeq = (_wireSessions[sessionId]?.currentSeq ?? 0) + 1000000;
      var batch = <Map<String, Object?>>[];
      for (final op in slot.ops) {
        final shell = HubEnvelopeShell(
          id: generateHubMessageId(),
          type: HubMessageType.sessionDelta,
          timestamp: currentNow.toIso8601String(),
          nodeId: slot.nodeId,
        );
        final probe = CatalogSessionDelta(
          sessionId: sessionId,
          seq: sizingSeq,
          coalesceWindowMs: slot.coalesceWindowMs,
          ops: <Map<String, Object?>>[...batch, op],
        );
        if (shell.encodedByteLength(probe.toJson()) <= kMaxWirePageBytes ||
            batch.isEmpty) {
          batch.add(op);
        } else {
          out.add(
            _emitWireDelta(
              sessionId: sessionId,
              coalesceWindowMs: slot.coalesceWindowMs,
              nodeId: slot.nodeId,
              ops: batch,
              now: currentNow,
            ),
          );
          batch = <Map<String, Object?>>[op];
        }
      }
      if (batch.isNotEmpty) {
        out.add(
          _emitWireDelta(
            sessionId: sessionId,
            coalesceWindowMs: slot.coalesceWindowMs,
            nodeId: slot.nodeId,
            ops: batch,
            now: currentNow,
          ),
        );
      }
    }
    return out;
  }

  /// Translates a raw `session.snapshot` into a strict `<= 256 KiB`
  /// `session.snapshot` frame (in `pageFrames`) plus separate paginated
  /// `approval.requested` frames (in `controlFrames`) (`ADR 0007 §4.3, §4.7`).
  HubRoutedFrames translateSnapshot({
    required Map<String, Object?> rawSnapshot,
    required String effectiveNodeId,
    String? envelopeId,
    String? timestamp,
    String? correlationId,
    int windowBaseSeq = 0,
    int? totalEntryCountOverride,
  }) {
    final header = _asMap(rawSnapshot['header']);
    final sessionId = _str(header['id']);
    final engineSeq = _optInt(rawSnapshot['seq']) ?? 0;
    final isCorrelated = correlationId != null && correlationId.isNotEmpty;
    final hadBaseline = _wireSessions[sessionId]?.hasEmittedBaseline ?? false;

    if (!hadBaseline || !isCorrelated) {
      final prefix = '$sessionId/';
      _pendingDirty.removeWhere((k, _) => k.startsWith(prefix));
      _runningThrottle.removeWhere((k, _) => k.startsWith(prefix));
    }

    final wireSeq = _wireSessionMut(
      sessionId,
    ).stampSnapshot(engineSeq, isCorrelated: isCorrelated);

    final ts = timestamp ?? _clock().toIso8601String();
    final shell = HubEnvelopeShell(
      id: envelopeId ?? generateHubMessageId(),
      type: HubMessageType.sessionSnapshot,
      timestamp: ts,
      nodeId: effectiveNodeId,
      correlationId: correlationId,
    );

    final rawApprovals = _asMapList(rawSnapshot['pendingApprovals']);
    final emittedApprovalIds = <String>[];
    final approvalFrames = <HubEnvelope>[];
    for (final rawApproval in rawApprovals) {
      final withNode = Map<String, Object?>.of(rawApproval)
        ..['nodeId'] = effectiveNodeId;
      final appShell = HubEnvelopeShell(
        id: generateHubMessageId(),
        type: HubMessageType.approvalRequested,
        timestamp: _clock().toIso8601String(),
        nodeId: effectiveNodeId,
      );
      try {
        final paginated = _projector.buildPaginatedApprovalRequested(
          rawApproval: withNode,
          shell: appShell,
        );
        emittedApprovalIds.add(paginated.approvalId);
        approvalFrames.add(appShell.wrap(paginated.toJson()));
      } on CatalogProtocolException {
        // Skip invalid/oversized approval without failing snapshot delivery.
      }
    }

    try {
      final catSnap = _projector.buildCatalogSnapshot(
        rawSnapshot: rawSnapshot,
        shell: shell,
        wireSeq: wireSeq,
        pendingApprovalIds: emittedApprovalIds,
        windowBaseSeq: windowBaseSeq,
        totalEntryCountOverride: totalEntryCountOverride,
      );
      return HubRoutedFrames(
        controlFrames: List<HubEnvelope>.unmodifiable(approvalFrames),
        pageFrames: <HubEnvelope>[shell.wrap(catSnap.toJson())],
      );
    } on CatalogProtocolException catch (err) {
      return HubRoutedFrames(
        controlFrames: <HubEnvelope>[
          _buildErrorEnvelope(
            correlationId: correlationId ?? shell.id,
            nodeId: effectiveNodeId,
            code: err.code,
            message: err.message,
          ),
        ],
      );
    }
  }

  /// Translates a raw engine `session.delta` into zero or more strict
  /// `<= 256 KiB` `session.delta` frames (`ADR 0007 §4.4`).
  ///
  /// Enforces O(1) pre-projection throttle checking BEFORE [lookupEntry] is
  /// ever invoked for suppressed running-entry updates.
  HubRoutedFrames translateDelta({
    required String sessionId,
    required int engineSeq,
    required List<Map<String, Object?>> rawOps,
    required String effectiveNodeId,
    required ({Map<String, Object?> entry, int seq})? Function(String entryId)
    lookupEntry,
    int coalesceWindowMs = 16,
    String? envelopeId,
    String? timestamp,
    DateTime? now,
  }) {
    final currentNow = now ?? _clock();
    final gapActive = _wireSessionMut(sessionId).observeEngineDelta(engineSeq);

    final immediateRawOps = <Map<String, Object?>>[];
    for (final op in rawOps) {
      final kind = _str(op['op']);
      if (kind == 'affinities_replace') {
        continue;
      }
      if (!gapActive) {
        final deferred = _checkPreProjectionDefer(sessionId, op, currentNow);
        if (deferred != null) {
          final key = '$sessionId/${deferred.entryId}';
          final existing = _pendingDirty[key];
          if (existing != null) {
            if (deferred.dueAt.isBefore(existing.dueAt)) {
              existing.dueAt = deferred.dueAt;
            }
          } else {
            _pendingDirty[key] = _PendingDirtyEntry(
              sessionId: sessionId,
              entryId: deferred.entryId,
              coalesceWindowMs: coalesceWindowMs,
              nodeId: effectiveNodeId,
              dueAt: deferred.dueAt,
            );
          }
          continue;
        }
      }
      final eid = _rawOpEntryId(op);
      if (eid != null) {
        _pendingDirty.remove('$sessionId/$eid');
      }
      immediateRawOps.add(op);
    }

    if (immediateRawOps.isEmpty) {
      return HubRoutedFrames.empty;
    }

    final liveCache = <String, ({Map<String, Object?> entry, int seq})?>{};
    ({Map<String, Object?> entry, int seq})? cachedLookup(String eid) =>
        liveCache.putIfAbsent(eid, () => lookupEntry(eid));

    final sizingSeq = (_wireSessions[sessionId]?.currentSeq ?? 0) + 1000000;
    final baseId = envelopeId ?? generateHubMessageId();
    final ts = timestamp ?? currentNow.toIso8601String();
    final sizingShell = HubEnvelopeShell(
      id: '$baseId-p9999',
      type: HubMessageType.sessionDelta,
      timestamp: ts,
      nodeId: effectiveNodeId,
    );

    final batches = _projector.projectCatalogDelta(
      sessionId: sessionId,
      sizingSeq: sizingSeq,
      coalesceWindowMs: coalesceWindowMs,
      rawOps: immediateRawOps,
      shell: sizingShell,
      lookupEntry: cachedLookup,
    );

    final deltaFrames = <HubEnvelope>[];
    for (var i = 0; i < batches.length; i++) {
      final b = batches[i];
      if (b.ops.isEmpty) continue;
      for (final op in b.ops) {
        _updateRunningThrottleFromCatalogOp(sessionId, op, currentNow);
      }
      deltaFrames.add(
        _emitWireDelta(
          sessionId: sessionId,
          coalesceWindowMs: b.coalesceWindowMs,
          nodeId: effectiveNodeId,
          idOverride: i == 0 ? baseId : '$baseId-p$i',
          timestampOverride: ts,
          ops: b.ops,
          now: currentNow,
        ),
      );
    }

    return HubRoutedFrames(
      deltaFrames: List<HubEnvelope>.unmodifiable(deltaFrames),
    );
  }

  /// Translates a raw `approval.requested` payload into a strict `<= 256 KiB`
  /// paginated `approval.requested` frame (in `controlFrames`).
  HubRoutedFrames translateApprovalRequested({
    required Map<String, Object?> rawApproval,
    required String effectiveNodeId,
    String? envelopeId,
    String? timestamp,
    String? correlationId,
  }) {
    final withNode = Map<String, Object?>.of(rawApproval)
      ..['nodeId'] = effectiveNodeId;
    final shell = HubEnvelopeShell(
      id: envelopeId ?? generateHubMessageId(),
      type: HubMessageType.approvalRequested,
      timestamp: timestamp ?? _clock().toIso8601String(),
      nodeId: effectiveNodeId,
      correlationId: correlationId,
    );
    try {
      final paginated = _projector.buildPaginatedApprovalRequested(
        rawApproval: withNode,
        shell: shell,
      );
      return HubRoutedFrames(
        controlFrames: <HubEnvelope>[shell.wrap(paginated.toJson())],
      );
    } on CatalogProtocolException catch (err) {
      return HubRoutedFrames(
        controlFrames: <HubEnvelope>[
          _buildErrorEnvelope(
            correlationId: correlationId ?? shell.id,
            nodeId: effectiveNodeId,
            code: err.code,
            message: err.message,
          ),
        ],
      );
    }
  }

  /// Handles a `session.entries.page` request against a bounded entry window
  /// without cloning the entire session history (`ADR 0007 §4.3`).
  HubRoutedFrames handleEntriesPageFromWindow({
    required HubEnvelope requestEnvelope,
    required String effectiveNodeId,
    required int totalEntryCount,
    required int windowBaseSeq,
    required List<Map<String, Object?>> windowEntries,
  }) {
    final corr = _requestCorrelationId(requestEnvelope);
    late final SessionEntriesPageRequest req;
    try {
      req = SessionEntriesPageRequest.fromJson(requestEnvelope.payload);
    } on FormatException catch (err) {
      return HubRoutedFrames(
        controlFrames: <HubEnvelope>[
          _buildErrorEnvelope(
            correlationId: corr,
            nodeId: effectiveNodeId,
            code: CatalogErrorCode.invalidPayload,
            message: 'Invalid session.entries.page payload: ${err.message}',
          ),
        ],
      );
    }

    final shell = HubEnvelopeShell(
      id: generateHubMessageId(),
      type: HubMessageType.sessionEntriesPageResult,
      timestamp: _clock().toIso8601String(),
      nodeId: effectiveNodeId,
      correlationId: corr,
    );

    try {
      final result = _projector.buildCatalogEntriesPageFromWindow(
        sessionId: req.sessionId,
        totalEntryCount: totalEntryCount,
        windowBaseSeq: windowBaseSeq,
        windowEntries: windowEntries,
        beforeCursor: req.beforeCursor,
        maxEntries: req.maxEntries,
        shell: shell,
      );
      return HubRoutedFrames(
        pageFrames: <HubEnvelope>[shell.wrap(result.toJson())],
      );
    } on CatalogProtocolException catch (err) {
      return HubRoutedFrames(
        controlFrames: <HubEnvelope>[
          _buildErrorEnvelope(
            correlationId: corr,
            nodeId: effectiveNodeId,
            code: err.code,
            message: err.message,
          ),
        ],
      );
    }
  }

  /// Handles a `session.entry.detail.get` request against a resolved target
  /// source (`EntryDetailSource` or `ApprovalDetailSource`).
  HubRoutedFrames handleEntryDetailGet({
    required HubEnvelope requestEnvelope,
    required String effectiveNodeId,
    required CatalogDetailSource? Function(SessionEntryDetailGetRequest req)
    resolveSource,
    required bool Function(String sessionId) sessionExists,
  }) {
    final corr = _requestCorrelationId(requestEnvelope);
    late final SessionEntryDetailGetRequest req;
    try {
      req = SessionEntryDetailGetRequest.fromJson(requestEnvelope.payload);
    } on FormatException catch (err) {
      return HubRoutedFrames(
        controlFrames: <HubEnvelope>[
          _buildErrorEnvelope(
            correlationId: corr,
            nodeId: effectiveNodeId,
            code: CatalogErrorCode.invalidPayload,
            message: 'Invalid session.entry.detail.get payload: ${err.message}',
          ),
        ],
      );
    }

    final source = resolveSource(req);
    if (source == null) {
      final code = sessionExists(req.sessionId)
          ? CatalogErrorCode.entryNotFound
          : CatalogErrorCode.sessionNotFound;
      return HubRoutedFrames(
        controlFrames: <HubEnvelope>[
          _buildErrorEnvelope(
            correlationId: corr,
            nodeId: effectiveNodeId,
            code: code,
            message: 'Detail target not found (${code.wireName}).',
          ),
        ],
      );
    }

    final shell = HubEnvelopeShell(
      id: generateHubMessageId(),
      type: HubMessageType.sessionEntryDetailResult,
      timestamp: _clock().toIso8601String(),
      nodeId: effectiveNodeId,
      correlationId: corr,
    );

    try {
      final result = _projector.buildEntryDetailPage(
        sessionId: req.sessionId,
        target: req.target,
        source: source,
        kindsFilter: req.kinds,
        cursor: req.cursor,
        ifNoneMatchTag: req.ifNoneMatchTag,
        shell: shell,
      );
      return HubRoutedFrames(
        pageFrames: <HubEnvelope>[shell.wrap(result.toJson())],
      );
    } on CatalogProtocolException catch (err) {
      return HubRoutedFrames(
        controlFrames: <HubEnvelope>[
          _buildErrorEnvelope(
            correlationId: corr,
            nodeId: effectiveNodeId,
            code: err.code,
            message: err.message,
          ),
        ],
      );
    }
  }

  /// Translates a `session.branch.peek.result` payload into strict `<= 256 KiB`
  /// catalog form.
  HubRoutedFrames translateBranchPeekResult({
    required Map<String, Object?> rawPayload,
    required String effectiveNodeId,
    String? envelopeId,
    String? timestamp,
    String? correlationId,
  }) {
    final sessionId = _str(rawPayload['sessionId']);
    final mainlineEpoch = _optInt(rawPayload['mainlineEpoch']) ?? 0;
    final mainlineDelta = _asMapList(rawPayload['mainlineDelta']);
    final siblingSummaries = _asMapList(rawPayload['siblingSummaries']);
    final peerEntries = rawPayload['peerEntries'] is List
        ? _asMapList(rawPayload['peerEntries'])
        : null;

    var projected = _projector.projectBranchPeekResult(
      sessionId: sessionId,
      mainlineEpoch: mainlineEpoch,
      mainlineDelta: mainlineDelta,
      siblingSummaries: siblingSummaries,
      peerEntries: peerEntries,
    );

    final shell = HubEnvelopeShell(
      id: envelopeId ?? generateHubMessageId(),
      type: HubMessageType.sessionBranchPeekResult,
      timestamp: timestamp ?? _clock().toIso8601String(),
      nodeId: effectiveNodeId,
      correlationId: correlationId,
    );

    final curMainline = List<CatalogEntry>.of(projected.mainlineDelta);
    final curPeer = projected.peerEntries == null
        ? null
        : List<CatalogEntry>.of(projected.peerEntries!);

    while (shell.encodedByteLength(projected.toJson()) > kMaxWirePageBytes) {
      if (curPeer != null && curPeer.isNotEmpty) {
        curPeer.removeAt(0);
      } else if (curMainline.isNotEmpty) {
        curMainline.removeAt(0);
      } else {
        return HubRoutedFrames(
          controlFrames: <HubEnvelope>[
            _buildErrorEnvelope(
              correlationId: correlationId ?? shell.id,
              nodeId: effectiveNodeId,
              code: CatalogErrorCode.payloadTooLarge,
              message: 'session.branch.peek.result exceeds 256 KiB.',
            ),
          ],
        );
      }
      projected = CatalogSessionBranchPeekResult(
        sessionId: sessionId,
        mainlineEpoch: mainlineEpoch,
        mainlineDelta: List<CatalogEntry>.unmodifiable(curMainline),
        siblingSummaries: siblingSummaries,
        peerEntries: curPeer == null
            ? null
            : List<CatalogEntry>.unmodifiable(curPeer),
      );
    }

    return HubRoutedFrames(
      pageFrames: <HubEnvelope>[shell.wrap(projected.toJson())],
    );
  }

  _SessionWireSeqState _wireSessionMut(String sessionId) {
    if (!_wireSessions.containsKey(sessionId) &&
        _wireSessions.length >= _kMaxWireSessions) {
      _wireSessions.remove(_wireSessions.keys.first);
    }
    return _wireSessions.putIfAbsent(sessionId, _SessionWireSeqState.new);
  }

  void _enforceThrottleCap() {
    if (_runningThrottle.length >= _kMaxThrottleTrackedEntries) {
      final drop = _runningThrottle.length ~/ 4;
      final keys = _runningThrottle.keys.take(drop).toList(growable: false);
      for (final k in keys) {
        _runningThrottle.remove(k);
      }
    }
  }

  HubEnvelope _emitWireDelta({
    required String sessionId,
    required int coalesceWindowMs,
    required String? nodeId,
    required List<Map<String, Object?>> ops,
    required DateTime now,
    String? idOverride,
    String? timestampOverride,
  }) {
    final ws = _wireSessionMut(sessionId);
    final wireSeq = ws.nextDeltaSeq();
    final payload = CatalogSessionDelta(
      sessionId: sessionId,
      seq: wireSeq,
      coalesceWindowMs: coalesceWindowMs,
      ops: ops,
    );
    final shell = HubEnvelopeShell(
      id: idOverride ?? generateHubMessageId(),
      type: HubMessageType.sessionDelta,
      timestamp: timestampOverride ?? now.toIso8601String(),
      nodeId: nodeId,
    );
    final env = shell.wrap(payload.toJson());
    final wireBytes = utf8.encode(jsonEncode(env.toJson())).length;
    ws.recordEmittedDelta(payload, wireBytes);
    return env;
  }

  ({String entryId, DateTime dueAt})? _checkPreProjectionDefer(
    String sessionId,
    Map<String, Object?> op,
    DateTime now,
  ) {
    final kind = _str(op['op']);
    if (kind == 'tool_call_patch') {
      final entryId = _str(op['entryId']);
      if (entryId.isEmpty) return null;
      final state = _runningThrottle['$sessionId/$entryId'];
      if (state == null || state.category != _TrackedRunningCategory.toolCall) {
        return null;
      }
      final dueAt = state.lastEmittedAt.add(throttleWindow);
      if (!now.isBefore(dueAt)) return null;

      final newStatus = _optStr(op['status']);
      if (newStatus != null && newStatus != state.toolStatus) return null;
      if (op['title'] != null ||
          op['kind'] != null ||
          op['rawInput'] != null) {
        return null;
      }
      if (state.isPortalTool && op['rawOutput'] != null) return null;
      final content = op['content'];
      if (content is List) {
        for (final block in content) {
          if (block is Map && block['type'] == 'diff') return null;
        }
      }
      return (entryId: entryId, dueAt: dueAt);
    }

    if (kind == 'text_append') {
      final entryId = _str(op['entryId']);
      final field = _str(op['field']);
      if (entryId.isEmpty) return null;
      final state = _runningThrottle['$sessionId/$entryId'];
      if (state == null) return null;
      final dueAt = state.lastEmittedAt.add(throttleWindow);
      if (!now.isBefore(dueAt)) return null;
      if (state.category == _TrackedRunningCategory.localShell &&
          (field == 'stdout' || field == 'stderr')) {
        return (entryId: entryId, dueAt: dueAt);
      }
      if (state.category == _TrackedRunningCategory.thought &&
          field == 'text') {
        return (entryId: entryId, dueAt: dueAt);
      }
    }
    return null;
  }

  void _updateRunningThrottleFromCatalogOp(
    String sessionId,
    Map<String, Object?> op,
    DateTime now,
  ) {
    final kind = _str(op['op']);
    if (kind == 'entry_append' || kind == 'entry_update') {
      final entry = _asMap(op['entry']);
      final entryType = _str(entry['type']);
      final id = _str(entry['id']);
      if (id.isEmpty) return;
      final key = '$sessionId/$id';
      if (entryType == 'tool_call') {
        final status = _str(entry['status']);
        if (_isRunningToolStatus(status)) {
          _enforceThrottleCap();
          _runningThrottle[key] = _RunningEntryThrottleState(
            category: _TrackedRunningCategory.toolCall,
            toolStatus: status,
            isPortalTool:
                entry['portal'] != null ||
                isPortalToolName(_optStr(entry['toolName'])),
            lastEmittedAt: now,
          );
        } else {
          _runningThrottle.remove(key);
          _pendingDirty.remove(key);
        }
      } else if (entryType == 'thought') {
        if (entry['completedAt'] == null) {
          _enforceThrottleCap();
          _runningThrottle[key] = _RunningEntryThrottleState(
            category: _TrackedRunningCategory.thought,
            lastEmittedAt: now,
          );
        } else {
          _runningThrottle.remove(key);
          _pendingDirty.remove(key);
        }
      } else if (entryType == 'local_shell') {
        if (entry['isRunning'] == true && entry['exitCode'] == null) {
          _enforceThrottleCap();
          _runningThrottle[key] = _RunningEntryThrottleState(
            category: _TrackedRunningCategory.localShell,
            lastEmittedAt: now,
          );
        } else {
          _runningThrottle.remove(key);
          _pendingDirty.remove(key);
        }
      }
      return;
    }

    if (kind == 'tool_call_patch') {
      final eid = _str(op['entryId']);
      if (eid.isEmpty) return;
      final key = '$sessionId/$eid';
      final effStatus = _optStr(op['status']) ?? 'in_progress';
      if (_isRunningToolStatus(effStatus)) {
        final prevPortal = _runningThrottle[key]?.isPortalTool ?? false;
        _enforceThrottleCap();
        _runningThrottle[key] = _RunningEntryThrottleState(
          category: _TrackedRunningCategory.toolCall,
          toolStatus: effStatus,
          isPortalTool:
              prevPortal ||
              op['portal'] != null ||
              isPortalToolName(_optStr(op['toolName'])),
          lastEmittedAt: now,
        );
      } else {
        _runningThrottle.remove(key);
        _pendingDirty.remove(key);
      }
      return;
    }

    if (kind == 'thought_patch') {
      final eid = _str(op['entryId']);
      if (eid.isEmpty) return;
      final key = '$sessionId/$eid';
      if (op['completedAt'] == null) {
        _enforceThrottleCap();
        _runningThrottle[key] = _RunningEntryThrottleState(
          category: _TrackedRunningCategory.thought,
          lastEmittedAt: now,
        );
      } else {
        _runningThrottle.remove(key);
        _pendingDirty.remove(key);
      }
      return;
    }

    if (kind == 'local_shell_patch') {
      final eid = _str(op['entryId']);
      if (eid.isEmpty) return;
      final key = '$sessionId/$eid';
      if (op['isRunning'] == true && op['exitCode'] == null) {
        _enforceThrottleCap();
        _runningThrottle[key] = _RunningEntryThrottleState(
          category: _TrackedRunningCategory.localShell,
          lastEmittedAt: now,
        );
      } else {
        _runningThrottle.remove(key);
        _pendingDirty.remove(key);
      }
      return;
    }

    if (kind == 'entry_finalize') {
      final eid = _str(op['entryId']);
      if (eid.isEmpty) return;
      final key = '$sessionId/$eid';
      _runningThrottle.remove(key);
      _pendingDirty.remove(key);
    }
  }

  String? _rawOpEntryId(Map<String, Object?> op) {
    final kind = _str(op['op']);
    if (kind == 'entry_append') {
      return _optStr(_asMap(op['entry'])['id']);
    }
    if (kind == 'entry_update' ||
        kind == 'text_append' ||
        kind == 'entry_finalize' ||
        kind == 'tool_call_patch') {
      return _optStr(op['entryId']);
    }
    return null;
  }

  String _requestCorrelationId(HubEnvelope env) {
    final corr = env.correlationId?.trim();
    if (corr != null && corr.isNotEmpty) return corr;
    return env.id;
  }

  HubEnvelope _buildErrorEnvelope({
    required String correlationId,
    required String nodeId,
    required CatalogErrorCode code,
    required String message,
  }) => HubEnvelope(
    type: HubMessageType.error,
    nodeId: nodeId,
    correlationId: correlationId,
    payload: <String, Object?>{
      'code': code.wireName,
      'message': message,
      'retryable': code.retryable,
    },
  );
}

/// Bounded outbound WebSocket frame scheduler (`maxQueuedFrames == 256`)
/// ensuring urgent control frames preempt bulk traffic while same-session
/// `session.delta` frames strictly emit AFTER any queued `session.snapshot`
/// for the same session without blocking other sessions (`ADR 0007 §4.4`).
final class HubOutboundFrameScheduler {
  HubOutboundFrameScheduler({this.maxQueuedFrames = 256})
    : assert(maxQueuedFrames > 0);

  final int maxQueuedFrames;

  final Queue<HubEnvelope> _controlQueue = Queue<HubEnvelope>();
  final Queue<HubEnvelope> _dataQueue = Queue<HubEnvelope>();
  final Map<String, int> _pendingSnapshotsBySession = <String, int>{};
  final Map<String, Queue<HubEnvelope>> _heldDeltasBySession =
      <String, Queue<HubEnvelope>>{};

  int get queuedCount =>
      _controlQueue.length +
      _dataQueue.length +
      _heldDeltasBySession.values.fold<int>(0, (s, q) => s + q.length);

  bool get isEmpty => queuedCount == 0;

  void enqueueControl(HubEnvelope env) {
    _controlQueue.addLast(env);
  }

  void enqueueRouted(HubRoutedFrames routed) {
    for (final c in routed.controlFrames) {
      enqueueControl(c);
    }
    for (final p in routed.pageFrames) {
      enqueuePage(p);
    }
    for (final d in routed.deltaFrames) {
      enqueueDelta(d);
    }
  }

  void enqueuePage(HubEnvelope env) {
    if (queuedCount >= maxQueuedFrames) {
      _evictOldestBulk();
    }
    if (env.type == HubMessageType.sessionSnapshot) {
      final sid = _snapshotSessionId(env);
      if (sid != null) {
        _pendingSnapshotsBySession[sid] =
            (_pendingSnapshotsBySession[sid] ?? 0) + 1;
      }
    }
    _dataQueue.addLast(env);
  }

  void enqueueDelta(HubEnvelope env) {
    final sid = _optStr(env.payload['sessionId']);
    if (sid != null && (_pendingSnapshotsBySession[sid] ?? 0) > 0) {
      if (queuedCount >= maxQueuedFrames) {
        _evictOldestBulk();
      }
      _heldDeltasBySession.putIfAbsent(sid, Queue<HubEnvelope>.new).addLast(env);
      return;
    }
    if (queuedCount >= maxQueuedFrames) {
      _evictOldestBulk();
    }
    _dataQueue.addLast(env);
  }

  /// Dequeues the next frame respecting control preemption and same-session
  /// snapshot-before-delta ordering.
  HubEnvelope? dequeueNext() {
    if (_controlQueue.isNotEmpty) {
      return _controlQueue.removeFirst();
    }
    if (_dataQueue.isEmpty) return null;
    final next = _dataQueue.removeFirst();
    if (next.type == HubMessageType.sessionSnapshot) {
      final sid = _snapshotSessionId(next);
      if (sid != null) {
        final remaining = (_pendingSnapshotsBySession[sid] ?? 1) - 1;
        if (remaining <= 0) {
          _pendingSnapshotsBySession.remove(sid);
          final held = _heldDeltasBySession.remove(sid);
          if (held != null) {
            while (held.isNotEmpty) {
              _dataQueue.addLast(held.removeFirst());
            }
          }
        } else {
          _pendingSnapshotsBySession[sid] = remaining;
        }
      }
    }
    return next;
  }

  /// Drains all queued frames in exact wire emission order.
  List<HubEnvelope> drainAll() {
    final out = <HubEnvelope>[];
    while (true) {
      final next = dequeueNext();
      if (next == null) break;
      out.add(next);
    }
    return out;
  }

  void clear() {
    _controlQueue.clear();
    _dataQueue.clear();
    _pendingSnapshotsBySession.clear();
    _heldDeltasBySession.clear();
  }

  void _evictOldestBulk() {
    if (_dataQueue.isNotEmpty) {
      final removed = _dataQueue.removeFirst();
      if (removed.type == HubMessageType.sessionSnapshot) {
        final sid = _snapshotSessionId(removed);
        if (sid != null) {
          final remaining = (_pendingSnapshotsBySession[sid] ?? 1) - 1;
          if (remaining <= 0) {
            _pendingSnapshotsBySession.remove(sid);
            final held = _heldDeltasBySession.remove(sid);
            if (held != null) {
              while (held.isNotEmpty) {
                _dataQueue.addLast(held.removeFirst());
              }
            }
          } else {
            _pendingSnapshotsBySession[sid] = remaining;
          }
        }
      }
    }
  }

  String? _snapshotSessionId(HubEnvelope env) {
    final header = env.payload['header'];
    if (header is Map) {
      final id = header['id'];
      if (id is String && id.isNotEmpty) return id;
    }
    return _optStr(env.payload['sessionId']);
  }
}
