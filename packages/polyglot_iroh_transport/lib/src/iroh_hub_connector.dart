import 'dart:async';

import 'package:polyglot_core/polyglot_core.dart';

import 'ed25519_key_validator.dart';
import 'iroh_backend.dart';
import 'iroh_channels.dart';

final class _ValidatedIrohTarget {
  const _ValidatedIrohTarget({
    required this.nodeId,
    required this.irohEndpointId,
    required this.directAddrs,
  });

  final String nodeId;
  final String irohEndpointId;
  final List<String> directAddrs;
}

/// Pluggable [HubTransportConnector] dialing remote peers over `iroh` QUIC P2P
/// (`HubTransportKind.irohP2p`) (`PLG-43`).
///
/// Security & routing invariants:
/// 1. Strictly validates `PeerTrustRecord.peerPublicKey` (rejecting empty,
///    non-64-lowercase-hex, off-curve, and Ed25519 small-order torsion keys)
///    and binds it 1:1 with `candidate.irohEndpointId`.
/// 2. Enforces a hard Direct UDP upgrade window (default `3.0 s`): if the
///    connection remains Relay-only when the budget expires, actively closes
///    the `iroh` connection and throws [IrohDirectUpgradeTimeoutException] so
///    `PeerRouteCoordinator` stays cleanly on `polyglot-server` Relay WS
///    without double-relaying.
/// 3. Continues monitoring `pathsStream` after connection establishment so
///    sustained Direct path degradation triggers failover via `healthStream`.
final class IrohHubTransportConnector implements HubTransportConnector {
  IrohHubTransportConnector({
    required this.endpoint,
    this.trustCache,
    this.customRelayUrl,
    this.alpn = kPolyglotIrohAlpn,
    this.directUpgradeBudget = kDefaultIrohDirectUpgradeBudget,
    this.maxAcceptableRttMs,
    this.degradedGracePeriod = kDefaultIrohDegradedGracePeriod,
    this.maxControlFrameBytes = kMaxIrohControlFrameBytes,
    this.maxBinaryHeaderBytes = kDefaultIrohBinaryHeaderMaxBytes,
    this.maxBinaryPayloadBytes = kDefaultIrohBinaryPayloadMaxBytes,
    DateTime Function()? clock,
  }) : _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Local bound iroh QUIC endpoint used to dial peers.
  final IrohEndpointHandle endpoint;

  /// Optional offline [PeerTrustCache] anchoring authoritative peer Ed25519
  /// public keys and revocation state.
  final PeerTrustCache? trustCache;

  /// Optional self-hosted `iroh-relay` URL passed into [IrohEndpointHandle.dial].
  final String? customRelayUrl;

  /// QUIC ALPN identifier (defaults to [kPolyglotIrohAlpn]).
  final String alpn;

  /// Maximum time allowed for UDP hole-punching to establish a Direct path
  /// before aborting and closing the relay-only iroh connection.
  final Duration directUpgradeBudget;

  /// Optional RTT ceiling (ms) required for a Direct path to be accepted.
  final int? maxAcceptableRttMs;

  /// Grace period before an active connection whose Direct path degrades back
  /// to Relay-only closes and signals failover.
  final Duration degradedGracePeriod;

  /// Maximum byte length of a single control-plane JSON frame.
  final int maxControlFrameBytes;

  /// Maximum byte length of a binary data-plane JSON metadata header.
  final int maxBinaryHeaderBytes;

  /// Default maximum byte length of a binary data-plane raw payload.
  final int maxBinaryPayloadBytes;

  final DateTime Function() _clock;

  @override
  HubTransportKind get kind => HubTransportKind.irohP2p;

  @override
  bool canConnect(PeerRouteCandidate candidate) =>
      _resolveValidatedTarget(candidate) != null;

