import 'dart:async';
import 'dart:typed_data';

import 'package:polyglot_core/polyglot_core.dart';

import 'iroh_backend.dart';
import 'iroh_wire_framing.dart';

/// Selects the lowest-RTT acceptable Direct UDP path from [paths], or returns
/// `null` if no Direct path currently satisfies [maxAcceptableRttMs].
IrohPathSnapshot? selectBestDirectPath(
  List<IrohPathSnapshot> paths, {
  int? maxAcceptableRttMs,
}) {
  IrohPathSnapshot? best;
  for (final path in paths) {
    if (!path.isDirect) continue;
    if (maxAcceptableRttMs != null &&
        path.rttMs != null &&
        path.rttMs! > maxAcceptableRttMs) {
      continue;
    }
    if (best == null) {
      best = path;
      continue;
    }
    final bestRtt = best.rttMs;
    final candidateRtt = path.rttMs;
    if (candidateRtt != null && (bestRtt == null || candidateRtt < bestRtt)) {
      best = path;
    }
  }
  return best;
}

/// Control-plane [HubFrameChannel] carrying big-endian 4-byte length-prefixed
/// UTF-8 JSON [HubEnvelope] frames over a dedicated iroh QUIC bidirectional
/// stream (`PLG-43`).
///
/// Serializes outbound writes to prevent frame interleaving, enforces
/// [maxFrameBytes] on both outbound and inbound frames, and optionally watches
/// [IrohConnectionHandle.pathsStream] (including an immediate snapshot check
/// upon construction) to fail over cleanly if an active Direct UDP path
/// degrades to Relay-only longer than [degradedGracePeriod].
final class IrohHubFrameChannel implements HubFrameChannel {
  IrohHubFrameChannel({
    required IrohConnectionHandle connection,
    required IrohBiStream controlStream,
    required this.pinnedNodeId,
    String? channelId,
    String? networkId,
    IrohPathSnapshot? initialDirectPath,
    this.maxFrameBytes = kMaxIrohControlFrameBytes,
    this.maxAcceptableRttMs,
    this.degradedGracePeriod = kDefaultIrohDegradedGracePeriod,
    bool monitorDirectPath = true,
    this.closeConnectionOnClose = true,
    DateTime Function()? clock,
  }) : _connection = connection,
       _controlStream = controlStream,
       channelId = (channelId != null && channelId.trim().isNotEmpty)
           ? channelId.trim()
           : 'iroh-p2p-${++_nextChannelSeq}',
       _clock = clock ?? _utcNow,
       _reader = IrohStreamReader(controlStream.readChunks()) {
    if (maxFrameBytes <= 0) {
      throw ArgumentError.value(
        maxFrameBytes,
        'maxFrameBytes',
        'Must be strictly positive (> 0).',
      );
    }
    if (degradedGracePeriod <= Duration.zero) {
      throw ArgumentError.value(
        degradedGracePeriod,
        'degradedGracePeriod',
        'Must be greater than zero.',
      );
    }
    _currentHealth = HubLinkHealth(
      kind: HubTransportKind.irohP2p,
      connected: !connection.isClosed,
      rttMs: initialDirectPath?.rttMs,
      lastActivityAt: _clock(),
      degraded: false,
      networkId: networkId,
    );
    if (monitorDirectPath) {
      _pathsSub = _connection.pathsStream.listen(
        _handlePathUpdate,
        onError: (Object error, StackTrace _) {
          unawaited(
            _handleClosed(
              reason: 'paths_stream_error: $error',
              closeUnderlying: true,
            ),
          );
        },
        onDone: () {
          if (_connection.isClosed) {
            unawaited(
              _handleClosed(
                reason: 'connection_closed',
                closeUnderlying: closeConnectionOnClose,
              ),
            );
          }
        },
      );
      // Immediately inspect current paths so a Direct -> Relay degradation
      // that happened during `openBiStream()` before `pathsStream.listen()`
      // attached can never be missed.
      final currentPaths = _connection.paths;
      if (selectBestDirectPath(
            currentPaths,
            maxAcceptableRttMs: maxAcceptableRttMs,
          ) ==
          null) {
        _handlePathUpdate(currentPaths);
      }
    }
    unawaited(_readLoop());
  }

