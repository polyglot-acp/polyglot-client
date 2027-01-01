import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart';

/// Standard RFC 8032 Section 7.1 Test Vector 1 public key (valid on-curve,
/// non-small-order 64 lowercase hex Ed25519 key).
const String kTestPeerKeyAlpha =
    'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a';

/// Standard RFC 8032 Section 7.1 Test Vector 2 public key.
const String kTestPeerKeyBeta =
    '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c';

/// Standard RFC 8032 Section 7.1 Test Vector 3 public key.
const String kTestPeerKeyGamma =
    'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025';

/// Small-order Ed25519 torsion point (order 1, y = 1).
const String kSmallOrderKeyOrder1 =
    '0100000000000000000000000000000000000000000000000000000000000000';

/// Small-order Ed25519 torsion point (order 2, y = p - 1).
const String kSmallOrderKeyOrder2 =
    'ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f';

/// Small-order Ed25519 torsion point (order 4, y = 0).
const String kSmallOrderKeyOrder4 =
    '0000000000000000000000000000000000000000000000000000000000000000';

/// Small-order Ed25519 torsion point (order 8a).
const String kSmallOrderKeyOrder8a =
    '26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05';

/// Small-order Ed25519 torsion point (order 8b, with sign bit set).
const String kSmallOrderKeyOrder8bSigned =
    'c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac03fa';

/// Recorded `dial(...)` invocation captured by [FakeIrohEndpoint].
final class FakeIrohDialCall {
  const FakeIrohDialCall({
    required this.remoteEndpointId,
    required this.alpn,
    required this.relayUrl,
    required this.directAddrs,
  });

  final String remoteEndpointId;
  final String alpn;
  final String? relayUrl;
  final List<String> directAddrs;
}

/// Pure-memory bidirectional QUIC stream endpoint paired with a remote half.
final class FakeIrohBiStream implements IrohBiStream {
  FakeIrohBiStream._(this._inbound, this._outbound);

  /// Creates a connected pair of in-memory bidirectional QUIC streams.
  static ({FakeIrohBiStream client, FakeIrohBiStream server}) createPair() {
    final c2s = StreamController<Uint8List>(
      onCancel: () => Future<void>.value(),
    );
    final s2c = StreamController<Uint8List>(
      onCancel: () => Future<void>.value(),
    );
    return (
      client: FakeIrohBiStream._(s2c, c2s),
      server: FakeIrohBiStream._(c2s, s2c),
    );
  }

  final StreamController<Uint8List> _inbound;
  final StreamController<Uint8List> _outbound;
  bool _finishedOutbound = false;
  bool _closed = false;

  bool get isClosed => _closed;

  @override
  Stream<Uint8List> readChunks() => _inbound.stream;

  @override
  Future<void> writeBytes(List<int> bytes) async {
    if (_closed || _finishedOutbound || _outbound.isClosed) {
      throw StateError('FakeIrohBiStream outbound half is closed.');
    }
    _outbound.add(Uint8List.fromList(bytes));
  }

  @override
  Future<void> finish() async {
    if (_finishedOutbound) return;
    _finishedOutbound = true;
    if (!_outbound.isClosed) {
      unawaited(_outbound.close());
    }
  }

  @override
  Future<void> close([String? reason]) async {
    if (_closed) return;
    _closed = true;
    _finishedOutbound = true;
    if (!_outbound.isClosed) {
      unawaited(_outbound.close());
    }
    if (!_inbound.isClosed) {
      unawaited(_inbound.close());
    }
  }
}

/// Pure-memory [IrohConnectionHandle] paired between a dialer and acceptor.
final class FakeIrohConnection implements IrohConnectionHandle {
  FakeIrohConnection._({
    required this.remoteEndpointId,
    List<IrohPathSnapshot> initialPaths = const <IrohPathSnapshot>[],
  }) : _paths = List<IrohPathSnapshot>.unmodifiable(initialPaths);

  /// Creates a connected client/server pair of [FakeIrohConnection]s.
  static ({FakeIrohConnection client, FakeIrohConnection server}) createPair({
    required String clientEndpointId,
    required String serverEndpointId,
    List<IrohPathSnapshot> initialClientPaths = const <IrohPathSnapshot>[],
    List<IrohPathSnapshot> initialServerPaths = const <IrohPathSnapshot>[],
  }) {
    final client = FakeIrohConnection._(
      remoteEndpointId: serverEndpointId,
      initialPaths: initialClientPaths,
    );
    final server = FakeIrohConnection._(
      remoteEndpointId: clientEndpointId,
      initialPaths: initialServerPaths,
    );
    client._peer = server;
    server._peer = client;
    return (client: client, server: server);
  }

