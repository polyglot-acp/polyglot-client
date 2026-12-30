import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../http/polyglot_http_client.dart';
import 'hub_protocol_types.dart';

Map<String, Object?> _asJsonMap(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) {
    return raw.map((key, value) => MapEntry(key.toString(), value));
  }
  return const <String, Object?>{};
}

List<Map<String, Object?>> _asJsonMapList(Object? raw) {
  if (raw is! List) return const <Map<String, Object?>>[];
  return raw.map(_asJsonMap).toList(growable: false);
}

String _asString(Object? raw, {String fallback = ''}) =>
    raw is String ? raw : fallback;

/// Active WebSocket connection to a `polyglot-server` Hub.
final class HubWebSocketConnection {
  HubWebSocketConnection._(this._socket) {
    _socketSub = _socket.listen(
      (raw) {
        if (raw is! String) return;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            _incomingController.add(HubEnvelope.fromJson(_asJsonMap(decoded)));
          }
        } catch (err) {
          _incomingController.addError(err);
        }
      },
      onError: (Object err, StackTrace st) {
        if (!_incomingController.isClosed) {
          _incomingController.addError(err, st);
        }
      },
      onDone: () {
        _closeCode = _socket.closeCode;
        _closeReason = _socket.closeReason;
        _closed = true;
        if (!_doneCompleter.isCompleted) {
          _doneCompleter.complete();
        }
        unawaited(_incomingController.close());
      },
    );
  }

  final WebSocket _socket;
  final StreamController<HubEnvelope> _incomingController =
      StreamController<HubEnvelope>.broadcast();
  final Completer<void> _doneCompleter = Completer<void>();
  StreamSubscription<dynamic>? _socketSub;
  bool _closed = false;
  int? _closeCode;
  String? _closeReason;

  /// Stream of decoded incoming [HubEnvelope] frames.
  Stream<HubEnvelope> get incoming => _incomingController.stream;

  /// Completes when the underlying WebSocket closes.
  Future<void> get done => _doneCompleter.future;

  /// RFC 6455 WebSocket close status code reported when the socket closed
  /// (for example `1009` / [WebSocketStatus.messageTooBig]), if available.
  int? get closeCode => _closeCode ?? _socket.closeCode;

  /// Optional WebSocket close reason reported when the socket closed.
  String? get closeReason => _closeReason ?? _socket.closeReason;

  /// Hard client-side outbound WebSocket frame ceiling (12 MiB UTF-8 JSON),
  /// kept safely below `polyglot-server`'s 16 MiB `defaultMaxMessageSize`.
  static const int defaultMaxOutboundFrameBytes = 12 * 1024 * 1024;

  bool get isClosed => _closed || _socket.readyState != WebSocket.open;

  void send(
    HubEnvelope envelope, {
    int maxFrameBytes = defaultMaxOutboundFrameBytes,
  }) {
    sendEncoded(jsonEncode(envelope.toJson()), maxFrameBytes: maxFrameBytes);
  }

  /// Sends a pre-encoded JSON frame after verifying its UTF-8 byte length stays
  /// within [maxFrameBytes].
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = defaultMaxOutboundFrameBytes,
  }) {
    if (isClosed) {
      throw const HubRelayException('WebSocket connection is closed.');
    }
    final byteLength = utf8.encode(encodedJson).length;
    if (maxFrameBytes > 0 && byteLength > maxFrameBytes) {
      throw HubRelayException(
        'Outbound WebSocket frame ($byteLength bytes) exceeds maximum limit ($maxFrameBytes bytes).',
        code: 'payload_too_large',
      );
    }
    _socket.add(encodedJson);
  }

  Future<void> close([
    int code = WebSocketStatus.normalClosure,
    String? reason,
  ]) async {
    _closed = true;
    try {
      await _socket.close(code, reason);
    } catch (_) {
      // Ignore close races on already-closed sockets.
    }
    await _socketSub?.cancel();
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
  }
}

/// Pure `dart:io` HTTP + WebSocket client for `polyglot-server` (Hub Protocol v1).
final class HubRelayClient {
  const HubRelayClient({
    this.requestTimeout = const Duration(seconds: 12),
    this.pingInterval = const Duration(seconds: 25),
  });