  static int _nextChannelSeq = 0;
  static DateTime _utcNow() => DateTime.now().toUtc();

  final IrohConnectionHandle _connection;
  final IrohBiStream _controlStream;
  final DateTime Function() _clock;
  final IrohStreamReader _reader;

  /// Hard byte cap enforced on inbound and outbound control frames.
  final int maxFrameBytes;

  /// Optional RTT ceiling in milliseconds above which a Direct path is treated
  /// as degraded.
  final int? maxAcceptableRttMs;

  /// Grace window before closing a connection whose Direct UDP path degraded to
  /// Relay-only and failed to recover.
  final Duration degradedGracePeriod;

  /// Whether [close] also closes the underlying QUIC [IrohConnectionHandle].
  final bool closeConnectionOnClose;

  final StreamController<HubEnvelope> _incomingController =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _healthController =
      StreamController<HubLinkHealth>.broadcast();
  final Completer<void> _closeCompleter = Completer<void>();

  StreamSubscription<List<IrohPathSnapshot>>? _pathsSub;
  Timer? _degradedTimer;
  Future<void> _writeQueue = Future<void>.value();
  late HubLinkHealth _currentHealth;
  bool _closed = false;

  /// Underlying iroh QUIC connection handle.
  IrohConnectionHandle get connection => _connection;

  /// Latest health telemetry snapshot emitted by this channel.
  HubLinkHealth get currentHealth => _currentHealth;

  @override
  final String channelId;

  @override
  HubTransportKind get kind => HubTransportKind.irohP2p;

  @override
  final String? pinnedNodeId;

  @override
  bool get isOpen => !_closed && !_connection.isClosed;

  @override
  Stream<HubEnvelope> get incoming => _incomingController.stream;

  @override
  Stream<HubLinkHealth> get healthStream => _healthController.stream;

