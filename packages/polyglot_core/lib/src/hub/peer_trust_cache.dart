import 'dart:collection';
import 'dart:convert';

import 'package:meta/meta.dart';

Map<String, Object?> _asJsonMap(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) {
    return raw.map((key, value) => MapEntry(key.toString(), value));
  }
  return const <String, Object?>{};
}

String _asString(Object? raw, {String fallback = ''}) =>
    raw is String ? raw : fallback;

String? _asNullableTrimmedString(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int _asInt(Object? raw, {int fallback = 0}) =>
    raw is num ? raw.toInt() : fallback;

DateTime? _parseUtcDateTime(Object? raw) {
  if (raw is String && raw.trim().isNotEmpty) {
    return DateTime.tryParse(raw.trim())?.toUtc();
  }
  return null;
}

List<String> _dedupeTrimmedStrings(Iterable<String> raw) {
  final seen = <String>{};
  for (final item in raw) {
    final trimmed = item.trim();
    if (trimmed.isNotEmpty) {
      seen.add(trimmed);
    }
  }
  return List<String>.unmodifiable(seen);
}

List<String> _asTrimmedStringList(Object? raw) {
  if (raw is! List) return const <String>[];
  return _dedupeTrimmedStrings(
    raw.whereType<Object>().map((e) => e.toString()),
  );
}

bool _listEquals(List<String> a, List<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _subnetMapEquals(
  Map<String, List<String>> a,
  Map<String, List<String>> b,
) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    final other = b[entry.key];
    if (other == null || !_listEquals(entry.value, other)) {
      return false;
    }
  }
  return true;
}

/// Optional direct-reachability hints advertised by a peer Node in
/// `node.register` / `GET /v1/nodes` (`PLG-41` / `PLG-42` / `PLG-43`).
///
/// Hints are advisory discovery material only: direct peers still enforce
/// Ed25519 identity and certificate pinning against [PeerTrustCache].
@immutable
final class PeerDirectHints {
  PeerDirectHints({
    List<String> lanAddrs = const <String>[],
    String? irohEndpointId,
    String? irohRelayUrl,
    String? certFingerprint,
  }) : lanAddrs = _dedupeTrimmedStrings(lanAddrs),
       irohEndpointId = _asNullableTrimmedString(irohEndpointId),
       irohRelayUrl = _asNullableTrimmedString(irohRelayUrl),
       certFingerprint = _asNullableTrimmedString(certFingerprint);

  factory PeerDirectHints.fromJson(Map<String, Object?> json) =>
      PeerDirectHints(
        lanAddrs: _asTrimmedStringList(json['lanAddrs']),
        irohEndpointId: _asNullableTrimmedString(json['irohEndpointId']),
        irohRelayUrl: _asNullableTrimmedString(json['irohRelayUrl']),
        certFingerprint: _asNullableTrimmedString(json['certFingerprint']),
      );

  /// Candidate LAN `host:port` (or `https://host:port`) endpoints advertised by
  /// the peer's direct listener.
  final List<String> lanAddrs;

  /// Optional iroh QUIC endpoint identifier (public key / NodeId) for P2P
  /// hole-punching (`PLG-43`).
  final String? irohEndpointId;

  /// Optional self-hosted `iroh-relay` HTTPS URL advertised by the peer for
  /// NAT traversal signaling (`PLG-43`).
  final String? irohRelayUrl;

  /// Optional SHA-256 leaf TLS certificate fingerprint pinned by direct LAN
  /// clients (`PLG-42`).
  final String? certFingerprint;

  bool get isEmpty =>
      lanAddrs.isEmpty &&
      irohEndpointId == null &&
      irohRelayUrl == null &&
      certFingerprint == null;

  bool get isNotEmpty => !isEmpty;

