import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';

import 'hub_mirror_models.dart';
import 'hub_protocol_types.dart';
import 'hub_relay_client.dart';
import 'hub_sync.dart';

part 'hub_client_rpc.dart';

/// Connection credentials and local identity used by [HubClientTransport]
/// without coupling to any host-specific settings store (ADR 0011).
@immutable
final class HubClientConnectionConfig {
  const HubClientConnectionConfig({
    required this.serverUrl,
    required this.token,
    this.localNodeId = '',
    this.localDeviceName = '',
    this.registerAsNode = false,
  });

  final String serverUrl;
  final String token;
  final String localNodeId;
  final String localDeviceName;
  final bool registerAsNode;

  bool get hasPairing => serverUrl.trim().isNotEmpty && token.trim().isNotEmpty;
}

/// Pure-Dart, host-free Relay Hub WebSocket + REST client transport shared
/// across Desktop (`HubRelayService`) and Mobile (`polyglot-mobile`) targets
/// (ADR 0011).
///
/// Owns:
/// - Outbound WebSocket lifecycle, exponential-backoff reconnect, and
///   optional Node heartbeat/watchdog timers.
/// - Correlated RPC (`_ackWaiters`) and cross-device dispatch
///   (`_dispatchWaiters`) request/response tracking.
/// - Peer Node presence & inventory directory (`allNodes` / `remoteNodes`).
/// - Prompt retry idempotency (`PromptIdempotencyTracker`) and bounded remote
///   file read LRU cache.
/// - Canonical host-free client RPCs (subscribe, prompt, approval, config,
///   compaction, pagination, chunked file upload/abort, remote file read/write,
///   skills listing, shell execution, and orchestration dispatch).
///
/// Host-role RPC execution (`RelayHostHandler`), desktop `SessionController`
/// mirroring (`RelayMirrorStore`), and UI notifications stay outside this class
/// via explicit extension callbacks.
final class HubClientTransport {
  HubClientTransport({
    HubRelayClient? client,
    this.configProvider,
    this.shouldReconnect,
    this.heartbeatInterval = const Duration(seconds: 25),
    this.heartbeatTimeout = const Duration(seconds: 12),
    this.initialReconnectDelay = const Duration(seconds: 2),
    this.maxReconnectDelay = const Duration(seconds: 30),
    this.reconnectBackoffResetDelay = defaultReconnectBackoffResetDelay,
    this.promptRetryMaxAge = defaultPromptRetryMaxAge,
    this.autoReconnect = true,
    this.maxRemoteFileCacheEntries = 24,
    this.hardMaxRemoteFileReadBytes = 12 * 1024 * 1024,
    this.maxOutboundFrameBytes = defaultMaxOutboundFrameBytes,
    DateTime Function()? clock,
    this.onStateChanged,
    this.onBeforeConnect,
    this.onConnected,
    this.onAfterConnectedRefresh,
    this.onTeardown,
    this.onUnexpectedDisconnect,
    this.onSubscribeUpToDate,
    this.onNodeInventorySessions,
    this.onBranchDisposed,
    this.onUnhandledEnvelope,
    this.onBlockedSessionDelta,
    this.buildHeartbeatPayload,
    this.onLog,
  }) : _client = client ?? const HubRelayClient(),
       _clock = clock ?? _defaultUtcClock,
       _promptIdempotency = PromptIdempotencyTracker(clock: clock);

  static DateTime _defaultUtcClock() => DateTime.now().toUtc();

  /// Maximum UTF-8 JSON byte length allowed on any single outbound WebSocket
  /// frame before blocking transmission (kept 4 MiB below the Hub's 16 MiB cap).
  static const int defaultMaxOutboundFrameBytes =
      HubWebSocketConnection.defaultMaxOutboundFrameBytes;

  /// Minimum duration a WebSocket connection must remain stably open before
  /// resetting exponential reconnect backoff attempts back to zero.
  static const Duration defaultReconnectBackoffResetDelay = Duration(
    seconds: 60,
  );

  /// Maximum age of an unacknowledged `prompt.send` still eligible for
  /// automatic idempotent replay after an unexpected WebSocket reconnect.
  static const Duration defaultPromptRetryMaxAge = Duration(minutes: 2);
  static const int maxUploadFileBytes = 50 * 1024 * 1024;
  static const int defaultUploadChunkBytes = 512 * 1024;
  static const int maxUploadChunkBytes = 2 * 1024 * 1024;
  static const int maxUploadChunkRetries = 2;

  final HubRelayClient _client;
  final DateTime Function() _clock;
  final HubClientConnectionConfig? Function()? configProvider;
  final bool Function()? shouldReconnect;
  final Duration heartbeatInterval;
  final Duration heartbeatTimeout;
  final Duration initialReconnectDelay;
  final Duration maxReconnectDelay;
  final Duration reconnectBackoffResetDelay;
  final Duration promptRetryMaxAge;
  final bool autoReconnect;
  final int maxRemoteFileCacheEntries;
  final int hardMaxRemoteFileReadBytes;
  final int maxOutboundFrameBytes;

