/// Application-layer Sync Protocol primitives shared across all Flutter
/// targets (Desktop Windows/macOS and future Mobile iOS/Android).
///
/// Enforces per-session `seq` monotonicity, duplicate suppression, gap-triggered
/// `fromSeq` resync, bounded host-side delta replay, reconnect catch-up, and
/// stable `clientMessageId` idempotency without coupling to raw ACP or UI.
library;

import 'dart:collection';

import 'host_turn_meta.dart';

/// Decision produced by [SessionSyncTracker.ingestDelta] for an incoming `session.delta`.
enum DeltaIngestKind {
  /// Delta sequence matches `lastSeq + 1`; apply its operations immediately.
  apply,

  /// Delta sequence is `<= lastSeq`; ignore idempotently.
  ignoreDuplicate,

  /// Sequence gap detected (`seq > lastSeq + 1`); caller should emit
  /// `session.subscribe(fromSeq: fromSeq)` to catch up without corrupting order.
  requestResync,

  /// A gap resync is already in flight; buffer/drop out-of-order frames until
  /// the requested catch-up deltas or fallback `session.snapshot` arrive.
  awaitingResync,
}

/// Result returned by [SessionSyncTracker.ingestDelta].
final class DeltaIngestResult {
  const DeltaIngestResult._(this.kind, {this.fromSeq, this.receivedSeq});

  const DeltaIngestResult.apply(int seq)
    : this._(DeltaIngestKind.apply, receivedSeq: seq);

  const DeltaIngestResult.duplicate(int seq)
    : this._(DeltaIngestKind.ignoreDuplicate, receivedSeq: seq);

  const DeltaIngestResult.requestResync({
    required int fromSeq,
    required int receivedSeq,
  }) : this._(
         DeltaIngestKind.requestResync,
         fromSeq: fromSeq,
         receivedSeq: receivedSeq,
       );

  const DeltaIngestResult.awaitingResync(int seq)
    : this._(DeltaIngestKind.awaitingResync, receivedSeq: seq);

  final DeltaIngestKind kind;
  final int? fromSeq;
  final int? receivedSeq;
}

/// Per-session sequence guard enforcing in-order `session.delta` application
/// and automatic `fromSeq` catch-up on packet loss, backpressure drops, or short disconnects.
final class SessionSyncTracker {
  SessionSyncTracker({int initialSeq = 0}) : _lastSeq = initialSeq;

  int _lastSeq;
  bool _awaitingResync = false;

  /// Latest contiguous sequence number successfully applied to local state.
  int get lastSeq => _lastSeq;

  /// Whether a `fromSeq` catch-up or full snapshot resync is currently in flight.
  bool get awaitingResync => _awaitingResync;

  /// Resets local sync cursor to [seq] after applying an authoritative `session.snapshot`.
  void applySnapshot(int seq) {
    _lastSeq = seq < 0 ? 0 : seq;
    _awaitingResync = false;
  }

  /// Clears resync flag when the Hub/Node confirms the client is already `up_to_date`.
  void markUpToDate() {
    _awaitingResync = false;
  }

  /// Validates an incoming `session.delta` with sequence number [seq].
  DeltaIngestResult ingestDelta(int seq) {
    if (seq <= _lastSeq) {
      return DeltaIngestResult.duplicate(seq);
    }
    if (seq == _lastSeq + 1) {
      _lastSeq = seq;
      _awaitingResync = false;
      return DeltaIngestResult.apply(seq);
    }
    if (_awaitingResync) {
      return DeltaIngestResult.awaitingResync(seq);
    }
    _awaitingResync = true;
    return DeltaIngestResult.requestResync(
      fromSeq: _lastSeq,
      receivedSeq: seq,
    );
  }

  /// Marks this session as needing catch-up after a transport disconnect and
  /// returns the `fromSeq` cursor to include in `session.subscribe`.
  int beginReconnectResync() {
    _awaitingResync = true;
    return _lastSeq;
  }
}

/// Unacknowledged prompt entry retained for safe idempotent retries across brief disconnects.
final class PendingIdempotentPrompt {
  const PendingIdempotentPrompt({
    required this.clientMessageId,
    required this.nodeId,
    required this.sessionId,
    required this.prompt,
    required this.dispatchMode,
    required this.createdAt,
    this.attachments = const <Map<String, Object?>>[],
    this.senderDeviceName,
    this.workflowModeName,
    this.configOverrides,
    this.restoreConfigAfterTurn,
    this.forceInterrupt = false,
    this.turnMeta,
  });

