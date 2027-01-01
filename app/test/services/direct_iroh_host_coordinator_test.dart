import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/desktop_peer_identity_store.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/hub_relay_service.dart';
import 'package:polyglot/services/relay/desktop_peer_trust_sync.dart';
import 'package:polyglot/services/relay/direct_iroh_host_coordinator.dart';
import 'package:polyglot/services/relay/direct_lan_server.dart';
import 'package:polyglot/services/relay/host_peer_router.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_manager.dart';
import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart';

import '../helpers/test_fakes.dart';
import '../helpers/test_hub_server.dart';

DesktopPeerIdentity _identityFromByte(int fillByte) {
  final seed = Uint8List.fromList(List<int>.filled(kEd25519SeedBytes, fillByte));
  return DesktopPeerIdentity.fromSeed(seed);
}

// =============================================================================
// Deterministic Pure-Memory Fake Iroh Backend for Desktop Host Tests
// =============================================================================

final class _FakeBiStream implements IrohBiStream {
  _FakeBiStream._(this._inbound, this._outbound);

  static ({_FakeBiStream client, _FakeBiStream server}) createPair() {
    final c2s = StreamController<Uint8List>(
      onCancel: () => Future<void>.value(),
    );
    final s2c = StreamController<Uint8List>(
      onCancel: () => Future<void>.value(),
    );
    return (
      client: _FakeBiStream._(s2c, c2s),
      server: _FakeBiStream._(c2s, s2c),
    );
  }

  final StreamController<Uint8List> _inbound;
  final StreamController<Uint8List> _outbound;
  bool _finished = false;
  bool _closed = false;

  @override
  Stream<Uint8List> readChunks() => _inbound.stream;

  @override
  Future<void> writeBytes(List<int> bytes) async {
    if (_closed || _finished || _outbound.isClosed) {
      throw StateError('Fake bi-stream outbound half is closed.');
    }
    _outbound.add(Uint8List.fromList(bytes));
  }

  @override
  Future<void> finish() async {
    if (_finished) return;
    _finished = true;
    if (!_outbound.isClosed) {
      unawaited(_outbound.close());
    }
  }

  @override
  Future<void> close([String? reason]) async {
    if (_closed) return;
    _closed = true;
    _finished = true;
    if (!_outbound.isClosed) {
      unawaited(_outbound.close());
    }
    if (!_inbound.isClosed) {
      unawaited(_inbound.close());
    }
  }
}

final class _FakeConnection implements IrohConnectionHandle {
  _FakeConnection._({
    required this.remoteEndpointId,
    required List<IrohPathSnapshot> initialPaths,
  }) : _paths = List<IrohPathSnapshot>.unmodifiable(initialPaths);

  static ({_FakeConnection client, _FakeConnection server}) createPair({
    required String clientEndpointId,
    required String serverEndpointId,
  }) {
    final direct = <IrohPathSnapshot>[
      IrohPathSnapshot(
        isDirect: true,
        rttMs: 10,
        remoteAddr: '198.51.100.20:4433',
        observedAt: DateTime.utc(2027, 1, 1),
      ),
    ];
    final client = _FakeConnection._(
      remoteEndpointId: serverEndpointId,
      initialPaths: direct,
    );
    final server = _FakeConnection._(
      remoteEndpointId: clientEndpointId,
      initialPaths: direct,
    );
    client._peer = server;
    server._peer = client;
    return (client: client, server: server);
  }

  late _FakeConnection _peer;
  final Queue<IrohBiStream> _pendingAccepted = Queue<IrohBiStream>();
  final Queue<Completer<IrohBiStream?>> _acceptWaiters =
      Queue<Completer<IrohBiStream?>>();
  final List<_FakeBiStream> _streams = <_FakeBiStream>[];
  final StreamController<List<IrohPathSnapshot>> _pathsController =
      StreamController<List<IrohPathSnapshot>>.broadcast();
  final Completer<void> _closedCompleter = Completer<void>();
  final List<IrohPathSnapshot> _paths;
  bool _closed = false;
  String? closeReason;

  Future<void> get closedFuture => _closedCompleter.future;

  @override
  final String remoteEndpointId;

  @override
  List<IrohPathSnapshot> get paths => _paths;

  @override
  Stream<List<IrohPathSnapshot>> get pathsStream => _pathsController.stream;

  @override
  bool get isClosed => _closed;