  @override
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  }) {
    if (maxFrameBytes <= 0) {
      throw ArgumentError.value(
        maxFrameBytes,
        'maxFrameBytes',
        'Must be strictly positive (> 0).',
      );
    }
    if (!isOpen) {
      throw const HubRelayException('iroh control channel is closed.');
    }
    final effectiveCap = maxFrameBytes < this.maxFrameBytes
        ? maxFrameBytes
        : this.maxFrameBytes;
    final Uint8List framed;
    try {
      framed = encodeControlFrame(encodedJson, maxFrameBytes: effectiveCap);
    } on IrohFramingException catch (err) {
      throw HubRelayException(
        err.message,
        code: err.code == 'frame_too_large' ? 'payload_too_large' : err.code,
      );
    }
    _writeQueue = _writeQueue
        .then<void>((_) async {
          if (_closed || _connection.isClosed) return;
          await _controlStream.writeBytes(framed);
        })
        .catchError((Object err, StackTrace _) {
          unawaited(
            _handleClosed(
              reason: 'control_write_failed: $err',
              closeUnderlying: closeConnectionOnClose,
            ),
          );
        });
  }

  /// Waits until all queued outbound control frames have been flushed to the
  /// underlying [IrohBiStream] (primarily useful in deterministic tests).
  Future<void> flushOutbound() => _writeQueue;

  @override
  Future<void> close([int? code, String? reason]) async {
    await _handleClosed(
      code: code ?? 0,
      reason: reason,
      closeUnderlying: closeConnectionOnClose,
    );
  }

  void _handlePathUpdate(List<IrohPathSnapshot> paths) {
    if (_closed) return;
    final direct = selectBestDirectPath(
      paths,
      maxAcceptableRttMs: maxAcceptableRttMs,
    );
    if (direct != null) {
      _degradedTimer?.cancel();
      _degradedTimer = null;
      _emitHealth(
        HubLinkHealth(
          kind: HubTransportKind.irohP2p,
          connected: isOpen,
          rttMs: direct.rttMs,
          lastActivityAt: _clock(),
          degraded: false,
          networkId: _currentHealth.networkId,
        ),
      );
      return;
    }

    // Direct UDP path lost or exceeded maxAcceptableRttMs: mark degraded and
    // start a deterministic grace timer before forcing fallback to Relay WS.
    final fallbackRtt = paths.isNotEmpty ? paths.first.rttMs : _currentHealth.rttMs;
    _emitHealth(
      HubLinkHealth(
        kind: HubTransportKind.irohP2p,
        connected: isOpen,
        rttMs: fallbackRtt,
        lastActivityAt: _clock(),
        degraded: true,
        failureReason: 'direct_path_degraded',
        networkId: _currentHealth.networkId,
      ),
    );
    _degradedTimer ??= Timer(degradedGracePeriod, () {
      _degradedTimer = null;
      if (_closed) return;
      unawaited(
        _handleClosed(
          reason: 'direct_path_degraded_timeout',
          degraded: true,
          closeUnderlying: true,
        ),
      );
    });
  }

  Future<void> _readLoop() async {
    try {
      while (!_closed) {
        final frameBytes = await _reader.readLengthPrefixedFrame(
          maxFrameBytes: maxFrameBytes,
        );
        if (frameBytes == null) {
          await _handleClosed(
            reason: 'peer_closed_control_stream',
            closeUnderlying: closeConnectionOnClose,
          );
          return;
        }
        final envelope = decodeHubEnvelopeBytes(frameBytes);
        _emitHealth(
          _currentHealth.copyWith(
            connected: isOpen,
            lastActivityAt: _clock(),
          ),
        );
        if (!_incomingController.isClosed) {
          _incomingController.add(envelope);
        }
      }
    } on IrohFramingException catch (err, stackTrace) {
      if (!_incomingController.isClosed) {
        _incomingController.addError(err, stackTrace);
      }
      await _handleClosed(
        reason: err.code ?? 'framing_error',
        closeUnderlying: true,
      );
    } catch (err, stackTrace) {
      if (!_closed) {
        if (!_incomingController.isClosed) {
          _incomingController.addError(err, stackTrace);
        }
        await _handleClosed(
          reason: 'control_read_error: $err',
          closeUnderlying: closeConnectionOnClose,
        );
      }
    }
  }

  void _emitHealth(HubLinkHealth health) {
    _currentHealth = health;
    if (!_healthController.isClosed) {
      _healthController.add(health);
    }
  }

  Future<void> _handleClosed({
    int code = 0,
    String? reason,
    bool degraded = false,
    required bool closeUnderlying,
  }) async {
    if (_closed) {
      await _closeCompleter.future;
      return;
    }
    _closed = true;
    _degradedTimer?.cancel();
    _degradedTimer = null;
    unawaited(_pathsSub?.cancel());
    _pathsSub = null;

    // Close the underlying QUIC connection BEFORE cancelling the stream reader
    // or closing the control stream so native FFI implementations (such as
    // iroh_flutter 1.7 whose RecvStream.read holds an async Tokio Mutex) wake
    // any blocked read immediately without deadlocking teardown.
    if (closeUnderlying && !_connection.isClosed) {
      try {
        await _connection.close(code: code, reason: reason);
      } catch (_) {
        // Ignore connection close races.
      }
    }
    try {
      await _controlStream.close(reason);
    } catch (_) {
      // Ignore already-closed QUIC stream teardown errors.
    }
    await _reader.cancel();

    _emitHealth(
      HubLinkHealth(
        kind: HubTransportKind.irohP2p,
        connected: false,
        rttMs: _currentHealth.rttMs,
        lastActivityAt: _clock(),
        degraded: degraded || _currentHealth.degraded,
        failureReason: reason ?? _currentHealth.failureReason,
        networkId: _currentHealth.networkId,
      ),
    );
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
    if (!_healthController.isClosed) {
      await _healthController.close();
    }
    if (!_closeCompleter.isCompleted) {
      _closeCompleter.complete();
    }
  }
}

