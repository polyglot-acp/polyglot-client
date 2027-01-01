import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:iroh_flutter/iroh_flutter.dart' as iroh;
import 'package:meta/meta.dart';
import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart';

import 'iroh_flutter_config_helpers.dart';

/// Maximum concurrent inbound QUIC handshakes accepted in parallel per bound
/// iroh endpoint, preventing head-of-line stalling while bounding memory and
/// tokio task growth (aligned with `DirectLanServer.maxConcurrentConnections`).
const int kMaxConcurrentIrohHandshakes = 32;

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

/// Thin native incoming handshake handle around `iroh_flutter`'s `Incoming`
/// (`Endpoint.acceptIncoming`) so each handshake completes concurrently without
/// head-of-line blocking other peers.
@visibleForTesting
abstract interface class IrohFlutterNativeIncoming {
  Future<IrohFlutterNativeConnection> accept();
  void refuse();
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
  Future<IrohFlutterNativeIncoming?> acceptIncoming();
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

/// Process-wide single-flight initializer coalescing concurrent `Iroh.init()`
/// calls across multiple [IrohFlutterTransportBackend] instances (`PLG-43`).
///
/// Clears its in-flight future in `whenComplete` so a failed initialization
/// remains retryable while never racing `RustLib.init(...)`.
@visibleForTesting
final class IrohInitCoalescer {
  Future<void>? _inflight;

  Future<void> run({
    required bool Function() isInitialised,
    required Future<void> Function() init,
  }) {
    if (isInitialised()) {
      return Future<void>.value();
    }
    final active = _inflight;
    if (active != null) {
      return active;
    }
    final future = Future<void>.sync(init);
    _inflight = future;
    return future.whenComplete(() {
      if (identical(_inflight, future)) {
        _inflight = null;
      }
    });
  }
}

/// Production [IrohTransportBackend] backed by `iroh_flutter` `^1.7.0` (`PLG-43`).
///
/// Lifecycle & security guarantees:
/// 1. **Lazy, process-global single-flight FFI init:** `Iroh.init()` is NOT
///    called at construction time; it runs single-flight across all instances on
///    the first [bind] call after config validation passes.
/// 2. **Fail-closed self-hosted relay:** Enforces
///    `IrohEndpointConfig.validate(requireRelayWhenPublicDisabled: true)`. When
///    `allowDefaultPublicRelays == false`, configures `RelayMode.custom(...)`
///    AND strips n0's default DNS/pkarr discovery via
///    `Endpoint.bindWithAddressLookup(resolve: (_) => null)`.
/// 3. **Zeroized seed handoff:** Reuses the 32-byte Ed25519 seed from
///    `IrohEndpointConfig.secretKeySeedHex` into `SecretKey.fromBytes(...)` and
///    wipes the decoded `Uint8List` seed buffer in a `try/finally` block.
/// 4. **Deadlock-free stream & accept teardown:** Uses `StreamController`-backed
///    reads and tracks in-flight FFI mutex ops so `close()` / cancellation never
///    deadlocks on `iroh_flutter`'s `Arc<tokio::sync::Mutex<..>>`, while
///    completing inbound handshakes concurrently via `acceptIncoming()`.
final class IrohFlutterTransportBackend implements IrohTransportBackend {
  IrohFlutterTransportBackend({
    this.libraryPath,
    @visibleForTesting IrohFlutterDriver? driver,
    this.maxConcurrentHandshakes = kMaxConcurrentIrohHandshakes,
    DateTime Function()? clock,
  }) : assert(maxConcurrentHandshakes > 0),
       _driver = driver ?? const _RealIrohFlutterDriver(),
       _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Optional explicit path to `irohdart_ffi` shared library (defaults to
  /// `iroh_flutter`'s bundled plugin lookup).
  final String? libraryPath;

  /// Upper bound on concurrent in-flight inbound QUIC handshakes per endpoint.
  final int maxConcurrentHandshakes;

  final IrohFlutterDriver _driver;
  final DateTime Function() _clock;

  final IrohInitCoalescer _instanceInitCoalescer = IrohInitCoalescer();
  bool _initialized = false;

  Future<void> _ensureInitialized() => _instanceInitCoalescer.run(
    isInitialised: () => _initialized,
    init: () async {
      await _driver.ensureInitialized(libraryPath: libraryPath);
      _initialized = true;
    },
  );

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
      maxConcurrentHandshakes: maxConcurrentHandshakes,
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
    required this._maxConcurrentHandshakes,
    required this._clock,
  }) {
    _incomingController = StreamController<IrohConnectionHandle>.broadcast(
      onListen: _ensureAcceptLoopStarted,
    );
  }

  final IrohFlutterNativeEndpoint _native;
  final IrohRelayModePlan _plan;
  final bool _allowDefaultPublicRelays;
  final int _maxConcurrentHandshakes;
  final DateTime Function() _clock;

