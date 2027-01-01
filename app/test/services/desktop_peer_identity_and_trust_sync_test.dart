import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/desktop_peer_identity_store.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/services/relay/desktop_peer_trust_sync.dart';

Uint8List _hexToBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

void main() {
  group('DesktopPeerIdentityStore & RFC 8032 Ed25519 alignment', () {
    test('matches official RFC 8032 Section 7.1 test vectors 1, 2, and 3', () {
      // Vector 1: empty message
      final id1 = DesktopPeerIdentity.fromSeed(
        _hexToBytes(
          '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60',
        ),
      );
      expect(
        id1.publicKeyHex,
        'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
      );
      final sig1 = id1.signHex(const <int>[]);
      expect(
        sig1,
        'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155'
        '5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
      );
      expect(
        DesktopPeerIdentity.verify(
          publicKey: id1.publicKeyBytes,
          message: const <int>[],
          signature: _hexToBytes(sig1),
        ),
        isTrue,
      );

      // Vector 2: 1-byte message 0x72
      final id2 = DesktopPeerIdentity.fromSeed(
        _hexToBytes(
          '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb',
        ),
      );
      expect(
        id2.publicKeyHex,
        '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c',
      );
      final sig2 = id2.signHex(const <int>[0x72]);
      expect(
        sig2,
        '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da'
        '085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00',
      );
      expect(
        DesktopPeerIdentity.verify(
          publicKey: id2.publicKeyBytes,
          message: const <int>[0x72],
          signature: _hexToBytes(sig2),
        ),
        isTrue,
      );

      // Vector 3: 2-byte message 0xaf82
      final id3 = DesktopPeerIdentity.fromSeed(
        _hexToBytes(
          'c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7',
        ),
      );
      expect(
        id3.publicKeyHex,
        'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025',
      );
      final sig3 = id3.signHex(const <int>[0xaf, 0x82]);
      expect(
        sig3,
        '6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac'
        '18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a',
      );
      expect(
        DesktopPeerIdentity.verify(
          publicKey: id3.publicKeyBytes,
          message: const <int>[0xaf, 0x82],
          signature: _hexToBytes(sig3),
        ),
        isTrue,
      );
    });

    test(
      'PoP message prefixes and signatures match polyglot-server peer_key.go byte-for-byte and reject small-order keys',
      () {
        final seedHex =
            '0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20';
        final identity = DesktopPeerIdentity.fromSeed(_hexToBytes(seedHex));

        // Exact canonical prefixes from polyglot-server/internal/auth/peer_key.go.
        expect(
          DesktopPeerIdentity.buildPeerKeyProofMessage(
            deviceId: ' dev_42 ',
            peerPublicKeyHex: identity.publicKeyHex,
          ),
          'polyglot-peer-key-v1:dev_42:${identity.publicKeyHex}',
        );
        expect(
          DesktopPeerIdentity.buildPairKeyProofMessage(
            pairingCode: ' PAIR-999 ',
            peerPublicKeyHex: identity.publicKeyHex,
          ),
          'polyglot-pair-key-v1:PAIR-999:${identity.publicKeyHex}',
        );

        final peerProof = identity.signPeerKeyProof(deviceId: 'dev_42');
        expect(peerProof.length, 128);
        expect(
          DesktopPeerIdentity.verifyPeerKeyProof(
            peerPublicKeyHex: identity.publicKeyHex,
            deviceId: 'dev_42',
            proofHex: peerProof,
          ),
          isTrue,
        );
        expect(
          DesktopPeerIdentity.verifyPeerKeyProof(
            peerPublicKeyHex: identity.publicKeyHex,
            deviceId: 'dev_other',
            proofHex: peerProof,
          ),
          isFalse,
        );

        final pairProof = identity.signPairKeyProof(pairingCode: 'PAIR-999');
        expect(
          DesktopPeerIdentity.verifyPairKeyProof(
            peerPublicKeyHex: identity.publicKeyHex,
            pairingCode: 'PAIR-999',
            proofHex: pairProof,
          ),
          isTrue,
        );
        // Cross-domain separation: pair proof MUST NOT verify as peer proof.
        expect(
          DesktopPeerIdentity.verifyPeerKeyProof(
            peerPublicKeyHex: identity.publicKeyHex,
            deviceId: 'PAIR-999',
            proofHex: pairProof,
          ),
          isFalse,
        );

        // Private seed must never appear in toString().
        expect(identity.toString(), isNot(contains(seedHex)));

        // Small-order torsion public keys (order 1, 2, 4, 8a, 8b) must be rejected.
        const smallOrderHexKeys = <String>[
          '0100000000000000000000000000000000000000000000000000000000000000',
          'ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
          '0000000000000000000000000000000000000000000000000000000000000000',
          '0000000000000000000000000000000000000000000000000000000000000080',
          '26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05',
          'c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a',
        ];
        for (final keyHex in smallOrderHexKeys) {
          expect(
            DesktopPeerIdentity.tryDecodeValidatedPublicKeyHex(keyHex),
            isNull,
            reason: 'Small-order key $keyHex must be rejected',
          );
        }
      },
    );

    test(
      'persists 32-byte seed across store restarts (memory & file/DPAPI) and deduplicates concurrent loadOrCreate',
      () async {
        final memProtector = MemoryDesktopSecretProtector();
        final storeA = DesktopPeerIdentityStore(protector: memProtector);
        final concurrent = await Future.wait<DesktopPeerIdentity>(<
          Future<DesktopPeerIdentity>
        >[storeA.loadOrCreate(), storeA.loadOrCreate()]);
        expect(concurrent[0].publicKeyHex, concurrent[1].publicKeyHex);

        final storeB = DesktopPeerIdentityStore(protector: memProtector);
        final reloaded = await storeB.loadOrCreate();
        expect(reloaded.publicKeyHex, concurrent[0].publicKeyHex);

        // FileDesktopSecretProtector round-trip in isolated temp directory.
        final tmpDir = Directory.systemTemp.createTempSync('plg41_id_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final keyPath = p.join(tmpDir.path, 'peer_identity.key');
        final fileStore1 = DesktopPeerIdentityStore(
          protector: FileDesktopSecretProtector.forFile(keyPath),
        );
        final created = await fileStore1.loadOrCreate();
        expect(File(keyPath).existsSync(), isTrue);

        final fileStore2 = DesktopPeerIdentityStore(
          protector: FileDesktopSecretProtector.forFile(keyPath),
        );
        final loadedFromFile = await fileStore2.loadOrCreate();
        expect(loadedFromFile.publicKeyHex, created.publicKeyHex);
        expect(
          loadedFromFile.signPeerKeyProof(deviceId: 'dev_file'),
          created.signPeerKeyProof(deviceId: 'dev_file'),
        );
      },
    );
  });

  group('DesktopPeerTrustSync monotonic revocation & legacy 404 fallback', () {
    test(
      'registers PoP peer key, syncs trusted peers, prunes revoked devices on monotonic revocationEpoch, and ignores stale snapshots',
      () async {
        final idStore = DesktopPeerIdentityStore(
          protector: MemoryDesktopSecretProtector(),
        );
        final cacheStore = MemoryPeerTrustCacheStore();

        final peer1Id = DesktopPeerIdentity.fromSeed(
          Uint8List.fromList(List<int>.generate(32, (i) => i + 10)),
        );
        final peer2Id = DesktopPeerIdentity.fromSeed(
          Uint8List.fromList(List<int>.generate(32, (i) => i + 50)),
        );

        var serverEpoch = 1;
        var serverPeers = <Map<String, Object?>>[
          <String, Object?>{
            'deviceId': 'dev_peer_1',
            'name': 'MacBook Pro',
            'role': 'dual',
            'peerPublicKey': peer1Id.publicKeyHex,
            'certFingerprint': 'sha256:peer1fp',
          },
          <String, Object?>{
            'deviceId': 'dev_peer_2',
            'name': 'Phone',
            'role': 'client',
            'peerPublicKey': peer2Id.publicKeyHex,
          },
        ];
        Map<String, Object?>? lastPutBody;

        final sync = DesktopPeerTrustSync(
          identityStore: idStore,
          cacheStore: cacheStore,
          httpExecutor: ({
            required method,
            required uri,
            required bearerToken,
            body,
          }) async {
            expect(bearerToken, 'tok_example0001');
            if (method == 'PUT' && uri.path == '/v1/devices/me/peer-key') {
              lastPutBody = body;
              final pubHex = body?['peerPublicKey'] as String? ?? '';
              final proofHex = body?['peerKeyProof'] as String? ?? '';
              final valid = DesktopPeerIdentity.verifyPeerKeyProof(
                peerPublicKeyHex: pubHex,
                deviceId: 'dev_desktop_me',
                proofHex: proofHex,
              );
              expect(valid, isTrue);
              return const PeerTrustHttpResponse(
                statusCode: HttpStatus.ok,
                body: <String, Object?>{'ok': true},
              );
            }
            if (method == 'GET' && uri.path == '/v1/devices/trusted-peers') {
              return PeerTrustHttpResponse(
                statusCode: HttpStatus.ok,
                body: <String, Object?>{
                  'ok': true,
                  'revocationEpoch': serverEpoch,
                  'peers': serverPeers,
                },
              );
            }
            return const PeerTrustHttpResponse(
              statusCode: HttpStatus.notFound,
              body: <String, Object?>{'ok': false},
            );
          },
        );

        final baseUri = Uri.parse('https://gateway.example');
        final summary1 = await sync.syncOnConnect(
          baseUri: baseUri,
          token: 'tok_example0001',
          deviceId: 'dev_desktop_me',
          certFingerprint: 'sha256:localfp',
        );
        expect(summary1.publishResult.status, PeerKeyPublishStatus.published);
        expect(lastPutBody?['certFingerprint'], 'sha256:localfp');
        expect(summary1.trustedPeersResult.status, TrustedPeersSyncStatus.synced);
        expect(sync.cache.revocationEpoch, 1);
        expect(sync.cache.byNodeId('dev_peer_1')?.peerPublicKey, peer1Id.publicKeyHex);
        expect(sync.cache.byNodeId('dev_peer_2')?.peerPublicKey, peer2Id.publicKeyHex);

        // Enrich trusted peer with directHints; untrusted node MUST be ignored.
        await sync.mergeNodeDirectoryHints(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: 'dev_peer_1',
            deviceId: 'dev_peer_1',
            name: 'MacBook Pro',
            kind: 'desktop',
            peerPublicKey: peer1Id.publicKeyHex,
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.20:8443'],
              irohEndpointId: peer1Id.publicKeyHex,
            ),
          ),
          HubNodeInfo(
            nodeId: 'dev_untrusted',
            deviceId: 'dev_untrusted',
            name: 'Stranger',
            kind: 'desktop',
            peerPublicKey: 'b' * 64,
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.99:8443'],
            ),
          ),
        ]);
        expect(sync.cache.byNodeId('dev_untrusted'), isNull);
        expect(
          sync.cache.byNodeId('dev_peer_1')?.allLanAddrs,
          equals(<String>['192.0.2.20:8443']),
        );

        // Revoke dev_peer_2 on server and advance revocationEpoch to 2.
        serverEpoch = 2;
        serverPeers = <Map<String, Object?>>[serverPeers.first];
        final sync2 = await sync.syncTrustedPeers(
          baseUri: baseUri,
          token: 'tok_example0001',
        );
        expect(sync2.status, TrustedPeersSyncStatus.synced);
        expect(sync2.revocationEpoch, 2);
        expect(sync2.revokedCount, 1);
        expect(sync.cache.byNodeId('dev_peer_2'), isNull);
        expect(sync.cache.isPublicKeyTrusted(peer2Id.publicKeyHex), isFalse);
        // Unchanged peer keeps remembered LAN direct hints.
        expect(
          sync.cache.byNodeId('dev_peer_1')?.allLanAddrs,
          equals(<String>['192.0.2.20:8443']),
        );

        // Stale epoch=1 response MUST be rejected and NEVER resurrect dev_peer_2.
        serverEpoch = 1;
        serverPeers = <Map<String, Object?>>[
          serverPeers.first,
          <String, Object?>{
            'deviceId': 'dev_peer_2',
            'name': 'Phone',
            'role': 'client',
            'peerPublicKey': peer2Id.publicKeyHex,
          },
        ];
        final stale = await sync.syncTrustedPeers(
          baseUri: baseUri,
          token: 'tok_example0001',
        );
        expect(stale.status, TrustedPeersSyncStatus.staleIgnored);
        expect(sync.cache.revocationEpoch, 2);
        expect(sync.cache.byNodeId('dev_peer_2'), isNull);

        // Persisted cache reloads cleanly on fresh DesktopPeerTrustSync instance.
        final reloadedSync = DesktopPeerTrustSync(
          identityStore: idStore,
          cacheStore: cacheStore,
        );
        await reloadedSync.ensureCacheLoaded();
        expect(reloadedSync.cache.revocationEpoch, 2);
        expect(reloadedSync.cache.byNodeId('dev_peer_1'), isNotNull);
        expect(reloadedSync.cache.byNodeId('dev_peer_2'), isNull);
      },
    );

    test(
      'degrades gracefully on legacy polyglot-server returning 404 or 405 without throwing',
      () async {
        for (final status in const <int>[
          HttpStatus.notFound,
          HttpStatus.methodNotAllowed,
        ]) {
          final sync = DesktopPeerTrustSync(
            identityStore: DesktopPeerIdentityStore(
              protector: MemoryDesktopSecretProtector(),
            ),
            httpExecutor: ({
              required method,
              required uri,
              required bearerToken,
              body,
            }) async => PeerTrustHttpResponse(
              statusCode: status,
              body: const <String, Object?>{'ok': false, 'error': 'not found'},
            ),
          );
          final summary = await sync.syncOnConnect(
            baseUri: Uri.parse('https://legacy.example.com'),
            token: 'tok_legacy',
            deviceId: 'dev_legacy',
          );
          expect(summary.publishResult.status, PeerKeyPublishStatus.unsupported);
          expect(summary.publishResult.httpStatusCode, status);
          expect(
            summary.trustedPeersResult.status,
            TrustedPeersSyncStatus.unsupported,
          );
          expect(summary.trustedPeersResult.httpStatusCode, status);
        }
      },
    );

    test(
      'PoP signing bytes match utf8.encode("polyglot-peer-key-v1:<deviceId>:<pubHex>")',
      () {
        final identity = DesktopPeerIdentity.fromSeed(
          Uint8List.fromList(List<int>.filled(32, 0x42)),
        );
        const deviceId = 'dev_example0001';
        final rawSig = identity.signHex(
          utf8.encode('polyglot-peer-key-v1:$deviceId:${identity.publicKeyHex}'),
        );
        expect(identity.signPeerKeyProof(deviceId: deviceId), rawSig);
      },
    );

    test(
      'P1-2: ensureCacheLoaded deduplicates concurrent loads, retries after transient failure, and FilePeerTrustCacheStore serializes concurrent saves',
      () async {
        var loadAttempts = 0;
        final gate = Completer<PeerTrustCache?>();
        final flakyStore = _FlakyTrustCacheStore(
          onLoad: () {
            loadAttempts += 1;
            if (loadAttempts == 1) {
              return gate.future;
            }
            return Future<PeerTrustCache?>.value(
              PeerTrustCache(revocationEpoch: 4),
            );
          },
        );
        final sync = DesktopPeerTrustSync(
          identityStore: DesktopPeerIdentityStore(
            protector: MemoryDesktopSecretProtector(),
          ),
          cacheStore: flakyStore,
        );

        final f1 = sync.ensureCacheLoaded();
        final f2 = sync.ensureCacheLoaded();
        expect(loadAttempts, 1);
        gate.completeError(const FileSystemException('transient IO failure'));
        await expectLater(f1, throwsA(isA<FileSystemException>()));
        await expectLater(f2, throwsA(isA<FileSystemException>()));

        // Failed load MUST NOT permanently wedge `_cacheLoaded = true`.
        await sync.ensureCacheLoaded();
        expect(loadAttempts, 2);
        expect(sync.cache.revocationEpoch, 4);

        // Concurrent FilePeerTrustCacheStore saves never collide on `.tmp` path.
        final tmpDir = Directory.systemTemp.createTempSync('plg41_cache_race_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final fileStore = FilePeerTrustCacheStore(
          filePath: p.join(tmpDir.path, 'peer_trust_cache.json'),
        );
        await Future.wait<void>(<Future<void>>[
          for (var epoch = 1; epoch <= 8; epoch++)
            fileStore.save(PeerTrustCache(revocationEpoch: epoch)),
        ]);
        final reloaded = await fileStore.load();
        expect(reloaded, isNotNull);
        expect(reloaded!.revocationEpoch, 8);
      },
    );

    test(
      'P1-3: captive portal HTML 200 and schema-invalid JSON 200 fail closed without wiping offline PeerTrustCache',
      () async {
        final peer1 = DesktopPeerIdentity.fromSeed(
          Uint8List.fromList(List<int>.generate(32, (i) => i + 7)),
        );
        final cacheStore = MemoryPeerTrustCacheStore();
        final seeded = PeerTrustCache(revocationEpoch: 3)
          ..upsert(
            PeerTrustRecord(
              nodeId: 'dev_peer_keep',
              deviceId: 'dev_peer_keep',
              peerPublicKey: peer1.publicKeyHex,
              revocationEpoch: 3,
              trustedAt: DateTime.utc(2027, 1, 1),
            ),
          );
        await cacheStore.save(seeded);

        // 1. Real loopback HTTP server returning Captive Portal HTML 200 OK.
        final portal = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => portal.close(force: true));
        unawaited(() async {
          await for (final req in portal) {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.html
              ..write('<html><body>Hotel WiFi Captive Portal</body></html>');
            await req.response.close();
          }
        }());

        final portalSync = DesktopPeerTrustSync(
          identityStore: DesktopPeerIdentityStore(
            protector: MemoryDesktopSecretProtector(),
          ),
          cacheStore: cacheStore,
        );
        final portalSummary = await portalSync.syncOnConnect(
          baseUri: Uri.parse('http://127.0.0.1:${portal.port}'),
          token: 'tok_portal',
          deviceId: 'dev_me',
        );
        expect(portalSummary.publishResult.status, PeerKeyPublishStatus.failed);
        expect(
          portalSummary.trustedPeersResult.status,
          TrustedPeersSyncStatus.failed,
        );
        expect(portalSync.cache.revocationEpoch, 3);
        expect(portalSync.cache.byNodeId('dev_peer_keep'), isNotNull);

        // 2. Malformed 200 JSON missing `peers` or `revocationEpoch` also fails closed.
        final malformedSync = DesktopPeerTrustSync(
          identityStore: DesktopPeerIdentityStore(
            protector: MemoryDesktopSecretProtector(),
          ),
          cacheStore: cacheStore,
          httpExecutor: ({
            required method,
            required uri,
            required bearerToken,
            body,
          }) async => const PeerTrustHttpResponse(
            statusCode: HttpStatus.ok,
            body: <String, Object?>{'ok': true},
          ),
        );
        final badRes = await malformedSync.syncTrustedPeers(
          baseUri: Uri.parse('https://gateway.example'),
          token: 'tok_malformed',
        );
        expect(badRes.status, TrustedPeersSyncStatus.failed);
        expect(malformedSync.cache.revocationEpoch, 3);
        expect(malformedSync.cache.byNodeId('dev_peer_keep'), isNotNull);
      },
    );

    test(
      'P1-5: DPAPI/chmod fail-closed refuses plaintext writes, zeroize wipes seeds, and generation guard stops stale loadOrCreate',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('plg41_sec_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        // 1. Windows DPAPI failure MUST throw and write zero plaintext file.
        final dpapiFailPath = p.join(tmpDir.path, 'dpapi_fail.key');
        final dpapiFailProtector = FileDesktopSecretProtector.forFile(
          dpapiFailPath,
          enableWindowsDpapi: true,
          dpapiProtectOverride: (_) => null,
        );
        await expectLater(
          dpapiFailProtector.writeSecret(
            DesktopPeerIdentityStore.defaultSecretKey,
            Uint8List.fromList(List<int>.filled(32, 0x11)),
          ),
          throwsStateError,
        );
        expect(File(dpapiFailPath).existsSync(), isFalse);

        // 2. POSIX chmod 600 non-zero exit MUST throw before writing seed bytes.
        final chmodFailPath = p.join(tmpDir.path, 'chmod_fail.key');
        final chmodFailProtector = FileDesktopSecretProtector.forFile(
          chmodFailPath,
          enableWindowsDpapi: false,
          posixChmodRunner: (mode, filePath) async {
            // Confirm temp file is still empty (0 bytes) when chmod runs!
            expect(File(filePath).lengthSync(), 0);
            return 1;
          },
        );
        await expectLater(
          chmodFailProtector.writeSecret(
            DesktopPeerIdentityStore.defaultSecretKey,
            Uint8List.fromList(List<int>.filled(32, 0x22)),
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(File(chmodFailPath).existsSync(), isFalse);
        expect(tmpDir.listSync(), isEmpty);

        // 3. zeroize() blocks subsequent sign() and rotate()/clear() zeroize prior keys.
        final store = DesktopPeerIdentityStore(
          protector: MemoryDesktopSecretProtector(),
        );
        final first = await store.loadOrCreate();
        final rotated = await store.rotate();
        expect(first.isZeroized, isTrue);
        expect(() => first.sign(const <int>[1, 2, 3]), throwsStateError);
        expect(rotated.isZeroized, isFalse);
        await store.clear();
        expect(rotated.isZeroized, isTrue);

        // 4. Generation guard: in-flight loadOrCreate interrupted by clear()
        //    never resurrects the cleared seed into `_cached`.
        final readGate = Completer<Uint8List?>();
        final gatedStore = DesktopPeerIdentityStore(
          protector: _GatedSecretProtector(readGate: readGate),
        );
        final inflight = gatedStore.loadOrCreate();
        await gatedStore.clear();
        readGate.complete(Uint8List.fromList(List<int>.filled(32, 0x33)));
        await expectLater(inflight, throwsStateError);
        expect(gatedStore.cachedIdentity, isNull);
      },
    );
  });
}

final class _FlakyTrustCacheStore implements PeerTrustCacheStore {
  _FlakyTrustCacheStore({required this.onLoad});

  final Future<PeerTrustCache?> Function() onLoad;

  @override
  Future<PeerTrustCache?> load() => onLoad();

  @override
  Future<void> save(PeerTrustCache cache) async {}

  @override
  Future<void> clear() async {}
}

final class _GatedSecretProtector implements DesktopSecretProtector {
  _GatedSecretProtector({required this.readGate});

  final Completer<Uint8List?> readGate;

  @override
  Future<Uint8List?> readSecret(String key) => readGate.future;

  @override
  Future<void> writeSecret(String key, Uint8List bytes) async {}

  @override
  Future<void> deleteSecret(String key) async {}
}