/// Independent-QUIC-stream [HubBinaryTransferChannel] transferring raw binary
/// file reads and resumable upload chunks directly over [IrohConnectionHandle]
/// with zero base64 inflation and zero HTTP encapsulation (`PLG-43`).
final class IrohBinaryTransferChannel implements HubBinaryTransferChannel {
  IrohBinaryTransferChannel({
    required this.connection,
    this.maxHeaderBytes = kDefaultIrohBinaryHeaderMaxBytes,
    this.defaultMaxPayloadBytes = kDefaultIrohBinaryPayloadMaxBytes,
  }) {
    if (maxHeaderBytes <= 0) {
      throw ArgumentError.value(
        maxHeaderBytes,
        'maxHeaderBytes',
        'Must be strictly positive (> 0).',
      );
    }
    if (defaultMaxPayloadBytes <= 0) {
      throw ArgumentError.value(
        defaultMaxPayloadBytes,
        'defaultMaxPayloadBytes',
        'Must be strictly positive (> 0).',
      );
    }
  }

  /// Active iroh QUIC connection used to open per-transfer data bi-streams.
  final IrohConnectionHandle connection;

  /// Hard cap on JSON metadata headers exchanged on binary streams.
  final int maxHeaderBytes;

  /// Default ceiling on raw binary payloads when callers omit `maxBytes`.
  final int defaultMaxPayloadBytes;

  @override
  HubTransportKind get kind => HubTransportKind.irohP2p;