  late FakeIrohConnection _peer;
  final Queue<IrohBiStream> _pendingAccepted = Queue<IrohBiStream>();
  final Queue<Completer<IrohBiStream?>> _acceptWaiters =
      Queue<Completer<IrohBiStream?>>();
  final List<FakeIrohBiStream> _openedStreams = <FakeIrohBiStream>[];
  final StreamController<List<IrohPathSnapshot>> _pathsController =
      StreamController<List<IrohPathSnapshot>>.broadcast();

  List<IrohPathSnapshot> _paths;
  bool _closed = false;
  int? closeCode;
  String? closeReason;

  @override
  final String remoteEndpointId;

  @override
  List<IrohPathSnapshot> get paths => _paths;

  @override
  Stream<List<IrohPathSnapshot>> get pathsStream => _pathsController.stream;

  @override
  bool get isClosed => _closed;

  /// Pushes a new path snapshot list into [paths] and [pathsStream].
  void emitPaths(List<IrohPathSnapshot> nextPaths) {
    if (_closed) return;
    _paths = List<IrohPathSnapshot>.unmodifiable(nextPaths);
    if (!_pathsController.isClosed) {
      _pathsController.add(_paths);
    }
  }

  void _enqueueIncomingStream(FakeIrohBiStream stream) {
    if (_closed) {
      unawaited(stream.close('connection_closed'));
      return;
    }
    _openedStreams.add(stream);
    if (_acceptWaiters.isNotEmpty) {
      final waiter = _acceptWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(stream);
      }
      return;
    }
    _pendingAccepted.addLast(stream);
  }

  /// Optional hook intercepting [openBiStream] to script delays, stalls, or
  /// instant path degradation during stream creation.
  Future<IrohBiStream> Function(Future<IrohBiStream> Function() defaultOpen)?
  openBiStreamHook;

  /// Count of currently non-closed bi-streams created or accepted on this
  /// connection.
  int get openStreamCount => _openedStreams.where((s) => !s.isClosed).length;

  @override
  Future<IrohBiStream> openBiStream() {
    Future<IrohBiStream> defaultOpen() async {
      if (_closed || _peer._closed) {
        throw StateError('Cannot open bi-stream on closed FakeIrohConnection.');
      }
      final pair = FakeIrohBiStream.createPair();
      _openedStreams.add(pair.client);
      _peer._enqueueIncomingStream(pair.server);
      return pair.client;
    }

    final hook = openBiStreamHook;
    if (hook != null) {
      return hook(defaultOpen);
    }
    return defaultOpen();
  }

  @override
  Future<IrohBiStream?> acceptBiStream() {
    if (_pendingAccepted.isNotEmpty) {
      return Future<IrohBiStream?>.value(_pendingAccepted.removeFirst());
    }
    if (_closed) {
      return Future<IrohBiStream?>.value(null);
    }
    final completer = Completer<IrohBiStream?>();
    _acceptWaiters.addLast(completer);
    return completer.future;
  }

  @override
  Future<void> close({int code = 0, String? reason}) async {
    if (_closed) return;
    _closed = true;
    closeCode = code;
    closeReason = reason;

    while (_acceptWaiters.isNotEmpty) {
      final waiter = _acceptWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(null);
      }
    }
    while (_pendingAccepted.isNotEmpty) {
      await _pendingAccepted.removeFirst().close(reason);
    }
    for (final stream in _openedStreams) {
      await stream.close(reason);
    }
    if (!_pathsController.isClosed) {
      await _pathsController.close();
    }
    if (!_peer._closed) {
      await _peer.close(code: code, reason: reason);
    }
  }
}

/// Pure-memory [IrohEndpointHandle] managed by [FakeIrohTransportBackend].
final class FakeIrohEndpoint implements IrohEndpointHandle {
  FakeIrohEndpoint(
    this._backend, {
    required this.localEndpointId,
    required this.config,
  });

  final FakeIrohTransportBackend _backend;

  /// Configuration passed into [IrohTransportBackend.bind].
  final IrohEndpointConfig config;

  final StreamController<IrohConnectionHandle> _incomingController =
      StreamController<IrohConnectionHandle>.broadcast();
  final List<FakeIrohDialCall> dialCalls = <FakeIrohDialCall>[];
  final List<FakeIrohConnection> allConnections = <FakeIrohConnection>[];

  int networkChangedCount = 0;
  bool _closed = false;

  bool get isClosed => _closed;

  int get openConnectionCount =>
      allConnections.where((conn) => !conn.isClosed).length;

  @override
  final String localEndpointId;

  @override
  Stream<IrohConnectionHandle> get incomingConnections =>
      _incomingController.stream;

