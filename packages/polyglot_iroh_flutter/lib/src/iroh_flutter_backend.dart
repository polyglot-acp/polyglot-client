import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:iroh_flutter/iroh_flutter.dart' as iroh;
import 'package:meta/meta.dart';
import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart';

import 'iroh_flutter_config_helpers.dart';

/// Raw native path sample bridged from `iroh_flutter`'s `PathInfo` (`PLG-43`).
@immutable
final class IrohNativePathSample {
  const IrohNativePathSample({
    required this.isIp,
    required this.isRelay,
    required this.remoteAddr,
    required this.rtt,
  });

  final bool isIp;
  final bool isRelay;
  final String remoteAddr;
  final Duration rtt;
}

/// Thin native bi-stream bridge interface separating `iroh_flutter` FFI handles
/// from adapter lifecycle logic so unit tests never load native libraries.
@visibleForTesting
abstract interface class IrohFlutterNativeBiStream {
  Future<Uint8List?> read(int maxLen);
  Future<void> writeAll(List<int> data);
  Future<void> finish();
  Future<void> reset(int errorCode);
  Future<void> stop(int errorCode);
}

/// Thin native connection bridge interface around `iroh_flutter`'s `Connection`.
@visibleForTesting
abstract interface class IrohFlutterNativeConnection {
  String get remoteEndpointIdHex;
  List<IrohNativePathSample> get paths;
  Stream<List<IrohNativePathSample>> pathsStream();
  Future<IrohFlutterNativeBiStream> openBi();
  Future<IrohFlutterNativeBiStream?> acceptBi();
  Future<String> closed();
  void close({int errorCode = 0, List<int> reason = const <int>[]});
}

/// Thin native endpoint bridge interface around `iroh_flutter`'s `Endpoint`.
@visibleForTesting
abstract interface class IrohFlutterNativeEndpoint {
  String get localEndpointIdHex;
  bool get isClosed;
  Future<IrohFlutterNativeConnection> connect({
    required String remoteEndpointIdHex,
    required List<int> alpnBytes,
    required List<String> relayUrls,
    required List<String> ipAddrs,
  });
  Future<IrohFlutterNativeConnection?> accept();
  Future<void> close();
}

/// Injectable driver encapsulating `iroh_flutter` FFI initialization and
/// endpoint binding so pure unit tests can verify lazy init, seed zeroization,
/// fail-closed relay configuration, and stream cleanup without native binaries.
@visibleForTesting
abstract interface class IrohFlutterDriver {
  Future<void> ensureInitialized({String? libraryPath});

  /// Binds a native endpoint using [plan] and optional 32-byte [secretKeySeed].
  ///
  /// The caller owns [secretKeySeed] and zeroizes it in `finally` as soon as
  /// [bindEndpoint] finishes consuming it; implementations must copy any needed
  /// bytes synchronously before yielding or returning.
  Future<IrohFlutterNativeEndpoint> bindEndpoint({
    required IrohRelayModePlan plan,
    Uint8List? secretKeySeed,
  });
}

