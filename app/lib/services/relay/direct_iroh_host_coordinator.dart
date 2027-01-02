import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:polyglot_iroh_flutter/polyglot_iroh_flutter.dart';
import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart';

import '../../infra/desktop_peer_identity_store.dart';
import '../../infra/hub_protocol.dart';
import '../app_settings.dart';
import 'direct_lan_server.dart';
import 'host_peer_router.dart';
import 'relay_file_stream_uploader.dart';

/// Handler invoked when an authenticated inbound iroh peer uploads a raw binary
/// file chunk via `transfer_chunk_put` (`PLG-43`), matching
/// `DirectLanFileTransferChunkHandler` parity.
typedef DirectIrohFileTransferChunkHandler =
    Future<HubFileTransferChunkResult> Function({
      required String nodeId,
      required String transferId,
      required int offset,
      required Uint8List chunkBytes,
      required bool isLast,
      required String linkId,
    });

/// Desktop Host coordinator owning the local `iroh` QUIC P2P endpoint and
/// [IrohDirectPeerListener] lifecycle (`PLG-43`).
///
/// Architectural invariants:
/// - **Strict opt-in startup gate:** Binds only when Relay Host sharing is
///   enabled, a validated `https://` self-hosted `irohRelayUrl` is configured,
///   and [identityStore] has a loaded, non-zeroized Ed25519 identity.
/// - **1:1 Ed25519 identity reuse:** Binds `iroh` with the exact 32-byte seed
///   from [DesktopPeerIdentityStore] so `irohEndpointId == peerPublicKey`.
/// - **Zero public relay leakage:** Always binds with
///   `allowDefaultPublicRelays: false` and `customRelayUrl` set to the
///   validated self-hosted `iroh-relay`.
/// - **Full HostPeerRouter & binary data-plane parity:** Attaches authenticated
///   inbound control streams into [HostPeerRouter] and serves `file_raw_get` /
///   `transfer_chunk_put` through the exact same root containment and chunk
///   forwarding pipeline as `DirectLanServer`.
/// - **Live lifecycle reactivity:** Immediately kicks revoked peers via
///   [revokePeer] / [disconnectRevokedPeers], automatically rebinds on
///   [DesktopPeerIdentityStore.rotate] or `irohRelayUrl` changes, and tears
///   down cleanly on [stop] / [dispose].
final class DirectIrohHostCoordinator {
  DirectIrohHostCoordinator({
    required this.identityStore,
    required this.getTrustCache,
    required this.hostPeerRouter,
    required this.getLocalNodeId,
    IrohTransportBackend? backend,
    this.getAllowedFileRoots,
    this.resolveEntryAsset,
    this.onFileTransferChunk,
    this.onPeerAuthenticated,
    this.onPeerDisconnected,
    this.onHintsChanged,
    this.onLog,
    this.maxControlFrameBytes = kMaxIrohControlFrameBytes,
    this.maxBinaryHeaderBytes = kDefaultIrohBinaryHeaderMaxBytes,
    this.maxBinaryPayloadBytes = kDefaultIrohBinaryPayloadMaxBytes,
    this.maxConcurrentBinaryStreamsPerConnection =
        kDefaultIrohMaxConcurrentBinaryStreams,
    this.binaryStreamReadTimeout = kDefaultIrohBinaryStreamReadTimeout,
    this.controlStreamAcceptTimeout = kDefaultIrohControlStreamAcceptTimeout,
  }) : _backend = backend ?? IrohFlutterTransportBackend() {
    identityStore.addListener(_handleIdentityChanged);
  }

  /// Per-chunk raw binary upload ceiling (2 MiB), aligned with
  /// [DirectLanServer.maxUploadChunkBytes] and
  /// `HubClientTransport.maxUploadChunkBytes` to prevent large base64 JSON FFI
  /// spikes when forwarding chunks to `acpdEngineBridge` (`PLG-43`).
  static const int maxUploadChunkBytes = DirectLanServer.maxUploadChunkBytes;

