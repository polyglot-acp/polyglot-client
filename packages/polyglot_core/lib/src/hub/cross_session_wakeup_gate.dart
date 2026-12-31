import 'dart:math';

import 'package:meta/meta.dart';

/// Decision returned by [CrossSessionWakeupGate.evaluateIncomingChildCompleted].
enum WakeupGateDecision {
  /// Deliver wakeup to parent session (`notifyParentOnComplete: true` preserved).
  deliver,

  /// A synchronous `waitForTurn=true` call is still awaiting this dispatch;
  /// park the completion payload and suppress wakeup for now while still
  /// allowing `backgroundTasks` UI badges to settle.
  park,

  /// Suppress wakeup because the `dispatchId` was already consumed (First-Wins)
  /// or `childTurnIndex` is older than/equal to the parent's monotonic observed
  /// child-turn watermark (`PLG-44`).
  suppress,
}

/// Result of evaluating an inbound `orchestration.child_completed` payload
/// through [CrossSessionWakeupGate].
@immutable
final class WakeupGateEvaluation {
  const WakeupGateEvaluation({
    required this.decision,
    required this.payload,
  });

  final WakeupGateDecision decision;

  /// Payload safe to forward to the local `acpd-core` engine. When [decision]
  /// is [WakeupGateDecision.park] or [WakeupGateDecision.suppress],
  /// `notifyParentOnComplete` is rewritten to `false` so `backgroundTasks`
  /// chips still settle without double-waking the parent LLM.
  final Map<String, Object?> payload;

  bool get shouldWakeParent => decision == WakeupGateDecision.deliver;
}

enum _DispatchState { syncWaiting, asyncHandover, consumed }

final class _TrackedDispatch {
  _TrackedDispatch({
    required this.dispatchId,
    required this.parentSessionId,
    required this.childNodeId,
    required this.childSessionId,
    required this.state,
  });

  final String dispatchId;
  final String parentSessionId;
  String childNodeId;
  String? childSessionId;
  _DispatchState state;
  Map<String, Object?>? parkedPayload;
}

/// Caller-side host wakeup deduplication gate enforcing First-Wins `dispatchId`
/// consumption and per-child monotonic completed-turn watermarks (`PLG-44`).
///
/// Shared symmetrically by Desktop and Mobile hosts so cross-device symmetric
/// orchestration requires zero server-side state and stays compatible with
/// future LAN / P2P / Relay transports (`PLG-41`).
///
/// Bounded in-memory capacity (`maxTrackedDispatches` / `maxTrackedWatermarks`)
/// prevents unbounded cache growth across long-lived host processes (`ADR 0015`).
final class CrossSessionWakeupGate {
  CrossSessionWakeupGate({
    this.maxTrackedDispatches = defaultMaxTrackedDispatches,
    this.maxTrackedWatermarks = defaultMaxTrackedWatermarks,
  }) : assert(maxTrackedDispatches > 0),
       assert(maxTrackedWatermarks > 0);

  /// Memory bound: caps tracked outbound/consumed `dispatchId` records.
  static const int defaultMaxTrackedDispatches = 512;

  /// Memory bound: caps tracked `(parent, childNode, childSession)` watermarks.
  static const int defaultMaxTrackedWatermarks = 256;

  final int maxTrackedDispatches;
  final int maxTrackedWatermarks;

  final Map<String, _TrackedDispatch> _dispatches =
      <String, _TrackedDispatch>{};
  final Map<String, ({int epoch, int turn})> _maxObservedCompletedTurn =
      <String, ({int epoch, int turn})>{};

  int get trackedDispatchCount => _dispatches.length;
  int get trackedWatermarkCount => _maxObservedCompletedTurn.length;