/// Production [IrohTransportBackend] backed by `iroh_flutter` `^1.7.0` (`PLG-43`).
///
/// Lifecycle & security guarantees:
/// 1. **Lazy FFI init:** `Iroh.init()` is NOT called at construction time; it
///    runs single-flight on the first [bind] call after config validation passes.
/// 2. **Fail-closed self-hosted relay:** Enforces
///    `IrohEndpointConfig.validate(requireRelayWhenPublicDisabled: true)`. When
///    `allowDefaultPublicRelays == false`, configures `RelayMode.custom(...)`
///    AND strips n0's default DNS/pkarr discovery via
///    `Endpoint.bindWithAddressLookup(resolve: (_) => null)`.
/// 3. **Zeroized seed handoff:** Reuses the 32-byte Ed25519 seed from
///    `IrohEndpointConfig.secretKeySeedHex` into `SecretKey.fromBytes(...)` and
///    wipes the decoded `Uint8List` seed buffer in a `try/finally` block.
/// 4. **Clean handle & stream teardown:** Tracks active connections and cancels
///    native `pathsStream` tasks and accept loops cleanly on `close()`.
final class IrohFlutterTransportBackend implements IrohTransportBackend {
  IrohFlutterTransportBackend({
    this.libraryPath,
    @visibleForTesting IrohFlutterDriver? driver,
    DateTime Function()? clock,
  }) : _driver = driver ?? const _RealIrohFlutterDriver(),
       _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Optional explicit path to `irohdart_ffi` shared library (defaults to
  /// `iroh_flutter`'s bundled plugin lookup).
  final String? libraryPath;

  final IrohFlutterDriver _driver;
  final DateTime Function() _clock;

  Future<void>? _initFuture;
  bool _initialized = false;

  Future<void> _ensureInitialized() {
    if (_initialized) return Future<void>.value();
    final inflight = _initFuture;
    if (inflight != null) return inflight;

    final future = _driver
        .ensureInitialized(libraryPath: libraryPath)
        .then<void>((_) {
          _initialized = true;
        });
    _initFuture = future;
    return future.whenComplete(() {
      if (identical(_initFuture, future)) {
        _initFuture = null;
      }
    });
  }

  @override
  Future<IrohEndpointHandle> bind(IrohEndpointConfig config) async {
    // Validate fail-closed BEFORE initializing native FFI so bad configs never
    // trigger native library loads or leak to public relays.
    final plan = resolveIrohRelayModePlan(config);
    await _ensureInitialized();

    final IrohFlutterNativeEndpoint nativeEndpoint;
    final seedHex = config.secretKeySeedHex;
    if (seedHex != null) {
      final seedBytes = decodeEd25519SeedHex(seedHex);
      try {
        nativeEndpoint = await _driver.bindEndpoint(
          plan: plan,
          secretKeySeed: seedBytes,
        );
      } finally {
        zeroizeBytes(seedBytes);
      }
    } else {
      nativeEndpoint = await _driver.bindEndpoint(plan: plan);
    }

    final boundEndpointId = nativeEndpoint.localEndpointIdHex
        .trim()
        .toLowerCase();
    if (!isValidEd25519PublicKeyHex(boundEndpointId)) {
      await _safeCloseNativeEndpoint(nativeEndpoint);
      throw const IrohTransportException(
        'Native iroh endpoint reported an invalid or small-order Ed25519 EndpointId.',
        code: 'invalid_local_endpoint_id',
      );
    }

    final expectedEndpointId = config.endpointId?.trim().toLowerCase();
    if (expectedEndpointId != null &&
        expectedEndpointId.isNotEmpty &&
        expectedEndpointId != boundEndpointId) {
      await _safeCloseNativeEndpoint(nativeEndpoint);
      throw const IrohTransportException(
        'Bound native iroh EndpointId does not match configured Ed25519 peer public key.',
        code: 'endpoint_id_mismatch',
      );
    }

    return _IrohFlutterEndpointHandle(
      native: nativeEndpoint,
      localEndpointId: boundEndpointId,
      plan: plan,
      allowDefaultPublicRelays: config.allowDefaultPublicRelays,
      clock: _clock,
    );
  }

  static Future<void> _safeCloseNativeEndpoint(
    IrohFlutterNativeEndpoint endpoint,
  ) async {
    try {
      await endpoint.close();
    } catch (_) {
      // Ignore cleanup errors during bind failure teardown.
    }
  }
}

final class _IrohFlutterEndpointHandle implements IrohEndpointHandle {
  _IrohFlutterEndpointHandle({
    required this._native,
    required this.localEndpointId,
    required this._plan,
    required this._allowDefaultPublicRelays,
    required this._clock,
  }) {
    _incomingController = StreamController<IrohConnectionHandle>.broadcast(
      onListen: _ensureAcceptLoopStarted,
    );
  }

  final IrohFlutterNativeEndpoint _native;
  final IrohRelayModePlan _plan;
  final bool _allowDefaultPublicRelays;
  final DateTime Function() _clock;