  final DesktopPeerIdentityStore identityStore;
  final PeerTrustCache Function() getTrustCache;
  final HostPeerRouter hostPeerRouter;
  final String Function() getLocalNodeId;
  final IrohTransportBackend _backend;
  final Iterable<String> Function()? getAllowedFileRoots;
  final EntryAssetRawEntryResolver? resolveEntryAsset;
  final DirectIrohFileTransferChunkHandler? onFileTransferChunk;
  final void Function(String linkId, PeerTrustRecord peer)? onPeerAuthenticated;
  final void Function(String linkId)? onPeerDisconnected;
  final void Function()? onHintsChanged;
  final void Function(String message)? onLog;

  final int maxControlFrameBytes;
  final int maxBinaryHeaderBytes;
  final int maxBinaryPayloadBytes;
  final int maxConcurrentBinaryStreamsPerConnection;
  final Duration binaryStreamReadTimeout;
  final Duration controlStreamAcceptTimeout;

  IrohEndpointHandle? _endpoint;
  IrohDirectPeerListener? _listener;
  PeerTrustCache? _boundTrustCache;
  String? _boundEndpointId;
  String? _activeRelayUrl;

  bool _desiredEnabled = false;
  String _desiredRelayUrl = '';
  bool _disposed = false;
  int _linkSeq = 0;
  Future<void>? _inflightOp;

  final Map<String, Set<String>> _activeLinksByPeer = <String, Set<String>>{};
  final Map<String, StreamSubscription<HubLinkHealth>> _linkHealthSubs =
      <String, StreamSubscription<HubLinkHealth>>{};

  /// Whether the iroh QUIC listener is currently bound and accepting peers.
  bool get isRunning =>
      !_disposed && _endpoint != null && (_listener?.isRunning ?? false);

  /// Bound local iroh `EndpointId` (64 lowercase hex Ed25519 public key) when
  /// running, or `null` when stopped.
  String? get boundEndpointId => isRunning ? _boundEndpointId : null;

  /// Active self-hosted `https://` `iroh-relay` URL when running, or `null`.
  String? get activeRelayUrl => isRunning ? _activeRelayUrl : null;

  /// Number of active inbound peer connections currently tracked by the
  /// underlying [IrohDirectPeerListener].
  int get activeConnectionCount => _listener?.activeConnectionCount ?? 0;

  /// Current [PeerDirectHints] carrying `irohEndpointId` and `irohRelayUrl`
  /// when running, or `null` when stopped.
  PeerDirectHints? get currentDirectHints {
    final epId = boundEndpointId;
    final relayUrl = activeRelayUrl;
    if (epId == null || epId.isEmpty) return null;
    return PeerDirectHints(
      irohEndpointId: epId,
      irohRelayUrl: relayUrl,
    );
  }

  /// Reconciles the running iroh endpoint against the desired [enabled] flag,
  /// [irohRelayUrl], and current [identityStore] state.
  ///
  /// Serialized single-flight so rapid setting changes, key rotations, and
  /// shutdowns never race or leak native handles.
  Future<void> syncLifecycle({
    required bool enabled,
    required String irohRelayUrl,
  }) {
    if (_disposed) return Future<void>.value();
    _desiredEnabled = enabled;
    _desiredRelayUrl = irohRelayUrl.trim();
    return _enqueue(() => _reconcileInternal(restartReason: 'config_changed'));
  }

  /// Immediately disconnects all active inbound iroh connections belonging to
  /// [peerPublicKey] and detaches their links from [hostPeerRouter].
  Future<int> revokePeer(
    String peerPublicKey, {
    bool revokeInTrustCache = false,
    int? revocationEpoch,
    String reason = 'peer_revoked',
  }) async {
    final normalized = peerPublicKey.trim().toLowerCase();
    if (normalized.isEmpty) return 0;

    final disconnected =
        await _listener?.revokePeer(
          normalized,
          revokeInTrustCache: revokeInTrustCache,
          revocationEpoch: revocationEpoch,
          reason: reason,
        ) ??
        0;

    final trackedLinks = _activeLinksByPeer.remove(normalized);
    if (trackedLinks != null && trackedLinks.isNotEmpty) {
      for (final linkId in trackedLinks.toList(growable: false)) {
        await _cleanupLinkTracking(linkId, detachFromRouter: true);
      }
    }
    return disconnected;
  }

