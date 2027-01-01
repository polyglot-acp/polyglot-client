import 'dart:async';
import 'dart:io';

import 'hub_protocol_types.dart';
import 'hub_relay_client.dart';
import 'hub_transport_channel.dart';

/// Adapts an active [HubWebSocketConnection] to the pluggable [HubFrameChannel]
/// contract while preserving 100% compatibility with existing Relay Hub code
/// (`PLG-41`).
final class RelayWsFrameChannel implements HubFrameChannel {
  RelayWsFrameChannel(
    this._connection, {
    String? channelId,
    String? networkId,
    DateTime Function()? clock,
  }) : channelId = (channelId != null && channelId.trim().isNotEmpty)
           ? channelId.trim()
           : 'relay-ws-${++_nextChannelSeq}',
       _clock = clock ?? _utcNow {
    _currentHealth = HubLinkHealth(
      kind: HubTransportKind.relayWs,
      connected: !_connection.isClosed,
      lastActivityAt: _clock(),
      networkId: networkId,
    );
    _incomingSub = _connection.incoming.listen(
      (envelope) {
        _emitHealth(
          _currentHealth.copyWith(
            connected: !_connection.isClosed,
            lastActivityAt: _clock(),
          ),
        );
        if (!_incomingController.isClosed) {
          _incomingController.add(envelope);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_incomingController.isClosed) {
          _incomingController.addError(error, stackTrace);
        }
      },
      onDone: () => unawaited(_handleClosed()),
    );
    unawaited(_connection.done.then<void>((_) => _handleClosed()));
  }

  static int _nextChannelSeq = 0;
  static DateTime _utcNow() => DateTime.now().toUtc();

  final HubWebSocketConnection _connection;
  final DateTime Function() _clock;
  final StreamController<HubEnvelope> _incomingController =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _healthController =
      StreamController<HubLinkHealth>.broadcast();
  StreamSubscription<HubEnvelope>? _incomingSub;
  final Completer<void> _closeCompleter = Completer<void>();
  late HubLinkHealth _currentHealth;
  bool _closedNotified = false;

  /// Underlying [HubWebSocketConnection] preserved for legacy callers.
  HubWebSocketConnection get connection => _connection;

  /// Latest health snapshot for this Relay WebSocket channel.
  HubLinkHealth get currentHealth => _currentHealth;

  @override
  final String channelId;

  @override
  HubTransportKind get kind => HubTransportKind.relayWs;

  /// Relay WebSocket multiplexes all nodes via `HubEnvelope.nodeId`.
  @override
  String? get pinnedNodeId => null;

  @override
  bool get isOpen => !_connection.isClosed;

  @override
  Stream<HubEnvelope> get incoming => _incomingController.stream;

  @override
  Stream<HubLinkHealth> get healthStream => _healthController.stream;

  /// Records an updated heartbeat RTT measurement onto [healthStream].
  void recordRttMs(int rttMs, {bool degraded = false}) {
    if (_closedNotified) return;
    _emitHealth(
      _currentHealth.copyWith(
        connected: isOpen,
        rttMs: rttMs,
        degraded: degraded,
        lastActivityAt: _clock(),
      ),
    );
  }

  @override
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  }) {
    _connection.sendEncoded(encodedJson, maxFrameBytes: maxFrameBytes);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    await _connection.close(code ?? WebSocketStatus.normalClosure, reason);
    await _handleClosed(reason: reason);
  }

  void _emitHealth(HubLinkHealth health) {
    _currentHealth = health;
    if (!_healthController.isClosed) {
      _healthController.add(health);
    }
  }

  Future<void> _handleClosed({String? reason}) async {
    if (_closedNotified) {
      await _closeCompleter.future;
      return;
    }
    _closedNotified = true;
    await _incomingSub?.cancel();
    final effectiveReason =
        reason ??
        _connection.closeReason ??
        (_connection.closeCode != null
            ? 'WebSocket closed (${_connection.closeCode})'
            : null);
    _emitHealth(
      _currentHealth.copyWith(
        connected: false,
        failureReason: effectiveReason,
        lastActivityAt: _clock(),
      ),
    );
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
    if (!_healthController.isClosed) {
      await _healthController.close();
    }
    if (!_closeCompleter.isCompleted) {
      _closeCompleter.complete();
    }
  }
}

/// Adapts [HubRelayClient]'s HTTP chunk upload and raw file/asset stream
/// endpoints to the pluggable [HubBinaryTransferChannel] contract (`PLG-41`).
final class RelayWsBinaryTransferChannel implements HubBinaryTransferChannel {
  const RelayWsBinaryTransferChannel({
    required this.client,
    required this.baseUri,
    required this.token,
  });

  final HubRelayClient client;
  final Uri baseUri;
  final String token;

  @override
  HubTransportKind get kind => HubTransportKind.relayWs;

  @override
  Future<HubFileTransferChunkResult> uploadChunk({
    required String nodeId,
    required String transferId,
    required int offset,
    required List<int> chunkBytes,
    bool isLast = false,
    HubRelayCancellationToken? cancelToken,
  }) => client.uploadFileTransferChunk(
    baseUri: baseUri,
    token: token,
    nodeId: nodeId,
    transferId: transferId,
    offset: offset,
    chunkBytes: chunkBytes,
    isLast: isLast,
    cancelToken: cancelToken,
  );