  final void Function()? onStateChanged;
  final void Function()? onBeforeConnect;
  final void Function({
    required HubClientConnectionConfig config,
    required bool isAutoReconnect,
    required bool preserveMirrors,
  })?
  onConnected;
  final void Function({
    required bool isAutoReconnect,
    required bool preserveMirrors,
  })?
  onAfterConnectedRefresh;
  final void Function({required bool preserveMirrors})? onTeardown;
  final void Function()? onUnexpectedDisconnect;
  final void Function(String nodeId, String sessionId)? onSubscribeUpToDate;
  final void Function(String nodeId, List<HubRemoteSession> sessions)?
  onNodeInventorySessions;
  final void Function(HubEnvelope env)? onBranchDisposed;
  final void Function(HubEnvelope env)? onUnhandledEnvelope;

  /// Invoked when an outbound `session.delta` frame is blocked by the outbound
  /// frame-size guard so the host can trigger a budgeted snapshot resync instead
  /// of silently dropping the delta.
  final void Function(
    String sessionId,
    HubEnvelope blockedEnvelope,
    int byteLength,
  )?
  onBlockedSessionDelta;
  final Map<String, Object?> Function(String nodeId)? buildHeartbeatPayload;
  final void Function(String message)? onLog;

  final PromptIdempotencyTracker _promptIdempotency;
  final Map<String, String> _promptEnvelopeToCmid = <String, String>{};
  final LinkedHashMap<String, HubRemoteFileReadResult> _remoteFileCache =
      LinkedHashMap<String, HubRemoteFileReadResult>();
  final Map<String, Completer<Map<String, Object?>>> _dispatchWaiters =
      <String, Completer<Map<String, Object?>>>{};
  final Map<String, Completer<Map<String, Object?>>> _ackWaiters =
      <String, Completer<Map<String, Object?>>>{};

  HubClientConnectionConfig? _activeConfig;
  HubRelayConnectionState _connectionState =
      HubRelayConnectionState.disconnected;
  String? _lastError;
  HubHealthInfo? _lastHealth;
  HubWebSocketConnection? _connection;
  StreamSubscription<HubEnvelope>? _incomingSub;
  Timer? _heartbeatTimer;
  Timer? _heartbeatWatchdogTimer;
  Timer? _reconnectTimer;
  Timer? _stableConnectionTimer;
  String? _pendingHeartbeatId;
  DateTime? _lastHeartbeatAckAt;
  DateTime? _connectedAt;
  int _reconnectAttempts = 0;
  int _connectAttemptSeq = 0;
  bool _connectInFlight = false;
  bool _isRegisteredAsNode = false;
  bool _disposed = false;
  bool _intentionalDisconnect = false;
  List<HubNodeInfo> _nodes = const <HubNodeInfo>[];

  HubRelayConnectionState get connectionState => _connectionState;

  bool get isConnected =>
      _connectionState == HubRelayConnectionState.connected &&
      _connection != null &&
      !_connection!.isClosed;

  bool get isRegisteredAsNode => _isRegisteredAsNode;
  String? get lastError => _lastError;
  HubHealthInfo? get lastHealth => _lastHealth;
  DateTime? get lastHeartbeatAckAt => _lastHeartbeatAckAt;

  /// Unacknowledged remote prompts currently tracked for idempotent reconnect replay.
  @visibleForTesting
  List<PendingIdempotentPrompt> get pendingPromptRetries =>
      _promptIdempotency.pendingRetries;

  /// All online Nodes reported by the Hub (including self when registered).
  List<HubNodeInfo> get allNodes => _nodes;

  /// Online peer Nodes excluding [localNodeId].
  List<HubNodeInfo> remoteNodes({String localNodeId = ''}) {
    final selfId = localNodeId.isNotEmpty
        ? localNodeId
        : (_resolveConfig()?.localNodeId ?? '');
    if (selfId.isEmpty) return _nodes;
    return _nodes.where((n) => n.nodeId != selfId).toList(growable: false);
  }

  /// Looks up a known online [HubNodeInfo] by [nodeId].
  HubNodeInfo? nodeById(String nodeId) {
    for (final node in _nodes) {
      if (node.nodeId == nodeId) return node;
    }
    return null;
  }

  HubRemoteSession? findKnownSessionHeader(String nodeId, String sessionId) {
    for (final node in _nodes) {
      if (node.nodeId != nodeId) continue;
      for (final session in node.sessions) {
        if (session.id == sessionId) return session;
      }
    }
    return null;
  }

  HubRemoteAgent? findKnownRemoteAgent(String nodeId, String agentId) {
    for (final node in _nodes) {
      if (node.nodeId != nodeId) continue;
      for (final agent in node.agents) {
        if (agent.id == agentId) return agent;
      }
    }
    return null;
  }

