import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart';
import 'package:test/test.dart';

import 'fake_iroh_backend.dart';

final DateTime _t0 = DateTime.utc(2027, 1, 1, 12, 0, 0);

/// Deterministic fake Relay WS connector for verifying [PeerRouteCoordinator]
/// fallback behavior alongside [IrohHubTransportConnector].
final class _StubRelayFrameChannel implements HubFrameChannel {
  _StubRelayFrameChannel(this.channelId);

  @override
  final String channelId;

  @override
  HubTransportKind get kind => HubTransportKind.relayWs;

  @override
  String? get pinnedNodeId => null;

  bool _open = true;

  @override
  bool get isOpen => _open;

  final StreamController<HubEnvelope> _incoming =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _health =
      StreamController<HubLinkHealth>.broadcast();

  @override
  Stream<HubEnvelope> get incoming => _incoming.stream;

  @override
  Stream<HubLinkHealth> get healthStream => _health.stream;

  @override
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  }) {}

  @override
  Future<void> close([int? code, String? reason]) async {
    _open = false;
    if (!_health.isClosed) {
      _health.add(
        const HubLinkHealth(kind: HubTransportKind.relayWs, connected: false),
      );
      await _health.close();
    }
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

final class _StubRelayConnector implements HubTransportConnector {
  @override
  HubTransportKind get kind => HubTransportKind.relayWs;

  @override
  bool canConnect(PeerRouteCandidate candidate) => true;

  @override
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  }) async => HubBoundLink(
    frameChannel: _StubRelayFrameChannel('relay-ws-fallback'),
    endpointLabel: 'relay.example.com',
    connectedAt: _t0,
  );
}

