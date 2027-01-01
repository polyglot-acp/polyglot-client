import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../../infra/desktop_peer_identity_store.dart';
import '../../infra/hub_protocol.dart';
import 'direct_lan_cert_store.dart';
import 'host_peer_router.dart';
import 'relay_file_stream_uploader.dart';

/// Minimal network interface DTO used by [DirectLanServer.discoverPhysicalLanAddrs]
/// so LAN interface filtering can be tested deterministically without relying
/// on host NIC configuration (`PLG-42`).
final class DirectLanNetworkInterface {
  const DirectLanNetworkInterface({
    required this.name,
    required this.addresses,
  });

  final String name;
  final List<InternetAddress> addresses;
}

/// Injectable network interface enumerator for [DirectLanServer].
typedef DirectLanNetworkInterfaceLister =
    Future<List<DirectLanNetworkInterface>> Function();

/// Handler invoked when an authenticated direct LAN peer uploads a raw binary
/// file chunk via `PUT /v1/nodes/{nodeId}/transfers/{transferId}/chunks`
/// (`PLG-42`).
typedef DirectLanFileTransferChunkHandler =
    Future<HubFileTransferChunkResult> Function({
      required String nodeId,
      required String transferId,
      required int offset,
      required Uint8List chunkBytes,
      required bool isLast,
      required String linkId,
    });

/// Standalone Desktop Direct LAN TLS 1.3 Server (`PLG-42`).
///
/// Serves two co-located surfaces on a dedicated TLS socket (completely
/// isolated from the loopback `127.0.0.1` `PolyglotLocalApiServer`):
/// 1. `wss://<host>:<port>/v1/direct/ws`: mutual Ed25519 authenticated Hub
///    Protocol v1 frame channel attached to [HostPeerRouter].
/// 2. Same-port authorized HTTPS file endpoints gated by a per-connection
///    ephemeral `Authorization: Bearer <httpFileToken>` minted during the
///    WebSocket handshake and invalidated the instant that peer disconnects:
///    - `GET /v1/nodes/{nodeId}/files/raw`
///    - `PUT /v1/nodes/{nodeId}/transfers/{transferId}/chunks`
final class DirectLanServer {
  DirectLanServer({
    required this.identityStore,
    required this.getTrustCache,
    required this.hostPeerRouter,
    required this.getLocalNodeId,
    this.getLocalDeviceId,
    DirectLanCertStore? certStore,
    InternetAddress? bindAddress,
    this.preferredPort = defaultPort,
    this.handshakeTimeout = defaultHandshakeTimeout,
    this.httpIdleTimeout = defaultHttpIdleTimeout,
    this.transferChunkReadTimeout = defaultTransferChunkReadTimeout,
    this.wsPingInterval = defaultWsPingInterval,
    this.maxConnections = maxConcurrentConnections,
    this.maxInboundFrameBytes = kDefaultHubMaxOutboundFrameBytes,
    this.listNetworkInterfaces,
    this.getAllowedFileRoots,
    this.resolveEntryAsset,
    this.onFileTransferChunk,
    this.onPeerAuthenticated,
    this.onPeerDisconnected,
    this.onUnknownPeerPublicKey,
    this.onLog,
    Random? random,
  }) : assert(maxConnections > 0),
       certStore = certStore ?? MemoryDirectLanCertStore(),
       bindAddress = bindAddress ?? InternetAddress.anyIPv4,
       _random = random ?? Random.secure();

  /// Preferred TCP port for the Direct LAN TLS listener (`PLG-42`); falls back
  /// to an ephemeral OS port (`0`) on bind conflict.
  static const int defaultPort = 37890;

  /// First-frame mutual Ed25519 handshake deadline (`PLG-42`).
  static const Duration defaultHandshakeTimeout = Duration(milliseconds: 500);

  /// WebSocket close code used for failed, untrusted, revoked, or timed-out
  /// direct LAN handshakes (`PLG-42`).
  static const int wsCloseUnauthorized = 4401;

  /// Hard cap on advertised LAN `ip:port` addresses per host, aligned with
  /// [PeerTrustCache.defaultMaxAddrsPerSubnet].
  static const int maxAdvertisedLanAddrs =
      PeerTrustCache.defaultMaxAddrsPerSubnet;

  /// Bounded ceiling on concurrent authenticated + pending direct LAN sockets
  /// per desktop host (`ADR 0015`).
  static const int maxConcurrentConnections = 32;

  /// Pre-authentication UTF-8 frame size cap (16 KiB) preventing memory abuse
  /// before Ed25519 identity verification succeeds.
  static const int maxHandshakeFrameBytes = 16 * 1024;

  /// Per-chunk raw binary upload ceiling (2 MiB), aligned with
  /// `HubClientTransport.maxUploadChunkBytes`.
  static const int maxUploadChunkBytes = 2 * 1024 * 1024;

  /// RFC 6455 control Ping keepalive interval enabled after handshake succeeds.
  static const Duration defaultWsPingInterval = Duration(seconds: 20);

  /// Tight HTTP keep-alive idle timeout preventing slow/idle LAN clients from
  /// pinning server sockets (`PLG-42`).
  static const Duration defaultHttpIdleTimeout = Duration(seconds: 15);

  /// Bounded body-read timeout for `PUT /transfers/{transferId}/chunks`.
  static const Duration defaultTransferChunkReadTimeout = Duration(seconds: 15);

  static const String directWsPath = '/v1/direct/ws';

  /// Matches virtual, container, hypervisor, and VPN tunnel network interface
  /// names excluded from physical LAN advertisement (`PLG-42`).
  static final RegExp _virtualInterfaceNameRe = RegExp(
    r'(^|[\s_\-.()])('
    r'wsl\d*|vethernet|docker\d*|hyper-?v|tailscale\d*|utun\d*|tun\d*|tap\d*|'
    r'veth\w*|virbr\d*|vmnet\d*|vboxnet\d*|wg\d*|zt\w*|br-[0-9a-f]+|loopback'
    r')($|[\s_\-.()])',
    caseSensitive: false,
  );

