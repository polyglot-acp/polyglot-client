import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'hub_protocol_types.dart';
import 'peer_trust_cache.dart';

/// Default client-side outbound frame ceiling (12 MiB UTF-8 JSON), kept 4 MiB
/// below `polyglot-server`'s 16 MiB message cap across all transport plugins.
const int kDefaultHubMaxOutboundFrameBytes = 12 * 1024 * 1024;

/// Transport tier used to carry Hub Protocol v1 frames and binary streams
/// between Polyglot peers (`PLG-40` / `PLG-41`).
enum HubTransportKind {
  /// Direct TLS 1.3 LAN connection inside the same local subnet (`PLG-42`).
  lanDirect('lan_direct', priority: 0),

  /// Direct QUIC peer-to-peer connection via iroh hole-punching (`PLG-43`).
  irohP2p('iroh_p2p', priority: 1),

  /// Always-available WebSocket + HTTP fallback through `polyglot-server`.
  relayWs('relay_ws', priority: 2);

  const HubTransportKind(this.wireValue, {required this.priority});

  /// Canonical wire identifier (`snake_case`).
  final String wireValue;

  /// Lower numeric value means higher route preference (`lanDirect` < `irohP2p` < `relayWs`).
  final int priority;

  /// Whether this transport connects directly to a peer node without relaying
  /// payload frames through `polyglot-server`.
  bool get isDirect => this != HubTransportKind.relayWs;

  /// Parses a wire value into a [HubTransportKind], or `null` if unknown.
  static HubTransportKind? tryFromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'lan_direct' => HubTransportKind.lanDirect,
        'iroh_p2p' => HubTransportKind.irohP2p,
        'relay_ws' => HubTransportKind.relayWs,
        _ => null,
      };
}

/// Event that initiated a route probe or handover attempt (`PLG-41`).
enum ProbeTrigger {
  /// Initial connection or cold app startup.
  startup('startup'),

  /// OS network interface / Wi-Fi / cellular transition.
  networkChanged('network_changed'),

  /// Explicit user-initiated reconnect or direct-route retry.
  manual('manual'),

  /// Active direct link closed or degraded, requiring fallback or re-probe.
  failover('failover');

  const ProbeTrigger(this.wireValue);

  /// Canonical wire/log label (`snake_case`).
  final String wireValue;
}

/// Point-in-time health telemetry reported by a [HubFrameChannel] (`PLG-41`).
@immutable
final class HubLinkHealth {
  const HubLinkHealth({
    required this.kind,
    required this.connected,
    this.rttMs,
    this.lastActivityAt,
    this.degraded = false,
    this.failureReason,
    this.networkId,
  });

  /// Transport tier of the observed channel.
  final HubTransportKind kind;

  /// Whether the underlying frame channel is currently open and writable.
  final bool connected;

  /// Optional smoothed round-trip latency in milliseconds.
  final int? rttMs;

  /// UTC timestamp of the latest observed inbound/outbound activity.
  final DateTime? lastActivityAt;

  /// Whether the channel is still open but experiencing elevated latency or loss.
  final bool degraded;

  /// Optional human-readable reason for degradation or closure.
  final String? failureReason;

  /// Optional network scope identifier associated with this link.
  final String? networkId;

  HubLinkHealth copyWith({
    HubTransportKind? kind,
    bool? connected,
    int? rttMs,
    DateTime? lastActivityAt,
    bool? degraded,
    String? failureReason,
    String? networkId,
  }) => HubLinkHealth(
    kind: kind ?? this.kind,
    connected: connected ?? this.connected,
    rttMs: rttMs ?? this.rttMs,
    lastActivityAt: lastActivityAt ?? this.lastActivityAt,
    degraded: degraded ?? this.degraded,
    failureReason: failureReason ?? this.failureReason,
    networkId: networkId ?? this.networkId,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HubLinkHealth &&
          kind == other.kind &&
          connected == other.connected &&
          rttMs == other.rttMs &&
          lastActivityAt == other.lastActivityAt &&
          degraded == other.degraded &&
          failureReason == other.failureReason &&
          networkId == other.networkId;

  @override
  int get hashCode => Object.hash(
    kind,
    connected,
    rttMs,
    lastActivityAt,
    degraded,
    failureReason,
    networkId,
  );

  @override
  String toString() =>
      'HubLinkHealth(kind=${kind.wireValue}, connected=$connected, '
      'rttMs=$rttMs, degraded=$degraded, failureReason=$failureReason)';
}

/// Pluggable control/delta JSON frame transport carrying [HubEnvelope] frames
/// over Relay WebSocket, LAN Direct WSS, or iroh QUIC (`PLG-41`).
abstract interface class HubFrameChannel {
  /// Stable per-connection identifier used for MBB swap and deduplication.
  String get channelId;