  /// Disconnects every active inbound iroh peer whose Ed25519 public key is no
  /// longer trusted in [getTrustCache].
  Future<int> disconnectRevokedPeers() async {
    final trustCache = getTrustCache();
    final peerKeys = _activeLinksByPeer.keys.toList(growable: false);
    var total = 0;
    for (final key in peerKeys) {
      if (!trustCache.isPublicKeyTrusted(key)) {
        total += await revokePeer(
          key,
          revokeInTrustCache: false,
          reason: 'peer_revoked',
        );
      }
    }
    return total;
  }

  /// Cleanly stops accepting inbound iroh connections, closes all active peers,
  /// detaches their links from [hostPeerRouter], and closes the bound endpoint.
  Future<void> stop({String reason = 'iroh_stopped'}) {
    _desiredEnabled = false;
    return _enqueue(() => _stopInternal(reason: reason, notifyHints: true));
  }

  /// Permanently disposes this coordinator, removes identity listeners, and
  /// closes any active iroh endpoint and peer sessions.
  Future<void> dispose() {
    if (_disposed) return _inflightOp ?? Future<void>.value();
    _disposed = true;
    _desiredEnabled = false;
    identityStore.removeListener(_handleIdentityChanged);
    return _enqueue(
      () => _stopInternal(reason: 'iroh_disposed', notifyHints: false),
    );
  }

  void _handleIdentityChanged() {
    if (_disposed) return;
    if (!_desiredEnabled && _endpoint == null && _listener == null) return;
    unawaited(
      _enqueue(() => _reconcileInternal(restartReason: 'identity_rotated')),
    );
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final prior = _inflightOp;
    final Future<void> next = prior == null
        ? Future<void>.sync(action)
        : prior.then<void>(
            (_) => action(),
            onError: (Object _, StackTrace _) => action(),
          );
    final tracked = next.catchError((Object _, StackTrace _) {});
    _inflightOp = tracked;
    unawaited(
      tracked.whenComplete(() {
        if (identical(_inflightOp, tracked)) {
          _inflightOp = null;
        }
      }),
    );
    return next;
  }

