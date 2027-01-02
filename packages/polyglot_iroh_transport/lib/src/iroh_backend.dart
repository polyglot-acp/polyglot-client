import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ed25519_key_validator.dart';

/// Canonical QUIC ALPN protocol identifier for Polyglot Hub Protocol v1 over
/// iroh P2P connections (`PLG-43`).
const String kPolyglotIrohAlpn = 'polyglot/hub/1';

/// Maximum time an iroh P2P dial may wait for UDP hole-punching to establish a
/// Direct path before aborting and letting `PeerRouteCoordinator` stay on
/// `polyglot-server` Relay WS (`PLG-41` / `PLG-43`).
///
/// Covers cellular/CGNAT hole-punching across a remote self-hosted `iroh-relay`
/// while still preventing long-lived double-relaying over `iroh-relay`.
const Duration kDefaultIrohDirectUpgradeBudget = Duration(seconds: 8);

/// Hard ceiling on a single length-prefixed UTF-8 JSON control frame carried
/// over the iroh control bi-stream (12 MiB, aligned with
/// `kDefaultHubMaxOutboundFrameBytes`).
const int kMaxIrohControlFrameBytes = 12 * 1024 * 1024;

/// Hard ceiling on a binary data-plane JSON request or response header frame
/// (64 KiB) to prevent header-flood OOM attacks on inbound streams.
const int kDefaultIrohBinaryHeaderMaxBytes = 64 * 1024;

/// Default ceiling on raw binary payloads carried on a single QUIC data stream
/// (50 MiB, aligned with `HubFileTransferInitResult.maxBytes` default).
const int kDefaultIrohBinaryPayloadMaxBytes = 50 * 1024 * 1024;

/// Grace period an active `IrohHubFrameChannel` allows after its Direct UDP
/// path degrades to Relay-only before closing and signaling fallback to Relay WS.
const Duration kDefaultIrohDegradedGracePeriod = Duration(seconds: 3);

/// Default ceiling on concurrent in-flight binary data streams per inbound
/// peer connection to prevent stream-flood DoS (`PLG-43`).
const int kDefaultIrohMaxConcurrentBinaryStreams = 8;

/// Default per-stream read timeout enforced by `IrohDirectPeerListener` on
/// inbound binary data streams to mitigate slowloris stalls (`PLG-43`).
const Duration kDefaultIrohBinaryStreamReadTimeout = Duration(seconds: 30);

/// Default timeout an inbound QUIC connection is given after handshake to open
/// its initial control-plane bi-stream before being closed (`PLG-43`).
///
/// Strictly exceeds [kDefaultIrohDirectUpgradeBudget] (`8 s`) so the host
/// never preemptively closes a peer still completing Direct UDP upgrade before
/// opening its control stream.
const Duration kDefaultIrohControlStreamAcceptTimeout = Duration(seconds: 10);

/// Base exception thrown by the `polyglot_iroh_transport` plugin (`PLG-43`).
base class IrohTransportException implements Exception {
  const IrohTransportException(this.message, {this.code});

  /// Human-readable error description (never includes private keys or secrets).
  final String message;

  /// Optional stable machine-readable error code (`snake_case`).
  final String? code;

  @override
  String toString() => code != null
      ? 'IrohTransportException($code): $message'
      : 'IrohTransportException: $message';
}

/// Formats a compact, secret-free diagnostic summary of `iroh` path snapshots
/// for timeout exceptions and host/client logs (`PLG-43`).
String formatIrohObservedPaths(List<IrohPathSnapshot> paths) {
  if (paths.isEmpty) return '[]';
  final parts = <String>[
    for (final p in paths)
      '${p.isDirect ? 'direct' : 'relay'}:'
          '${p.isDirect ? (p.remoteAddr ?? '?') : (p.relayUrl ?? p.remoteAddr ?? '?')}'
          '${p.rttMs != null ? '(${p.rttMs}ms)' : ''}',
  ];
  return '[${parts.join(', ')}]';
}

