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

/// RFC 8032 Section 7.1 Test Vector 3 public key.
const String _kValidPeerGamma =
    'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025';

/// RFC 8032 Section 7.1 Test Vector 1 32-byte private seed.
const String _kValidSeedHex =
    '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60';

/// Small-order Ed25519 torsion point (order 4, y = 0).
const String _kSmallOrderKey =
    '0000000000000000000000000000000000000000000000000000000000000000';

final class _FakeNativeBiStream implements IrohFlutterNativeBiStream {
  _FakeNativeBiStream({
    List<Uint8List>? inboundChunks,
    this.blockReadOnCompleter,
    this.blockWriteOnCompleter,
    this.simulateRustMutexOnStopAndReset = false,
  }) {
    if (inboundChunks != null) {
      _inbound.addAll(inboundChunks);
    }
  }

  final Queue<Uint8List> _inbound = Queue<Uint8List>();
  final Completer<Uint8List?>? blockReadOnCompleter;
  final Completer<void>? blockWriteOnCompleter;

  /// Mirrors `iroh_flutter 1.7.0`'s `Arc<tokio::sync::Mutex<noq::RecvStream>>`
  /// and `Arc<tokio::sync::Mutex<noq::SendStream>>`: calling `stop()` while
  /// `read()` holds the mutex (or `reset()` while `writeAll()` holds the mutex)
  /// blocks until the mutex is released.
  final bool simulateRustMutexOnStopAndReset;

  final List<List<int>> written = <List<int>>[];
  final Completer<void> readEntered = Completer<void>();
  final Completer<void> writeEntered = Completer<void>();
  final Completer<void> stopCompleted = Completer<void>();
  final Completer<void> resetCompleted = Completer<void>();

  bool _readMutexHeld = false;
  bool _writeMutexHeld = false;
  Completer<void>? _readMutexReleased;
  Completer<void>? _writeMutexReleased;

  int finishCalls = 0;
  int resetCalls = 0;
  int stopCalls = 0;
  bool stopAttemptedWhileReadMutexHeld = false;
  bool resetAttemptedWhileWriteMutexHeld = false;

  @override
  Future<Uint8List?> read(int maxLen) async {
    _readMutexHeld = true;
    _readMutexReleased = Completer<void>();
    if (!readEntered.isCompleted) {
      readEntered.complete();
    }
    try {
      if (_inbound.isNotEmpty) {
        return _inbound.removeFirst();
      }
      if (blockReadOnCompleter != null) {
        return await blockReadOnCompleter!.future;
      }
      return null;
    } finally {
      _readMutexHeld = false;
      if (_readMutexReleased != null && !_readMutexReleased!.isCompleted) {
        _readMutexReleased!.complete();
      }
    }
  }

  @override
  Future<void> writeAll(List<int> data) async {
    _writeMutexHeld = true;
    _writeMutexReleased = Completer<void>();
    if (!writeEntered.isCompleted) {
      writeEntered.complete();
    }
    try {
      if (blockWriteOnCompleter != null) {
        await blockWriteOnCompleter!.future;
      }
      written.add(List<int>.from(data));
    } finally {
      _writeMutexHeld = false;
      if (_writeMutexReleased != null && !_writeMutexReleased!.isCompleted) {
        _writeMutexReleased!.complete();
      }
    }
  }

  @override
  Future<void> finish() async {
    finishCalls += 1;
  }

  @override
  Future<void> reset(int errorCode) async {
    resetCalls += 1;
    if (_writeMutexHeld) {
      resetAttemptedWhileWriteMutexHeld = true;
      if (simulateRustMutexOnStopAndReset) {
        await _writeMutexReleased?.future;
      }
    }
    if (!resetCompleted.isCompleted) {
      resetCompleted.complete();
    }
  }