  @override
  Future<HubFileTransferChunkResult> uploadChunk({
    required String nodeId,
    required String transferId,
    required int offset,
    required List<int> chunkBytes,
    bool isLast = false,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
  }) async {
    if (offset < 0) {
      throw ArgumentError.value(offset, 'offset', 'Cannot be negative.');
    }
    if (cancelToken?.isCancelled ?? false) {
      throw const HubRelayCancelledException();
    }
    if (timeout != null && timeout <= Duration.zero) {
      throw const HubRelayException(
        'Chunk upload timed out before opening iroh bi-stream.',
        code: 'timeout',
      );
    }
    if (connection.isClosed) {
      throw const HubRelayException(
        'iroh connection is closed.',
        code: 'connection_closed',
      );
    }
    if (chunkBytes.length > defaultMaxPayloadBytes) {
      throw HubRelayException(
        'Chunk payload (${chunkBytes.length} bytes) exceeds maximum limit ($defaultMaxPayloadBytes bytes).',
        statusCode: 413,
        code: 'payload_too_large',
      );
    }

    var timedOut = false;
    IrohBiStream? activeStream;
    IrohStreamReader? reader;
    Timer? timer;
    Completer<IrohBiStream>? openCompleter;

    void abortActive(String reason) {
      final stream = activeStream;
      if (stream != null) {
        unawaited(stream.close(reason));
      }
    }

    void onCancel() {
      abortActive('cancelled');
      final pending = openCompleter;
      if (pending != null && !pending.isCompleted) {
        pending.completeError(const HubRelayCancelledException());
      }
    }

    cancelToken?.addListener(onCancel);
    if (timeout != null) {
      timer = Timer(timeout, () {
        timedOut = true;
        abortActive('timeout');
        final pending = openCompleter;
        if (pending != null && !pending.isCompleted) {
          pending.completeError(
            const HubRelayException(
              'Timed out during iroh chunk upload.',
              code: 'timeout',
            ),
          );
        }
      });
    }

    try {
      final stream = await _openBiStreamGuarded(
        setCompleter: (c) => openCompleter = c,
        isCancelled: () => cancelToken?.isCancelled ?? false,
        isTimedOut: () => timedOut,
        timeoutMessage: 'Timed out opening iroh bi-stream for chunk upload.',
      );
      activeStream = stream;
      reader = IrohStreamReader(stream.readChunks());

      final requestHeader = IrohBinaryRequestHeader.transferChunkPut(
        nodeId: nodeId,
        transferId: transferId,
        offset: offset,
        isLast: isLast,
        contentLength: chunkBytes.length,
      );
      await stream.writeBytes(
        requestHeader.encodeFrame(maxHeaderBytes: maxHeaderBytes),
      );
      if (chunkBytes.isNotEmpty) {
        await stream.writeBytes(chunkBytes);
      }
      await stream.finish();

      final responseBytes = await reader.readLengthPrefixedFrame(
        maxFrameBytes: maxHeaderBytes,
      );
      _throwIfCancelledOrTimedOut(
        cancelToken: cancelToken,
        timedOut: timedOut,
        timeoutMessage: 'Timed out waiting for iroh chunk upload response.',
      );
      if (responseBytes == null) {
        throw const HubRelayException(
          'Peer closed binary transfer stream without sending a response header.',
          code: 'unexpected_eof',
        );
      }
      final responseHeader = IrohBinaryResponseHeader.fromJson(
        decodeJsonObjectBytes(responseBytes),
      );
      if (responseHeader.statusCode < 200 || responseHeader.statusCode >= 300) {
        throw HubRelayException(
          responseHeader.error ??
              'Chunk upload failed with status ${responseHeader.statusCode}.',
          statusCode: responseHeader.statusCode,
          code: responseHeader.statusCode == 413
              ? 'payload_too_large'
              : 'transfer_failed',
        );
      }
      return HubFileTransferChunkResult(
        transferId: responseHeader.transferId ?? transferId,
        receivedOffset:
            responseHeader.receivedOffset ?? (offset + chunkBytes.length),
      );
    } on HubRelayCancelledException {
      rethrow;
    } on HubRelayException {
      _throwIfCancelledOrTimedOut(
        cancelToken: cancelToken,
        timedOut: timedOut,
        timeoutMessage: 'Timed out during iroh chunk upload.',
      );
      rethrow;
    } on IrohFramingException catch (err) {
      _throwIfCancelledOrTimedOut(
        cancelToken: cancelToken,
        timedOut: timedOut,
        timeoutMessage: 'Timed out during iroh chunk upload.',
      );
      throw HubRelayException(
        err.message,
        statusCode: err.code == 'frame_too_large' || err.code == 'payload_too_large'
            ? 413
            : 400,
        code: err.code,
      );
    } catch (_) {
      _throwIfCancelledOrTimedOut(
        cancelToken: cancelToken,
        timedOut: timedOut,
        timeoutMessage: 'Timed out during iroh chunk upload.',
      );
      rethrow;
    } finally {
      timer?.cancel();
      cancelToken?.removeListener(onCancel);
      await reader?.cancel();
      if (activeStream != null) {
        await activeStream.close();
      }
    }
  }

