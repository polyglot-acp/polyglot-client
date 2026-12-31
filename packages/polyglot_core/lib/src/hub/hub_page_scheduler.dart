import 'dart:async';

import 'package:meta/meta.dart';

import 'hub_catalog_types.dart';

/// Priority lanes for the connection-wide single-flight page scheduler
/// (`ADR 0007 §2.4, §4.3`).
///
/// Higher enum index = lower priority (0 is highest).
enum HubPagePriority {
  /// Active session initial snapshot or resync.
  activeSnapshot,

  /// Expanded card on-demand detail page (`session.entry.detail.get`).
  activeEntryDetail,

  /// Active session backward scroll page (`session.entries.page`).
  activeHistoryPage,

  /// Background or secondary session reconnect / backfill.
  backgroundResync,
}

/// Exception thrown when a scheduled page request exceeds the 15 s per-page
/// deadline without auto-retrying (`ADR 0007 §2.4`).
final class HubPageTimeoutException implements Exception {
  const HubPageTimeoutException({
    required this.requestId,
    required this.sessionId,
    required this.deadline,
    required this.message,
  });

  final String requestId;
  final String sessionId;
  final Duration deadline;
  final String message;

  @override
  String toString() =>
      'HubPageTimeoutException(requestId=$requestId, session=$sessionId, '
      'deadline=${deadline.inSeconds}s): $message';
}

/// Exception thrown when a queued or in-flight page request is cancelled due to
/// session close, unsubscribe, disconnect, or scheduler disposal.
final class HubPageCancelledException implements Exception {
  const HubPageCancelledException(this.reason);

  final String reason;

  @override
  String toString() => 'HubPageCancelledException: $reason';
}

/// Snapshot of scheduler telemetry for diagnostics and behavioral tests.
@immutable
final class HubPageSchedulerStats {
  const HubPageSchedulerStats({
    required this.inFlightCount,
    required this.queuedCount,
    required this.activeRequestId,
    required this.activeSessionId,
    required this.ignoredLateResponseCount,
  });

  final int inFlightCount;
  final int queuedCount;
  final String? activeRequestId;
  final String? activeSessionId;
  final int ignoredLateResponseCount;
}

final class _ScheduledPageTask {
  _ScheduledPageTask({
    required this.requestId,
    required this.sessionId,
    required this.priority,
    required this.sequence,
    required this.deadline,
    required this.onDispatch,
    required this.completer,
  });

  final String requestId;
  final String sessionId;
  final HubPagePriority priority;
  final int sequence;
  final Duration deadline;
  final void Function(String requestId) onDispatch;
  final Completer<Object?> completer;

  Timer? timer;
  bool settled = false;
}

/// Connection-wide single-flight scheduler (`maxConcurrent == 1`) governing all
/// bulk page requests (`session.snapshot`, `session.entries.page`,
/// `session.entry.detail.get`) across every session sharing one Hub WebSocket
/// connection (`ADR 0007 §2.4, §4.3`).
///
/// Enforced invariants:
/// 1. At most **1** bulk page request is in flight across the entire connection
///    at any moment.
/// 2. The single-flight slot is released **once and only once** on whichever
///    occurs first:
///    - matching result (`completeByRequestId`)
///    - matching error (`failByRequestId`)
///    - per-page deadline expiry (default `15 s`, zero automatic retry)
///    - WebSocket disconnect (`onDisconnected`)
///    - session close / unsubscribe (`cancelSession`) or explicit request
///      cancellation (`cancelRequest`)
/// 3. Late responses arriving after timeout/cancellation are matched strictly by
///    `requestId`, silently dropped, and **never** release or corrupt a
///    subsequent in-flight request's slot.
final class HubPageScheduler {
  HubPageScheduler({
    this.defaultDeadline = kPerPageDeadline,
    this.maxQueuedRequests = 256,
  }) : assert(defaultDeadline > Duration.zero),
       assert(maxQueuedRequests > 0);