  /// Transport tier implemented by this channel.
  HubTransportKind get kind;

  /// Target peer `nodeId` pinned to this channel for direct links (`lanDirect`,
  /// `irohP2p`), or `null` for a multiplexed Relay Hub channel.
  String? get pinnedNodeId;

  /// Whether this channel is open and ready to transmit frames.
  bool get isOpen;

  /// Broadcast stream of decoded incoming [HubEnvelope] frames.
  Stream<HubEnvelope> get incoming;

  /// Broadcast stream of [HubLinkHealth] updates, including close transitions.
  Stream<HubLinkHealth> get healthStream;

  /// Sends a pre-encoded UTF-8 JSON [HubEnvelope] frame enforcing [maxFrameBytes].
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  });

  /// Closes the underlying transport channel cleanly.
  Future<void> close([int? code, String? reason]);
}

/// Pluggable raw binary upload/download channel paired with a [HubFrameChannel]
/// so file uploads and raw file/asset reads never base64-bloat the JSON control
/// plane (`PLG-41`).
abstract interface class HubBinaryTransferChannel {
  /// Transport tier implemented by this binary channel.
  HubTransportKind get kind;

  /// Uploads a single raw binary chunk for `node.file.transfer.*`.
  Future<HubFileTransferChunkResult> uploadChunk({
    required String nodeId,
    required String transferId,
    required int offset,
    required List<int> chunkBytes,
    bool isLast = false,
    HubRelayCancellationToken? cancelToken,
  });

  /// Downloads raw binary bytes for either a workspace file (`path` + optional
  /// `workspacePath`) or a catalog entry asset (`sessionId` + `entryId` +
  /// `assetId` + optional `traceEntryId`).
  Future<HubRemoteFileBytesResult> fetchRawStream({
    required String nodeId,
    String? path,
    String? workspacePath,
    String? sessionId,
    String? entryId,
    String? assetId,
    String? traceEntryId,
    int? maxWidth,
    String? ifNoneMatch,
    int? maxBytes,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
  });
}

/// Bound transport handle pairing an active [HubFrameChannel] with its optional
/// [HubBinaryTransferChannel] and connection metadata (`PLG-41`).
@immutable
final class HubBoundLink {
  HubBoundLink({
    required this.frameChannel,
    this.binaryChannel,
    String? nodeId,
    this.networkId,
    this.endpointLabel,
    DateTime? connectedAt,
  }) : nodeId = nodeId ?? frameChannel.pinnedNodeId,
       connectedAt = (connectedAt ?? DateTime.now()).toUtc();

  /// Active JSON frame channel for Hub Protocol v1 envelopes.
  final HubFrameChannel frameChannel;

  /// Optional paired binary transfer channel for chunk uploads and raw streams.
  final HubBinaryTransferChannel? binaryChannel;

  /// Pinned peer node ID for direct links, or `null` for multiplexed Relay links.
  final String? nodeId;

  /// Optional OS network identifier active when this link was established.
  final String? networkId;

  /// Optional diagnostic label describing the remote endpoint (never secrets).
  final String? endpointLabel;

  /// UTC timestamp when this link finished establishing.
  final DateTime connectedAt;

  HubTransportKind get kind => frameChannel.kind;

  String get channelId => frameChannel.channelId;

  bool get isOpen => frameChannel.isOpen;

  Future<void> close([int? code, String? reason]) =>
      frameChannel.close(code, reason);
}

/// Target peer descriptor supplied to [HubTransportConnector] and
/// `PeerRouteCoordinator` when probing or dialing a peer route (`PLG-41`).
@immutable
final class PeerRouteCandidate {
  const PeerRouteCandidate({
    required this.nodeId,
    this.deviceId,
    this.peerPublicKey,
    this.directHints,
    this.networkId,
  });

  /// Builds a route candidate from an offline [PeerTrustRecord].
  factory PeerRouteCandidate.fromTrustRecord(
    PeerTrustRecord record, {
    String? subnetKey,
    String? networkId,
  }) => PeerRouteCandidate(
    nodeId: record.nodeId,
    deviceId: record.deviceId.isEmpty ? null : record.deviceId,
    peerPublicKey: record.peerPublicKey,
    directHints: record.toDirectHints(subnetKey: subnetKey),
    networkId: networkId ?? subnetKey,
  );