  void upsertKnownRemoteSession(String nodeId, HubRemoteSession session) {
    final next = <HubNodeInfo>[];
    for (final node in _nodes) {
      if (node.nodeId == nodeId) {
        final filtered = node.sessions
            .where((s) => s.id != session.id)
            .toList();
        filtered.insert(0, session);
        next.add(
          node.copyWith(
            sessions: List<HubRemoteSession>.unmodifiable(filtered),
            activeSessionCount: filtered.length,
          ),
        );
      } else {
        next.add(node);
      }
    }
    _nodes = List<HubNodeInfo>.unmodifiable(next);
    _emitStateChanged();
  }

  void setError(String? error) {
    _lastError = error;
    _emitStateChanged();
  }

  void clearLastHealth() {
    _lastHealth = null;
    _emitStateChanged();
  }

  /// Clears any cached [HubClientConnectionConfig] passed to [connect] when
  /// running without a [configProvider].
  void clearConfig() {
    _activeConfig = null;
  }

  /// Marks this transport as registered as a host Node and starts the
  /// periodic `node.heartbeat` + watchdog loop.
  void markRegisteredAsNode({bool startHeartbeat = true}) {
    _isRegisteredAsNode = true;
    if (startHeartbeat) {
      _startHeartbeatLoop();
    }
    _emitStateChanged();
  }

  // ---------------------------------------------------------------------------
  // REST Pairing, Health, Nodes & WebSocket Lifecycle
  // ---------------------------------------------------------------------------

  /// Checks `/v1/health` against [serverUrl] without requiring pairing.
  Future<HubHealthInfo> testConnection(String serverUrl) async {
    final baseUri = parseHubBaseUri(serverUrl);
    final health = await _client.checkHealth(baseUri);
    _lastHealth = health;
    _lastError = null;
    _emitStateChanged();
    return health;
  }

  /// Redeems a short-lived pairing code via `POST /v1/pair`.
  Future<HubPairResponse> pairWithCode({
    required String serverUrl,
    required String pairingCode,
    required String deviceName,
    String role = 'dual',
  }) async {
    final baseUri = parseHubBaseUri(serverUrl);
    final trimmedCode = pairingCode.trim();
    if (trimmedCode.isEmpty) {
      throw const HubRelayException('Pairing code cannot be empty.');
    }
    setError(null);
    return _client.pair(
      baseUri,
      pairingCode: trimmedCode,
      deviceName: deviceName.trim(),
      role: role,
    );
  }

  /// Opens the outbound authenticated WebSocket to the configured Relay Hub.
  Future<void> connect({
    HubClientConnectionConfig? config,
    bool preserveMirrors = false,
    bool isAutoReconnect = false,
  }) async {
    if (_disposed) return;
    if (isAutoReconnect && (_intentionalDisconnect || _connectInFlight)) return;
    onBeforeConnect?.call();

    final effectiveConfig = config ?? _resolveConfig();
    if (effectiveConfig == null || !effectiveConfig.hasPairing) {
      _setState(
        HubRelayConnectionState.error,
        error: 'Relay Hub is not paired yet.',
      );
      return;
    }
    _activeConfig = effectiveConfig;

    final attemptSeq = ++_connectAttemptSeq;
    _connectInFlight = true;
    _cancelReconnectTimer();
    try {
      await _teardownTransport(
        intentional: false,
        clearError: !isAutoReconnect,
        preserveMirrors: preserveMirrors,
      );
      if (_disposed || attemptSeq != _connectAttemptSeq) return;

      Uri baseUri;
      try {
        baseUri = parseHubBaseUri(effectiveConfig.serverUrl);
      } on HubRelayException catch (err) {
        if (attemptSeq == _connectAttemptSeq) {
          _setState(HubRelayConnectionState.error, error: err.message);
        }
        return;
      }

      _intentionalDisconnect = false;
      _setState(HubRelayConnectionState.connecting, error: null);

      try {
        final conn = await _client.connectWebSocket(
          baseUri,
          token: effectiveConfig.token,
        );
        if (_disposed ||
            _intentionalDisconnect ||
            attemptSeq != _connectAttemptSeq) {
          await conn.close();
          return;
        }
        _connection = conn;
        _connectedAt = _clock();
        if (!isAutoReconnect) {
          _reconnectAttempts = 0;
        }
        _armStableConnectionResetTimer(conn);
        _incomingSub = conn.incoming.listen(
          _handleIncomingEnvelope,
          onError: (Object err) {
            _log('WebSocket frame error: $err');
          },
          onDone: () => _handleSocketClosed(conn),
        );

        _setState(HubRelayConnectionState.connected, error: null);
        _log(
          isAutoReconnect
              ? 'Reconnected to Relay Hub at $baseUri'
              : 'Connected to Relay Hub at $baseUri',
        );

        onConnected?.call(
          config: effectiveConfig,
          isAutoReconnect: isAutoReconnect,
          preserveMirrors: preserveMirrors,
        );
        await refreshNodes(config: effectiveConfig);
        if (isConnected && attemptSeq == _connectAttemptSeq) {
          onAfterConnectedRefresh?.call(
            isAutoReconnect: isAutoReconnect,
            preserveMirrors: preserveMirrors,
          );
          if (preserveMirrors && isConnected && attemptSeq == _connectAttemptSeq) {
            _replayPendingIdempotentPrompts();
          }
        }
      } on HubRelayException catch (err) {
        if (attemptSeq != _connectAttemptSeq || _disposed) return;
        _log('Relay Hub connection failed: ${err.message}');
        _setState(HubRelayConnectionState.error, error: err.message);
        final isAuthFailure =
            err.statusCode == HttpStatus.unauthorized ||
            err.statusCode == HttpStatus.forbidden;
        if (!isAuthFailure) {
          _scheduleReconnect();
        }
      } catch (err) {
        if (attemptSeq != _connectAttemptSeq || _disposed) return;
        _log('Relay Hub connection failed: $err');
        _setState(HubRelayConnectionState.error, error: err.toString());
        _scheduleReconnect();
      }
    } finally {
      if (attemptSeq == _connectAttemptSeq) {
        _connectInFlight = false;
      }
    }
  }