  Future<void> _reconcileInternal({required String restartReason}) async {
    if (_disposed) {
      await _stopInternal(reason: 'iroh_disposed', notifyHints: false);
      return;
    }

    final normalizedUrl = AppSettings.tryNormalizeIrohRelayUrl(_desiredRelayUrl);
    final hasValidRelay = normalizedUrl != null && normalizedUrl.isNotEmpty;
    final identity = identityStore.cachedIdentity;
    final hasValidIdentity = identity != null && !identity.isZeroized;

    if (!_desiredEnabled || !hasValidRelay || !hasValidIdentity) {
      final stopReason = !hasValidIdentity
          ? 'identity_unavailable'
          : (!hasValidRelay ? 'iroh_relay_unconfigured' : 'iroh_disabled');
      await _stopInternal(reason: stopReason, notifyHints: true);
      return;
    }

    final trustCache = getTrustCache();
    final alreadyMatches =
        isRunning &&
        _boundEndpointId == identity.publicKeyHex &&
        _activeRelayUrl == normalizedUrl &&
        identical(_boundTrustCache, trustCache);
    if (alreadyMatches) {
      return;
    }

    final hadActiveBeforeRebind =
        _endpoint != null || _listener != null || _boundEndpointId != null;
    if (hadActiveBeforeRebind) {
      await _stopInternal(reason: restartReason, notifyHints: false);
    }

    if (_disposed || !_desiredEnabled) {
      if (hadActiveBeforeRebind && !_disposed) {
        onHintsChanged?.call();
      }
      return;
    }

    // Re-read identity immediately before exporting seed to defend against a
    // concurrent clear/zeroize while stop() awaited.
    final currentIdentity = identityStore.cachedIdentity;
    if (currentIdentity == null || currentIdentity.isZeroized) {
      if (hadActiveBeforeRebind && !_disposed) {
        onHintsChanged?.call();
      }
      return;
    }

    final String seedHex;
    try {
      seedHex = currentIdentity.exportSeedHexForTransport();
    } on StateError {
      if (hadActiveBeforeRebind && !_disposed) {
        onHintsChanged?.call();
      }
      return;
    }

    final config = IrohEndpointConfig(
      secretKeySeedHex: seedHex,
      endpointId: currentIdentity.publicKeyHex,
      customRelayUrl: normalizedUrl,
      allowDefaultPublicRelays: false,
      enableLocalMdns: false,
      alpn: kPolyglotIrohAlpn,
    );

    final IrohEndpointHandle endpoint;
    try {
      endpoint = await _backend.bind(config);
    } catch (err) {
      onLog?.call('Failed to bind Direct iroh QUIC endpoint: $err');
      if (hadActiveBeforeRebind && !_disposed) {
        onHintsChanged?.call();
      }
      return;
    }

    final latestRelayUrl = AppSettings.tryNormalizeIrohRelayUrl(_desiredRelayUrl);
    if (_disposed ||
        !_desiredEnabled ||
        latestRelayUrl != normalizedUrl ||
        identityStore.cachedIdentity?.publicKeyHex !=
            currentIdentity.publicKeyHex) {
      await _safeCloseEndpoint(endpoint);
      if (hadActiveBeforeRebind && !_disposed) {
        onHintsChanged?.call();
      }
      return;
    }

    final listener = IrohDirectPeerListener(
      endpoint: endpoint,
      trustCache: trustCache,
      onPeerConnected: _handlePeerConnected,
      onFileRawGet: _handleFileRawGet,
      onTransferChunkPut: _handleTransferChunkPut,
      maxControlFrameBytes: maxControlFrameBytes,
      maxBinaryHeaderBytes: maxBinaryHeaderBytes,
      maxBinaryPayloadBytes: maxBinaryPayloadBytes,
      maxConcurrentBinaryStreamsPerConnection:
          maxConcurrentBinaryStreamsPerConnection,
      binaryStreamReadTimeout: binaryStreamReadTimeout,
      controlStreamAcceptTimeout: controlStreamAcceptTimeout,
      onPeerRejected: (remoteId, reason) {
        final preview = remoteId.length > 12
            ? '${remoteId.substring(0, 12)}...'
            : remoteId;
        onLog?.call('Rejected inbound iroh peer ($preview): $reason');
      },
      onIncomingError: (err, _) {
        onLog?.call('Direct iroh incoming connection stream error: $err');
      },
      onLog: onLog,
    );

    _endpoint = endpoint;
    _listener = listener;
    _boundTrustCache = trustCache;
    _boundEndpointId = endpoint.localEndpointId;
    _activeRelayUrl = normalizedUrl;
    listener.start();

    onLog?.call(
      'Direct iroh QUIC host bound (endpointId=${endpoint.localEndpointId.substring(0, 12)}..., '
      'relay=$normalizedUrl).',
    );
    onHintsChanged?.call();
  }

  Future<void> _stopInternal({
    required String reason,
    required bool notifyHints,
  }) async {
    final hadActive =
        _endpoint != null || _listener != null || _boundEndpointId != null;
    final listener = _listener;
    final endpoint = _endpoint;
    _listener = null;
    _endpoint = null;
    _boundTrustCache = null;
    _boundEndpointId = null;
    _activeRelayUrl = null;

    final linkIds = <String>[
      for (final set in _activeLinksByPeer.values) ...set,
    ];
    _activeLinksByPeer.clear();
    for (final linkId in linkIds) {
      await _cleanupLinkTracking(linkId, detachFromRouter: true);
    }

    if (listener != null) {
      try {
        await listener.dispose();
      } catch (_) {}
    }
    if (endpoint != null) {
      await _safeCloseEndpoint(endpoint);
    }

    if (hadActive && notifyHints && !_disposed) {
      onHintsChanged?.call();
    }
  }