  final DesktopPeerIdentityStore identityStore;
  final PeerTrustCache Function() getTrustCache;
  final HostPeerRouter hostPeerRouter;
  final String Function() getLocalNodeId;
  final String Function()? getLocalDeviceId;
  final DirectLanCertStore certStore;
  final InternetAddress bindAddress;
  final int preferredPort;
  final Duration handshakeTimeout;
  final Duration httpIdleTimeout;
  final Duration transferChunkReadTimeout;
  final Duration? wsPingInterval;
  final int maxConnections;
  final int maxInboundFrameBytes;
  final DirectLanNetworkInterfaceLister? listNetworkInterfaces;
  final Iterable<String> Function()? getAllowedFileRoots;
  final EntryAssetRawEntryResolver? resolveEntryAsset;
  final DirectLanFileTransferChunkHandler? onFileTransferChunk;
  final void Function(String linkId, PeerTrustRecord peer)? onPeerAuthenticated;
  final void Function(String linkId)? onPeerDisconnected;
  final void Function(String peerPublicKeyHex)? onUnknownPeerPublicKey;
  final void Function(String message)? onLog;
  final Random _random;

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _requestSub;
  DirectLanTlsBundle? _tlsBundle;
  List<String> _lanAddrs = const <String>[];
  Future<void>? _startFuture;
  int _lifecycleGen = 0;
  int _linkSeq = 0;
  int _upgradingConnections = 0;
  bool _disposed = false;

  final Set<_PendingHandshake> _pendingHandshakes = <_PendingHandshake>{};
  final Map<String, _ActiveDirectPeerSession> _activeSessions =
      <String, _ActiveDirectPeerSession>{};

  /// Whether the TLS listener is currently bound and accepting connections.
  bool get isRunning => _server != null;

  /// Bound local TCP port when running, or `null` when stopped.
  int? get boundPort => _server?.port;

  /// Canonical 64-character lowercase hex SHA-256 leaf TLS cert fingerprint,
  /// or `null` if not yet started.
  String? get certFingerprint => _tlsBundle?.certFingerprint;

  /// Currently discovered physical LAN `ip:port` endpoints (at most 8).
  List<String> get lanAddrs => _lanAddrs;

  /// Number of currently authenticated, open direct LAN peer connections.
  int get activeConnectionCount => _activeSessions.length;

  /// Current [PeerDirectHints] suitable for advertising in `node.register` /
  /// `node.inventory`, or `null` when the server is stopped.
  PeerDirectHints? get currentDirectHints {
    if (!isRunning) return null;
    final fp = _tlsBundle?.certFingerprint;
    if (fp == null || fp.isEmpty) return null;
    return PeerDirectHints(lanAddrs: _lanAddrs, certFingerprint: fp);
  }

  /// Starts the Direct LAN TLS 1.3 listener (idempotent, single-flight).
  Future<void> start() {
    if (_disposed) {
      return Future<void>.value();
    }
    if (_server != null) {
      return Future<void>.value();
    }
    final inflight = _startFuture;
    if (inflight != null) return inflight;

    final startGen = _lifecycleGen;
    final future = _startInternal(startGen);
    _startFuture = future;
    return future.whenComplete(() {
      if (identical(_startFuture, future)) {
        _startFuture = null;
      }
    });
  }

  Future<void> _startInternal(int startGen) async {
    await identityStore.loadOrCreate();
    final bundle = await certStore.loadOrCreate();
    if (_disposed || _lifecycleGen != startGen) return;

    final securityContext = bundle.buildSecurityContext();
    HttpServer server;
    try {
      server = await HttpServer.bindSecure(
        bindAddress,
        preferredPort,
        securityContext,
        shared: false,
      );
    } on SocketException catch (err) {
      if (preferredPort == 0) rethrow;
      onLog?.call(
        'Direct LAN TLS port $preferredPort unavailable (${err.message}); '
        'falling back to ephemeral port.',
      );
      server = await HttpServer.bindSecure(
        bindAddress,
        0,
        securityContext,
        shared: false,
      );
    }

    server.idleTimeout = httpIdleTimeout;

    if (_disposed || _lifecycleGen != startGen) {
      await server.close(force: true);
      return;
    }

    final discoveredAddrs = await _discoverCurrentLanAddrs(server.port);
    if (_disposed || _lifecycleGen != startGen) {
      await server.close(force: true);
      return;
    }

    // Atomically publish server handle, discovered LAN addresses, and listener
    // subscription only after all async startup steps pass lifecycle checks.
    _tlsBundle = bundle;
    _lanAddrs = discoveredAddrs;
    _server = server;
    _requestSub = server.listen(
      (req) => unawaited(_handleHttpRequest(req)),
      onError: (Object err) {
        onLog?.call('Direct LAN TLS server error: $err');
      },
      cancelOnError: false,
    );
    onLog?.call(
      'Direct LAN TLS server listening on ${bindAddress.address}:${server.port} '
      '(lanAddrs=${_lanAddrs.length}, fp=${bundle.certFingerprint.substring(0, 12)}...).',
    );
  }

  /// Refreshes the advertised physical LAN `ip:port` list while running.
  Future<List<String>> refreshLanAddresses() async {
    final port = _server?.port;
    if (port == null) {
      _lanAddrs = const <String>[];
      return _lanAddrs;
    }
    _lanAddrs = await _discoverCurrentLanAddrs(port);
    return _lanAddrs;
  }

  /// Disconnects any active direct LAN peers whose Ed25519 public key is no
  /// longer present in [getTrustCache], invalidating their HTTP file tokens
  /// immediately.
  Future<int> disconnectRevokedPeers() async {
    final trustCache = getTrustCache();
    final revoked = <_ActiveDirectPeerSession>[
      for (final session in _activeSessions.values)
        if (!trustCache.isPublicKeyTrusted(session.peerPublicKey)) session,
    ];
    for (final session in revoked) {
      await session.close(wsCloseUnauthorized, 'peer_revoked');
    }
    return revoked.length;
  }

