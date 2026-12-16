import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../infra/clipboard_image.dart';

/// Category of an item attached to a composer prompt turn.
enum ComposerAttachmentKind { file, folder, image, session, quote }

/// Client-only upload lifecycle state for local attachments being staged onto
/// a remote Relay node via `node.file.transfer.*`.
///
/// Never serialized onto wire payloads (`toJson()`).
enum ComposerAttachmentUploadStatus { idle, uploading, ready, error }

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
    this.sourceSessionId,
    this.sourceEntryId,
    this.sourceEntryIds = const <String>[],
    this.sourceNodeId,
    this.sourceNodeName,
    this.turnIndex,
    this.endTurnIndex,
    this.agentId,
    this.quotedText,
    this.comment,
    this.projectName,
    this.workspacePath,
    this.transferId,
    this.uploadStatus = ComposerAttachmentUploadStatus.idle,
    this.uploadProgress,
    this.uploadError,
    this.localSourcePath,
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

  /// Reference to another Polyglot session (`@` session picker or sidebar action).
  factory ComposerAttachment.session({
    required String id,
    required String sessionId,
    required String title,
    String? projectName,
    String? workspacePath,
    String? sourceNodeId,
    String? sourceNodeName,
  }) => ComposerAttachment(
    id: id,
    kind: ComposerAttachmentKind.session,
    displayName: title.trim().isEmpty ? sessionId : title.trim(),
    sourceSessionId: sessionId,
    sourceNodeId: (sourceNodeId != null && sourceNodeId.trim().isNotEmpty)
        ? sourceNodeId.trim()
        : null,
    sourceNodeName: (sourceNodeName != null && sourceNodeName.trim().isNotEmpty)
        ? sourceNodeName.trim()
        : null,
    projectName: (projectName != null && projectName.trim().isNotEmpty)
        ? projectName.trim()
        : null,
    workspacePath: (workspacePath != null && workspacePath.trim().isNotEmpty)
        ? workspacePath.trim()
        : null,
  );

  /// Inline excerpt quoted from one or more turns (or a code block) for
  /// review/commenting, optionally bound to an inline [comment] and spanning
  /// multiple turns ([turnIndex]..[endTurnIndex]) and [sourceEntryIds].
  factory ComposerAttachment.quote({
    required String id,
    required String sourceSessionId,
    required String sourceEntryId,
    required String quotedText,
    List<String> sourceEntryIds = const <String>[],
    int? turnIndex,
    int? endTurnIndex,
    String? agentId,
    String? comment,
    String? displayName,
  }) {
    final cleaned = quotedText.trim();
    final oneLine = cleaned.replaceAll(RegExp(r'\s+'), ' ');
    final preview = oneLine.length <= 44
        ? oneLine
        : '${oneLine.substring(0, 44)}…';
    final effectiveEndTurn =
        (turnIndex != null && endTurnIndex != null && endTurnIndex > turnIndex)
        ? endTurnIndex
        : null;
    final turnLabel = (turnIndex != null && turnIndex > 0)
        ? (effectiveEndTurn != null
              ? 'Turn $turnIndex–$effectiveEndTurn'
              : 'Turn $turnIndex')
        : null;
    final effectiveDisplay =
        (displayName != null && displayName.trim().isNotEmpty)
        ? displayName.trim()
        : (turnLabel != null ? '$turnLabel: $preview' : preview);
    final normalizedIds = sourceEntryIds.isNotEmpty
        ? List<String>.unmodifiable(sourceEntryIds)
        : (sourceEntryId.isNotEmpty
              ? List<String>.unmodifiable(<String>[sourceEntryId])
              : const <String>[]);
    final trimmedComment = comment?.trim();
    return ComposerAttachment(
      id: id,
      kind: ComposerAttachmentKind.quote,
      displayName: effectiveDisplay.isEmpty
          ? 'Quoted excerpt'
          : effectiveDisplay,
      sourceSessionId: sourceSessionId,
      sourceEntryId: sourceEntryId,
      sourceEntryIds: normalizedIds,
      turnIndex: turnIndex,
      endTurnIndex: effectiveEndTurn,
      agentId: agentId,
      quotedText: cleaned,
      comment: (trimmedComment != null && trimmedComment.isNotEmpty)
          ? trimmedComment
          : null,
    );
  }

  /// Returns a copy of this quote attachment with an updated bound [comment].
  ComposerAttachment copyWithComment(String? nextComment) {
    final trimmed = nextComment?.trim();
    return ComposerAttachment(
      id: id,
      kind: kind,
      displayName: displayName,
      path: path,
      relativePath: relativePath,
      mimeType: mimeType,
      bytes: bytes,
      byteSize: byteSize,
      sourceSessionId: sourceSessionId,
      sourceEntryId: sourceEntryId,
      sourceEntryIds: sourceEntryIds,
      sourceNodeId: sourceNodeId,
      sourceNodeName: sourceNodeName,
      turnIndex: turnIndex,
      endTurnIndex: endTurnIndex,
      agentId: agentId,
      quotedText: quotedText,
      comment: (trimmed != null && trimmed.isNotEmpty) ? trimmed : null,
      projectName: projectName,
      workspacePath: workspacePath,
      transferId: transferId,
      uploadStatus: uploadStatus,
      uploadProgress: uploadProgress,
      uploadError: uploadError,
      localSourcePath: localSourcePath,
    );
  }

  /// Returns a copy of this attachment with updated client-only remote upload
  /// state and optional staged remote file metadata.
  ComposerAttachment copyWithUploadState({
    ComposerAttachmentKind? kind,
    String? displayName,
    String? path,
    bool clearRelativePath = false,
    String? mimeType,
    int? byteSize,
    String? transferId,
    required ComposerAttachmentUploadStatus uploadStatus,
    int? uploadProgress,
    String? uploadError,
    bool clearUploadError = false,
    String? localSourcePath,
  }) => ComposerAttachment(
    id: id,
    kind: kind ?? this.kind,
    displayName: displayName ?? this.displayName,
    path: path ?? this.path,
    relativePath: clearRelativePath ? null : relativePath,
    mimeType: mimeType ?? this.mimeType,
    bytes: bytes,
    byteSize: byteSize ?? this.byteSize,
    sourceSessionId: sourceSessionId,
    sourceEntryId: sourceEntryId,
    sourceEntryIds: sourceEntryIds,
    sourceNodeId: sourceNodeId,
    sourceNodeName: sourceNodeName,
    turnIndex: turnIndex,
    endTurnIndex: endTurnIndex,
    agentId: agentId,
    quotedText: quotedText,
    comment: comment,
    projectName: projectName,
    workspacePath: workspacePath,
    transferId: transferId ?? this.transferId,
    uploadStatus: uploadStatus,
    uploadProgress: uploadProgress ?? this.uploadProgress,
    uploadError: clearUploadError ? null : (uploadError ?? this.uploadError),
    localSourcePath: localSourcePath ?? this.localSourcePath,
  );

  /// Human-readable turn span label (`Turn 1` or `Turn 1–2`), or `null`.
  String? get turnSpanLabel {
    final start = turnIndex;
    if (start == null || start <= 0) return null;
    final end = endTurnIndex;
    if (end != null && end > start) return 'Turn $start–$end';
    return 'Turn $start';
  }

  final String id;
  final ComposerAttachmentKind kind;
  final String displayName;
  final String? path;
  final String? relativePath;
  final String? mimeType;
  final Uint8List? bytes;
  final int? byteSize;
  final String? sourceSessionId;
  final String? sourceEntryId;
  final List<String> sourceEntryIds;
  final String? sourceNodeId;
  final String? sourceNodeName;
  final int? turnIndex;
  final int? endTurnIndex;
  final String? agentId;
  final String? quotedText;
  final String? comment;
  final String? projectName;
  final String? workspacePath;

  /// Client-only transfer ID for resumable `node.file.transfer.*` uploads.
  final String? transferId;

  /// Client-only upload lifecycle status (omitted from `toJson()`).
  final ComposerAttachmentUploadStatus uploadStatus;

  /// Client-only upload percentage `0..100` (omitted from `toJson()`).
  final int? uploadProgress;

  /// Client-only upload error message for retry UX (omitted from `toJson()`).
  final String? uploadError;

  /// Client-only original local file path retained for retry & local preview
  /// once [path] is replaced with the staged remote `resolvedPath`.
  final String? localSourcePath;

  bool get isUploading =>
      uploadStatus == ComposerAttachmentUploadStatus.uploading;

  bool get hasUploadError =>
      uploadStatus == ComposerAttachmentUploadStatus.error;

  bool get isRemoteStaged =>
      uploadStatus == ComposerAttachmentUploadStatus.ready;

  /// Whether this session attachment references a session on a remote Relay node.
  bool get isRemoteSession =>
      kind == ComposerAttachmentKind.session &&
      sourceNodeId != null &&
      sourceNodeId!.isNotEmpty;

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

  /// Serializes attachment metadata for optional SQLite prompt queue persistence
  /// and remote `prompt.send` wire payloads.
  ///
  /// Client-only upload tracking fields (`transferId`, `uploadStatus`,
  /// `uploadProgress`, `uploadError`, `localSourcePath`) are intentionally
  /// omitted. Inline `bytesBase64` is embedded only when no disk/staged [path]
  /// exists, the attachment is not remotely staged, and payload is <= 512 KB.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind.name,
    'displayName': displayName,
    'path': ?path,
    'relativePath': ?relativePath,
    'mimeType': ?mimeType,
    'byteSize': ?byteSize,
    'sourceSessionId': ?sourceSessionId,
    'sourceEntryId': ?sourceEntryId,
    if (sourceEntryIds.length > 1) 'sourceEntryIds': sourceEntryIds,
    'sourceNodeId': ?sourceNodeId,
    'sourceNodeName': ?sourceNodeName,
    'turnIndex': ?turnIndex,
    'endTurnIndex': ?endTurnIndex,
    'agentId': ?agentId,
    'quotedText': ?quotedText,
    'comment': ?comment,
    'projectName': ?projectName,
    'workspacePath': ?workspacePath,
    if (!isRemoteStaged &&
        path == null &&
        bytes != null &&
        bytes!.length <= 512 * 1024)
      'bytesBase64': base64Encode(bytes!),
  };

  factory ComposerAttachment.fromJson(Map<String, Object?> json) {
    final rawKind = json['kind'] as String?;
    final kind = switch (rawKind) {
      'folder' => ComposerAttachmentKind.folder,
      'image' => ComposerAttachmentKind.image,
      'session' => ComposerAttachmentKind.session,
      'quote' => ComposerAttachmentKind.quote,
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
    final rawTurn = json['turnIndex'];
    final rawEndTurn = json['endTurnIndex'];
    final rawEntryIds = json['sourceEntryIds'];
    final entryIds = rawEntryIds is List
        ? List<String>.unmodifiable(
            rawEntryIds.whereType<String>().where((s) => s.isNotEmpty),
          )
        : const <String>[];
    return ComposerAttachment(
      id: (json['id'] as String?) ?? 'att-restored',
      kind: kind,
      displayName: (json['displayName'] as String?) ?? 'attachment',
      path: json['path'] as String?,
      relativePath: json['relativePath'] as String?,
      mimeType: json['mimeType'] as String?,
      bytes: decodedBytes,
      byteSize: rawSize is num ? rawSize.toInt() : decodedBytes?.length,
      sourceSessionId: json['sourceSessionId'] as String?,
      sourceEntryId: json['sourceEntryId'] as String?,
      sourceEntryIds: entryIds,
      sourceNodeId: json['sourceNodeId'] as String?,
      sourceNodeName: json['sourceNodeName'] as String?,
      turnIndex: rawTurn is num ? rawTurn.toInt() : null,
      endTurnIndex: rawEndTurn is num ? rawEndTurn.toInt() : null,
      agentId: json['agentId'] as String?,
      quotedText: json['quotedText'] as String?,
      comment: json['comment'] as String?,
      projectName: json['projectName'] as String?,
      workspacePath: json['workspacePath'] as String?,
    );
  }
}