  PeerDirectHints copyWith({
    List<String>? lanAddrs,
    String? irohEndpointId,
    String? irohRelayUrl,
    String? certFingerprint,
  }) => PeerDirectHints(
    lanAddrs: lanAddrs ?? this.lanAddrs,
    irohEndpointId: irohEndpointId ?? this.irohEndpointId,
    irohRelayUrl: irohRelayUrl ?? this.irohRelayUrl,
    certFingerprint: certFingerprint ?? this.certFingerprint,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    if (lanAddrs.isNotEmpty) 'lanAddrs': lanAddrs,
    if (irohEndpointId != null) 'irohEndpointId': irohEndpointId,
    if (irohRelayUrl != null) 'irohRelayUrl': irohRelayUrl,
    if (certFingerprint != null) 'certFingerprint': certFingerprint,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PeerDirectHints &&
          _listEquals(lanAddrs, other.lanAddrs) &&
          irohEndpointId == other.irohEndpointId &&
          irohRelayUrl == other.irohRelayUrl &&
          certFingerprint == other.certFingerprint;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(lanAddrs),
    irohEndpointId,
    irohRelayUrl,
    certFingerprint,
  );
}

/// Offline-verifiable peer identity and bounded direct-endpoint record stored
/// inside [PeerTrustCache] (`PLG-41`).
///
/// Anchors mutual Ed25519 authentication and TLS certificate pinning when
/// connecting directly over LAN or P2P even while the Relay Hub is unreachable.
@immutable
final class PeerTrustRecord {
  PeerTrustRecord({
    required String nodeId,
    required String deviceId,
    required String peerPublicKey,
    String? certFingerprint,
    Map<String, List<String>> lanAddrsBySubnet =
        const <String, List<String>>{},
    String? irohEndpointId,
    String? irohRelayUrl,
    this.revocationEpoch = 0,
    required DateTime trustedAt,
  }) : nodeId = nodeId.trim(),
       deviceId = deviceId.trim(),
       peerPublicKey = peerPublicKey.trim(),
       certFingerprint = _asNullableTrimmedString(certFingerprint),
       lanAddrsBySubnet = _freezeSubnetMap(lanAddrsBySubnet),
       irohEndpointId = _asNullableTrimmedString(irohEndpointId),
       irohRelayUrl = _asNullableTrimmedString(irohRelayUrl),
       trustedAt = trustedAt.toUtc();

  factory PeerTrustRecord.fromJson(Map<String, Object?> json) {
    final rawSubnets = _asJsonMap(json['lanAddrsBySubnet']);
    final subnets = <String, List<String>>{};
    for (final entry in rawSubnets.entries) {
      final subnetKey = entry.key.trim();
      if (subnetKey.isEmpty) continue;
      final addrs = _asTrimmedStringList(entry.value);
      if (addrs.isNotEmpty) {
        subnets[subnetKey] = addrs;
      }
    }
    return PeerTrustRecord(
      nodeId: _asString(json['nodeId']),
      deviceId: _asString(json['deviceId']),
      peerPublicKey: _asString(json['peerPublicKey']),
      certFingerprint: _asNullableTrimmedString(json['certFingerprint']),
      lanAddrsBySubnet: subnets,
      irohEndpointId: _asNullableTrimmedString(json['irohEndpointId']),
      irohRelayUrl: _asNullableTrimmedString(json['irohRelayUrl']),
      revocationEpoch: _asInt(json['revocationEpoch']),
      trustedAt:
          _parseUtcDateTime(json['trustedAt']) ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }

  static Map<String, List<String>> _freezeSubnetMap(
    Map<String, List<String>> input,
  ) {
    if (input.isEmpty) return const <String, List<String>>{};
    final out = <String, List<String>>{};
    for (final entry in input.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) continue;
      final addrs = _dedupeTrimmedStrings(entry.value);
      if (addrs.isNotEmpty) {
        out[key] = addrs;
      }
    }
    return Map<String, List<String>>.unmodifiable(out);
  }

  /// Logical Polyglot node identifier advertised by the peer.
  final String nodeId;

  /// Paired device identifier from the authoritative `polyglot-server` ledger.
  final String deviceId;

  /// Peer's persistent Ed25519 public key (canonical hex or base64url string).
  final String peerPublicKey;

  /// Optional pinned SHA-256 fingerprint of the peer's direct TLS certificate.
  final String? certFingerprint;

  /// Bounded historical LAN addresses grouped by local network/subnet key
  /// (most-recently-observed address first within each subnet).
  final Map<String, List<String>> lanAddrsBySubnet;

  /// Optional iroh P2P endpoint identifier for this peer.
  final String? irohEndpointId;