  void _enqueueIncoming(_FakeBiStream stream) {
    if (_closed) {
      unawaited(stream.close('connection_closed'));
      return;
    }
    _streams.add(stream);
    if (_acceptWaiters.isNotEmpty) {
      final waiter = _acceptWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(stream);
      }
      return;
    }
    _pendingAccepted.addLast(stream);
  }

  @override
  Future<IrohBiStream> openBiStream() async {
    if (_closed || _peer._closed) {
      throw StateError('Connection is closed.');
    }
    final pair = _FakeBiStream.createPair();
    _streams.add(pair.client);
    _peer._enqueueIncoming(pair.server);
    return pair.client;
  }

  @override
  Future<IrohBiStream?> acceptBiStream() {
    if (_pendingAccepted.isNotEmpty) {
      return Future<IrohBiStream?>.value(_pendingAccepted.removeFirst());
    }
    if (_closed) return Future<IrohBiStream?>.value(null);
    final completer = Completer<IrohBiStream?>();
    _acceptWaiters.addLast(completer);
    return completer.future;
  }

  @override
  Future<void> close({int code = 0, String? reason}) async {
    if (_closed) return;
    _closed = true;
    closeReason = reason;
    if (!_closedCompleter.isCompleted) {
      _closedCompleter.complete();
    }
    while (_acceptWaiters.isNotEmpty) {
      final waiter = _acceptWaiters.removeFirst();
      if (!waiter.isCompleted) waiter.complete(null);
    }
    while (_pendingAccepted.isNotEmpty) {
      await _pendingAccepted.removeFirst().close(reason);
    }
    for (final s in _streams) {
      await s.close(reason);
    }
    if (!_pathsController.isClosed) {
      await _pathsController.close();
    }
    if (!_peer._closed) {
      await _peer.close(code: code, reason: reason);
    }
  }
}

final class _FakeEndpoint implements IrohEndpointHandle {
  _FakeEndpoint(
    this._backend, {
    required this.localEndpointId,
    required this.config,
  });

  final _FakeIrohBackend _backend;
  final IrohEndpointConfig config;
  final StreamController<IrohConnectionHandle> _incoming =
      StreamController<IrohConnectionHandle>.broadcast();
  final List<_FakeConnection> connections = <_FakeConnection>[];
  bool isClosed = false;

  @override
  final String localEndpointId;

  @override
  Stream<IrohConnectionHandle> get incomingConnections => _incoming.stream;

  void _deliver(_FakeConnection conn) {
    if (isClosed) {
      unawaited(conn.close(reason: 'endpoint_closed'));
      return;
    }
    connections.add(conn);
    _incoming.add(conn);
  }

  @override
  Future<IrohConnectionHandle> dial({
    required String remoteEndpointId,
    String alpn = kPolyglotIrohAlpn,
    String? relayUrl,
    List<String> directAddrs = const <String>[],
  }) async {
    if (isClosed) {
      throw const IrohTransportException('Endpoint closed.');
    }
    return _backend._connect(this, remoteEndpointId);
  }

  @override
  Future<void> notifyNetworkChanged() async {}

