import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart' show PolyglotHttpClient;

import '../../infra/desktop_peer_identity_store.dart';
import '../../infra/hub_protocol.dart';
import '../app_settings.dart';

/// Persistence port for [DesktopPeerTrustSync]'s local [PeerTrustCache]
/// (`PLG-41`).
abstract interface class PeerTrustCacheStore {
  Future<PeerTrustCache?> load();

  Future<void> save(PeerTrustCache cache);

  Future<void> clear();
}

/// Pure in-memory [PeerTrustCacheStore] for deterministic unit tests.
final class MemoryPeerTrustCacheStore implements PeerTrustCacheStore {
  String? _encoded;

  @override
  Future<PeerTrustCache?> load() async {
    final raw = _encoded;
    if (raw == null || raw.isEmpty) return null;
    return PeerTrustCache.decodeJson(raw);
  }

  @override
  Future<void> save(PeerTrustCache cache) async {
    _encoded = cache.encodeJson();
  }

  @override
  Future<void> clear() async {
    _encoded = null;
  }
}

/// File-backed [PeerTrustCacheStore] persisting JSON atomically on Desktop with
/// serialized writes and unique temporary filenames to eliminate concurrent
/// `.tmp` collisions (`PLG-41`).
final class FilePeerTrustCacheStore implements PeerTrustCacheStore {
  FilePeerTrustCacheStore({required this.filePath});

  final String filePath;

  Future<void> _writeChain = Future<void>.value();
  int _tmpSeq = 0;