  /// Builds a route candidate from a Hub-advertised [HubNodeInfo].
  factory PeerRouteCandidate.fromNodeInfo(
    HubNodeInfo node, {
    String? networkId,
  }) => PeerRouteCandidate(
    nodeId: node.nodeId,
    deviceId: node.deviceId.isEmpty ? null : node.deviceId,
    peerPublicKey: node.peerPublicKey,
    directHints: node.directHints,
    networkId: networkId,
  );

  /// Target peer node identifier.
  final String nodeId;

  /// Optional paired device identifier of the target peer.
  final String? deviceId;

  /// Optional expected Ed25519 public key of the target peer.
  final String? peerPublicKey;

  /// Optional direct LAN / iroh hints and pinned TLS certificate fingerprint.
  final PeerDirectHints? directHints;

  /// Optional current local network identifier (e.g. Wi-Fi SSID/subnet hash).
  final String? networkId;

  List<String> get lanAddrs => directHints?.lanAddrs ?? const <String>[];

  String? get irohEndpointId => directHints?.irohEndpointId;

  String? get irohRelayUrl => directHints?.irohRelayUrl;

  String? get certFingerprint => directHints?.certFingerprint;
}

/// Pluggable transport connector factory implemented by Relay WS (`PLG-41`),
/// LAN Direct (`PLG-42`), and iroh P2P (`PLG-43`) plugins.
abstract interface class HubTransportConnector {
  /// Transport tier provided by this connector.
  HubTransportKind get kind;

  /// Returns `true` if [candidate] carries sufficient information for this
  /// connector to attempt dialing.
  bool canConnect(PeerRouteCandidate candidate);

  /// Attempts to establish a [HubBoundLink] to [candidate] within [timeout].
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  });
}

/// Canonical message types for the mutual Ed25519 direct-link handshake
/// (`PLG-41` / `PLG-42`).
abstract final class DirectAuthMessageType {
  static const String challenge = 'direct.challenge';
  static const String auth = 'direct.auth';
  static const String ready = 'direct.ready';
}

/// Role direction tag bound into [DirectAuthTranscript] signing bytes so
/// `role: 'dual'` peers can never reflect a client signature as a server
/// signature (`PLG-41` / `PLG-42`).
enum DirectAuthRole {
  client('client'),
  server('server');

  const DirectAuthRole(this.wireValue);

  /// Canonical ASCII role tag appended during role-separated signing.
  final String wireValue;
}

/// Canonical signing transcript for mutual Ed25519 direct-link authentication
/// (`PLG-41` / `PLG-42`).
///
/// Uses unambiguous `'|'`-framed UTF-8 concatenation:
/// `"pg-direct-v1" | certFp | serverNonce | clientNonce` (and optional
/// `| role` via [toClientSigningBytes] / [toServerSigningBytes]), rejecting
/// delimiters, whitespace, and non-hex `certFp` characters so boundary-shift
/// collisions and cross-role signature reflection are impossible.
@immutable
final class DirectAuthTranscript {
  const DirectAuthTranscript({
    required this.certFingerprint,
    required this.serverNonce,
    required this.clientNonce,
  });

  /// Fixed protocol domain separator bound into every direct-auth signature.
  static const String domainPrefix = 'pg-direct-v1';

  /// Canonical field separator preventing boundary-shift collisions.
  static const String fieldSeparator = '|';

  static final RegExp _hexPattern = RegExp(r'^[0-9a-f]+$');
  static final RegExp _forbiddenTokenChars = RegExp(r'[\s|\x00-\x1f\x7f]');

  /// SHA-256 fingerprint of the direct TLS leaf certificate (or transport peer
  /// binding material).
  final String certFingerprint;

  /// Fresh cryptographic nonce generated by the listening host peer.
  final String serverNonce;

  /// Fresh cryptographic nonce generated by the dialing client peer.
  final String clientNonce;

  /// Normalizes a SHA-256 certificate fingerprint into lowercase hex without
  /// `sha256:` prefix or colon separators.
  static String normalizeCertFingerprint(String raw) {
    var normalized = raw.trim().toLowerCase();
    if (normalized.startsWith('sha256:')) {
      normalized = normalized.substring('sha256:'.length).trim();
    }
    return normalized.replaceAll(':', '');
  }

