import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'iroh_backend.dart';

/// Encodes [payload] with a 4-byte big-endian unsigned length prefix, enforcing
/// `0 < payload.length <= maxFrameBytes` before allocating the output frame.
Uint8List encodeLengthPrefixedBytes(
  List<int> payload, {
  int maxFrameBytes = kMaxIrohControlFrameBytes,
}) {
  if (payload.isEmpty) {
    throw const IrohFramingException(
      'Length-prefixed iroh frame payload cannot be empty.',
      code: 'empty_frame',
      declaredBytes: 0,
    );
  }
  if (maxFrameBytes > 0 && payload.length > maxFrameBytes) {
    throw IrohFramingException(
      'Outbound iroh frame (${payload.length} bytes) exceeds maximum limit ($maxFrameBytes bytes).',
      code: 'frame_too_large',
      declaredBytes: payload.length,
      maxBytes: maxFrameBytes,
    );
  }
  final out = Uint8List(4 + payload.length);
  final header = ByteData.sublistView(out, 0, 4);
  header.setUint32(0, payload.length, Endian.big);
  out.setRange(4, out.length, payload);
  return out;
}

/// Encodes a pre-serialized UTF-8 JSON control frame (`HubEnvelope`) with a
/// 4-byte big-endian length prefix while enforcing [maxFrameBytes].
Uint8List encodeControlFrame(
  String encodedJson, {
  int maxFrameBytes = kMaxIrohControlFrameBytes,
}) {
  final utf8Bytes = utf8.encode(encodedJson);
  return encodeLengthPrefixedBytes(utf8Bytes, maxFrameBytes: maxFrameBytes);
}

/// Serializes [envelope] into a 4-byte big-endian length-prefixed UTF-8 JSON
/// frame while enforcing [maxFrameBytes].
Uint8List encodeHubEnvelopeFrame(
  HubEnvelope envelope, {
  int maxFrameBytes = kMaxIrohControlFrameBytes,
}) => encodeControlFrame(
  jsonEncode(envelope.toJson()),
  maxFrameBytes: maxFrameBytes,
);

/// Decodes a UTF-8 JSON byte slice into a [HubEnvelope].
HubEnvelope decodeHubEnvelopeBytes(Uint8List frameBytes) {
  final Map<String, Object?> map = decodeJsonObjectBytes(frameBytes);
  return HubEnvelope.fromJson(map);
}

/// Decodes a UTF-8 JSON object byte slice into a normalized string-keyed map.
Map<String, Object?> decodeJsonObjectBytes(Uint8List frameBytes) {
  try {
    final text = utf8.decode(frameBytes);
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const IrohFramingException(
        'Expected JSON object frame on iroh stream.',
        code: 'invalid_json',
      );
    }
    return decoded.map((key, value) => MapEntry(key.toString(), value));
  } on IrohFramingException {
    rethrow;
  } on FormatException catch (err) {
    throw IrohFramingException(
      'Malformed UTF-8/JSON frame on iroh stream: ${err.message}',
      code: 'invalid_json',
    );
  }
}

/// Stateful incremental reader over a QUIC [IrohBiStream.readChunks] stream
/// supporting both length-prefixed JSON frames and subsequent raw binary
/// payload draining without losing trailing bytes across chunk boundaries
/// (`PLG-43`).
final class IrohStreamReader {
  IrohStreamReader(Stream<Uint8List> chunks)
    : _iterator = StreamIterator<Uint8List>(chunks);

  final StreamIterator<Uint8List> _iterator;
  Uint8List? _leftover;
  int _leftoverOffset = 0;
  bool _eof = false;
  bool _cancelled = false;

  /// Reads one 4-byte big-endian length-prefixed frame, validating the declared
  /// length against [maxFrameBytes] *before* allocating the payload buffer so
  /// hostile peers cannot trigger OOM.
  ///
  /// Returns `null` on clean EOF before any header byte is read.
  Future<Uint8List?> readLengthPrefixedFrame({
    required int maxFrameBytes,
  }) async {
    final header = await _readExactBytes(4, allowCleanEofAtStart: true);
    if (header == null) return null;

    final declaredLength = ByteData.sublistView(header).getUint32(0, Endian.big);
    if (declaredLength == 0) {
      throw const IrohFramingException(
        'Received zero-length iroh frame.',
        code: 'empty_frame',
        declaredBytes: 0,
      );
    }
    if (maxFrameBytes > 0 && declaredLength > maxFrameBytes) {
      await cancel();
      throw IrohFramingException(
        'Inbound iroh frame ($declaredLength bytes) exceeds maximum limit ($maxFrameBytes bytes).',
        code: 'frame_too_large',
        declaredBytes: declaredLength,
        maxBytes: maxFrameBytes,
      );
    }

    final payload = await _readExactBytes(
      declaredLength,
      allowCleanEofAtStart: false,
    );
    if (payload == null) {
      throw IrohFramingException(
        'Unexpected EOF while reading iroh frame payload ($declaredLength bytes expected).',
        code: 'truncated_frame',
        declaredBytes: declaredLength,
      );
    }
    return payload;
  }

