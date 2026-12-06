import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../infra/clipboard_image.dart';

/// Category of an item attached to a composer prompt turn.
enum ComposerAttachmentKind { file, folder, image }

/// Immutable attachment shown in the uniform 28px single-line composer strip
/// and serialized into ACP prompt content blocks on submit.
final class ComposerAttachment {
  const ComposerAttachment({
    required this.id,
    required this.kind,
    required this.displayName,
    this.path,
    this.relativePath,
    this.mimeType,
    this.bytes,
    this.byteSize,
  });

  factory ComposerAttachment.file({
    required String id,
    required String absolutePath,
    String? relativePath,
    int? byteSize,
  }) => ComposerAttachment(
    id: id,
    kind: ComposerAttachmentKind.file,
    displayName: p.basename(absolutePath),
    path: absolutePath,
    relativePath: relativePath,
    byteSize: byteSize,
  );

  factory ComposerAttachment.folder({
    required String id,
    required String absolutePath,
    String? relativePath,
  }) {
    final name = p.basename(absolutePath);
    return ComposerAttachment(
      id: id,
      kind: ComposerAttachmentKind.folder,
      displayName: name.endsWith('/') ? name : '$name/',
      path: absolutePath,
      relativePath: relativePath,
    );
  }

  factory ComposerAttachment.image({
    required String id,
    required String displayName,
    required String mimeType,
    required Uint8List bytes,
    String? path,
  }) => ComposerAttachment(
    id: id,
    kind: ComposerAttachmentKind.image,
    displayName: displayName,
    path: path,
    mimeType: mimeType,
    bytes: bytes,
    byteSize: bytes.length,
  );

  final String id;
  final ComposerAttachmentKind kind;
  final String displayName;
  final String? path;
  final String? relativePath;
  final String? mimeType;
  final Uint8List? bytes;
  final int? byteSize;

  /// Concise human-readable file size badge (`214 KB`, `1.2 MB`).
  String? get formattedSize {
    final sz = byteSize ?? bytes?.length;
    if (sz == null || sz <= 0) return null;
    if (sz < 1024) return '$sz B';
    if (sz < 1024 * 1024) return '${(sz / 1024).round()} KB';
    return '${(sz / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static const Set<String> _imageExtensions = <String>{
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
    '.bmp',
  };

  /// Converts a local filesystem path (dropped via drag-and-drop or pasted
  /// from Explorer/Finder) into an image, folder, or file [ComposerAttachment].
  static Future<ComposerAttachment?> fromLocalPath(
    String rawPath, {
    required String id,
    String? workspacePath,
  }) async {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return null;
    final normalized = p.normalize(trimmed);
    final type = FileSystemEntity.typeSync(normalized);
    if (type == FileSystemEntityType.notFound) return null;

    String? relativePath;
    if (workspacePath != null && workspacePath.isNotEmpty) {
      final rel = p.relative(normalized, from: workspacePath);
      if (!rel.startsWith('..') && !p.isAbsolute(rel)) {
        relativePath = rel.replaceAll(r'\', '/');
      }
    }

    if (type == FileSystemEntityType.directory) {
      return ComposerAttachment.folder(
        id: id,
        absolutePath: normalized,
        relativePath: relativePath,
      );
    }

    final file = File(normalized);
    final stat = file.statSync();
    final ext = p.extension(normalized).toLowerCase();
    if (_imageExtensions.contains(ext) &&
        stat.size > 0 &&
        stat.size <= ClipboardImageReader.maxImageBytes) {
      final bytes = await file.readAsBytes();
      final mime = switch (ext) {
        '.jpg' || '.jpeg' => 'image/jpeg',
        '.webp' => 'image/webp',
        '.gif' => 'image/gif',
        '.bmp' => 'image/bmp',
        _ => 'image/png',
      };
      return ComposerAttachment.image(
        id: id,
        displayName: p.basename(normalized),
        mimeType: mime,
        bytes: bytes,
        path: normalized,
      );
    }

    return ComposerAttachment.file(
      id: id,
      absolutePath: normalized,
      relativePath: relativePath,
      byteSize: stat.size,
    );
  }

  /// Converts a batch of local paths into [ComposerAttachment] entries,
  /// skipping missing entries cleanly.
  static Future<List<ComposerAttachment>> fromLocalPaths(
    Iterable<String> rawPaths, {
    required String Function() nextId,
    String? workspacePath,
  }) async {
    final result = <ComposerAttachment>[];
    for (final raw in rawPaths) {
      final att = await fromLocalPath(
        raw,
        id: nextId(),
        workspacePath: workspacePath,
      );
      if (att != null) result.add(att);
    }
    return result;
  }

  /// Converts a non-text [ClipboardPastePayload] into composer attachments.
  static Future<List<ComposerAttachment>> fromClipboardPayload(
    ClipboardPastePayload payload, {
    required String Function() nextId,
    String? workspacePath,
  }) async {
    if (payload.filePaths.isNotEmpty) {
      return fromLocalPaths(
        payload.filePaths,
        nextId: nextId,
        workspacePath: workspacePath,
      );
    }
    final img = payload.image;
    if (img != null) {
      return <ComposerAttachment>[
        ComposerAttachment.image(
          id: nextId(),
          displayName: img.displayName,
          mimeType: img.mimeType,
          bytes: img.bytes,
          path: img.savedPath,
        ),
      ];
    }
    return const <ComposerAttachment>[];
  }

  /// Serializes attachment metadata for optional SQLite prompt queue persistence.
  /// Inline bytes are embedded only when no disk [path] exists and payload is <= 512 KB.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind.name,
    'displayName': displayName,
    'path': ?path,
    'relativePath': ?relativePath,
    'mimeType': ?mimeType,
    'byteSize': ?byteSize,
    if (path == null && bytes != null && bytes!.length <= 512 * 1024)
      'bytesBase64': base64Encode(bytes!),
  };

  factory ComposerAttachment.fromJson(Map<String, Object?> json) {
    final rawKind = json['kind'] as String?;
    final kind = switch (rawKind) {
      'folder' => ComposerAttachmentKind.folder,
      'image' => ComposerAttachmentKind.image,
      _ => ComposerAttachmentKind.file,
    };
    Uint8List? decodedBytes;
    final b64 = json['bytesBase64'] as String?;
    if (b64 != null && b64.isNotEmpty) {
      try {
        decodedBytes = base64Decode(b64);
      } catch (_) {
        decodedBytes = null;
      }
    }
    final rawSize = json['byteSize'];
    return ComposerAttachment(
      id: (json['id'] as String?) ?? 'att-restored',
      kind: kind,
      displayName: (json['displayName'] as String?) ?? 'attachment',
      path: json['path'] as String?,
      relativePath: json['relativePath'] as String?,
      mimeType: json['mimeType'] as String?,
      bytes: decodedBytes,
      byteSize: rawSize is num ? rawSize.toInt() : decodedBytes?.length,
    );
  }
}