  /// Optional self-hosted `iroh-relay` HTTPS URL advertised by this peer.
  final String? irohRelayUrl;

  /// Monotonic server revocation epoch at which this trust entry was minted or
  /// refreshed.
  final int revocationEpoch;

  /// UTC timestamp when this peer record was established or last refreshed.
  final DateTime trustedAt;

  /// Returns cached LAN endpoints for [subnetKey], or an empty list if none.
  List<String> lanAddrsForSubnet(String subnetKey) =>
      lanAddrsBySubnet[subnetKey.trim()] ?? const <String>[];

  /// Returns all unique cached LAN endpoints across all remembered subnets.
  List<String> get allLanAddrs {
    if (lanAddrsBySubnet.isEmpty) return const <String>[];
    final seen = <String>{};
    for (final addrs in lanAddrsBySubnet.values) {
      seen.addAll(addrs);
    }
    return List<String>.unmodifiable(seen);
  }

  /// Projects this trust record into [PeerDirectHints], preferring endpoints
  /// cached under [subnetKey] when provided.
  PeerDirectHints toDirectHints({String? subnetKey}) {
    final trimmedSubnet = subnetKey?.trim();
    final addrs = (trimmedSubnet != null && trimmedSubnet.isNotEmpty)
        ? lanAddrsForSubnet(trimmedSubnet)
        : allLanAddrs;
    return PeerDirectHints(
      lanAddrs: addrs,
      irohEndpointId: irohEndpointId,
      irohRelayUrl: irohRelayUrl,
      certFingerprint: certFingerprint,
    );
  }

  PeerTrustRecord copyWith({
    String? nodeId,
    String? deviceId,
    String? peerPublicKey,
    String? certFingerprint,
    Map<String, List<String>>? lanAddrsBySubnet,
    String? irohEndpointId,
    String? irohRelayUrl,
    int? revocationEpoch,
    DateTime? trustedAt,
  }) => PeerTrustRecord(
    nodeId: nodeId ?? this.nodeId,
    deviceId: deviceId ?? this.deviceId,
    peerPublicKey: peerPublicKey ?? this.peerPublicKey,
    certFingerprint: certFingerprint ?? this.certFingerprint,
    lanAddrsBySubnet: lanAddrsBySubnet ?? this.lanAddrsBySubnet,
    irohEndpointId: irohEndpointId ?? this.irohEndpointId,
    irohRelayUrl: irohRelayUrl ?? this.irohRelayUrl,
    revocationEpoch: revocationEpoch ?? this.revocationEpoch,
    trustedAt: trustedAt ?? this.trustedAt,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'nodeId': nodeId,
    'deviceId': deviceId,
    'peerPublicKey': peerPublicKey,
    if (certFingerprint != null) 'certFingerprint': certFingerprint,
    if (lanAddrsBySubnet.isNotEmpty) 'lanAddrsBySubnet': lanAddrsBySubnet,
    if (irohEndpointId != null) 'irohEndpointId': irohEndpointId,
    if (irohRelayUrl != null) 'irohRelayUrl': irohRelayUrl,
    'revocationEpoch': revocationEpoch,
    'trustedAt': trustedAt.toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PeerTrustRecord &&
          nodeId == other.nodeId &&
          deviceId == other.deviceId &&
          peerPublicKey == other.peerPublicKey &&
          certFingerprint == other.certFingerprint &&
          _subnetMapEquals(lanAddrsBySubnet, other.lanAddrsBySubnet) &&
          irohEndpointId == other.irohEndpointId &&
          irohRelayUrl == other.irohRelayUrl &&
          revocationEpoch == other.revocationEpoch &&
          trustedAt == other.trustedAt;

  @override
  int get hashCode => Object.hash(
    nodeId,
    deviceId,
    peerPublicKey,
    certFingerprint,
    irohEndpointId,
    irohRelayUrl,
    revocationEpoch,
    trustedAt,
  );
}

/// Bounded, JSON-serializable offline peer trust anchor cache (`PLG-41`).
///
/// Maintains dual O(1) lookup indices (`nodeId` and `peerPublicKey`), enforces
/// monotonic [revocationEpoch] pruning, and bounds memory growth across peers,
/// remembered Wi-Fi subnets, and per-subnet LAN addresses (`ADR 0015`).
final class PeerTrustCache {
  PeerTrustCache({
    this.maxPeers = defaultMaxPeers,
    this.maxSubnetsPerPeer = defaultMaxSubnetsPerPeer,
    this.maxAddrsPerSubnet = defaultMaxAddrsPerSubnet,
    int revocationEpoch = 0,
  }) : assert(maxPeers > 0),
       assert(maxSubnetsPerPeer > 0),
       assert(maxAddrsPerSubnet > 0),
       _revocationEpoch = revocationEpoch < 0 ? 0 : revocationEpoch;