  @override
  Future<void> close() async {
    if (isClosed) return;
    isClosed = true;
    for (final c in connections) {
      await c.close(reason: 'endpoint_closed');
    }
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

final class _FakeIrohBackend implements IrohTransportBackend {
  final List<IrohEndpointConfig> boundConfigs = <IrohEndpointConfig>[];
  final List<_FakeEndpoint> createdEndpoints = <_FakeEndpoint>[];
  final Map<String, _FakeEndpoint> _activeById = <String, _FakeEndpoint>{};

  /// Optional async hook invoked right before bind() completes, allowing
  /// deterministic interleaving of stop()/rebind() while bind() is in flight.
  Future<void> Function(IrohEndpointConfig config)? beforeBindCompletes;

  @override
  Future<IrohEndpointHandle> bind(IrohEndpointConfig config) async {
    config.validate(requireRelayWhenPublicDisabled: true);
    boundConfigs.add(config);
    if (beforeBindCompletes != null) {
      await beforeBindCompletes!(config);
    }
    final seedHex = config.secretKeySeedHex;
    final derivedPubKey = seedHex != null
        ? DesktopPeerIdentity.fromSeed(_decodeHex(seedHex)).publicKeyHex
        : (config.endpointId ?? _identityFromByte(0x11).publicKeyHex);
    if (config.endpointId != null && config.endpointId != derivedPubKey) {
      throw const IrohTransportException(
        'Seed does not match endpointId.',
        code: 'endpoint_id_mismatch',
      );
    }
    final ep = _FakeEndpoint(
      this,
      localEndpointId: derivedPubKey,
      config: config,
    );
    createdEndpoints.add(ep);
    _activeById[derivedPubKey] = ep;
    return ep;
  }

  Future<IrohConnectionHandle> _connect(
    _FakeEndpoint dialer,
    String targetId,
  ) async {
    final target = _activeById[targetId];
    if (target == null || target.isClosed) {
      throw IrohTransportException('Peer $targetId is unreachable.');
    }
    final pair = _FakeConnection.createPair(
      clientEndpointId: dialer.localEndpointId,
      serverEndpointId: target.localEndpointId,
    );
    dialer.connections.add(pair.client);
    target._deliver(pair.server);
    return pair.client;
  }

  static Uint8List _decodeHex(String hex) {
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }
}

void main() {
  group('AppSettings.irohRelayUrl validation and persistence', () {
    test('defaults to disabled empty string and validates https:// strictly (P2-3)', () async {
      final tmpDir = Directory.systemTemp.createTempSync('plg43_settings_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final filePath = p.join(tmpDir.path, 'settings.json');
      final service = SettingsService(store: JsonStore(filePath: filePath));
      addTearDown(service.dispose);
      await service.load();

      expect(service.settings.irohRelayUrl, isEmpty);
      expect(service.settings.hasValidIrohRelayUrl, isFalse);

      // Rejects non-HTTPS, hostless, credentials, bare @, query, fragment, and port 0.
      for (final bad in const <String>[
        'http://relay.example.com',
        'ftp://relay.example.com',
        'https://',
        'https://user:pass@relay.example.com/',
        'https://@relay.example.com/',
        'https://relay.example.com/?token=leak',
        'https://relay.example.com/#frag',
        'https://relay.example.com:0/',
        'not a url',
      ]) {
        expect(
          () => service.setIrohRelayUrl(bad),
          throwsArgumentError,
          reason: 'Should reject invalid irohRelayUrl: $bad',
        );
      }

      await service.setIrohRelayUrl('  https://relay.example.com/  ');
      expect(
        service.settings.irohRelayUrl,
        equals('https://relay.example.com/'),
      );
      expect(service.settings.hasValidIrohRelayUrl, isTrue);

      // Persists across reload.
      final reloaded = SettingsService(store: JsonStore(filePath: filePath));
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(
        reloaded.settings.irohRelayUrl,
        equals('https://relay.example.com/'),
      );

      // Clearing to empty disables cleanly.
      await reloaded.setIrohRelayUrl('   ');
      expect(reloaded.settings.irohRelayUrl, isEmpty);
      expect(reloaded.settings.hasValidIrohRelayUrl, isFalse);

      // Tampered non-HTTPS / query / fragment values on disk fail closed to ''.
      for (final tamperedRaw in const <String>[
        'http://relay.example.com/',
        'https://relay.example.com/?q=1',
        'https://@relay.example.com/',
      ]) {
        final tampered = AppSettings.fromJson(<String, Object?>{
          'irohRelayUrl': tamperedRaw,
        });
        expect(tampered.irohRelayUrl, isEmpty);
      }
    });

    test('DesktopPeerTrustSync.mergeNodeDirectoryHints rejects malformed peer irohRelayUrl (P2-3)', () async {
      final identityStore = DesktopPeerIdentityStore(
        protector: MemoryDesktopSecretProtector(),
      );
      final peerIdentity = _identityFromByte(0x71);
      final trustSync = DesktopPeerTrustSync(identityStore: identityStore);
      trustSync.cache.upsert(
        PeerTrustRecord(
          nodeId: 'peer-1',
          deviceId: 'peer-1',
          peerPublicKey: peerIdentity.publicKeyHex,
          trustedAt: DateTime.utc(2027, 1, 1),
        ),
      );

      // Malformed / non-HTTPS peer hints must be ignored.
      for (final badUrl in const <String>[
        'http://relay.example.com/',
        'https://@relay.example.com/',
        'https://relay.example.com/?x=1',
        'https://relay.example.com:0/',
      ]) {
        await trustSync.mergeNodeDirectoryHints(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: 'peer-1',
            deviceId: 'peer-1',
            name: 'Peer 1',
            kind: 'mobile',
            platform: 'android',
            arch: 'arm64',
            appVersion: '1.0.0',
            online: true,
            peerPublicKey: peerIdentity.publicKeyHex,
            directHints: PeerDirectHints(
              irohEndpointId: peerIdentity.publicKeyHex,
              irohRelayUrl: badUrl,
            ),
          ),
        ]);
        expect(
          trustSync.cache.byNodeId('peer-1')?.irohRelayUrl,
          isNull,
          reason: 'Should reject invalid peer irohRelayUrl hint: $badUrl',
        );
      }

      // Valid https:// hint is accepted and normalized.
      await trustSync.mergeNodeDirectoryHints(<HubNodeInfo>[
        HubNodeInfo(
          nodeId: 'peer-1',
          deviceId: 'peer-1',
          name: 'Peer 1',
          kind: 'mobile',
          platform: 'android',
          arch: 'arm64',
          appVersion: '1.0.0',
          online: true,
          peerPublicKey: peerIdentity.publicKeyHex,
          directHints: PeerDirectHints(
            irohEndpointId: peerIdentity.publicKeyHex,
            irohRelayUrl: 'https://relay.example.com/',
          ),
        ),
      ]);
      expect(
        trustSync.cache.byNodeId('peer-1')?.irohRelayUrl,
        equals('https://relay.example.com/'),
      );
    });
  });

  group('DirectIrohHostCoordinator lifecycle, routing, binary parity, revocation & rotation', () {
    test('gates startup strictly, routes control + binary streams, enforces 2 MiB chunk cap, kicks revoked peers, and rebinds on rotation/URL change', () async {
      final tmpDir = Directory.systemTemp.createTempSync('plg43_coord_');
      final workspaceDir = Directory(p.join(tmpDir.path, 'ws'))..createSync();
      final outsideDir = Directory(p.join(tmpDir.path, 'outside'))
        ..createSync();
      final allowedFile = File(p.join(workspaceDir.path, 'hello.txt'))
        ..writeAsStringSync('hello over iroh quic');
      final forbiddenFile = File(p.join(outsideDir.path, 'secret.txt'))
        ..writeAsStringSync('top-secret');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final hostIdentityStore = DesktopPeerIdentityStore(
        protector: MemoryDesktopSecretProtector(),
      );
      final mobileIdentity = _identityFromByte(0x42);
      final untrustedIdentity = _identityFromByte(0x99);
      final trustCache = PeerTrustCache();
      trustCache.upsert(
        PeerTrustRecord(
          nodeId: 'mobile-peer-1',
          deviceId: 'mobile-peer-1',
          peerPublicKey: mobileIdentity.publicKeyHex,
          trustedAt: DateTime.utc(2027, 1, 1),
        ),
      );

      final router = HostPeerRouter();
      final inboundControlFrames = <(String linkId, HubEnvelope env)>[];
      router.onInboundEnvelope = (linkId, env) {
        inboundControlFrames.add((linkId, env));
        router.routeOutbound(
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: 'desktop-host-1',
            correlationId: env.correlationId ?? env.id,
            payload: <String, Object?>{'echoType': env.type},
          ),
        );
      };

      final uploadedChunks = <({
        String nodeId,
        String transferId,
        int offset,
        List<int> bytes,
        bool isLast,
        String linkId,
      })>[];
      var hintsChangeNotifications = 0;

      final backend = _FakeIrohBackend();
      final coordinator = DirectIrohHostCoordinator(
        identityStore: hostIdentityStore,
        getTrustCache: () => trustCache,
        hostPeerRouter: router,
        getLocalNodeId: () => 'desktop-host-1',
        backend: backend,
        getAllowedFileRoots: () => <String>[workspaceDir.path],
        onFileTransferChunk: ({
          required nodeId,
          required transferId,
          required offset,
          required chunkBytes,
          required isLast,
          required linkId,
        }) async {
          uploadedChunks.add((
            nodeId: nodeId,
            transferId: transferId,
            offset: offset,
            bytes: List<int>.from(chunkBytes),
            isLast: isLast,
            linkId: linkId,
          ));
          return HubFileTransferChunkResult(
            transferId: transferId,
            receivedOffset: offset + chunkBytes.length,
          );
        },
        onHintsChanged: () => hintsChangeNotifications += 1,
      );
      addTearDown(() async {
        await coordinator.dispose();
        router.dispose();
      });

      // 1. Does NOT start when identity is not loaded yet.
      await coordinator.syncLifecycle(
        enabled: true,
        irohRelayUrl: 'https://relay.example.com/',
      );
      expect(coordinator.isRunning, isFalse);
      expect(backend.boundConfigs, isEmpty);

      final hostIdentity = await hostIdentityStore.loadOrCreate();
      await coordinator.syncLifecycle(
        enabled: true,
        irohRelayUrl: 'https://relay.example.com/',
      );
      expect(coordinator.isRunning, isTrue);
      expect(coordinator.boundEndpointId, equals(hostIdentity.publicKeyHex));
      expect(
        coordinator.activeRelayUrl,
        equals('https://relay.example.com/'),
      );
      expect(
        coordinator.currentDirectHints,
        equals(
          PeerDirectHints(
            irohEndpointId: hostIdentity.publicKeyHex,
            irohRelayUrl: 'https://relay.example.com/',
          ),
        ),
      );
      expect(backend.boundConfigs.single.allowDefaultPublicRelays, isFalse);
      expect(
        backend.boundConfigs.single.secretKeySeedHex,
        equals(hostIdentity.exportSeedHexForTransport()),
      );

      // 2. Untrusted peer is rejected immediately post-handshake (deterministic wait).
      final untrustedEndpoint = await backend.bind(
        IrohEndpointConfig(
          secretKeySeedHex: untrustedIdentity.exportSeedHexForTransport(),
          endpointId: untrustedIdentity.publicKeyHex,
          customRelayUrl: 'https://relay.example.com/',
        ),
      );
      addTearDown(untrustedEndpoint.close);
      final rejectedConn =
          await untrustedEndpoint.dial(
                remoteEndpointId: hostIdentity.publicKeyHex,
              )
              as _FakeConnection;
      await rejectedConn.closedFuture.timeout(const Duration(seconds: 2));
      expect(rejectedConn.isClosed, isTrue);
      expect(router.hasActiveDirectLinks, isFalse);

      // 3. Trusted mobile peer connects via IrohHubTransportConnector.
      final mobileEndpoint = await backend.bind(
        IrohEndpointConfig(
          secretKeySeedHex: mobileIdentity.exportSeedHexForTransport(),
          endpointId: mobileIdentity.publicKeyHex,
          customRelayUrl: 'https://relay.example.com/',
        ),
      );
      addTearDown(mobileEndpoint.close);

      final mobileConnector = IrohHubTransportConnector(
        endpoint: mobileEndpoint,
        customRelayUrl: 'https://relay.example.com/',
      );
      final boundLink = await mobileConnector.connect(
        PeerRouteCandidate(
          nodeId: 'desktop-host-1',
          peerPublicKey: hostIdentity.publicKeyHex,
          directHints: coordinator.currentDirectHints,
        ),
        trigger: ProbeTrigger.manual,
      );
      addTearDown(boundLink.close);

      // Control plane round-trip via HostPeerRouter.
      final ackCompleter = Completer<HubEnvelope>();
      final sub = boundLink.frameChannel.incoming.listen((env) {
        if (env.type == HubMessageType.ack && !ackCompleter.isCompleted) {
          ackCompleter.complete(env);
        }
      });
      addTearDown(sub.cancel);

      final reqEnv = HubEnvelope(
        id: 'corr-iroh-1',
        correlationId: 'corr-iroh-1',
        type: HubMessageType.nodeSkillsList,
        nodeId: 'desktop-host-1',
      );
      boundLink.frameChannel.sendEncoded(jsonEncode(reqEnv.toJson()));

      final ackEnv = await ackCompleter.future.timeout(
        const Duration(seconds: 2),
      );
      expect(ackEnv.correlationId, equals('corr-iroh-1'));
      expect(ackEnv.payload['echoType'], equals(HubMessageType.nodeSkillsList));
      expect(router.hasActiveDirectLinks, isTrue);
      expect(coordinator.activeConnectionCount, equals(1));

      // 4. Binary file_raw_get parity (allowed read, 304 ETag, 403 traversal, 404 node).
      final binary = boundLink.binaryChannel!;
      final fileRes = await binary.fetchRawStream(
        nodeId: 'desktop-host-1',
        path: allowedFile.path,
      );
      expect(utf8.decode(fileRes.bytes), equals('hello over iroh quic'));
      expect(fileRes.etag, isNotNull);

      final notModifiedRes = await binary.fetchRawStream(
        nodeId: 'desktop-host-1',
        path: allowedFile.path,
        ifNoneMatch: fileRes.etag,
      );
      expect(notModifiedRes.notModified, isTrue);
      expect(notModifiedRes.bytes, isEmpty);

      await expectLater(
        () => binary.fetchRawStream(
          nodeId: 'desktop-host-1',
          path: forbiddenFile.path,
        ),
        throwsA(
          isA<HubRelayException>().having((e) => e.statusCode, 'statusCode', 403),
        ),
      );

      await expectLater(
        () => binary.fetchRawStream(
          nodeId: 'wrong-node-id',
          path: allowedFile.path,
        ),
        throwsA(
          isA<HubRelayException>().having((e) => e.statusCode, 'statusCode', 404),
        ),
      );

      // 5. Binary transfer_chunk_put parity + P2-1 2 MiB chunk ceiling (413).
      final uploadBytes = utf8.encode('chunk-payload-bytes');
      final chunkRes = await binary.uploadChunk(
        nodeId: 'desktop-host-1',
        transferId: 'xfer-1',
        offset: 0,
        chunkBytes: uploadBytes,
        isLast: true,
      );
      expect(chunkRes.transferId, equals('xfer-1'));
      expect(chunkRes.receivedOffset, equals(uploadBytes.length));
      expect(uploadedChunks.length, equals(1));
      expect(uploadedChunks.single.isLast, isTrue);
      expect(uploadedChunks.single.linkId, startsWith('iroh_'));
      expect(
        utf8.decode(uploadedChunks.single.bytes),
        equals('chunk-payload-bytes'),
      );

      final oversizedChunk = Uint8List(
        DirectLanServer.maxUploadChunkBytes + 1,
      );
      await expectLater(
        () => binary.uploadChunk(
          nodeId: 'desktop-host-1',
          transferId: 'xfer-oversize',
          offset: 0,
          chunkBytes: oversizedChunk,
          isLast: true,
        ),
        throwsA(
          isA<HubRelayException>().having((e) => e.statusCode, 'statusCode', 413),
        ),
      );
      expect(uploadedChunks.length, equals(1));

      // 6. Live peer revocation immediately disconnects peer and detaches router link.
      final kicked = await coordinator.revokePeer(
        mobileIdentity.publicKeyHex,
        revokeInTrustCache: true,
      );
      expect(kicked, equals(1));
      expect(boundLink.isOpen, isFalse);
      expect(router.hasActiveDirectLinks, isFalse);
      expect(
        trustCache.isPublicKeyTrusted(mobileIdentity.publicKeyHex),
        isFalse,
      );

      // 7. Key rotation automatically closes old endpoint and rebinds new key.
      final prevEndpoint = backend.createdEndpoints.first;
      final prevNotifications = hintsChangeNotifications;
      final rotatedIdentity = await hostIdentityStore.rotate();
      await coordinator.syncLifecycle(
        enabled: true,
        irohRelayUrl: 'https://relay.example.com/',
      );
      expect(
        rotatedIdentity.publicKeyHex,
        isNot(equals(hostIdentity.publicKeyHex)),
      );
      expect(prevEndpoint.isClosed, isTrue);
      expect(coordinator.boundEndpointId, equals(rotatedIdentity.publicKeyHex));
      expect(hintsChangeNotifications, greaterThan(prevNotifications));

      // 8. Relay URL change rebinds; clearing URL stops cleanly.
      await coordinator.syncLifecycle(
        enabled: true,
        irohRelayUrl: 'https://relay-2.example.com/',
      );
      expect(
        coordinator.activeRelayUrl,
        equals('https://relay-2.example.com/'),
      );
      expect(
        coordinator.currentDirectHints?.irohRelayUrl,
        equals('https://relay-2.example.com/'),
      );

      await coordinator.syncLifecycle(enabled: true, irohRelayUrl: '');
      expect(coordinator.isRunning, isFalse);
      expect(coordinator.currentDirectHints, isNull);
    });

    test('P2-2 regression: stop() or relay URL change during in-flight bind() closes stale endpoint and notifies onHintsChanged', () async {
      final hostIdentityStore = DesktopPeerIdentityStore(
        protector: MemoryDesktopSecretProtector(),
      );
      await hostIdentityStore.loadOrCreate();
      final trustCache = PeerTrustCache();
      final router = HostPeerRouter();
      final backend = _FakeIrohBackend();

      final observedHintsOnChange = <PeerDirectHints?>[];
      late final DirectIrohHostCoordinator coordinator;
      coordinator = DirectIrohHostCoordinator(
        identityStore: hostIdentityStore,
        getTrustCache: () => trustCache,
        hostPeerRouter: router,
        getLocalNodeId: () => 'desktop-host-race',
        backend: backend,
        onHintsChanged: () {
          observedHintsOnChange.add(coordinator.currentDirectHints);
        },
      );
      addTearDown(() async {
        await coordinator.dispose();
        router.dispose();
      });

      // Start initially on relay-1.
      await coordinator.syncLifecycle(
        enabled: true,
        irohRelayUrl: 'https://relay-1.example.com/',
      );
      expect(coordinator.isRunning, isTrue);
      expect(observedHintsOnChange.last?.irohRelayUrl, 'https://relay-1.example.com/');

      // Trigger rebind to relay-2, pause inside bind(), and call stop() mid-bind.
      final bindEntered = Completer<void>();
      final releaseBind = Completer<void>();
      backend.beforeBindCompletes = (cfg) async {
        if (cfg.customRelayUrl == 'https://relay-2.example.com/' &&
            !bindEntered.isCompleted) {
          bindEntered.complete();
          await releaseBind.future;
        }
      };

      final rebindFuture = coordinator.syncLifecycle(
        enabled: true,
        irohRelayUrl: 'https://relay-2.example.com/',
      );
      await bindEntered.future.timeout(const Duration(seconds: 2));

      // Stop arrives while bind() for relay-2 is still in flight.
      final stopFuture = coordinator.stop(reason: 'user_stopped');
      releaseBind.complete();
      await Future.wait(<Future<void>>[rebindFuture, stopFuture]);

      // Stale relay-2 endpoint must have been closed, coordinator stopped, and
      // onHintsChanged fired with null so Hub clears stale advertised hints.
      expect(coordinator.isRunning, isFalse);
      expect(coordinator.currentDirectHints, isNull);
      expect(backend.createdEndpoints.last.isClosed, isTrue);
      expect(observedHintsOnChange.last, isNull);

      // Now test superseded relay URL mid-bind: relay-3 -> relay-4 while relay-3 binds.
      final bind3Entered = Completer<void>();
      final releaseBind3 = Completer<void>();
      backend.beforeBindCompletes = (cfg) async {
        if (cfg.customRelayUrl == 'https://relay-3.example.com/' &&
            !bind3Entered.isCompleted) {
          bind3Entered.complete();
          await releaseBind3.future;
        }
      };

      final start3 = coordinator.syncLifecycle(
        enabled: true,
        irohRelayUrl: 'https://relay-3.example.com/',
      );
      await bind3Entered.future.timeout(const Duration(seconds: 2));
      final start4 = coordinator.syncLifecycle(
        enabled: true,
        irohRelayUrl: 'https://relay-4.example.com/',
      );
      releaseBind3.complete();
      await Future.wait(<Future<void>>[start3, start4]);

      expect(coordinator.isRunning, isTrue);
      expect(coordinator.activeRelayUrl, equals('https://relay-4.example.com/'));
      // Verify relay-3 was NEVER transiently advertised via onHintsChanged!
      expect(
        observedHintsOnChange.any(
          (h) => h?.irohRelayUrl == 'https://relay-3.example.com/',
        ),
        isFalse,
      );
    });
  });