  late final StreamController<IrohConnectionHandle> _incomingController;
  final Set<_IrohFlutterConnectionHandle> _activeConnections =
      <_IrohFlutterConnectionHandle>{};
  bool _acceptLoopRunning = false;
  bool _closed = false;

  @override
  final String localEndpointId;

  @override
  Stream<IrohConnectionHandle> get incomingConnections =>
      _incomingController.stream;

  void _ensureAcceptLoopStarted() {
    if (_closed || _acceptLoopRunning) return;
    _acceptLoopRunning = true;
    unawaited(_runAcceptLoop());
  }

  Future<void> _runAcceptLoop() async {
    try {
      while (!_closed && !_native.isClosed) {
        final nativeConn = await _native.accept();
        if (nativeConn == null) break;
        final wrapped = _wrapConnection(nativeConn);
        if (_closed || !_incomingController.hasListener) {
          await wrapped.close(reason: _closed ? 'endpoint_closed' : 'no_listener');
          continue;
        }
        if (!_incomingController.isClosed) {
          _incomingController.add(wrapped);
        } else {
          await wrapped.close(reason: 'endpoint_closed');
        }
      }
    } catch (err, stackTrace) {
      if (!_closed && !_incomingController.isClosed) {
        _incomingController.addError(
          IrohTransportException(
            'iroh accept loop failed: $err',
            code: 'accept_failed',
          ),
          stackTrace,
        );
      }
    } finally {
      _acceptLoopRunning = false;
      if (_closed && !_incomingController.isClosed) {
        await _incomingController.close();
      }
    }
  }

  @override
  Future<IrohConnectionHandle> dial({
    required String remoteEndpointId,
    String alpn = kPolyglotIrohAlpn,
    String? relayUrl,
    List<String> directAddrs = const <String>[],
  }) async {
    if (_closed || _native.isClosed) {
      throw const IrohTransportException(
        'Cannot dial on a closed iroh endpoint.',
        code: 'endpoint_closed',
      );
    }
    final normalizedPeerId = remoteEndpointId.trim().toLowerCase();
    if (!isValidEd25519PublicKeyHex(normalizedPeerId)) {
      throw ArgumentError.value(
        remoteEndpointId,
        'remoteEndpointId',
        'Must be a valid 64 lowercase hex non-small-order Ed25519 EndpointId.',
      );
    }
    final normalizedAlpn = alpn.trim();
    if (normalizedAlpn.isEmpty) {
      throw ArgumentError.value(alpn, 'alpn', 'ALPN must be non-empty.');
    }

    final explicitRelay = relayUrl?.trim();
    final effectiveRelay =
        (explicitRelay != null && explicitRelay.isNotEmpty)
        ? explicitRelay
        : _plan.primaryRelayUrl;
    final relayUrls = <String>[
      if (effectiveRelay != null && effectiveRelay.isNotEmpty) effectiveRelay,
    ];
    final normalizedIpAddrs = normalizeIrohDirectSocketAddrs(directAddrs);

    if (!_allowDefaultPublicRelays &&
        relayUrls.isEmpty &&
        normalizedIpAddrs.isEmpty) {
      throw const IrohTransportException(
        'Cannot dial peer without a relayUrl or direct IP address when public relays are disabled.',
        code: 'missing_peer_route',
      );
    }

    try {
      final nativeConn = await _native.connect(
        remoteEndpointIdHex: normalizedPeerId,
        alpnBytes: utf8.encode(normalizedAlpn),
        relayUrls: relayUrls,
        ipAddrs: normalizedIpAddrs,
      );
      if (_closed) {
        nativeConn.close(reason: utf8.encode('endpoint_closed'));
        throw const IrohTransportException(
          'iroh endpoint closed while dial was completing.',
          code: 'endpoint_closed',
        );
      }
      return _wrapConnection(nativeConn);
    } on IrohTransportException {
      rethrow;
    } catch (err) {
      throw IrohTransportException(
        'iroh dial to $normalizedPeerId failed: $err',
        code: 'dial_failed',
      );
    }
  }

