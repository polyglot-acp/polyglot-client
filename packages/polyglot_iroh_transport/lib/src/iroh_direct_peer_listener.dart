import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'ed25519_key_validator.dart';
import 'iroh_backend.dart';
import 'iroh_channels.dart';
import 'iroh_wire_framing.dart';

/// Authenticated inbound peer session accepted by [IrohDirectPeerListener] and
/// ready to attach to `HostPeerRouter` (`PLG-43`).
@immutable
final class IrohInboundPeerSession {
  const IrohInboundPeerSession({
    required this.remoteEndpointId,
    required this.peerRecord,
    required this.frameChannel,
    required this.connection,
  });

  /// Verified remote peer Ed25519 public key / iroh `EndpointId`.
  final String remoteEndpointId;

  /// Matching trusted peer record from [PeerTrustCache].
  final PeerTrustRecord peerRecord;

  /// Control-plane [HubFrameChannel] carrying length-prefixed [HubEnvelope]s.
  final IrohHubFrameChannel frameChannel;

  /// Underlying QUIC connection handle.
  final IrohConnectionHandle connection;
}

/// Authenticated peer context passed into inbound binary data-plane handlers
/// (`PLG-43`).
@immutable
final class IrohInboundBinaryContext {
  const IrohInboundBinaryContext({
    required this.remoteEndpointId,
    required this.peerRecord,
  });

  /// Verified remote peer Ed25519 public key / iroh `EndpointId`.
  final String remoteEndpointId;

  /// Matching trusted peer record from [PeerTrustCache].
  final PeerTrustRecord peerRecord;
}

/// Response returned by an inbound `file_raw_get` handler on the host (`PLG-43`).
@immutable
final class IrohBinaryFileGetResponse {
  IrohBinaryFileGetResponse({
    this.statusCode = 200,
    this.contentType = 'application/octet-stream',
    Uint8List? bytes,
    this.etag,
    this.contentLength,
    this.notModified = false,
    this.error,
  }) : bytes = bytes ?? Uint8List(0);

  /// HTTP-aligned response status code (`200`, `304`, `403`, `404`, `413`, `500`).
  final int statusCode;

  /// MIME type of [bytes].
  final String contentType;

  /// Raw binary file bytes (empty when [notModified] is `true` or on error).
  final Uint8List bytes;

  /// Optional entity tag for conditional caching.
  final String? etag;

  /// Optional declared byte length (defaults to `bytes.length` when omitted).
  final int? contentLength;

  /// Whether the file matched `ifNoneMatch` (HTTP 304 Not Modified).
  final bool notModified;

  /// Optional error message when [statusCode] indicates failure.
  final String? error;
}

/// Callback invoked when a trusted inbound peer opens its control bi-stream.
typedef IrohInboundPeerAccepted = FutureOr<void> Function(
  IrohInboundPeerSession session,
);

/// Host-side handler serving `file_raw_get` binary data streams directly over
/// QUIC (`PLG-43`).
typedef IrohBinaryFileGetHandler = Future<IrohBinaryFileGetResponse> Function(
  IrohInboundBinaryContext context,
  IrohBinaryRequestHeader request,
);

/// Host-side handler receiving `transfer_chunk_put` raw binary chunks directly
/// over QUIC (`PLG-43`).
typedef IrohBinaryChunkPutHandler = Future<HubFileTransferChunkResult> Function(
  IrohInboundBinaryContext context,
  IrohBinaryRequestHeader request,
  Uint8List chunkBytes,
);

final class _TrackedInboundConnection {
  _TrackedInboundConnection({
    required this.remoteEndpointId,
    required this.connection,
  });

  final String remoteEndpointId;
  final IrohConnectionHandle connection;
  IrohHubFrameChannel? frameChannel;
  int activeBinaryStreams = 0;
}