  /// Drains all remaining raw binary bytes from the stream up to [maxBytes],
  /// aborting immediately if the stream exceeds [maxBytes] to prevent OOM.
  Future<Uint8List> readRemainingBytes({required int maxBytes}) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;

    if (_leftover != null && _leftoverOffset < _leftover!.length) {
      final slice = _leftoverOffset == 0
          ? _leftover!
          : Uint8List.sublistView(_leftover!, _leftoverOffset);
      total += slice.length;
      if (maxBytes > 0 && total > maxBytes) {
        await cancel();
        throw IrohFramingException(
          'Binary stream payload exceeded maximum limit ($maxBytes bytes).',
          code: 'payload_too_large',
          declaredBytes: total,
          maxBytes: maxBytes,
        );
      }
      builder.add(slice);
      _leftover = null;
      _leftoverOffset = 0;
    }

    while (!_eof && !_cancelled) {
      final hasNext = await _iterator.moveNext();
      if (!hasNext) {
        _eof = true;
        break;
      }
      final chunk = _iterator.current;
      if (chunk.isEmpty) continue;
      total += chunk.length;
      if (maxBytes > 0 && total > maxBytes) {
        await cancel();
        throw IrohFramingException(
          'Binary stream payload exceeded maximum limit ($maxBytes bytes).',
          code: 'payload_too_large',
          declaredBytes: total,
          maxBytes: maxBytes,
        );
      }
      builder.add(chunk);
    }

    return builder.takeBytes();
  }

  /// Cancels the underlying stream subscription cleanly.
  Future<void> cancel() {
    if (_cancelled) return Future<void>.value();
    _cancelled = true;
    _leftover = null;
    _leftoverOffset = 0;
    unawaited(_iterator.cancel());
    return Future<void>.value();
  }

  Future<Uint8List?> _readExactBytes(
    int count, {
    required bool allowCleanEofAtStart,
  }) async {
    final out = Uint8List(count);
    var written = 0;

    while (written < count) {
      if (_leftover == null || _leftoverOffset >= _leftover!.length) {
        if (_eof || _cancelled) {
          if (written == 0 && allowCleanEofAtStart) {
            return null;
          }
          throw IrohFramingException(
            'Unexpected EOF after $written of $count expected bytes.',
            code: count == 4 ? 'truncated_header' : 'truncated_frame',
            declaredBytes: count,
          );
        }
        final hasNext = await _iterator.moveNext();
        if (!hasNext) {
          _eof = true;
          if (written == 0 && allowCleanEofAtStart) {
            return null;
          }
          throw IrohFramingException(
            'Unexpected EOF after $written of $count expected bytes.',
            code: count == 4 ? 'truncated_header' : 'truncated_frame',
            declaredBytes: count,
          );
        }
        final next = _iterator.current;
        if (next.isEmpty) continue;
        _leftover = next;
        _leftoverOffset = 0;
      }

      final available = _leftover!.length - _leftoverOffset;
      final needed = count - written;
      final take = available < needed ? available : needed;
      out.setRange(written, written + take, _leftover!, _leftoverOffset);
      written += take;
      _leftoverOffset += take;
      if (_leftoverOffset >= _leftover!.length) {
        _leftover = null;
        _leftoverOffset = 0;
      }
    }

    return out;
  }
}

/// Discriminator for independent binary data-plane QUIC streams (`PLG-43`).
enum IrohBinaryStreamKind {
  /// Raw workspace file or catalog entry asset download (`file_raw_get`).
  fileRawGet('file_raw_get'),

  /// Resumable raw binary upload chunk (`transfer_chunk_put`).
  transferChunkPut('transfer_chunk_put');

  const IrohBinaryStreamKind(this.wireValue);

  /// Canonical wire string in the stream metadata header (`snake_case`).
  final String wireValue;

  /// Parses a wire string into [IrohBinaryStreamKind], or `null` if unknown.
  static IrohBinaryStreamKind? tryFromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'file_raw_get' => IrohBinaryStreamKind.fileRawGet,
        'transfer_chunk_put' => IrohBinaryStreamKind.transferChunkPut,
        _ => null,
      };
}