  final Duration defaultDeadline;
  final int maxQueuedRequests;

  final List<_ScheduledPageTask> _queue = <_ScheduledPageTask>[];
  _ScheduledPageTask? _inFlight;
  int _nextSequence = 0;
  int _ignoredLateResponseCount = 0;
  bool _disposed = false;

  HubPageSchedulerStats get stats => HubPageSchedulerStats(
    inFlightCount: _inFlight == null ? 0 : 1,
    queuedCount: _queue.length,
    activeRequestId: _inFlight?.requestId,
    activeSessionId: _inFlight?.sessionId,
    ignoredLateResponseCount: _ignoredLateResponseCount,
  );

  bool get hasInFlight => _inFlight != null;

  int get queuedCount => _queue.length;

  /// Enqueues a single-flight page request bound to [requestId] and [sessionId].
  ///
  /// When the slot becomes free, [onDispatch] is called synchronously with
  /// [requestId] to transmit the request envelope. If [onDispatch] throws, the
  /// slot is released immediately and the returned future fails with that error.
  ///
  /// Callers resolve the in-flight request via [completeByRequestId] or
  /// [failByRequestId] when the correlated wire frame arrives.
  Future<T> schedule<T>({
    required String requestId,
    required String sessionId,
    required HubPagePriority priority,
    required void Function(String requestId) onDispatch,
    Duration? deadline,
  }) {
    if (_disposed) {
      return Future<T>.error(
        const HubPageCancelledException('Page scheduler disposed.'),
      );
    }
    if (requestId.isEmpty) {
      return Future<T>.error(
        ArgumentError.value(requestId, 'requestId', 'Must be non-empty'),
      );
    }
    if (_queue.length >= maxQueuedRequests) {
      return Future<T>.error(
        const HubPageCancelledException(
          'Page scheduler queue capacity exceeded.',
        ),
      );
    }

    final task = _ScheduledPageTask(
      requestId: requestId,
      sessionId: sessionId,
      priority: priority,
      sequence: _nextSequence++,
      deadline: deadline ?? defaultDeadline,
      onDispatch: onDispatch,
      completer: Completer<Object?>(),
    );

    _insertByPriority(task);
    _pump();

    return task.completer.future.then((value) => value as T);
  }

  /// Resolves the active in-flight request matching [requestId] and advances the
  /// queue.
  ///
  /// Returns `true` if [requestId] matched the currently active in-flight
  /// request, or `false` if the response was late/unmatched (in which case it
  /// is dropped without releasing any other request's slot).
  bool completeByRequestId(String requestId, Object? result) {
    final active = _inFlight;
    if (active == null || active.requestId != requestId) {
      _ignoredLateResponseCount++;
      return false;
    }
    _settleInFlight(active, result: result, hasError: false);
    return true;
  }

  /// Fails the active in-flight request matching [requestId] and advances the
  /// queue.
  ///
  /// Returns `true` if [requestId] matched the currently active in-flight
  /// request, or `false` if late/unmatched.
  bool failByRequestId(
    String requestId,
    Object error, [
    StackTrace? stackTrace,
  ]) {
    final active = _inFlight;
    if (active == null || active.requestId != requestId) {
      _ignoredLateResponseCount++;
      return false;
    }
    _settleInFlight(
      active,
      error: error,
      stackTrace: stackTrace,
      hasError: true,
    );
    return true;
  }

  /// Cancels a specific queued or in-flight request by [requestId].
  ///
  /// If [requestId] is currently in flight, releases the single-flight slot
  /// immediately and pumps the next queued request.
  bool cancelRequest(String requestId, {String reason = 'Request cancelled.'}) {
    final active = _inFlight;
    if (active != null && active.requestId == requestId) {
      _settleInFlight(
        active,
        error: HubPageCancelledException(reason),
        hasError: true,
      );
      return true;
    }
    final idx = _queue.indexWhere((t) => t.requestId == requestId);
    if (idx < 0) return false;
    final removed = _queue.removeAt(idx);
    _settleQueuedError(removed, HubPageCancelledException(reason));
    return true;
  }

