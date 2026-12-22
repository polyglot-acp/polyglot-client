import 'dart:async';

import 'package:meta/meta.dart';

/// Default frame-coalescing window for high-frequency streaming transcript
/// deltas (`text_append`, `thought_append`, `tool_output_append`) (ADR 0012).
const Duration kDefaultStreamingCoalesceWindow = Duration(milliseconds: 20);

/// Typed Hub mirror notification distinguishing high-frequency streaming chunks
/// from structural session/inventory mutations (ADR 0012).
@immutable
final class HubMirrorChangeEvent {
  const HubMirrorChangeEvent({
    required this.nodeId,
    required this.sessionId,
    required this.isStructural,
  });

  /// Identifier of the affected remote node, or `null` for global changes.
  final String? nodeId;

  /// Identifier of the affected session, or `null` for node-wide changes.
  final String? sessionId;

  /// `true` for structural mutations that must flush immediately; `false` for
  /// coalesced streaming-only transcript/telemetry appends.
  final bool isStructural;
}

/// Pure-Dart fixed-cadence coalescer for high-frequency streaming deltas
/// shared across Polyglot Desktop and Mobile clients (ADR 0012).
///
/// Streaming-only mutations coalesce per `(nodeId, sessionId)` within [window]
/// without starving continuous streams (leading-edge timer per session).
/// Structural mutations cancel any pending streaming timer for the affected
/// scope and flush immediately with zero added latency.
final class StreamingDeltaCoalescer {
  StreamingDeltaCoalescer({
    this.window = kDefaultStreamingCoalesceWindow,
    required this.onFlush,
  });

  /// Coalescing window for streaming-only notifications.
  final Duration window;

  /// Callback invoked whenever a coalesced streaming batch or immediate
  /// structural change is emitted.
  final void Function(HubMirrorChangeEvent event) onFlush;

  final Map<String, ({String nodeId, String sessionId, Timer timer})> _pending =
      <String, ({String nodeId, String sessionId, Timer timer})>{};
  bool _disposed = false;

  static String _key(String nodeId, String sessionId) => '$nodeId::$sessionId';

  /// Returns `true` when [rawOps] contains exclusively high-frequency
  /// streaming append or usage/telemetry ops with zero structural mutations.
  static bool isStreamingOnlyDeltaOps(List<Object?> rawOps) {
    var sawKnownOp = false;
    for (final rawOp in rawOps) {
      if (rawOp is! Map) continue;
      final op = (rawOp['op'] as String?)?.trim() ?? '';
      if (op.isEmpty) continue;
      sawKnownOp = true;
      switch (op) {
        case 'text_append' ||
            'thought_append' ||
            'tool_output_append' ||
            'usage_update':
          continue;
        case 'tool_call_patch':
          final hasTerminalDelta = rawOp['terminalOutputDelta'] is String;
          final hasStructuralField =
              rawOp['status'] != null ||
              rawOp['title'] != null ||
              rawOp['kind'] != null ||
              rawOp['rawOutput'] != null ||
              rawOp['rawInput'] != null ||
              rawOp['locations'] != null ||
              rawOp['content'] != null;
          if (hasTerminalDelta && !hasStructuralField) {
            continue;
          }
          return false;
        default:
          return false;
      }
    }
    return sawKnownOp;
  }

  /// Parses normalized plan steps from `entries`, `steps`, or `plan` payloads.
  ///
  /// Returns `null` when [raw] is not a list so callers preserve prior state;
  /// returns an empty unmodifiable list when explicitly cleared (`[]`).
  static List<Map<String, Object?>>? parsePlanSteps(Object? raw) {
    if (raw is! List) return null;
    final parsed = <Map<String, Object?>>[];
    for (final item in raw) {
      if (item is Map) {
        parsed.add(
          Map<String, Object?>.unmodifiable(
            item.map((k, v) => MapEntry(k.toString(), v)),
          ),
        );
      }
    }
    return List<Map<String, Object?>>.unmodifiable(parsed);
  }

  /// Schedules a coalesced streaming notification for `(nodeId, sessionId)`.
  void scheduleStreaming(String nodeId, String sessionId) {
    if (_disposed) return;
    if (window <= Duration.zero) {
      onFlush(
        HubMirrorChangeEvent(
          nodeId: nodeId,
          sessionId: sessionId,
          isStructural: false,
        ),
      );
      return;
    }
    final key = _key(nodeId, sessionId);
    if (_pending.containsKey(key)) {
      return;
    }
    final timer = Timer(window, () {
      final entry = _pending.remove(key);
      if (_disposed || entry == null) return;
      onFlush(
        HubMirrorChangeEvent(
          nodeId: entry.nodeId,
          sessionId: entry.sessionId,
          isStructural: false,
        ),
      );
    });
    _pending[key] = (nodeId: nodeId, sessionId: sessionId, timer: timer);
  }

  /// Cancels any pending streaming timer covering `(nodeId, sessionId)` and
  /// emits a structural notification immediately.
  void flushStructural({
    String? nodeId,
    String? sessionId,
    String? preserveNodeId,
  }) {
    if (_disposed) return;
    if (nodeId != null && sessionId != null) {
      _pending.remove(_key(nodeId, sessionId))?.timer.cancel();
    } else if (nodeId != null) {
      final prefix = '$nodeId::';
      final keys = _pending.keys
          .where((k) => k.startsWith(prefix))
          .toList(growable: false);
      for (final k in keys) {
        _pending.remove(k)?.timer.cancel();
      }
    } else if (preserveNodeId != null && preserveNodeId.isNotEmpty) {
      final prefix = '$preserveNodeId::';
      final keys = _pending.keys
          .where((k) => !k.startsWith(prefix))
          .toList(growable: false);
      for (final k in keys) {
        _pending.remove(k)?.timer.cancel();
      }
    } else {
      for (final entry in _pending.values) {
        entry.timer.cancel();
      }
      _pending.clear();
    }
    onFlush(
      HubMirrorChangeEvent(
        nodeId: nodeId,
        sessionId: sessionId,
        isStructural: true,
      ),
    );
  }

  /// Cancels all pending coalesce timers cleanly.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final entry in _pending.values) {
      entry.timer.cancel();
    }
    _pending.clear();
  }
}