  /// Generates a unique per-dispatch ID (`disp_<16 hex>`).
  static String generateDispatchId() {
    final rng = Random.secure();
    final buf = StringBuffer('disp_');
    for (var i = 0; i < 8; i++) {
      buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  /// Computes the highest **settled** mainline turn index observed from a
  /// `polyglot_read_session` snapshot.
  ///
  /// When [status] is actively executing (`running`, `connecting`,
  /// `needs_permission`, `busy`), the latest turn (`totalTurns`) is still in
  /// flight, so only `totalTurns - 1` completed turns have been observed;
  /// mid-turn progress peeks therefore never swallow the upcoming completion
  /// wakeup for the active turn.
  static int computeObservedCompletedTurn({
    required int totalTurns,
    String? status,
  }) {
    if (totalTurns <= 0) return 0;
    final normalized = (status ?? '').trim().toLowerCase();
    final isActive =
        normalized == 'running' ||
        normalized == 'connecting' ||
        normalized == 'needs_permission' ||
        normalized == 'needspermission' ||
        normalized == 'busy';
    return isActive ? (totalTurns > 1 ? totalTurns - 1 : 0) : totalTurns;
  }

  /// Registers an outbound cross-session dispatch **before** sending it over
  /// the wire so racing `orchestration.child_completed` pushes cannot beat a
  /// synchronous `waitForTurn=true` reply.
  void registerDispatch({
    required String dispatchId,
    required String parentSessionId,
    String? childNodeId,
    String? childSessionId,
    required bool waitForTurn,
  }) {
    final did = dispatchId.trim();
    final parentSid = parentSessionId.trim();
    if (did.isEmpty || parentSid.isEmpty) return;
    if (_dispatches.containsKey(did)) return;

    final cleanChildSid = childSessionId?.trim();
    _putDispatch(
      did,
      _TrackedDispatch(
        dispatchId: did,
        parentSessionId: parentSid,
        childNodeId: (childNodeId ?? '').trim(),
        childSessionId:
            (cleanChildSid != null && cleanChildSid.isNotEmpty)
                ? cleanChildSid
                : null,
        state: waitForTurn
            ? _DispatchState.syncWaiting
            : _DispatchState.asyncHandover,
      ),
    );
  }

  /// Removes an unused `syncWaiting` or `asyncHandover` registration when the
  /// target explicitly rejected the dispatch before scheduling a turn (e.g.
  /// `409 target_busy` or `403 denied`), avoiding stale `syncWaiting` leaks.
  void cancelPendingDispatch(String dispatchId) {
    final did = dispatchId.trim();
    if (did.isEmpty) return;
    final tracked = _dispatches[did];
    if (tracked != null &&
        tracked.state != _DispatchState.consumed &&
        tracked.parkedPayload == null) {
      _dispatches.remove(did);
    }
  }

  /// Settles a synchronous `waitForTurn=true` dispatch once the RPC returns or
  /// times out.
  ///
  /// - When [completed] is `true`, atomically consumes [dispatchId] (discarding
  ///   any parked racing `child_completed`) and advances the monotonic
  ///   `(mainlineEpoch, turnIndex)` watermark when [observedTurnIndex] is positive.
  /// - When [completed] is `false` (timed out or transport error while the
  ///   child may still be running), transitions `syncWaiting -> asyncHandover`.
  ///   If an asynchronous `child_completed` already arrived and was parked
  ///   during the race window, evaluates it once and returns the deliverable
  ///   payload so the caller host can immediately forward it to `acpd-core`.
  Map<String, Object?>? completeSyncDispatch({
    required String dispatchId,
    required bool completed,
    String? childNodeId,
    String? childSessionId,
    int? observedMainlineEpoch,
    int? observedTurnIndex,
  }) {
    final did = dispatchId.trim();
    if (did.isEmpty) return null;
    final tracked = _dispatches[did];
    final parkedRaw = tracked?.parkedPayload;
    final parkedSourceNode = parkedRaw != null
        ? _trimmedString(parkedRaw['sourceNodeId'])
        : '';
    final parkedEpochRaw = parkedRaw?['childMainlineEpoch'];
    final parkedEpoch = parkedEpochRaw is num ? parkedEpochRaw.toInt() : null;
    final effectiveNode =
        (childNodeId != null && childNodeId.trim().isNotEmpty)
        ? childNodeId.trim()
        : (parkedSourceNode.isNotEmpty
              ? parkedSourceNode
              : (tracked?.childNodeId ?? ''));
    final cleanChildSid =
        (childSessionId != null && childSessionId.trim().isNotEmpty)
        ? childSessionId.trim()
        : tracked?.childSessionId;

    if (completed) {
      if (tracked != null) {
        tracked.state = _DispatchState.consumed;
        tracked.parkedPayload = null;
        if (effectiveNode.isNotEmpty) tracked.childNodeId = effectiveNode;
        if (cleanChildSid != null) tracked.childSessionId = cleanChildSid;
        if (cleanChildSid != null &&
            observedTurnIndex != null &&
            observedTurnIndex > 0) {
          recordObservation(
            parentSessionId: tracked.parentSessionId,
            childNodeId: effectiveNode,
            childSessionId: cleanChildSid,
            observedMainlineEpoch: observedMainlineEpoch ?? parkedEpoch ?? 0,
            observedTurnIndex: observedTurnIndex,
          );
        }
      } else {
        _putDispatch(
          did,
          _TrackedDispatch(
            dispatchId: did,
            parentSessionId: '',
            childNodeId: effectiveNode,
            childSessionId: cleanChildSid,
            state: _DispatchState.consumed,
          ),
        );
      }
      return null;
    }

    if (tracked == null) return null;
    if (tracked.state == _DispatchState.consumed) return null;
    if (effectiveNode.isNotEmpty) tracked.childNodeId = effectiveNode;
    if (cleanChildSid != null) tracked.childSessionId = cleanChildSid;

    final parked = tracked.parkedPayload;
    tracked.parkedPayload = null;
    tracked.state = _DispatchState.asyncHandover;
    if (parked != null) {
      final eval = evaluateIncomingChildCompleted(
        parked,
        defaultChildNodeId: effectiveNode,
      );
      if (eval.decision == WakeupGateDecision.deliver) {
        return eval.payload;
      }
    }
    return null;
  }

  /// Monotonically advances the highest settled `(mainlineEpoch, turnIndex)`
  /// watermark that [parentSessionId] has observed for
  /// `(childNodeId, childSessionId)`.
  void recordObservation({
    required String parentSessionId,
    required String childNodeId,
    required String childSessionId,
    int observedMainlineEpoch = 0,
    required int observedTurnIndex,
  }) {
    final parentSid = parentSessionId.trim();
    final childSid = childSessionId.trim();
    if (parentSid.isEmpty || childSid.isEmpty || observedTurnIndex <= 0) {
      return;
    }
    final epoch = observedMainlineEpoch < 0 ? 0 : observedMainlineEpoch;
    final key = _watermarkKey(parentSid, childNodeId.trim(), childSid);
    final prev = _maxObservedCompletedTurn[key];
    if (prev != null) {
      final next =
          (epoch > prev.epoch ||
              (epoch == prev.epoch && observedTurnIndex > prev.turn))
          ? (epoch: epoch, turn: observedTurnIndex)
          : prev;
      // Refresh LRU recency so hot long-lived child watermarks are not evicted first.
      _maxObservedCompletedTurn.remove(key);
      _maxObservedCompletedTurn[key] = next;
      return;
    }
    _maxObservedCompletedTurn[key] = (epoch: epoch, turn: observedTurnIndex);
    while (_maxObservedCompletedTurn.length > maxTrackedWatermarks) {
      _maxObservedCompletedTurn.remove(_maxObservedCompletedTurn.keys.first);
    }
  }

  /// Evaluates an inbound `orchestration.child_completed` payload at the
  /// parent host boundary before forwarding into local `acpd-core`.
  WakeupGateEvaluation evaluateIncomingChildCompleted(
    Map<String, Object?> payload, {
    String? defaultChildNodeId,
  }) {
    final wantsWakeup = payload['notifyParentOnComplete'] == true;
    if (!wantsWakeup) {
      return WakeupGateEvaluation(
        decision: WakeupGateDecision.deliver,
        payload: payload,
      );
    }

    final parentSid = _trimmedString(payload['parentSessionId']);
    final childSid = _trimmedString(payload['childSessionId']);
    final rawSourceNode = _trimmedString(payload['sourceNodeId']);
    final effectiveNode = rawSourceNode.isNotEmpty
        ? rawSourceNode
        : (defaultChildNodeId ?? '').trim();
    final dispatchId = _trimmedString(payload['dispatchId']);
    final rawTurnIdx = payload['childTurnIndex'];
    final childTurnIndex = rawTurnIdx is num ? rawTurnIdx.toInt() : null;
    final rawEpoch = payload['childMainlineEpoch'];
    final childMainlineEpoch =
        rawEpoch is num && rawEpoch.toInt() >= 0 ? rawEpoch.toInt() : 0;

    // 1. Primary First-Wins check by `dispatchId`.
    _TrackedDispatch? tracked =
        dispatchId.isNotEmpty ? _dispatches[dispatchId] : null;

    // Backwards-compatible fallback when a pre-PLG-44 remote node omits
    // `dispatchId`: match ONLY an active `syncWaiting` entry targeting this
    // exact `(parentSessionId, childNodeId, childSessionId)` (never wildcard
    // `null` childSessionId so unrelated existing children cannot be hijacked).
    if (tracked == null &&
        dispatchId.isEmpty &&
        parentSid.isNotEmpty &&
        childSid.isNotEmpty) {
      for (final candidate in _dispatches.values) {
        if (candidate.state != _DispatchState.syncWaiting) continue;
        if (candidate.parentSessionId != parentSid) continue;
        final nodeMatches =
            candidate.childNodeId.isEmpty ||
            effectiveNode.isEmpty ||
            candidate.childNodeId == effectiveNode;
        final sessionMatches =
            candidate.childSessionId != null &&
            candidate.childSessionId == childSid;
        if (nodeMatches && sessionMatches) {
          tracked = candidate;
          break;
        }
      }
    }

    if (tracked != null) {
      switch (tracked.state) {
        case _DispatchState.syncWaiting:
          tracked.parkedPayload = Map<String, Object?>.of(payload);
          return WakeupGateEvaluation(
            decision: WakeupGateDecision.park,
            payload: _withoutWakeup(payload),
          );
        case _DispatchState.consumed:
          return WakeupGateEvaluation(
            decision: WakeupGateDecision.suppress,
            payload: _withoutWakeup(payload),
          );
        case _DispatchState.asyncHandover:
          break;
      }
    }

    // 2. Monotonic `(mainlineEpoch, childTurnIndex)` watermark check.
    if (parentSid.isNotEmpty &&
        childSid.isNotEmpty &&
        childTurnIndex != null &&
        childTurnIndex > 0) {
      final key = _watermarkKey(parentSid, effectiveNode, childSid);
      final seen = _maxObservedCompletedTurn[key];
      if (seen != null &&
          (childMainlineEpoch < seen.epoch ||
              (childMainlineEpoch == seen.epoch &&
                  childTurnIndex <= seen.turn))) {
        _markConsumed(
          dispatchId: dispatchId,
          tracked: tracked,
          parentSessionId: parentSid,
          childNodeId: effectiveNode,
          childSessionId: childSid,
        );
        return WakeupGateEvaluation(
          decision: WakeupGateDecision.suppress,
          payload: _withoutWakeup(payload),
        );
      }
    }

    // 3. First-Wins winner: atomically consume `dispatchId` and advance watermark.
    _markConsumed(
      dispatchId: dispatchId,
      tracked: tracked,
      parentSessionId: parentSid,
      childNodeId: effectiveNode,
      childSessionId: childSid,
    );
    if (parentSid.isNotEmpty &&
        childSid.isNotEmpty &&
        childTurnIndex != null &&
        childTurnIndex > 0) {
      recordObservation(
        parentSessionId: parentSid,
        childNodeId: effectiveNode,
        childSessionId: childSid,
        observedMainlineEpoch: childMainlineEpoch,
        observedTurnIndex: childTurnIndex,
      );
    }
    return WakeupGateEvaluation(
      decision: WakeupGateDecision.deliver,
      payload: payload,
    );
  }

  void clear() {
    _dispatches.clear();
    _maxObservedCompletedTurn.clear();
  }

  void _markConsumed({
    required String dispatchId,
    required _TrackedDispatch? tracked,
    required String parentSessionId,
    required String childNodeId,
    required String childSessionId,
  }) {
    if (tracked != null) {
      tracked.state = _DispatchState.consumed;
      tracked.parkedPayload = null;
      return;
    }
    if (dispatchId.isNotEmpty) {
      _putDispatch(
        dispatchId,
        _TrackedDispatch(
          dispatchId: dispatchId,
          parentSessionId: parentSessionId,
          childNodeId: childNodeId,
          childSessionId: childSessionId.isNotEmpty ? childSessionId : null,
          state: _DispatchState.consumed,
        ),
      );
    }
  }

  void _putDispatch(String dispatchId, _TrackedDispatch entry) {
    _dispatches.remove(dispatchId);
    _dispatches[dispatchId] = entry;
    while (_dispatches.length > maxTrackedDispatches) {
      final victim = _selectEvictionCandidate();
      if (victim == null) break;
      _dispatches.remove(victim);
    }
  }

  /// Preferentially evicts oldest `consumed` entries, then oldest
  /// `asyncHandover`, and only evicts active `syncWaiting` waiters as a last
  /// resort so long-running `waitForTurn=true` calls are not evicted by churn.
  String? _selectEvictionCandidate() {
    String? oldestAsync;
    for (final entry in _dispatches.entries) {
      if (entry.value.state == _DispatchState.consumed) {
        return entry.key;
      }
      if (oldestAsync == null &&
          entry.value.state == _DispatchState.asyncHandover) {
        oldestAsync = entry.key;
      }
    }
    return oldestAsync ??
        (_dispatches.isNotEmpty ? _dispatches.keys.first : null);
  }

  static Map<String, Object?> _withoutWakeup(Map<String, Object?> payload) =>
      Map<String, Object?>.of(payload)..['notifyParentOnComplete'] = false;

  static String _watermarkKey(
    String parentSessionId,
    String childNodeId,
    String childSessionId,
  ) => '$parentSessionId::$childNodeId::$childSessionId';

  static String _trimmedString(Object? value) =>
      value is String ? value.trim() : '';
}