/// Desktop/Mobile host-side inbound QUIC peer listener (`PLG-43`).
///
/// Security & lifecycle guarantees:
/// 1. Immediately after QUIC handshake, validates `conn.remoteEndpointId`
///    against strict RFC 8032 Ed25519 rules (rejecting empty/non-64-hex/
///    small-order torsion points/off-curve keys) and checks
///    `trustCache.isPublicKeyTrusted(...)`. Untrusted or revoked peers are
///    immediately closed with `reason: 'untrusted_peer'`.
/// 2. Enforces [controlStreamAcceptTimeout] on the initial control bi-stream,
///    caps concurrent binary data streams per connection at
///    [maxConcurrentBinaryStreamsPerConnection] (returning `429` on overflow),
///    and enforces [binaryStreamReadTimeout] on inbound binary reads to block
///    slowloris and stream-flood DoS attacks.
/// 3. Supports live [revokePeer] to immediately disconnect all active inbound
///    connections belonging to a revoked public key.
final class IrohDirectPeerListener {
  IrohDirectPeerListener({
    required this.endpoint,
    required this.trustCache,
    required this.onPeerConnected,
    this.onFileRawGet,
    this.onTransferChunkPut,
    this.maxControlFrameBytes = kMaxIrohControlFrameBytes,
    this.maxBinaryHeaderBytes = kDefaultIrohBinaryHeaderMaxBytes,
    this.maxBinaryPayloadBytes = kDefaultIrohBinaryPayloadMaxBytes,
    this.maxConcurrentBinaryStreamsPerConnection =
        kDefaultIrohMaxConcurrentBinaryStreams,
    this.binaryStreamReadTimeout = kDefaultIrohBinaryStreamReadTimeout,
    this.controlStreamAcceptTimeout = kDefaultIrohControlStreamAcceptTimeout,
    this.onPeerRejected,
    this.onIncomingError,
    this.onLog,
    DateTime Function()? clock,
  }) : _clock = clock ?? _utcNow {
    if (maxControlFrameBytes <= 0) {
      throw ArgumentError.value(
        maxControlFrameBytes,
        'maxControlFrameBytes',
        'Must be strictly positive (> 0).',
      );
    }
    if (maxBinaryHeaderBytes <= 0) {
      throw ArgumentError.value(
        maxBinaryHeaderBytes,
        'maxBinaryHeaderBytes',
        'Must be strictly positive (> 0).',
      );
    }
    if (maxBinaryPayloadBytes <= 0) {
      throw ArgumentError.value(
        maxBinaryPayloadBytes,
        'maxBinaryPayloadBytes',
        'Must be strictly positive (> 0).',
      );
    }
    if (maxConcurrentBinaryStreamsPerConnection <= 0) {
      throw ArgumentError.value(
        maxConcurrentBinaryStreamsPerConnection,
        'maxConcurrentBinaryStreamsPerConnection',
        'Must be strictly positive (> 0).',
      );
    }
    if (binaryStreamReadTimeout <= Duration.zero) {
      throw ArgumentError.value(
        binaryStreamReadTimeout,
        'binaryStreamReadTimeout',
        'Must be greater than zero.',
      );
    }
    if (controlStreamAcceptTimeout <= Duration.zero) {
      throw ArgumentError.value(
        controlStreamAcceptTimeout,
        'controlStreamAcceptTimeout',
        'Must be greater than zero.',
      );
    }
  }

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Local bound iroh QUIC endpoint accepting inbound connections.
  final IrohEndpointHandle endpoint;

  /// Authoritative local peer trust anchor cache.
  final PeerTrustCache trustCache;

  /// Callback invoked once a trusted peer's control bi-stream is accepted.
  final IrohInboundPeerAccepted onPeerConnected;

  /// Optional handler for inbound `file_raw_get` binary data streams.
  final IrohBinaryFileGetHandler? onFileRawGet;

  /// Optional handler for inbound `transfer_chunk_put` binary data streams.
  final IrohBinaryChunkPutHandler? onTransferChunkPut;

  /// Maximum byte length of a single control-plane JSON frame.
  final int maxControlFrameBytes;

  /// Maximum byte length of a binary data-plane JSON metadata header.
  final int maxBinaryHeaderBytes;

  /// Maximum byte length accepted for an inbound raw binary chunk upload.
  final int maxBinaryPayloadBytes;

  /// Maximum concurrent in-flight binary data streams permitted per inbound
  /// connection before returning `429 Too Many Requests`.
  final int maxConcurrentBinaryStreamsPerConnection;

  /// Maximum read duration permitted for an inbound binary data stream header
  /// and upload body before timing out and closing the stream.
  final Duration binaryStreamReadTimeout;

  /// Maximum wait for an inbound connection to open its initial control
  /// bi-stream after QUIC handshake before closing the connection.
  final Duration controlStreamAcceptTimeout;