  void _handlePeerConnected(IrohInboundPeerSession session) {
    if (_disposed || !isRunning) {
      unawaited(session.frameChannel.close(0, 'coordinator_stopped'));
      return;
    }

    final peerKey = session.remoteEndpointId.trim().toLowerCase();
    final linkId = 'iroh_${++_linkSeq}_${session.peerRecord.nodeId}';

    _activeLinksByPeer.putIfAbsent(peerKey, () => <String>{}).add(linkId);
    _linkHealthSubs[linkId] = session.frameChannel.healthStream.listen(
      (health) {
        if (!health.connected) {
          unawaited(_handleTrackedLinkClosed(peerKey, linkId));
        }
      },
      onDone: () {
        unawaited(_handleTrackedLinkClosed(peerKey, linkId));
      },
    );

    hostPeerRouter.attachLink(
      session.frameChannel,
      linkId: linkId,
      peerNodeId: session.peerRecord.nodeId,
      peerDeviceId: session.peerRecord.deviceId,
      listenIncoming: true,
    );
    onPeerAuthenticated?.call(linkId, session.peerRecord);
  }

  Future<void> _handleTrackedLinkClosed(String peerKey, String linkId) async {
    final bucket = _activeLinksByPeer[peerKey];
    final removed = bucket?.remove(linkId) ?? false;
    if (bucket != null && bucket.isEmpty) {
      _activeLinksByPeer.remove(peerKey);
    }
    final sub = _linkHealthSubs.remove(linkId);
    if (sub != null) {
      await sub.cancel();
    }
    if (removed) {
      onPeerDisconnected?.call(linkId);
    }
  }

  Future<void> _cleanupLinkTracking(
    String linkId, {
    required bool detachFromRouter,
  }) async {
    final sub = _linkHealthSubs.remove(linkId);
    if (sub != null) {
      await sub.cancel();
    }
    if (detachFromRouter) {
      hostPeerRouter.detachLink(linkId);
    }
    onPeerDisconnected?.call(linkId);
  }

  // ---------------------------------------------------------------------------
  // Binary Data-Plane Handlers (Parity with DirectLanServer)
  // ---------------------------------------------------------------------------