  _IrohFlutterConnectionHandle _wrapConnection(
    IrohFlutterNativeConnection nativeConn,
  ) {
    final handle = _IrohFlutterConnectionHandle(
      native: nativeConn,
      clock: _clock,
      onDisposed: (conn) => _activeConnections.remove(conn),
    );
    _activeConnections.add(handle);
    return handle;
  }

  @override
  Future<void> notifyNetworkChanged() async {
    // iroh 1.7 monitors OS network interface changes internally via netdev/
    // netwatch; `iroh_flutter` 1.7.0 does not expose a manual trigger.
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;

    final snapshot = _activeConnections.toList(growable: false);
    _activeConnections.clear();
    for (final conn in snapshot) {
      await conn.close(reason: 'endpoint_closed');
    }

    try {
      await _native.close();
    } catch (_) {
      // Ignore native close races during teardown.
    }

    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
  }
}

final class _IrohFlutterConnectionHandle implements IrohConnectionHandle {
  _IrohFlutterConnectionHandle({
    required IrohFlutterNativeConnection native,
    required this._clock,
    required this._onDisposed,
  }) : _native = native,
       remoteEndpointId = native.remoteEndpointIdHex.trim().toLowerCase() {
    _pathsController = StreamController<List<IrohPathSnapshot>>.broadcast(
      onListen: _startPathsForwarding,
      onCancel: _stopPathsForwarding,
    );
    unawaited(_watchNativeClosed());
  }

  final IrohFlutterNativeConnection _native;
  final DateTime Function() _clock;
  final void Function(_IrohFlutterConnectionHandle conn) _onDisposed;

  late final StreamController<List<IrohPathSnapshot>> _pathsController;
  StreamSubscription<List<IrohNativePathSample>>? _nativePathsSub;
  bool _closed = false;

  @override
  final String remoteEndpointId;

  @override
  bool get isClosed => _closed;

  @override
  List<IrohPathSnapshot> get paths {
    if (_closed) return const <IrohPathSnapshot>[];
    try {
      return _mapPaths(_native.paths);
    } catch (_) {
      return const <IrohPathSnapshot>[];
    }
  }

  @override
  Stream<List<IrohPathSnapshot>> get pathsStream => _pathsController.stream;

  List<IrohPathSnapshot> _mapPaths(List<IrohNativePathSample> samples) {
    final now = _clock();
    return List<IrohPathSnapshot>.unmodifiable(<IrohPathSnapshot>[
      for (final sample in samples)
        mapIrohPathSnapshot(
          isIp: sample.isIp,
          isRelay: sample.isRelay,
          remoteAddr: sample.remoteAddr,
          rtt: sample.rtt,
          observedAt: now,
        ),
    ]);
  }

  void _startPathsForwarding() {
    if (_closed || _nativePathsSub != null) return;
    try {
      _nativePathsSub = _native.pathsStream().listen(
        (samples) {
          if (_closed || _pathsController.isClosed) return;
          _pathsController.add(_mapPaths(samples));
        },
        onError: (Object err, StackTrace stackTrace) {
          if (!_closed && !_pathsController.isClosed) {
            _pathsController.addError(err, stackTrace);
          }
        },
        onDone: () {
          _nativePathsSub = null;
          if (_closed && !_pathsController.isClosed) {
            unawaited(_pathsController.close());
          }
        },
      );
    } catch (err, stackTrace) {
      if (!_pathsController.isClosed) {
        _pathsController.addError(err, stackTrace);
      }
    }
  }

  void _stopPathsForwarding() {
    final sub = _nativePathsSub;
    _nativePathsSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
  }

  Future<void> _watchNativeClosed() async {
    try {
      await _native.closed();
    } catch (_) {
      // Ignore native close future errors.
    }
    if (_closed) return;
    _closed = true;
    _onDisposed(this);
    _stopPathsForwarding();
    if (!_pathsController.isClosed) {
      await _pathsController.close();
    }
  }