  /// Optional audit hook called whenever an inbound connection is rejected.
  final void Function(String remoteEndpointId, String reason)? onPeerRejected;

  /// Optional error observer invoked if [IrohEndpointHandle.incomingConnections]
  /// emits an error event.
  final void Function(Object error, StackTrace stackTrace)? onIncomingError;

  /// Optional structured diagnostic logger for inbound QUIC handshakes and
  /// pre-control-stream disconnects (`PLG-43`).
  final void Function(String message)? onLog;

  final DateTime Function() _clock;

  final Map<String, Set<_TrackedInboundConnection>> _activeByEndpoint =
      <String, Set<_TrackedInboundConnection>>{};
  StreamSubscription<IrohConnectionHandle>? _incomingSub;
  bool _running = false;
  bool _disposed = false;

  /// Whether this listener is actively accepting inbound connections.
  bool get isRunning => _running && !_disposed;

  /// Total number of currently tracked active inbound peer connections.
  int get activeConnectionCount {
    var total = 0;
    for (final set in _activeByEndpoint.values) {
      total += set.length;
    }
    return total;
  }

  /// Number of currently active inbound connections for [endpointId].
  int activeConnectionCountForPeer(String endpointId) =>
      _activeByEndpoint[endpointId.trim()]?.length ?? 0;

  /// Begins listening on [IrohEndpointHandle.incomingConnections]. Idempotent.
  void start() {
    if (_disposed || _running) return;
    _running = true;
    _incomingSub = endpoint.incomingConnections.listen(
      (conn) => unawaited(_handleIncomingConnection(conn)),
      onError: (Object error, StackTrace stackTrace) {
        onIncomingError?.call(error, stackTrace);
      },
      onDone: () {
        _running = false;
      },
    );
  }

  /// Revokes [endpointId] and immediately disconnects all active inbound
  /// connections authenticated by that Ed25519 public key.
  ///
  /// When [revokeInTrustCache] is `true` (default), also removes the matching
  /// entry from [trustCache] so subsequent reconnects are rejected immediately.
  /// Returns the number of active connections disconnected.
  Future<int> revokePeer(
    String endpointId, {
    bool revokeInTrustCache = true,
    int? revocationEpoch,
    String reason = 'peer_revoked',
  }) async {
    final normalized = endpointId.trim();
    if (normalized.isEmpty) return 0;

    if (revokeInTrustCache) {
      final record = trustCache.byPublicKey(normalized);
      if (record != null) {
        trustCache.revokeByNodeId(
          record.nodeId,
          revocationEpoch: revocationEpoch,
        );
      } else if (revocationEpoch != null) {
        trustCache.applyRevocationList(
          revokedPublicKeys: <String>[normalized],
          revocationEpoch: revocationEpoch,
        );
      }
    }

    final tracked = _activeByEndpoint.remove(normalized);
    if (tracked == null || tracked.isEmpty) {
      return 0;
    }

    final snapshot = tracked.toList(growable: false);
    for (final entry in snapshot) {
      await _closeTracked(entry, reason: reason);
    }
    return snapshot.length;
  }

  /// Stops accepting new connections and closes all active inbound peer
  /// connections cleanly.
  Future<void> stop({String reason = 'listener_stopped'}) async {
    _running = false;
    unawaited(_incomingSub?.cancel());
    _incomingSub = null;

    final all = <_TrackedInboundConnection>[
      for (final set in _activeByEndpoint.values) ...set,
    ];
    _activeByEndpoint.clear();
    for (final entry in all) {
      await _closeTracked(entry, reason: reason);
    }
  }