  late final StreamController<IrohConnectionHandle> _incomingController;
  final Set<_IrohFlutterConnectionHandle> _activeConnections =
      <_IrohFlutterConnectionHandle>{};
  int _inFlightHandshakes = 0;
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
        final IrohFlutterNativeIncoming? incoming;
        try {
          incoming = await _native.acceptIncoming();
        } catch (err, stackTrace) {
          if (_closed || _native.isClosed) break;
          if (!_incomingController.isClosed) {
            _incomingController.addError(
              IrohTransportException(
                'iroh acceptIncoming failed: $err',
                code: 'accept_failed',
              ),
              stackTrace,
            );
          }
          continue;
        }
        if (incoming == null) break;
        if (_closed || !_incomingController.hasListener) {
          _safeRefuseIncoming(incoming);
          continue;
        }
        if (_inFlightHandshakes >= _maxConcurrentHandshakes) {
          _safeRefuseIncoming(incoming);
          continue;
        }
        _inFlightHandshakes += 1;
        unawaited(_completeIncomingHandshake(incoming));
      }
    } finally {
      _acceptLoopRunning = false;
      if (_closed && !_incomingController.isClosed) {
        await _incomingController.close();
      }
    }
  }

  Future<void> _completeIncomingHandshake(
    IrohFlutterNativeIncoming incoming,
  ) async {
    try {
      final nativeConn = await incoming.accept();
      final wrapped = _wrapConnection(nativeConn);
      if (_closed || !_incomingController.hasListener) {
        await wrapped.close(
          reason: _closed ? 'endpoint_closed' : 'no_listener',
        );
        return;
      }
      if (!_incomingController.isClosed) {
        _incomingController.add(wrapped);
      } else {
        await wrapped.close(reason: 'endpoint_closed');
      }
    } catch (err, stackTrace) {
      if (!_closed && !_incomingController.isClosed) {
        _incomingController.addError(
          IrohTransportException(
            'iroh inbound handshake failed: $err',
            code: 'accept_failed',
          ),
          stackTrace,
        );
      }
    } finally {
      _inFlightHandshakes -= 1;
    }
  }

  static void _safeRefuseIncoming(IrohFlutterNativeIncoming incoming) {
    try {
      incoming.refuse();
    } catch (_) {
      // Ignore already-decided or closed incoming handles.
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

/// Deadlock-free [IrohBiStream] wrapper over `iroh_flutter 1.7`'s
/// `(SendStream, RecvStream)`.
///
/// Upstream `iroh_flutter 1.7` guards `RecvStream::read`/`stop` and
/// `SendStream::write_all`/`finish`/`reset` with `Arc<tokio::sync::Mutex<..>>`.
/// Therefore this wrapper:
/// 1. Uses a [StreamController] (never an `async*` generator) so Dart
///    `StreamSubscription.cancel()` / `StreamIterator.cancel()` returns
///    immediately without waiting for an in-flight native `read()`.
/// 2. Tracks `_readInFlight` and `_writeInFlight`, deferring `stop(0)` /
///    `reset(0)` whenever the respective Rust mutex is currently held so
///    [close] never deadlocks on teardown, peer revocation, or read timeout.
final class _IrohFlutterBiStream implements IrohBiStream {
  _IrohFlutterBiStream(this._native);

  final IrohFlutterNativeBiStream _native;

  StreamController<Uint8List>? _readController;
  Completer<void>? _resumeCompleter;
  bool _readLoopStarted = false;
  bool _readInFlight = false;
  bool _readEof = false;
  bool _readCancelled = false;
  bool _writeInFlight = false;
  bool _pendingStop = false;
  bool _pendingReset = false;
  bool _stopIssued = false;
  bool _resetIssued = false;
  bool _finished = false;
  bool _closed = false;

  @override
  Stream<Uint8List> readChunks() {
    final existing = _readController;
    if (existing != null) return existing.stream;

    late final StreamController<Uint8List> controller;
    controller = StreamController<Uint8List>(
      onListen: () {
        if (_closed) {
          if (!controller.isClosed) {
            unawaited(controller.close());
          }
          return;
        }
        if (!_readLoopStarted) {
          _readLoopStarted = true;
          unawaited(_pumpReads(controller));
        }
      },
      onResume: _wakePausedReader,
      onCancel: () {
        // Complete immediately without awaiting any in-flight native read(),
        // while keeping the outbound send half open for half-closed QUIC
        // request/response streams.
        _readCancelled = true;
        _wakePausedReader();
        if (!_readEof) {
          _requestStopSafe();
        }
      },
    );
    _readController = controller;
    if (_closed && !controller.isClosed) {
      unawaited(controller.close());
    }
    return controller.stream;
  }

  void _wakePausedReader() {
    final waiter = _resumeCompleter;
    _resumeCompleter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
  }

  Future<void> _pumpReads(StreamController<Uint8List> controller) async {
    try {
      while (!_closed && !_readCancelled && !controller.isClosed) {
        while (controller.isPaused &&
            !_closed &&
            !_readCancelled &&
            !controller.isClosed) {
          final waiter = _resumeCompleter ??= Completer<void>();
          await waiter.future;
        }
        if (_closed || _readCancelled || controller.isClosed) break;

        _readInFlight = true;
        final Uint8List? chunk;
        try {
          chunk = await _native.read(kIrohFlutterReadChunkBytes);
        } finally {
          _readInFlight = false;
        }

        if (_pendingStop) {
          _pendingStop = false;
          _fireStopNow();
        }
        if (_closed || _readCancelled || controller.isClosed) break;
        if (chunk == null) {
          _readEof = true;
          break;
        }
        if (chunk.isNotEmpty) {
          controller.add(chunk);
        }
      }
    } catch (err, stackTrace) {
      if (_pendingStop) {
        _pendingStop = false;
        _fireStopNow();
      }
      if (!_closed && !_readCancelled && !controller.isClosed) {
        controller.addError(
          IrohTransportException(
            'iroh stream read failed: $err',
            code: 'stream_read_failed',
          ),
          stackTrace,
        );
      }
    } finally {
      if (_pendingStop) {
        _pendingStop = false;
        _fireStopNow();
      }
      if (!controller.isClosed) {
        unawaited(controller.close());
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
    _writeInFlight = true;
    try {
      await _native.writeAll(bytes);
    } catch (err) {
      throw IrohTransportException(
        'iroh stream write failed: $err',
        code: 'stream_write_failed',
      );
    } finally {
      _writeInFlight = false;
      if (_pendingReset) {
        _pendingReset = false;
        _fireResetNow();
      }
    }
  }

  @override
  Future<void> finish() async {
    if (_finished || _closed) return;
    _finished = true;
    _writeInFlight = true;
    try {
      await _native.finish();
    } catch (err) {
      throw IrohTransportException(
        'iroh stream finish failed: $err',
        code: 'stream_finish_failed',
      );
    } finally {
      _writeInFlight = false;
      if (_pendingReset) {
        _pendingReset = false;
        _fireResetNow();
      }
    }
  }

  @override
  Future<void> close([String? reason]) async {
    if (_closed) return;
    _closed = true;
    _readCancelled = true;
    _wakePausedReader();

    final controller = _readController;
    if (controller != null && !controller.isClosed) {
      unawaited(controller.close());
    }

    _requestStopSafe();
    if (!_finished) {
      _finished = true;
      _requestResetSafe();
    }
  }

  void _requestStopSafe() {
    if (_stopIssued) return;
    if (_readInFlight) {
      _pendingStop = true;
      return;
    }
    _fireStopNow();
  }

  void _fireStopNow() {
    if (_stopIssued) return;
    _stopIssued = true;
    unawaited(
      Future<void>.sync(
        () => _native.stop(0),
      ).catchError((Object _, StackTrace _) {}),
    );
  }

  void _requestResetSafe() {
    if (_resetIssued) return;
    if (_writeInFlight) {
      _pendingReset = true;
      return;
    }
    _fireResetNow();
  }

  void _fireResetNow() {
    if (_resetIssued) return;
    _resetIssued = true;
    unawaited(
      Future<void>.sync(
        () => _native.reset(0),
      ).catchError((Object _, StackTrace _) {}),
    );
  }
}

// =============================================================================
// Production `iroh_flutter` 1.7.0 FFI Driver
// =============================================================================

final class _RealIrohFlutterDriver implements IrohFlutterDriver {
  const _RealIrohFlutterDriver();

  static final IrohInitCoalescer _sharedInitCoalescer = IrohInitCoalescer();

  @override
  Future<void> ensureInitialized({String? libraryPath}) =>
      _sharedInitCoalescer.run(
        isInitialised: () => iroh.Iroh.isInitialised,
        init: () => iroh.Iroh.init(libraryPath: libraryPath),
      );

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

final class _RealIrohFlutterIncoming implements IrohFlutterNativeIncoming {
  _RealIrohFlutterIncoming(this._inner);

  final iroh.Incoming _inner;

  @override
  Future<IrohFlutterNativeConnection> accept() async {
    final conn = await _inner.accept();
    return _RealIrohFlutterConnection(conn);
  }

  @override
  void refuse() => _inner.refuse();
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
  Future<IrohFlutterNativeIncoming?> acceptIncoming() async {
    final incoming = await _inner.acceptIncoming();
    if (incoming == null) return null;
    return _RealIrohFlutterIncoming(incoming);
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