  final String clientMessageId;
  final String nodeId;
  final String sessionId;
  final String prompt;
  final String dispatchMode;
  final DateTime createdAt;
  final List<Map<String, Object?>> attachments;
  final String? senderDeviceName;
  final String? workflowModeName;
  final Map<String, String>? configOverrides;
  final Map<String, String>? restoreConfigAfterTurn;
  final bool forceInterrupt;
  final HostTurnMeta? turnMeta;
}

/// Tracks unacknowledged outbound prompts with stable `clientMessageId` values so
/// weak-network retries never double-dispatch a turn on the owning Node.
final class PromptIdempotencyTracker {
  PromptIdempotencyTracker({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Map<String, PendingIdempotentPrompt> _inFlight =
      <String, PendingIdempotentPrompt>{};
  int _counter = 0;

  /// Creates and registers a fresh stable `clientMessageId` for an outbound prompt.
  PendingIdempotentPrompt register({
    required String nodeId,
    required String sessionId,
    required String prompt,
    String dispatchMode = 'normal',
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String? senderDeviceName,
    String? workflowModeName,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt = false,
    String? explicitClientMessageId,
    HostTurnMeta? turnMeta,
  }) {
    final now = _clock().toUtc();
    final cmid =
        explicitClientMessageId ??
        'cmid_${now.microsecondsSinceEpoch}_${++_counter}';
    final trimmedWorkflow = workflowModeName?.trim();
    final trimmedDevice = senderDeviceName?.trim();
    final entry = PendingIdempotentPrompt(
      clientMessageId: cmid,
      nodeId: nodeId,
      sessionId: sessionId,
      prompt: prompt,
      dispatchMode: dispatchMode,
      createdAt: now,
      attachments: attachments.isEmpty
          ? const <Map<String, Object?>>[]
          : List<Map<String, Object?>>.unmodifiable(
              attachments.map((a) => Map<String, Object?>.unmodifiable(a)),
            ),
      senderDeviceName: (trimmedDevice != null && trimmedDevice.isNotEmpty)
          ? trimmedDevice
          : null,
      workflowModeName: (trimmedWorkflow != null && trimmedWorkflow.isNotEmpty)
          ? trimmedWorkflow
          : null,
      configOverrides: (configOverrides != null && configOverrides.isNotEmpty)
          ? Map<String, String>.unmodifiable(configOverrides)
          : null,
      restoreConfigAfterTurn:
          (restoreConfigAfterTurn != null && restoreConfigAfterTurn.isNotEmpty)
          ? Map<String, String>.unmodifiable(restoreConfigAfterTurn)
          : null,
      forceInterrupt: forceInterrupt,
      turnMeta: turnMeta,
    );
    _inFlight[cmid] = entry;
    return entry;
  }

  /// Marks [clientMessageId] delivered/acknowledged and removes it from retry tracking.
  bool acknowledge(String clientMessageId) =>
      _inFlight.remove(clientMessageId) != null;

  /// Removes unacknowledged entries older than [maxAge] relative to the tracker
  /// clock and returns the number of pruned entries.
  int pruneExpired(Duration maxAge) {
    if (maxAge <= Duration.zero || _inFlight.isEmpty) return 0;
    final cutoff = _clock().toUtc().subtract(maxAge);
    final expired = <String>[];
    for (final entry in _inFlight.entries) {
      if (entry.value.createdAt.isBefore(cutoff)) {
        expired.add(entry.key);
      }
    }
    for (final key in expired) {
      _inFlight.remove(key);
    }
    return expired.length;
  }

  /// Returns all unacknowledged prompts eligible for idempotent resend after reconnect.
  List<PendingIdempotentPrompt> get pendingRetries =>
      List<PendingIdempotentPrompt>.unmodifiable(_inFlight.values);

  void clear() => _inFlight.clear();
}

/// Decision produced by [DeltaReplayBuffer.replaySince] when a client subscribes
/// with a `fromSeq` cursor.
enum DeltaReplayKind {
  /// Client cursor already matches the host's latest sequence number.
  upToDate,

  /// All missed deltas `fromSeq + 1 ..= currentSeq` are present contiguously in
  /// the ring buffer and can be replayed directly without a full snapshot.
  replay,

  /// Requested range was evicted or out of bounds; host must emit a full
  /// `session.snapshot`.
  needSnapshot,
}

/// Result returned by [DeltaReplayBuffer.replaySince].
final class DeltaReplayDecision<T> {
  const DeltaReplayDecision._(this.kind, [this.deltas = const []]);

  const DeltaReplayDecision.upToDate() : this._(DeltaReplayKind.upToDate);

  const DeltaReplayDecision.needSnapshot()
    : this._(DeltaReplayKind.needSnapshot);

  DeltaReplayDecision.replay(List<T> deltas)
    : this._(DeltaReplayKind.replay, List<T>.unmodifiable(deltas));

  final DeltaReplayKind kind;
  final List<T> deltas;
}

final class _SequencedDelta<T> {
  const _SequencedDelta(this.seq, this.payload);

  final int seq;
  final T payload;
}

/// Bounded per-session ring buffer retained by a host Node to serve contiguous
/// `session.subscribe(fromSeq)` delta replays without re-serializing snapshots.
final class DeltaReplayBuffer<T> {
  DeltaReplayBuffer({this.capacity = 256}) : assert(capacity > 0);

  final int capacity;
  final ListQueue<_SequencedDelta<T>> _entries =
      ListQueue<_SequencedDelta<T>>();

  /// Latest sequence number buffered, or `0` when empty.
  int get latestSeq => _entries.isEmpty ? 0 : _entries.last.seq;

  /// Records a newly emitted delta with sequence number [seq].
  void push(int seq, T payload) {
    if (_entries.isNotEmpty && seq <= _entries.last.seq) {
      return;
    }
    _entries.addLast(_SequencedDelta<T>(seq, payload));
    while (_entries.length > capacity) {
      _entries.removeFirst();
    }
  }

  /// Determines whether [fromSeq] is up to date, replayable from the ring
  /// buffer, or requires a full snapshot fallback against [currentSeq].
  DeltaReplayDecision<T> replaySince(int fromSeq, {required int currentSeq}) {
    if (fromSeq < 0 || fromSeq > currentSeq) {
      return DeltaReplayDecision<T>.needSnapshot();
    }
    if (fromSeq == currentSeq) {
      return DeltaReplayDecision<T>.upToDate();
    }
    if (_entries.isEmpty) {
      return DeltaReplayDecision<T>.needSnapshot();
    }
    final expectedFirst = fromSeq + 1;
    if (_entries.first.seq > expectedFirst || _entries.last.seq < currentSeq) {
      return DeltaReplayDecision<T>.needSnapshot();
    }

    final missed = <T>[];
    var expected = expectedFirst;
    for (final item in _entries) {
      if (item.seq < expectedFirst) continue;
      if (item.seq != expected) {
        return DeltaReplayDecision<T>.needSnapshot();
      }
      missed.add(item.payload);
      expected += 1;
      if (item.seq == currentSeq) break;
    }
    if (expected - 1 != currentSeq) {
      return DeltaReplayDecision<T>.needSnapshot();
    }
    return DeltaReplayDecision<T>.replay(missed);
  }

  void clear() => _entries.clear();
}

/// Bounded per-session FIFO deduplication window preventing duplicate execution
/// of retried `prompt.send` frames carrying the same `clientMessageId`.
final class PromptIdempotencyGuard {
  PromptIdempotencyGuard({this.capacity = 256}) : assert(capacity > 0);

  final int capacity;
  final LinkedHashSet<String> _seen = LinkedHashSet<String>();

  /// Returns `true` if [clientMessageId] is null/empty or unseen (recording it
  /// in the dedup window), or `false` if this message was already processed.
  bool checkAndRecord(String? clientMessageId) {
    final trimmed = clientMessageId?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return true;
    }
    if (_seen.contains(trimmed)) {
      return false;
    }
    _seen.add(trimmed);
    while (_seen.length > capacity) {
      _seen.remove(_seen.first);
    }
    return true;
  }

  void clear() => _seen.clear();
}