/// Non-fatal exception thrown when an iroh P2P connection fails to upgrade from
/// Relay signaling to a Direct UDP path within the configured budget (`PLG-43`).
///
/// `IrohHubTransportConnector` closes the underlying `iroh` connection before
/// throwing this exception so `PeerRouteCoordinator` seamlessly remains on
/// `polyglot-server` Relay WS without double-relaying.
final class IrohDirectUpgradeTimeoutException extends IrohTransportException {
  IrohDirectUpgradeTimeoutException({
    required this.remoteEndpointId,
    required this.budget,
    this.stage = 'direct_upgrade',
    this.observedPaths = const <IrohPathSnapshot>[],
    String? message,
  }) : super(
         message ??
             'iroh connection to $remoteEndpointId timed out at stage=$stage '
                 'within ${budget.inMilliseconds} ms '
                 '(paths=${formatIrohObservedPaths(observedPaths)}).',
         code: 'direct_upgrade_timeout',
       );

  /// Target peer iroh `EndpointId` (64-char hex Ed25519 public key).
  final String remoteEndpointId;

  /// Upgrade window elapsed before closing the relay-only connection.
  final Duration budget;

  /// Handshake stage that exhausted the budget (`dial`, `direct_upgrade`, or
  /// `control_stream`).
  final String stage;

  /// Last observed path snapshots reported by `iroh` prior to aborting.
  final List<IrohPathSnapshot> observedPaths;
}

/// Exception thrown when an inbound or outbound QUIC stream violates the
/// Polyglot iroh framing protocol or memory ceilings (`PLG-43`).
final class IrohFramingException extends IrohTransportException {
  const IrohFramingException(
    super.message, {
    super.code,
    this.declaredBytes,
    this.maxBytes,
  });

  /// Declared or observed byte count that triggered the framing failure.
  final int? declaredBytes;

  /// Enforced maximum byte limit that was exceeded, if applicable.
  final int? maxBytes;
}

/// Configuration passed to [IrohTransportBackend.bind] to create a local
/// `iroh 1.7` endpoint (`PLG-43`).
///
/// By default [allowDefaultPublicRelays] is `false` so hole-punching signaling
/// never leaks metadata to third-party public relays and instead uses a
/// self-hosted `iroh-relay` (such as `https://relay.example.com/`).
@immutable
final class IrohEndpointConfig {
  const IrohEndpointConfig({
    this.secretKeySeedHex,
    this.endpointId,
    this.customRelayUrl,
    this.allowDefaultPublicRelays = false,
    this.enableLocalMdns = false,
    this.alpn = kPolyglotIrohAlpn,
  });

  /// Optional 64-character lowercase hex Ed25519 32-byte private key seed
  /// reused from the host's hardware-backed peer identity.
  final String? secretKeySeedHex;

  /// Optional pre-derived 64-character lowercase hex Ed25519 public key
  /// (`EndpointId` / `NodeId`) when the native backend owns the private seed.
  final String? endpointId;

  /// Optional self-hosted `iroh-relay` HTTPS URL (e.g.
  /// `'https://relay.example.com/'`) used for NAT traversal signaling.
  final String? customRelayUrl;

  /// Whether third-party n0 default public relays are permitted.
  ///
  /// Defaults to `false` to enforce self-hosted relay privacy (`PLG-43`).
  final bool allowDefaultPublicRelays;

  /// Whether iroh's built-in local mDNS discovery is enabled.
  ///
  /// Defaults to `false` because LAN discovery is owned by `PLG-42`.
  final bool enableLocalMdns;

  /// QUIC ALPN protocol identifier (defaults to [kPolyglotIrohAlpn]).
  final String alpn;

  /// Parses [customRelayUrl] into a normalized `http`/`https` [Uri], or `null`
  /// when [customRelayUrl] is omitted. Throws [ArgumentError] if malformed.
  Uri? get parsedCustomRelayUri {
    final raw = customRelayUrl?.trim();
    if (raw == null || raw.isEmpty) return null;
    final parsed = Uri.tryParse(raw);
    if (parsed == null || parsed.host.isEmpty) {
      throw ArgumentError.value(
        customRelayUrl,
        'customRelayUrl',
        'Must be a valid http(s) relay URL with a non-empty host.',
      );
    }
    final scheme = parsed.scheme.toLowerCase();
    if (scheme != 'https' && scheme != 'http') {
      throw ArgumentError.value(
        customRelayUrl,
        'customRelayUrl',
        'Relay URL scheme must be http or https.',
      );
    }
    return parsed;
  }