  @override
  Future<HubRemoteFileBytesResult> fetchRawStream({
    required String nodeId,
    String? path,
    String? workspacePath,
    String? sessionId,
    String? entryId,
    String? assetId,
    String? traceEntryId,
    int? maxWidth,
    String? ifNoneMatch,
    int? maxBytes,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
  }) {
    final cleanSessionId = sessionId?.trim() ?? '';
    final cleanEntryId = entryId?.trim() ?? '';
    final cleanAssetId = assetId?.trim() ?? '';
    if (cleanSessionId.isNotEmpty &&
        cleanEntryId.isNotEmpty &&
        cleanAssetId.isNotEmpty) {
      return client.fetchRemoteEntryAssetBytes(
        baseUri: baseUri,
        token: token,
        nodeId: nodeId,
        sessionId: cleanSessionId,
        entryId: cleanEntryId,
        assetId: cleanAssetId,
        traceEntryId: traceEntryId,
        maxWidth: maxWidth,
        ifNoneMatch: ifNoneMatch,
        maxBytes: maxBytes,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }

    final cleanPath = path?.trim() ?? '';
    if (cleanPath.isNotEmpty) {
      return client.fetchRemoteFileBytes(
        baseUri: baseUri,
        token: token,
        nodeId: nodeId,
        path: cleanPath,
        workspacePath: workspacePath,
        maxWidth: maxWidth,
        ifNoneMatch: ifNoneMatch,
        maxBytes: maxBytes,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }

    throw const HubRelayException(
      'fetchRawStream requires either path or (sessionId, entryId, assetId).',
      code: 'invalid_payload',
    );
  }
}

/// Callback returning the active Relay Hub base URL and bearer token.
typedef RelayWsConfigProvider = ({String serverUrl, String token})? Function();

/// Injectable WebSocket dialer used by [RelayWsHubConnector] for deterministic
/// unit tests without binding real TCP sockets.
typedef RelayWsDialer = Future<HubWebSocketConnection> Function(
  Uri baseUri, {
  required String token,
  Duration? pingInterval,
});

/// Pluggable [HubTransportConnector] wrapping `polyglot-server` Relay WebSocket
/// + HTTP binary endpoints (`PLG-41`).
final class RelayWsHubConnector implements HubTransportConnector {
  RelayWsHubConnector({
    HubRelayClient? client,
    this.configProvider,
    String? serverUrl,
    String? token,
    this.pingInterval,
    this.dialer,
    DateTime Function()? clock,
  }) : _client = client ?? const HubRelayClient(),
       _staticServerUrl = serverUrl,
       _staticToken = token,
       _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  final HubRelayClient _client;
  final RelayWsConfigProvider? configProvider;
  final String? _staticServerUrl;
  final String? _staticToken;
  final Duration? pingInterval;
  final RelayWsDialer? dialer;
  final DateTime Function() _clock;

  @override
  HubTransportKind get kind => HubTransportKind.relayWs;

  ({Uri baseUri, String token})? _resolveConfig() {
    final supplied = configProvider?.call();
    final rawUrl = (supplied?.serverUrl ?? _staticServerUrl ?? '').trim();
    final token = (supplied?.token ?? _staticToken ?? '').trim();
    if (rawUrl.isEmpty || token.isEmpty) return null;
    try {
      return (baseUri: parseHubBaseUri(rawUrl), token: token);
    } on HubRelayException {
      return null;
    }
  }

  @override
  bool canConnect(PeerRouteCandidate candidate) => _resolveConfig() != null;

  @override
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  }) async {
    final resolved = _resolveConfig();
    if (resolved == null) {
      throw const HubRelayException('Relay Hub is not configured.');
    }
    final dialFuture = dialer != null
        ? dialer!(
            resolved.baseUri,
            token: resolved.token,
            pingInterval: pingInterval,
          )
        : _client.connectWebSocket(
            resolved.baseUri,
            token: resolved.token,
            pingInterval: pingInterval,
          );
    final HubWebSocketConnection conn;
    if (timeout == null) {
      conn = await dialFuture;
    } else {
      final completer = Completer<HubWebSocketConnection>();
      var settled = false;
      final timer = Timer(timeout, () {
        if (settled) return;
        settled = true;
        completer.completeError(
          HubRelayException(
            'Timed out connecting to Relay Hub at ${resolved.baseUri}.',
            code: 'connect_timeout',
          ),
        );
      });
      unawaited(
        dialFuture.then<void>(
          (socket) {
            if (settled) {
              // Late handshake completed after timeout: close to prevent leak.
              unawaited(socket.close());
              return;
            }
            settled = true;
            timer.cancel();
            completer.complete(socket);
          },
          onError: (Object error, StackTrace stackTrace) {
            if (settled) return;
            settled = true;
            timer.cancel();
            completer.completeError(error, stackTrace);
          },
        ),
      );
      conn = await completer.future;
    }

    final frameChannel = RelayWsFrameChannel(
      conn,
      networkId: candidate.networkId,
      clock: _clock,
    );
    final binaryChannel = RelayWsBinaryTransferChannel(
      client: _client,
      baseUri: resolved.baseUri,
      token: resolved.token,
    );
    return HubBoundLink(
      frameChannel: frameChannel,
      binaryChannel: binaryChannel,
      networkId: candidate.networkId,
      endpointLabel: resolved.baseUri.authority,
      connectedAt: _clock(),
    );
  }
}