  final Duration requestTimeout;
  final Duration? pingInterval;

  HttpClient _createHttpClient(Uri uri) =>
      PolyglotHttpClient.create(connectionTimeout: requestTimeout);

  Future<HubHealthInfo> checkHealth(Uri baseUri) async {
    final uri = resolveHubEndpoint(baseUri, '/v1/health');
    final json = await _requestJson('GET', uri);
    return HubHealthInfo.fromJson(json);
  }

  Future<HubPairResponse> pair(
    Uri baseUri, {
    required String pairingCode,
    required String deviceName,
    String role = 'dual',
  }) async {
    final uri = resolveHubEndpoint(baseUri, '/v1/pair');
    final json = await _requestJson(
      'POST',
      uri,
      body: <String, Object?>{
        'pairingCode': pairingCode.trim(),
        'deviceName': deviceName.trim(),
        'role': role,
      },
    );
    return HubPairResponse.fromJson(json);
  }

  Future<List<HubNodeInfo>> listNodes(
    Uri baseUri, {
    required String token,
  }) async {
    final uri = resolveHubEndpoint(baseUri, '/v1/nodes');
    final json = await _requestJson('GET', uri, bearerToken: token);
    return _asJsonMapList(json['nodes'])
        .map(HubNodeInfo.fromJson)
        .toList(growable: false);
  }

  /// Mints a new single-use pairing code for another device via
  /// `POST /v1/pairing-codes` using an existing paired device's bearer token.
  Future<HubPairingCodeResponse> mintPairingCode(
    Uri baseUri, {
    required String token,
    int ttlSeconds = 600,
    String? label,
  }) async {
    final uri = resolveHubEndpoint(baseUri, '/v1/pairing-codes');
    final json = await _requestJson(
      'POST',
      uri,
      bearerToken: token,
      body: <String, Object?>{
        'ttlSeconds': ttlSeconds,
        if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
      },
    );
    return HubPairingCodeResponse.fromJson(json);
  }

  Future<HubWebSocketConnection> connectWebSocket(
    Uri baseUri, {
    required String token,
    Duration? pingInterval,
  }) async {
    final wsUri = resolveHubEndpoint(baseUri, '/v1/ws', ws: true);
    final httpClient = _createHttpClient(wsUri);
    try {
      final socket = await WebSocket.connect(
        wsUri.toString(),
        headers: <String, Object>{
          HttpHeaders.authorizationHeader: 'Bearer $token',
        },
        customClient: httpClient,
      ).timeout(requestTimeout);
      final effectivePing = pingInterval ?? this.pingInterval;
      if (effectivePing != null && effectivePing > Duration.zero) {
        socket.pingInterval = effectivePing;
      }
      return HubWebSocketConnection._(socket);
    } on TimeoutException {
      httpClient.close(force: true);
      throw HubRelayException('Timed out connecting to $wsUri');
    } on SocketException catch (err) {
      httpClient.close(force: true);
      throw HubRelayException('Cannot reach $wsUri: ${err.message}');
    } on WebSocketException catch (err) {
      httpClient.close(force: true);
      final statusCode =
          err.httpStatusCode ?? _extractHttpStatusCode(err.message);
      final statusSuffix = statusCode != null ? ' (HTTP $statusCode)' : '';
      throw HubRelayException(
        'WebSocket handshake failed$statusSuffix: ${err.message}',
        statusCode: statusCode,
      );
    }
  }

  static int? _extractHttpStatusCode(String message) {
    final match = RegExp(
      r'HTTP status code:\s*(\d{3})',
      caseSensitive: false,
    ).firstMatch(message);
    return match != null ? int.tryParse(match.group(1)!) : null;
  }

