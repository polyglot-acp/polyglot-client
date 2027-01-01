import 'dart:async';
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
import 'package:polyglot/services/relay/direct_lan_cert_store.dart';
import 'package:polyglot/services/relay/direct_lan_server.dart';
import 'package:polyglot/services/relay/host_peer_router.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_manager.dart';
import 'package:polyglot_core/polyglot_core.dart' show HookCrypto;

import '../helpers/fake_acpd_engine_bridge.dart';
import '../helpers/test_fakes.dart';
import '../helpers/test_hub_server.dart';

/// Deterministic seed helper for test Ed25519 identities.
DesktopPeerIdentity _identityFromByte(int fillByte) {
  final seed = Uint8List.fromList(List<int>.filled(kEd25519SeedBytes, fillByte));
  return DesktopPeerIdentity.fromSeed(seed);
}

String _sha256LowerHex(List<int> bytes) {
  final digest = HookCrypto.sha256Bytes(bytes);
  final buf = StringBuffer();
  for (final b in digest) {
    buf.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

/// Opens a real TLS WebSocket connection pinning [expectedFingerprint] via
/// `HttpClient.badCertificateCallback`.
Future<({WebSocket socket, String observedFingerprint})> _connectPinnedWss({
  required int port,
  required String expectedFingerprint,
  String path = DirectLanServer.directWsPath,
}) async {
  String? observedFp;
  final httpClient = HttpClient()
    ..badCertificateCallback = (X509Certificate cert, String host, int p) {
      observedFp = _sha256LowerHex(cert.der);
      return observedFp ==
          DirectAuthTranscript.normalizeCertFingerprint(expectedFingerprint);
    };
  try {
    final ws = await WebSocket.connect(
      'wss://127.0.0.1:$port$path',
      customClient: httpClient,
    );
    return (socket: ws, observedFingerprint: observedFp ?? '');
  } finally {
    httpClient.close(force: false);
  }
}

/// Performs a complete client-side mutual Ed25519 direct LAN handshake over
/// a real TLS [WebSocket] and returns the verified `DirectReadyPayload`,
/// `httpFileToken`, and broadcast stream of subsequent [HubEnvelope] frames.
Future<({
  WebSocket socket,
  Future<HubEnvelope> Function(bool Function(HubEnvelope) predicate) nextFrameWhere,
  StreamSubscription<dynamic> rawSub,
  DirectChallengePayload challenge,
  DirectReadyPayload ready,
  String httpFileToken,
  String observedFingerprint,
})>
_performMutualHandshake({
  required int port,
  required String expectedFingerprint,
  required DesktopPeerIdentity clientIdentity,
  required String clientDeviceId,
  String? clientNodeId,
  String clientNonce = 'client_nonce_0123456789abcdef',
}) async {
  final conn = await _connectPinnedWss(
    port: port,
    expectedFingerprint: expectedFingerprint,
  );
  final ws = conn.socket;
  final receivedFrames = <HubEnvelope>[];
  final frameController = StreamController<HubEnvelope>.broadcast();
  final challengeCompleter = Completer<DirectChallengePayload>();
  final readyCompleter =
      Completer<({DirectReadyPayload ready, String httpFileToken})>();

  final rawSub = ws.listen(
    (dynamic raw) {
      if (raw is! String) return;
      final map = (jsonDecode(raw) as Map<Object?, Object?>).map(
        (k, v) => MapEntry(k.toString(), v),
      );
      final env = HubEnvelope.fromJson(map);
      if (env.type == DirectAuthMessageType.challenge &&
          !challengeCompleter.isCompleted) {
        challengeCompleter.complete(
          DirectChallengePayload.fromJson(env.payload),
        );
        return;
      }
      if (env.type == DirectAuthMessageType.ready &&
          !readyCompleter.isCompleted) {
        final ready = DirectReadyPayload.fromJson(env.payload);
        final token = (env.payload['httpFileToken'] as String?) ?? '';
        readyCompleter.complete((ready: ready, httpFileToken: token));
        return;
      }
      receivedFrames.add(env);
      if (!frameController.isClosed) {
        frameController.add(env);
      }
    },
    onDone: () {
      if (!challengeCompleter.isCompleted) {
        challengeCompleter.completeError(
          StateError('Socket closed before challenge (code=${ws.closeCode})'),
        );
      }
      if (!readyCompleter.isCompleted) {
        readyCompleter.completeError(
          StateError('Socket closed before ready (code=${ws.closeCode})'),
        );
      }
      if (!frameController.isClosed) {
        unawaited(frameController.close());
      }
    },
  );

  Future<HubEnvelope> nextFrameWhere(bool Function(HubEnvelope) predicate) {
    for (final existing in receivedFrames) {
      if (predicate(existing)) {
        return Future<HubEnvelope>.value(existing);
      }
    }
    return frameController.stream.firstWhere(predicate);
  }

  final challenge = await challengeCompleter.future.timeout(
    const Duration(seconds: 5),
  );
  final transcript = DirectAuthTranscript(
    certFingerprint: conn.observedFingerprint,
    serverNonce: challenge.serverNonce,
    clientNonce: clientNonce,
  );
  final clientSigHex = clientIdentity.signHex(
    transcript.toClientSigningBytes(),
  );
  ws.add(
    jsonEncode(
      HubEnvelope(
        type: DirectAuthMessageType.auth,
        payload: DirectAuthPayload(
          deviceId: clientDeviceId,
          nodeId: clientNodeId ?? clientDeviceId,
          peerPublicKey: clientIdentity.publicKeyHex,
          clientNonce: clientNonce,
          signature: clientSigHex,
        ).toJson(),
      ).toJson(),
    ),
  );

  final readyResult = await readyCompleter.future.timeout(
    const Duration(seconds: 5),
  );

  // Verify the host's mutual Ed25519 signature over toServerSigningBytes().
  final serverPubBytes = DesktopPeerIdentity.tryDecodeValidatedPublicKeyHex(
    readyResult.ready.peerPublicKey,
  );
  expect(serverPubBytes, isNotNull);
  final serverSigBytes = Uint8List(kEd25519SignatureBytes);
  final sigHex = readyResult.ready.serverSignature;
  expect(sigHex.length, equals(kEd25519SignatureBytes * 2));
  for (var i = 0; i < kEd25519SignatureBytes; i++) {
    serverSigBytes[i] = int.parse(sigHex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  expect(
    DesktopPeerIdentity.verify(
      publicKey: serverPubBytes!,
      message: transcript.toServerSigningBytes(),
      signature: serverSigBytes,
    ),
    isTrue,
  );

  return (
    socket: ws,
    nextFrameWhere: nextFrameWhere,
    rawSub: rawSub,
    challenge: challenge,
    ready: readyResult.ready,
    httpFileToken: readyResult.httpFileToken,
    observedFingerprint: conn.observedFingerprint,
  );
}

Future<({int statusCode, Uint8List body, HttpHeaders headers})>
_httpsRequest({
  required int port,
  required String expectedFingerprint,
  required String method,
  required String pathAndQuery,
  String? bearerToken,
  String? ifNoneMatch,
  List<int>? bodyBytes,
}) async {
  final client = HttpClient()
    ..badCertificateCallback = (X509Certificate cert, String host, int p) =>
        _sha256LowerHex(cert.der) ==
        DirectAuthTranscript.normalizeCertFingerprint(expectedFingerprint);
  try {
    final uri = Uri.parse('https://127.0.0.1:$port$pathAndQuery');
    final req = await client.openUrl(method, uri);
    if (bearerToken != null) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
    }
    if (ifNoneMatch != null) {
      req.headers.set(HttpHeaders.ifNoneMatchHeader, ifNoneMatch);
    }
    if (bodyBytes != null) {
      req.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/octet-stream',
      );
      req.contentLength = bodyBytes.length;
      req.add(bodyBytes);
    }
    final resp = await req.close();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in resp) {
      builder.add(chunk);
    }
    return (
      statusCode: resp.statusCode,
      body: builder.takeBytes(),
      headers: resp.headers,
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('PLG-42 DirectLanCertStore (pure-Dart ECDSA P-256 X.509 v3)', () {
    test(
      'generates valid self-signed ECDSA P-256 cert, persists with 0600 chmod, and reloads same fingerprint',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('plg42_cert_store_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final certDir = p.join(tmpDir.path, 'tls');
        final chmodCalls = <String>[];

        final store = FileDirectLanCertStore(
          directoryPath: certDir,
          posixChmodRunner: (mode, path) async {
            chmodCalls.add('$mode:${p.basename(path)}');
            return 0;
          },
        );

        final first = await store.loadOrCreate();
        expect(first.certificatePem, contains('-----BEGIN CERTIFICATE-----'));
        expect(first.privateKeyPem, contains('-----BEGIN PRIVATE KEY-----'));
        expect(first.certFingerprint, matches(RegExp(r'^[0-9a-f]{64}$')));
        expect(
          first.certFingerprint,
          equals(_sha256LowerHex(first.certificateDer)),
        );
        expect(chmodCalls.any((c) => c.startsWith('700:')), isTrue);
        expect(
          chmodCalls.where((c) => c.startsWith('600:')).length,
          greaterThanOrEqualTo(2),
        );
        expect(File(store.certFilePath).existsSync(), isTrue);
        expect(File(store.keyFilePath).existsSync(), isTrue);

        // Fresh store instance reloads identical PEM and fingerprint from disk.
        final reloadedStore = FileDirectLanCertStore(directoryPath: certDir);
        final second = await reloadedStore.loadOrCreate();
        expect(second.certFingerprint, equals(first.certFingerprint));
        expect(second.certificateDer, equals(first.certificateDer));
        expect(second.notAfterUtc, isNotNull);

        // Corrupted cert file is transparently regenerated on next load.
        await File(store.certFilePath).writeAsString('not-a-valid-pem');
        final recoveredStore = FileDirectLanCertStore(directoryPath: certDir);
        final third = await recoveredStore.loadOrCreate();
        expect(third.certFingerprint, matches(RegExp(r'^[0-9a-f]{64}$')));
        expect(third.certFingerprint, isNot(equals(first.certFingerprint)));

        // On Windows, private key on disk MUST be DPAPI-encrypted (PGDP header),
        // never plaintext PEM.
        if (Platform.isWindows) {
          final rawKeyOnDisk = await File(store.keyFilePath).readAsBytes();
          expect(rawKeyOnDisk.length, greaterThan(4));
          expect(
            utf8.decode(rawKeyOnDisk.sublist(0, 4), allowMalformed: true),
            equals('PGDP'),
          );
          expect(
            utf8.decode(rawKeyOnDisk, allowMalformed: true),
            isNot(contains('PRIVATE KEY')),
          );
        }
      },
    );

    test(
      'fails closed when DPAPI protection fails, zeroizes temporary private key buffers, and guards concurrent clear() during loadOrCreate()',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('plg42_cert_sec_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        // 1. DPAPI fail-closed: refusing to persist plaintext private key.
        final failingProtector = FileDesktopSecretProtector(
          directoryPath: p.join(tmpDir.path, 'dpapi_fail'),
          defaultFileName: FileDirectLanCertStore.defaultKeyFileName,
          enableWindowsDpapi: true,
          dpapiProtectOverride: (_) => null,
        );
        final failStore = FileDirectLanCertStore(
          directoryPath: p.join(tmpDir.path, 'dpapi_fail'),
          keyProtector: failingProtector,
        );
        await expectLater(failStore.loadOrCreate(), throwsA(isA<StateError>()));
        expect(File(failStore.keyFilePath).existsSync(), isFalse);

        // 2. Buffer zeroization spy: buffers passed to writeSecret and returned
        //    from readSecret are wiped in finally blocks.
        Uint8List? observedWriteBuf;
        Uint8List? observedReadBuf;
        final spyProtector = _SpyZeroizeProtector(
          onWriteRef: (buf) => observedWriteBuf = buf,
          onReadRef: (buf) => observedReadBuf = buf,
        );
        final spyDir = p.join(tmpDir.path, 'zeroize');
        final spyStore1 = FileDirectLanCertStore(
          directoryPath: spyDir,
          keyProtector: spyProtector,
        );
        final created = await spyStore1.loadOrCreate();
        expect(observedWriteBuf, isNotNull);
        expect(observedWriteBuf!.every((b) => b == 0), isTrue);

        final spyStore2 = FileDirectLanCertStore(
          directoryPath: spyDir,
          keyProtector: spyProtector,
        );
        final reloaded = await spyStore2.loadOrCreate();
        expect(reloaded.certFingerprint, equals(created.certFingerprint));
        expect(observedReadBuf, isNotNull);
        expect(observedReadBuf!.every((b) => b == 0), isTrue);

        // 3. Concurrent clear() while loadOrCreate() is awaiting _tryLoadPersisted
        //    returning null must NOT resurrect a newly rotated certificate.
        final raceGate = Completer<void>();
        final raceProtector = _GatedNullProtector(raceGate);
        final raceDir = p.join(tmpDir.path, 'clear_race');
        Directory(raceDir).createSync(recursive: true);
        File(
          p.join(raceDir, FileDirectLanCertStore.defaultCertFileName),
        ).writeAsStringSync('placeholder');
        final raceStore = FileDirectLanCertStore(
          directoryPath: raceDir,
          keyProtector: raceProtector,
        );
        final inflightLoad = raceStore.loadOrCreate();
        await raceProtector.readStarted.future;
        await raceStore.clear();
        raceGate.complete();
        await expectLater(inflightLoad, throwsA(isA<StateError>()));
        expect(raceStore.cachedBundle, isNull);
      },
    );
  });

  group('PLG-42 DirectLanServer physical LAN interface filter', () {
    test(
      'filters loopback, APIPA 169.254/16, and virtual adapters (WSL2/vEthernet/Docker/Hyper-V/Tailscale/utun/tun/tap) and caps at 8',
      () {
        final interfaces = <DirectLanNetworkInterface>[
          DirectLanNetworkInterface(
            name: 'lo0',
            addresses: <InternetAddress>[InternetAddress('127.0.0.1')],
          ),
          DirectLanNetworkInterface(
            name: 'vEthernet (WSL (Hyper-V firewall))',
            addresses: <InternetAddress>[InternetAddress('172.29.16.1')],
          ),
          DirectLanNetworkInterface(
            name: 'WSL2',
            addresses: <InternetAddress>[InternetAddress('172.24.0.1')],
          ),
          DirectLanNetworkInterface(
            name: 'Ethernet (WSL)',
            addresses: <InternetAddress>[InternetAddress('172.25.0.1')],
          ),
          DirectLanNetworkInterface(
            name: 'docker0',
            addresses: <InternetAddress>[InternetAddress('172.17.0.1')],
          ),
          DirectLanNetworkInterface(
            name: 'br-a1b2c3d4e5f6',
            addresses: <InternetAddress>[InternetAddress('172.18.0.1')],
          ),
          DirectLanNetworkInterface(
            name: 'Hyper-V Virtual Ethernet Adapter',
            addresses: <InternetAddress>[InternetAddress('192.168.56.1')],
          ),
          DirectLanNetworkInterface(
            name: 'Tailscale',
            addresses: <InternetAddress>[InternetAddress('100.100.10.20')],
          ),
          DirectLanNetworkInterface(
            name: 'utun4',
            addresses: <InternetAddress>[InternetAddress('10.8.0.2')],
          ),
          DirectLanNetworkInterface(
            name: 'tun0',
            addresses: <InternetAddress>[InternetAddress('10.9.0.2')],
          ),
          DirectLanNetworkInterface(
            name: 'tap0',
            addresses: <InternetAddress>[InternetAddress('10.10.0.2')],
          ),
          DirectLanNetworkInterface(
            name: 'Wi-Fi',
            addresses: <InternetAddress>[
              InternetAddress('169.254.12.34'), // APIPA -> excluded
              InternetAddress('224.0.0.1'), // multicast -> excluded
              InternetAddress('192.168.1.42'),
              InternetAddress('192.168.1.42'), // duplicate -> deduped
            ],
          ),
          DirectLanNetworkInterface(
            name: 'en0',
            addresses: <InternetAddress>[
              InternetAddress('198.51.100.5'), // non-RFC1918 -> sorted after
              InternetAddress('10.0.0.15'),
              for (var i = 1; i <= 10; i++) InternetAddress('192.168.50.$i'),
            ],
          ),
        ];

        final addrs = DirectLanServer.discoverPhysicalLanAddrs(
          interfaces: interfaces,
          port: 37890,
        );

        expect(addrs.length, equals(8));
        expect(addrs.first, equals('192.168.1.42:37890'));
        expect(addrs, contains('10.0.0.15:37890'));
        expect(addrs, isNot(contains('127.0.0.1:37890')));
        expect(addrs, isNot(contains('169.254.12.34:37890')));
        expect(addrs, isNot(contains('172.29.16.1:37890')));
        expect(addrs, isNot(contains('172.24.0.1:37890')));
        expect(addrs, isNot(contains('172.25.0.1:37890')));
        expect(addrs, isNot(contains('172.17.0.1:37890')));
        expect(addrs, isNot(contains('100.100.10.20:37890')));
        expect(addrs, isNot(contains('10.8.0.2:37890')));
        expect(addrs, isNot(contains('10.9.0.2:37890')));
        expect(addrs, isNot(contains('10.10.0.2:37890')));
        // RFC 1918 addresses filled all 8 slots ahead of 198.51.100.5.
        expect(addrs, isNot(contains('198.51.100.5:37890')));
      },
    );

    test(
      'excludes RFC 2544 / TUN Fake-IP 198.18.0.0/15 addresses regardless of adapter name',
      () {
        final interfaces = <DirectLanNetworkInterface>[
          DirectLanNetworkInterface(
            name: 'ProxyTunnel',
            addresses: <InternetAddress>[
              InternetAddress('198.18.0.1'),
              InternetAddress('198.19.255.1'),
            ],
          ),
          DirectLanNetworkInterface(
            name: 'Ethernet',
            addresses: <InternetAddress>[InternetAddress('192.168.1.42')],
          ),
        ];

        final addrs = DirectLanServer.discoverPhysicalLanAddrs(
          interfaces: interfaces,
          port: 37890,
        );

        expect(addrs, equals(<String>['192.168.1.42:37890']));
      },
    );
  });

  group('PLG-42 DirectLanServer real loopback TLS 1.3 + Ed25519 + HTTPS files', () {
    late Directory tmpDir;
    late Directory workspaceDir;
    late DesktopPeerIdentityStore hostIdentityStore;
    late PeerTrustCache trustCache;
    late HostPeerRouter peerRouter;
    late DirectLanServer server;
    late DesktopPeerIdentity trustedClientId;
    late List<String> authenticatedLinks;

    setUp(() async {
      tmpDir = Directory.systemTemp.createTempSync('plg42_lan_srv_');
      workspaceDir = Directory(p.join(tmpDir.path, 'workspace'))..createSync();
      hostIdentityStore = DesktopPeerIdentityStore(
        protector: MemoryDesktopSecretProtector(),
      );
      await hostIdentityStore.loadOrCreate();
      trustedClientId = _identityFromByte(0x21);
      trustCache = PeerTrustCache()
        ..upsert(
          PeerTrustRecord(
            nodeId: 'mobile-peer-1',
            deviceId: 'mobile-peer-1',
            peerPublicKey: trustedClientId.publicKeyHex,
            revocationEpoch: 3,
            trustedAt: DateTime.utc(2027, 1, 1),
          ),
        );
      peerRouter = HostPeerRouter();
      authenticatedLinks = <String>[];
      server = DirectLanServer(
        identityStore: hostIdentityStore,
        getTrustCache: () => trustCache,
        hostPeerRouter: peerRouter,
        getLocalNodeId: () => 'desktop-node-1',
        getLocalDeviceId: () => 'desktop-node-1',
        certStore: MemoryDirectLanCertStore(),
        bindAddress: InternetAddress.loopbackIPv4,
        preferredPort: 0,
        handshakeTimeout: const Duration(milliseconds: 500),
        listNetworkInterfaces: () async => <DirectLanNetworkInterface>[
          DirectLanNetworkInterface(
            name: 'en0',
            addresses: <InternetAddress>[InternetAddress('192.168.1.99')],
          ),
        ],
        getAllowedFileRoots: () => <String>[workspaceDir.path],
        resolveEntryAsset: ({
          required sessionId,
          required entryId,
          traceEntryId,
        }) {
          if (sessionId == 'sess-1' && entryId == 'entry-1') {
            return <String, Object?>{
              'id': 'entry-1',
              'type': 'tool_call',
              'content': <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'content',
                  'content': <String, Object?>{
                    'type': 'image',
                    'mimeType': 'image/png',
                    'data': base64Encode(const <int>[
                      0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a,
                    ]),
                  },
                },
              ],
            };
          }
          return null;
        },
        onFileTransferChunk: ({
          required nodeId,
          required transferId,
          required offset,
          required chunkBytes,
          required isLast,
          required linkId,
        }) async {
          return HubFileTransferChunkResult(
            transferId: transferId,
            receivedOffset: offset + chunkBytes.length,
          );
        },
        onPeerAuthenticated: (linkId, peer) {
          authenticatedLinks.add(linkId);
          peerRouter.routeOutbound(
            HubEnvelope(
              type: HubMessageType.nodeInventory,
              nodeId: 'desktop-node-1',
              payload: <String, Object?>{
                'nodeId': 'desktop-node-1',
                'sessions': const <Object?>[],
              },
            ),
            targetLinkId: linkId,
          );
        },
      );
      await server.start();
    });

    tearDown(() async {
      await server.dispose();
      peerRouter.dispose();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test(
      'succeeds with real TLS certFingerprint pinning, mutual Ed25519 handshake, immediate node.inventory, and HostPeerRouter attachment',
      () async {
        expect(server.isRunning, isTrue);
        expect(server.boundPort, greaterThan(0));
        expect(server.certFingerprint, matches(RegExp(r'^[0-9a-f]{64}$')));
        expect(
          server.currentDirectHints?.lanAddrs,
          equals(<String>['192.168.1.99:${server.boundPort}']),
        );
        expect(
          server.currentDirectHints?.certFingerprint,
          equals(server.certFingerprint),
        );

        final conn = await _performMutualHandshake(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
          clientIdentity: trustedClientId,
          clientDeviceId: 'mobile-peer-1',
        );
        addTearDown(() async {
          await conn.rawSub.cancel();
          await conn.socket.close();
        });

        expect(conn.observedFingerprint, equals(server.certFingerprint));
        expect(conn.ready.accepted, isTrue);
        expect(conn.ready.nodeId, equals('desktop-node-1'));
        expect(conn.httpFileToken, matches(RegExp(r'^[0-9a-f]{64}$')));
        expect(server.activeConnectionCount, equals(1));
        expect(peerRouter.hasActiveDirectLinks, isTrue);
        expect(authenticatedLinks, hasLength(1));

        // Server immediately pushes targeted single-node node.inventory.
        final inv = await conn
            .nextFrameWhere((e) => e.type == HubMessageType.nodeInventory)
            .timeout(const Duration(seconds: 3));
        expect(inv.payload['nodeId'], equals('desktop-node-1'));

        // Wrong pinned fingerprint fails TLS handshake immediately.
        await expectLater(
          _connectPinnedWss(
            port: server.boundPort!,
            expectedFingerprint: '0' * 64,
          ),
          throwsA(isA<HandshakeException>()),
        );
      },
    );

    test(
      'rejects tampered signature, untrusted key, revoked key, small-order key, and handshake timeout with WS Close 4401',
      () async {
        Future<int?> attemptBadAuth({
          required Map<String, Object?> Function(
            DirectChallengePayload challenge,
            String certFp,
          )
          buildAuthFrame,
        }) async {
          final conn = await _connectPinnedWss(
            port: server.boundPort!,
            expectedFingerprint: server.certFingerprint!,
          );
          final ws = conn.socket;
          final closed = Completer<int?>();
          var sentAuth = false;
          final sub = ws.listen(
            (dynamic raw) {
              if (sentAuth || raw is! String) return;
              final env = HubEnvelope.fromJson(
                (jsonDecode(raw) as Map<Object?, Object?>).map(
                  (k, v) => MapEntry(k.toString(), v),
                ),
              );
              if (env.type == DirectAuthMessageType.challenge) {
                sentAuth = true;
                final ch = DirectChallengePayload.fromJson(env.payload);
                ws.add(jsonEncode(buildAuthFrame(ch, conn.observedFingerprint)));
              }
            },
            onDone: () {
              if (!closed.isCompleted) closed.complete(ws.closeCode);
            },
          );
          final code = await closed.future.timeout(const Duration(seconds: 3));
          await sub.cancel();
          return code;
        }

        // 1. Tampered signature (flip last hex nibble).
        final tamperedCode = await attemptBadAuth(
          buildAuthFrame: (ch, fp) {
            final transcript = DirectAuthTranscript(
              certFingerprint: fp,
              serverNonce: ch.serverNonce,
              clientNonce: 'tamper_nonce',
            );
            final goodSig = trustedClientId.signHex(
              transcript.toClientSigningBytes(),
            );
            final lastChar = goodSig.endsWith('0') ? '1' : '0';
            final badSig =
                '${goodSig.substring(0, goodSig.length - 1)}$lastChar';
            return HubEnvelope(
              type: DirectAuthMessageType.auth,
              payload: DirectAuthPayload(
                deviceId: 'mobile-peer-1',
                peerPublicKey: trustedClientId.publicKeyHex,
                clientNonce: 'tamper_nonce',
                signature: badSig,
              ).toJson(),
            ).toJson();
          },
        );
        expect(tamperedCode, equals(DirectLanServer.wsCloseUnauthorized));

        // 2. Untrusted Ed25519 key (valid signature, not in PeerTrustCache).
        final stranger = _identityFromByte(0x77);
        final untrustedCode = await attemptBadAuth(
          buildAuthFrame: (ch, fp) {
            final transcript = DirectAuthTranscript(
              certFingerprint: fp,
              serverNonce: ch.serverNonce,
              clientNonce: 'stranger_nonce',
            );
            return HubEnvelope(
              type: DirectAuthMessageType.auth,
              payload: DirectAuthPayload(
                deviceId: 'stranger-dev',
                peerPublicKey: stranger.publicKeyHex,
                clientNonce: 'stranger_nonce',
                signature: stranger.signHex(transcript.toClientSigningBytes()),
              ).toJson(),
            ).toJson();
          },
        );
        expect(untrustedCode, equals(DirectLanServer.wsCloseUnauthorized));

        // 3. Small-order Ed25519 torsion point (order 4: all zeros).
        final smallOrderCode = await attemptBadAuth(
          buildAuthFrame: (ch, fp) {
            return HubEnvelope(
              type: DirectAuthMessageType.auth,
              payload: DirectAuthPayload(
                deviceId: 'mobile-peer-1',
                peerPublicKey: '0' * 64,
                clientNonce: 'torsion_nonce',
                signature: 'a' * 128,
              ).toJson(),
            ).toJson();
          },
        );
        expect(smallOrderCode, equals(DirectLanServer.wsCloseUnauthorized));

        // 4. Revoked key (previously trusted, then revoked from PeerTrustCache).
        final revokable = _identityFromByte(0x33);
        trustCache.upsert(
          PeerTrustRecord(
            nodeId: 'mobile-revoked',
            deviceId: 'mobile-revoked',
            peerPublicKey: revokable.publicKeyHex,
            revocationEpoch: 4,
            trustedAt: DateTime.utc(2027, 1, 1),
          ),
        );
        trustCache.revokeByNodeId('mobile-revoked', revocationEpoch: 5);
        final revokedCode = await attemptBadAuth(
          buildAuthFrame: (ch, fp) {
            final transcript = DirectAuthTranscript(
              certFingerprint: fp,
              serverNonce: ch.serverNonce,
              clientNonce: 'revoked_nonce',
            );
            return HubEnvelope(
              type: DirectAuthMessageType.auth,
              payload: DirectAuthPayload(
                deviceId: 'mobile-revoked',
                peerPublicKey: revokable.publicKeyHex,
                clientNonce: 'revoked_nonce',
                signature: revokable.signHex(transcript.toClientSigningBytes()),
              ).toJson(),
            ).toJson();
          },
        );
        expect(revokedCode, equals(DirectLanServer.wsCloseUnauthorized));

        // 5. Handshake timeout (never replies to challenge -> 4401).
        final connTimeout = await _connectPinnedWss(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
        );
        final timeoutClosed = Completer<int?>();
        final timeoutSub = connTimeout.socket.listen(
          (_) {},
          onDone: () {
            if (!timeoutClosed.isCompleted) {
              timeoutClosed.complete(connTimeout.socket.closeCode);
            }
          },
        );
        final timeoutCode = await timeoutClosed.future.timeout(
          const Duration(seconds: 3),
        );
        await timeoutSub.cancel();
        expect(timeoutCode, equals(DirectLanServer.wsCloseUnauthorized));
        expect(server.activeConnectionCount, equals(0));
      },
    );

    test(
      'serves authorized GET /files/raw (path, 304 ETag, entry asset, path guard), PUT /transfers/{id}/chunks, 401 without valid live token, and 404 on unknown paths',
      () async {
        final sampleFile = File(p.join(workspaceDir.path, 'hello.txt'));
        await sampleFile.writeAsString('direct-lan-raw-bytes');
        final outsideFile = File(p.join(tmpDir.path, 'secret.txt'));
        await outsideFile.writeAsString('outside-workspace-secret');

        // Unknown path -> 404.
        final unknownResp = await _httpsRequest(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
          method: 'GET',
          pathAndQuery: '/v1/unknown',
        );
        expect(unknownResp.statusCode, equals(HttpStatus.notFound));

        // Missing Authorization header -> 401.
        final unauthResp = await _httpsRequest(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
          method: 'GET',
          pathAndQuery:
              '/v1/nodes/desktop-node-1/files/raw?path=hello.txt&workspacePath=${Uri.encodeQueryComponent(workspaceDir.path)}',
        );
        expect(unauthResp.statusCode, equals(HttpStatus.unauthorized));

        // Authenticate via WSS to obtain ephemeral httpFileToken.
        final conn = await _performMutualHandshake(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
          clientIdentity: trustedClientId,
          clientDeviceId: 'mobile-peer-1',
        );

        // Wrong Bearer token -> 401.
        final wrongTokenResp = await _httpsRequest(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
          method: 'GET',
          pathAndQuery:
              '/v1/nodes/desktop-node-1/files/raw?path=hello.txt&workspacePath=${Uri.encodeQueryComponent(workspaceDir.path)}',
          bearerToken: 'f' * 64,
        );
        expect(wrongTokenResp.statusCode, equals(HttpStatus.unauthorized));

        // Authorized GET /files/raw -> 200 + body + ETag.
        final okResp = await _httpsRequest(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
          method: 'GET',
          pathAndQuery:
              '/v1/nodes/desktop-node-1/files/raw?path=hello.txt&workspacePath=${Uri.encodeQueryComponent(workspaceDir.path)}',
          bearerToken: conn.httpFileToken,
        );
        expect(okResp.statusCode, equals(HttpStatus.ok));
        expect(utf8.decode(okResp.body), equals('direct-lan-raw-bytes'));
        final etag = okResp.headers.value(HttpHeaders.etagHeader);
        expect(etag, isNotNull);

        // Conditional If-None-Match -> 304 Not Modified.
        final notModResp = await _httpsRequest(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
          method: 'GET',
          pathAndQuery:
              '/v1/nodes/desktop-node-1/files/raw?path=hello.txt&workspacePath=${Uri.encodeQueryComponent(workspaceDir.path)}',
          bearerToken: conn.httpFileToken,
          ifNoneMatch: etag,
        );
        expect(notModResp.statusCode, equals(HttpStatus.notModified));
        expect(notModResp.body, isEmpty);

        // Path traversal outside allowed workspace -> 403 Forbidden.
        final escapeResp = await _httpsRequest(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
          method: 'GET',
          pathAndQuery:
              '/v1/nodes/desktop-node-1/files/raw?path=../secret.txt&workspacePath=${Uri.encodeQueryComponent(workspaceDir.path)}',
          bearerToken: conn.httpFileToken,
        );
        expect(escapeResp.statusCode, equals(HttpStatus.forbidden));

        // Authorized catalog entry asset GET /files/raw -> 200 + PNG header bytes.
        final assetResp = await _httpsRequest(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
          method: 'GET',
          pathAndQuery:
              '/v1/nodes/desktop-node-1/files/raw?sessionId=sess-1&entryId=entry-1&assetId=img-0',
          bearerToken: conn.httpFileToken,
        );
        expect(assetResp.statusCode, equals(HttpStatus.ok));
        expect(
          assetResp.body,
          equals(const <int>[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
        );

        // Authorized PUT /transfers/{transferId}/chunks -> 200 + receivedOffset.
        final chunkBytes = utf8.encode('chunk-payload-bytes');
        final putResp = await _httpsRequest(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
          method: 'PUT',
          pathAndQuery:
              '/v1/nodes/desktop-node-1/transfers/xfer_99/chunks?offset=10&isLast=true',
          bearerToken: conn.httpFileToken,
          bodyBytes: chunkBytes,
        );
        expect(putResp.statusCode, equals(HttpStatus.ok));
        final putJson = jsonDecode(utf8.decode(putResp.body)) as Map<String, dynamic>;
        expect(putJson['transferId'], equals('xfer_99'));
        expect(putJson['receivedOffset'], equals(10 + chunkBytes.length));

        // Closing the WSS connection immediately invalidates httpFileToken -> 401.
        final detached = Completer<void>();
        final prevDetach = peerRouter.onLinkDetached;
        peerRouter.onLinkDetached = (res) {
          prevDetach?.call(res);
          if (!detached.isCompleted) detached.complete();
        };
        await conn.socket.close();
        await conn.rawSub.cancel();
        await detached.future.timeout(const Duration(seconds: 3));

        final afterDisconnectResp = await _httpsRequest(
          port: server.boundPort!,
          expectedFingerprint: server.certFingerprint!,
          method: 'GET',
          pathAndQuery:
              '/v1/nodes/desktop-node-1/files/raw?path=hello.txt&workspacePath=${Uri.encodeQueryComponent(workspaceDir.path)}',
          bearerToken: conn.httpFileToken,
        );
        expect(afterDisconnectResp.statusCode, equals(HttpStatus.unauthorized));
      },
    );

    test('falls back to ephemeral port 0 when preferredPort is already occupied', () async {
      final blocker = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(blocker.close);

      final fallbackServer = DirectLanServer(
        identityStore: hostIdentityStore,
        getTrustCache: () => trustCache,
        hostPeerRouter: HostPeerRouter(),
        getLocalNodeId: () => 'desktop-node-2',
        certStore: MemoryDirectLanCertStore(),
        bindAddress: InternetAddress.loopbackIPv4,
        preferredPort: blocker.port,
      );
      addTearDown(fallbackServer.dispose);

      await fallbackServer.start();
      expect(fallbackServer.isRunning, isTrue);
      expect(fallbackServer.boundPort, isNotNull);
      expect(fallbackServer.boundPort, isNot(equals(blocker.port)));
      expect(fallbackServer.boundPort, greaterThan(0));
    });

    test(
      'P1/P2 hardening: enforces maxConnections under burst upgrades, handles zeroized identity with 4401, fails closed on empty localNodeId, avoids double URL decode, bounds inbound WS frame size, and hides internal 500 error details',
      () async {
        // 1. Burst upgrade cap (maxConnections: 2).
        final burstRouter = HostPeerRouter();
        final burstServer = DirectLanServer(
          identityStore: hostIdentityStore,
          getTrustCache: () => trustCache,
          hostPeerRouter: burstRouter,
          getLocalNodeId: () => 'desktop-burst',
          certStore: MemoryDirectLanCertStore(),
          bindAddress: InternetAddress.loopbackIPv4,
          preferredPort: 0,
          maxConnections: 2,
          maxInboundFrameBytes: 256,
          onFileTransferChunk: ({
            required nodeId,
            required transferId,
            required offset,
            required chunkBytes,
            required isLast,
            required linkId,
          }) async {
            if (transferId == 'boom') {
              throw StateError('SECRET_INTERNAL_STACK_DETAIL');
            }
            return HubFileTransferChunkResult(
              transferId: transferId,
              receivedOffset: offset + chunkBytes.length,
            );
          },
        );
        addTearDown(() async {
          await burstServer.dispose();
          burstRouter.dispose();
        });
        await burstServer.start();

        final sockets = <WebSocket>[];
        var rejectedCount = 0;
        await Future.wait(
          List<Future<void>>.generate(6, (_) async {
            try {
              final c = await _connectPinnedWss(
                port: burstServer.boundPort!,
                expectedFingerprint: burstServer.certFingerprint!,
              );
              sockets.add(c.socket);
            } on WebSocketException {
              rejectedCount += 1;
            }
          }),
        );
        expect(sockets.length, lessThanOrEqualTo(2));
        expect(rejectedCount, greaterThanOrEqualTo(4));
        for (final ws in sockets) {
          await ws.close();
        }
        // Wait for server pending handshakes to release.
        final authConn = await _performMutualHandshake(
          port: burstServer.boundPort!,
          expectedFingerprint: burstServer.certFingerprint!,
          clientIdentity: trustedClientId,
          clientDeviceId: 'mobile-peer-1',
        );

        // 2. Single-decode percent-encoded transferId (`xfer%251` -> `xfer%1`,
        //    must not double-decode or throw ArgumentError).
        final pctResp = await _httpsRequest(
          port: burstServer.boundPort!,
          expectedFingerprint: burstServer.certFingerprint!,
          method: 'PUT',
          pathAndQuery:
              '/v1/nodes/desktop-burst/transfers/xfer%251/chunks?offset=0',
          bearerToken: authConn.httpFileToken,
          bodyBytes: utf8.encode('abc'),
        );
        expect(pctResp.statusCode, equals(HttpStatus.ok));
        final pctJson =
            jsonDecode(utf8.decode(pctResp.body)) as Map<String, dynamic>;
        expect(pctJson['transferId'], equals('xfer%1'));
        expect(pctJson['receivedOffset'], equals(3));

        // 3. Internal handler exception returns generic 500 without leaking
        //    raw exception text.
        final boomResp = await _httpsRequest(
          port: burstServer.boundPort!,
          expectedFingerprint: burstServer.certFingerprint!,
          method: 'PUT',
          pathAndQuery:
              '/v1/nodes/desktop-burst/transfers/boom/chunks?offset=0',
          bearerToken: authConn.httpFileToken,
          bodyBytes: utf8.encode('abc'),
        );
        expect(boomResp.statusCode, equals(HttpStatus.internalServerError));
        expect(
          utf8.decode(boomResp.body),
          isNot(contains('SECRET_INTERNAL_STACK_DETAIL')),
        );

        // 4. Oversize post-auth WS frame closes with 1009 Message Too Big.
        final oversizeClosed = Completer<int?>();
        final oversizeSub = authConn.socket.done.then((_) {
          if (!oversizeClosed.isCompleted) {
            oversizeClosed.complete(authConn.socket.closeCode);
          }
        });
        authConn.socket.add('{"x":"${'A' * 512}"}');
        final oversizeCode = await oversizeClosed.future.timeout(
          const Duration(seconds: 3),
        );
        await oversizeSub;
        await authConn.rawSub.cancel();
        expect(oversizeCode, equals(WebSocketStatus.messageTooBig));

        // 5. Zeroized host identity mid-handshake closes cleanly with 4401
        //    instead of crashing with uncaught StateError.
        final zeroizeIdentityStore = DesktopPeerIdentityStore(
          protector: MemoryDesktopSecretProtector(),
        );
        await zeroizeIdentityStore.loadOrCreate();
        final zeroizeRouter = HostPeerRouter();
        final zeroizeServer = DirectLanServer(
          identityStore: zeroizeIdentityStore,
          getTrustCache: () => trustCache,
          hostPeerRouter: zeroizeRouter,
          getLocalNodeId: () => 'desktop-zeroize',
          certStore: MemoryDirectLanCertStore(),
          bindAddress: InternetAddress.loopbackIPv4,
          preferredPort: 0,
        );
        addTearDown(() async {
          await zeroizeServer.dispose();
          zeroizeRouter.dispose();
        });
        await zeroizeServer.start();

        final zeroizeConn = await _connectPinnedWss(
          port: zeroizeServer.boundPort!,
          expectedFingerprint: zeroizeServer.certFingerprint!,
        );
        final zeroizeClosed = Completer<int?>();
        var sentZeroizeAuth = false;
        final zeroizeSub = zeroizeConn.socket.listen(
          (dynamic raw) {
            if (sentZeroizeAuth || raw is! String) return;
            final env = HubEnvelope.fromJson(
              (jsonDecode(raw) as Map<Object?, Object?>).map(
                (k, v) => MapEntry(k.toString(), v),
              ),
            );
            if (env.type == DirectAuthMessageType.challenge) {
              sentZeroizeAuth = true;
              // Zeroize host identity right before sending valid client auth!
              zeroizeIdentityStore.cachedIdentity!.zeroize();
              final ch = DirectChallengePayload.fromJson(env.payload);
              final transcript = DirectAuthTranscript(
                certFingerprint: zeroizeConn.observedFingerprint,
                serverNonce: ch.serverNonce,
                clientNonce: 'zeroize_nonce',
              );
              zeroizeConn.socket.add(
                jsonEncode(
                  HubEnvelope(
                    type: DirectAuthMessageType.auth,
                    payload: DirectAuthPayload(
                      deviceId: 'mobile-peer-1',
                      peerPublicKey: trustedClientId.publicKeyHex,
                      clientNonce: 'zeroize_nonce',
                      signature: trustedClientId.signHex(
                        transcript.toClientSigningBytes(),
                      ),
                    ).toJson(),
                  ).toJson(),
                ),
              );
            }
          },
          onDone: () {
            if (!zeroizeClosed.isCompleted) {
              zeroizeClosed.complete(zeroizeConn.socket.closeCode);
            }
          },
        );
        final zeroizeCode = await zeroizeClosed.future.timeout(
          const Duration(seconds: 3),
        );
        await zeroizeSub.cancel();
        expect(zeroizeCode, equals(DirectLanServer.wsCloseUnauthorized));
        expect(zeroizeRouter.hasActiveDirectLinks, isFalse);

        // 6. Empty localNodeId fails closed with 404 on HTTPS file endpoints.
        final emptyNodeRouter = HostPeerRouter();
        final emptyNodeServer = DirectLanServer(
          identityStore: hostIdentityStore,
          getTrustCache: () => trustCache,
          hostPeerRouter: emptyNodeRouter,
          getLocalNodeId: () => '',
          certStore: MemoryDirectLanCertStore(),
          bindAddress: InternetAddress.loopbackIPv4,
          preferredPort: 0,
        );
        addTearDown(() async {
          await emptyNodeServer.dispose();
          emptyNodeRouter.dispose();
        });
        await emptyNodeServer.start();
        final emptyConn = await _performMutualHandshake(
          port: emptyNodeServer.boundPort!,
          expectedFingerprint: emptyNodeServer.certFingerprint!,
          clientIdentity: trustedClientId,
          clientDeviceId: 'mobile-peer-1',
        );
        final emptyNodeResp = await _httpsRequest(
          port: emptyNodeServer.boundPort!,
          expectedFingerprint: emptyNodeServer.certFingerprint!,
          method: 'GET',
          pathAndQuery: '/v1/nodes/any-node/files/raw?path=hello.txt',
          bearerToken: emptyConn.httpFileToken,
        );
        expect(emptyNodeResp.statusCode, equals(HttpStatus.notFound));
        await emptyConn.rawSub.cancel();
        await emptyConn.socket.close();
      },
    );
  });

  group('PLG-42 HubRelayService thin integration & Relay-drop direct continuity', () {
    test(
      'injects directHints into node.register, keeps direct LAN peer alive when Relay Hub drops, and stops cleanly on setShareLocalNode(false)/unpair/dispose',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('plg42_relay_wiring_');
        final workspaceDir = Directory(p.join(tmpDir.path, 'ws'))..createSync();
        final sampleFile = File(p.join(workspaceDir.path, 'readme.md'));
        await sampleFile.writeAsString('# LAN Direct OK');

        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
        );
        await settingsService.load();
        await settingsService.setDefaultWorkspace(workspaceDir.path);
        final db = PolyglotDatabase.inMemory();
        final workspaceService = WorkspaceService(
          settingsService: settingsService,
        );
        final runner = const NoopProcessRunner();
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
        final fakeEngine = FakeAcpdEngineBridge(autoEchoPrompt: false);

        final hubServer = await TestHubServer.start();
        final peerIdentityStore = DesktopPeerIdentityStore(
          protector: MemoryDesktopSecretProtector(),
        );
        await peerIdentityStore.loadOrCreate();
        final peerTrustSync = DesktopPeerTrustSync(
          identityStore: peerIdentityStore,
        );
        final mobileIdentity = _identityFromByte(0x55);
        peerTrustSync.cache.upsert(
          PeerTrustRecord(
            nodeId: 'mobile-lan-1',
            deviceId: 'mobile-lan-1',
            peerPublicKey: mobileIdentity.publicKeyHex,
            revocationEpoch: 1,
            trustedAt: DateTime.utc(2027, 1, 1),
          ),
        );

        final hostRouter = HostPeerRouter();
        late final HubRelayService relayService;
        final customLanServer = DirectLanServer(
          identityStore: peerIdentityStore,
          getTrustCache: () => peerTrustSync.cache,
          hostPeerRouter: hostRouter,
          getLocalNodeId: () => relayService.localNodeId,
          getLocalDeviceId: () => relayService.localNodeId,
          certStore: MemoryDirectLanCertStore(),
          bindAddress: InternetAddress.loopbackIPv4,
          preferredPort: 0,
          listNetworkInterfaces: () async => <DirectLanNetworkInterface>[
            DirectLanNetworkInterface(
              name: 'en0',
              addresses: <InternetAddress>[InternetAddress('192.168.10.20')],
            ),
          ],
          getAllowedFileRoots: () => <String>[workspaceDir.path],
          onPeerAuthenticated: (linkId, _) {
            relayService.hostPeerRouter.routeOutbound(
              HubEnvelope(
                type: HubMessageType.nodeInventory,
                nodeId: relayService.localNodeId,
                payload: <String, Object?>{
                  'nodeId': relayService.localNodeId,
                  'sessions': const <Object?>[],
                },
              ),
              targetLinkId: linkId,
            );
          },
        );

        relayService = HubRelayService(
          settingsService: settingsService,
          workspaceService: workspaceService,
          agentRegistry: agentRegistry,
          getSessionManager: () => sessionManager,
          logBuffer: logBuffer,
          acpdEngineBridge: fakeEngine.bridge,
          hostPeerRouter: hostRouter,
          peerIdentityStore: peerIdentityStore,
          peerTrustSync: peerTrustSync,
          directLanServer: customLanServer,
          autoReconnect: false,
        );

        addTearDown(() async {
          relayService.dispose();
          await customLanServer.dispose();
          hostRouter.dispose();
          await hubServer.close();
          fakeEngine.dispose();
          sessionManager.dispose();
          agentRegistry.dispose();
          workspaceService.dispose();
          settingsService.dispose();
          db.close();
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        await relayService.pairWithCode(
          serverUrl: hubServer.baseUrl,
          pairingCode: 'TEST-PAIR-1234',
          deviceName: 'Desktop LAN Host',
        );

        expect(customLanServer.isRunning, isTrue);
        expect(customLanServer.boundPort, greaterThan(0));

        // Capture exact outbound node.register and node.inventory frames via
        // an event-driven recording WS endpoint (zero wall-clock polling).
        final capturedRegisterCompleter = Completer<HubEnvelope>();
        final capturedInventoryCompleter = Completer<HubEnvelope>();
        final recordingHttp = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => recordingHttp.close(force: true));
        unawaited(() async {
          await for (final req in recordingHttp) {
            if (req.uri.path == '/v1/ws') {
              final ws = await WebSocketTransformer.upgrade(req);
              ws.listen((dynamic raw) {
                if (raw is! String) return;
                final map = (jsonDecode(raw) as Map<Object?, Object?>).map(
                  (k, v) => MapEntry(k.toString(), v),
                );
                final env = HubEnvelope.fromJson(map);
                if (env.type == HubMessageType.nodeRegister &&
                    !capturedRegisterCompleter.isCompleted) {
                  capturedRegisterCompleter.complete(env);
                  ws.add(
                    jsonEncode(
                      HubEnvelope(
                        type: HubMessageType.ack,
                        correlationId: env.id,
                        payload: const <String, Object?>{'ok': true},
                      ).toJson(),
                    ),
                  );
                } else if (env.type == HubMessageType.nodeInventory &&
                    !capturedInventoryCompleter.isCompleted) {
                  capturedInventoryCompleter.complete(env);
                }
              });
            } else {
              req.response.statusCode = HttpStatus.ok;
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode(const <String, Object?>{
                'ok': true,
                'nodes': <Object?>[],
              }));
              await req.response.close();
            }
          }
        }());

        await settingsService.setHubRelayConfig(
          url: 'http://127.0.0.1:${recordingHttp.port}',
        );
        await relayService.connect();
        final regEnvelope = await capturedRegisterCompleter.future.timeout(
          const Duration(seconds: 3),
        );
        final regHints =
            regEnvelope.payload['directHints'] as Map<Object?, Object?>?;
        expect(regHints, isNotNull);
        expect(
          regHints!['lanAddrs'],
          equals(<String>['192.168.10.20:${customLanServer.boundPort}']),
        );
        expect(
          regHints['certFingerprint'],
          equals(customLanServer.certFingerprint),
        );

        relayService.setDirectHintsProvider(null);
        final invEnvelope = await capturedInventoryCompleter.future.timeout(
          const Duration(seconds: 3),
        );
        final invHints =
            invEnvelope.payload['directHints'] as Map<Object?, Object?>?;
        expect(invHints, isNotNull);
        expect(
          invHints!['lanAddrs'],
          equals(<String>['192.168.10.20:${customLanServer.boundPort}']),
        );
        expect(
          invHints['certFingerprint'],
          equals(customLanServer.certFingerprint),
        );

        // Mobile connects directly over TLS + Ed25519 while Relay Hub is up.
        final directConn = await _performMutualHandshake(
          port: customLanServer.boundPort!,
          expectedFingerprint: customLanServer.certFingerprint!,
          clientIdentity: mobileIdentity,
          clientDeviceId: 'mobile-lan-1',
        );
        final firstInv = await directConn
            .nextFrameWhere((e) => e.type == HubMessageType.nodeInventory)
            .timeout(const Duration(seconds: 3));
        expect(firstInv.payload['nodeId'], equals(relayService.localNodeId));

        // Now sever the central Relay Hub connection completely!
        await relayService.disconnect();
        expect(relayService.isConnected, isFalse);

        // Direct LAN connection MUST remain alive & responsive over HostPeerRouter!
        expect(customLanServer.isRunning, isTrue);
        expect(customLanServer.activeConnectionCount, equals(1));
        expect(relayService.hostPeerRouter.hasActiveDirectLinks, isTrue);

        const rpcCorrId = 'lan_file_read_after_relay_drop';
        final ackFuture = directConn
            .nextFrameWhere(
              (e) =>
                  e.type == HubMessageType.ack &&
                  e.correlationId == rpcCorrId,
            )
            .timeout(const Duration(seconds: 3));
        directConn.socket.add(
          jsonEncode(
            HubEnvelope(
              id: rpcCorrId,
              correlationId: rpcCorrId,
              type: HubMessageType.nodeFileRead,
              nodeId: relayService.localNodeId,
              payload: <String, Object?>{
                'path': sampleFile.path,
                'workspacePath': workspaceDir.path,
              },
            ).toJson(),
          ),
        );
        final readAck = await ackFuture;
        final readFile = readAck.payload['file'] as Map<Object?, Object?>?;
        expect(readFile, isNotNull);
        expect(readFile!['text'], equals('# LAN Direct OK'));

        // Same-port HTTPS file raw stream also still works while Relay is down.
        final rawResp = await _httpsRequest(
          port: customLanServer.boundPort!,
          expectedFingerprint: customLanServer.certFingerprint!,
          method: 'GET',
          pathAndQuery:
              '/v1/nodes/${Uri.encodeComponent(relayService.localNodeId)}/files/raw'
              '?path=readme.md&workspacePath=${Uri.encodeQueryComponent(workspaceDir.path)}',
          bearerToken: directConn.httpFileToken,
        );
        expect(rawResp.statusCode, equals(HttpStatus.ok));
        expect(utf8.decode(rawResp.body), equals('# LAN Direct OK'));

        // Disabling hubRelayShareLocalNode stops DirectLanServer cleanly.
        await relayService.setShareLocalNode(false);
        expect(customLanServer.isRunning, isFalse);
        expect(customLanServer.activeConnectionCount, equals(0));

        // Re-enabling restarts it; unpair() stops it and releases port & links.
        await relayService.setShareLocalNode(true);
        expect(customLanServer.isRunning, isTrue);
        await relayService.unpair();
        expect(customLanServer.isRunning, isFalse);
        expect(customLanServer.boundPort, isNull);

        await directConn.rawSub.cancel();
        await directConn.socket.close();
      },
    );

    test(
      'default HubRelayService wires built-in DirectLanServer inventory push, chunk upload to acpdEngineBridge, dispose cleanup, and supports enableDirectLanServer: false',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('plg42_builtin_lan_');
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
        );
        await settingsService.load();
        await settingsService.setHubRelayConfig(
          nodeId: 'desktop-builtin-1',
          deviceId: 'desktop-builtin-1',
          shareLocalNode: true,
        );
        final db = PolyglotDatabase.inMemory();
        final workspaceService = WorkspaceService(
          settingsService: settingsService,
        );
        final runner = const NoopProcessRunner();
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
        final fakeEngine = FakeAcpdEngineBridge(autoEchoPrompt: false);
        final mobileIdentity = _identityFromByte(0x66);

        final disabledRelay = HubRelayService(
          settingsService: settingsService,
          workspaceService: workspaceService,
          agentRegistry: agentRegistry,
          getSessionManager: () => sessionManager,
          enableDirectLanServer: false,
          autoReconnect: false,
        );
        expect(disabledRelay.directLanServer, isNull);
        disabledRelay.dispose();

        final relay = HubRelayService(
          settingsService: settingsService,
          workspaceService: workspaceService,
          agentRegistry: agentRegistry,
          getSessionManager: () => sessionManager,
          logBuffer: logBuffer,
          acpdEngineBridge: fakeEngine.bridge,
          autoReconnect: false,
        );
        addTearDown(() async {
          relay.dispose();
          fakeEngine.dispose();
          sessionManager.dispose();
          agentRegistry.dispose();
          workspaceService.dispose();
          settingsService.dispose();
          db.close();
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        relay.peerTrustCache.upsert(
          PeerTrustRecord(
            nodeId: 'mobile-builtin-1',
            deviceId: 'mobile-builtin-1',
            peerPublicKey: mobileIdentity.publicKeyHex,
            revocationEpoch: 1,
            trustedAt: DateTime.utc(2027, 1, 1),
          ),
        );

        await relay.startIfEnabled();
        final lan = relay.directLanServer;
        expect(lan, isNotNull);
        expect(lan!.isRunning, isTrue);
        expect(lan.boundPort, greaterThan(0));

        final conn = await _performMutualHandshake(
          port: lan.boundPort!,
          expectedFingerprint: lan.certFingerprint!,
          clientIdentity: mobileIdentity,
          clientDeviceId: 'mobile-builtin-1',
        );
        final inv = await conn
            .nextFrameWhere((e) => e.type == HubMessageType.nodeInventory)
            .timeout(const Duration(seconds: 3));
        expect(inv.payload['nodeId'], equals('desktop-builtin-1'));

        // PUT /transfers/{id}/chunks forwards through acpdEngineBridge.
        final chunkResp = await _httpsRequest(
          port: lan.boundPort!,
          expectedFingerprint: lan.certFingerprint!,
          method: 'PUT',
          pathAndQuery:
              '/v1/nodes/desktop-builtin-1/transfers/xfer_builtin/chunks?offset=0&isLast=true',
          bearerToken: conn.httpFileToken,
          bodyBytes: utf8.encode('hello-chunk'),
        );
        expect(chunkResp.statusCode, equals(HttpStatus.ok));
        final chunkJson =
            jsonDecode(utf8.decode(chunkResp.body)) as Map<String, dynamic>;
        expect(chunkJson['transferId'], equals('xfer_builtin'));
        expect(chunkJson['receivedOffset'], equals(11));

        await conn.rawSub.cancel();
        await conn.socket.close();
      },
    );

    test(
      'P1-3: Ed25519 key rotation during trusted-peers sync (revokedCount == 0) immediately kicks existing direct LAN peer and invalidates its httpFileToken',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('plg42_key_rotate_');
        final workspaceDir = Directory(p.join(tmpDir.path, 'ws'))..createSync();
        await File(p.join(workspaceDir.path, 'note.txt')).writeAsString('hi');

        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
        );
        await settingsService.load();
        await settingsService.setDefaultWorkspace(workspaceDir.path);
        final db = PolyglotDatabase.inMemory();
        final workspaceService = WorkspaceService(
          settingsService: settingsService,
        );
        final runner = const NoopProcessRunner();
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

        final oldMobileId = _identityFromByte(0x81);
        final rotatedMobileId = _identityFromByte(0x82);
        var currentAdvertisedMobilePubKey = oldMobileId.publicKeyHex;
        var currentServerEpoch = 1;

        final hostIdentityStore = DesktopPeerIdentityStore(
          protector: MemoryDesktopSecretProtector(),
        );
        await hostIdentityStore.loadOrCreate();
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
                  'revocationEpoch': currentServerEpoch,
                  'peers': <Map<String, Object?>>[
                    <String, Object?>{
                      'deviceId': 'mobile-rot-1',
                      'peerPublicKey': currentAdvertisedMobilePubKey,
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

        final hubServer = await TestHubServer.start();
        final relay = HubRelayService(
          settingsService: settingsService,
          workspaceService: workspaceService,
          agentRegistry: agentRegistry,
          getSessionManager: () => sessionManager,
          logBuffer: logBuffer,
          peerIdentityStore: hostIdentityStore,
          peerTrustSync: trustSync,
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

        await relay.pairWithCode(
          serverUrl: hubServer.baseUrl,
          pairingCode: 'TEST-PAIR-1234',
          deviceName: 'Desktop Rotate Host',
        );
        // Ensure initial trust cache has oldMobileId.
        await trustSync.syncTrustedPeers(
          baseUri: Uri.parse(hubServer.baseUrl),
          token: settingsService.settings.hubRelayToken,
        );
        expect(
          relay.peerTrustCache.isPublicKeyTrusted(oldMobileId.publicKeyHex),
          isTrue,
        );

        final lan = relay.directLanServer!;
        expect(lan.isRunning, isTrue);

        // Mobile connects over direct LAN using oldMobileId.
        final directConn = await _performMutualHandshake(
          port: lan.boundPort!,
          expectedFingerprint: lan.certFingerprint!,
          clientIdentity: oldMobileId,
          clientDeviceId: 'mobile-rot-1',
        );
        expect(lan.activeConnectionCount, equals(1));

        // Watch for server-initiated disconnect when key rotates.
        final kickedCompleter = Completer<int?>();
        final doneFuture = directConn.socket.done.then((_) {
          if (!kickedCompleter.isCompleted) {
            kickedCompleter.complete(directConn.socket.closeCode);
          }
        });

        // Rotate mobile's Ed25519 key on the server (same deviceId ->
        // revokedCount == 0, status == synced!) and reconnect Relay Hub.
        currentAdvertisedMobilePubKey = rotatedMobileId.publicKeyHex;
        currentServerEpoch = 2;
        await relay.connect();

        final closeCode = await kickedCompleter.future.timeout(
          const Duration(seconds: 3),
        );
        await doneFuture;
        await directConn.rawSub.cancel();
        expect(closeCode, equals(DirectLanServer.wsCloseUnauthorized));
        expect(lan.activeConnectionCount, equals(0));

        // Old httpFileToken MUST be invalidated immediately -> 401.
        final staleResp = await _httpsRequest(
          port: lan.boundPort!,
          expectedFingerprint: lan.certFingerprint!,
          method: 'GET',
          pathAndQuery:
              '/v1/nodes/${Uri.encodeComponent(relay.localNodeId)}/files/raw'
              '?path=note.txt&workspacePath=${Uri.encodeQueryComponent(workspaceDir.path)}',
          bearerToken: directConn.httpFileToken,
        );
        expect(staleResp.statusCode, equals(HttpStatus.unauthorized));
      },
    );
  });
}

final class _SpyZeroizeProtector implements DesktopSecretProtector {
  _SpyZeroizeProtector({required this.onWriteRef, required this.onReadRef});

  final void Function(Uint8List buf) onWriteRef;
  final void Function(Uint8List buf) onReadRef;
  final Map<String, Uint8List> _stored = <String, Uint8List>{};

  @override
  Future<void> writeSecret(String key, Uint8List bytes) async {
    onWriteRef(bytes);
    _stored[key] = Uint8List.fromList(bytes);
  }

  @override
  Future<Uint8List?> readSecret(String key) async {
    final saved = _stored[key];
    if (saved == null) return null;
    final copy = Uint8List.fromList(saved);
    onReadRef(copy);
    return copy;
  }

  @override
  Future<void> deleteSecret(String key) async {
    _stored.remove(key);
  }
}

final class _GatedNullProtector implements DesktopSecretProtector {
  _GatedNullProtector(this._gate);

  final Completer<void> _gate;
  final Completer<void> readStarted = Completer<void>();

  @override
  Future<Uint8List?> readSecret(String key) async {
    if (!readStarted.isCompleted) readStarted.complete();
    await _gate.future;
    return null;
  }

  @override
  Future<void> writeSecret(String key, Uint8List bytes) async {}

  @override
  Future<void> deleteSecret(String key) async {}
}