  factory PeerTrustCache.fromJson(
    Map<String, Object?> json, {
    int maxPeers = defaultMaxPeers,
    int maxSubnetsPerPeer = defaultMaxSubnetsPerPeer,
    int maxAddrsPerSubnet = defaultMaxAddrsPerSubnet,
  }) {
    final epoch = _asInt(json['revocationEpoch']);
    final cache = PeerTrustCache(
      maxPeers: maxPeers,
      maxSubnetsPerPeer: maxSubnetsPerPeer,
      maxAddrsPerSubnet: maxAddrsPerSubnet,
      revocationEpoch: epoch,
    );
    final rawRecords = json['records'];
    if (rawRecords is List) {
      for (final item in rawRecords) {
        if (item is! Map) continue;
        final record = PeerTrustRecord.fromJson(_asJsonMap(item));
        if (record.nodeId.isEmpty || record.peerPublicKey.isEmpty) continue;
        cache._insertRecordUnchecked(record);
        if (record.revocationEpoch > cache._revocationEpoch) {
          cache._revocationEpoch = record.revocationEpoch;
        }
      }
    }
    return cache;
  }

  factory PeerTrustCache.decodeJson(
    String rawJson, {
    int maxPeers = defaultMaxPeers,
    int maxSubnetsPerPeer = defaultMaxSubnetsPerPeer,
    int maxAddrsPerSubnet = defaultMaxAddrsPerSubnet,
  }) {
    final decoded = jsonDecode(rawJson);
    return PeerTrustCache.fromJson(
      _asJsonMap(decoded),
      maxPeers: maxPeers,
      maxSubnetsPerPeer: maxSubnetsPerPeer,
      maxAddrsPerSubnet: maxAddrsPerSubnet,
    );
  }

  /// Hard memory ceiling on paired peers cached locally (ADR 0015).
  static const int defaultMaxPeers = 128;

  /// Hard memory ceiling on remembered network/subnet buckets per peer.
  static const int defaultMaxSubnetsPerPeer = 16;

  /// Hard memory ceiling on cached LAN endpoint addresses per subnet bucket.
  static const int defaultMaxAddrsPerSubnet = 8;

  final int maxPeers;
  final int maxSubnetsPerPeer;
  final int maxAddrsPerSubnet;

  final LinkedHashMap<String, PeerTrustRecord> _byNodeId =
      LinkedHashMap<String, PeerTrustRecord>();
  final Map<String, String> _nodeIdByPublicKey = <String, String>{};
  int _revocationEpoch;

  /// Highest revocation epoch applied to this cache.
  int get revocationEpoch => _revocationEpoch;

  /// Number of currently trusted peers in the cache.
  int get length => _byNodeId.length;

  bool get isEmpty => _byNodeId.isEmpty;

  bool get isNotEmpty => _byNodeId.isNotEmpty;

  /// Snapshot of all currently trusted peer records.
  List<PeerTrustRecord> get records =>
      List<PeerTrustRecord>.unmodifiable(_byNodeId.values);