  Future<IrohBinaryFileGetResponse> _handleFileRawGet(
    IrohInboundBinaryContext context,
    IrohBinaryRequestHeader request,
  ) async {
    final requestedNodeId = request.nodeId.trim();
    final localNodeId = getLocalNodeId().trim();
    if (requestedNodeId.isEmpty ||
        localNodeId.isEmpty ||
        requestedNodeId != localNodeId) {
      return IrohBinaryFileGetResponse(
        statusCode: HttpStatus.notFound,
        contentType: 'text/plain',
        error: 'Target node not hosted on this direct iroh listener.',
      );
    }

    if (!getTrustCache().isPublicKeyTrusted(context.remoteEndpointId)) {
      return IrohBinaryFileGetResponse(
        statusCode: HttpStatus.unauthorized,
        contentType: 'text/plain',
        error: 'Direct iroh peer is no longer trusted.',
      );
    }

    final query = request.query;
    final rawPath = query['path']?.trim() ?? '';
    final workspacePath = query['workspacePath']?.trim();
    final sessionId = query['sessionId']?.trim() ?? '';
    final entryId = query['entryId']?.trim() ?? '';
    final assetId = query['assetId']?.trim() ?? '';
    final traceEntryId = query['traceEntryId']?.trim();
    final rawMaxWidth = query['maxWidth']?.trim();
    final ifNoneMatch = query['ifNoneMatch']?.trim();
    final requestedMaxBytes = int.tryParse(query['maxBytes']?.trim() ?? '');
    final effectiveCap =
        (requestedMaxBytes != null &&
            requestedMaxBytes > 0 &&
            requestedMaxBytes < maxBinaryPayloadBytes)
        ? requestedMaxBytes
        : maxBinaryPayloadBytes;

    int? maxWidth;
    if (rawMaxWidth != null && rawMaxWidth.isNotEmpty) {
      final parsed = int.tryParse(rawMaxWidth);
      if (parsed == null || parsed <= 0) {
        return IrohBinaryFileGetResponse(
          statusCode: HttpStatus.badRequest,
          contentType: 'text/plain',
          error: 'maxWidth must be a positive integer.',
        );
      }
      maxWidth = parsed;
    }

    final hasPath = rawPath.isNotEmpty;
    final hasAnyAssetParam =
        sessionId.isNotEmpty || entryId.isNotEmpty || assetId.isNotEmpty;
    if (hasPath == hasAnyAssetParam) {
      return IrohBinaryFileGetResponse(
        statusCode: HttpStatus.badRequest,
        contentType: 'text/plain',
        error: 'Specify either path or (sessionId, entryId, assetId), not both.',
      );
    }

    final NodeFileStreamSource streamSource;
    if (hasPath) {
      streamSource = PathFileStreamSource(
        path: rawPath,
        workspacePath:
            (workspacePath != null && workspacePath.isNotEmpty)
                ? workspacePath
                : null,
      );
    } else {
      if (sessionId.isEmpty || entryId.isEmpty || assetId.isEmpty) {
        return IrohBinaryFileGetResponse(
          statusCode: HttpStatus.badRequest,
          contentType: 'text/plain',
          error: 'Entry asset query requires sessionId, entryId, and assetId.',
        );
      }
      streamSource = EntryAssetFileStreamSource(
        source: EntryAssetSource(
          sessionId: sessionId,
          entryId: entryId,
          assetId: assetId,
          traceEntryId:
              (traceEntryId != null && traceEntryId.isNotEmpty)
                  ? traceEntryId
                  : null,
        ),
      );
    }

    final pullEnvelope = HubEnvelope(
      type: HubMessageType.nodeFileStreamPull,
      nodeId: requestedNodeId,
      payload: <String, Object?>{
        'nodeId': requestedNodeId,
        'streamId': 'iroh_raw_${DateTime.now().microsecondsSinceEpoch}',
        'source': streamSource.toJson(),
        'maxWidth': ?maxWidth,
        if (ifNoneMatch != null && ifNoneMatch.isNotEmpty)
          'ifNoneMatch': ifNoneMatch,
      },
    );

    IrohBinaryFileGetResponse? result;
    HubEnvelope? streamErrorEnvelope;

    await RelayFileStreamUploader.handlePull(
      envelope: pullEnvelope,
      localNodeId: requestedNodeId,
      allowedRoots: getAllowedFileRoots?.call() ?? const <String>[],
      resolveEntry: resolveEntryAsset,
      sendEnvelope: (env) {
        if (env.type == HubMessageType.nodeFileStreamError) {
          streamErrorEnvelope = env;
        }
      },
      uploadStream: ({
        required nodeId,
        required streamId,
        required body,
        required contentType,
        contentLength,
        etag,
      }) async {
        if (contentLength != null && contentLength > effectiveCap) {
          result = IrohBinaryFileGetResponse(
            statusCode: HttpStatus.requestEntityTooLarge,
            contentType: 'text/plain',
            error:
                'File stream ($contentLength bytes) exceeds maximum limit ($effectiveCap bytes).',
          );
          return;
        }
        final builder = BytesBuilder(copy: false);
        var total = 0;
        await for (final chunk in body) {
          total += chunk.length;
          if (total > effectiveCap) {
            result = IrohBinaryFileGetResponse(
              statusCode: HttpStatus.requestEntityTooLarge,
              contentType: 'text/plain',
              error:
                  'File stream ($total bytes) exceeds maximum limit ($effectiveCap bytes).',
            );
            return;
          }
          builder.add(chunk);
        }
        final bytes = builder.takeBytes();
        result = IrohBinaryFileGetResponse(
          statusCode: HttpStatus.ok,
          contentType: contentType,
          bytes: bytes,
          etag: etag,
          contentLength: contentLength ?? bytes.length,
        );
      },
    );

    if (result != null) return result!;

    final errPayload = streamErrorEnvelope?.payload;
    if (errPayload != null) {
      final statusCode = (errPayload['statusCode'] is num)
          ? (errPayload['statusCode']! as num).toInt()
          : HttpStatus.badRequest;
      final etag = (errPayload['etag'] as String?)?.trim();
      if (statusCode == HttpStatus.notModified) {
        return IrohBinaryFileGetResponse(
          statusCode: HttpStatus.notModified,
          contentType: 'application/octet-stream',
          etag: etag,
          notModified: true,
        );
      }
      final message =
          (errPayload['message'] as String?)?.trim() ?? 'File read failed.';
      return IrohBinaryFileGetResponse(
        statusCode: statusCode,
        contentType: 'text/plain',
        error: message,
      );
    }

    return IrohBinaryFileGetResponse(
      statusCode: HttpStatus.internalServerError,
      contentType: 'text/plain',
      error: 'Direct iroh file stream produced no response.',
    );
  }