  @override
  Future<IrohBiStream> openBiStream() async {
    if (_closed) {
      throw const IrohTransportException(
        'Cannot open bi-stream on closed iroh connection.',
        code: 'connection_closed',
      );
    }
    try {
      final nativeStream = await _native.openBi();
      return _IrohFlutterBiStream(nativeStream);
    } catch (err) {
      throw IrohTransportException(
        'Failed to open iroh bi-stream: $err',
        code: 'open_bi_failed',
      );
    }
  }

  @override
  Future<IrohBiStream?> acceptBiStream() async {
    if (_closed) return null;
    try {
      final nativeStream = await _native.acceptBi();
      if (nativeStream == null) return null;
      return _IrohFlutterBiStream(nativeStream);
    } catch (_) {
      // iroh_flutter throws IrohConnectionException when the connection closes
      // while acceptBi() is awaiting; IrohConnectionHandle contracts null EOF.
      return null;
    }
  }

  @override
  Future<void> close({int code = 0, String? reason}) async {
    if (_closed) return;
    _closed = true;
    _onDisposed(this);
    _stopPathsForwarding();
    try {
      _native.close(
        errorCode: clampQuicErrorCode(code),
        reason: reason == null || reason.isEmpty
            ? const <int>[]
            : utf8.encode(reason),
      );
    } catch (_) {
      // Ignore close races on already-closed native connections.
    }
    if (!_pathsController.isClosed) {
      await _pathsController.close();
    }
  }
}

final class _IrohFlutterBiStream implements IrohBiStream {
  _IrohFlutterBiStream(this._native);

  final IrohFlutterNativeBiStream _native;
  bool _finished = false;
  bool _closed = false;

  @override
  Stream<Uint8List> readChunks() async* {
    while (!_closed) {
      final Uint8List? chunk;
      try {
        chunk = await _native.read(kIrohFlutterReadChunkBytes);
      } catch (err) {
        if (_closed) return;
        throw IrohTransportException(
          'iroh stream read failed: $err',
          code: 'stream_read_failed',
        );
      }
      if (chunk == null) return;
      if (chunk.isNotEmpty) {
        yield chunk;
      }
    }
  }

  @override
  Future<void> writeBytes(List<int> bytes) async {
    if (_closed || _finished) {
      throw const IrohTransportException(
        'Cannot write to a finished or closed iroh stream.',
        code: 'stream_closed',
      );
    }
    try {
      await _native.writeAll(bytes);
    } catch (err) {
      throw IrohTransportException(
        'iroh stream write failed: $err',
        code: 'stream_write_failed',
      );
    }
  }

  @override
  Future<void> finish() async {
    if (_finished || _closed) return;
    _finished = true;
    try {
      await _native.finish();
    } catch (err) {
      throw IrohTransportException(
        'iroh stream finish failed: $err',
        code: 'stream_finish_failed',
      );
    }
  }

  @override
  Future<void> close([String? reason]) async {
    if (_closed) return;
    _closed = true;
    try {
      await _native.stop(0);
    } catch (_) {
      // Ignore already-closed receive half.
    }
    if (!_finished) {
      _finished = true;
      try {
        await _native.reset(0);
      } catch (_) {
        // Ignore already-finished or reset send half.
      }
    }
  }
}

// =============================================================================
// Production `iroh_flutter` 1.7.0 FFI Driver
// =============================================================================

final class _RealIrohFlutterDriver implements IrohFlutterDriver {
  const _RealIrohFlutterDriver();

  @override
  Future<void> ensureInitialized({String? libraryPath}) =>
      iroh.Iroh.init(libraryPath: libraryPath);

