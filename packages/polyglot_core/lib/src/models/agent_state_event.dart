import 'dart:async';

/// High-level agent activity states exposed to the UI and future plugins (M5/M6).
enum AgentActivityState {
  idle('idle'),
  thinking('thinking'),
  talking('talking'),
  working('working'),
  needsPermission('needs_permission'),
  done('done'),
  error('error');

  const AgentActivityState(this.wireName);

  /// Stable string identifier for external plugin/remote event protocols.
  final String wireName;
}

/// Immutable agent-state transition emitted on [AgentStateEventBus].
final class AgentStateEvent {
  const AgentStateEvent({
    required this.sessionId,
    required this.agentId,
    required this.state,
    required this.timestamp,
    this.detail,
  });

  final String sessionId;
  final String agentId;
  final AgentActivityState state;
  final DateTime timestamp;
  final String? detail;

  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'agentId': agentId,
    'state': state.wireName,
    'timestamp': timestamp.toIso8601String(),
    'detail': ?detail,
  };
}

/// Broadcast event bus decoupling core session execution from UI, pets, and remote.
final class AgentStateEventBus {
  final StreamController<AgentStateEvent> _controller =
      StreamController<AgentStateEvent>.broadcast();
  final Map<String, AgentStateEvent> _latestBySession =
      <String, AgentStateEvent>{};
  AgentStateEvent? _latest;

  /// Stream of agent activity state transitions across all sessions.
  Stream<AgentStateEvent> get events => _controller.stream;

  /// Most recent event emitted across any session.
  AgentStateEvent? get latest => _latest;

  /// Most recent event emitted for [sessionId].
  AgentStateEvent? latestForSession(String sessionId) =>
      _latestBySession[sessionId];

  /// Publishes [event], coalescing identical consecutive states per session.
  void publish(AgentStateEvent event) {
    if (_controller.isClosed) return;
    final previous = _latestBySession[event.sessionId];
    if (previous != null &&
        previous.state == event.state &&
        previous.detail == event.detail &&
        event.state != AgentActivityState.error) {
      return;
    }
    _latestBySession[event.sessionId] = event;
    _latest = event;
    _controller.add(event);
  }

  /// Removes cached state for a closed session.
  void removeSession(String sessionId) {
    _latestBySession.remove(sessionId);
  }

  /// Closes the underlying stream controller.
  Future<void> dispose() async {
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}