  Future<HubFileTransferChunkResult> _handleTransferChunkPut(
    IrohInboundBinaryContext context,
    IrohBinaryRequestHeader request,
    Uint8List chunkBytes,
  ) async {
    final requestedNodeId = request.nodeId.trim();
    final localNodeId = getLocalNodeId().trim();
    if (requestedNodeId.isEmpty ||
        localNodeId.isEmpty ||
        requestedNodeId != localNodeId) {
      throw const HubRelayException(
        'Target node not hosted on this direct iroh listener.',
        statusCode: HttpStatus.notFound,
        code: 'node_not_found',
      );
    }

    final transferId = request.transferId?.trim() ?? '';
    final offset = request.offset;
    if (transferId.isEmpty || offset == null || offset < 0) {
      throw const HubRelayException(
        'transfer_chunk_put requires non-empty transferId and non-negative offset.',
        statusCode: HttpStatus.badRequest,
        code: 'invalid_payload',
      );
    }

    if ((request.contentLength != null &&
            request.contentLength! > maxUploadChunkBytes) ||
        chunkBytes.length > maxUploadChunkBytes) {
      throw const HubRelayException(
        'Chunk exceeds maximum allowed size ($maxUploadChunkBytes bytes).',
        statusCode: HttpStatus.requestEntityTooLarge,
        code: 'payload_too_large',
      );
    }

    if (!isRunning) {
      throw const HubRelayException(
        'Direct iroh host is not running.',
        statusCode: HttpStatus.serviceUnavailable,
        code: 'host_stopped',
      );
    }

    if (!getTrustCache().isPublicKeyTrusted(context.remoteEndpointId)) {
      throw const HubRelayException(
        'Direct iroh peer is no longer trusted.',
        statusCode: HttpStatus.unauthorized,
        code: 'unauthorized',
      );
    }

    final handler = onFileTransferChunk;
    if (handler == null) {
      throw const HubRelayException(
        'File transfer chunk handler is not configured on this host.',
        statusCode: HttpStatus.notImplemented,
        code: 'not_implemented',
      );
    }

    final peerKey = context.remoteEndpointId.trim().toLowerCase();
    final activeLinks = _activeLinksByPeer[peerKey];
    if (activeLinks == null || activeLinks.isEmpty) {
      throw const HubRelayException(
        'Direct iroh peer session is no longer active.',
        statusCode: HttpStatus.unauthorized,
        code: 'unauthorized',
      );
    }
    final effectiveLinkId = activeLinks.first;

    return handler(
      nodeId: requestedNodeId,
      transferId: transferId,
      offset: offset,
      chunkBytes: chunkBytes,
      isLast: request.isLast,
      linkId: effectiveLinkId,
    );
  }

  static Future<void> _safeCloseEndpoint(IrohEndpointHandle endpoint) async {
    try {
      await endpoint.close();
    } catch (_) {
      // Ignore close races during teardown.
    }
  }
}