  @override
  Future<PeerTrustCache?> load() async {
    final file = File(filePath);
    if (!await file.exists()) return null;
    final raw = await file.readAsString();
    if (raw.trim().isEmpty) return null;
    try {
      return PeerTrustCache.decodeJson(raw);
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> save(PeerTrustCache cache) {
    final encoded = cache.encodeJson();
    return _enqueueWrite(() async {
      final file = File(filePath);
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final tmp = File(
        '${file.path}.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}.${++_tmpSeq}',
      );
      try {
        await tmp.writeAsString(encoded, flush: true);
        if (Platform.isWindows && await file.exists()) {
          try {
            await tmp.rename(file.path);
          } on FileSystemException {
            await file.delete();
            await tmp.rename(file.path);
          }
        } else {
          await tmp.rename(file.path);
        }
      } catch (_) {
        try {
          if (await tmp.exists()) {
            await tmp.delete();
          }
        } catch (_) {
          // Best-effort temp file cleanup.
        }
        rethrow;
      }
    });
  }

  @override
  Future<void> clear() => _enqueueWrite(() async {
    final file = File(filePath);
    if (await file.exists()) {
      await file.delete();
    }
  });

  Future<void> _enqueueWrite(Future<void> Function() action) {
    final next = _writeChain.then<void>(
      (_) => action(),
      onError: (Object _, StackTrace _) => action(),
    );
    _writeChain = next.catchError((Object _, StackTrace _) {});
    return next;
  }
}

/// Minimal HTTP response tuple used by [PeerTrustHttpExecutor].
final class PeerTrustHttpResponse {
  const PeerTrustHttpResponse({
    required this.statusCode,
    required this.body,
    this.isValidJsonObject = true,
  });

  final int statusCode;
  final Map<String, Object?> body;

  /// Whether the HTTP response body decoded cleanly into a JSON object.
  ///
  /// Non-JSON HTTP 200 responses (for example, captive portal HTML interstitials)
  /// set this to `false` so callers fail closed instead of misinterpreting an
  /// empty map as an authoritative empty peer list (`PLG-41`).
  final bool isValidJsonObject;
}

/// Injectable HTTP executor for [DesktopPeerTrustSync] so unit tests can mock
/// `PUT /v1/devices/me/peer-key` and `GET /v1/devices/trusted-peers` without
/// external network calls.
typedef PeerTrustHttpExecutor = Future<PeerTrustHttpResponse> Function({
  required String method,
  required Uri uri,
  required String bearerToken,
  Map<String, Object?>? body,
});

enum PeerKeyPublishStatus { published, unsupported, skipped, failed }

enum TrustedPeersSyncStatus { synced, unsupported, staleIgnored, failed }

final class PeerKeyPublishResult {
  const PeerKeyPublishResult({
    required this.status,
    this.publicKeyHex,
    this.httpStatusCode,
    this.error,
  });

  final PeerKeyPublishStatus status;
  final String? publicKeyHex;
  final int? httpStatusCode;
  final String? error;
}

final class TrustedPeersSyncResult {
  const TrustedPeersSyncResult({
    required this.status,
    required this.revocationEpoch,
    this.syncedPeerCount = 0,
    this.revokedCount = 0,
    this.httpStatusCode,
    this.error,
  });

  final TrustedPeersSyncStatus status;
  final int revocationEpoch;
  final int syncedPeerCount;
  final int revokedCount;
  final int? httpStatusCode;
  final String? error;
}

final class DesktopPeerSyncSummary {
  const DesktopPeerSyncSummary({
    required this.publishResult,
    required this.trustedPeersResult,
  });

  final PeerKeyPublishResult publishResult;
  final TrustedPeersSyncResult trustedPeersResult;
}

/// Coordinates Desktop Ed25519 peer public key registration
/// (`PUT /v1/devices/me/peer-key`) and monotonic [PeerTrustCache]
/// synchronization (`GET /v1/devices/trusted-peers`) against `polyglot-server`
/// (`PLG-41`).
///
/// Legacy servers returning HTTP `404` or `405` degrade gracefully without
/// surfacing connection errors. Non-JSON or schema-invalid `200` responses
/// (such as hotel/corporate captive portals) fail closed without modifying or
/// wiping cached offline trust anchors.
final class DesktopPeerTrustSync {
  DesktopPeerTrustSync({
    required this.identityStore,
    PeerTrustCache? cache,
    PeerTrustCacheStore? cacheStore,
    this._httpExecutor,
    this.requestTimeout = defaultRequestTimeout,
    this.onLog,
    DateTime Function()? clock,
  }) : _cache = cache ?? PeerTrustCache(),
       _cacheStore = cacheStore ?? MemoryPeerTrustCacheStore(),
       _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Bounded HTTP timeout for background peer-key and trust-cache sync calls
  /// matching `HubRelayClient.requestTimeout`.
  static const Duration defaultRequestTimeout = Duration(seconds: 12);

  final DesktopPeerIdentityStore identityStore;
  final PeerTrustCacheStore _cacheStore;
  final PeerTrustHttpExecutor? _httpExecutor;
  final Duration requestTimeout;
  final void Function(String message)? onLog;
  final DateTime Function() _clock;

  PeerTrustCache _cache;
  bool _cacheLoaded = false;
  Future<void>? _inflightLoad;
  int _resetGeneration = 0;

  /// Current in-memory offline-verifiable [PeerTrustCache].
  PeerTrustCache get cache => _cache;

  /// Current local Ed25519 public key hex if already loaded, or `null`.
  String? get cachedLocalPublicKeyHex =>
      identityStore.cachedIdentity?.publicKeyHex;

  /// Loads any previously persisted [PeerTrustCache] from [PeerTrustCacheStore]
  /// using single-flight deduplication.
  ///
  /// Concurrent cold-start callers share the same in-flight load future; if
  /// `load()` fails, `_cacheLoaded` remains `false` so later callers can retry.
  Future<void> ensureCacheLoaded() {
    if (_cacheLoaded) return Future<void>.value();
    final inflight = _inflightLoad;
    if (inflight != null) return inflight;
    final gen = _resetGeneration;
    final future = _loadPersistedCacheInternal(gen);
    _inflightLoad = future;
    return future.whenComplete(() {
      if (identical(_inflightLoad, future)) {
        _inflightLoad = null;
      }
    });
  }

  Future<void> _loadPersistedCacheInternal(int expectedGeneration) async {
    final loaded = await _cacheStore.load();
    if (_resetGeneration != expectedGeneration) return;
    if (loaded != null) {
      if (_cache.isEmpty && _cache.revocationEpoch == 0) {
        _cache = loaded;
      } else {
        if (loaded.revocationEpoch > _cache.revocationEpoch) {
          _cache.applyRevocationList(revocationEpoch: loaded.revocationEpoch);
        }
        for (final rec in loaded.records) {
          if (_cache.byNodeId(rec.nodeId) == null) {
            _cache.upsert(rec);
          }
        }
      }
    }
    _cacheLoaded = true;
  }

  /// Clears all cached trusted peers, resets monotonic `revocationEpoch` back
  /// to `0`, and wipes persisted disk state (used on `unpair()` so a former
  /// tenant's trust anchors and revocation epoch never leak into a new pairing).
  Future<void> resetAll() async {
    _resetGeneration += 1;
    _inflightLoad = null;
    _cache = PeerTrustCache(revocationEpoch: 0);
    _cacheLoaded = true;
    await _cacheStore.clear();
  }

  /// Publishes this desktop's persistent Ed25519 public key with canonical
  /// Proof-of-Possession signature via `PUT /v1/devices/me/peer-key`.
  Future<PeerKeyPublishResult> publishLocalPeerKey({
    required Uri baseUri,
    required String token,
    required String deviceId,
    String? certFingerprint,
  }) async {
    final trimmedDeviceId = deviceId.trim();
    if (trimmedDeviceId.isEmpty || token.trim().isEmpty) {
      return const PeerKeyPublishResult(
        status: PeerKeyPublishStatus.skipped,
        error: 'Missing deviceId or bearer token.',
      );
    }

    final identity = await identityStore.loadOrCreate();
    final proofHex = identity.signPeerKeyProof(deviceId: trimmedDeviceId);
    final uri = resolveHubEndpoint(baseUri, '/v1/devices/me/peer-key');
    final trimmedFp = certFingerprint?.trim();

    try {
      final resp = await _executeJson(
        method: 'PUT',
        uri: uri,
        bearerToken: token,
        body: <String, Object?>{
          'peerPublicKey': identity.publicKeyHex,
          'peerKeyProof': proofHex,
          if (trimmedFp != null && trimmedFp.isNotEmpty)
            'certFingerprint': trimmedFp,
        },
      );
      if (resp.statusCode == HttpStatus.notFound ||
          resp.statusCode == HttpStatus.methodNotAllowed) {
        onLog?.call(
          'Server at ${baseUri.authority} does not expose /v1/devices/me/peer-key '
          '(HTTP ${resp.statusCode}); continuing in legacy relay mode.',
        );
        return PeerKeyPublishResult(
          status: PeerKeyPublishStatus.unsupported,
          publicKeyHex: identity.publicKeyHex,
          httpStatusCode: resp.statusCode,
        );
      }
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        if (!resp.isValidJsonObject || resp.body['ok'] == false) {
          const errMsg =
              'Unexpected non-JSON or rejected response from PUT /v1/devices/me/peer-key.';
          onLog?.call(errMsg);
          return PeerKeyPublishResult(
            status: PeerKeyPublishStatus.failed,
            publicKeyHex: identity.publicKeyHex,
            httpStatusCode: resp.statusCode,
            error: errMsg,
          );
        }
        return PeerKeyPublishResult(
          status: PeerKeyPublishStatus.published,
          publicKeyHex: identity.publicKeyHex,
          httpStatusCode: resp.statusCode,
        );
      }
      final errMsg =
          (resp.body['error'] as String?) ??
          'PUT /v1/devices/me/peer-key failed (HTTP ${resp.statusCode})';
      onLog?.call('Peer public key registration failed: $errMsg');
      return PeerKeyPublishResult(
        status: PeerKeyPublishStatus.failed,
        publicKeyHex: identity.publicKeyHex,
        httpStatusCode: resp.statusCode,
        error: errMsg,
      );
    } catch (err) {
      onLog?.call('Peer public key registration error: $err');
      return PeerKeyPublishResult(
        status: PeerKeyPublishStatus.failed,
        publicKeyHex: identity.publicKeyHex,
        error: err.toString(),
      );
    }
  }

  /// Synchronizes active same-tenant peer Ed25519 keys via
  /// `GET /v1/devices/trusted-peers`, pruning any devices no longer returned
  /// once [revocationEpoch] advances monotonically.
  Future<TrustedPeersSyncResult> syncTrustedPeers({
    required Uri baseUri,
    required String token,
    String? localDeviceId,
  }) async {
    try {
      await ensureCacheLoaded();
    } catch (err) {
      onLog?.call('Failed to load persisted peer trust cache before sync: $err');
    }
    if (token.trim().isEmpty) {
      return TrustedPeersSyncResult(
        status: TrustedPeersSyncStatus.failed,
        revocationEpoch: _cache.revocationEpoch,
        error: 'Missing bearer token.',
      );
    }

    final startGen = _resetGeneration;
    final uri = resolveHubEndpoint(baseUri, '/v1/devices/trusted-peers');
    try {
      final resp = await _executeJson(
        method: 'GET',
        uri: uri,
        bearerToken: token,
      );
      if (_resetGeneration != startGen) {
        return TrustedPeersSyncResult(
          status: TrustedPeersSyncStatus.staleIgnored,
          revocationEpoch: _cache.revocationEpoch,
          httpStatusCode: resp.statusCode,
        );
      }
      if (resp.statusCode == HttpStatus.notFound ||
          resp.statusCode == HttpStatus.methodNotAllowed) {
        onLog?.call(
          'Server at ${baseUri.authority} does not expose /v1/devices/trusted-peers '
          '(HTTP ${resp.statusCode}); keeping cached peer trust anchors.',
        );
        return TrustedPeersSyncResult(
          status: TrustedPeersSyncStatus.unsupported,
          revocationEpoch: _cache.revocationEpoch,
          httpStatusCode: resp.statusCode,
        );
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final errMsg =
            (resp.body['error'] as String?) ??
            'GET /v1/devices/trusted-peers failed (HTTP ${resp.statusCode})';
        onLog?.call('Trusted peers sync failed: $errMsg');
        return TrustedPeersSyncResult(
          status: TrustedPeersSyncStatus.failed,
          revocationEpoch: _cache.revocationEpoch,
          httpStatusCode: resp.statusCode,
          error: errMsg,
        );
      }

      // Strict fail-closed schema validation: reject captive portal HTML 200s
      // or malformed JSON payloads BEFORE mutating or wiping `_cache`.
      final rawEpoch = resp.body['revocationEpoch'];
      final rawPeers = resp.body['peers'];
      final hasValidEpoch =
          rawEpoch is int ||
          (rawEpoch is num &&
              rawEpoch.isFinite &&
              rawEpoch == rawEpoch.truncateToDouble());
      final serverEpoch = hasValidEpoch ? (rawEpoch as num).toInt() : -1;
      if (!resp.isValidJsonObject ||
          resp.body['ok'] == false ||
          rawPeers is! List ||
          serverEpoch < 0) {
        const errMsg =
            'Rejected malformed or non-JSON /v1/devices/trusted-peers response; '
            'preserving existing offline peer trust cache.';
        onLog?.call(errMsg);
        return TrustedPeersSyncResult(
          status: TrustedPeersSyncStatus.failed,
          revocationEpoch: _cache.revocationEpoch,
          httpStatusCode: resp.statusCode,
          error: errMsg,
        );
      }

      if (serverEpoch < _cache.revocationEpoch) {
        onLog?.call(
          'Ignored stale trusted-peers snapshot (serverEpoch=$serverEpoch < '
          'localEpoch=${_cache.revocationEpoch}).',
        );
        return TrustedPeersSyncResult(
          status: TrustedPeersSyncStatus.staleIgnored,
          revocationEpoch: _cache.revocationEpoch,
          httpStatusCode: resp.statusCode,
        );
      }

      final parsedPeers = <_ServerTrustedPeer>[];
      final activeDeviceIds = <String>{};
      for (final item in rawPeers) {
        if (item is! Map) continue;
        final map = item.map((k, v) => MapEntry(k.toString(), v));
        final devId = (map['deviceId'] as String?)?.trim() ?? '';
        final pubKey = (map['peerPublicKey'] as String?)?.trim() ?? '';
        if (devId.isEmpty || pubKey.isEmpty) continue;
        if (DesktopPeerIdentity.tryDecodeValidatedPublicKeyHex(pubKey) ==
            null) {
          onLog?.call(
            'Skipped trusted peer "$devId" with invalid or small-order Ed25519 public key.',
          );
          continue;
        }
        final certFp = (map['certFingerprint'] as String?)?.trim();
        activeDeviceIds.add(devId);
        parsedPeers.add(
          _ServerTrustedPeer(
            deviceId: devId,
            peerPublicKey: pubKey,
            certFingerprint:
                (certFp != null && certFp.isNotEmpty) ? certFp : null,
          ),
        );
      }

      // Prune any cached peers absent from the authoritative active peer list
      // while advancing `_cache.revocationEpoch` monotonically.
      final revokedDeviceIds = <String>[
        for (final record in _cache.records)
          if (record.deviceId.isNotEmpty &&
              !activeDeviceIds.contains(record.deviceId))
            record.deviceId,
      ];
      final revokedCount = _cache.applyRevocationList(
        revokedDeviceIds: revokedDeviceIds,
        revocationEpoch: serverEpoch,
      );

      final now = _clock();
      var syncedCount = 0;
      for (final peer in parsedPeers) {
        final existing = _cache.byNodeId(peer.deviceId);
        final keyUnchanged =
            existing != null && existing.peerPublicKey == peer.peerPublicKey;
        final upserted = _cache.upsert(
          PeerTrustRecord(
            nodeId: peer.deviceId,
            deviceId: peer.deviceId,
            peerPublicKey: peer.peerPublicKey,
            certFingerprint:
                peer.certFingerprint ??
                (keyUnchanged ? existing.certFingerprint : null),
            lanAddrsBySubnet: keyUnchanged
                ? existing.lanAddrsBySubnet
                : const <String, List<String>>{},
            irohEndpointId: keyUnchanged ? existing.irohEndpointId : null,
            irohRelayUrl: keyUnchanged ? existing.irohRelayUrl : null,
            revocationEpoch: serverEpoch,
            trustedAt: now,
          ),
        );
        if (upserted) syncedCount += 1;
      }

      await _cacheStore.save(_cache);
      return TrustedPeersSyncResult(
        status: TrustedPeersSyncStatus.synced,
        revocationEpoch: _cache.revocationEpoch,
        syncedPeerCount: syncedCount,
        revokedCount: revokedCount,
        httpStatusCode: resp.statusCode,
      );
    } catch (err) {
      onLog?.call('Trusted peers sync error: $err');
      return TrustedPeersSyncResult(
        status: TrustedPeersSyncStatus.failed,
        revocationEpoch: _cache.revocationEpoch,
        error: err.toString(),
      );
    }
  }

  /// Runs the full connect-time background identity & trust-cache sync:
  /// 1. Loads persisted [PeerTrustCache] if not yet loaded.
  /// 2. Registers/verifies local Ed25519 key via `PUT /v1/devices/me/peer-key`.
  /// 3. Refreshes trusted peers & monotonic `revocationEpoch` via
  ///    `GET /v1/devices/trusted-peers`.
  Future<DesktopPeerSyncSummary> syncOnConnect({
    required Uri baseUri,
    required String token,
    required String deviceId,
    String? certFingerprint,
  }) async {
    try {
      await ensureCacheLoaded();
    } catch (err) {
      onLog?.call('Failed to preload peer trust cache: $err');
    }
    final publish = await publishLocalPeerKey(
      baseUri: baseUri,
      token: token,
      deviceId: deviceId,
      certFingerprint: certFingerprint,
    );
    final trusted = await syncTrustedPeers(
      baseUri: baseUri,
      token: token,
      localDeviceId: deviceId,
    );
    return DesktopPeerSyncSummary(
      publishResult: publish,
      trustedPeersResult: trusted,
    );
  }

  /// Enriches ALREADY-trusted peers in [cache] with `directHints` advertised by
  /// `GET /v1/nodes` without ever promoting untrusted peers into the trust
  /// anchor store.
  Future<void> mergeNodeDirectoryHints(
    List<HubNodeInfo> nodes, {
    String? subnetKey,
  }) async {
    try {
      await ensureCacheLoaded();
    } catch (err) {
      onLog?.call('Failed to load peer trust cache before merging hints: $err');
      return;
    }
    var mutated = false;
    final effectiveSubnet =
        (subnetKey != null && subnetKey.trim().isNotEmpty)
            ? subnetKey.trim()
            : 'default';

    for (final node in nodes) {
      final hints = node.directHints;
      if (hints == null || hints.isEmpty) continue;
      final existing =
          _cache.byNodeId(node.nodeId) ??
          (node.deviceId.isNotEmpty ? _cache.byNodeId(node.deviceId) : null);
      if (existing == null) continue;
      final advertisedKey = node.peerPublicKey?.trim();
      if (advertisedKey != null &&
          advertisedKey.isNotEmpty &&
          advertisedKey != existing.peerPublicKey) {
        continue;
      }

      var updated = existing;
      if (hints.irohEndpointId != null &&
          hints.irohEndpointId != updated.irohEndpointId) {
        updated = updated.copyWith(irohEndpointId: hints.irohEndpointId);
      }
      final validatedRelayUrl = AppSettings.tryNormalizeIrohRelayUrl(
        hints.irohRelayUrl,
      );
      if (validatedRelayUrl != null &&
          validatedRelayUrl.isNotEmpty &&
          validatedRelayUrl != updated.irohRelayUrl) {
        updated = updated.copyWith(irohRelayUrl: validatedRelayUrl);
      }
      if (hints.certFingerprint != null &&
          updated.certFingerprint == null) {
        updated = updated.copyWith(certFingerprint: hints.certFingerprint);
      }
      if (updated != existing) {
        _cache.upsert(updated);
        mutated = true;
      }
      for (final addr in hints.lanAddrs.reversed) {
        if (_cache.recordLanAddr(
          nodeId: existing.nodeId,
          subnetKey: effectiveSubnet,
          addr: addr,
        )) {
          mutated = true;
        }
      }
    }

    if (mutated) {
      await _cacheStore.save(_cache);
    }
  }

  Future<PeerTrustHttpResponse> _executeJson({
    required String method,
    required Uri uri,
    required String bearerToken,
    Map<String, Object?>? body,
  }) async {
    final custom = _httpExecutor;
    if (custom != null) {
      return custom(
        method: method,
        uri: uri,
        bearerToken: bearerToken,
        body: body,
      );
    }
    final client = PolyglotHttpClient.create(connectionTimeout: requestTimeout);
    try {
      final req = await client.openUrl(method, uri).timeout(requestTimeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
      if (body != null) {
        req.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/json; charset=utf-8',
        );
        req.add(utf8.encode(jsonEncode(body)));
      }
      final resp = await req.close().timeout(requestTimeout);
      final raw = await utf8.decoder.bind(resp).join().timeout(requestTimeout);
      Map<String, Object?> parsed = const <String, Object?>{};
      var validJsonObject = false;
      if (raw.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            parsed = decoded.map((k, v) => MapEntry(k.toString(), v));
            validJsonObject = true;
          }
        } catch (_) {
          validJsonObject = false;
        }
      }
      return PeerTrustHttpResponse(
        statusCode: resp.statusCode,
        body: parsed,
        isValidJsonObject: validJsonObject,
      );
    } finally {
      client.close(force: true);
    }
  }
}

final class _ServerTrustedPeer {
  const _ServerTrustedPeer({
    required this.deviceId,
    required this.peerPublicKey,
    this.certFingerprint,
  });

  final String deviceId;
  final String peerPublicKey;
  final String? certFingerprint;
}
