import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_iroh_flutter/polyglot_iroh_flutter.dart';
import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart';

/// RFC 8032 Section 7.1 Test Vector 1 public key (valid on-curve Ed25519).
const String _kValidPeerAlpha =
    'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a';

/// RFC 8032 Section 7.1 Test Vector 2 public key.
const String _kValidPeerBeta =
    '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c';

/// RFC 8032 Section 7.1 Test Vector 1 32-byte private seed.
const String _kValidSeedHex =
    '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60';

/// Small-order Ed25519 torsion point (order 4, y = 0).
const String _kSmallOrderKey =
    '0000000000000000000000000000000000000000000000000000000000000000';

final class _FakeNativeBiStream implements IrohFlutterNativeBiStream {
  _FakeNativeBiStream({List<Uint8List>? inboundChunks}) {
    if (inboundChunks != null) {
      _inbound.addAll(inboundChunks);
    }
  }

  final Queue<Uint8List> _inbound = Queue<Uint8List>();
  final List<List<int>> written = <List<int>>[];
  int finishCalls = 0;
  int resetCalls = 0;
  int stopCalls = 0;

  @override
  Future<Uint8List?> read(int maxLen) async {
    if (_inbound.isEmpty) return null;
    return _inbound.removeFirst();
  }

  @override
  Future<void> writeAll(List<int> data) async {
    written.add(List<int>.from(data));
  }

  @override
  Future<void> finish() async {
    finishCalls += 1;
  }

  @override
  Future<void> reset(int errorCode) async {
    resetCalls += 1;
  }

  @override
  Future<void> stop(int errorCode) async {
    stopCalls += 1;
  }
}

final class _FakeNativeConnection implements IrohFlutterNativeConnection {
  _FakeNativeConnection({
    required this.remoteEndpointIdHex,
    List<IrohNativePathSample> initialPaths = const <IrohNativePathSample>[],
  }) : _paths = initialPaths;

  @override
  final String remoteEndpointIdHex;

  List<IrohNativePathSample> _paths;
  final Completer<String> _closedCompleter = Completer<String>();
  final Queue<IrohFlutterNativeBiStream> _incomingBi =
      Queue<IrohFlutterNativeBiStream>();
  final List<_FakeNativeBiStream> openedBi = <_FakeNativeBiStream>[];

  int pathsStreamSubscriptions = 0;
  int pathsStreamCancellations = 0;
  int closeCalls = 0;
  int? lastCloseCode;
  String? lastCloseReason;

  StreamController<List<IrohNativePathSample>>? _activePathsController;

  @override
  List<IrohNativePathSample> get paths => _paths;

  void pushPaths(List<IrohNativePathSample> next) {
    _paths = next;
    _activePathsController?.add(next);
  }

  void enqueueIncomingBi(IrohFlutterNativeBiStream stream) {
    _incomingBi.addLast(stream);
  }

  void simulateRemoteClose([String reason = 'remote_closed']) {
    if (!_closedCompleter.isCompleted) {
      _closedCompleter.complete(reason);
    }
    unawaited(_activePathsController?.close());
  }

  @override
  Stream<List<IrohNativePathSample>> pathsStream() {
    late final StreamController<List<IrohNativePathSample>> controller;
    controller = StreamController<List<IrohNativePathSample>>(
      onListen: () {
        pathsStreamSubscriptions += 1;
        _activePathsController = controller;
        controller.add(_paths);
      },
      onCancel: () {
        pathsStreamCancellations += 1;
        if (identical(_activePathsController, controller)) {
          _activePathsController = null;
        }
      },
    );
    return controller.stream;
  }

  @override
  Future<IrohFlutterNativeBiStream> openBi() async {
    final stream = _FakeNativeBiStream();
    openedBi.add(stream);
    return stream;
  }

  @override
  Future<IrohFlutterNativeBiStream?> acceptBi() async {
    if (_incomingBi.isNotEmpty) {
      return _incomingBi.removeFirst();
    }
    if (_closedCompleter.isCompleted) {
      throw StateError('Connection closed');
    }
    await _closedCompleter.future;
    throw StateError('Connection closed');
  }

  @override
  Future<String> closed() => _closedCompleter.future;

  @override
  void close({int errorCode = 0, List<int> reason = const <int>[]}) {
    closeCalls += 1;
    lastCloseCode = errorCode;
    lastCloseReason = utf8.decode(reason, allowMalformed: true);
    if (!_closedCompleter.isCompleted) {
      _closedCompleter.complete(lastCloseReason!);
    }
    unawaited(_activePathsController?.close());
  }
}