  /// Cancels every queued and in-flight request belonging to [sessionId]
  /// (e.g., on session close or unsubscribe).
  ///
  /// Releases the single-flight slot if [sessionId] held it and immediately
  /// starts the next request from another session.
  int cancelSession(
    String sessionId, {
    String reason = 'Session closed or unsubscribed.',
  }) {
    var cancelled = 0;
    final err = HubPageCancelledException(reason);

    for (var i = _queue.length - 1; i >= 0; i--) {
      if (_queue[i].sessionId == sessionId) {
        final removed = _queue.removeAt(i);
        _settleQueuedError(removed, err);
        cancelled++;
      }
    }

    final active = _inFlight;
    if (active != null && active.sessionId == sessionId) {
      cancelled++;
      _settleInFlight(active, error: err, hasError: true);
    }
    return cancelled;
  }

  /// Cancels the in-flight request and every queued request when the underlying
  /// Hub WebSocket disconnects, releasing the single-flight slot cleanly.
  int onDisconnected({String reason = 'Hub WebSocket disconnected.'}) {
    final err = HubPageCancelledException(reason);
    var cancelled = 0;

    final queued = List<_ScheduledPageTask>.of(_queue);
    _queue.clear();
    for (final task in queued) {
      _settleQueuedError(task, err);
      cancelled++;
    }

    final active = _inFlight;
    if (active != null) {
      cancelled++;
      _settleInFlight(active, error: err, hasError: true, pumpNext: false);
    }
    return cancelled;
  }

  /// Disposes the scheduler and fails all pending requests.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    onDisconnected(reason: 'Page scheduler disposed.');
  }

  void _insertByPriority(_ScheduledPageTask task) {
    var insertAt = _queue.length;
    for (var i = 0; i < _queue.length; i++) {
      final cur = _queue[i];
      if (task.priority.index < cur.priority.index) {
        insertAt = i;
        break;
      }
    }
    _queue.insert(insertAt, task);
  }

  void _pump() {
    while (!_disposed && _inFlight == null && _queue.isNotEmpty) {
      final next = _queue.removeAt(0);
      if (next.settled) continue;

      _inFlight = next;
      next.timer = Timer(next.deadline, () {
        if (!identical(_inFlight, next) || next.settled) return;
        _settleInFlight(
          next,
          error: HubPageTimeoutException(
            requestId: next.requestId,
            sessionId: next.sessionId,
            deadline: next.deadline,
            message:
                'Page request ${next.requestId} timed out after '
                '${next.deadline.inSeconds}s.',
          ),
          hasError: true,
        );
      });

      try {
        next.onDispatch(next.requestId);
      } catch (err, st) {
        if (identical(_inFlight, next) && !next.settled) {
          _settleInFlight(next, error: err, stackTrace: st, hasError: true);
        }
      }
    }
  }

  void _settleInFlight(
    _ScheduledPageTask task, {
    Object? result,
    Object? error,
    StackTrace? stackTrace,
    required bool hasError,
    bool pumpNext = true,
  }) {
    if (task.settled) return;
    task.settled = true;
    task.timer?.cancel();
    task.timer = null;

    if (identical(_inFlight, task)) {
      _inFlight = null;
    }

    if (!task.completer.isCompleted) {
      if (hasError) {
        task.completer.completeError(error!, stackTrace);
      } else {
        task.completer.complete(result);
      }
    }

    if (pumpNext) {
      _pump();
    }
  }

  void _settleQueuedError(_ScheduledPageTask task, Object error) {
    if (task.settled) return;
    task.settled = true;
    task.timer?.cancel();
    task.timer = null;
    if (!task.completer.isCompleted) {
      task.completer.completeError(error);
    }
  }
}