/// First length-prefixed JSON metadata frame sent on an independent binary
/// data-plane QUIC stream before raw payload bytes (`PLG-43`).
@immutable
final class IrohBinaryRequestHeader {
  IrohBinaryRequestHeader({
    required this.kind,
    required String nodeId,
    Map<String, String> query = const <String, String>{},
    this.transferId,
    this.offset,
    this.isLast = false,
    this.contentLength,
  }) : nodeId = nodeId.trim(),
       query = Map<String, String>.unmodifiable(query);

  /// Builds a `file_raw_get` metadata header for workspace file or entry asset
  /// streaming without HTTP or base64 overhead.
  factory IrohBinaryRequestHeader.fileRawGet({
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
  }) {
    final query = <String, String>{
      if (path != null && path.trim().isNotEmpty) 'path': path.trim(),
      if (workspacePath != null && workspacePath.trim().isNotEmpty)
        'workspacePath': workspacePath.trim(),
      if (sessionId != null && sessionId.trim().isNotEmpty)
        'sessionId': sessionId.trim(),
      if (entryId != null && entryId.trim().isNotEmpty)
        'entryId': entryId.trim(),
      if (assetId != null && assetId.trim().isNotEmpty)
        'assetId': assetId.trim(),
      if (traceEntryId != null && traceEntryId.trim().isNotEmpty)
        'traceEntryId': traceEntryId.trim(),
      if (maxWidth != null) 'maxWidth': '$maxWidth',
      if (ifNoneMatch != null && ifNoneMatch.trim().isNotEmpty)
        'ifNoneMatch': ifNoneMatch.trim(),
      if (maxBytes != null) 'maxBytes': '$maxBytes',
    };
    return IrohBinaryRequestHeader(
      kind: IrohBinaryStreamKind.fileRawGet,
      nodeId: nodeId,
      query: query,
    );
  }

  /// Builds a `transfer_chunk_put` metadata header preceding raw chunk bytes.
  factory IrohBinaryRequestHeader.transferChunkPut({
    required String nodeId,
    required String transferId,
    required int offset,
    required bool isLast,
    int? contentLength,
  }) => IrohBinaryRequestHeader(
    kind: IrohBinaryStreamKind.transferChunkPut,
    nodeId: nodeId,
    transferId: transferId.trim(),
    offset: offset,
    isLast: isLast,
    contentLength: contentLength,
  );

  /// Parses an [IrohBinaryRequestHeader] from a decoded JSON object map.
  factory IrohBinaryRequestHeader.fromJson(Map<String, Object?> json) {
    final kind = IrohBinaryStreamKind.tryFromWire(
      json['kind'] is String ? json['kind']! as String : null,
    );
    if (kind == null) {
      throw const IrohFramingException(
        'Missing or unknown binary stream kind.',
        code: 'invalid_header',
      );
    }
    final nodeId = json['nodeId'] is String
        ? (json['nodeId']! as String).trim()
        : '';
    if (nodeId.isEmpty) {
      throw const IrohFramingException(
        'Binary stream header requires a non-empty nodeId.',
        code: 'invalid_header',
      );
    }
    final rawQuery = json['query'];
    final query = <String, String>{};
    if (rawQuery is Map) {
      for (final entry in rawQuery.entries) {
        final key = entry.key.toString().trim();
        final value = entry.value?.toString() ?? '';
        if (key.isNotEmpty && value.isNotEmpty) {
          query[key] = value;
        }
      }
    }
    final rawTransferId = json['transferId'] is String
        ? (json['transferId']! as String).trim()
        : null;
    final offset = json['offset'] is num ? (json['offset']! as num).toInt() : null;
    final contentLength = json['contentLength'] is num
        ? (json['contentLength']! as num).toInt()
        : null;
    if (kind == IrohBinaryStreamKind.transferChunkPut &&
        (rawTransferId == null || rawTransferId.isEmpty || offset == null || offset < 0)) {
      throw const IrohFramingException(
        'transfer_chunk_put header requires transferId and non-negative offset.',
        code: 'invalid_header',
      );
    }
    return IrohBinaryRequestHeader(
      kind: kind,
      nodeId: nodeId,
      query: query,
      transferId: (rawTransferId != null && rawTransferId.isNotEmpty)
          ? rawTransferId
          : null,
      offset: offset,
      isLast: json['isLast'] == true,
      contentLength: contentLength,
    );
  }

  /// Binary stream operation kind (`file_raw_get` or `transfer_chunk_put`).
  final IrohBinaryStreamKind kind;

  /// Target Polyglot node identifier.
  final String nodeId;