  /// Closes the WebSocket connection cleanly and cancels pending waiters/timers.
  Future<void> disconnect({
    bool clearError = false,
    bool clearConfig = false,
  }) async {
    _connectAttemptSeq++;
    _intentionalDisconnect = true;
    _reconnectAttempts = 0;
    _cancelReconnectTimer();
    _cancelStableConnectionTimer();
    if (clearConfig) {
      _activeConfig = null;
    }
    await _teardownTransport(
      intentional: true,
      clearError: clearError,
      preserveMirrors: false,
    );
  }

  Future<void> _teardownTransport({
    required bool intentional,
    required bool clearError,
    required bool preserveMirrors,
  }) async {
    _cancelStableConnectionTimer();
    _connectedAt = null;
    _stopHeartbeatTimers();
    _isRegisteredAsNode = false;

    final sub = _incomingSub;
    _incomingSub = null;
    await sub?.cancel();

    final conn = _connection;
    _connection = null;
    await conn?.close();

    _promptEnvelopeToCmid.clear();
    if (!preserveMirrors) {
      _nodes = const <HubNodeInfo>[];
      _promptIdempotency.clear();
    }
    onTeardown?.call(preserveMirrors: preserveMirrors);
    _failPendingDispatches('Disconnected from Relay Hub.');

    if (intentional && !_disposed) {
      _setState(
        HubRelayConnectionState.disconnected,
        error: clearError ? null : _lastError,
      );
    }
  }

  /// Refreshes the online Nodes snapshot once via `GET /v1/nodes`.
  Future<List<HubNodeInfo>> refreshNodes({
    HubClientConnectionConfig? config,
  }) async {
    final effectiveConfig = config ?? _resolveConfig();
    if (effectiveConfig == null || !effectiveConfig.hasPairing) {
      return const <HubNodeInfo>[];
    }
    try {
      final baseUri = parseHubBaseUri(effectiveConfig.serverUrl);
      final fetched = await _client.listNodes(
        baseUri,
        token: effectiveConfig.token,
      );
      if (_disposed) return const <HubNodeInfo>[];
      _nodes = List<HubNodeInfo>.unmodifiable(fetched);
      _emitStateChanged();
      return _nodes;
    } catch (err) {
      _log('Failed to refresh nodes: $err');
      return _nodes;
    }
  }

  /// Mints a new single-use pairing code on the Hub so another device can pair
  /// without restarting `polyglot-server`.
  Future<HubPairingCodeResponse> mintPairingCode({
    HubClientConnectionConfig? config,
    int ttlSeconds = 600,
    String? label,
  }) async {
    final effectiveConfig = config ?? _resolveConfig();
    if (effectiveConfig == null || !effectiveConfig.hasPairing) {
      throw const HubRelayException('Relay Hub is not paired yet.');
    }
    final baseUri = parseHubBaseUri(effectiveConfig.serverUrl);
    final resp = await _client.mintPairingCode(
      baseUri,
      token: effectiveConfig.token,
      ttlSeconds: ttlSeconds,
      label: label,
    );
    _log('Minted pairing code for another device (expires ${resp.expiresAt})');
    return resp;
  }

  // ---------------------------------------------------------------------------
  // Low-level Transport & Correlated RPC Primitives
  // ---------------------------------------------------------------------------

  HubWebSocketConnection requireConnection() {
    final conn = _connection;
    if (conn == null || conn.isClosed) {
      throw const HubRelayException('Not connected to Relay Hub.');
    }
    return conn;
  }

  static String _extractEnvelopeSessionId(HubEnvelope env) {
    final direct = env.payload['sessionId'];
    if (direct is String && direct.trim().isNotEmpty) {
      return direct.trim();
    }
    final header = env.payload['header'];
    if (header is Map) {
      final headerId = header['id'];
      if (headerId is String && headerId.trim().isNotEmpty) {
        return headerId.trim();
      }
    }
    return '';
  }