  void _deliverIncoming(FakeIrohConnection conn) {
    if (_closed) {
      unawaited(conn.close(reason: 'endpoint_closed'));
      return;
    }
    allConnections.add(conn);
    _incomingController.add(conn);
  }

  /// Injects a synthetic inbound connection from an arbitrary [remoteEndpointId]
  /// (useful for testing untrusted/malformed/small-order peer rejection).
  FakeIrohConnection injectInboundFrom({
    required String remoteEndpointId,
    List<IrohPathSnapshot> initialPaths = const <IrohPathSnapshot>[],
  }) {
    final pair = FakeIrohConnection.createPair(
      clientEndpointId: remoteEndpointId,
      serverEndpointId: localEndpointId,
      initialServerPaths: initialPaths,
    );
    _deliverIncoming(pair.server);
    return pair.server;
  }

  /// Injects an error event onto [incomingConnections] to verify error handling.
  void injectIncomingError(Object error) {
    if (!_incomingController.isClosed) {
      _incomingController.addError(error);
    }
  }

  @override
  Future<IrohConnectionHandle> dial({
    required String remoteEndpointId,
    String alpn = kPolyglotIrohAlpn,
    String? relayUrl,
    List<String> directAddrs = const <String>[],
  }) async {
    if (_closed) {
      throw const IrohTransportException(
        'FakeIrohEndpoint is closed.',
        code: 'endpoint_closed',
      );
    }
    final call = FakeIrohDialCall(
      remoteEndpointId: remoteEndpointId,
      alpn: alpn,
      relayUrl: relayUrl,
      directAddrs: List<String>.unmodifiable(directAddrs),
    );
    dialCalls.add(call);
    return _backend._handleDial(this, call);
  }

  @override
  Future<void> notifyNetworkChanged() async {
    networkChangedCount += 1;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final conn in allConnections) {
      await conn.close(reason: 'endpoint_closed');
    }
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
  }
}

/// Scripted per-dial behavior for [FakeIrohTransportBackend].
typedef FakeDialPlan = Future<({
  List<IrohPathSnapshot> initialPaths,
  void Function(FakeIrohConnection clientConn)? onConnected,
  String? overrideRemoteEndpointId,
})> Function(FakeIrohEndpoint dialer, FakeIrohDialCall call);

/// Deterministic pure-memory [IrohTransportBackend] interconnecting bound
/// [FakeIrohEndpoint]s without real sockets or native FFI.
final class FakeIrohTransportBackend implements IrohTransportBackend {
  final Map<String, FakeIrohEndpoint> _endpoints = <String, FakeIrohEndpoint>{};
  final List<IrohEndpointConfig> boundConfigs = <IrohEndpointConfig>[];

  /// Optional custom dial plan for scripting Relay -> Direct upgrade timing,
  /// Symmetric NAT timeouts, late dials, or identity mismatch attacks.
  FakeDialPlan? dialPlan;

  @override
  Future<IrohEndpointHandle> bind(IrohEndpointConfig config) async {
    config.validate();
    boundConfigs.add(config);
    final endpointId = config.endpointId ?? kTestPeerKeyAlpha;
    final endpoint = FakeIrohEndpoint(
      this,
      localEndpointId: endpointId,
      config: config,
    );
    _endpoints[endpointId] = endpoint;
    return endpoint;
  }

  Future<IrohConnectionHandle> _handleDial(
    FakeIrohEndpoint dialer,
    FakeIrohDialCall call,
  ) async {
    final target = _endpoints[call.remoteEndpointId];
    if (target == null || target.isClosed) {
      throw IrohTransportException(
        'No active FakeIrohEndpoint bound for ${call.remoteEndpointId}.',
        code: 'peer_unreachable',
      );
    }

    final plan = dialPlan != null
        ? await dialPlan!(dialer, call)
        : (
            initialPaths: <IrohPathSnapshot>[
              IrohPathSnapshot(
                isDirect: true,
                rttMs: 12,
                remoteAddr: '198.51.100.42:4433',
                observedAt: DateTime.utc(2027, 1, 1),
              ),
            ],
            onConnected: null,
            overrideRemoteEndpointId: null,
          );

    final pair = FakeIrohConnection.createPair(
      clientEndpointId: dialer.localEndpointId,
      serverEndpointId: plan.overrideRemoteEndpointId ?? target.localEndpointId,
      initialClientPaths: plan.initialPaths,
      initialServerPaths: plan.initialPaths,
    );
    dialer.allConnections.add(pair.client);
    target._deliverIncoming(pair.server);
    plan.onConnected?.call(pair.client);
    return pair.client;
  }
}