  /// Canonical framed UTF-8 string
  /// `"pg-direct-v1|<certFp>|<serverNonce>|<clientNonce>"`.
  String get canonicalText {
    final normCertFp = normalizeCertFingerprint(certFingerprint);
    final normServerNonce = serverNonce.trim();
    final normClientNonce = clientNonce.trim();
    if (normCertFp.isEmpty || !_hexPattern.hasMatch(normCertFp)) {
      throw ArgumentError.value(
        certFingerprint,
        'certFingerprint',
        'Certificate fingerprint must be non-empty hex.',
      );
    }
    if (normServerNonce.isEmpty ||
        _forbiddenTokenChars.hasMatch(normServerNonce)) {
      throw ArgumentError.value(
        serverNonce,
        'serverNonce',
        'Server nonce must be non-empty and free of whitespace or "|".',
      );
    }
    if (normClientNonce.isEmpty ||
        _forbiddenTokenChars.hasMatch(normClientNonce)) {
      throw ArgumentError.value(
        clientNonce,
        'clientNonce',
        'Client nonce must be non-empty and free of whitespace or "|".',
      );
    }
    return '$domainPrefix$fieldSeparator$normCertFp'
        '$fieldSeparator$normServerNonce$fieldSeparator$normClientNonce';
  }

  /// Canonical framed UTF-8 text bound to a specific [DirectAuthRole].
  String canonicalTextForRole(DirectAuthRole role) =>
      '$canonicalText$fieldSeparator${role.wireValue}';

  /// Canonical UTF-8 byte sequence, optionally domain-separated by [role].
  Uint8List toBytes({DirectAuthRole? role}) => Uint8List.fromList(
    utf8.encode(role == null ? canonicalText : canonicalTextForRole(role)),
  );

  /// Canonical signing bytes for [DirectAuthPayload.signature] (client role).
  Uint8List toClientSigningBytes() => toBytes(role: DirectAuthRole.client);

  /// Canonical signing bytes for [DirectReadyPayload.serverSignature] (server role).
  Uint8List toServerSigningBytes() => toBytes(role: DirectAuthRole.server);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DirectAuthTranscript &&
          normalizeCertFingerprint(certFingerprint) ==
              normalizeCertFingerprint(other.certFingerprint) &&
          serverNonce.trim() == other.serverNonce.trim() &&
          clientNonce.trim() == other.clientNonce.trim();

  @override
  int get hashCode => Object.hash(
    normalizeCertFingerprint(certFingerprint),
    serverNonce.trim(),
    clientNonce.trim(),
  );
}

Map<String, Object?> _asDirectJsonMap(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) {
    return raw.map((key, value) => MapEntry(key.toString(), value));
  }
  return const <String, Object?>{};
}

String _asDirectString(Object? raw, {String fallback = ''}) =>
    raw is String ? raw : fallback;