  /// Single outbound WebSocket send choke-point enforcing [maxOutboundFrameBytes]
  /// across every message type.
  ///
  /// Returns `true` when the frame was written to [conn], or `false` when it
  /// exceeded the limit and was blocked. When [throwOnOversize] is `true`, an
  /// oversized frame throws a [HubRelayException] with code `payload_too_large`.
  bool _sendOutbound(
    HubWebSocketConnection conn,
    HubEnvelope env, {
    bool throwOnOversize = false,
  }) {
    final encoded = jsonEncode(env.toJson());
    final byteLength = utf8.encode(encoded).length;
    if (maxOutboundFrameBytes <= 0 || byteLength <= maxOutboundFrameBytes) {
      conn.sendEncoded(encoded, maxFrameBytes: maxOutboundFrameBytes);
      return true;
    }

    final sessionId = _extractEnvelopeSessionId(env);
    _log(
      'Blocked oversized outbound frame: type=${env.type}, '
      'sessionId=${sessionId.isEmpty ? "-" : sessionId}, '
      'bytes=$byteLength, maxBytes=$maxOutboundFrameBytes.',
    );

    if (env.type == HubMessageType.sessionDelta && sessionId.isNotEmpty) {
      onBlockedSessionDelta?.call(sessionId, env, byteLength);
    }

    final message =
        'Outbound ${env.type} frame ($byteLength bytes) exceeds maximum limit '
        '($maxOutboundFrameBytes bytes).';
    if (throwOnOversize) {
      throw HubRelayException(message, code: 'payload_too_large');
    }

    final corrId = env.correlationId?.trim();
    if (corrId != null &&
        corrId.isNotEmpty &&
        env.type != HubMessageType.error &&
        !conn.isClosed) {
      final errEnv = HubEnvelope(
        type: HubMessageType.error,
        nodeId: env.nodeId,
        correlationId: corrId,
        payload: <String, Object?>{
          'code': 'payload_too_large',
          'message': message,
          'frameType': env.type,
          if (sessionId.isNotEmpty) 'sessionId': sessionId,
          'byteSize': byteLength,
          'maxBytes': maxOutboundFrameBytes,
        },
      );
      conn.sendEncoded(
        jsonEncode(errEnv.toJson()),
        maxFrameBytes: maxOutboundFrameBytes,
      );
    }
    return false;
  }

  void sendIfOpen(HubEnvelope env) {
    final conn = _connection;
    if (conn == null || conn.isClosed) return;
    _sendOutbound(conn, env);
  }

  Future<Map<String, Object?>> sendCorrelatedRpc(
    HubEnvelope env, {
    Duration timeout = const Duration(seconds: 15),
    required String timeoutMessage,
  }) async {
    final conn = requireConnection();
    final completer = Completer<Map<String, Object?>>();
    _ackWaiters[env.id] = completer;
    try {
      _sendOutbound(conn, env, throwOnOversize: true);
    } catch (_) {
      _ackWaiters.remove(env.id);
      rethrow;
    }
    try {
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      _ackWaiters.remove(env.id);
      throw HubRelayException(timeoutMessage);
    }
  }

  Future<Map<String, Object?>> sendDispatchRpc(
    HubEnvelope env, {
    required Duration timeout,
    required String timeoutMessage,
  }) async {
    final conn = requireConnection();
    final completer = Completer<Map<String, Object?>>();
    _dispatchWaiters[env.id] = completer;
    try {
      _sendOutbound(conn, env, throwOnOversize: true);
    } catch (_) {
      _dispatchWaiters.remove(env.id);
      rethrow;
    }
    try {
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      _dispatchWaiters.remove(env.id);
      throw HubRelayException(timeoutMessage);
    }
  }

  // ---------------------------------------------------------------------------
  // Incoming WebSocket Frame Routing
  // ---------------------------------------------------------------------------

