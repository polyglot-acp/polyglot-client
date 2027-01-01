import 'dart:typed_data';

import 'package:meta/meta.dart';

Map<String, Object?> _asJsonMap(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) {
    return raw.map((key, value) => MapEntry(key.toString(), value));
  }
  return const <String, Object?>{};
}

int _asInt(Object? raw, {int fallback = 0}) =>
    raw is num ? raw.toInt() : fallback;

bool _asBool(Object? raw, {bool fallback = false}) =>
    raw is bool ? raw : fallback;

String _asString(Object? raw, {String fallback = ''}) =>
    raw is String ? raw : fallback;

String? _asNullableString(Object? raw) =>
    raw is String && raw.isNotEmpty ? raw : null;

/// File metadata and UTF-8 text payload returned by `node.file.read`.
///
/// Binary file payloads are forbidden over WebSocket JSON; stream raw bytes
/// over the HTTP `/v1/nodes/{nodeId}/files/raw` endpoint instead.
@immutable
final class HubRemoteFileReadResult {
  /// Creates a text/metadata file read result for a remote node path.
  const HubRemoteFileReadResult({
    required this.path,
    required this.resolvedPath,
    required this.exists,
    required this.isBinary,
    required this.mimeType,
    this.byteSize,
    this.truncated = false,
    this.text,
    this.diffBaselineText,
    this.modifiedAtMs,
    this.error,
  });

  /// Parses a JSON payload returned by `node.file.read`.
  factory HubRemoteFileReadResult.fromJson(Map<String, Object?> json) =>
      HubRemoteFileReadResult(
        path: _asString(json['path']),
        resolvedPath: _asString(
          json['resolvedPath'],
          fallback: _asString(json['path']),
        ),
        exists: _asBool(json['exists'], fallback: true),
        isBinary: _asBool(json['isBinary']),
        mimeType: _asString(json['mimeType'], fallback: 'text/plain'),
        byteSize: json['byteSize'] is num
            ? (json['byteSize']! as num).toInt()
            : null,
        truncated: _asBool(json['truncated']),
        text: json['text'] is String ? json['text']! as String : null,
        diffBaselineText: json['diffBaselineText'] is String
            ? json['diffBaselineText']! as String
            : null,
        modifiedAtMs: json['modifiedAtMs'] is num
            ? (json['modifiedAtMs']! as num).toInt()
            : null,
        error: _asNullableString(json['error']),
      );

  /// Requested file path supplied by the caller.
  final String path;

  /// Canonical path resolved on the remote host.
  final String resolvedPath;

  /// Reports whether the target file exists on the remote host.
  final bool exists;

  /// Reports whether the target file contains binary content requiring HTTP streaming.
  final bool isBinary;

  /// MIME type detected for the target file.
  final String mimeType;

  /// Total size of the target file in bytes when available.
  final int? byteSize;

  /// Reports whether [text] was truncated to fit the text preview budget.
  final bool truncated;

  /// UTF-8 text content for textual files; null for binary files.
  final String? text;

  /// Optional baseline text used for diff previews.
  final String? diffBaselineText;

  /// Last-modified timestamp in milliseconds since Unix epoch.
  final int? modifiedAtMs;

  /// Optional human-readable error or transport guidance message.
  final String? error;

  /// Serializes this file metadata and text result into a JSON map.
  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'resolvedPath': resolvedPath,
    'exists': exists,
    'isBinary': isBinary,
    'mimeType': mimeType,
    if (byteSize != null) 'byteSize': byteSize,
    if (truncated) 'truncated': true,
    if (text != null) 'text': text,
    if (diffBaselineText != null) 'diffBaselineText': diffBaselineText,
    if (modifiedAtMs != null) 'modifiedAtMs': modifiedAtMs,
    if (error != null && error!.isNotEmpty) 'error': error,
  };
}

/// Raw binary file payload returned by `GET /v1/nodes/{nodeId}/files/raw`.
@immutable
final class HubRemoteFileBytesResult {
  /// Creates a raw binary file stream result with decoded [bytes] and HTTP metadata.
  const HubRemoteFileBytesResult({
    required this.bytes,
    required this.mimeType,
    this.etag,
    this.contentLength,
    this.notModified = false,
  });

  /// Raw binary bytes streamed from the target node without base64 encoding.
  ///
  /// Empty when [notModified] is `true`.
  final Uint8List bytes;