  /// Key-value query parameters for `file_raw_get` (e.g. `path`, `sessionId`,
  /// `entryId`, `assetId`, `ifNoneMatch`, `maxWidth`, `maxBytes`).
  final Map<String, String> query;

  /// Resumable transfer identifier for `transfer_chunk_put`.
  final String? transferId;

  /// Byte offset for `transfer_chunk_put`.
  final int? offset;

  /// Whether this chunk completes the upload for `transfer_chunk_put`.
  final bool isLast;

  /// Optional declared byte length of the raw payload following this header.
  final int? contentLength;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireValue,
    'nodeId': nodeId,
    if (query.isNotEmpty) 'query': query,
    if (transferId != null && transferId!.isNotEmpty) 'transferId': transferId,
    if (offset != null) 'offset': offset,
    if (kind == IrohBinaryStreamKind.transferChunkPut) 'isLast': isLast,
    if (contentLength != null) 'contentLength': contentLength,
  };

  /// Encodes this metadata header as a 4-byte length-prefixed UTF-8 JSON frame.
  Uint8List encodeFrame({
    int maxHeaderBytes = kDefaultIrohBinaryHeaderMaxBytes,
  }) => encodeControlFrame(jsonEncode(toJson()), maxFrameBytes: maxHeaderBytes);
}

/// First length-prefixed JSON metadata frame returned by the host on a binary
/// data-plane QUIC stream before any raw response payload bytes (`PLG-43`).
@immutable
final class IrohBinaryResponseHeader {
  const IrohBinaryResponseHeader({
    required this.statusCode,
    this.contentType = 'application/octet-stream',
    this.etag,
    this.contentLength,
    this.notModified = false,
    this.error,
    this.transferId,
    this.receivedOffset,
  });

  factory IrohBinaryResponseHeader.fromJson(Map<String, Object?> json) {
    final statusCode = json['statusCode'] is num
        ? (json['statusCode']! as num).toInt()
        : 500;
    final rawContentType = json['contentType'] is String
        ? (json['contentType']! as String).trim()
        : '';
    final rawEtag = json['etag'] is String ? (json['etag']! as String).trim() : null;
    final rawError = json['error'] is String ? (json['error']! as String).trim() : null;
    final rawTransferId = json['transferId'] is String
        ? (json['transferId']! as String).trim()
        : null;
    return IrohBinaryResponseHeader(
      statusCode: statusCode,
      contentType:
          rawContentType.isNotEmpty ? rawContentType : 'application/octet-stream',
      etag: (rawEtag != null && rawEtag.isNotEmpty) ? rawEtag : null,
      contentLength: json['contentLength'] is num
          ? (json['contentLength']! as num).toInt()
          : null,
      notModified: json['notModified'] == true || statusCode == 304,
      error: (rawError != null && rawError.isNotEmpty) ? rawError : null,
      transferId: (rawTransferId != null && rawTransferId.isNotEmpty)
          ? rawTransferId
          : null,
      receivedOffset: json['receivedOffset'] is num
          ? (json['receivedOffset']! as num).toInt()
          : null,
    );
  }

  /// HTTP-aligned status code (`200`, `304`, `400`, `403`, `404`, `413`, `500`).
  final int statusCode;

  /// MIME type of the returned raw binary body.
  final String contentType;

  /// Optional entity tag for conditional `ifNoneMatch` caching.
  final String? etag;

  /// Optional declared byte length of the raw response payload.
  final int? contentLength;

  /// Whether the host short-circuited with 304 Not Modified (empty body).
  final bool notModified;

  /// Optional error message when [statusCode] indicates failure.
  final String? error;

  /// Optional echoed transfer identifier for `transfer_chunk_put` acknowledgments.
  final String? transferId;

  /// Optional acknowledged byte offset for `transfer_chunk_put`.
  final int? receivedOffset;

  Map<String, Object?> toJson() => <String, Object?>{
    'statusCode': statusCode,
    'contentType': contentType,
    if (etag != null && etag!.isNotEmpty) 'etag': etag,
    if (contentLength != null) 'contentLength': contentLength,
    'notModified': notModified,
    if (error != null && error!.isNotEmpty) 'error': error,
    if (transferId != null && transferId!.isNotEmpty) 'transferId': transferId,
    if (receivedOffset != null) 'receivedOffset': receivedOffset,
  };

  /// Encodes this response header as a 4-byte length-prefixed UTF-8 JSON frame.
  Uint8List encodeFrame({
    int maxHeaderBytes = kDefaultIrohBinaryHeaderMaxBytes,
  }) => encodeControlFrame(jsonEncode(toJson()), maxFrameBytes: maxHeaderBytes);
}