  /// Validates all fields of this endpoint configuration before binding.
  ///
  /// When [requireRelayWhenPublicDisabled] is `true`, throws [ArgumentError]
  /// if [allowDefaultPublicRelays] is `false` and [customRelayUrl] is absent.
  void validate({bool requireRelayWhenPublicDisabled = false}) {
    if (alpn.trim().isEmpty) {
      throw ArgumentError.value(alpn, 'alpn', 'ALPN must be non-empty.');
    }
    if (secretKeySeedHex != null && !isValidEd25519SeedHex(secretKeySeedHex)) {
      throw ArgumentError.value(
        '<redacted>',
        'secretKeySeedHex',
        'Must be strictly 64 lowercase hex characters (32-byte Ed25519 seed).',
      );
    }
    if (endpointId != null && !isValidEd25519PublicKeyHex(endpointId)) {
      throw ArgumentError.value(
        endpointId,
        'endpointId',
        'Must be a valid 64 lowercase hex non-small-order Ed25519 public key.',
      );
    }
    final relayUri = parsedCustomRelayUri;
    if (requireRelayWhenPublicDisabled &&
        !allowDefaultPublicRelays &&
        relayUri == null) {
      throw ArgumentError(
        'customRelayUrl must be configured when allowDefaultPublicRelays is false.',
      );
    }
  }

  IrohEndpointConfig copyWith({
    String? secretKeySeedHex,
    String? endpointId,
    String? customRelayUrl,
    bool? allowDefaultPublicRelays,
    bool? enableLocalMdns,
    String? alpn,
  }) => IrohEndpointConfig(
    secretKeySeedHex: secretKeySeedHex ?? this.secretKeySeedHex,
    endpointId: endpointId ?? this.endpointId,
    customRelayUrl: customRelayUrl ?? this.customRelayUrl,
    allowDefaultPublicRelays:
        allowDefaultPublicRelays ?? this.allowDefaultPublicRelays,
    enableLocalMdns: enableLocalMdns ?? this.enableLocalMdns,
    alpn: alpn ?? this.alpn,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is IrohEndpointConfig &&
          secretKeySeedHex == other.secretKeySeedHex &&
          endpointId == other.endpointId &&
          customRelayUrl == other.customRelayUrl &&
          allowDefaultPublicRelays == other.allowDefaultPublicRelays &&
          enableLocalMdns == other.enableLocalMdns &&
          alpn == other.alpn;

  @override
  int get hashCode => Object.hash(
    secretKeySeedHex,
    endpointId,
    customRelayUrl,
    allowDefaultPublicRelays,
    enableLocalMdns,
    alpn,
  );

  @override
  String toString() =>
      'IrohEndpointConfig(endpointId=$endpointId, '
      'customRelayUrl=$customRelayUrl, '
      'allowDefaultPublicRelays=$allowDefaultPublicRelays, '
      'enableLocalMdns=$enableLocalMdns, alpn=$alpn)';
}

/// Snapshot of a single QUIC transport path reported by `iroh 1.5+`
/// `Connection.paths()` / `pathsStream` (`PLG-43`).
@immutable
final class IrohPathSnapshot {
  IrohPathSnapshot({
    required this.isDirect,
    this.rttMs,
    this.remoteAddr,
    this.relayUrl,
    required DateTime observedAt,
  }) : observedAt = observedAt.toUtc();

  /// Whether this path reaches the peer directly over UDP without an `iroh-relay`.
  final bool isDirect;

  /// Optional smoothed QUIC RTT measurement in milliseconds.
  final int? rttMs;

  /// Optional remote UDP `ip:port` socket address for Direct paths.
  final String? remoteAddr;

  /// Optional relay server URL when this path traverses an `iroh-relay`.
  final String? relayUrl;