  @override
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
  }) async {
    final cleanPath = path?.trim() ?? '';
    final cleanSessionId = sessionId?.trim() ?? '';
    final cleanEntryId = entryId?.trim() ?? '';
    final cleanAssetId = assetId?.trim() ?? '';
    final hasAssetTarget =
        cleanSessionId.isNotEmpty &&
        cleanEntryId.isNotEmpty &&
        cleanAssetId.isNotEmpty;
    if (!hasAssetTarget && cleanPath.isEmpty) {
      throw const HubRelayException(
        'fetchRawStream requires either path or (sessionId, entryId, assetId).',
        code: 'invalid_payload',
      );
    }
    if (maxBytes != null && maxBytes <= 0) {
      throw ArgumentError.value(
        maxBytes,
        'maxBytes',
        'Must be strictly positive (> 0).',
      );
    }
    if (cancelToken?.isCancelled ?? false) {
      throw const HubRelayCancelledException();
    }
    if (timeout != null && timeout <= Duration.zero) {
      throw const HubRelayException(
        'Raw file stream timed out before opening iroh bi-stream.',
        code: 'timeout',
      );
    }
    if (connection.isClosed) {
      throw const HubRelayException(
        'iroh connection is closed.',
        code: 'connection_closed',
      );
    }

    final effectiveMaxBytes = maxBytes ?? defaultMaxPayloadBytes;

    var timedOut = false;
    IrohBiStream? activeStream;
    IrohStreamReader? reader;
    Timer? timer;
    Completer<IrohBiStream>? openCompleter;

    void abortActive(String reason) {
      final stream = activeStream;
      if (stream != null) {
        unawaited(stream.close(reason));
      }
    }

    void onCancel() {
      abortActive('cancelled');
      final pending = openCompleter;
      if (pending != null && !pending.isCompleted) {
        pending.completeError(const HubRelayCancelledException());
      }
    }

    cancelToken?.addListener(onCancel);
    if (timeout != null) {
      timer = Timer(timeout, () {
        timedOut = true;
        abortActive('timeout');
        final pending = openCompleter;
        if (pending != null && !pending.isCompleted) {
          pending.completeError(
            const HubRelayException(
              'Timed out waiting for iroh raw file stream.',
              code: 'timeout',
            ),
          );
        }
      });
    }

    try {
      final stream = await _openBiStreamGuarded(
        setCompleter: (c) => openCompleter = c,
        isCancelled: () => cancelToken?.isCancelled ?? false,
        isTimedOut: () => timedOut,
        timeoutMessage: 'Timed out opening iroh bi-stream for raw file stream.',
      );
      activeStream = stream;
      reader = IrohStreamReader(stream.readChunks());

      final requestHeader = IrohBinaryRequestHeader.fileRawGet(
        nodeId: nodeId,
        path: cleanPath.isNotEmpty ? cleanPath : null,
        workspacePath: workspacePath,
        sessionId: hasAssetTarget ? cleanSessionId : null,
        entryId: hasAssetTarget ? cleanEntryId : null,
        assetId: hasAssetTarget ? cleanAssetId : null,
        traceEntryId: hasAssetTarget ? traceEntryId : null,
        maxWidth: maxWidth,
        ifNoneMatch: ifNoneMatch,
        maxBytes: effectiveMaxBytes,
      );
      await stream.writeBytes(
        requestHeader.encodeFrame(maxHeaderBytes: maxHeaderBytes),
      );
      await stream.finish();

      final headerBytes = await reader.readLengthPrefixedFrame(
        maxFrameBytes: maxHeaderBytes,
      );
      _throwIfCancelledOrTimedOut(
        cancelToken: cancelToken,
        timedOut: timedOut,
        timeoutMessage: 'Timed out waiting for iroh raw file stream.',
      );
      if (headerBytes == null) {
        throw const HubRelayException(
          'Peer closed raw file stream without sending a response header.',
          code: 'unexpected_eof',
        );
      }
      final header = IrohBinaryResponseHeader.fromJson(
        decodeJsonObjectBytes(headerBytes),
      );
      if (header.statusCode == 304 || header.notModified) {
        return HubRemoteFileBytesResult(
          bytes: Uint8List(0),
          mimeType: header.contentType,
          etag: header.etag,
          contentLength: header.contentLength,
          notModified: true,
        );
      }
      if (header.statusCode < 200 || header.statusCode >= 300) {
        throw HubRelayException(
          header.error ??
              'Raw file stream failed with status ${header.statusCode}.',
          statusCode: header.statusCode,
          code: header.statusCode == 413
              ? 'payload_too_large'
              : 'file_stream_failed',
        );
      }
      if (header.contentLength != null &&
          header.contentLength! > effectiveMaxBytes) {
        throw HubRelayException(
          'Declared raw file stream (${header.contentLength} bytes) exceeds maximum limit ($effectiveMaxBytes bytes).',
          statusCode: 413,
          code: 'payload_too_large',
        );
      }

      final payload = await reader.readRemainingBytes(
        maxBytes: effectiveMaxBytes,
      );
      _throwIfCancelledOrTimedOut(
        cancelToken: cancelToken,
        timedOut: timedOut,
        timeoutMessage: 'Timed out reading iroh raw file stream.',
      );

      if (header.contentLength != null &&
          payload.length != header.contentLength!) {
        throw IrohFramingException(
          'Raw file stream length (${payload.length} bytes) did not match declared contentLength (${header.contentLength} bytes).',
          code: 'truncated_payload',
          declaredBytes: header.contentLength,
        );
      }

      return HubRemoteFileBytesResult(
        bytes: payload,
        mimeType: header.contentType,
        etag: header.etag,
        contentLength: header.contentLength ?? payload.length,
        notModified: false,
      );
    } on HubRelayCancelledException {
      rethrow;
    } on HubRelayException {
      _throwIfCancelledOrTimedOut(
        cancelToken: cancelToken,
        timedOut: timedOut,
        timeoutMessage: 'Timed out reading iroh raw file stream.',
      );
      rethrow;
    } on IrohFramingException catch (err) {
      _throwIfCancelledOrTimedOut(
        cancelToken: cancelToken,
        timedOut: timedOut,
        timeoutMessage: 'Timed out reading iroh raw file stream.',
      );
      if (err.code == 'truncated_payload') {
        rethrow;
      }
      throw HubRelayException(
        err.message,
        statusCode: err.code == 'frame_too_large' || err.code == 'payload_too_large'
            ? 413
            : 400,
        code: err.code == 'frame_too_large' ? 'payload_too_large' : err.code,
      );
    } catch (_) {
      _throwIfCancelledOrTimedOut(
        cancelToken: cancelToken,
        timedOut: timedOut,
        timeoutMessage: 'Timed out reading iroh raw file stream.',
      );
      rethrow;
    } finally {
      timer?.cancel();
      cancelToken?.removeListener(onCancel);
      await reader?.cancel();
      if (activeStream != null) {
        await activeStream.close();
      }
    }
  }

  Future<IrohBiStream> _openBiStreamGuarded({
    required void Function(Completer<IrohBiStream>?) setCompleter,
    required bool Function() isCancelled,
    required bool Function() isTimedOut,
    required String timeoutMessage,
  }) {
    if (isCancelled()) {
      return Future<IrohBiStream>.error(const HubRelayCancelledException());
    }
    if (isTimedOut()) {
      return Future<IrohBiStream>.error(
        HubRelayException(timeoutMessage, code: 'timeout'),
      );
    }

    final completer = Completer<IrohBiStream>();
    setCompleter(completer);

    Future<IrohBiStream>.sync(() => connection.openBiStream()).then<void>(
      (stream) {
        setCompleter(null);
        if (completer.isCompleted || isCancelled() || isTimedOut()) {
          // Close late-opened stream immediately to prevent QUIC stream leaks.
          unawaited(
            stream.close(isCancelled() ? 'cancelled' : 'timeout'),
          );
          if (!completer.isCompleted) {
            if (isCancelled()) {
              completer.completeError(const HubRelayCancelledException());
            } else {
              completer.completeError(
                HubRelayException(timeoutMessage, code: 'timeout'),
              );
            }
          }
          return;
        }
        completer.complete(stream);
      },
      onError: (Object error, StackTrace stackTrace) {
        setCompleter(null);
        if (completer.isCompleted) return;
        if (isCancelled()) {
          completer.completeError(const HubRelayCancelledException());
        } else if (isTimedOut()) {
          completer.completeError(
            HubRelayException(timeoutMessage, code: 'timeout'),
          );
        } else {
          completer.completeError(error, stackTrace);
        }
      },
    );

    return completer.future;
  }

  static void _throwIfCancelledOrTimedOut({
    required HubRelayCancellationToken? cancelToken,
    required bool timedOut,
    required String timeoutMessage,
  }) {
    if (cancelToken?.isCancelled ?? false) {
      throw const HubRelayCancelledException();
    }
    if (timedOut) {
      throw HubRelayException(timeoutMessage, code: 'timeout');
    }
  }
}
