import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../infra/desktop_window.dart';
import '../../infra/file_preview_loader.dart';
import '../../infra/hub_protocol.dart';

/// Callback that uploads a raw file byte stream to the Hub's synchronous pipe
/// endpoint (`PUT /v1/nodes/{nodeId}/file-streams/{streamId}`).
typedef NodeFileStreamUploader =
    Future<void> Function({
      required String nodeId,
      required String streamId,
      required Stream<List<int>> body,
      required String contentType,
      int? contentLength,
      String? etag,
    });

/// Handles incoming `node.file.stream.pull` frames on a Desktop Host node by
/// streaming raw local bytes to the Hub without base64 encoding.
final class RelayFileStreamUploader {
  /// Maximum raw file size allowed for on-demand HTTP binary file streaming.
  static const int maxStreamFileBytes = 50 * 1024 * 1024;

  static const Set<String> _resizableStaticImageMimes = <String>{
    'image/png',
    'image/jpeg',
    'image/webp',
  };

  /// Handles a single `node.file.stream.pull` envelope from the Hub.
  static Future<void> handlePull({
    required HubEnvelope envelope,
    required String localNodeId,
    required NodeFileStreamUploader uploadStream,
    required void Function(HubEnvelope envelope) sendEnvelope,
  }) async {
    final streamId = (envelope.payload['streamId'] as String?)?.trim() ?? '';
    final rawPath = (envelope.payload['path'] as String?)?.trim() ?? '';
    final workspacePath =
        (envelope.payload['workspacePath'] as String?)?.trim();
    final maxWidthRaw = envelope.payload['maxWidth'];
    final maxWidth = maxWidthRaw is num && maxWidthRaw.toInt() > 0
        ? maxWidthRaw.toInt()
        : null;
    final ifNoneMatch = (envelope.payload['ifNoneMatch'] as String?)?.trim();
    final targetNodeId =
        ((envelope.payload['nodeId'] as String?)?.trim().isNotEmpty == true)
        ? (envelope.payload['nodeId']! as String).trim()
        : localNodeId;

    if (streamId.isEmpty) return;

    void reportError(
      String code,
      String message, {
      int? statusCode,
      String? etag,
    }) {
      sendEnvelope(
        HubEnvelope(
          type: HubMessageType.nodeFileStreamError,
          nodeId: targetNodeId.isNotEmpty ? targetNodeId : null,
          payload: <String, Object?>{
            if (targetNodeId.isNotEmpty) 'nodeId': targetNodeId,
            'streamId': streamId,
            'code': code,
            'message': message,
            'statusCode': ?statusCode,
            'etag': ?etag,
          },
        ),
      );
    }

    if (rawPath.isEmpty || targetNodeId.isEmpty) {
      reportError(
        'invalid_payload',
        'node.file.stream.pull requires nodeId, streamId, and path.',
        statusCode: HttpStatus.badRequest,
      );
      return;
    }

    try {
      final resolved = DesktopWindow.resolveLocalPath(
        rawPath,
        workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
            ? workspacePath
            : null,
      );
      final file = File(resolved);
      if (!await file.exists()) {
        reportError(
          'file_not_found',
          'File not found on remote node: $resolved',
          statusCode: HttpStatus.notFound,
        );
        return;
      }

      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) {
        reportError(
          'file_not_found',
          'Path is not a readable file on remote node: $resolved',
          statusCode: HttpStatus.notFound,
        );
        return;
      }
      if (stat.size > maxStreamFileBytes) {
        reportError(
          'file_too_large',
          'File exceeds raw stream limit (${(stat.size / (1024 * 1024)).toStringAsFixed(1)} MB).',
          statusCode: HttpStatus.requestEntityTooLarge,
        );
        return;
      }

      final etag =
          '"${stat.size}-${stat.modified.millisecondsSinceEpoch}${maxWidth != null ? '-w$maxWidth' : ''}"';

      // Short-circuit with 304 Not Modified before reading or streaming file
      // bytes when the consumer already holds this exact file version.
      if (ifNoneMatch != null &&
          ifNoneMatch.isNotEmpty &&
          etagMatchesIfNoneMatch(ifNoneMatch, etag)) {
        reportError(
          'not_modified',
          'Not Modified',
          statusCode: HttpStatus.notModified,
          etag: etag,
        );
        return;
      }

      final headerBytes = await _readHeaderBytes(file, maxBytes: 32);
      final desc = FilePreviewDescriptor.fromPath(
        resolved,
        byteSize: stat.size,
        headerBytes: headerBytes,
      );

      // Optionally downscale static raster images (PNG/JPEG/WebP, never GIF)
      // when maxWidth is requested so thumbnails transfer cleanly over mobile links.
      if (maxWidth != null &&
          _resizableStaticImageMimes.contains(desc.mimeType) &&
          stat.size > 0) {
        final resized = await _tryDownscaleStaticImage(
          file: file,
          originalSize: stat.size,
          maxWidth: maxWidth,
        );
        if (resized != null) {
          await uploadStream(
            nodeId: targetNodeId,
            streamId: streamId,
            body: Stream<List<int>>.value(resized),
            contentType: 'image/png',
            contentLength: resized.length,
            etag: etag,
          );
          return;
        }
      }

      await uploadStream(
        nodeId: targetNodeId,
        streamId: streamId,
        body: file.openRead(),
        contentType: desc.mimeType,
        contentLength: stat.size,
        etag: etag,
      );
    } catch (err) {
      reportError(
        'read_failed',
        err.toString(),
        statusCode: HttpStatus.badGateway,
      );
    }
  }

  static Future<Uint8List> _readHeaderBytes(
    File file, {
    int maxBytes = 32,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, maxBytes)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static Future<Uint8List?> _tryDownscaleStaticImage({
    required File file,
    required int originalSize,
    required int maxWidth,
  }) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      final originalBytes = await file.readAsBytes();
      buffer = await ui.ImmutableBuffer.fromUint8List(originalBytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (descriptor.width <= maxWidth) {
        return null;
      }
      codec = await descriptor.instantiateCodec(targetWidth: maxWidth);
      final frame = await codec.getNextFrame();
      image = frame.image;
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null || byteData.lengthInBytes <= 0) {
        return null;
      }
      if (byteData.lengthInBytes >= originalSize) {
        return null;
      }
      return byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
    } catch (_) {
      // Fall back to streaming the original bytes verbatim if codec decoding fails.
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  /// Checks whether an HTTP `If-None-Match` header matches [currentEtag] using
  /// weak comparison (RFC 9110 §13.1.2).
  static bool etagMatchesIfNoneMatch(String ifNoneMatch, String currentEtag) {
    final trimmed = ifNoneMatch.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed == '*') return true;
    final normalizedCurrent = _stripWeakPrefix(currentEtag.trim());
    for (final candidate in trimmed.split(',')) {
      if (_stripWeakPrefix(candidate.trim()) == normalizedCurrent) {
        return true;
      }
    }
    return false;
  }

  static String _stripWeakPrefix(String tag) {
    if (tag.startsWith('W/') || tag.startsWith('w/')) {
      return tag.substring(2).trim();
    }
    return tag;
  }
}