  @override
  Future<IrohFlutterNativeEndpoint> bindEndpoint({
    required IrohRelayModePlan plan,
    Uint8List? secretKeySeed,
  }) async {
    final iroh.SecretKey? secretKey;
    if (secretKeySeed != null) {
      try {
        secretKey = iroh.SecretKey.fromBytes(secretKeySeed);
      } finally {
        zeroizeBytes(secretKeySeed);
      }
    } else {
      secretKey = null;
    }

    final relayMode = plan.useCustomRelayOnly
        ? iroh.RelayMode.custom(iroh.RelayMap.fromUrls(plan.customRelayUrls))
        : iroh.RelayMode.n0Default;
    final alpns = <List<int>>[utf8.encode(plan.alpn)];

    final iroh.Endpoint endpoint;
    if (plan.disablePublicAddressLookup) {
      // Strips presets::N0 DNS/pkarr discovery so zero metadata leaks to n0
      // public infrastructure when allowDefaultPublicRelays == false.
      endpoint = await iroh.Endpoint.bindWithAddressLookup(
        resolve: (_) => null,
        secretKey: secretKey,
        alpns: alpns,
        relayMode: relayMode,
      );
    } else {
      endpoint = await iroh.Endpoint.bind(
        secretKey: secretKey,
        alpns: alpns,
        relayMode: relayMode,
      );
    }
    return _RealIrohFlutterEndpoint(endpoint);
  }
}

final class _RealIrohFlutterEndpoint implements IrohFlutterNativeEndpoint {
  _RealIrohFlutterEndpoint(this._inner);

  final iroh.Endpoint _inner;

  @override
  String get localEndpointIdHex => _inner.id.toHex();

  @override
  bool get isClosed => _inner.isClosed;

  @override
  Future<IrohFlutterNativeConnection> connect({
    required String remoteEndpointIdHex,
    required List<int> alpnBytes,
    required List<String> relayUrls,
    required List<String> ipAddrs,
  }) async {
    final peerKey = iroh.PublicKey.fromHex(remoteEndpointIdHex);
    final addr = iroh.EndpointAddr(
      peerKey,
      relayUrls: relayUrls.map(iroh.RelayUrl.parse).toList(growable: false),
      ipAddrs: ipAddrs,
    );
    final conn = await _inner.connect(addr, alpnBytes);
    return _RealIrohFlutterConnection(conn);
  }

  @override
  Future<IrohFlutterNativeConnection?> accept() async {
    final conn = await _inner.accept();
    if (conn == null) return null;
    return _RealIrohFlutterConnection(conn);
  }

  @override
  Future<void> close() => _inner.close();
}

final class _RealIrohFlutterConnection implements IrohFlutterNativeConnection {
  _RealIrohFlutterConnection(this._inner);

  final iroh.Connection _inner;

  @override
  String get remoteEndpointIdHex => _inner.remoteId.toHex();

  @override
  List<IrohNativePathSample> get paths => _mapNativePaths(_inner.paths);

  @override
  Stream<List<IrohNativePathSample>> pathsStream() =>
      _inner.pathsStream().map(_mapNativePaths);

  @override
  Future<IrohFlutterNativeBiStream> openBi() async {
    final (send, recv) = await _inner.openBi();
    return _RealIrohFlutterBiStream(send, recv);
  }

  @override
  Future<IrohFlutterNativeBiStream?> acceptBi() async {
    final (send, recv) = await _inner.acceptBi();
    return _RealIrohFlutterBiStream(send, recv);
  }

  @override
  Future<String> closed() => _inner.closed();

  @override
  void close({int errorCode = 0, List<int> reason = const <int>[]}) =>
      _inner.close(errorCode: errorCode, reason: reason);

  static List<IrohNativePathSample> _mapNativePaths(List<iroh.PathInfo> list) =>
      List<IrohNativePathSample>.unmodifiable(<IrohNativePathSample>[
        for (final p in list)
          IrohNativePathSample(
            isIp: p.isIp,
            isRelay: p.isRelay,
            remoteAddr: p.remoteAddr,
            rtt: p.rtt,
          ),
      ]);
}

final class _RealIrohFlutterBiStream implements IrohFlutterNativeBiStream {
  _RealIrohFlutterBiStream(this._send, this._recv);

  final iroh.SendStream _send;
  final iroh.RecvStream _recv;

  @override
  Future<Uint8List?> read(int maxLen) => _recv.read(maxLen);

  @override
  Future<void> writeAll(List<int> data) => _send.writeAll(data);

  @override
  Future<void> finish() => _send.finish();

  @override
  Future<void> reset(int errorCode) => _send.reset(errorCode);

  @override
  Future<void> stop(int errorCode) => _recv.stop(errorCode);
}