  void _handleIncomingEnvelope(HubEnvelope env) {
    if (_disposed) return;
    switch (env.type) {
      case HubMessageType.ack:
        final detail = env.payload['detail'];
        if (detail == 'registered') {
          _isRegisteredAsNode = true;
          _emitStateChanged();
        } else if (detail == 'up_to_date') {
          final ackNodeId =
              (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
          final ackSessionId = (env.payload['sessionId'] as String?) ?? '';
          onSubscribeUpToDate?.call(ackNodeId, ackSessionId);
        }
        final ackCmid = env.payload['clientMessageId'];
        if (ackCmid is String && ackCmid.isNotEmpty) {
          _promptIdempotency.acknowledge(ackCmid);
        }
        if (env.correlationId != null) {
          final trackedCmid = _promptEnvelopeToCmid.remove(env.correlationId);
          if (trackedCmid != null && trackedCmid.isNotEmpty) {
            _promptIdempotency.acknowledge(trackedCmid);
          }
          final waiter = _ackWaiters.remove(env.correlationId);
          if (waiter != null && !waiter.isCompleted) {
            waiter.complete(env.payload);
          }
        }
      case HubMessageType.error:
        final msg = (env.payload['message'] as String?) ?? 'Hub protocol error';
        final code = env.payload['code'] as String?;
        _log('Hub error${code != null ? ' [$code]' : ''}: $msg');
        if (env.correlationId != null) {
          final trackedCmid = _promptEnvelopeToCmid.remove(env.correlationId);
          if (trackedCmid != null && trackedCmid.isNotEmpty) {
            _promptIdempotency.acknowledge(trackedCmid);
          }
          final dispatchWaiter = _dispatchWaiters.remove(env.correlationId);
          if (dispatchWaiter != null && !dispatchWaiter.isCompleted) {
            dispatchWaiter.completeError(HubRelayException(msg, code: code));
          }
          final ackWaiter = _ackWaiters.remove(env.correlationId);
          if (ackWaiter != null && !ackWaiter.isCompleted) {
            ackWaiter.completeError(HubRelayException(msg, code: code));
          }
        }
      case HubMessageType.nodeHeartbeat:
        _handleNodeHeartbeatAck(env);
      case HubMessageType.nodePresence:
        _handleNodePresence(env);
      case HubMessageType.nodeInventory:
        _handleNodeInventory(env);
      case HubMessageType.sessionBranchDisposed:
        if (env.correlationId != null) {
          final waiter = _ackWaiters.remove(env.correlationId);
          if (waiter != null && !waiter.isCompleted) {
            waiter.complete(env.payload);
          }
        }
        onBranchDisposed?.call(env);
      case HubMessageType.sendToSessionResult:
        _handleIncomingSendToSessionResult(env);
      default:
        final corr = env.correlationId;
        final isRpcReplyType =
            env.type != HubMessageType.hostHookResult &&
            (env.type.endsWith('.result') || env.type.endsWith('.res'));
        if (isRpcReplyType && corr != null && corr.isNotEmpty) {
          final ackWaiter = _ackWaiters.remove(corr);
          if (ackWaiter != null) {
            if (!ackWaiter.isCompleted) {
              ackWaiter.complete(env.payload);
            }
            return;
          }
        }
        onUnhandledEnvelope?.call(env);
    }
  }

  void _handleNodePresence(HubEnvelope env) {
    final rawNodes = env.payload['nodes'];
    if (rawNodes is! List) return;
    final byId = <String, HubNodeInfo>{
      for (final node in _nodes) node.nodeId: node,
    };
    var sawUnknownNode = false;
    final updated = <HubNodeInfo>[];
    for (final raw in rawNodes) {
      if (raw is! Map) continue;
      final map = raw.map((k, v) => MapEntry(k.toString(), v));
      final nodeId = (map['nodeId'] as String?) ?? '';
      if (nodeId.isEmpty) continue;
      final existing = byId[nodeId];
      if (existing == null) {
        sawUnknownNode = true;
        updated.add(HubNodeInfo.fromJson(map));
      } else {
        updated.add(
          existing.copyWith(
            name: map['name'] as String?,
            platform: map['platform'] as String?,
            online: map['online'] is bool ? map['online']! as bool : true,
            activeSessionCount: map['activeSessionCount'] is num
                ? (map['activeSessionCount']! as num).toInt()
                : existing.activeSessionCount,
            runningSessionCount: map['runningSessionCount'] is num
                ? (map['runningSessionCount']! as num).toInt()
                : existing.runningSessionCount,
            pendingApprovalCount: map['pendingApprovalCount'] is num
                ? (map['pendingApprovalCount']! as num).toInt()
                : existing.pendingApprovalCount,
          ),
        );
      }
    }
    _nodes = List<HubNodeInfo>.unmodifiable(updated);
    _emitStateChanged();
    if (sawUnknownNode) {
      unawaited(refreshNodes());
    }
  }

  void _handleNodeInventory(HubEnvelope env) {
    final nodeId = (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
    if (nodeId.isEmpty) return;

    final rawProjects = env.payload['projects'];
    final projects = rawProjects is List
        ? rawProjects
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteProject.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : null;

    final rawSessions = env.payload['sessions'];
    final sessions = rawSessions is List
        ? rawSessions
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteSession.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                  fallbackNodeId: nodeId,
                ),
              )
              .toList(growable: false)
        : null;

    final rawAgents = env.payload['agents'];
    final agents = rawAgents is List
        ? rawAgents
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteAgent.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .where((a) => a.id.isNotEmpty)
              .toList(growable: false)
        : null;

    var found = false;
    final next = <HubNodeInfo>[];
    for (final node in _nodes) {
      if (node.nodeId == nodeId) {
        found = true;
        final nextSessions = sessions ?? node.sessions;
        final runningCount = nextSessions
            .where(
              (s) =>
                  s.status == 'running' ||
                  s.status == 'connecting' ||
                  s.status == 'needsPermission' ||
                  s.status == 'needs_permission',
            )
            .length;
        next.add(
          node.copyWith(
            agents: agents ?? node.agents,
            projects: projects ?? node.projects,
            sessions: nextSessions,
            activeSessionCount: nextSessions.length,
            runningSessionCount: runningCount,
            lastSeenAt: DateTime.now().toUtc(),
          ),
        );
      } else {
        next.add(node);
      }
    }
    if (!found) {
      next.add(
        HubNodeInfo(
          nodeId: nodeId,
          name: nodeId,
          kind: 'desktop',
          agents: agents ?? const <HubRemoteAgent>[],
          projects: projects ?? const <HubRemoteProject>[],
          sessions: sessions ?? const <HubRemoteSession>[],
          activeSessionCount: sessions?.length ?? 0,
        ),
      );
    }
    _nodes = List<HubNodeInfo>.unmodifiable(next);
    if (sessions != null) {
      onNodeInventorySessions?.call(nodeId, sessions);
    }
    _emitStateChanged();
  }