  /// UTC timestamp when this path state was observed.
  final DateTime observedAt;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is IrohPathSnapshot &&
          isDirect == other.isDirect &&
          rttMs == other.rttMs &&
          remoteAddr == other.remoteAddr &&
          relayUrl == other.relayUrl &&
          observedAt == other.observedAt;

  @override
  int get hashCode =>
      Object.hash(isDirect, rttMs, remoteAddr, relayUrl, observedAt);

  @override
  String toString() =>
      'IrohPathSnapshot(isDirect=$isDirect, rttMs=$rttMs, '
      'remoteAddr=$remoteAddr, relayUrl=$relayUrl)';
}

/// Bidirectional QUIC stream exposed by an [IrohConnectionHandle] (`PLG-43`).
abstract interface class IrohBiStream {
  /// Stream of inbound byte chunks from the remote peer until peer `FIN`.
  Stream<Uint8List> readChunks();

  /// Writes raw [bytes] onto the outbound half of this QUIC stream.
  Future<void> writeBytes(List<int> bytes);

  /// Sends QUIC `FIN` on the outbound half while keeping [readChunks] open.
  Future<void> finish();

  /// Aborts/closes both halves of this QUIC stream cleanly.
  Future<void> close([String? reason]);
}

/// Active QUIC connection to a single remote peer authenticated by its Ed25519
/// `EndpointId`, mirroring `iroh 1.5–1.7` `Connection` (`PLG-43`).
abstract interface class IrohConnectionHandle {
  /// Remote peer's Ed25519 public key / iroh `EndpointId` (64 lowercase hex).
  String get remoteEndpointId;

  /// Current point-in-time list of candidate/active transport paths.
  List<IrohPathSnapshot> get paths;

  /// Broadcast stream emitting updated path snapshots as NAT traversal
  /// upgrades to Direct UDP or degrades back to Relay.
  Stream<List<IrohPathSnapshot>> get pathsStream;

  /// Opens a new bidirectional QUIC stream initiated by the local peer.
  Future<IrohBiStream> openBiStream();

  /// Accepts the next bidirectional QUIC stream opened by the remote peer, or
  /// returns `null` when this connection closes cleanly.
  Future<IrohBiStream?> acceptBiStream();

  /// Closes this QUIC connection and all associated streams.
  Future<void> close({int code = 0, String? reason});

  /// Whether this connection has already closed.
  bool get isClosed;
}

/// Bound local `iroh` QUIC endpoint capable of dialing remote peers and
/// accepting inbound connections, mirroring `iroh 1.7` `Endpoint` (`PLG-43`).
abstract interface class IrohEndpointHandle {
  /// Local endpoint's Ed25519 public key / iroh `EndpointId` (64 lowercase hex).
  String get localEndpointId;

  /// Dials a remote peer authenticated by [remoteEndpointId] over [alpn],
  /// optionally supplying a self-hosted [relayUrl] and candidate [directAddrs].
  Future<IrohConnectionHandle> dial({
    required String remoteEndpointId,
    String alpn = kPolyglotIrohAlpn,
    String? relayUrl,
    List<String> directAddrs = const <String>[],
  });

  /// Stream of newly accepted inbound QUIC connections matching this endpoint's
  /// configured ALPN.
  Stream<IrohConnectionHandle> get incomingConnections;

  /// Notifies the underlying `iroh` endpoint that OS network interfaces changed
  /// (Wi-Fi ↔ cellular handoff) so path probing refreshes immediately.
  Future<void> notifyNetworkChanged();

  /// Shuts down the local endpoint and closes all active connections.
  Future<void> close();
}

/// Factory interface bridging `polyglot_iroh_transport` to a concrete `iroh`
/// implementation (such as `iroh_flutter` / `iroh_quic` 1.7.0 in host apps, or
/// an in-memory fake in unit tests) (`PLG-43`).
abstract interface class IrohTransportBackend {
  /// Binds a new local [IrohEndpointHandle] configured by [config].
  Future<IrohEndpointHandle> bind(IrohEndpointConfig config);
}