  /// Uploads a single raw binary chunk for `node.file.transfer.*` via
  /// `PUT /v1/nodes/{nodeId}/transfers/{transferId}/chunks`.
  Future<HubFileTransferChunkResult> uploadFileTransferChunk({
    required Uri baseUri,
    required String token,
    required String nodeId,
    required String transferId,
    required int offset,
    required List<int> chunkBytes,
    bool isLast = false,
    HubRelayCancellationToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }
    final query = <String, String>{
      'offset': '$offset',
      if (isLast) 'isLast': 'true',
    };
    final uri = baseUri.replace(
      path:
          '${baseUri.path.endsWith('/') ? baseUri.path.substring(0, baseUri.path.length - 1) : baseUri.path}'
          '/v1/nodes/${Uri.encodeComponent(nodeId)}'
          '/transfers/${Uri.encodeComponent(transferId)}/chunks',
      queryParameters: query,
    );
    final client = _createHttpClient(uri);
    void cancelListener() {
      try {
        client.close(force: true);
      } catch (_) {}
    }

    cancelToken?.addListener(cancelListener);
    try {
      final req = await client.openUrl('PUT', uri).timeout(requestTimeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      req.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/octet-stream',
      );
      if (token.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      req.contentLength = chunkBytes.length;
      req.add(chunkBytes);
      final resp = await req.close().timeout(requestTimeout);
      final rawBody = await utf8.decoder
          .bind(resp)
          .join()
          .timeout(requestTimeout);
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      Map<String, Object?> decoded = const <String, Object?>{};
      if (rawBody.trim().isNotEmpty) {
        decoded = _asJsonMap(jsonDecode(rawBody));
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final message = _asString(
          decoded['error'],
          fallback: 'HTTP ${resp.statusCode} uploading chunk to ${uri.path}',
        );
        throw HubRelayException(message, statusCode: resp.statusCode);
      }
      return HubFileTransferChunkResult.fromJson(decoded);
    } on HubRelayCancelledException {
      rethrow;
    } on TimeoutException {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      throw HubRelayException(
        'Uploading chunk to ${uri.path} timed out.',
        statusCode: 408,
      );
    } on SocketException catch (err) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      throw HubRelayException(
        'Cannot reach ${uri.authority}: ${err.message}',
        statusCode: 503,
      );
    } catch (_) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      rethrow;
    } finally {
      cancelToken?.removeListener(cancelListener);
      client.close(force: true);
    }
  }

  /// Default hard byte ceiling enforced by [fetchRemoteFileBytes] (64 MiB).
  static const int defaultMaxRemoteFileStreamBytes = 64 * 1024 * 1024;
  static const int _maxErrorResponseBodyBytes = 64 * 1024;

  /// Downloads raw binary file bytes from a remote node via
  /// `GET /v1/nodes/{nodeId}/files/raw`.
  ///
  /// When [ifNoneMatch] matches the target node's current ETag, returns a
  /// result with `notModified: true` and empty bytes. Rejects responses
  /// exceeding [maxBytes] (defaults to [defaultMaxRemoteFileStreamBytes]) to
  /// bound client memory usage.
  Future<HubRemoteFileBytesResult> fetchRemoteFileBytes({
    required Uri baseUri,
    required String token,
    required String nodeId,
    required String path,
    String? workspacePath,
    int? maxWidth,
    String? ifNoneMatch,
    int? maxBytes,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
  }) => _fetchRemoteRawStream(
    baseUri: baseUri,
    token: token,
    nodeId: nodeId,
    label: path,
    query: <String, String>{
      'path': path,
      if (workspacePath != null && workspacePath.trim().isNotEmpty)
        'workspacePath': workspacePath.trim(),
      if (maxWidth != null && maxWidth > 0) 'maxWidth': '$maxWidth',
    },
    ifNoneMatch: ifNoneMatch,
    maxBytes: maxBytes,
    timeout: timeout,
    cancelToken: cancelToken,
  );

  /// Downloads raw binary bytes for a catalog entry image asset from a remote
  /// node via `GET /v1/nodes/{nodeId}/files/raw` (`ADR 0007 §4.5, §4.8`).
  ///
  /// Uses exact mutually-exclusive entry-asset query parameters (`sessionId`,
  /// `entryId`, `assetId`, optional `traceEntryId`, optional `maxWidth`) plus
  /// `If-None-Match` conditional caching.
  Future<HubRemoteFileBytesResult> fetchRemoteEntryAssetBytes({
    required Uri baseUri,
    required String token,
    required String nodeId,
    required String sessionId,
    required String entryId,
    required String assetId,
    String? traceEntryId,
    int? maxWidth,
    String? ifNoneMatch,
    int? maxBytes,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
  }) => _fetchRemoteRawStream(
    baseUri: baseUri,
    token: token,
    nodeId: nodeId,
    label: '$sessionId/$entryId/$assetId',
    query: <String, String>{
      'sessionId': sessionId,
      'entryId': entryId,
      'assetId': assetId,
      if (traceEntryId != null && traceEntryId.trim().isNotEmpty)
        'traceEntryId': traceEntryId.trim(),
      if (maxWidth != null && maxWidth > 0) 'maxWidth': '$maxWidth',
    },
    ifNoneMatch: ifNoneMatch,
    maxBytes: maxBytes,
    timeout: timeout,
    cancelToken: cancelToken,
  );

  Future<HubRemoteFileBytesResult> _fetchRemoteRawStream({
    required Uri baseUri,
    required String token,
    required String nodeId,
    required String label,
    required Map<String, String> query,
    String? ifNoneMatch,
    int? maxBytes,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException('File stream download cancelled');
    }
    final effectiveTimeout = timeout ?? const Duration(seconds: 30);
    final effectiveMaxBytes =
        (maxBytes != null && maxBytes > 0)
            ? maxBytes
            : defaultMaxRemoteFileStreamBytes;
    final basePath = baseUri.path.endsWith('/')
        ? baseUri.path.substring(0, baseUri.path.length - 1)
        : baseUri.path;
    final uri = baseUri.replace(
      path: '$basePath/v1/nodes/${Uri.encodeComponent(nodeId)}/files/raw',
      queryParameters: query,
    );
    final client = _createHttpClient(uri);
    void cancelListener() {
      try {
        client.close(force: true);
      } catch (_) {}
    }

    cancelToken?.addListener(cancelListener);
    try {
      final req = await client.openUrl('GET', uri).timeout(effectiveTimeout);
      if (token.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      final cleanIfNoneMatch = ifNoneMatch?.trim();
      if (cleanIfNoneMatch != null && cleanIfNoneMatch.isNotEmpty) {
        req.headers.set(HttpHeaders.ifNoneMatchHeader, cleanIfNoneMatch);
      }
      final resp = await req.close().timeout(effectiveTimeout);
      if (resp.statusCode == HttpStatus.notModified) {
        await resp.drain<void>().timeout(effectiveTimeout);
        final respEtag = resp.headers.value(HttpHeaders.etagHeader)?.trim();
        return HubRemoteFileBytesResult(
          bytes: Uint8List(0),
          mimeType: '',
          etag: (respEtag != null && respEtag.isNotEmpty)
              ? respEtag
              : cleanIfNoneMatch,
          contentLength: 0,
          notModified: true,
        );
      }
      final isSuccess = resp.statusCode >= 200 && resp.statusCode < 300;
      if (isSuccess && resp.contentLength > effectiveMaxBytes) {
        client.close(force: true);
        throw HubRelayException(
          'Remote file stream exceeds maximum allowed size ($effectiveMaxBytes bytes).',
          statusCode: HttpStatus.requestEntityTooLarge,
          code: 'file_too_large',
        );
      }
      final bodyLimit = isSuccess
          ? effectiveMaxBytes
          : _maxErrorResponseBodyBytes;
      final builder = BytesBuilder(copy: false);
      var receivedBytes = 0;
      await for (final chunk in resp.timeout(effectiveTimeout)) {
        if (cancelToken?.isCancelled == true) {
          throw const HubRelayCancelledException(
            'File stream download cancelled',
          );
        }
        receivedBytes += chunk.length;
        if (receivedBytes > bodyLimit) {
          client.close(force: true);
          if (isSuccess) {
            throw HubRelayException(
              'Remote file stream exceeds maximum allowed size ($effectiveMaxBytes bytes).',
              statusCode: HttpStatus.requestEntityTooLarge,
              code: 'file_too_large',
            );
          }
          break;
        }
        builder.add(chunk);
      }
      final rawBytes = builder.takeBytes();
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        String message = 'HTTP ${resp.statusCode} downloading $label';
        String? code;
        try {
          final decoded = _asJsonMap(jsonDecode(utf8.decode(rawBytes)));
          final errText = _asString(decoded['error']);
          if (errText.isNotEmpty) message = errText;
          final errCode = _asString(decoded['code']);
          if (errCode.isNotEmpty) code = errCode;
        } catch (_) {
          // Non-JSON error body; keep HTTP status summary.
        }
        throw HubRelayException(
          message,
          statusCode: resp.statusCode,
          code: code,
        );
      }
      final rawMime = resp.headers.value(HttpHeaders.contentTypeHeader) ?? '';
      final mimeType = rawMime.split(';').first.trim().isNotEmpty
          ? rawMime.split(';').first.trim()
          : 'application/octet-stream';
      final etag = resp.headers.value(HttpHeaders.etagHeader)?.trim();
      final declaredLen = resp.contentLength >= 0 ? resp.contentLength : null;
      return HubRemoteFileBytesResult(
        bytes: rawBytes,
        mimeType: mimeType,
        etag: (etag != null && etag.isNotEmpty) ? etag : null,
        contentLength: declaredLen,
      );
    } on HubRelayCancelledException {
      rethrow;
    } on TimeoutException {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException(
          'File stream download cancelled',
        );
      }
      throw HubRelayException(
        'Streaming remote file $label timed out.',
        statusCode: 504,
        code: 'stream_timeout',
      );
    } on SocketException catch (err) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException(
          'File stream download cancelled',
        );
      }
      throw HubRelayException(
        'Cannot reach ${uri.authority}: ${err.message}',
        statusCode: 503,
        code: 'network_error',
      );
    } catch (_) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException(
          'File stream download cancelled',
        );
      }
      rethrow;
    } finally {
      cancelToken?.removeListener(cancelListener);
      client.close(force: true);
    }
  }

  /// Streams raw binary file bytes to the Hub's synchronous pipe endpoint via
  /// `PUT /v1/nodes/{nodeId}/file-streams/{streamId}`.
  ///
  /// Enforces [timeout] across connection setup, body streaming, and response
  /// receipt, aborting the HTTP request and cancelling [body] on timeout so
  /// stalled consumers never leak local file handles or Hub stream slots.
  Future<void> uploadNodeFileStream({
    required Uri baseUri,
    required String token,
    required String nodeId,
    required String streamId,
    required Stream<List<int>> body,
    required String contentType,
    int? contentLength,
    String? etag,
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? const Duration(seconds: 60);
    final basePath = baseUri.path.endsWith('/')
        ? baseUri.path.substring(0, baseUri.path.length - 1)
        : baseUri.path;
    final uri = baseUri.replace(
      path:
          '$basePath/v1/nodes/${Uri.encodeComponent(nodeId)}'
          '/file-streams/${Uri.encodeComponent(streamId)}',
      queryParameters: null,
    );
    final client = _createHttpClient(uri);
    StreamSubscription<List<int>>? bodySub;
    StreamController<List<int>>? bridged;
    HttpClientRequest? req;
    try {
      req = await client.openUrl('PUT', uri).timeout(effectiveTimeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      req.headers.set(
        HttpHeaders.contentTypeHeader,
        contentType.trim().isNotEmpty
            ? contentType.trim()
            : 'application/octet-stream',
      );
      if (token.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      if (etag != null && etag.trim().isNotEmpty) {
        req.headers.set(HttpHeaders.etagHeader, etag.trim());
      }
      if (contentLength != null && contentLength >= 0) {
        req.contentLength = contentLength;
      }

      // Bridge the source stream so a timeout can deterministically cancel
      // the upstream file subscription while preserving backpressure.
      bridged = StreamController<List<int>>();
      bridged.onListen = () {
        bodySub = body.listen(
          (chunk) {
            if (!bridged!.isClosed) {
              bridged.add(chunk);
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!bridged!.isClosed) {
              bridged.addError(error, stackTrace);
            }
          },
          onDone: () {
            if (!bridged!.isClosed) {
              unawaited(bridged.close());
            }
          },
          cancelOnError: true,
        );
      };
      bridged.onPause = () => bodySub?.pause();
      bridged.onResume = () => bodySub?.resume();
      bridged.onCancel = () => bodySub?.cancel();

      final addFuture = req.addStream(bridged.stream);
      // Swallow post-abort rejection on the abandoned addStream future.
      unawaited(addFuture.then<void>((_) {}, onError: (_, _) {}));
      await addFuture.timeout(
        effectiveTimeout,
        onTimeout: () {
          unawaited(bodySub?.cancel());
          if (bridged != null && !bridged.isClosed) {
            unawaited(bridged.close());
          }
          try {
            req?.abort();
          } catch (_) {}
          client.close(force: true);
          throw TimeoutException(
            'Uploading file stream $streamId timed out.',
            effectiveTimeout,
          );
        },
      );
      final resp = await req.close().timeout(effectiveTimeout);
      final respBuilder = BytesBuilder(copy: false);
      var respBytesRead = 0;
      await for (final chunk in resp.timeout(effectiveTimeout)) {
        final remaining = _maxErrorResponseBodyBytes - respBytesRead;
        if (remaining > 0) {
          if (chunk.length <= remaining) {
            respBuilder.add(chunk);
            respBytesRead += chunk.length;
          } else {
            respBuilder.add(chunk.sublist(0, remaining));
            respBytesRead += remaining;
            break;
          }
        } else {
          break;
        }
      }
      final rawBody = utf8.decode(respBuilder.takeBytes(), allowMalformed: true);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        String message =
            'HTTP ${resp.statusCode} uploading file stream ${uri.path}';
        String? code;
        try {
          final decoded = _asJsonMap(jsonDecode(rawBody));
          final errText = _asString(decoded['error']);
          if (errText.isNotEmpty) message = errText;
          final errCode = _asString(decoded['code']);
          if (errCode.isNotEmpty) code = errCode;
        } catch (_) {}
        throw HubRelayException(
          message,
          statusCode: resp.statusCode,
          code: code,
        );
      }
    } on TimeoutException {
      throw HubRelayException(
        'Uploading file stream $streamId timed out.',
        statusCode: 504,
        code: 'stream_timeout',
      );
    } on SocketException catch (err) {
      throw HubRelayException(
        'Cannot reach ${uri.authority}: ${err.message}',
        statusCode: 503,
        code: 'network_error',
      );
    } finally {
      unawaited(bodySub?.cancel());
      if (bridged != null && !bridged.isClosed) {
        unawaited(bridged.close());
      }
      client.close(force: true);
    }
  }

  Future<Map<String, Object?>> _requestJson(
    String method,
    Uri uri, {
    String? bearerToken,
    Map<String, Object?>? body,
  }) async {
    final client = _createHttpClient(uri);
    try {
      final req = await client.openUrl(method, uri).timeout(requestTimeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (bearerToken != null && bearerToken.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
      }
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final resp = await req.close().timeout(requestTimeout);
      final rawBody = await utf8.decoder
          .bind(resp)
          .join()
          .timeout(requestTimeout);
      Map<String, Object?> decoded = const <String, Object?>{};
      if (rawBody.trim().isNotEmpty) {
        final parsed = jsonDecode(rawBody);
        decoded = _asJsonMap(parsed);
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final message = _asString(
          decoded['error'],
          fallback: 'HTTP ${resp.statusCode} from ${uri.path}',
        );
        throw HubRelayException(message, statusCode: resp.statusCode);
      }
      return decoded;
    } on TimeoutException {
      throw HubRelayException('Request to ${uri.path} timed out.');
    } on SocketException catch (err) {
      throw HubRelayException('Cannot reach ${uri.authority}: ${err.message}');
    } finally {
      client.close(force: true);
    }
  }
}