void main() {
  group('Ed25519 key & IrohEndpointConfig validation', () {
    test('accepts valid RFC 8032 Ed25519 keys and rejects malformed/small-order/off-curve keys', () {
      expect(isValidEd25519PublicKeyHex(kTestPeerKeyAlpha), isTrue);
      expect(isValidEd25519PublicKeyHex(kTestPeerKeyBeta), isTrue);
      expect(isValidEd25519PublicKeyHex(kTestPeerKeyGamma), isTrue);

      // Empty, short, non-hex, uppercase hex.
      expect(isValidEd25519PublicKeyHex(null), isFalse);
      expect(isValidEd25519PublicKeyHex(''), isFalse);
      expect(isValidEd25519PublicKeyHex('abcd'), isFalse);
      expect(isValidEd25519PublicKeyHex(kTestPeerKeyAlpha.toUpperCase()), isFalse);
      expect(isValidEd25519PublicKeyHex('g' * 64), isFalse);

      // All 5 RFC 8032 small-order torsion points (orders 1, 2, 4, 8a, 8b).
      expect(isValidEd25519PublicKeyHex(kSmallOrderKeyOrder1), isFalse);
      expect(isValidEd25519PublicKeyHex(kSmallOrderKeyOrder2), isFalse);
      expect(isValidEd25519PublicKeyHex(kSmallOrderKeyOrder4), isFalse);
      expect(isValidEd25519PublicKeyHex(kSmallOrderKeyOrder8a), isFalse);
      expect(isValidEd25519PublicKeyHex(kSmallOrderKeyOrder8bSigned), isFalse);

      // Non-canonical y >= p (all 0xff -> y = 2^255 - 1 > 2^255 - 19).
      expect(isValidEd25519PublicKeyHex('ff' * 32), isFalse);
    });

    test('IrohEndpointConfig defaults allowDefaultPublicRelays to false and validates custom relayUrl', () async {
      const config = IrohEndpointConfig(
        endpointId: kTestPeerKeyAlpha,
        customRelayUrl: 'https://relay.example.com/',
      );
      expect(config.allowDefaultPublicRelays, isFalse);
      expect(config.enableLocalMdns, isFalse);
      expect(config.alpn, equals(kPolyglotIrohAlpn));
      expect(
        config.parsedCustomRelayUri,
        equals(Uri.parse('https://relay.example.com/')),
      );
      expect(() => config.validate(requireRelayWhenPublicDisabled: true), returnsNormally);

      // Rejects missing customRelayUrl when requireRelayWhenPublicDisabled is true.
      const missingRelay = IrohEndpointConfig(endpointId: kTestPeerKeyAlpha);
      expect(missingRelay.allowDefaultPublicRelays, isFalse);
      expect(
        () => missingRelay.validate(requireRelayWhenPublicDisabled: true),
        throwsArgumentError,
      );

      // Rejects non-http(s) relay URL and invalid Ed25519 endpointId.
      const badScheme = IrohEndpointConfig(
        endpointId: kTestPeerKeyAlpha,
        customRelayUrl: 'wss://relay.example.com/',
      );
      expect(badScheme.validate, throwsArgumentError);

      const smallOrderConfig = IrohEndpointConfig(
        endpointId: kSmallOrderKeyOrder1,
        customRelayUrl: 'https://relay.example.com/',
      );
      expect(smallOrderConfig.validate, throwsArgumentError);

      // Binding via FakeIrohTransportBackend preserves config & custom relay.
      final backend = FakeIrohTransportBackend();
      final endpoint = await backend.bind(config);
      expect(endpoint.localEndpointId, equals(kTestPeerKeyAlpha));
      expect(backend.boundConfigs.single.allowDefaultPublicRelays, isFalse);
      expect(
        backend.boundConfigs.single.customRelayUrl,
        equals('https://relay.example.com/'),
      );
      await endpoint.close();
    });
  });

  group('QUIC wire framing & OOM ceilings', () {
    test('handles 1-byte fragmentation and coalesced header + raw binary payload', () async {
      final header = IrohBinaryRequestHeader.transferChunkPut(
        nodeId: 'node-desktop-1',
        transferId: 'xfer_001',
        offset: 0,
        isLast: true,
        contentLength: 4,
      );
      final headerFrame = header.encodeFrame();
      final rawPayload = Uint8List.fromList(<int>[0x00, 0x7f, 0x80, 0xff]);
      final combined = Uint8List(headerFrame.length + rawPayload.length)
        ..setRange(0, headerFrame.length, headerFrame)
        ..setRange(headerFrame.length, headerFrame.length + rawPayload.length, rawPayload);

      // Case 1: single coalesced chunk.
      final coalescedReader = IrohStreamReader(
        Stream<Uint8List>.value(combined),
      );
      final decodedHeaderBytes = await coalescedReader.readLengthPrefixedFrame(
        maxFrameBytes: kDefaultIrohBinaryHeaderMaxBytes,
      );
      final decodedHeader = IrohBinaryRequestHeader.fromJson(
        decodeJsonObjectBytes(decodedHeaderBytes!),
      );
      final decodedPayload = await coalescedReader.readRemainingBytes(
        maxBytes: 1024,
      );
      expect(decodedHeader.kind, equals(IrohBinaryStreamKind.transferChunkPut));
      expect(decodedHeader.transferId, equals('xfer_001'));
      expect(decodedPayload, equals(rawPayload));

      // Case 2: 1-byte fragmented stream.
      final byteChunks = <Uint8List>[
        for (final b in combined) Uint8List.fromList(<int>[b]),
      ];
      final fragReader = IrohStreamReader(Stream<Uint8List>.fromIterable(byteChunks));
      final fragHeaderBytes = await fragReader.readLengthPrefixedFrame(
        maxFrameBytes: kDefaultIrohBinaryHeaderMaxBytes,
      );
      final fragPayload = await fragReader.readRemainingBytes(maxBytes: 1024);
      expect(fragHeaderBytes, isNotNull);
      expect(fragPayload, equals(rawPayload));
    });

    test('rejects oversized declared frame header immediately before allocating payload', () async {
      // Declare 100 MiB frame length in the 4-byte prefix with ZERO payload bytes!
      final hostileHeader = Uint8List(4);
      ByteData.sublistView(hostileHeader).setUint32(0, 100 * 1024 * 1024, Endian.big);

      final reader = IrohStreamReader(Stream<Uint8List>.value(hostileHeader));
      await expectLater(
        () => reader.readLengthPrefixedFrame(maxFrameBytes: 1024),
        throwsA(
          isA<IrohFramingException>().having(
            (e) => e.code,
            'code',
            'frame_too_large',
          ),
        ),
      );
    });
  });

  group('3.0s Direct UDP upgrade, HubEnvelope & QUIC binary streams', () {
    test('upgrades Relay -> Direct within 3.0s, exchanges HubEnvelopes, streams raw binary, and enforces maxBytes', () {
      fakeAsync((async) {
        final backend = FakeIrohTransportBackend();
        const relayUrl = 'https://relay.example.com/';

        // Schedule Relay -> Direct UDP upgrade at t = 1200ms (< 3.0s budget).
        backend.dialPlan = (dialer, call) async => (
          initialPaths: <IrohPathSnapshot>[
            IrohPathSnapshot(
              isDirect: false,
              rttMs: 95,
              relayUrl: relayUrl,
              observedAt: _t0,
            ),
          ],
          onConnected: (FakeIrohConnection clientConn) {
            Timer(const Duration(milliseconds: 1200), () {
              clientConn.emitPaths(<IrohPathSnapshot>[
                IrohPathSnapshot(
                  isDirect: true,
                  rttMs: 14,
                  remoteAddr: '198.51.100.42:4433',
                  observedAt: _t0.add(const Duration(milliseconds: 1200)),
                ),
              ]);
            });
          },
          overrideRemoteEndpointId: null,
        );

        late FakeIrohEndpoint hostEndpoint;
        late FakeIrohEndpoint mobileEndpoint;
        late IrohDirectPeerListener listener;
        final receivedOnHost = <HubEnvelope>[];
        final receivedOnMobile = <HubEnvelope>[];
        final uploadedChunks = <({String transferId, int offset, bool isLast, Uint8List bytes})>[];
        IrohInboundPeerSession? hostSession;

        final hostTrustCache = PeerTrustCache()
          ..upsert(
            PeerTrustRecord(
              nodeId: 'node-mobile-1',
              deviceId: 'dev-mobile-1',
              peerPublicKey: kTestPeerKeyBeta,
              irohEndpointId: kTestPeerKeyBeta,
              trustedAt: _t0,
            ),
          );
        final mobileTrustCache = PeerTrustCache()
          ..upsert(
            PeerTrustRecord(
              nodeId: 'node-desktop-1',
              deviceId: 'dev-desktop-1',
              peerPublicKey: kTestPeerKeyAlpha,
              irohEndpointId: kTestPeerKeyAlpha,
              trustedAt: _t0,
            ),
          );

        final rawPngPayload = Uint8List.fromList(
          List<int>.generate(256, (i) => i),
        );

        var setupDone = false;
        unawaited(() async {
          hostEndpoint = (await backend.bind(
            const IrohEndpointConfig(
              endpointId: kTestPeerKeyAlpha,
              customRelayUrl: relayUrl,
            ),
          )) as FakeIrohEndpoint;
          mobileEndpoint = (await backend.bind(
            const IrohEndpointConfig(
              endpointId: kTestPeerKeyBeta,
              customRelayUrl: relayUrl,
            ),
          )) as FakeIrohEndpoint;

          listener = IrohDirectPeerListener(
            endpoint: hostEndpoint,
            trustCache: hostTrustCache,
            maxControlFrameBytes: 4096,
            onPeerConnected: (session) {
              hostSession = session;
              session.frameChannel.incoming.listen(receivedOnHost.add);
            },
            onFileRawGet: (ctx, req) async {
              if (req.query['ifNoneMatch'] == '"etag-1"') {
                return IrohBinaryFileGetResponse(
                  statusCode: 304,
                  contentType: 'image/png',
                  etag: '"etag-1"',
                  notModified: true,
                );
              }
              if (req.query['path'] == 'oversize.bin') {
                return IrohBinaryFileGetResponse(
                  statusCode: 200,
                  contentType: 'application/octet-stream',
                  bytes: Uint8List(512),
                );
              }
              return IrohBinaryFileGetResponse(
                statusCode: 200,
                contentType: 'image/png',
                etag: '"etag-1"',
                bytes: rawPngPayload,
              );
            },
            onTransferChunkPut: (ctx, req, bytes) async {
              uploadedChunks.add((
                transferId: req.transferId!,
                offset: req.offset!,
                isLast: req.isLast,
                bytes: bytes,
              ));
              return HubFileTransferChunkResult(
                transferId: req.transferId!,
                receivedOffset: req.offset! + bytes.length,
              );
            },
          )..start();
          setupDone = true;
        }());
        async.flushMicrotasks();
        expect(setupDone, isTrue);

        final connector = IrohHubTransportConnector(
          endpoint: mobileEndpoint,
          trustCache: mobileTrustCache,
          customRelayUrl: relayUrl,
          maxControlFrameBytes: 4096,
          clock: () => _t0.add(async.elapsed),
        );

        final candidate = PeerRouteCandidate.fromTrustRecord(
          mobileTrustCache.byNodeId('node-desktop-1')!,
        );
        expect(connector.canConnect(candidate), isTrue);

        HubBoundLink? link;
        Object? connectError;
        unawaited(
          connector
              .connect(candidate, trigger: ProbeTrigger.startup)
              .then((v) => link = v, onError: (Object e) => connectError = e),
        );

        // At t = 1000ms still Relay-only -> not connected yet.
        async.elapse(const Duration(milliseconds: 1000));
        expect(link, isNull);
        expect(connectError, isNull);

        // At t = 1200ms Direct UDP path arrives -> connects cleanly!
        async.elapse(const Duration(milliseconds: 250));
        expect(connectError, isNull);
        expect(link, isNotNull);
        expect(link!.kind, equals(HubTransportKind.irohP2p));
        expect(link!.endpointLabel, equals('198.51.100.42:4433'));
        expect(mobileEndpoint.dialCalls.single.alpn, equals(kPolyglotIrohAlpn));
        expect(mobileEndpoint.dialCalls.single.relayUrl, equals(relayUrl));

        // Bidirectional HubEnvelope exchange over control bi-stream.
        link!.frameChannel.incoming.listen(receivedOnMobile.add);
        final promptEnv = HubEnvelope(
          id: 'msg-1',
          type: HubMessageType.promptSend,
          nodeId: 'node-desktop-1',
          payload: const <String, Object?>{'text': 'hello over iroh QUIC'},
        );
        link!.frameChannel.sendEncoded(jsonEncode(promptEnv.toJson()));
        async.flushMicrotasks();
        expect(receivedOnHost, hasLength(1));
        expect(receivedOnHost.single.id, equals('msg-1'));
        expect(
          receivedOnHost.single.payload['text'],
          equals('hello over iroh QUIC'),
        );

        final ackEnv = HubEnvelope(
          id: 'msg-2',
          type: HubMessageType.ack,
          correlationId: 'msg-1',
          nodeId: 'node-desktop-1',
        );
        hostSession!.frameChannel.sendEncoded(jsonEncode(ackEnv.toJson()));
        async.flushMicrotasks();
        expect(receivedOnMobile, hasLength(1));
        expect(receivedOnMobile.single.correlationId, equals('msg-1'));

        // Outbound control frame exceeding maxFrameBytes is rejected synchronously.
        final hugeJson = jsonEncode(<String, Object?>{'blob': 'x' * 5000});
        expect(
          () => link!.frameChannel.sendEncoded(hugeJson),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'payload_too_large',
            ),
          ),
        );

        // Binary data plane: fetchRawStream (raw binary 0x00..0xFF, zero base64).
        HubRemoteFileBytesResult? fetched;
        unawaited(
          link!.binaryChannel!
              .fetchRawStream(
                nodeId: 'node-desktop-1',
                path: 'assets/preview.png',
                workspacePath: '/demo/repo',
              )
              .then((v) => fetched = v),
        );
        async.flushMicrotasks();
        expect(fetched, isNotNull);
        expect(fetched!.notModified, isFalse);
        expect(fetched!.mimeType, equals('image/png'));
        expect(fetched!.etag, equals('"etag-1"'));
        expect(fetched!.bytes, equals(rawPngPayload));

        // Binary data plane: 304 Not Modified short-circuit.
        HubRemoteFileBytesResult? notMod;
        unawaited(
          link!.binaryChannel!
              .fetchRawStream(
                nodeId: 'node-desktop-1',
                path: 'assets/preview.png',
                ifNoneMatch: '"etag-1"',
              )
              .then((v) => notMod = v),
        );
        async.flushMicrotasks();
        expect(notMod!.notModified, isTrue);
        expect(notMod!.bytes, isEmpty);

        // Binary data plane: maxBytes enforcement (413 payload_too_large).
        Object? oversizeErr;
        unawaited(
          link!.binaryChannel!
              .fetchRawStream(
                nodeId: 'node-desktop-1',
                path: 'oversize.bin',
                maxBytes: 128,
              )
              .then<void>((_) {}, onError: (Object e) => oversizeErr = e),
        );
        async.flushMicrotasks();
        expect(
          oversizeErr,
          isA<HubRelayException>().having((e) => e.statusCode, 'statusCode', 413),
        );

        // Binary data plane: uploadChunk over independent QUIC bi-stream.
        final uploadBytes = Uint8List.fromList(<int>[1, 2, 3, 4, 250, 255]);
        HubFileTransferChunkResult? chunkRes;
        unawaited(
          link!.binaryChannel!
              .uploadChunk(
                nodeId: 'node-desktop-1',
                transferId: 'xfer_iroh_42',
                offset: 1024,
                chunkBytes: uploadBytes,
                isLast: true,
              )
              .then((v) => chunkRes = v),
        );
        async.flushMicrotasks();
        expect(chunkRes, isNotNull);
        expect(chunkRes!.transferId, equals('xfer_iroh_42'));
        expect(chunkRes!.receivedOffset, equals(1024 + uploadBytes.length));
        expect(uploadedChunks.single.bytes, equals(uploadBytes));
        expect(uploadedChunks.single.isLast, isTrue);

        unawaited(link!.close());
        unawaited(listener.dispose());
        unawaited(hostEndpoint.close());
        unawaited(mobileEndpoint.close());
        async.flushMicrotasks();
      });
    });

    test('active Direct path degradation notifies healthStream and fails over after grace period', () {
      fakeAsync((async) {
        final backend = FakeIrohTransportBackend();
        const relayUrl = 'https://relay.example.com/';
        late FakeIrohConnection dialerConn;

        backend.dialPlan = (dialer, call) async => (
          initialPaths: <IrohPathSnapshot>[
            IrohPathSnapshot(
              isDirect: true,
              rttMs: 12,
              remoteAddr: '198.51.100.42:4433',
              observedAt: _t0,
            ),
          ],
          onConnected: (FakeIrohConnection c) => dialerConn = c,
          overrideRemoteEndpointId: null,
        );

        late FakeIrohEndpoint hostEndpoint;
        late FakeIrohEndpoint mobileEndpoint;
        late IrohDirectPeerListener listener;

        final hostTrust = PeerTrustCache()
          ..upsert(
            PeerTrustRecord(
              nodeId: 'node-mobile-1',
              deviceId: 'dev-mobile-1',
              peerPublicKey: kTestPeerKeyBeta,
              irohEndpointId: kTestPeerKeyBeta,
              trustedAt: _t0,
            ),
          );
        final mobileTrust = PeerTrustCache()
          ..upsert(
            PeerTrustRecord(
              nodeId: 'node-desktop-1',
              deviceId: 'dev-desktop-1',
              peerPublicKey: kTestPeerKeyAlpha,
              irohEndpointId: kTestPeerKeyAlpha,
              trustedAt: _t0,
            ),
          );

        unawaited(() async {
          hostEndpoint = (await backend.bind(
            const IrohEndpointConfig(
              endpointId: kTestPeerKeyAlpha,
              customRelayUrl: relayUrl,
            ),
          )) as FakeIrohEndpoint;
          mobileEndpoint = (await backend.bind(
            const IrohEndpointConfig(
              endpointId: kTestPeerKeyBeta,
              customRelayUrl: relayUrl,
            ),
          )) as FakeIrohEndpoint;
          listener = IrohDirectPeerListener(
            endpoint: hostEndpoint,
            trustCache: hostTrust,
            onPeerConnected: (_) {},
          )..start();
        }());
        async.flushMicrotasks();

        final connector = IrohHubTransportConnector(
          endpoint: mobileEndpoint,
          trustCache: mobileTrust,
          customRelayUrl: relayUrl,
          degradedGracePeriod: const Duration(seconds: 3),
          clock: () => _t0.add(async.elapsed),
        );

        HubBoundLink? link;
        unawaited(
          connector
              .connect(
                PeerRouteCandidate.fromTrustRecord(
                  mobileTrust.byNodeId('node-desktop-1')!,
                ),
                trigger: ProbeTrigger.startup,
              )
              .then((v) => link = v),
        );
        async.flushMicrotasks();
        expect(link, isNotNull);

        final healthEvents = <HubLinkHealth>[];
        link!.frameChannel.healthStream.listen(healthEvents.add);

        // Transient degradation that recovers at t = 1s keeps link open.
        dialerConn.emitPaths(<IrohPathSnapshot>[
          IrohPathSnapshot(
            isDirect: false,
            rttMs: 110,
            relayUrl: relayUrl,
            observedAt: _t0.add(const Duration(seconds: 1)),
          ),
        ]);
        async.elapse(const Duration(seconds: 1));
        expect(link!.isOpen, isTrue);
        expect(healthEvents.last.degraded, isTrue);

        dialerConn.emitPaths(<IrohPathSnapshot>[
          IrohPathSnapshot(
            isDirect: true,
            rttMs: 18,
            remoteAddr: '198.51.100.42:4433',
            observedAt: _t0.add(const Duration(seconds: 2)),
          ),
        ]);
        async.elapse(const Duration(seconds: 5));
        expect(link!.isOpen, isTrue);
        expect(healthEvents.last.degraded, isFalse);

        // Sustained degradation > 3s closes iroh connection and signals failover.
        dialerConn.emitPaths(<IrohPathSnapshot>[
          IrohPathSnapshot(
            isDirect: false,
            rttMs: 140,
            relayUrl: relayUrl,
            observedAt: _t0.add(const Duration(seconds: 7)),
          ),
        ]);
        async.elapse(const Duration(seconds: 3));
        expect(link!.isOpen, isFalse);
        expect(dialerConn.isClosed, isTrue);
        expect(dialerConn.closeReason, equals('direct_path_degraded_timeout'));
        expect(healthEvents.last.connected, isFalse);
        expect(
          healthEvents.last.failureReason,
          equals('direct_path_degraded_timeout'),
        );

        unawaited(listener.dispose());
        unawaited(hostEndpoint.close());
        unawaited(mobileEndpoint.close());
        async.flushMicrotasks();
      });
    });
  });

  group('3.0s Direct upgrade timeout, PeerRouteCoordinator fallback & key binding', () {
    test('Symmetric NAT (Relay-only for 3.0s) closes iroh connection with zero leak and throws IrohDirectUpgradeTimeoutException', () {
      fakeAsync((async) {
        final backend = FakeIrohTransportBackend();
        const relayUrl = 'https://relay.example.com/';

        // Always stays Relay-only (Symmetric NAT cannot punch UDP hole).
        backend.dialPlan = (dialer, call) async => (
          initialPaths: <IrohPathSnapshot>[
            IrohPathSnapshot(
              isDirect: false,
              rttMs: 120,
              relayUrl: relayUrl,
              observedAt: _t0,
            ),
          ],
          onConnected: null,
          overrideRemoteEndpointId: null,
        );

        late FakeIrohEndpoint hostEndpoint;
        late FakeIrohEndpoint mobileEndpoint;
        unawaited(() async {
          hostEndpoint = (await backend.bind(
            const IrohEndpointConfig(
              endpointId: kTestPeerKeyAlpha,
              customRelayUrl: relayUrl,
            ),
          )) as FakeIrohEndpoint;
          mobileEndpoint = (await backend.bind(
            const IrohEndpointConfig(
              endpointId: kTestPeerKeyBeta,
              customRelayUrl: relayUrl,
            ),
          )) as FakeIrohEndpoint;
        }());
        async.flushMicrotasks();

        final trust = PeerTrustCache()
          ..upsert(
            PeerTrustRecord(
              nodeId: 'node-desktop-1',
              deviceId: 'dev-desktop-1',
              peerPublicKey: kTestPeerKeyAlpha,
              irohEndpointId: kTestPeerKeyAlpha,
              trustedAt: _t0,
            ),
          );

        final connector = IrohHubTransportConnector(
          endpoint: mobileEndpoint,
          trustCache: trust,
          customRelayUrl: relayUrl,
          clock: () => _t0.add(async.elapsed),
        );

        Object? error;
        unawaited(
          connector
              .connect(
                PeerRouteCandidate.fromTrustRecord(
                  trust.byNodeId('node-desktop-1')!,
                ),
                trigger: ProbeTrigger.startup,
              )
              .then<void>((_) {}, onError: (Object e) => error = e),
        );

        async.elapse(const Duration(milliseconds: 2999));
        expect(error, isNull);
        expect(mobileEndpoint.openConnectionCount, equals(1));

        // Exactly at 3.0s: iroh connection is closed and timeout exception thrown.
        async.elapse(const Duration(milliseconds: 1));
        expect(error, isA<IrohDirectUpgradeTimeoutException>());
        expect(mobileEndpoint.openConnectionCount, equals(0));
        expect(
          mobileEndpoint.allConnections.single.closeReason,
          equals('direct_upgrade_timeout'),
        );

        // Verify PeerRouteCoordinator stays seamlessly on relayWs when iroh times out!
        final coordinator = PeerRouteCoordinator(
          connectors: <HubTransportConnector>[
            _StubRelayConnector(),
            connector,
          ],
          clock: () => _t0.add(async.elapsed),
        );

        HubBoundLink? activeLink;
        unawaited(
          coordinator
              .probeRoute(
                PeerRouteCandidate.fromTrustRecord(
                  trust.byNodeId('node-desktop-1')!,
                ),
                trigger: ProbeTrigger.startup,
              )
              .then((v) => activeLink = v),
        );
        async.elapse(const Duration(seconds: 4));
        expect(activeLink, isNotNull);
        expect(activeLink!.kind, equals(HubTransportKind.relayWs));
        expect(
          coordinator.activeKindFor('node-desktop-1'),
          equals(HubTransportKind.relayWs),
        );
        expect(mobileEndpoint.openConnectionCount, equals(0));

        unawaited(coordinator.dispose(closeFallbackLink: true));
        unawaited(hostEndpoint.close());
        unawaited(mobileEndpoint.close());
        async.flushMicrotasks();
      });
    });

    test('late dial completing after 3.0s budget and high-RTT Direct paths close with zero leaks', () {
      fakeAsync((async) {
        final backend = FakeIrohTransportBackend();
        const relayUrl = 'https://relay.example.com/';

        // Scenario A: dial itself takes 4.0s (> 3.0s budget) -> must close late conn.
        backend.dialPlan = (dialer, call) {
          final completer = Completer<({
            List<IrohPathSnapshot> initialPaths,
            void Function(FakeIrohConnection clientConn)? onConnected,
            String? overrideRemoteEndpointId,
          })>();
          Timer(const Duration(seconds: 4), () {
            completer.complete((
              initialPaths: <IrohPathSnapshot>[
                IrohPathSnapshot(
                  isDirect: true,
                  rttMs: 10,
                  remoteAddr: '198.51.100.42:4433',
                  observedAt: _t0.add(const Duration(seconds: 4)),
                ),
              ],
              onConnected: null,
              overrideRemoteEndpointId: null,
            ));
          });
          return completer.future;
        };

        late FakeIrohEndpoint hostEndpoint;
        late FakeIrohEndpoint mobileEndpoint;
        unawaited(() async {
          hostEndpoint = (await backend.bind(
            const IrohEndpointConfig(
              endpointId: kTestPeerKeyAlpha,
              customRelayUrl: relayUrl,
            ),
          )) as FakeIrohEndpoint;
          mobileEndpoint = (await backend.bind(
            const IrohEndpointConfig(
              endpointId: kTestPeerKeyBeta,
              customRelayUrl: relayUrl,
            ),
          )) as FakeIrohEndpoint;
        }());
        async.flushMicrotasks();

        final trust = PeerTrustCache()
          ..upsert(
            PeerTrustRecord(
              nodeId: 'node-desktop-1',
              deviceId: 'dev-desktop-1',
              peerPublicKey: kTestPeerKeyAlpha,
              irohEndpointId: kTestPeerKeyAlpha,
              trustedAt: _t0,
            ),
          );

        final connector = IrohHubTransportConnector(
          endpoint: mobileEndpoint,
          trustCache: trust,
          customRelayUrl: relayUrl,
          maxAcceptableRttMs: 80,
          clock: () => _t0.add(async.elapsed),
        );
        final candidate = PeerRouteCandidate.fromTrustRecord(
          trust.byNodeId('node-desktop-1')!,
        );

        Object? lateDialErr;
        unawaited(
          connector
              .connect(candidate, trigger: ProbeTrigger.startup)
              .then<void>((_) {}, onError: (Object e) => lateDialErr = e),
        );
        async.elapse(const Duration(seconds: 3));
        expect(lateDialErr, isA<IrohDirectUpgradeTimeoutException>());

        // Advance past t = 4s when late dial resolves: late connection must be auto-closed!
        async.elapse(const Duration(seconds: 2));
        expect(mobileEndpoint.openConnectionCount, equals(0));
        expect(
          mobileEndpoint.allConnections.single.closeReason,
          equals('direct_upgrade_timeout'),
        );

        // Scenario B: Direct path arrives with RTT 250ms > maxAcceptableRttMs (80ms).
        backend.dialPlan = (dialer, call) async => (
          initialPaths: <IrohPathSnapshot>[
            IrohPathSnapshot(
              isDirect: true,
              rttMs: 250,
              remoteAddr: '198.51.100.42:4433',
              observedAt: _t0.add(async.elapsed),
            ),
          ],
          onConnected: null,
          overrideRemoteEndpointId: null,
        );
        Object? highRttErr;
        unawaited(
          connector
              .connect(candidate, trigger: ProbeTrigger.manual)
              .then<void>((_) {}, onError: (Object e) => highRttErr = e),
        );
        async.elapse(const Duration(seconds: 3));
        expect(highRttErr, isA<IrohDirectUpgradeTimeoutException>());
        expect(mobileEndpoint.openConnectionCount, equals(0));

        unawaited(hostEndpoint.close());
        unawaited(mobileEndpoint.close());
        async.flushMicrotasks();
      });
    });

    test('enforces strict PeerTrustRecord.peerPublicKey <-> candidate.irohEndpointId binding', () async {
      final backend = FakeIrohTransportBackend();
      final mobileEndpoint = (await backend.bind(
        const IrohEndpointConfig(
          endpointId: kTestPeerKeyBeta,
          customRelayUrl: 'https://relay.example.com/',
        ),
      )) as FakeIrohEndpoint;

      final trust = PeerTrustCache()
        ..upsert(
          PeerTrustRecord(
            nodeId: 'node-desktop-1',
            deviceId: 'dev-desktop-1',
            peerPublicKey: kTestPeerKeyAlpha,
            irohEndpointId: kTestPeerKeyAlpha,
            trustedAt: _t0,
          ),
        );

      final connector = IrohHubTransportConnector(
        endpoint: mobileEndpoint,
        trustCache: trust,
        customRelayUrl: 'https://relay.example.com/',
      );

      // Mismatched irohEndpointId (relay hint hijack attempt).
      final hijackedCandidate = PeerRouteCandidate(
        nodeId: 'node-desktop-1',
        peerPublicKey: kTestPeerKeyAlpha,
        directHints: PeerDirectHints(irohEndpointId: kTestPeerKeyGamma),
      );
      expect(connector.canConnect(hijackedCandidate), isFalse);
      await expectLater(
        () => connector.connect(hijackedCandidate, trigger: ProbeTrigger.manual),
        throwsA(
          isA<IrohTransportException>().having(
            (e) => e.code,
            'code',
            'invalid_peer_identity',
          ),
        ),
      );

      // Small-order Ed25519 torsion point rejected even without trustCache.
      final statelessConnector = IrohHubTransportConnector(
        endpoint: mobileEndpoint,
      );
      final torsionCandidate = PeerRouteCandidate(
        nodeId: 'node-torsion',
        peerPublicKey: kSmallOrderKeyOrder8a,
        directHints: PeerDirectHints(irohEndpointId: kSmallOrderKeyOrder8a),
      );
      expect(statelessConnector.canConnect(torsionCandidate), isFalse);
      expect(mobileEndpoint.dialCalls, isEmpty);

      await mobileEndpoint.close();
    });
  });

  group('IrohDirectPeerListener trust gating & live revokePeer', () {
    test('immediately closes untrusted, revoked, malformed, and small-order inbound peers', () {
      fakeAsync((async) {
        final backend = FakeIrohTransportBackend();
        late FakeIrohEndpoint hostEndpoint;
        unawaited(() async {
          hostEndpoint = (await backend.bind(
            const IrohEndpointConfig(
              endpointId: kTestPeerKeyAlpha,
              customRelayUrl: 'https://relay.example.com/',
            ),
          )) as FakeIrohEndpoint;
        }());
        async.flushMicrotasks();

        final trust = PeerTrustCache()
          ..upsert(
            PeerTrustRecord(
              nodeId: 'node-mobile-1',
              deviceId: 'dev-mobile-1',
              peerPublicKey: kTestPeerKeyBeta,
              irohEndpointId: kTestPeerKeyBeta,
              trustedAt: _t0,
            ),
          );

        final accepted = <IrohInboundPeerSession>[];
        final rejected = <({String id, String reason})>[];
        final listener = IrohDirectPeerListener(
          endpoint: hostEndpoint,
          trustCache: trust,
          onPeerConnected: accepted.add,
          onPeerRejected: (id, reason) => rejected.add((id: id, reason: reason)),
        )..start();

        // 1. Untrusted valid Ed25519 peer.
        final untrustedConn = hostEndpoint.injectInboundFrom(
          remoteEndpointId: kTestPeerKeyGamma,
        );
        // 2. Small-order Ed25519 torsion point.
        final smallOrderConn = hostEndpoint.injectInboundFrom(
          remoteEndpointId: kSmallOrderKeyOrder4,
        );
        // 3. Malformed empty/non-hex endpointId.
        final malformedConn = hostEndpoint.injectInboundFrom(
          remoteEndpointId: 'not-a-valid-key',
        );
        async.flushMicrotasks();

        expect(untrustedConn.isClosed, isTrue);
        expect(untrustedConn.closeReason, equals('untrusted_peer'));
        expect(smallOrderConn.isClosed, isTrue);
        expect(smallOrderConn.closeReason, equals('untrusted_peer'));
        expect(malformedConn.isClosed, isTrue);
        expect(malformedConn.closeReason, equals('untrusted_peer'));
        expect(accepted, isEmpty);
        expect(rejected, hasLength(3));

        // 4. Revoked peer cannot connect either.
        trust.revokeByNodeId('node-mobile-1', revocationEpoch: 2);
        final revokedConn = hostEndpoint.injectInboundFrom(
          remoteEndpointId: kTestPeerKeyBeta,
        );
        async.flushMicrotasks();
        expect(revokedConn.isClosed, isTrue);
        expect(revokedConn.closeReason, equals('untrusted_peer'));

        unawaited(listener.dispose());
        unawaited(hostEndpoint.close());
        async.flushMicrotasks();
      });
    });

    test('revokePeer immediately disconnects all active inbound connections for that Ed25519 key', () {
      fakeAsync((async) {
        final backend = FakeIrohTransportBackend();
        const relayUrl = 'https://relay.example.com/';

        late FakeIrohEndpoint hostEndpoint;
        late FakeIrohEndpoint mobileEndpoint;
        late IrohDirectPeerListener listener;
        final acceptedSessions = <IrohInboundPeerSession>[];

        final hostTrust = PeerTrustCache()
          ..upsert(
            PeerTrustRecord(
              nodeId: 'node-mobile-1',
              deviceId: 'dev-mobile-1',
              peerPublicKey: kTestPeerKeyBeta,
              irohEndpointId: kTestPeerKeyBeta,
              trustedAt: _t0,
            ),
          );
        final mobileTrust = PeerTrustCache()
          ..upsert(
            PeerTrustRecord(
              nodeId: 'node-desktop-1',
              deviceId: 'dev-desktop-1',
              peerPublicKey: kTestPeerKeyAlpha,
              irohEndpointId: kTestPeerKeyAlpha,
              trustedAt: _t0,
            ),
          );

        unawaited(() async {
          hostEndpoint = (await backend.bind(
            const IrohEndpointConfig(
              endpointId: kTestPeerKeyAlpha,
              customRelayUrl: relayUrl,
            ),
          )) as FakeIrohEndpoint;
          mobileEndpoint = (await backend.bind(
            const IrohEndpointConfig(
              endpointId: kTestPeerKeyBeta,
              customRelayUrl: relayUrl,
            ),
          )) as FakeIrohEndpoint;
          listener = IrohDirectPeerListener(
            endpoint: hostEndpoint,
            trustCache: hostTrust,
            onPeerConnected: acceptedSessions.add,
          )..start();
        }());
        async.flushMicrotasks();

        final connector = IrohHubTransportConnector(
          endpoint: mobileEndpoint,
          trustCache: mobileTrust,
          customRelayUrl: relayUrl,
          clock: () => _t0.add(async.elapsed),
        );
        final candidate = PeerRouteCandidate.fromTrustRecord(
          mobileTrust.byNodeId('node-desktop-1')!,
        );

        // Open two simultaneous inbound connections from the same peer key.
        HubBoundLink? link1;
        HubBoundLink? link2;
        unawaited(
          connector
              .connect(candidate, trigger: ProbeTrigger.startup)
              .then((v) => link1 = v),
        );
        unawaited(
          connector
              .connect(candidate, trigger: ProbeTrigger.manual)
              .then((v) => link2 = v),
        );
        async.flushMicrotasks();

        expect(link1!.isOpen, isTrue);
        expect(link2!.isOpen, isTrue);
        expect(acceptedSessions, hasLength(2));
        expect(listener.activeConnectionCountForPeer(kTestPeerKeyBeta), equals(2));

        // Live revokePeer immediately disconnects BOTH connections & updates cache!
        int? disconnected;
        unawaited(
          listener
              .revokePeer(kTestPeerKeyBeta, revocationEpoch: 5)
              .then((n) => disconnected = n),
        );
        async.flushMicrotasks();

        expect(disconnected, equals(2));
        expect(hostTrust.isPublicKeyTrusted(kTestPeerKeyBeta), isFalse);
        expect(hostTrust.revocationEpoch, equals(5));
        expect(listener.activeConnectionCount, equals(0));
        expect(link1!.isOpen, isFalse);
        expect(link2!.isOpen, isFalse);
        expect(
          acceptedSessions.every((s) => s.connection.isClosed),
          isTrue,
        );

        // Reconnect attempt after revocation is immediately closed as untrusted_peer.
        final postRevokeConn = hostEndpoint.injectInboundFrom(
          remoteEndpointId: kTestPeerKeyBeta,
        );
        async.flushMicrotasks();
        expect(postRevokeConn.isClosed, isTrue);
        expect(postRevokeConn.closeReason, equals('untrusted_peer'));

        unawaited(listener.dispose());
        unawaited(hostEndpoint.close());
        unawaited(mobileEndpoint.close());
        async.flushMicrotasks();
      });
    });
  });
}