  /// Inserts or replaces a trusted [record], keeping both `nodeId` and
  /// `peerPublicKey` indices consistent and enforcing bounded subnet/peer caps.
  ///
  /// Enforces monotonic [revocationEpoch]: returns `false` without mutating the
  /// cache if `record.revocationEpoch` is strictly lower than this cache's
  /// [revocationEpoch] (preventing stale responses from resurrecting revoked
  /// peers) or lower than an existing record's `revocationEpoch` for the same
  /// `nodeId` (preventing key-rotation downgrade).
  bool upsert(PeerTrustRecord record) {
    if (record.nodeId.isEmpty) {
      throw ArgumentError.value(record.nodeId, 'record.nodeId', 'Cannot be empty.');
    }
    if (record.peerPublicKey.isEmpty) {
      throw ArgumentError.value(
        record.peerPublicKey,
        'record.peerPublicKey',
        'Cannot be empty.',
      );
    }

    if (record.revocationEpoch < _revocationEpoch) {
      return false;
    }
    final existingCurrent = _byNodeId[record.nodeId];
    if (existingCurrent != null &&
        record.revocationEpoch < existingCurrent.revocationEpoch) {
      return false;
    }

    _insertRecordUnchecked(record);
    if (record.revocationEpoch > _revocationEpoch) {
      _revocationEpoch = record.revocationEpoch;
    }
    return true;
  }

  void _insertRecordUnchecked(PeerTrustRecord record) {
    final boundedSubnets = _boundSubnets(record.lanAddrsBySubnet);
    final normalized = record.copyWith(lanAddrsBySubnet: boundedSubnets);

    final existing = _byNodeId.remove(normalized.nodeId);
    if (existing != null) {
      final mappedNode = _nodeIdByPublicKey[existing.peerPublicKey];
      if (mappedNode == existing.nodeId) {
        _nodeIdByPublicKey.remove(existing.peerPublicKey);
      }
    }

    final previousOwnerNodeId = _nodeIdByPublicKey[normalized.peerPublicKey];
    if (previousOwnerNodeId != null &&
        previousOwnerNodeId != normalized.nodeId) {
      _byNodeId.remove(previousOwnerNodeId);
    }

    _byNodeId[normalized.nodeId] = normalized;
    _nodeIdByPublicKey[normalized.peerPublicKey] = normalized.nodeId;

    while (_byNodeId.length > maxPeers) {
      final oldestKey = _byNodeId.keys.first;
      final evicted = _byNodeId.remove(oldestKey);
      if (evicted != null &&
          _nodeIdByPublicKey[evicted.peerPublicKey] == evicted.nodeId) {
        _nodeIdByPublicKey.remove(evicted.peerPublicKey);
      }
    }
  }

  /// Looks up a trusted peer by [nodeId].
  PeerTrustRecord? byNodeId(String nodeId) => _byNodeId[nodeId.trim()];

  /// Looks up a trusted peer by its Ed25519 [peerPublicKey].
  PeerTrustRecord? byPublicKey(String peerPublicKey) {
    final nodeId = _nodeIdByPublicKey[peerPublicKey.trim()];
    if (nodeId == null) return null;
    return _byNodeId[nodeId];
  }

  /// Returns `true` iff [peerPublicKey] currently belongs to a trusted,
  /// non-revoked peer in this cache.
  bool isPublicKeyTrusted(String peerPublicKey) =>
      byPublicKey(peerPublicKey) != null;

  /// Immediately revokes trust for [nodeId] and removes its key index entry.
  ///
  /// Returns `true` if a matching record was removed.
  bool revokeByNodeId(String nodeId, {int? revocationEpoch}) {
    if (revocationEpoch != null && revocationEpoch > _revocationEpoch) {
      _revocationEpoch = revocationEpoch;
    }
    final removed = _byNodeId.remove(nodeId.trim());
    if (removed == null) return false;
    if (_nodeIdByPublicKey[removed.peerPublicKey] == removed.nodeId) {
      _nodeIdByPublicKey.remove(removed.peerPublicKey);
    }
    return true;
  }

  /// Immediately revokes trust for all records bound to [deviceId].
  ///
  /// Returns `true` if at least one matching record was removed.
  bool revokeByDeviceId(String deviceId, {int? revocationEpoch}) {
    if (revocationEpoch != null && revocationEpoch > _revocationEpoch) {
      _revocationEpoch = revocationEpoch;
    }
    final target = deviceId.trim();
    if (target.isEmpty) return false;
    final matchingNodeIds = <String>[
      for (final record in _byNodeId.values)
        if (record.deviceId == target) record.nodeId,
    ];
    if (matchingNodeIds.isEmpty) return false;
    for (final nodeId in matchingNodeIds) {
      revokeByNodeId(nodeId);
    }
    return true;
  }