  /// MIME content type reported by the target node.
  final String mimeType;

  /// Optional ETag header reported by the target node.
  final String? etag;

  /// Optional declared content length in bytes reported by the HTTP response.
  final int? contentLength;

  /// Indicates whether the target node short-circuited with HTTP 304 Not Modified.
  final bool notModified;
}

/// Cooperative cancellation token for in-flight remote file transfers.
final class HubRelayCancellationToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final copy = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final fn in copy) {
      try {
        fn();
      } catch (_) {}
    }
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

/// Thrown when an in-flight remote file transfer is cancelled by the user.
final class HubRelayCancelledException implements Exception {
  const HubRelayCancelledException([this.message = 'Upload cancelled']);
  final String message;

  @override
  String toString() => 'HubRelayCancelledException: $message';
}

/// Metadata for a file staged on a remote node via `node.file.transfer.commit`.
final class HubFileTransferResultFile {
  const HubFileTransferResultFile({
    required this.resolvedPath,
    required this.displayName,
    required this.byteSize,
    required this.isImage,
    this.mimeType,
    this.sha256,
  });

  factory HubFileTransferResultFile.fromJson(Map<String, Object?> json) =>
      HubFileTransferResultFile(
        resolvedPath: _asString(json['resolvedPath']),
        displayName: _asString(json['displayName']),
        byteSize: _asInt(json['byteSize']),
        isImage: json['isImage'] == true,
        mimeType: _asNullableString(json['mimeType']),
        sha256: _asNullableString(json['sha256']),
      );

  final String resolvedPath;
  final String displayName;
  final int byteSize;
  final bool isImage;
  final String? mimeType;
  final String? sha256;
}

/// Response returned by `node.file.transfer.init`.
final class HubFileTransferInitResult {
  const HubFileTransferInitResult({
    required this.transferId,
    required this.chunkSize,
    required this.maxBytes,
    required this.resumeOffset,
    this.alreadyCommitted = false,
    this.file,
  });

  factory HubFileTransferInitResult.fromJson(Map<String, Object?> json) {
    final rawFile = json['file'];
    return HubFileTransferInitResult(
      transferId: _asString(json['transferId']),
      chunkSize: _asInt(json['chunkSize'], fallback: 512 * 1024),
      maxBytes: _asInt(json['maxBytes'], fallback: 50 * 1024 * 1024),
      resumeOffset: _asInt(json['resumeOffset']),
      alreadyCommitted: json['alreadyCommitted'] == true,
      file: rawFile is Map<Object?, Object?>
          ? HubFileTransferResultFile.fromJson(_asJsonMap(rawFile))
          : null,
    );
  }

  final String transferId;
  final int chunkSize;
  final int maxBytes;
  final int resumeOffset;
  final bool alreadyCommitted;
  final HubFileTransferResultFile? file;
}

/// Response returned by `PUT /v1/nodes/{nodeId}/transfers/{transferId}/chunks`.
final class HubFileTransferChunkResult {
  const HubFileTransferChunkResult({
    required this.transferId,
    required this.receivedOffset,
  });

  factory HubFileTransferChunkResult.fromJson(Map<String, Object?> json) =>
      HubFileTransferChunkResult(
        transferId: _asString(json['transferId']),
        receivedOffset: _asInt(json['receivedOffset']),
      );

  final String transferId;
  final int receivedOffset;
}

/// Generates a unique `xfer_...` transfer identifier for resumable uploads.
String generateHubTransferId() {
  final micros = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
  final hash = Object().hashCode.toRadixString(16);
  final raw = '$micros$hash';
  final suffix = raw.length > 16 ? raw.substring(raw.length - 16) : raw;
  return 'xfer_$suffix';
}

/// Callback that uploads local file/image bytes to the active remote Relay node.
typedef RemoteFileUploader = Future<HubFileTransferResultFile> Function({
  required String filename,
  required List<int> bytes,
  String? mimeType,
  String? transferId,
  void Function(int percent)? onProgress,
  HubRelayCancellationToken? cancelToken,
});

/// Best-effort abort callback invoked when an in-flight remote upload is removed
/// or cancelled by the user.
typedef RemoteFileTransferAborter = Future<void> Function(
  String transferId, {
  String? reason,
});