final class _RecordedConnectCall {
  const _RecordedConnectCall({
    required this.remoteEndpointIdHex,
    required this.alpn,
    required this.relayUrls,
    required this.ipAddrs,
  });

  final String remoteEndpointIdHex;
  final String alpn;
  final List<String> relayUrls;
  final List<String> ipAddrs;
}

final class _FakeNativeEndpoint implements IrohFlutterNativeEndpoint {
  _FakeNativeEndpoint({required this.localEndpointIdHex});

  @override
  final String localEndpointIdHex;

  bool _closed = false;
  int closeCalls = 0;

  final List<_RecordedConnectCall> connectCalls = <_RecordedConnectCall>[];
  final Queue<_FakeNativeConnection> _pendingAccepts =
      Queue<_FakeNativeConnection>();
  final Queue<Completer<IrohFlutterNativeConnection?>> _acceptWaiters =
      Queue<Completer<IrohFlutterNativeConnection?>>();

  _FakeNativeConnection Function(_RecordedConnectCall call)? onConnect;

  @override
  bool get isClosed => _closed;

  void enqueueIncoming(_FakeNativeConnection conn) {
    if (_acceptWaiters.isNotEmpty) {
      final waiter = _acceptWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(conn);
      }
      return;
    }
    _pendingAccepts.addLast(conn);
  }

  @override
  Future<IrohFlutterNativeConnection> connect({
    required String remoteEndpointIdHex,
    required List<int> alpnBytes,
    required List<String> relayUrls,
    required List<String> ipAddrs,
  }) async {
    final call = _RecordedConnectCall(
      remoteEndpointIdHex: remoteEndpointIdHex,
      alpn: utf8.decode(alpnBytes),
      relayUrls: List<String>.unmodifiable(relayUrls),
      ipAddrs: List<String>.unmodifiable(ipAddrs),
    );
    connectCalls.add(call);
    if (onConnect != null) {
      return onConnect!(call);
    }
    return _FakeNativeConnection(remoteEndpointIdHex: remoteEndpointIdHex);
  }

  @override
  Future<IrohFlutterNativeConnection?> accept() {
    if (_pendingAccepts.isNotEmpty) {
      return Future<IrohFlutterNativeConnection?>.value(
        _pendingAccepts.removeFirst(),
      );
    }
    if (_closed) {
      return Future<IrohFlutterNativeConnection?>.value(null);
    }
    final completer = Completer<IrohFlutterNativeConnection?>();
    _acceptWaiters.addLast(completer);
    return completer.future;
  }

  @override
  Future<void> close() async {
    _closed = true;
    closeCalls += 1;
    while (_acceptWaiters.isNotEmpty) {
      final waiter = _acceptWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(null);
      }
    }
  }
}

final class _FakeDriver implements IrohFlutterDriver {
  int initCalls = 0;
  String? lastLibraryPath;
  bool failNextInit = false;
  bool failNextBind = false;
  String nextLocalEndpointId = _kValidPeerAlpha;

  final List<IrohRelayModePlan> boundPlans = <IrohRelayModePlan>[];
  final List<_FakeNativeEndpoint> createdEndpoints = <_FakeNativeEndpoint>[];

  Uint8List? observedSeedReference;
  Uint8List? observedSeedSnapshotDuringBind;

  @override
  Future<void> ensureInitialized({String? libraryPath}) async {
    initCalls += 1;
    lastLibraryPath = libraryPath;
    if (failNextInit) {
      failNextInit = false;
      throw StateError('Simulated FFI load failure');
    }
  }

  @override
  Future<IrohFlutterNativeEndpoint> bindEndpoint({
    required IrohRelayModePlan plan,
    Uint8List? secretKeySeed,
  }) async {
    boundPlans.add(plan);
    observedSeedReference = secretKeySeed;
    observedSeedSnapshotDuringBind = secretKeySeed == null
        ? null
        : Uint8List.fromList(secretKeySeed);
    if (failNextBind) {
      failNextBind = false;
      throw StateError('Simulated bind failure');
    }
    final endpoint = _FakeNativeEndpoint(
      localEndpointIdHex: nextLocalEndpointId,
    );
    createdEndpoints.add(endpoint);
    return endpoint;
  }
}