String? _asDirectNullableString(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int _asDirectInt(Object? raw, {int fallback = 0}) =>
    raw is num ? raw.toInt() : fallback;

bool _asDirectBool(Object? raw, {bool fallback = false}) =>
    raw is bool ? raw : fallback;

/// Host-to-client challenge frame payload initiating mutual Ed25519 direct
/// authentication (`PLG-41` / `PLG-42`).
@immutable
final class DirectChallengePayload {
  const DirectChallengePayload({
    this.protocolVersion = kHubProtocolVersion,
    required this.nodeId,
    required this.deviceId,
    required this.peerPublicKey,
    required this.certFingerprint,
    required this.serverNonce,
    this.revocationEpoch = 0,
  });

  factory DirectChallengePayload.fromJson(Map<String, Object?> raw) {
    final json = _asDirectJsonMap(raw);
    return DirectChallengePayload(
      protocolVersion: _asDirectInt(
        json['protocolVersion'],
        fallback: kHubProtocolVersion,
      ),
      nodeId: _asDirectString(json['nodeId']),
      deviceId: _asDirectString(json['deviceId']),
      peerPublicKey: _asDirectString(json['peerPublicKey']),
      certFingerprint: DirectAuthTranscript.normalizeCertFingerprint(
        _asDirectString(json['certFingerprint']),
      ),
      serverNonce: _asDirectString(json['serverNonce']),
      revocationEpoch: _asDirectInt(json['revocationEpoch']),
    );
  }

  final int protocolVersion;
  final String nodeId;
  final String deviceId;
  final String peerPublicKey;
  final String certFingerprint;
  final String serverNonce;
  final int revocationEpoch;

  Map<String, Object?> toJson() => <String, Object?>{
    'protocolVersion': protocolVersion,
    'nodeId': nodeId,
    'deviceId': deviceId,
    'peerPublicKey': peerPublicKey,
    'certFingerprint': DirectAuthTranscript.normalizeCertFingerprint(
      certFingerprint,
    ),
    'serverNonce': serverNonce,
    'revocationEpoch': revocationEpoch,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DirectChallengePayload &&
          protocolVersion == other.protocolVersion &&
          nodeId == other.nodeId &&
          deviceId == other.deviceId &&
          peerPublicKey == other.peerPublicKey &&
          DirectAuthTranscript.normalizeCertFingerprint(certFingerprint) ==
              DirectAuthTranscript.normalizeCertFingerprint(
                other.certFingerprint,
              ) &&
          serverNonce == other.serverNonce &&
          revocationEpoch == other.revocationEpoch;

  @override
  int get hashCode => Object.hash(
    protocolVersion,
    nodeId,
    deviceId,
    peerPublicKey,
    DirectAuthTranscript.normalizeCertFingerprint(certFingerprint),
    serverNonce,
    revocationEpoch,
  );
}

/// Client-to-host authentication response signing [DirectAuthTranscript] with
/// the client device's hardware-backed Ed25519 private key (`PLG-41` / `PLG-42`).
@immutable
final class DirectAuthPayload {
  const DirectAuthPayload({
    required this.deviceId,
    this.nodeId,
    required this.peerPublicKey,
    required this.clientNonce,
    required this.signature,
    this.revocationEpoch = 0,
  });

  factory DirectAuthPayload.fromJson(Map<String, Object?> raw) {
    final json = _asDirectJsonMap(raw);
    return DirectAuthPayload(
      deviceId: _asDirectString(json['deviceId']),
      nodeId: _asDirectNullableString(json['nodeId']),
      peerPublicKey: _asDirectString(json['peerPublicKey']),
      clientNonce: _asDirectString(json['clientNonce']),
      signature: _asDirectString(json['signature']),
      revocationEpoch: _asDirectInt(json['revocationEpoch']),
    );
  }

  final String deviceId;
  final String? nodeId;
  final String peerPublicKey;
  final String clientNonce;
  final String signature;
  final int revocationEpoch;

  Map<String, Object?> toJson() => <String, Object?>{
    'deviceId': deviceId,
    if (nodeId != null && nodeId!.isNotEmpty) 'nodeId': nodeId,
    'peerPublicKey': peerPublicKey,
    'clientNonce': clientNonce,
    'signature': signature,
    'revocationEpoch': revocationEpoch,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DirectAuthPayload &&
          deviceId == other.deviceId &&
          nodeId == other.nodeId &&
          peerPublicKey == other.peerPublicKey &&
          clientNonce == other.clientNonce &&
          signature == other.signature &&
          revocationEpoch == other.revocationEpoch;

  @override
  int get hashCode => Object.hash(
    deviceId,
    nodeId,
    peerPublicKey,
    clientNonce,
    signature,
    revocationEpoch,
  );
}

/// Host-to-client readiness confirmation carrying the host's mutual Ed25519
/// signature over [DirectAuthTranscript] (`PLG-41` / `PLG-42`).
@immutable
final class DirectReadyPayload {
  const DirectReadyPayload({
    required this.nodeId,
    required this.deviceId,
    required this.peerPublicKey,
    required this.serverSignature,
    this.revocationEpoch = 0,
    this.accepted = true,
    this.errorCode,
  });

  factory DirectReadyPayload.fromJson(Map<String, Object?> raw) {
    final json = _asDirectJsonMap(raw);
    return DirectReadyPayload(
      nodeId: _asDirectString(json['nodeId']),
      deviceId: _asDirectString(json['deviceId']),
      peerPublicKey: _asDirectString(json['peerPublicKey']),
      serverSignature: _asDirectString(json['serverSignature']),
      revocationEpoch: _asDirectInt(json['revocationEpoch']),
      accepted: _asDirectBool(json['accepted'], fallback: false),
      errorCode: _asDirectNullableString(json['errorCode']),
    );
  }

  final String nodeId;
  final String deviceId;
  final String peerPublicKey;
  final String serverSignature;
  final int revocationEpoch;
  final bool accepted;
  final String? errorCode;

  Map<String, Object?> toJson() => <String, Object?>{
    'nodeId': nodeId,
    'deviceId': deviceId,
    'peerPublicKey': peerPublicKey,
    'serverSignature': serverSignature,
    'revocationEpoch': revocationEpoch,
    'accepted': accepted,
    if (errorCode != null && errorCode!.isNotEmpty) 'errorCode': errorCode,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DirectReadyPayload &&
          nodeId == other.nodeId &&
          deviceId == other.deviceId &&
          peerPublicKey == other.peerPublicKey &&
          serverSignature == other.serverSignature &&
          revocationEpoch == other.revocationEpoch &&
          accepted == other.accepted &&
          errorCode == other.errorCode;

  @override
  int get hashCode => Object.hash(
    nodeId,
    deviceId,
    peerPublicKey,
    serverSignature,
    revocationEpoch,
    accepted,
    errorCode,
  );
}