  @override
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  }) async {
    final target = _resolveValidatedTarget(candidate);
    if (target == null) {
      throw IrohTransportException(
        'Candidate ${candidate.nodeId} failed Ed25519 peerPublicKey / irohEndpointId trust binding validation.',
        code: 'invalid_peer_identity',
      );
    }

    final effectiveBudget =
        (timeout != null && timeout < directUpgradeBudget)
        ? timeout
        : directUpgradeBudget;

    final startTime = _clock();
    final conn = await _dialWithinBudget(target, budget: effectiveBudget);

    // Defense-in-depth: confirm the QUIC handshake authenticated the exact
    // Ed25519 public key we bound from PeerTrustRecord / candidate.
    if (conn.remoteEndpointId != target.irohEndpointId) {
      await _safeCloseConnection(conn, reason: 'peer_identity_mismatch');
      throw IrohTransportException(
        'Remote iroh endpoint identity mismatch for node ${target.nodeId}.',
        code: 'peer_identity_mismatch',
      );
    }

    final elapsed = _clock().difference(startTime);
    final remainingBudget = elapsed >= effectiveBudget
        ? Duration.zero
        : effectiveBudget - elapsed;

    final directPath = await _awaitDirectPathUpgrade(
      conn,
      remoteEndpointId: target.irohEndpointId,
      remainingBudget: remainingBudget,
      totalBudget: effectiveBudget,
    );

    final IrohBiStream controlStream;
    try {
      controlStream = await conn.openBiStream();
    } catch (err) {
      await _safeCloseConnection(conn, reason: 'control_stream_open_failed');
      rethrow;
    }

    if (conn.isClosed) {
      await _safeCloseStream(controlStream, reason: 'connection_closed');
      throw const IrohTransportException(
        'iroh connection closed before control stream became ready.',
        code: 'connection_closed',
      );
    }

    final frameChannel = IrohHubFrameChannel(
      connection: conn,
      controlStream: controlStream,
      pinnedNodeId: target.nodeId,
      networkId: candidate.networkId,
      initialDirectPath: directPath,
      maxFrameBytes: maxControlFrameBytes,
      maxAcceptableRttMs: maxAcceptableRttMs,
      degradedGracePeriod: degradedGracePeriod,
      monitorDirectPath: true,
      clock: _clock,
    );
    final binaryChannel = IrohBinaryTransferChannel(
      connection: conn,
      maxHeaderBytes: maxBinaryHeaderBytes,
      defaultMaxPayloadBytes: maxBinaryPayloadBytes,
    );

    return HubBoundLink(
      frameChannel: frameChannel,
      binaryChannel: binaryChannel,
      nodeId: target.nodeId,
      networkId: candidate.networkId,
      endpointLabel: directPath.remoteAddr ?? target.irohEndpointId,
      connectedAt: _clock(),
    );
  }

  _ValidatedIrohTarget? _resolveValidatedTarget(PeerRouteCandidate candidate) {
    final nodeId = candidate.nodeId.trim();
    if (nodeId.isEmpty) return null;

    final PeerTrustRecord? trustRecord = trustCache?.byNodeId(nodeId);
    if (trustCache != null && trustRecord == null) {
      return null;
    }

    final trustPublicKey = trustRecord?.peerPublicKey.trim();
    final candidatePublicKey = candidate.peerPublicKey?.trim();

    if (trustPublicKey != null &&
        candidatePublicKey != null &&
        candidatePublicKey.isNotEmpty &&
        trustPublicKey != candidatePublicKey) {
      return null;
    }

    final effectivePublicKey = (trustPublicKey != null && trustPublicKey.isNotEmpty)
        ? trustPublicKey
        : candidatePublicKey;
    if (!isValidEd25519PublicKeyHex(effectivePublicKey)) {
      return null;
    }

    final candidateEndpointId = candidate.irohEndpointId?.trim();
    final trustEndpointId = trustRecord?.irohEndpointId?.trim();
    final effectiveEndpointId =
        (candidateEndpointId != null && candidateEndpointId.isNotEmpty)
        ? candidateEndpointId
        : trustEndpointId;
    if (!isValidEd25519PublicKeyHex(effectiveEndpointId)) {
      return null;
    }

    // Strict cryptographic binding: iroh EndpointId IS the peer's Ed25519
    // public key. Reject any mismatched relay hint to prevent redirection.
    if (effectiveEndpointId != effectivePublicKey) {
      return null;
    }

    return _ValidatedIrohTarget(
      nodeId: nodeId,
      irohEndpointId: effectiveEndpointId!,
      directAddrs: candidate.lanAddrs,
    );
  }

  Future<IrohConnectionHandle> _dialWithinBudget(
    _ValidatedIrohTarget target, {
    required Duration budget,
  }) {
    final completer = Completer<IrohConnectionHandle>();
    var settled = false;

    final timer = Timer(budget, () {
      if (settled) return;
      settled = true;
      completer.completeError(
        IrohDirectUpgradeTimeoutException(
          remoteEndpointId: target.irohEndpointId,
          budget: budget,
        ),
      );
    });

    Future<IrohConnectionHandle>.sync(
      () => endpoint.dial(
        remoteEndpointId: target.irohEndpointId,
        alpn: alpn,
        relayUrl: customRelayUrl,
        directAddrs: target.directAddrs,
      ),
    ).then<void>(
      (conn) {
        if (settled) {
          // Late dial finished after budget expired: close immediately to avoid leaks.
          unawaited(
            _safeCloseConnection(conn, reason: 'direct_upgrade_timeout'),
          );
          return;
        }
        settled = true;
        timer.cancel();
        completer.complete(conn);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (settled) return;
        settled = true;
        timer.cancel();
        completer.completeError(error, stackTrace);
      },
    );

    return completer.future;
  }

  Future<IrohPathSnapshot> _awaitDirectPathUpgrade(
    IrohConnectionHandle conn, {
    required String remoteEndpointId,
    required Duration remainingBudget,
    required Duration totalBudget,
  }) async {
    final immediateDirect = selectBestDirectPath(
      conn.paths,
      maxAcceptableRttMs: maxAcceptableRttMs,
    );
    if (immediateDirect != null) {
      return immediateDirect;
    }

    if (remainingBudget <= Duration.zero || conn.isClosed) {
      final observed = List<IrohPathSnapshot>.unmodifiable(conn.paths);
      await _safeCloseConnection(conn, reason: 'direct_upgrade_timeout');
      throw IrohDirectUpgradeTimeoutException(
        remoteEndpointId: remoteEndpointId,
        budget: totalBudget,
        observedPaths: observed,
      );
    }

    final completer = Completer<IrohPathSnapshot>();
    var latestPaths = List<IrohPathSnapshot>.unmodifiable(conn.paths);
    var settled = false;
    StreamSubscription<List<IrohPathSnapshot>>? sub;
    Timer? timer;

    Future<void> failAndClose(String reason, {String? detail}) async {
      if (settled) return;
      settled = true;
      timer?.cancel();
      unawaited(sub?.cancel());
      await _safeCloseConnection(conn, reason: reason);
      if (!completer.isCompleted) {
        completer.completeError(
          IrohDirectUpgradeTimeoutException(
            remoteEndpointId: remoteEndpointId,
            budget: totalBudget,
            observedPaths: latestPaths,
            message: detail,
          ),
        );
      }
    }

    void succeed(IrohPathSnapshot direct) {
      if (settled) return;
      settled = true;
      timer?.cancel();
      unawaited(sub?.cancel());
      if (!completer.isCompleted) {
        completer.complete(direct);
      }
    }

    timer = Timer(remainingBudget, () {
      unawaited(failAndClose('direct_upgrade_timeout'));
    });

    sub = conn.pathsStream.listen(
      (paths) {
        latestPaths = List<IrohPathSnapshot>.unmodifiable(paths);
        final direct = selectBestDirectPath(
          paths,
          maxAcceptableRttMs: maxAcceptableRttMs,
        );
        if (direct != null) {
          succeed(direct);
        }
      },
      onError: (Object error, StackTrace _) {
        unawaited(
          failAndClose(
            'direct_upgrade_failed',
            detail:
                'iroh path stream failed before Direct UDP upgrade for $remoteEndpointId: $error',
          ),
        );
      },
      onDone: () {
        unawaited(
          failAndClose(
            'direct_upgrade_closed',
            detail:
                'iroh connection to $remoteEndpointId closed before Direct UDP upgrade.',
          ),
        );
      },
    );

    return completer.future;
  }

  static Future<void> _safeCloseConnection(
    IrohConnectionHandle conn, {
    required String reason,
  }) async {
    try {
      await conn.close(reason: reason);
    } catch (_) {
      // Ignore close races on already-closed connections.
    }
  }

  static Future<void> _safeCloseStream(
    IrohBiStream stream, {
    required String reason,
  }) async {
    try {
      await stream.close(reason);
    } catch (_) {
      // Ignore close races on already-closed streams.
    }
  }
}