void main() {
  group('resolveIrohRelayModePlan (fail-closed privacy)', () {
    test('rejects missing customRelayUrl when allowDefaultPublicRelays is false', () {
      const config = IrohEndpointConfig(
        allowDefaultPublicRelays: false,
      );
      expect(
        () => resolveIrohRelayModePlan(config),
        throwsArgumentError,
      );
    });

    test('enforces custom relay and disables n0 public address lookup by default', () {
      const config = IrohEndpointConfig(
        customRelayUrl: 'https://relay.example.com/',
      );
      final plan = resolveIrohRelayModePlan(config);
      expect(plan.useCustomRelayOnly, isTrue);
      expect(plan.disablePublicAddressLookup, isTrue);
      expect(plan.customRelayUrls, equals(<String>['https://relay.example.com/']));
      expect(plan.alpn, equals(kPolyglotIrohAlpn));
    });

    test('permits n0 default relays only when explicitly opted in', () {
      const config = IrohEndpointConfig(
        allowDefaultPublicRelays: true,
      );
      final plan = resolveIrohRelayModePlan(config);
      expect(plan.useCustomRelayOnly, isFalse);
      expect(plan.disablePublicAddressLookup, isFalse);
      expect(plan.customRelayUrls, isEmpty);
    });

    test('rejects non-http(s) relay URLs and empty ALPN', () {
      expect(
        () => resolveIrohRelayModePlan(
          const IrohEndpointConfig(customRelayUrl: 'ftp://relay.example.com/'),
        ),
        throwsArgumentError,
      );
      expect(
        () => resolveIrohRelayModePlan(
          const IrohEndpointConfig(
            customRelayUrl: 'https://relay.example.com/',
            alpn: '   ',
          ),
        ),
        throwsArgumentError,
      );
    });
  });

  group('Ed25519 seed decoding & zeroization', () {
    test('decodes strict 64 lowercase hex seed and rejects malformed seeds', () {
      final decoded = decodeEd25519SeedHex(_kValidSeedHex);
      expect(decoded.length, equals(32));
      expect(decoded[0], equals(0x9d));
      expect(decoded[31], equals(0x60));
      zeroizeBytes(decoded);
      expect(decoded.every((b) => b == 0), isTrue);

      expect(
        () => decodeEd25519SeedHex(_kValidSeedHex.toUpperCase()),
        throwsArgumentError,
      );
      expect(() => decodeEd25519SeedHex('abcd'), throwsArgumentError);
    });

    test('withZeroizedEd25519Seed wipes buffer on normal return and exception', () {
      late Uint8List capturedNormal;
      final firstByte = withZeroizedEd25519Seed<int>(_kValidSeedHex, (bytes) {
        capturedNormal = bytes;
        expect(bytes[0], equals(0x9d));
        return bytes[0];
      });
      expect(firstByte, equals(0x9d));
      expect(capturedNormal.every((b) => b == 0), isTrue);

      late Uint8List capturedError;
      expect(
        () => withZeroizedEd25519Seed<void>(_kValidSeedHex, (bytes) {
          capturedError = bytes;
          expect(bytes[0], equals(0x9d));
          throw StateError('boom');
        }),
        throwsStateError,
      );
      expect(capturedError.every((b) => b == 0), isTrue);
    });
  });

  group('normalizeIrohDirectSocketAddrs & path snapshot mapping', () {
    test('normalizes valid IPv4/IPv6 socket addrs and discards hostnames', () {
      final normalized = normalizeIrohDirectSocketAddrs(<String>[
        '192.0.2.10:37890',
        'https://198.51.100.42:4433',
        '[2001:db8::1]:4433',
        'https://[2001:db8::1]:4433',
        'relay.example.com:443',
        'not-an-addr',
        '192.0.2.10:99999',
      ]);
      expect(
        normalized,
        equals(<String>[
          '192.0.2.10:37890',
          '198.51.100.42:4433',
          '[2001:db8::1]:4433',
        ]),
      );
    });

    test('unwraps iroh_quic Debug transport address wrappers', () {
      final now = DateTime.utc(2027, 1, 1);
      final direct = mapIrohPathSnapshot(
        isIp: true,
        isRelay: false,
        remoteAddr: 'Ip(198.51.100.42:4433)',
        rtt: const Duration(milliseconds: 14),
        observedAt: now,
      );
      expect(direct.isDirect, isTrue);
      expect(direct.rttMs, equals(14));
      expect(direct.remoteAddr, equals('198.51.100.42:4433'));
      expect(direct.relayUrl, isNull);

      final relay = mapIrohPathSnapshot(
        isIp: false,
        isRelay: true,
        remoteAddr: 'Relay(RelayUrl("https://relay.example.com/"))',
        rtt: const Duration(milliseconds: 62),
        observedAt: now,
      );
      expect(relay.isDirect, isFalse);
      expect(relay.rttMs, equals(62));
      expect(relay.remoteAddr, isNull);
      expect(relay.relayUrl, equals('https://relay.example.com/'));
    });
  });

  group('IrohFlutterTransportBackend adapter lifecycle', () {
    test('lazy-initializes FFI only on valid bind and retries after init error', () async {
      final driver = _FakeDriver();
      final backend = IrohFlutterTransportBackend(
        libraryPath: '/synthetic/libirohdart_ffi.so',
        driver: driver,
      );

      // Construction never touches native FFI.
      expect(driver.initCalls, equals(0));

      // Invalid config fails closed BEFORE ensureInitialized().
      await expectLater(
        () => backend.bind(const IrohEndpointConfig()),
        throwsArgumentError,
      );
      expect(driver.initCalls, equals(0));

      // Init failure does not poison subsequent bind retries.
      driver.failNextInit = true;
      await expectLater(
        () => backend.bind(
          const IrohEndpointConfig(
            customRelayUrl: 'https://relay.example.com/',
          ),
        ),
        throwsStateError,
      );
      expect(driver.initCalls, equals(1));

      final ep1 = await backend.bind(
        const IrohEndpointConfig(
          customRelayUrl: 'https://relay.example.com/',
        ),
      );
      final ep2 = await backend.bind(
        const IrohEndpointConfig(
          customRelayUrl: 'https://relay.example.com/',
        ),
      );
      expect(driver.initCalls, equals(2));
      expect(driver.lastLibraryPath, equals('/synthetic/libirohdart_ffi.so'));
      expect(ep1.localEndpointId, equals(_kValidPeerAlpha));
      await ep1.close();
      await ep2.close();
    });

    test('zeroizes Ed25519 seed buffer after bind success and bind failure', () async {
      final driver = _FakeDriver();
      final backend = IrohFlutterTransportBackend(driver: driver);

      final ep = await backend.bind(
        const IrohEndpointConfig(
          secretKeySeedHex: _kValidSeedHex,
          endpointId: _kValidPeerAlpha,
          customRelayUrl: 'https://relay.example.com/',
        ),
      );
      expect(driver.observedSeedSnapshotDuringBind?[0], equals(0x9d));
      expect(driver.observedSeedReference!.every((b) => b == 0), isTrue);
      await ep.close();

      driver.failNextBind = true;
      await expectLater(
        () => backend.bind(
          const IrohEndpointConfig(
            secretKeySeedHex: _kValidSeedHex,
            customRelayUrl: 'https://relay.example.com/',
          ),
        ),
        throwsStateError,
      );
      expect(driver.observedSeedReference!.every((b) => b == 0), isTrue);
    });

    test('closes native endpoint fail-closed on endpointId mismatch or small-order key', () async {
      final driver = _FakeDriver()..nextLocalEndpointId = _kValidPeerBeta;
      final backend = IrohFlutterTransportBackend(driver: driver);

      await expectLater(
        () => backend.bind(
          const IrohEndpointConfig(
            endpointId: _kValidPeerAlpha,
            customRelayUrl: 'https://relay.example.com/',
          ),
        ),
        throwsA(
          isA<IrohTransportException>().having(
            (e) => e.code,
            'code',
            'endpoint_id_mismatch',
          ),
        ),
      );
      expect(driver.createdEndpoints.last.closeCalls, equals(1));

      driver.nextLocalEndpointId = _kSmallOrderKey;
      await expectLater(
        () => backend.bind(
          const IrohEndpointConfig(
            customRelayUrl: 'https://relay.example.com/',
          ),
        ),
        throwsA(
          isA<IrohTransportException>().having(
            (e) => e.code,
            'code',
            'invalid_local_endpoint_id',
          ),
        ),
      );
      expect(driver.createdEndpoints.last.closeCalls, equals(1));
    });

    test('bridges dial, incoming accept loop, pathsStream cleanup, bi-streams, and close', () async {
      final driver = _FakeDriver();
      final backend = IrohFlutterTransportBackend(
        driver: driver,
        clock: () => DateTime.utc(2027, 1, 1),
      );
      final ep = await backend.bind(
        const IrohEndpointConfig(
          customRelayUrl: 'https://relay.example.com/',
        ),
      );
      final nativeEp = driver.createdEndpoints.single;

      // Rejects small-order remote peer ID before native connect.
      await expectLater(
        () => ep.dial(remoteEndpointId: _kSmallOrderKey),
        throwsArgumentError,
      );
      expect(nativeEp.connectCalls, isEmpty);

      // Dial forwards custom relay fallback and normalized direct socket addrs.
      final outboundNative = _FakeNativeConnection(
        remoteEndpointIdHex: _kValidPeerBeta,
        initialPaths: const <IrohNativePathSample>[
          IrohNativePathSample(
            isIp: false,
            isRelay: true,
            remoteAddr: 'Relay(RelayUrl("https://relay.example.com/"))',
            rtt: Duration(milliseconds: 55),
          ),
        ],
      );
      nativeEp.onConnect = (_) => outboundNative;

      final conn = await ep.dial(
        remoteEndpointId: _kValidPeerBeta,
        directAddrs: const <String>[
          'https://192.0.2.5:37890',
          'invalid-hostname:443',
        ],
      );
      expect(nativeEp.connectCalls.single.alpn, equals(kPolyglotIrohAlpn));
      expect(
        nativeEp.connectCalls.single.relayUrls,
        equals(<String>['https://relay.example.com/']),
      );
      expect(
        nativeEp.connectCalls.single.ipAddrs,
        equals(<String>['192.0.2.5:37890']),
      );

      // Broadcast pathsStream starts native watcher lazily and cancels it when
      // all Dart listeners unsubscribe.
      expect(outboundNative.pathsStreamSubscriptions, equals(0));
      final observedPaths = <List<IrohPathSnapshot>>[];
      final subA = conn.pathsStream.listen(observedPaths.add);
      final subB = conn.pathsStream.listen((_) {});
      expect(outboundNative.pathsStreamSubscriptions, equals(1));

      outboundNative.pushPaths(const <IrohNativePathSample>[
        IrohNativePathSample(
          isIp: true,
          isRelay: false,
          remoteAddr: 'Ip(198.51.100.7:4433)',
          rtt: Duration(milliseconds: 11),
        ),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(observedPaths.last.single.isDirect, isTrue);
      expect(observedPaths.last.single.remoteAddr, equals('198.51.100.7:4433'));

      await subA.cancel();
      expect(outboundNative.pathsStreamCancellations, equals(0));
      await subB.cancel();
      expect(outboundNative.pathsStreamCancellations, equals(1));

      // Bi-stream write/finish/readChunks/close parity.
      final inboundStream = _FakeNativeBiStream(
        inboundChunks: <Uint8List>[
          Uint8List.fromList(utf8.encode('hello ')),
          Uint8List.fromList(utf8.encode('iroh')),
        ],
      );
      outboundNative.enqueueIncomingBi(inboundStream);
      final acceptedBi = await conn.acceptBiStream();
      expect(acceptedBi, isNotNull);
      final chunks = await acceptedBi!.readChunks().toList();
      expect(
        utf8.decode(chunks.expand((c) => c).toList()),
        equals('hello iroh'),
      );
      await acceptedBi.writeBytes(utf8.encode('pong'));
      await acceptedBi.finish();
      await acceptedBi.finish(); // idempotent
      expect(inboundStream.finishCalls, equals(1));
      await acceptedBi.close();
      expect(inboundStream.stopCalls, equals(1));
      expect(inboundStream.resetCalls, equals(0)); // already finished

      // Incoming connection accept loop & endpoint close cleanup.
      final acceptedConns = <IrohConnectionHandle>[];
      final incomingSub = ep.incomingConnections.listen(acceptedConns.add);
      final inboundNative = _FakeNativeConnection(
        remoteEndpointIdHex: _kValidPeerBeta,
      );
      nativeEp.enqueueIncoming(inboundNative);
      await Future<void>.delayed(Duration.zero);
      expect(acceptedConns.length, equals(1));
      expect(acceptedConns.single.remoteEndpointId, equals(_kValidPeerBeta));

      await ep.notifyNetworkChanged();
      await ep.close();
      await incomingSub.cancel();

      expect(nativeEp.closeCalls, equals(1));
      expect(outboundNative.closeCalls, equals(1));
      expect(inboundNative.closeCalls, equals(1));
      expect(conn.isClosed, isTrue);
      expect(await conn.acceptBiStream(), isNull);
    });
  });
}