  /// Cleanly stops the TLS listener, closes all pending handshakes and active
  /// direct peer connections, and invalidates all issued `httpFileToken`s.
  Future<void> stop({String reason = 'server_stopped'}) async {
    _lifecycleGen += 1;
    final server = _server;
    _server = null;
    _lanAddrs = const <String>[];

    final sub = _requestSub;
    _requestSub = null;
    if (sub != null) {
      await sub.cancel();
    }

    final pending = _pendingHandshakes.toList(growable: false);
    _pendingHandshakes.clear();
    for (final h in pending) {
      await h.abort(wsCloseUnauthorized, reason);
    }

    final active = _activeSessions.values.toList(growable: false);
    _activeSessions.clear();
    for (final session in active) {
      await session.close(WebSocketStatus.goingAway, reason);
    }

    if (server != null) {
      await server.close(force: true);
    }
  }

  /// Permanently disposes this server instance and releases its port and links.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await stop(reason: 'server_disposed');
  }

  // ---------------------------------------------------------------------------
  // Physical LAN Interface Discovery
  // ---------------------------------------------------------------------------

  Future<List<String>> _discoverCurrentLanAddrs(int port) async {
    try {
      final interfaces = listNetworkInterfaces != null
          ? await listNetworkInterfaces!()
          : (await NetworkInterface.list(
              type: InternetAddressType.IPv4,
              includeLoopback: false,
              includeLinkLocal: false,
            )).map(
              (iface) => DirectLanNetworkInterface(
                name: iface.name,
                addresses: iface.addresses,
              ),
            ).toList(growable: false);
      return discoverPhysicalLanAddrs(interfaces: interfaces, port: port);
    } catch (err) {
      onLog?.call('Failed to enumerate physical LAN interfaces: $err');
      return const <String>[];
    }
  }

  /// Pure deterministic filter extracting up to [maxAddrs] physical LAN IPv4
  /// `ip:port` endpoints from [interfaces].
  ///
  /// Excludes loopback (`127.0.0.0/8`), APIPA link-local (`169.254.0.0/16`),
  /// unspecified (`0.0.0.0`), multicast (`224.0.0.0/4`), and common virtual
  /// adapters (WSL2, `vEthernet`, Docker, Hyper-V, Tailscale, `utun`, `tun`,
  /// `tap`, etc.), prioritizing RFC 1918 private LAN addresses first.
  static List<String> discoverPhysicalLanAddrs({
    required Iterable<DirectLanNetworkInterface> interfaces,
    required int port,
    int maxAddrs = maxAdvertisedLanAddrs,
  }) {
    if (port <= 0 || maxAddrs <= 0) return const <String>[];
    final privateAddrs = <String>[];
    final otherAddrs = <String>[];
    final seen = <String>{};

    for (final iface in interfaces) {
      if (isVirtualInterfaceName(iface.name)) continue;
      for (final addr in iface.addresses) {
        if (addr.type != InternetAddressType.IPv4) continue;
        if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) continue;
        final raw = addr.rawAddress;
        if (raw.length != 4) continue;
        if (_isExcludedIpv4(raw)) continue;

        final formatted = '${addr.address}:$port';
        if (!seen.add(formatted)) continue;
        if (_isRfc1918Ipv4(raw)) {
          privateAddrs.add(formatted);
        } else {
          otherAddrs.add(formatted);
        }
      }
    }

    final combined = <String>[...privateAddrs, ...otherAddrs];
    if (combined.length > maxAddrs) {
      combined.removeRange(maxAddrs, combined.length);
    }
    return List<String>.unmodifiable(combined);
  }

  /// Returns `true` when [name] matches a known virtual/container/tunnel
  /// network adapter name.
  static bool isVirtualInterfaceName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    return _virtualInterfaceNameRe.hasMatch(trimmed);
  }

  static bool _isExcludedIpv4(Uint8List raw) {
    final a = raw[0];
    final b = raw[1];
    // 0.0.0.0/8 (unspecified), 127.0.0.0/8 (loopback),
    // 169.254.0.0/16 (APIPA link-local), 198.18.0.0/15 (RFC 2544 benchmark /
    // TUN Fake-IP virtual adapters), 224.0.0.0/4+ (multicast/reserved).
    if (a == 0 || a == 127 || a >= 224) return true;
    if (a == 169 && b == 254) return true;
    if (a == 198 && (b == 18 || b == 19)) return true;
    return false;
  }

  static bool _isRfc1918Ipv4(Uint8List raw) {
    final a = raw[0];
    final b = raw[1];
    if (a == 10) return true;
    if (a == 192 && b == 168) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    return false;
  }

  // ---------------------------------------------------------------------------
  // HTTP / WSS Request Dispatch
  // ---------------------------------------------------------------------------

  Future<void> _handleHttpRequest(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (path == directWsPath) {
        await _handleDirectWsUpgrade(request);
        return;
      }

      final segments = request.uri.pathSegments;
      final isFilesRaw =
          segments.length == 5 &&
          segments[0] == 'v1' &&
          segments[1] == 'nodes' &&
          segments[3] == 'files' &&
          segments[4] == 'raw';
      final isTransferChunks =
          segments.length == 6 &&
          segments[0] == 'v1' &&
          segments[1] == 'nodes' &&
          segments[3] == 'transfers' &&
          segments[5] == 'chunks';

      if (!isFilesRaw && !isTransferChunks) {
        await _writeJsonError(
          request.response,
          HttpStatus.notFound,
          'Not Found',
          code: 'not_found',
        );
        return;
      }

      final authorizedSession = _authenticateHttpFileRequest(request);
      if (authorizedSession == null) {
        await _writeJsonError(
          request.response,
          HttpStatus.unauthorized,
          'Missing or invalid direct LAN file bearer token.',
          code: 'unauthorized',
        );
        return;
      }

      final requestedNodeId = segments[2].trim();
      final localNodeId = getLocalNodeId().trim();
      if (requestedNodeId.isEmpty ||
          localNodeId.isEmpty ||
          requestedNodeId != localNodeId) {
        await _writeJsonError(
          request.response,
          HttpStatus.notFound,
          'Target node not hosted on this direct LAN listener.',
          code: 'node_not_found',
        );
        return;
      }

      if (isFilesRaw) {
        if (request.method != 'GET') {
          await _writeJsonError(
            request.response,
            HttpStatus.methodNotAllowed,
            'GET required for /files/raw.',
            code: 'method_not_allowed',
          );
          return;
        }
        await _handleRawFileGet(request, nodeId: requestedNodeId);
        return;
      }

      if (request.method != 'PUT') {
        await _writeJsonError(
          request.response,
          HttpStatus.methodNotAllowed,
          'PUT required for /transfers/{transferId}/chunks.',
          code: 'method_not_allowed',
        );
        return;
      }
      final transferId = segments[4].trim();
      await _handleTransferChunkPut(
        request,
        nodeId: requestedNodeId,
        transferId: transferId,
        authorizedSession: authorizedSession,
      );
    } catch (err) {
      onLog?.call('Direct LAN request error (${request.uri.path}): $err');
      try {
        await _writeJsonError(
          request.response,
          HttpStatus.internalServerError,
          'Internal server error.',
          code: 'internal_error',
        );
      } catch (_) {
        // Response may already be committed or socket dropped.
      }
    }
  }

  // ---------------------------------------------------------------------------
  // WSS Mutual Ed25519 Handshake (`wss://<host>:<port>/v1/direct/ws`)
  // ---------------------------------------------------------------------------

  Future<void> _handleDirectWsUpgrade(HttpRequest request) async {
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      await _writeJsonError(
        request.response,
        HttpStatus.upgradeRequired,
        'WebSocket upgrade required on $directWsPath.',
        code: 'upgrade_required',
      );
      return;
    }

    if (_activeSessions.length +
            _pendingHandshakes.length +
            _upgradingConnections >=
        maxConnections) {
      await _writeJsonError(
        request.response,
        HttpStatus.serviceUnavailable,
        'Direct LAN server connection limit reached.',
        code: 'too_many_connections',
      );
      return;
    }

    final bundle = _tlsBundle;
    final initialIdentity = identityStore.cachedIdentity;
    if (bundle == null ||
        initialIdentity == null ||
        initialIdentity.isZeroized) {
      await _writeJsonError(
        request.response,
        HttpStatus.serviceUnavailable,
        'Direct LAN server identity is not ready.',
        code: 'server_not_ready',
      );
      return;
    }

    final upgradeGen = _lifecycleGen;
    _upgradingConnections += 1;
    late final WebSocket ws;
    try {
      ws = await WebSocketTransformer.upgrade(request);
    } finally {
      _upgradingConnections -= 1;
    }

    if (_disposed || _server == null || _lifecycleGen != upgradeGen) {
      await _safeCloseWs(ws, WebSocketStatus.goingAway, 'server_stopped');
      return;
    }

    final serverNonce = _generateRandomHex(32);
    final localNodeId = getLocalNodeId().trim();
    final localDeviceId =
        (getLocalDeviceId?.call().trim().isNotEmpty == true)
        ? getLocalDeviceId!().trim()
        : localNodeId;
    final trustCache = getTrustCache();

    late final _PendingHandshake pending;
    _ActiveDirectPeerSession? authenticatedSession;

    // Attach the single WebSocket stream listener synchronously BEFORE sending
    // the challenge so there is zero first-frame race or double-listen error.
    late final StreamSubscription<dynamic> wsSub;
    wsSub = ws.listen(
      (dynamic rawFrame) {
        final session = authenticatedSession;
        if (session != null) {
          session.handleInboundWireFrame(rawFrame);
          return;
        }
        if (pending.completed) return;
        pending.completed = true;
        pending.timeoutTimer?.cancel();
        _pendingHandshakes.remove(pending);

        if (_disposed || _server == null || _lifecycleGen != upgradeGen) {
          unawaited(wsSub.cancel());
          unawaited(_safeCloseWs(ws, WebSocketStatus.goingAway, 'server_stopped'));
          return;
        }

        final authResult = _verifyClientAuthFrame(
          rawFrame: rawFrame,
          certFingerprint: bundle.certFingerprint,
          serverNonce: serverNonce,
        );
        if (authResult.errorReason != null ||
            authResult.trustRecord == null ||
            authResult.transcript == null) {
          onLog?.call(
            'Rejected direct LAN peer handshake: ${authResult.errorReason}',
          );
          unawaited(wsSub.cancel());
          unawaited(
            _safeCloseWs(ws, wsCloseUnauthorized, authResult.errorReason),
          );
          return;
        }

        // Re-read and verify local Ed25519 identity immediately before signing
        // so concurrent clear()/rotate()/zeroize() closes cleanly with 4401
        // instead of throwing an uncaught StateError.
        final currentIdentity = identityStore.cachedIdentity;
        if (currentIdentity == null || currentIdentity.isZeroized) {
          onLog?.call(
            'Rejected direct LAN peer handshake: host identity unavailable or zeroized.',
          );
          unawaited(wsSub.cancel());
          unawaited(
            _safeCloseWs(ws, wsCloseUnauthorized, 'identity_unavailable'),
          );
          return;
        }

        final peerRecord = authResult.trustRecord!;
        final transcript = authResult.transcript!;
        final String serverSigHex;
        try {
          serverSigHex = currentIdentity.signHex(
            transcript.toServerSigningBytes(),
          );
        } catch (err) {
          onLog?.call('Direct LAN host signature failed: $err');
          unawaited(wsSub.cancel());
          unawaited(
            _safeCloseWs(ws, wsCloseUnauthorized, 'identity_unavailable'),
          );
          return;
        }
        final httpFileToken = _generateRandomHex(32);
        final linkId = 'lan_${++_linkSeq}_${peerRecord.nodeId}';

        if (wsPingInterval != null) {
          ws.pingInterval = wsPingInterval;
        }

        final readyPayload = <String, Object?>{
          ...DirectReadyPayload(
            nodeId: localNodeId,
            deviceId: localDeviceId,
            peerPublicKey: currentIdentity.publicKeyHex,
            serverSignature: serverSigHex,
            revocationEpoch: getTrustCache().revocationEpoch,
            accepted: true,
          ).toJson(),
          'httpFileToken': httpFileToken,
        };
        final readyEnv = HubEnvelope(
          type: DirectAuthMessageType.ready,
          nodeId: localNodeId.isNotEmpty ? localNodeId : null,
          payload: readyPayload,
        );

        try {
          ws.add(jsonEncode(readyEnv.toJson()));
        } catch (err) {
          onLog?.call('Failed to send direct.ready frame: $err');
          unawaited(wsSub.cancel());
          unawaited(_safeCloseWs(ws, wsCloseUnauthorized, 'send_ready_failed'));
          return;
        }

        final sessionObj = _ActiveDirectPeerSession(
          linkId: linkId,
          ws: ws,
          wsSub: wsSub,
          peerRecord: peerRecord,
          httpFileToken: httpFileToken,
          maxInboundFrameBytes: maxInboundFrameBytes,
          onClosed: () {
            final removed = _activeSessions.remove(linkId);
            if (removed != null) {
              onPeerDisconnected?.call(linkId);
            }
          },
          onLog: onLog,
        );
        authenticatedSession = sessionObj;
        _activeSessions[linkId] = sessionObj;

        hostPeerRouter.attachLink(
          sessionObj.channel,
          linkId: linkId,
          peerNodeId: peerRecord.nodeId,
          peerDeviceId: peerRecord.deviceId,
          listenIncoming: true,
        );
        onPeerAuthenticated?.call(linkId, peerRecord);
      },
      onError: (Object err) {
        onLog?.call('Direct LAN WebSocket error: $err');
        if (authenticatedSession != null) {
          unawaited(
            authenticatedSession!.handleTransportClosed(reason: err.toString()),
          );
        } else {
          pending.completed = true;
          pending.timeoutTimer?.cancel();
          _pendingHandshakes.remove(pending);
          unawaited(_safeCloseWs(ws, wsCloseUnauthorized, 'socket_error'));
        }
      },
      onDone: () {
        if (authenticatedSession != null) {
          unawaited(
            authenticatedSession!.handleTransportClosed(reason: 'ws_closed'),
          );
        } else {
          pending.completed = true;
          pending.timeoutTimer?.cancel();
          _pendingHandshakes.remove(pending);
        }
      },
      cancelOnError: true,
    );

    pending = _PendingHandshake(ws: ws, sub: wsSub);
    _pendingHandshakes.add(pending);
    pending.timeoutTimer = Timer(handshakeTimeout, () {
      if (pending.completed) return;
      pending.completed = true;
      _pendingHandshakes.remove(pending);
      onLog?.call('Direct LAN peer handshake timed out after $handshakeTimeout.');
      unawaited(pending.abort(wsCloseUnauthorized, 'handshake_timeout'));
    });

    final challengeEnv = HubEnvelope(
      type: DirectAuthMessageType.challenge,
      nodeId: localNodeId.isNotEmpty ? localNodeId : null,
      payload: DirectChallengePayload(
        protocolVersion: kHubProtocolVersion,
        nodeId: localNodeId,
        deviceId: localDeviceId,
        peerPublicKey: initialIdentity.publicKeyHex,
        certFingerprint: bundle.certFingerprint,
        serverNonce: serverNonce,
        revocationEpoch: trustCache.revocationEpoch,
      ).toJson(),
    );

    try {
      ws.add(jsonEncode(challengeEnv.toJson()));
    } catch (err) {
      pending.completed = true;
      pending.timeoutTimer?.cancel();
      _pendingHandshakes.remove(pending);
      onLog?.call('Failed to send direct.challenge frame: $err');
      await pending.abort(wsCloseUnauthorized, 'send_challenge_failed');
    }
  }

  ({
    PeerTrustRecord? trustRecord,
    DirectAuthTranscript? transcript,
    String? errorReason,
  })
  _verifyClientAuthFrame({
    required dynamic rawFrame,
    required String certFingerprint,
    required String serverNonce,
  }) {
    if (rawFrame is! String) {
      return (
        trustRecord: null,
        transcript: null,
        errorReason: 'expected_text_auth_frame',
      );
    }
    if (utf8.encode(rawFrame).length > maxHandshakeFrameBytes) {
      return (
        trustRecord: null,
        transcript: null,
        errorReason: 'auth_frame_too_large',
      );
    }

    Map<String, Object?> decodedMap;
    try {
      final decoded = jsonDecode(rawFrame);
      if (decoded is! Map) {
        return (
          trustRecord: null,
          transcript: null,
          errorReason: 'invalid_json_object',
        );
      }
      decodedMap = decoded.map((k, v) => MapEntry(k.toString(), v));
    } catch (_) {
      return (
        trustRecord: null,
        transcript: null,
        errorReason: 'invalid_json',
      );
    }

    final env = HubEnvelope.fromJson(decodedMap);
    if (env.type != DirectAuthMessageType.auth) {
      return (
        trustRecord: null,
        transcript: null,
        errorReason: 'expected_direct_auth',
      );
    }

    final auth = DirectAuthPayload.fromJson(env.payload);
    final peerPubKeyHex = auth.peerPublicKey.trim();
    final peerPubBytes = DesktopPeerIdentity.tryDecodeValidatedPublicKeyHex(
      peerPubKeyHex,
    );
    if (peerPubBytes == null) {
      return (
        trustRecord: null,
        transcript: null,
        errorReason: 'invalid_or_small_order_public_key',
      );
    }

    final trustCache = getTrustCache();
    final trustRecord = trustCache.byPublicKey(peerPubKeyHex);
    if (trustRecord == null) {
      onUnknownPeerPublicKey?.call(peerPubKeyHex);
      return (
        trustRecord: null,
        transcript: null,
        errorReason: 'untrusted_or_revoked_peer',
      );
    }

    final claimedDeviceId = auth.deviceId.trim();
    if (claimedDeviceId.isNotEmpty &&
        trustRecord.deviceId.isNotEmpty &&
        claimedDeviceId != trustRecord.deviceId) {
      return (
        trustRecord: null,
        transcript: null,
        errorReason: 'device_id_mismatch',
      );
    }

    final sigBytes = _tryDecodeFixedHex(
      auth.signature.trim(),
      expectedByteLength: kEd25519SignatureBytes,
    );
    if (sigBytes == null) {
      return (
        trustRecord: null,
        transcript: null,
        errorReason: 'invalid_signature_encoding',
      );
    }

    late final DirectAuthTranscript transcript;
    late final Uint8List clientSigningBytes;
    try {
      transcript = DirectAuthTranscript(
        certFingerprint: certFingerprint,
        serverNonce: serverNonce,
        clientNonce: auth.clientNonce,
      );
      clientSigningBytes = transcript.toClientSigningBytes();
    } on ArgumentError {
      return (
        trustRecord: null,
        transcript: null,
        errorReason: 'invalid_transcript_nonce',
      );
    }

    final verified = DesktopPeerIdentity.verify(
      publicKey: peerPubBytes,
      message: clientSigningBytes,
      signature: sigBytes,
    );
    if (!verified) {
      return (
        trustRecord: null,
        transcript: null,
        errorReason: 'invalid_signature',
      );
    }

    return (trustRecord: trustRecord, transcript: transcript, errorReason: null);
  }

  // ---------------------------------------------------------------------------
  // Same-Port Authorized HTTPS File Endpoints
  // ---------------------------------------------------------------------------

  _ActiveDirectPeerSession? _authenticateHttpFileRequest(HttpRequest request) {
    final rawAuth = request.headers.value(HttpHeaders.authorizationHeader);
    if (rawAuth == null) return null;
    final trimmed = rawAuth.trim();
    if (trimmed.length <= 7) return null;
    if (trimmed.substring(0, 7).toLowerCase() != 'bearer ') return null;
    final providedToken = trimmed.substring(7).trim();
    if (providedToken.isEmpty) return null;

    final providedBytes = utf8.encode(providedToken);
    final trustCache = getTrustCache();

    _ActiveDirectPeerSession? matched;
    for (final session in _activeSessions.values) {
      if (!session.isOpen) continue;
      final equals = _constantTimeEquals(
        providedBytes,
        session.httpFileTokenBytes,
      );
      if (equals &&
          matched == null &&
          trustCache.isPublicKeyTrusted(session.peerPublicKey)) {
        matched = session;
      }
    }
    return matched;
  }

  Future<void> _handleRawFileGet(
    HttpRequest request, {
    required String nodeId,
  }) async {
    final query = request.uri.queryParameters;
    final rawPath = query['path']?.trim() ?? '';
    final workspacePath = query['workspacePath']?.trim();
    final sessionId = query['sessionId']?.trim() ?? '';
    final entryId = query['entryId']?.trim() ?? '';
    final assetId = query['assetId']?.trim() ?? '';
    final traceEntryId = query['traceEntryId']?.trim();
    final rawMaxWidth = query['maxWidth']?.trim();
    final ifNoneMatch = request.headers.value(HttpHeaders.ifNoneMatchHeader);

    int? maxWidth;
    if (rawMaxWidth != null && rawMaxWidth.isNotEmpty) {
      final parsed = int.tryParse(rawMaxWidth);
      if (parsed == null || parsed <= 0) {
        await _writeJsonError(
          request.response,
          HttpStatus.badRequest,
          'maxWidth must be a positive integer.',
          code: 'invalid_payload',
        );
        return;
      }
      maxWidth = parsed;
    }

    final hasPath = rawPath.isNotEmpty;
    final hasAnyAssetParam =
        sessionId.isNotEmpty || entryId.isNotEmpty || assetId.isNotEmpty;
    if (hasPath == hasAnyAssetParam) {
      await _writeJsonError(
        request.response,
        HttpStatus.badRequest,
        'Specify either path or (sessionId, entryId, assetId), not both.',
        code: 'invalid_payload',
      );
      return;
    }

    final NodeFileStreamSource streamSource;
    if (hasPath) {
      streamSource = PathFileStreamSource(
        path: rawPath,
        workspacePath:
            (workspacePath != null && workspacePath.isNotEmpty)
                ? workspacePath
                : null,
      );
    } else {
      if (sessionId.isEmpty || entryId.isEmpty || assetId.isEmpty) {
        await _writeJsonError(
          request.response,
          HttpStatus.badRequest,
          'Entry asset query requires sessionId, entryId, and assetId.',
          code: 'invalid_payload',
        );
        return;
      }
      streamSource = EntryAssetFileStreamSource(
        source: EntryAssetSource(
          sessionId: sessionId,
          entryId: entryId,
          assetId: assetId,
          traceEntryId:
              (traceEntryId != null && traceEntryId.isNotEmpty)
                  ? traceEntryId
                  : null,
        ),
      );
    }

    final pullEnvelope = HubEnvelope(
      type: HubMessageType.nodeFileStreamPull,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'streamId': 'direct_raw_${DateTime.now().microsecondsSinceEpoch}',
        'source': streamSource.toJson(),
        'maxWidth': ?maxWidth,
        if (ifNoneMatch != null && ifNoneMatch.trim().isNotEmpty)
          'ifNoneMatch': ifNoneMatch.trim(),
      },
    );

    var responded = false;
    HubEnvelope? streamErrorEnvelope;

    await RelayFileStreamUploader.handlePull(
      envelope: pullEnvelope,
      localNodeId: nodeId,
      allowedRoots: getAllowedFileRoots?.call() ?? const <String>[],
      resolveEntry: resolveEntryAsset,
      sendEnvelope: (env) {
        if (env.type == HubMessageType.nodeFileStreamError) {
          streamErrorEnvelope = env;
        }
      },
      uploadStream: ({
        required nodeId,
        required streamId,
        required body,
        required contentType,
        contentLength,
        etag,
      }) async {
        responded = true;
        final resp = request.response;
        resp.statusCode = HttpStatus.ok;
        resp.headers.set(HttpHeaders.contentTypeHeader, contentType);
        resp.headers.set(HttpHeaders.cacheControlHeader, 'private, no-cache');
        if (contentLength != null && contentLength >= 0) {
          resp.contentLength = contentLength;
        }
        if (etag != null && etag.isNotEmpty) {
          resp.headers.set(HttpHeaders.etagHeader, etag);
        }
        await resp.addStream(body);
        await resp.close();
      },
    );

    if (responded) return;

    final errPayload = streamErrorEnvelope?.payload;
    if (errPayload != null) {
      final statusCode = (errPayload['statusCode'] is num)
          ? (errPayload['statusCode']! as num).toInt()
          : HttpStatus.badRequest;
      final etag = (errPayload['etag'] as String?)?.trim();
      if (statusCode == HttpStatus.notModified) {
        final resp = request.response;
        resp.statusCode = HttpStatus.notModified;
        if (etag != null && etag.isNotEmpty) {
          resp.headers.set(HttpHeaders.etagHeader, etag);
        }
        await resp.close();
        return;
      }
      final code = (errPayload['code'] as String?)?.trim() ?? 'read_failed';
      final message =
          (errPayload['message'] as String?)?.trim() ?? 'File read failed.';
      await _writeJsonError(request.response, statusCode, message, code: code);
      return;
    }

    await _writeJsonError(
      request.response,
      HttpStatus.internalServerError,
      'Direct LAN file stream produced no response.',
      code: 'read_failed',
    );
  }

  Future<void> _handleTransferChunkPut(
    HttpRequest request, {
    required String nodeId,
    required String transferId,
    required _ActiveDirectPeerSession authorizedSession,
  }) async {
    if (transferId.isEmpty) {
      await _writeJsonError(
        request.response,
        HttpStatus.badRequest,
        'transferId is required.',
        code: 'invalid_payload',
      );
      return;
    }

    final rawOffset = request.uri.queryParameters['offset']?.trim() ?? '';
    final offset = int.tryParse(rawOffset);
    if (offset == null || offset < 0) {
      await _writeJsonError(
        request.response,
        HttpStatus.badRequest,
        'offset query parameter must be a non-negative integer.',
        code: 'invalid_payload',
      );
      return;
    }

    final rawIsLast =
        request.uri.queryParameters['isLast']?.trim().toLowerCase() ?? '';
    final isLast = rawIsLast == 'true' || rawIsLast == '1';

    final handler = onFileTransferChunk;
    if (handler == null) {
      await _writeJsonError(
        request.response,
        HttpStatus.notImplemented,
        'File transfer chunk handler is not configured on this host.',
        code: 'not_implemented',
      );
      return;
    }

    if (request.contentLength > maxUploadChunkBytes) {
      await _writeJsonError(
        request.response,
        HttpStatus.requestEntityTooLarge,
        'Chunk exceeds maximum allowed size ($maxUploadChunkBytes bytes).',
        code: 'payload_too_large',
      );
      return;
    }

    final builder = BytesBuilder(copy: false);
    var total = 0;
    try {
      await for (final part in request.timeout(transferChunkReadTimeout)) {
        total += part.length;
        if (total > maxUploadChunkBytes) {
          await _writeJsonError(
            request.response,
            HttpStatus.requestEntityTooLarge,
            'Chunk exceeds maximum allowed size ($maxUploadChunkBytes bytes).',
            code: 'payload_too_large',
          );
          return;
        }
        builder.add(part);
      }
    } on TimeoutException {
      await _writeJsonError(
        request.response,
        HttpStatus.requestTimeout,
        'Timed out reading file transfer chunk body.',
        code: 'chunk_read_timeout',
      );
      return;
    }

    // Re-verify the direct peer link is still open and trusted after body
    // reception so a peer disconnected or revoked mid-upload cannot commit
    // chunks to host storage.
    if (!authorizedSession.isOpen ||
        !getTrustCache().isPublicKeyTrusted(authorizedSession.peerPublicKey)) {
      await _writeJsonError(
        request.response,
        HttpStatus.unauthorized,
        'Direct LAN peer session is no longer active or trusted.',
        code: 'unauthorized',
      );
      return;
    }

    try {
      final result = await handler(
        nodeId: nodeId,
        transferId: transferId,
        offset: offset,
        chunkBytes: builder.takeBytes(),
        isLast: isLast,
        linkId: authorizedSession.linkId,
      );
      await _writeJson(request.response, HttpStatus.ok, <String, Object?>{
        'transferId': result.transferId,
        'receivedOffset': result.receivedOffset,
      });
    } on HubRelayException catch (err) {
      await _writeJsonError(
        request.response,
        err.statusCode ?? HttpStatus.badRequest,
        err.message,
        code: err.code ?? 'file_transfer_failed',
      );
    } catch (err) {
      onLog?.call(
        'Direct LAN file transfer chunk handler failed ($transferId): $err',
      );
      await _writeJsonError(
        request.response,
        HttpStatus.internalServerError,
        'File chunk transfer failed.',
        code: 'file_transfer_failed',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Utilities
  // ---------------------------------------------------------------------------

  String _generateRandomHex(int byteLength) {
    final buf = StringBuffer();
    for (var i = 0; i < byteLength; i++) {
      buf.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  static Uint8List? _tryDecodeFixedHex(
    String hex, {
    required int expectedByteLength,
  }) {
    if (hex.length != expectedByteLength * 2) return null;
    final out = Uint8List(expectedByteLength);
    for (var i = 0; i < expectedByteLength; i++) {
      final v = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16);
      if (v == null) return null;
      out[i] = v;
    }
    return out;
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    final maxLen = a.length > b.length ? a.length : b.length;
    var diff = a.length ^ b.length;
    for (var i = 0; i < maxLen; i++) {
      final av = i < a.length ? a[i] : 0;
      final bv = i < b.length ? b[i] : 0;
      diff |= av ^ bv;
    }
    return diff == 0;
  }

  static Future<void> _writeJson(
    HttpResponse response,
    int statusCode,
    Map<String, Object?> body,
  ) async {
    response.statusCode = statusCode;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    await response.close();
  }

  static Future<void> _writeJsonError(
    HttpResponse response,
    int statusCode,
    String message, {
    String? code,
  }) => _writeJson(response, statusCode, <String, Object?>{
    'error': message,
    if (code != null && code.isNotEmpty) 'code': code,
  });

  static Future<void> _safeCloseWs(
    WebSocket ws, [
    int? code,
    String? reason,
  ]) async {
    try {
      await ws.close(code, reason);
    } catch (_) {
      // Ignore close races on already-dropped sockets.
    }
  }
}

// =============================================================================
// Internal Connection & HubFrameChannel Wrappers
// =============================================================================

final class _PendingHandshake {
  _PendingHandshake({required this.ws, required this.sub});

  final WebSocket ws;
  final StreamSubscription<dynamic> sub;
  Timer? timeoutTimer;
  bool completed = false;

  Future<void> abort(int code, String reason) async {
    timeoutTimer?.cancel();
    timeoutTimer = null;
    try {
      await sub.cancel();
    } catch (_) {}
    await DirectLanServer._safeCloseWs(ws, code, reason);
  }
}

final class _ActiveDirectPeerSession {
  _ActiveDirectPeerSession({
    required this.linkId,
    required this.ws,
    required this.wsSub,
    required this.peerRecord,
    required String httpFileToken,
    required this.maxInboundFrameBytes,
    required this.onClosed,
    this.onLog,
  }) : httpFileTokenBytes = Uint8List.fromList(utf8.encode(httpFileToken)) {
    channel = _DirectLanFrameChannel(
      channelId: linkId,
      pinnedNodeId: peerRecord.nodeId,
      ws: ws,
      onCloseRequested: close,
      onLog: onLog,
    );
  }

  final String linkId;
  final WebSocket ws;
  final StreamSubscription<dynamic> wsSub;
  final PeerTrustRecord peerRecord;
  final Uint8List httpFileTokenBytes;
  final int maxInboundFrameBytes;
  final void Function() onClosed;
  final void Function(String message)? onLog;
  late final _DirectLanFrameChannel channel;

  bool _closed = false;

  String get peerPublicKey => peerRecord.peerPublicKey;

  bool get isOpen => !_closed && channel.isOpen;

  void _zeroizeToken() {
    httpFileTokenBytes.fillRange(0, httpFileTokenBytes.length, 0);
  }

  void handleInboundWireFrame(dynamic rawFrame) {
    if (_closed) return;
    if (rawFrame is! String) return;
    if (maxInboundFrameBytes > 0 &&
        (rawFrame.length > maxInboundFrameBytes ||
            utf8.encode(rawFrame).length > maxInboundFrameBytes)) {
      onLog?.call(
        'Closing direct LAN peer "$linkId": inbound frame exceeded '
        '$maxInboundFrameBytes byte limit.',
      );
      unawaited(close(WebSocketStatus.messageTooBig, 'frame_too_large'));
      return;
    }
    try {
      final decoded = jsonDecode(rawFrame);
      if (decoded is! Map) return;
      final map = decoded.map((k, v) => MapEntry(k.toString(), v));
      channel.deliverIncoming(HubEnvelope.fromJson(map));
    } catch (err) {
      onLog?.call('Ignored malformed direct LAN frame on "$linkId": $err');
    }
  }

  Future<void> handleTransportClosed({String? reason}) async {
    if (_closed) return;
    _closed = true;
    _zeroizeToken();
    onClosed();
    await channel.markClosed(reason: reason);
  }

  Future<void> close([int? code, String? reason]) async {
    if (_closed) return;
    _closed = true;
    _zeroizeToken();
    onClosed();
    try {
      await wsSub.cancel();
    } catch (_) {}
    await DirectLanServer._safeCloseWs(ws, code, reason);
    await channel.markClosed(reason: reason);
  }
}

final class _DirectLanFrameChannel implements HubFrameChannel {
  _DirectLanFrameChannel({
    required this.channelId,
    required this.pinnedNodeId,
    required this._ws,
    required this._onCloseRequested,
    this.onLog,
  });

  @override
  final String channelId;

  @override
  HubTransportKind get kind => HubTransportKind.lanDirect;

  @override
  final String? pinnedNodeId;

  final WebSocket _ws;
  final Future<void> Function([int? code, String? reason]) _onCloseRequested;
  final void Function(String message)? onLog;

  final StreamController<HubEnvelope> _incoming =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _health =
      StreamController<HubLinkHealth>.broadcast();
  bool _closed = false;

  @override
  bool get isOpen => !_closed && _ws.readyState == WebSocket.open;

  @override
  Stream<HubEnvelope> get incoming => _incoming.stream;

  @override
  Stream<HubLinkHealth> get healthStream => _health.stream;

  void deliverIncoming(HubEnvelope envelope) {
    if (_closed || _incoming.isClosed) return;
    _incoming.add(envelope);
  }

  @override
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  }) {
    if (!isOpen) {
      throw const HubRelayException(
        'Direct LAN frame channel is closed.',
        code: 'channel_closed',
      );
    }
    final byteLen = utf8.encode(encodedJson).length;
    if (maxFrameBytes > 0 && byteLen > maxFrameBytes) {
      throw HubRelayException(
        'Outbound frame ($byteLen bytes) exceeds maximum limit ($maxFrameBytes bytes).',
        code: 'payload_too_large',
      );
    }
    _ws.add(encodedJson);
  }

  Future<void> markClosed({String? reason}) async {
    if (_closed) return;
    _closed = true;
    if (!_health.isClosed) {
      _health.add(
        HubLinkHealth(
          kind: kind,
          connected: false,
          lastActivityAt: DateTime.now().toUtc(),
          failureReason: reason,
        ),
      );
      await _health.close();
    }
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    await _onCloseRequested(code, reason);
  }
}