  @override
  Future<void> stop(int errorCode) async {
    stopCalls += 1;
    if (_readMutexHeld) {
      stopAttemptedWhileReadMutexHeld = true;
      if (simulateRustMutexOnStopAndReset) {
        await _readMutexReleased?.future;
      }
    }
    if (!stopCompleted.isCompleted) {
      stopCompleted.complete();
    }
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

final class _FakeNativeIncoming implements IrohFlutterNativeIncoming {
  _FakeNativeIncoming({required this.onAccept});

  final Future<IrohFlutterNativeConnection> Function() onAccept;
  int acceptCalls = 0;
  int refuseCalls = 0;
  final Completer<void> refused = Completer<void>();

  @override
  Future<IrohFlutterNativeConnection> accept() {
    acceptCalls += 1;
    return onAccept();
  }

  @override
  void refuse() {
    refuseCalls += 1;
    if (!refused.isCompleted) {
      refused.complete();
    }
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
  final Queue<Future<IrohFlutterNativeIncoming?>> _pendingAcceptSteps =
      Queue<Future<IrohFlutterNativeIncoming?>>();
  final Queue<Completer<IrohFlutterNativeIncoming?>> _acceptWaiters =
      Queue<Completer<IrohFlutterNativeIncoming?>>();

  _FakeNativeConnection Function(_RecordedConnectCall call)? onConnect;

  @override
  bool get isClosed => _closed;

  void enqueueIncomingConnection(_FakeNativeConnection conn) {
    enqueueIncoming(_FakeNativeIncoming(onAccept: () async => conn));
  }

  void enqueueIncoming(_FakeNativeIncoming incoming) {
    if (_acceptWaiters.isNotEmpty) {
      final waiter = _acceptWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(incoming);
      }
      return;
    }
    _pendingAcceptSteps.addLast(Future<IrohFlutterNativeIncoming?>.value(incoming));
  }

  void enqueueAcceptIncomingError(Object error) {
    if (_acceptWaiters.isNotEmpty) {
      final waiter = _acceptWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.completeError(error);
      }
      return;
    }
    _pendingAcceptSteps.addLast(
      Future<IrohFlutterNativeIncoming?>.error(error),
    );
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
  Future<IrohFlutterNativeIncoming?> acceptIncoming() {
    if (_pendingAcceptSteps.isNotEmpty) {
      return _pendingAcceptSteps.removeFirst();
    }
    if (_closed) {
      return Future<IrohFlutterNativeIncoming?>.value(null);
    }
    final completer = Completer<IrohFlutterNativeIncoming?>();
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

  group('IrohInitCoalescer (P1 process-global init race protection)', () {
    test('coalesces concurrent init callers and retries cleanly after failure', () async {
      final coalescer = IrohInitCoalescer();
      var initialised = false;
      var invocations = 0;

      // 1. Concurrent callers while failing share a single attempt; failure clears state.
      final firstGate = Completer<void>();
      final f1 = coalescer.run(
        isInitialised: () => initialised,
        init: () async {
          invocations += 1;
          await firstGate.future;
          throw StateError('load failed');
        },
      );
      final f2 = coalescer.run(
        isInitialised: () => initialised,
        init: () async {
          invocations += 1;
        },
      );
      expect(invocations, equals(1));
      firstGate.complete();
      await expectLater(f1, throwsStateError);
      await expectLater(f2, throwsStateError);

      // 2. Retry after failure coalesces concurrent callers and succeeds.
      final secondGate = Completer<void>();
      final r1 = coalescer.run(
        isInitialised: () => initialised,
        init: () async {
          invocations += 1;
          await secondGate.future;
          initialised = true;
        },
      );
      final r2 = coalescer.run(
        isInitialised: () => initialised,
        init: () async {
          invocations += 1;
        },
      );
      expect(invocations, equals(2));
      secondGate.complete();
      await Future.wait(<Future<void>>[r1, r2]);
      expect(initialised, isTrue);

      // 3. Subsequent calls short-circuit immediately once initialised.
      await coalescer.run(
        isInitialised: () => initialised,
        init: () async {
          invocations += 1;
        },
      );
      expect(invocations, equals(2));
    });
  });

  group('IrohFlutterTransportBackend adapter lifecycle & Spear x Shield hardening', () {
    test('lazy-initializes FFI only on valid bind and retries after init error', () async {
      final driver = _FakeDriver();
      final backend = IrohFlutterTransportBackend(
        libraryPath: '/synthetic/libirohdart_ffi.so',
        driver: driver,
      );

      expect(driver.initCalls, equals(0));

      await expectLater(
        () => backend.bind(const IrohEndpointConfig()),
        throwsArgumentError,
      );
      expect(driver.initCalls, equals(0));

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

    test('P0-1 regression: close() and IrohStreamReader.cancel() never deadlock while native read/write hold Rust mutexes', () async {
      final driver = _FakeDriver();
      final backend = IrohFlutterTransportBackend(driver: driver);
      final ep = await backend.bind(
        const IrohEndpointConfig(customRelayUrl: 'https://relay.example.com/'),
      );
      final nativeEp = driver.createdEndpoints.single;

      final readBlocker = Completer<Uint8List?>();
      final writeBlocker = Completer<void>();
      final mutexStream = _FakeNativeBiStream(
        blockReadOnCompleter: readBlocker,
        blockWriteOnCompleter: writeBlocker,
        simulateRustMutexOnStopAndReset: true,
      );
      final nativeConn = _FakeNativeConnection(
        remoteEndpointIdHex: _kValidPeerBeta,
      )..enqueueIncomingBi(mutexStream);
      nativeEp.onConnect = (_) => nativeConn;

      final conn = await ep.dial(remoteEndpointId: _kValidPeerBeta);
      final biStream = (await conn.acceptBiStream())!;

      // Start a blocked reader (holding RecvStream Rust mutex) AND a blocked
      // writer (holding SendStream Rust mutex).
      final reader = IrohStreamReader(biStream.readChunks());
      final readFuture = reader.readLengthPrefixedFrame(maxFrameBytes: 4096);
      final writeFuture = biStream.writeBytes(utf8.encode('blocked-write'));

      await mutexStream.readEntered.future.timeout(const Duration(seconds: 2));
      await mutexStream.writeEntered.future.timeout(const Duration(seconds: 2));

      // Both stream.close() and reader.cancel() MUST complete immediately
      // without deadlocking on the held Rust mutexes!
      await biStream.close('revoked').timeout(const Duration(seconds: 2));
      await reader.cancel().timeout(const Duration(seconds: 2));

      // Neither stop() nor reset() was invoked while its Rust mutex was held.
      expect(mutexStream.stopCalls, equals(0));
      expect(mutexStream.resetCalls, equals(0));
      expect(mutexStream.stopAttemptedWhileReadMutexHeld, isFalse);
      expect(mutexStream.resetAttemptedWhileWriteMutexHeld, isFalse);

      // Reader returns clean EOF after controller close.
      expect(await readFuture.timeout(const Duration(seconds: 2)), isNull);

      // Once underlying QUIC teardown wakes the blocked native read & write,
      // deferred stop(0) and reset(0) fire cleanly without ever contending.
      readBlocker.complete(null);
      writeBlocker.complete();
      await writeFuture.timeout(const Duration(seconds: 2));
      await mutexStream.stopCompleted.future.timeout(const Duration(seconds: 2));
      await mutexStream.resetCompleted.future.timeout(const Duration(seconds: 2));
      expect(mutexStream.stopAttemptedWhileReadMutexHeld, isFalse);
      expect(mutexStream.resetAttemptedWhileWriteMutexHeld, isFalse);

      await ep.close();
    });

    test('P0-2 regression: failed/stalled inbound handshakes never kill or HOL-block accept loop, and overflow is refused', () async {
      final driver = _FakeDriver();
      final backend = IrohFlutterTransportBackend(
        driver: driver,
        maxConcurrentHandshakes: 2,
      );
      final ep = await backend.bind(
        const IrohEndpointConfig(customRelayUrl: 'https://relay.example.com/'),
      );
      final nativeEp = driver.createdEndpoints.single;

      final accepted = <IrohConnectionHandle>[];
      final errors = <Object>[];
      final firstAccepted = Completer<IrohConnectionHandle>();
      final secondAccepted = Completer<IrohConnectionHandle>();
      final firstError = Completer<Object>();

      final sub = ep.incomingConnections.listen(
        (conn) {
          accepted.add(conn);
          if (!firstAccepted.isCompleted) {
            firstAccepted.complete(conn);
          } else if (!secondAccepted.isCompleted) {
            secondAccepted.complete(conn);
          }
        },
        onError: (Object err) {
          errors.add(err);
          if (!firstError.isCompleted) {
            firstError.complete(err);
          }
        },
      );

      // 1. Transient acceptIncoming() error + failed handshake must NOT kill loop.
      nativeEp.enqueueAcceptIncomingError(StateError('transient probe error'));
      nativeEp.enqueueIncoming(
        _FakeNativeIncoming(
          onAccept: () async => throw StateError('wrong ALPN / TLS fail'),
        ),
      );
      await firstError.future.timeout(const Duration(seconds: 2));

      // 2. Stalled handshake (#1) MUST NOT HOL-block a fast valid handshake (#2).
      final stalledGate1 = Completer<IrohFlutterNativeConnection>();
      final stalledGate2 = Completer<IrohFlutterNativeConnection>();
      nativeEp.enqueueIncoming(
        _FakeNativeIncoming(onAccept: () => stalledGate1.future),
      );
      nativeEp.enqueueIncomingConnection(
        _FakeNativeConnection(remoteEndpointIdHex: _kValidPeerBeta),
      );

      final fastConn = await firstAccepted.future.timeout(
        const Duration(seconds: 2),
      );
      expect(fastConn.remoteEndpointId, equals(_kValidPeerBeta));

      // 3. Occupy both handshake slots (maxConcurrentHandshakes == 2); 3rd
      //    inbound handshake MUST be refused immediately without exhausting tasks.
      nativeEp.enqueueIncoming(
        _FakeNativeIncoming(onAccept: () => stalledGate2.future),
      );
      final overflowIncoming = _FakeNativeIncoming(
        onAccept: () async =>
            _FakeNativeConnection(remoteEndpointIdHex: _kValidPeerGamma),
      );
      nativeEp.enqueueIncoming(overflowIncoming);

      await overflowIncoming.refused.future.timeout(const Duration(seconds: 2));
      expect(overflowIncoming.refuseCalls, equals(1));
      expect(overflowIncoming.acceptCalls, equals(0));

      // Complete stalled handshake #1 and verify delivery.
      stalledGate1.complete(
        _FakeNativeConnection(remoteEndpointIdHex: _kValidPeerGamma),
      );
      stalledGate2.completeError(StateError('stalled timeout'));

      final recoveredConn = await secondAccepted.future.timeout(
        const Duration(seconds: 2),
      );
      expect(recoveredConn.remoteEndpointId, equals(_kValidPeerGamma));
      expect(errors.length, greaterThanOrEqualTo(2));

      await ep.close();
      await sub.cancel();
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
      final directPathSeen = Completer<List<IrohPathSnapshot>>();
      final subA = conn.pathsStream.listen((paths) {
        if (paths.any((p) => p.isDirect) && !directPathSeen.isCompleted) {
          directPathSeen.complete(paths);
        }
      });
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
      final directPaths = await directPathSeen.future.timeout(
        const Duration(seconds: 2),
      );
      expect(directPaths.single.isDirect, isTrue);
      expect(directPaths.single.remoteAddr, equals('198.51.100.7:4433'));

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
      await inboundStream.stopCompleted.future.timeout(
        const Duration(seconds: 2),
      );
      expect(inboundStream.stopCalls, equals(1));
      expect(inboundStream.resetCalls, equals(0)); // already finished

      // Incoming connection accept loop & endpoint close cleanup.
      final incomingDelivered = Completer<IrohConnectionHandle>();
      final incomingSub = ep.incomingConnections.listen((c) {
        if (!incomingDelivered.isCompleted) incomingDelivered.complete(c);
      });
      final inboundNative = _FakeNativeConnection(
        remoteEndpointIdHex: _kValidPeerBeta,
      );
      nativeEp.enqueueIncomingConnection(inboundNative);
      final delivered = await incomingDelivered.future.timeout(
        const Duration(seconds: 2),
      );
      expect(delivered.remoteEndpointId, equals(_kValidPeerBeta));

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