  /// Permanently disposes this listener and closes all active connections.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await stop(reason: 'listener_disposed');
  }

  Future<void> _handleIncomingConnection(IrohConnectionHandle conn) async {
    final remoteEndpointId = conn.remoteEndpointId.trim();
    if (_disposed || !_running) {
      await _safeCloseConnection(conn, reason: 'listener_stopped');
      return;
    }

    // Immediate post-handshake Ed25519 + PeerTrustCache gate.
    if (!isValidEd25519PublicKeyHex(remoteEndpointId) ||
        !trustCache.isPublicKeyTrusted(remoteEndpointId)) {
      onPeerRejected?.call(remoteEndpointId, 'untrusted_peer');
      await _safeCloseConnection(conn, reason: 'untrusted_peer');
      return;
    }

    final trustRecord = trustCache.byPublicKey(remoteEndpointId);
    if (trustRecord == null) {
      onPeerRejected?.call(remoteEndpointId, 'untrusted_peer');
      await _safeCloseConnection(conn, reason: 'untrusted_peer');
      return;
    }

    final tracked = _TrackedInboundConnection(
      remoteEndpointId: remoteEndpointId,
      connection: conn,
    );
    _activeByEndpoint
        .putIfAbsent(remoteEndpointId, () => <_TrackedInboundConnection>{})
        .add(tracked);

    final shortId = _shortEndpointId(remoteEndpointId);
    onLog?.call(
      'Accepted inbound iroh QUIC connection from ${trustRecord.nodeId} '
      '($shortId, paths=${formatIrohObservedPaths(conn.paths)})',
    );

    try {
      // Accept the first bi-stream as the control-plane HubEnvelope channel
      // within controlStreamAcceptTimeout to prevent half-open connection DoS.
      final acceptResult = await _acceptControlStreamWithTimeout(conn);
      final controlStream = acceptResult.stream;
      if (controlStream == null ||
          conn.isClosed ||
          _disposed ||
          !trustCache.isPublicKeyTrusted(remoteEndpointId)) {
        final closeReason = acceptResult.timedOut
            ? 'control_stream_timeout'
            : (!trustCache.isPublicKeyTrusted(remoteEndpointId)
                  ? 'peer_revoked'
                  : (_disposed
                        ? 'listener_disposed'
                        : 'closed_before_control_stream'));
        onLog?.call(
          'Closed inbound iroh connection from ${trustRecord.nodeId} ($shortId) '
          'before control bi-stream: $closeReason '
          '(paths=${formatIrohObservedPaths(conn.paths)})',
        );
        if (controlStream != null) {
          await _safeCloseStream(controlStream, reason: 'connection_closed');
        }
        if (!conn.isClosed) {
          await _safeCloseConnection(conn, reason: 'connection_closed');
        }
        return;
      }

      final frameChannel = IrohHubFrameChannel(
        connection: conn,
        controlStream: controlStream,
        pinnedNodeId: trustRecord.nodeId,
        maxFrameBytes: maxControlFrameBytes,
        monitorDirectPath: false,
        closeConnectionOnClose: true,
        clock: _clock,
      );
      tracked.frameChannel = frameChannel;

      onLog?.call(
        'Attached inbound iroh control stream for ${trustRecord.nodeId} '
        '($shortId, paths=${formatIrohObservedPaths(conn.paths)})',
      );
      await onPeerConnected(
        IrohInboundPeerSession(
          remoteEndpointId: remoteEndpointId,
          peerRecord: trustRecord,
          frameChannel: frameChannel,
          connection: conn,
        ),
      );

      // Concurrently accept and dispatch subsequent binary data-plane streams,
      // enforcing maxConcurrentBinaryStreamsPerConnection per connection.
      while (!conn.isClosed && !_disposed) {
        final dataStream = await conn.acceptBiStream();
        if (dataStream == null) break;
        if (!trustCache.isPublicKeyTrusted(remoteEndpointId)) {
          await _safeCloseStream(dataStream, reason: 'peer_revoked');
          await _closeTracked(tracked, reason: 'peer_revoked');
          break;
        }
        if (tracked.activeBinaryStreams >=
            maxConcurrentBinaryStreamsPerConnection) {
          unawaited(
            _rejectOverflowBinaryStream(dataStream),
          );
          continue;
        }
        tracked.activeBinaryStreams += 1;
        unawaited(
          _handleBinaryDataStream(
            tracked: tracked,
            stream: dataStream,
            context: IrohInboundBinaryContext(
              remoteEndpointId: remoteEndpointId,
              peerRecord: trustRecord,
            ),
          ),
        );
      }
    } catch (err) {
      onLog?.call(
        'Inbound iroh session ended with error for ${trustRecord.nodeId} '
        '($shortId): $err',
      );
      await _closeTracked(tracked, reason: 'inbound_session_error');
    } finally {
      final bucket = _activeByEndpoint[remoteEndpointId];
      bucket?.remove(tracked);
      if (bucket != null && bucket.isEmpty) {
        _activeByEndpoint.remove(remoteEndpointId);
      }
    }
  }

  static String _shortEndpointId(String id) =>
      id.length > 12 ? '${id.substring(0, 12)}...' : id;

  Future<({IrohBiStream? stream, bool timedOut})>
  _acceptControlStreamWithTimeout(IrohConnectionHandle conn) {
    final completer = Completer<({IrohBiStream? stream, bool timedOut})>();
    var settled = false;

    final timer = Timer(controlStreamAcceptTimeout, () {
      if (settled) return;
      settled = true;
      unawaited(
        _safeCloseConnection(conn, reason: 'control_stream_timeout').then<void>(
          (_) {
            if (!completer.isCompleted) {
              completer.complete((stream: null, timedOut: true));
            }
          },
        ),
      );
    });

    Future<IrohBiStream?>.sync(() => conn.acceptBiStream()).then<void>(
      (stream) {
        if (settled) {
          if (stream != null) {
            unawaited(_safeCloseStream(stream, reason: 'control_stream_timeout'));
          }
          return;
        }
        settled = true;
        timer.cancel();
        completer.complete((stream: stream, timedOut: false));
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

  Future<void> _rejectOverflowBinaryStream(IrohBiStream stream) async {
    try {
      await _writeErrorResponse(
        stream,
        statusCode: 429,
        error:
            'Too many concurrent binary streams (limit: $maxConcurrentBinaryStreamsPerConnection).',
      );
    } finally {
      await _safeCloseStream(stream, reason: 'too_many_binary_streams');
    }
  }

  Future<void> _handleBinaryDataStream({
    required _TrackedInboundConnection tracked,
    required IrohBiStream stream,
    required IrohInboundBinaryContext context,
  }) async {
    final reader = IrohStreamReader(stream.readChunks());
    var readTimedOut = false;
    Timer? readTimer;

    void armReadTimer() {
      readTimer?.cancel();
      readTimer = Timer(binaryStreamReadTimeout, () {
        readTimedOut = true;
        unawaited(
          _writeErrorResponse(
            stream,
            statusCode: 408,
            error:
                'Inbound binary stream read timed out after ${binaryStreamReadTimeout.inMilliseconds} ms.',
          ).whenComplete(
            () => _safeCloseStream(stream, reason: 'binary_stream_read_timeout'),
          ),
        );
      });
    }

    try {
      armReadTimer();
      final headerBytes = await reader.readLengthPrefixedFrame(
        maxFrameBytes: maxBinaryHeaderBytes,
      );
      if (readTimedOut || headerBytes == null) {
        return;
      }
      final request = IrohBinaryRequestHeader.fromJson(
        decodeJsonObjectBytes(headerBytes),
      );

      switch (request.kind) {
        case IrohBinaryStreamKind.fileRawGet:
          readTimer?.cancel();
          readTimer = null;
          await _serveFileRawGet(stream, context, request);
        case IrohBinaryStreamKind.transferChunkPut:
          await _serveTransferChunkPut(
            stream,
            reader,
            context,
            request,
            cancelReadTimer: () {
              readTimer?.cancel();
              readTimer = null;
            },
            isReadTimedOut: () => readTimedOut,
          );
      }
    } on IrohFramingException catch (err) {
      if (readTimedOut) return;
      final statusCode =
          err.code == 'frame_too_large' || err.code == 'payload_too_large'
          ? 413
          : 400;
      await _writeErrorResponse(stream, statusCode: statusCode, error: err.message);
    } on HubRelayException catch (err) {
      if (readTimedOut) return;
      await _writeErrorResponse(
        stream,
        statusCode: err.statusCode ?? 400,
        error: err.message,
      );
    } catch (err) {
      if (readTimedOut) return;
      await _writeErrorResponse(
        stream,
        statusCode: 500,
        error: 'Unhandled binary stream error: $err',
      );
    } finally {
      readTimer?.cancel();
      tracked.activeBinaryStreams -= 1;
      await reader.cancel();
      await _safeCloseStream(stream);
    }
  }

  Future<void> _serveFileRawGet(
    IrohBiStream stream,
    IrohInboundBinaryContext context,
    IrohBinaryRequestHeader request,
  ) async {
    final handler = onFileRawGet;
    if (handler == null) {
      await _writeErrorResponse(
        stream,
        statusCode: 501,
        error: 'file_raw_get handler is not configured on this peer.',
      );
      return;
    }

    final response = await handler(context, request);
    final requestedMaxBytes = int.tryParse(request.query['maxBytes'] ?? '');
    final effectiveCap =
        (requestedMaxBytes != null &&
            requestedMaxBytes > 0 &&
            requestedMaxBytes < maxBinaryPayloadBytes)
        ? requestedMaxBytes
        : maxBinaryPayloadBytes;

    if (!response.notModified &&
        response.statusCode >= 200 &&
        response.statusCode < 300 &&
        response.bytes.length > effectiveCap) {
      await _writeErrorResponse(
        stream,
        statusCode: 413,
        error:
            'File stream (${response.bytes.length} bytes) exceeds maximum limit ($effectiveCap bytes).',
      );
      return;
    }

    final header = IrohBinaryResponseHeader(
      statusCode: response.statusCode,
      contentType: response.contentType,
      etag: response.etag,
      contentLength: response.notModified
          ? response.contentLength
          : (response.contentLength ?? response.bytes.length),
      notModified: response.notModified,
      error: response.error,
    );
    await stream.writeBytes(
      header.encodeFrame(maxHeaderBytes: maxBinaryHeaderBytes),
    );
    if (!response.notModified &&
        response.statusCode >= 200 &&
        response.statusCode < 300 &&
        response.bytes.isNotEmpty) {
      await stream.writeBytes(response.bytes);
    }
    await stream.finish();
  }

  Future<void> _serveTransferChunkPut(
    IrohBiStream stream,
    IrohStreamReader reader,
    IrohInboundBinaryContext context,
    IrohBinaryRequestHeader request, {
    required void Function() cancelReadTimer,
    required bool Function() isReadTimedOut,
  }) async {
    final handler = onTransferChunkPut;
    if (handler == null) {
      cancelReadTimer();
      await _writeErrorResponse(
        stream,
        statusCode: 501,
        error: 'transfer_chunk_put handler is not configured on this peer.',
      );
      return;
    }
    if (request.contentLength != null &&
        request.contentLength! > maxBinaryPayloadBytes) {
      cancelReadTimer();
      await _writeErrorResponse(
        stream,
        statusCode: 413,
        error:
            'Declared chunk (${request.contentLength} bytes) exceeds maximum limit ($maxBinaryPayloadBytes bytes).',
      );
      return;
    }

    final chunkBytes = await reader.readRemainingBytes(
      maxBytes: maxBinaryPayloadBytes,
    );
    cancelReadTimer();
    if (isReadTimedOut()) return;

    if (request.contentLength != null &&
        chunkBytes.length != request.contentLength!) {
      throw IrohFramingException(
        'Uploaded chunk length (${chunkBytes.length} bytes) did not match declared contentLength (${request.contentLength} bytes).',
        code: 'truncated_payload',
        declaredBytes: request.contentLength,
      );
    }

    final result = await handler(context, request, chunkBytes);
    final header = IrohBinaryResponseHeader(
      statusCode: 200,
      contentType: 'application/json',
      transferId: result.transferId,
      receivedOffset: result.receivedOffset,
    );
    await stream.writeBytes(
      header.encodeFrame(maxHeaderBytes: maxBinaryHeaderBytes),
    );
    await stream.finish();
  }

  Future<void> _writeErrorResponse(
    IrohBiStream stream, {
    required int statusCode,
    required String error,
  }) async {
    try {
      final header = IrohBinaryResponseHeader(
        statusCode: statusCode,
        contentType: 'text/plain',
        error: error,
      );
      await stream.writeBytes(
        header.encodeFrame(maxHeaderBytes: maxBinaryHeaderBytes),
      );
      await stream.finish();
    } catch (_) {
      // Ignore write errors if the peer already reset the stream.
    }
  }

  Future<void> _closeTracked(
    _TrackedInboundConnection tracked, {
    required String reason,
  }) async {
    final channel = tracked.frameChannel;
    if (channel != null) {
      try {
        await channel.close(0, reason);
      } catch (_) {}
    }
    await _safeCloseConnection(tracked.connection, reason: reason);
  }

  static Future<void> _safeCloseConnection(
    IrohConnectionHandle conn, {
    required String reason,
  }) async {
    try {
      await conn.close(reason: reason);
    } catch (_) {}
  }

  static Future<void> _safeCloseStream(
    IrohBiStream stream, {
    String? reason,
  }) async {
    try {
      await stream.close(reason);
    } catch (_) {}
  }
}