  group('HubRelayService + DirectIrohHostCoordinator integration', () {
    test('publishes irohEndpointId + irohRelayUrl in PeerDirectHints, kicks revoked peers on sync, and stops on unpair', () async {
      final tmpDir = Directory.systemTemp.createTempSync('plg43_hub_int_');
      final workspaceDir = Directory(p.join(tmpDir.path, 'ws'))..createSync();
      final sampleFile = File(p.join(workspaceDir.path, 'readme.md'))
        ..writeAsStringSync('# Polyglot iroh P2P');

      final settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      await settingsService.load();
      await settingsService.setDefaultWorkspace(workspaceDir.path);
      final db = PolyglotDatabase.inMemory();
      final workspaceService = WorkspaceService(
        settingsService: settingsService,
      );
      const runner = NoopProcessRunner();
      final logBuffer = LogBuffer();
      final agentRegistry = AgentRegistry(
        processRunner: runner,
        settingsService: settingsService,
        database: db,
        logBuffer: logBuffer,
      );
      final eventBus = AgentStateEventBus();
      final sessionManager = SessionManager(
        processRunner: runner,
        eventBus: eventBus,
        logBuffer: logBuffer,
        agentRegistry: agentRegistry,
        database: db,
      );

      final hostIdentityStore = DesktopPeerIdentityStore(
        protector: MemoryDesktopSecretProtector(),
      );
      final mobileIdentity = _identityFromByte(0x55);
      var mobileTrustedOnServer = true;
      var serverEpoch = 1;

      final trustSync = DesktopPeerTrustSync(
        identityStore: hostIdentityStore,
        httpExecutor: ({
          required method,
          required uri,
          required bearerToken,
          body,
        }) async {
          if (method == 'PUT' && uri.path.endsWith('/v1/devices/me/peer-key')) {
            return const PeerTrustHttpResponse(
              statusCode: HttpStatus.ok,
              body: <String, Object?>{'ok': true},
            );
          }
          if (method == 'GET' &&
              uri.path.endsWith('/v1/devices/trusted-peers')) {
            return PeerTrustHttpResponse(
              statusCode: HttpStatus.ok,
              body: <String, Object?>{
                'ok': true,
                'revocationEpoch': serverEpoch,
                'peers': <Map<String, Object?>>[
                  if (mobileTrustedOnServer)
                    <String, Object?>{
                      'deviceId': 'mobile-iroh-1',
                      'peerPublicKey': mobileIdentity.publicKeyHex,
                    },
                ],
              },
            );
          }
          return const PeerTrustHttpResponse(
            statusCode: HttpStatus.notFound,
            body: <String, Object?>{},
          );
        },
      );

      final fakeIrohBackend = _FakeIrohBackend();
      final hubServer = await TestHubServer.start();
      final relay = HubRelayService(
        settingsService: settingsService,
        workspaceService: workspaceService,
        agentRegistry: agentRegistry,
        getSessionManager: () => sessionManager,
        logBuffer: logBuffer,
        peerIdentityStore: hostIdentityStore,
        peerTrustSync: trustSync,
        irohBackend: fakeIrohBackend,
        enableDirectLanServer: false,
        autoReconnect: false,
      );
      addTearDown(() async {
        relay.dispose();
        await hubServer.close();
        sessionManager.dispose();
        agentRegistry.dispose();
        workspaceService.dispose();
        settingsService.dispose();
        db.close();
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      // Initially disabled: pairing without irohRelayUrl must NOT bind iroh.
      await relay.pairWithCode(
        serverUrl: hubServer.baseUrl,
        pairingCode: 'TEST-PAIR-1234',
        deviceName: 'Desktop Iroh Host',
      );
      expect(relay.directIrohHost?.isRunning, isFalse);
      expect(fakeIrohBackend.boundConfigs, isEmpty);

      // Configure self-hosted https:// iroh-relay URL -> deterministic stream
      // wait on TestHubServer inventory payload carrying PeerDirectHints.
      final inventoryWithHintsFuture = hubServer.onInventoryPayload
          .firstWhere((p) => p['directHints'] is Map)
          .timeout(const Duration(seconds: 2));
      await relay.setIrohRelayUrl('https://relay.example.com/');
      final inventoryWithHints = await inventoryWithHintsFuture;

      final hostPubKey = hostIdentityStore.cachedIdentity!.publicKeyHex;
      expect(relay.directIrohHost?.isRunning, isTrue);
      expect(relay.directIrohHost?.boundEndpointId, equals(hostPubKey));
      expect(
        relay.directIrohHost?.activeRelayUrl,
        equals('https://relay.example.com/'),
      );

      final publishedHints = PeerDirectHints.fromJson(
        (inventoryWithHints['directHints']! as Map<Object?, Object?>)
            .cast<String, Object?>(),
      );
      expect(publishedHints.irohEndpointId, equals(hostPubKey));
      expect(
        publishedHints.irohRelayUrl,
        equals('https://relay.example.com/'),
      );

      // Ensure trust cache is synced with mobileIdentity.
      await trustSync.syncTrustedPeers(
        baseUri: Uri.parse(hubServer.baseUrl),
        token: settingsService.settings.hubRelayToken,
      );
      expect(
        relay.peerTrustCache.isPublicKeyTrusted(mobileIdentity.publicKeyHex),
        isTrue,
      );

      // Mobile dials Desktop over iroh using the advertised PeerDirectHints.
      final mobileEp = await fakeIrohBackend.bind(
        IrohEndpointConfig(
          secretKeySeedHex: mobileIdentity.exportSeedHexForTransport(),
          endpointId: mobileIdentity.publicKeyHex,
          customRelayUrl: publishedHints.irohRelayUrl,
        ),
      );
      addTearDown(mobileEp.close);

      final connector = IrohHubTransportConnector(
        endpoint: mobileEp,
        customRelayUrl: publishedHints.irohRelayUrl,
      );
      final link = await connector.connect(
        PeerRouteCandidate(
          nodeId: relay.localNodeId,
          peerPublicKey: hostPubKey,
          directHints: publishedHints,
        ),
        trigger: ProbeTrigger.manual,
      );
      addTearDown(link.close);

      final firstFrame = await link.frameChannel.incoming.first.timeout(
        const Duration(seconds: 2),
      );
      expect(firstFrame.type, equals(HubMessageType.nodeInventory));
      expect(relay.directIrohHost?.activeConnectionCount, equals(1));

      // Fetch workspace file over direct iroh binary stream.
      final fetched = await link.binaryChannel!.fetchRawStream(
        nodeId: relay.localNodeId,
        path: sampleFile.path,
      );
      expect(utf8.decode(fetched.bytes), equals('# Polyglot iroh P2P'));

      // Live peer revocation synced via Hub kicks active iroh peer (deterministic wait).
      final linkDisconnectedFuture = link.frameChannel.healthStream
          .firstWhere((h) => !h.connected)
          .timeout(const Duration(seconds: 2));
      mobileTrustedOnServer = false;
      serverEpoch = 2;
      await relay.connect();
      await linkDisconnectedFuture;
      expect(link.isOpen, isFalse);
      expect(relay.directIrohHost?.activeConnectionCount, equals(0));

      // Disabling node sharing stops iroh host; re-enabling restarts it.
      await relay.setShareLocalNode(false);
      expect(relay.directIrohHost?.isRunning, isFalse);
      await relay.setShareLocalNode(true);
      expect(relay.directIrohHost?.isRunning, isTrue);

      // Unpair shuts down iroh host cleanly.
      await relay.unpair();
      expect(relay.directIrohHost?.isRunning, isFalse);
    });
  });
}
