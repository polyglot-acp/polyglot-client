import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

void main() {
  group('DirectAuthTranscript and handshake payloads', () {
    test('canonicalizes framed "pg-direct-v1" | certFp | serverNonce | clientNonce and separates client/server roles', () {
      const t1 = DirectAuthTranscript(
        certFingerprint: 'SHA256:AA:BB:CC:11:22:33',
        serverNonce: 'srv-nonce-001',
        clientNonce: 'cli-nonce-002',
      );
      const t2 = DirectAuthTranscript(
        certFingerprint: 'aabbcc112233',
        serverNonce: 'srv-nonce-001',
        clientNonce: 'cli-nonce-002',
      );

      expect(
        t1.canonicalText,
        equals('pg-direct-v1|aabbcc112233|srv-nonce-001|cli-nonce-002'),
      );
      expect(t1.toBytes(), equals(utf8.encode(t1.canonicalText)));
      expect(t1.toBytes(), equals(t2.toBytes()));
      expect(t1, equals(t2));

      // Prevent boundary-shift collisions across fields.
      const shiftA = DirectAuthTranscript(
        certFingerprint: 'aabb',
        serverNonce: 'cc',
        clientNonce: 'dd',
      );
      const shiftB = DirectAuthTranscript(
        certFingerprint: 'aabbcc',
        serverNonce: 'd',
        clientNonce: 'd',
      );
      expect(shiftA.toBytes(), isNot(equals(shiftB.toBytes())));

      // Prevent cross-role signature reflection on dual-role peers.
      expect(
        t1.toClientSigningBytes(),
        equals(utf8.encode('${t1.canonicalText}|client')),
      );
      expect(
        t1.toServerSigningBytes(),
        equals(utf8.encode('${t1.canonicalText}|server')),
      );
      expect(t1.toClientSigningBytes(), isNot(equals(t1.toServerSigningBytes())));
    });

    test('rejects empty, non-hex certFp, or delimiter-containing transcript fields', () {
      const badCert = DirectAuthTranscript(
        certFingerprint: '   ',
        serverNonce: 's',
        clientNonce: 'c',
      );
      const nonHexCert = DirectAuthTranscript(
        certFingerprint: 'zz-not-hex',
        serverNonce: 's',
        clientNonce: 'c',
      );
      const badServer = DirectAuthTranscript(
        certFingerprint: 'aabb',
        serverNonce: 's|injected',
        clientNonce: 'c',
      );
      const badClient = DirectAuthTranscript(
        certFingerprint: 'aabb',
        serverNonce: 's',
        clientNonce: '  ',
      );

      expect(() => badCert.toBytes(), throwsArgumentError);
      expect(() => nonHexCert.toBytes(), throwsArgumentError);
      expect(() => badServer.toBytes(), throwsArgumentError);
      expect(() => badClient.toBytes(), throwsArgumentError);
    });

    test('round-trips DirectChallengePayload, DirectAuthPayload, and DirectReadyPayload', () {
      const challenge = DirectChallengePayload(
        nodeId: 'node-desktop-1',
        deviceId: 'dev-desktop-1',
        peerPublicKey: 'ed25519_pub_host_example0001',
        certFingerprint: 'SHA256:DE:AD:BE:EF',
        serverNonce: 'srv_nonce_abc',
        revocationEpoch: 7,
      );
      final parsedChallenge = DirectChallengePayload.fromJson(challenge.toJson());
      expect(parsedChallenge, equals(challenge));
      expect(parsedChallenge.certFingerprint, equals('deadbeef'));

      const auth = DirectAuthPayload(
        deviceId: 'dev-mobile-1',
        nodeId: 'node-mobile-1',
        peerPublicKey: 'ed25519_pub_client_example0002',
        clientNonce: 'cli_nonce_xyz',
        signature: 'sig_client_base64',
        revocationEpoch: 7,
      );
      expect(DirectAuthPayload.fromJson(auth.toJson()), equals(auth));

      const ready = DirectReadyPayload(
        nodeId: 'node-desktop-1',
        deviceId: 'dev-desktop-1',
        peerPublicKey: 'ed25519_pub_host_example0001',
        serverSignature: 'sig_server_base64',
        revocationEpoch: 8,
        accepted: true,
      );
      expect(DirectReadyPayload.fromJson(ready.toJson()), equals(ready));

      const rejected = DirectReadyPayload(
        nodeId: 'node-desktop-1',
        deviceId: 'dev-desktop-1',
        peerPublicKey: 'ed25519_pub_host_example0001',
        serverSignature: '',
        revocationEpoch: 9,
        accepted: false,
        errorCode: 'peer_revoked',
      );
      expect(DirectReadyPayload.fromJson(rejected.toJson()), equals(rejected));

      // Missing/malformed `accepted` fails closed (`false`).
      final malformedReady = DirectReadyPayload.fromJson(const <String, Object?>{
        'nodeId': 'node-desktop-1',
        'deviceId': 'dev-desktop-1',
        'peerPublicKey': 'ed25519_pub_host_example0001',
        'serverSignature': 'sig',
      });
      expect(malformedReady.accepted, isFalse);
    });
  });

  group('PeerTrustCache and HubNodeInfo round-trip', () {
    test('supports upsert, dual-index lookup, key rotation, and JSON round-trip', () {
      final cache = PeerTrustCache(maxPeers: 2, maxSubnetsPerPeer: 2, maxAddrsPerSubnet: 2);
      final now = DateTime.utc(2026, 12, 20, 10, 0, 0);

      final rec1 = PeerTrustRecord(
        nodeId: 'node-a',
        deviceId: 'dev-a',
        peerPublicKey: 'pk-a-v1',
        certFingerprint: 'fp-a',
        lanAddrsBySubnet: const <String, List<String>>{
          'wifi-home': <String>['192.0.2.10:9443'],
        },
        irohEndpointId: 'iroh-ep-a',
        irohRelayUrl: 'https://relay.example.com/',
        revocationEpoch: 3,
        trustedAt: now,
      );
      cache.upsert(rec1);

      expect(cache.byNodeId('node-a'), equals(rec1));
      expect(cache.byPublicKey('pk-a-v1'), equals(rec1));
      expect(cache.isPublicKeyTrusted('pk-a-v1'), isTrue);
      expect(cache.revocationEpoch, equals(3));
      expect(
        rec1.toDirectHints().irohRelayUrl,
        equals('https://relay.example.com/'),
      );
      expect(
        PeerDirectHints.fromJson(rec1.toDirectHints().toJson()),
        equals(rec1.toDirectHints()),
      );

      // Rotate public key on same nodeId: old key must no longer be trusted.
      final rec1Rotated = rec1.copyWith(peerPublicKey: 'pk-a-v2', revocationEpoch: 4);
      cache.upsert(rec1Rotated);
      expect(cache.isPublicKeyTrusted('pk-a-v1'), isFalse);
      expect(cache.isPublicKeyTrusted('pk-a-v2'), isTrue);
      expect(cache.byPublicKey('pk-a-v2')?.nodeId, equals('node-a'));

      // Bounded recordLanAddr per subnet and per peer.
      expect(
        cache.recordLanAddr(
          nodeId: 'node-a',
          subnetKey: 'wifi-home',
          addr: '192.0.2.11:9443',
        ),
        isTrue,
      );
      expect(
        cache.recordLanAddr(
          nodeId: 'node-a',
          subnetKey: 'wifi-home',
          addr: '192.0.2.12:9443',
        ),
        isTrue,
      );
      // maxAddrsPerSubnet == 2 -> MRU keeps .12 then .11, evicts .10.
      expect(
        cache.byNodeId('node-a')!.lanAddrsForSubnet('wifi-home'),
        equals(<String>['192.0.2.12:9443', '192.0.2.11:9443']),
      );

      // Adding 2 more subnets evicts oldest subnet ('wifi-home') because maxSubnetsPerPeer == 2.
      cache.recordLanAddr(
        nodeId: 'node-a',
        subnetKey: 'wifi-office',
        addr: '198.51.100.5:9443',
      );
      cache.recordLanAddr(
        nodeId: 'node-a',
        subnetKey: 'wifi-lab',
        addr: '203.0.113.7:9443',
      );
      expect(cache.byNodeId('node-a')!.lanAddrsForSubnet('wifi-home'), isEmpty);
      expect(
        cache.byNodeId('node-a')!.lanAddrsForSubnet('wifi-office'),
        equals(<String>['198.51.100.5:9443']),
      );
      expect(
        cache.byNodeId('node-a')!.lanAddrsForSubnet('wifi-lab'),
        equals(<String>['203.0.113.7:9443']),
      );

      // JSON round-trip preserves records and revocationEpoch.
      final restored = PeerTrustCache.decodeJson(
        cache.encodeJson(),
        maxPeers: 2,
        maxSubnetsPerPeer: 2,
        maxAddrsPerSubnet: 2,
      );
      expect(restored.revocationEpoch, equals(4));
      expect(restored.byNodeId('node-a'), equals(cache.byNodeId('node-a')));
      expect(restored.isPublicKeyTrusted('pk-a-v2'), isTrue);

      // maxPeers == 2 eviction.
      expect(
        cache.upsert(
          PeerTrustRecord(
            nodeId: 'node-b',
            deviceId: 'dev-b',
            peerPublicKey: 'pk-b',
            revocationEpoch: 4,
            trustedAt: now,
          ),
        ),
        isTrue,
      );
      expect(
        cache.upsert(
          PeerTrustRecord(
            nodeId: 'node-c',
            deviceId: 'dev-c',
            peerPublicKey: 'pk-c',
            revocationEpoch: 4,
            trustedAt: now,
          ),
        ),
        isTrue,
      );
      expect(cache.length, equals(2));
      expect(cache.byNodeId('node-a'), isNull);
      expect(cache.isPublicKeyTrusted('pk-a-v2'), isFalse);
      expect(cache.isPublicKeyTrusted('pk-b'), isTrue);
      expect(cache.isPublicKeyTrusted('pk-c'), isTrue);
    });

    test('rejects stale revocationEpoch upsert to prevent revoked peer resurrection and key downgrade', () {
      final cache = PeerTrustCache();
      final now = DateTime.utc(2026, 12, 20, 12, 0, 0);

      final rec1 = PeerTrustRecord(
        nodeId: 'node-1',
        deviceId: 'dev-1',
        peerPublicKey: 'pk-1-v1',
        revocationEpoch: 5,
        trustedAt: now,
      );
      final rec2 = PeerTrustRecord(
        nodeId: 'node-2',
        deviceId: 'dev-2',
        peerPublicKey: 'pk-2-v1',
        revocationEpoch: 5,
        trustedAt: now,
      );
      expect(cache.upsert(rec1), isTrue);
      expect(cache.upsert(rec2), isTrue);

      // Revoke node-1 at epoch 6 -> stale epoch 5 upsert MUST NOT resurrect it.
      expect(cache.revokeByNodeId('node-1', revocationEpoch: 6), isTrue);
      expect(cache.upsert(rec1), isFalse);
      expect(cache.byNodeId('node-1'), isNull);
      expect(cache.isPublicKeyTrusted('pk-1-v1'), isFalse);

      // Rotate node-2 key at epoch 7 -> stale epoch 6 upsert MUST NOT downgrade key.
      expect(
        cache.upsert(rec2.copyWith(peerPublicKey: 'pk-2-v2', revocationEpoch: 7)),
        isTrue,
      );
      expect(
        cache.upsert(rec2.copyWith(peerPublicKey: 'pk-2-v1', revocationEpoch: 6)),
        isFalse,
      );
      expect(cache.byNodeId('node-2')?.peerPublicKey, equals('pk-2-v2'));
      expect(cache.isPublicKeyTrusted('pk-2-v1'), isFalse);

      // Surviving records serialize and deserialize intact even when cache epoch > record epoch.
      expect(cache.applyRevocationList(revokedNodeIds: const <String>['node-x'], revocationEpoch: 10), equals(0));
      final restored = PeerTrustCache.decodeJson(cache.encodeJson());
      expect(restored.revocationEpoch, equals(10));
      expect(restored.byNodeId('node-2')?.peerPublicKey, equals('pk-2-v2'));
    });

    test('revokes by nodeId, deviceId, and applyRevocationList with monotonic epoch guard', () {
      final cache = PeerTrustCache();
      final now = DateTime.utc(2026, 12, 20, 12, 0, 0);
      cache.upsert(
        PeerTrustRecord(
          nodeId: 'node-1',
          deviceId: 'dev-1',
          peerPublicKey: 'pk-1',
          revocationEpoch: 5,
          trustedAt: now,
        ),
      );
      cache.upsert(
        PeerTrustRecord(
          nodeId: 'node-2',
          deviceId: 'dev-2',
          peerPublicKey: 'pk-2',
          revocationEpoch: 5,
          trustedAt: now,
        ),
      );
      cache.upsert(
        PeerTrustRecord(
          nodeId: 'node-3',
          deviceId: 'dev-3',
          peerPublicKey: 'pk-3',
          revocationEpoch: 5,
          trustedAt: now,
        ),
      );

      expect(cache.revokeByNodeId('node-1', revocationEpoch: 6), isTrue);
      expect(cache.byNodeId('node-1'), isNull);
      expect(cache.isPublicKeyTrusted('pk-1'), isFalse);
      expect(cache.revocationEpoch, equals(6));

      expect(cache.revokeByDeviceId('dev-2', revocationEpoch: 7), isTrue);
      expect(cache.byNodeId('node-2'), isNull);
      expect(cache.isPublicKeyTrusted('pk-2'), isFalse);
      expect(cache.revocationEpoch, equals(7));

      // Stale revocation list (epoch 6 < 7) is ignored.
      final staleRemoved = cache.applyRevocationList(
        revokedNodeIds: const <String>['node-3'],
        revocationEpoch: 6,
      );
      expect(staleRemoved, equals(0));
      expect(cache.isPublicKeyTrusted('pk-3'), isTrue);

      // Fresh revocation list (epoch 8 >= 7) revokes node-3 by public key.
      final freshRemoved = cache.applyRevocationList(
        revokedPublicKeys: const <String>['pk-3'],
        revocationEpoch: 8,
      );
      expect(freshRemoved, equals(1));
      expect(cache.isPublicKeyTrusted('pk-3'), isFalse);
      expect(cache.revocationEpoch, equals(8));
      expect(cache.isEmpty, isTrue);
    });

    test('HubNodeInfo round-trips peerPublicKey & directHints and stays backward-compatible', () {
      final legacy = HubNodeInfo.fromJson(const <String, Object?>{
        'nodeId': 'node-legacy',
        'deviceId': 'dev-legacy',
        'name': 'Legacy Desktop',
        'kind': 'desktop',
        'online': true,
      });
      expect(legacy.peerPublicKey, isNull);
      expect(legacy.directHints, isNull);
      expect(legacy.toJson().containsKey('peerPublicKey'), isFalse);
      expect(legacy.toJson().containsKey('directHints'), isFalse);

      final hints = PeerDirectHints(
        lanAddrs: const <String>['192.0.2.20:9443', '198.51.100.20:9443'],
        irohEndpointId: 'iroh_node_example0001',
        certFingerprint: 'aabbccddeeff0011',
      );
      final modern = HubNodeInfo(
        nodeId: 'node-modern',
        deviceId: 'dev-modern',
        name: 'Modern Desktop',
        kind: 'desktop',
        platform: 'windows',
        arch: 'x64',
        appVersion: '0.2.0',
        online: true,
        status: 'online',
        peerPublicKey: 'ed25519_pub_example0001',
        directHints: hints,
      );
      final decoded = HubNodeInfo.fromJson(modern.toJson());
      expect(decoded.nodeId, equals('node-modern'));
      expect(decoded.peerPublicKey, equals('ed25519_pub_example0001'));
      expect(decoded.directHints, equals(hints));

      final copied = decoded.copyWith(name: 'Renamed Desktop');
      expect(copied.name, equals('Renamed Desktop'));
      expect(copied.peerPublicKey, equals('ed25519_pub_example0001'));
      expect(copied.directHints, equals(hints));
    });
  });

  group('RelayWsHubConnector, RelayWsFrameChannel & RelayWsBinaryTransferChannel', () {
    test('adapts WebSocket frames, health stream, and HTTP binary transfers over loopback', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final receivedServerFrames = <String>[];
      final serverSocketReady = Completer<WebSocket>();
      String? lastRawQuery;
      String? lastUploadQuery;
      Uint8List? uploadedBytes;

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/v1/ws') {
          final ws = await WebSocketTransformer.upgrade(req);
          if (!serverSocketReady.isCompleted) {
            serverSocketReady.complete(ws);
          }
          ws.listen((dynamic data) {
            if (data is String) {
              receivedServerFrames.add(data);
              final env = HubEnvelope.fromJson(
                (jsonDecode(data) as Map).cast<String, Object?>(),
              );
              final ack = HubEnvelope(
                type: HubMessageType.ack,
                nodeId: env.nodeId,
                correlationId: env.id,
                payload: const <String, Object?>{'ok': true},
              );
              ws.add(jsonEncode(ack.toJson()));
            }
          });
          return;
        }
        if (req.uri.path.endsWith('/chunks') && req.method == 'PUT') {
          lastUploadQuery = req.uri.query;
          final chunks = await req.fold<BytesBuilder>(
            BytesBuilder(copy: false),
            (b, chunk) => b..add(chunk),
          );
          uploadedBytes = chunks.takeBytes();
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, Object?>{
                'transferId': 'tx-1',
                'receivedOffset': uploadedBytes!.length,
              }),
            );
          await req.response.close();
          return;
        }
        if (req.uri.path.endsWith('/files/raw') && req.method == 'GET') {
          lastRawQuery = req.uri.query;
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'png')
            ..headers.set(HttpHeaders.etagHeader, '"etag-demo"')
            ..add(<int>[1, 2, 3, 4]);
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final connector = RelayWsHubConnector(
        serverUrl: 'http://127.0.0.1:${server.port}',
        token: 'pgt_example0001',
      );
      const candidate = PeerRouteCandidate(
        nodeId: 'node-remote-1',
        networkId: 'wifi-test',
      );
      expect(connector.canConnect(candidate), isTrue);

      final link = await connector.connect(
        candidate,
        trigger: ProbeTrigger.startup,
      );
      expect(link.kind, equals(HubTransportKind.relayWs));
      expect(link.frameChannel.pinnedNodeId, isNull);
      expect(link.isOpen, isTrue);
      expect(link.binaryChannel, isNotNull);

      final healthEvents = <HubLinkHealth>[];
      final healthSub = link.frameChannel.healthStream.listen(healthEvents.add);
      final ackFuture = link.frameChannel.incoming.first;

      final pingEnv = HubEnvelope(
        id: 'msg_test_1',
        type: HubMessageType.nodeHeartbeat,
        nodeId: 'node-remote-1',
        payload: const <String, Object?>{'status': 'online'},
      );
      link.frameChannel.sendEncoded(jsonEncode(pingEnv.toJson()));

      final ack = await ackFuture;
      expect(ack.type, equals(HubMessageType.ack));
      expect(ack.correlationId, equals('msg_test_1'));
      expect(receivedServerFrames, hasLength(1));

      (link.frameChannel as RelayWsFrameChannel).recordRttMs(18);

      // Binary uploadChunk delegation.
      final uploadRes = await link.binaryChannel!.uploadChunk(
        nodeId: 'node-remote-1',
        transferId: 'tx-1',
        offset: 0,
        chunkBytes: const <int>[10, 20, 30],
        isLast: true,
      );
      expect(uploadRes.transferId, equals('tx-1'));
      expect(uploadRes.receivedOffset, equals(3));
      expect(uploadedBytes, equals(Uint8List.fromList(const <int>[10, 20, 30])));
      expect(lastUploadQuery, contains('isLast=true'));

      // Binary fetchRawStream (file path).
      final fileRes = await link.binaryChannel!.fetchRawStream(
        nodeId: 'node-remote-1',
        path: 'assets/logo.png',
      );
      expect(fileRes.bytes, equals(Uint8List.fromList(const <int>[1, 2, 3, 4])));
      expect(fileRes.etag, equals('"etag-demo"'));
      expect(lastRawQuery, contains('path=assets%2Flogo.png'));

      // Binary fetchRawStream (entry asset).
      final assetRes = await link.binaryChannel!.fetchRawStream(
        nodeId: 'node-remote-1',
        sessionId: 'sess-1',
        entryId: 'entry-1',
        assetId: 'asset-1',
      );
      expect(assetRes.bytes, hasLength(4));
      expect(lastRawQuery, contains('sessionId=sess-1'));
      expect(lastRawQuery, contains('assetId=asset-1'));

      // Invalid fetchRawStream with neither path nor asset tuple throws.
      expect(
        () => link.binaryChannel!.fetchRawStream(nodeId: 'node-remote-1'),
        throwsA(isA<HubRelayException>()),
      );

      await link.close();
      expect(link.isOpen, isFalse);
      expect(healthEvents.any((h) => h.rttMs == 18), isTrue);
      expect(healthEvents.any((h) => !h.connected), isTrue);
      await healthSub.cancel();
    });
  });
}