  /// Applies an authoritative revocation list stamped with [revocationEpoch].
  ///
  /// Stale revocation lists whose [revocationEpoch] is strictly lower than
  /// [this.revocationEpoch] are ignored to prevent rollback attacks. Returns
  /// the number of cached peer records removed.
  int applyRevocationList({
    Iterable<String> revokedNodeIds = const <String>[],
    Iterable<String> revokedDeviceIds = const <String>[],
    Iterable<String> revokedPublicKeys = const <String>[],
    required int revocationEpoch,
  }) {
    if (revocationEpoch < _revocationEpoch) {
      return 0;
    }
    _revocationEpoch = revocationEpoch;

    final nodeSet = revokedNodeIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
    final deviceSet = revokedDeviceIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
    final keySet = revokedPublicKeys
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();

    final toRemove = <String>[];
    for (final record in _byNodeId.values) {
      if (nodeSet.contains(record.nodeId) ||
          deviceSet.contains(record.deviceId) ||
          keySet.contains(record.peerPublicKey)) {
        toRemove.add(record.nodeId);
      }
    }
    for (final nodeId in toRemove) {
      revokeByNodeId(nodeId);
    }
    return toRemove.length;
  }

  /// Records a newly observed LAN endpoint [addr] for [nodeId] under
  /// [subnetKey], moving both the address and subnet to MRU position while
  /// enforcing [maxAddrsPerSubnet] and [maxSubnetsPerPeer].
  ///
  /// Returns `false` if [nodeId] is not trusted or inputs are empty.
  bool recordLanAddr({
    required String nodeId,
    required String subnetKey,
    required String addr,
  }) {
    final trimmedNodeId = nodeId.trim();
    final trimmedSubnet = subnetKey.trim();
    final trimmedAddr = addr.trim();
    if (trimmedNodeId.isEmpty || trimmedSubnet.isEmpty || trimmedAddr.isEmpty) {
      return false;
    }
    final existing = _byNodeId[trimmedNodeId];
    if (existing == null) return false;

    final nextSubnets = <String, List<String>>{};
    for (final entry in existing.lanAddrsBySubnet.entries) {
      if (entry.key == trimmedSubnet) continue;
      nextSubnets[entry.key] = List<String>.of(entry.value);
    }
    final currentAddrs = existing.lanAddrsBySubnet[trimmedSubnet] ?? const <String>[];
    final updatedAddrs = <String>[
      trimmedAddr,
      for (final item in currentAddrs)
        if (item != trimmedAddr) item,
    ];
    if (updatedAddrs.length > maxAddrsPerSubnet) {
      updatedAddrs.removeRange(maxAddrsPerSubnet, updatedAddrs.length);
    }
    nextSubnets[trimmedSubnet] = List<String>.unmodifiable(updatedAddrs);
    while (nextSubnets.length > maxSubnetsPerPeer) {
      nextSubnets.remove(nextSubnets.keys.first);
    }

    final updated = existing.copyWith(lanAddrsBySubnet: nextSubnets);
    _byNodeId.remove(trimmedNodeId);
    _byNodeId[trimmedNodeId] = updated;
    return true;
  }

  /// Removes all cached peer trust records while preserving [revocationEpoch].
  void clear() {
    _byNodeId.clear();
    _nodeIdByPublicKey.clear();
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'revocationEpoch': _revocationEpoch,
    'records': <Map<String, Object?>>[
      for (final record in _byNodeId.values) record.toJson(),
    ],
  };

  String encodeJson() => jsonEncode(toJson());

  Map<String, List<String>> _boundSubnets(Map<String, List<String>> raw) {
    if (raw.isEmpty) return const <String, List<String>>{};
    final bounded = <String, List<String>>{};
    for (final entry in raw.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) continue;
      final deduped = _dedupeTrimmedStrings(entry.value);
      if (deduped.isEmpty) continue;
      bounded.remove(key);
      bounded[key] = deduped.length > maxAddrsPerSubnet
          ? List<String>.unmodifiable(deduped.take(maxAddrsPerSubnet))
          : deduped;
      while (bounded.length > maxSubnetsPerPeer) {
        bounded.remove(bounded.keys.first);
      }
    }
    return bounded;
  }
}