  void _handleIncomingSendToSessionResult(HubEnvelope env) {
    final corr = env.correlationId;
    if (corr == null || corr.isEmpty) return;
    final waiter = _dispatchWaiters.remove(corr);
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete(env.payload);
    }
  }

  // ---------------------------------------------------------------------------
  // Heartbeat Watchdog & Exponential Backoff Reconnect
  // ---------------------------------------------------------------------------

  void _startHeartbeatLoop() {
    _stopHeartbeatTimers();
    if (_disposed || heartbeatInterval <= Duration.zero) return;
    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      _sendNodeHeartbeat();
    });
  }

  void _stopHeartbeatTimers() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _heartbeatWatchdogTimer?.cancel();
    _heartbeatWatchdogTimer = null;
    _pendingHeartbeatId = null;
  }

  void _sendNodeHeartbeat() {
    if (_disposed || !isConnected || !_isRegisteredAsNode) return;
    final nodeId = _resolveConfig()?.localNodeId ?? '';
    if (nodeId.isEmpty) return;

    final conn = _connection;
    if (conn == null || conn.isClosed) return;

    // Never cancel or reset an already-armed watchdog when a prior heartbeat
    // has not been acknowledged yet; let the timeout trip and reconnect.
    if (_pendingHeartbeatId != null) return;

    final payload =
        buildHeartbeatPayload?.call(nodeId) ??
        <String, Object?>{
          'nodeId': nodeId,
          'status': 'online',
          'activeSessionCount': 0,
          'runningSessionCount': 0,
        };

    final env = HubEnvelope(
      type: HubMessageType.nodeHeartbeat,
      nodeId: nodeId,
      payload: payload,
    );

    _pendingHeartbeatId = env.id;
    _heartbeatWatchdogTimer?.cancel();
    if (heartbeatTimeout > Duration.zero) {
      _heartbeatWatchdogTimer = Timer(heartbeatTimeout, () {
        _handleHeartbeatTimeout(conn, env.id);
      });
    }
    try {
      _sendOutbound(conn, env);
    } catch (_) {
      _handleSocketClosed(conn);
    }
  }

  void _handleNodeHeartbeatAck(HubEnvelope env) {
    _lastHeartbeatAckAt = DateTime.now().toUtc();
    if (_pendingHeartbeatId == null ||
        env.correlationId == null ||
        env.correlationId == _pendingHeartbeatId) {
      _pendingHeartbeatId = null;
      _heartbeatWatchdogTimer?.cancel();
      _heartbeatWatchdogTimer = null;
    }
  }

  void _handleHeartbeatTimeout(
    HubWebSocketConnection timedOutConn,
    String expectedId,
  ) {
    if (_disposed ||
        _intentionalDisconnect ||
        !identical(_connection, timedOutConn) ||
        _pendingHeartbeatId != expectedId) {
      return;
    }
    _log(
      'Relay Hub heartbeat timed out after ${heartbeatTimeout.inMilliseconds}ms; reconnecting.',
    );
    unawaited(
      timedOutConn.close(WebSocketStatus.goingAway, 'heartbeat timeout'),
    );
    _handleSocketClosed(timedOutConn);
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  void _armStableConnectionResetTimer(HubWebSocketConnection conn) {
    _cancelStableConnectionTimer();
    if (reconnectBackoffResetDelay <= Duration.zero) {
      _reconnectAttempts = 0;
      return;
    }
    _stableConnectionTimer = Timer(reconnectBackoffResetDelay, () {
      _stableConnectionTimer = null;
      if (_disposed || !identical(_connection, conn) || conn.isClosed) return;
      _reconnectAttempts = 0;
    });
  }

  void _cancelStableConnectionTimer() {
    _stableConnectionTimer?.cancel();
    _stableConnectionTimer = null;
  }

  void _scheduleReconnect() {
    if (_disposed || _intentionalDisconnect || !autoReconnect) return;
    if (shouldReconnect != null && !shouldReconnect!()) return;
    final cfg = _resolveConfig();
    if (cfg == null || !cfg.hasPairing) return;

    _cancelReconnectTimer();
    final shift = _reconnectAttempts.clamp(0, 6);
    final rawMs = initialReconnectDelay.inMilliseconds * (1 << shift);
    final cappedMs = rawMs > maxReconnectDelay.inMilliseconds
        ? maxReconnectDelay.inMilliseconds
        : rawMs;
    final delay = Duration(milliseconds: cappedMs < 1 ? 1 : cappedMs);
    _reconnectAttempts++;

    _log(
      'Scheduling Relay Hub reconnect attempt #$_reconnectAttempts in ${delay.inMilliseconds}ms.',
    );
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      unawaited(connect(preserveMirrors: true, isAutoReconnect: true));
    });
  }

  void _handleSocketClosed(HubWebSocketConnection closedConn) {
    if (_disposed) return;
    if (!identical(_connection, closedConn)) return;

    _cancelStableConnectionTimer();
    final connectedAt = _connectedAt;
    _connectedAt = null;
    if (connectedAt != null &&
        reconnectBackoffResetDelay > Duration.zero &&
        _clock().difference(connectedAt) >= reconnectBackoffResetDelay) {
      _reconnectAttempts = 0;
    }
    _stopHeartbeatTimers();
    _isRegisteredAsNode = false;
    _connection = null;
    _promptEnvelopeToCmid.clear();
    final sub = _incomingSub;
    _incomingSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    _failPendingDispatches('Relay Hub WebSocket closed.');
    if (_intentionalDisconnect) {
      _setState(HubRelayConnectionState.disconnected, error: _lastError);
    } else {
      onUnexpectedDisconnect?.call();
      _log('Relay Hub connection closed unexpectedly.');
      _setState(
        HubRelayConnectionState.error,
        error: 'Connection closed by Relay Hub.',
      );
      _scheduleReconnect();
    }
  }

  // ---------------------------------------------------------------------------
  // Internal State Helpers
  // ---------------------------------------------------------------------------

  HubClientConnectionConfig? _resolveConfig() =>
      configProvider?.call() ?? _activeConfig;

  void _failPendingDispatches(String reason) {
    final pending = Map<String, Completer<Map<String, Object?>>>.of(
      _dispatchWaiters,
    );
    _dispatchWaiters.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(HubRelayException(reason));
      }
    }
    final pendingAcks = Map<String, Completer<Map<String, Object?>>>.of(
      _ackWaiters,
    );
    _ackWaiters.clear();
    for (final completer in pendingAcks.values) {
      if (!completer.isCompleted) {
        completer.completeError(HubRelayException(reason));
      }
    }
  }

  void _emitStateChanged() {
    if (!_disposed) onStateChanged?.call();
  }

  void _setState(HubRelayConnectionState next, {String? error}) {
    _connectionState = next;
    _lastError = error;
    _emitStateChanged();
  }

  void _log(String message) {
    if (_disposed) return;
    onLog?.call(message);
  }

  HubEnvelope _buildPromptSendEnvelope(PendingIdempotentPrompt pending) =>
      HubEnvelope(
        type: HubMessageType.promptSend,
        nodeId: pending.nodeId,
        payload: <String, Object?>{
          'nodeId': pending.nodeId,
          'sessionId': pending.sessionId,
          'prompt': pending.prompt,
          if (pending.attachments.isNotEmpty)
            'attachments': pending.attachments,
          'dispatchMode': pending.dispatchMode,
          'clientMessageId': pending.clientMessageId,
          if (pending.senderDeviceName != null &&
              pending.senderDeviceName!.isNotEmpty)
            'senderDeviceName': pending.senderDeviceName,
          if (pending.workflowModeName != null &&
              pending.workflowModeName!.isNotEmpty)
            'workflowModeName': pending.workflowModeName,
          if (pending.configOverrides != null &&
              pending.configOverrides!.isNotEmpty)
            'configOverrides': pending.configOverrides,
          if (pending.restoreConfigAfterTurn != null &&
              pending.restoreConfigAfterTurn!.isNotEmpty)
            'restoreConfigAfterTurn': pending.restoreConfigAfterTurn,
          if (pending.forceInterrupt) 'forceInterrupt': true,
        },
      );

  void _replayPendingIdempotentPrompts() {
    final conn = _connection;
    if (conn == null || conn.isClosed) return;
    final pruned = _promptIdempotency.pruneExpired(promptRetryMaxAge);
    if (pruned > 0) {
      _log('Pruned $pruned expired unacknowledged remote prompt(s) on reconnect.');
    }
    final retries = _promptIdempotency.pendingRetries;
    if (retries.isEmpty) return;
    _log('Replaying ${retries.length} unacknowledged remote prompt(s) after reconnect.');
    for (final pending in retries) {
      if (_disposed || conn.isClosed) break;
      final env = _buildPromptSendEnvelope(pending);
      _promptEnvelopeToCmid[env.id] = pending.clientMessageId;
      if (!_sendOutbound(conn, env)) {
        _promptEnvelopeToCmid.remove(env.id);
        _promptIdempotency.acknowledge(pending.clientMessageId);
      }
    }
  }

  /// Releases timers, caches, in-flight waiters, and underlying WebSocket.
  void dispose() {
    _disposed = true;
    _cancelReconnectTimer();
    _cancelStableConnectionTimer();
    _stopHeartbeatTimers();
    _promptEnvelopeToCmid.clear();
    _promptIdempotency.clear();
    _remoteFileCache.clear();
    unawaited(_incomingSub?.cancel());
    unawaited(_connection?.close());
    _failPendingDispatches('HubClientTransport disposed.');
  }
}
