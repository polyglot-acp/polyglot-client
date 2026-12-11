import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'desktop_window.dart';

/// Reads a remote file into a decoded [FilePreviewPayload].
typedef RemoteFilePreviewReader =
    Future<FilePreviewPayload> Function(
      String nodeId,
      String path, {
      String? workspacePath,
      String? mimeTypeOverride,
      String? diffOldTextOverride,
      bool forceRefresh,
    });

/// Saves updated UTF-8 text back to a remote file.
typedef RemoteFilePreviewWriter =
    Future<void> Function(
      String nodeId,
      String path,
      String text, {
      String? workspacePath,
    });

/// Loads a secondary remote asset (such as an embedded Markdown image) from
/// the already-bound remote host into a decoded [FilePreviewPayload].
typedef RemoteAssetPreviewLoader =
    Future<FilePreviewPayload> Function(
      String path, {
      String? workspacePath,
    });

/// Lightweight descriptor describing a previewable file, attachment, or buffer
/// used by [PreviewPluginRegistry] to select matching preview plugins.
@immutable
final class FilePreviewDescriptor {
  const FilePreviewDescriptor({
    required this.path,
    required this.displayName,
    required this.extension,
    required this.mimeType,
    this.byteSize,
    this.isBinary = false,
  });

  final String path;
  final String displayName;

  /// Lowercase extension without leading dot (e.g. `dart`, `md`, `png`, `svg`).
  final String extension;

  /// Best-effort MIME type derived from extension and optional magic bytes.
  final String mimeType;
  final int? byteSize;
  final bool isBinary;

  bool get isImage => mimeType.startsWith('image/');
  bool get isSvg => extension == 'svg' || mimeType == 'image/svg+xml';
  bool get isMarkdown =>
      extension == 'md' ||
      extension == 'markdown' ||
      extension == 'mdx' ||
      mimeType == 'text/markdown';

  static FilePreviewDescriptor fromPath(
    String filePath, {
    String? mimeTypeOverride,
    int? byteSize,
    Uint8List? headerBytes,
  }) {
    final pathCtx = DesktopWindow.pathContextFor(filePath);
    final normalized = pathCtx.normalize(filePath);
    final name = pathCtx.basename(normalized);
    final ext = pathCtx.extension(name).replaceFirst('.', '').toLowerCase();
    final sniffed = headerBytes != null ? _sniffMime(headerBytes) : null;
    final fromExt = _mimeFromExtension(ext);
    final looksBin = headerBytes != null && _looksBinary(headerBytes);
    final String mime;
    if (mimeTypeOverride != null) {
      mime = mimeTypeOverride;
    } else if (sniffed != null) {
      mime = sniffed;
    } else if (fromExt != null) {
      mime = fromExt;
    } else if (looksBin) {
      mime = 'application/octet-stream';
    } else {
      mime = 'text/plain';
    }

    final isAlwaysBinaryMime =
        mime == 'application/pdf' ||
        mime == 'application/octet-stream' ||
        (mime.startsWith('image/') && mime != 'image/svg+xml');
    final isTextualMime =
        mime.startsWith('text/') ||
        mime == 'image/svg+xml' ||
        mime == 'application/json' ||
        mime == 'application/xml' ||
        mime == 'application/javascript' ||
        mime == 'application/typescript' ||
        mime == 'application/x-yaml';
    final binary =
        isAlwaysBinaryMime ||
        (looksBin && mime != 'image/svg+xml') ||
        (!isTextualMime && (headerBytes != null ? looksBin : true));

    return FilePreviewDescriptor(
      path: normalized,
      displayName: name,
      extension: ext,
      mimeType: mime,
      byteSize: byteSize,
      isBinary: binary,
    );
  }

  static String? _sniffMime(Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return 'image/gif';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x25 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x44 &&
        bytes[3] == 0x46) {
      return 'application/pdf';
    }
    return null;
  }

  static bool _looksBinary(Uint8List bytes) {
    final limit = bytes.length < 4096 ? bytes.length : 4096;
    var suspicious = 0;
    for (var i = 0; i < limit; i++) {
      final b = bytes[i];
      if (b == 0) return true;
      if (b < 0x09 || (b > 0x0D && b < 0x20)) suspicious++;
    }
    return limit > 0 && (suspicious / limit) > 0.25;
  }

  static String? _mimeFromExtension(String ext) => switch (ext) {
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'bmp' => 'image/bmp',
    'ico' => 'image/x-icon',
    'svg' => 'image/svg+xml',
    'md' || 'markdown' || 'mdx' => 'text/markdown',
    'html' || 'htm' => 'text/html',
    'css' || 'scss' || 'less' => 'text/css',
    'json' || 'arb' => 'application/json',
    'xml' || 'plist' || 'entitlements' || 'csproj' => 'application/xml',
    'yaml' || 'yml' => 'application/x-yaml',
    'js' || 'mjs' || 'cjs' || 'jsx' => 'application/javascript',
    'ts' || 'tsx' => 'application/typescript',
    'dart' => 'text/x-dart',
    'py' => 'text/x-python',
    'rs' => 'text/x-rust',
    'go' => 'text/x-go',
    'java' => 'text/x-java',
    'kt' || 'kts' => 'text/x-kotlin',
    'swift' => 'text/x-swift',
    'c' || 'h' => 'text/x-c',
    'cpp' || 'cc' || 'cxx' || 'hpp' => 'text/x-c++',
    'sh' || 'bash' || 'zsh' => 'text/x-shellscript',
    'ps1' || 'bat' || 'cmd' => 'text/x-powershell',
    'sql' => 'text/x-sql',
    'toml' || 'ini' || 'env' || 'conf' || 'cfg' || 'txt' || 'log' => 'text/plain',
    'pdf' => 'application/pdf',
    'zip' ||
        'tar' ||
        'gz' ||
        '7z' ||
        'exe' ||
        'dll' ||
        'dylib' ||
        'so' ||
        'db' ||
        'wasm' ||
        'bin' ||
        'sqlite' ||
        'sqlite3' => 'application/octet-stream',
    _ => null,
  };
}

/// Loaded payload for a previewed file, including optional git HEAD baseline
/// text so the Code & Diff plugin can switch straight into Diff view.
@immutable
final class FilePreviewPayload {
  const FilePreviewPayload({
    required this.descriptor,
    this.text,
    this.bytes,
    this.diffBaselineText,
    this.diffBaselineLabel,
    this.lineCount = 0,
    this.truncated = false,
    this.error,
    this.remoteUrl,
    this.isDeleted = false,
    this.modifiedAt,
  });

  final FilePreviewDescriptor descriptor;
  final String? text;
  final Uint8List? bytes;
  final String? diffBaselineText;
  final String? diffBaselineLabel;
  final int lineCount;
  final bool truncated;
  final String? error;
  final String? remoteUrl;
  final bool isDeleted;
  final DateTime? modifiedAt;

  bool get hasDiffBaseline =>
      diffBaselineText != null && text != null && diffBaselineText != text;

  String get formattedSize {
    final size = descriptor.byteSize ?? bytes?.length ?? text?.length ?? 0;
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

/// Safe async file reader, saver, and git HEAD baseline loader for Preview Hub.
abstract final class FilePreviewLoader {
  static const int maxTextBytes = 2 * 1024 * 1024; // 2 MB
  static const int maxImageBytes = 25 * 1024 * 1024; // 25 MB

  static final RegExp _dataImageUriPattern = RegExp(
    r'^data:(image/[a-z0-9.+-]+)((?:;[a-z0-9._-]+(?:=[^;,]*)?)*),(.*)$',
    caseSensitive: false,
    dotAll: true,
  );
  static final RegExp _percentHexPattern = RegExp(r'%([0-9A-Fa-f]{2})');

  static Future<FilePreviewPayload> load(
    String rawPath, {
    String? workspacePath,
    String? inlineTextOverride,
    String? diffOldTextOverride,
    Uint8List? inlineBytesOverride,
    String? mimeTypeOverride,
  }) async {
    final trimmedRaw = rawPath.trim();
    final lowerRaw = trimmedRaw.toLowerCase();

    if (inlineTextOverride == null && inlineBytesOverride == null) {
      if (lowerRaw.startsWith('data:image/')) {
        return _loadDataImageUri(
          trimmedRaw,
          mimeTypeOverride: mimeTypeOverride,
        );
      }
      if (lowerRaw.startsWith('http://') || lowerRaw.startsWith('https://')) {
        return _loadRemoteImageUrl(
          trimmedRaw,
          mimeTypeOverride: mimeTypeOverride,
        );
      }
    }

    final resolvedPath = DesktopWindow.resolveLocalPath(
      rawPath,
      workspacePath: workspacePath,
    );

    if (inlineTextOverride != null) {
      final desc = FilePreviewDescriptor.fromPath(
        resolvedPath,
        mimeTypeOverride: mimeTypeOverride,
        byteSize: utf8.encode(inlineTextOverride).length,
      );
      return FilePreviewPayload(
        descriptor: desc,
        text: inlineTextOverride,
        diffBaselineText: diffOldTextOverride,
        diffBaselineLabel: diffOldTextOverride != null ? 'Before' : null,
        lineCount: inlineTextOverride.isEmpty
            ? 0
            : '\n'.allMatches(inlineTextOverride).length + 1,
      );
    }

    if (inlineBytesOverride != null) {
      final desc = FilePreviewDescriptor.fromPath(
        resolvedPath,
        mimeTypeOverride: mimeTypeOverride,
        byteSize: inlineBytesOverride.length,
        headerBytes: inlineBytesOverride,
      );
      String? decoded;
      if (!desc.isBinary) {
        decoded = utf8.decode(inlineBytesOverride, allowMalformed: true);
      }
      return FilePreviewPayload(
        descriptor: desc,
        bytes: inlineBytesOverride,
        text: decoded,
        lineCount: decoded == null || decoded.isEmpty
            ? 0
            : '\n'.allMatches(decoded).length + 1,
      );
    }

    final file = File(resolvedPath);
    if (!await file.exists()) {
      return FilePreviewPayload(
        descriptor: FilePreviewDescriptor.fromPath(
          resolvedPath,
          mimeTypeOverride: mimeTypeOverride,
        ),
        isDeleted: true,
        error: 'File was deleted or not found on disk',
      );
    }

    try {
      final stat = await file.stat();
      final size = stat.size;
      final modifiedAt = stat.modified;
      final headerLen = size < 4096 ? size : 4096;
      final raf = await file.open();
      Uint8List header;
      try {
        header = await raf.read(headerLen);
      } finally {
        await raf.close();
      }

      final desc = FilePreviewDescriptor.fromPath(
        resolvedPath,
        mimeTypeOverride: mimeTypeOverride,
        byteSize: size,
        headerBytes: header,
      );

      if (desc.isImage && !desc.isSvg) {
        if (size > maxImageBytes) {
          return FilePreviewPayload(
            descriptor: desc,
            modifiedAt: modifiedAt,
            error: 'Image exceeds 25 MB preview limit.',
          );
        }
        final bytes = await file.readAsBytes();
        return FilePreviewPayload(
          descriptor: desc,
          bytes: bytes,
          modifiedAt: modifiedAt,
        );
      }

      if (desc.isBinary) {
        return FilePreviewPayload(
          descriptor: desc,
          modifiedAt: modifiedAt,
          error:
              'Binary file (${desc.mimeType}) — open in external app to inspect.',
        );
      }

      var truncated = false;
      Uint8List rawBytes;
      if (size > maxTextBytes) {
        truncated = true;
        final handle = await file.open();
        try {
          rawBytes = await handle.read(maxTextBytes);
        } finally {
          await handle.close();
        }
      } else {
        rawBytes = await file.readAsBytes();
      }

      final text = utf8.decode(rawBytes, allowMalformed: true);
      final lineCount = text.isEmpty ? 0 : '\n'.allMatches(text).length + 1;
      String? baseline = diffOldTextOverride;
      String? baselineLabel = diffOldTextOverride != null ? 'Before' : null;
      if (baseline == null && !truncated && workspacePath != null) {
        baseline = await _readGitHeadVersion(resolvedPath, workspacePath);
        if (baseline != null) baselineLabel = 'HEAD';
      }

      return FilePreviewPayload(
        descriptor: desc,
        text: text,
        bytes: desc.isSvg ? rawBytes : null,
        diffBaselineText: baseline,
        diffBaselineLabel: baselineLabel,
        lineCount: lineCount,
        truncated: truncated,
        modifiedAt: modifiedAt,
      );
    } catch (e) {
      return FilePreviewPayload(
        descriptor: FilePreviewDescriptor.fromPath(
          resolvedPath,
          mimeTypeOverride: mimeTypeOverride,
        ),
        error: 'Unable to read file: $e',
      );
    }
  }

  static FilePreviewPayload _loadDataImageUri(
    String rawUri, {
    String? mimeTypeOverride,
  }) {
    final match = _dataImageUriPattern.firstMatch(rawUri);
    if (match == null) {
      return FilePreviewPayload(
        descriptor: FilePreviewDescriptor(
          path: rawUri,
          displayName: 'inline-image',
          extension: '',
          mimeType: mimeTypeOverride ?? 'image/png',
          isBinary: true,
        ),
        error: 'Invalid data:image URI.',
      );
    }

    final mime = (mimeTypeOverride ?? match.group(1)!).toLowerCase();
    final params = (match.group(2) ?? '').toLowerCase();
    final dataPart = match.group(3) ?? '';
    final isBase64 = params
        .split(';')
        .any((segment) => segment.trim() == 'base64');

    if (mime == 'image/svg+xml') {
      try {
        final String svgText;
        final Uint8List bytes;
        if (isBase64) {
          bytes = _decodeBase64Tolerant(dataPart);
          svgText = utf8.decode(bytes, allowMalformed: true);
        } else {
          svgText = _tolerantDecodePercent(dataPart);
          bytes = Uint8List.fromList(utf8.encode(svgText));
        }
        final desc = FilePreviewDescriptor(
          path: rawUri,
          displayName: 'inline.svg',
          extension: 'svg',
          mimeType: 'image/svg+xml',
          byteSize: bytes.length,
          isBinary: false,
        );
        return FilePreviewPayload(
          descriptor: desc,
          text: svgText,
          bytes: bytes,
          lineCount: svgText.isEmpty
              ? 0
              : '\n'.allMatches(svgText).length + 1,
        );
      } catch (e) {
        return FilePreviewPayload(
          descriptor: FilePreviewDescriptor(
            path: rawUri,
            displayName: 'inline.svg',
            extension: 'svg',
            mimeType: 'image/svg+xml',
            isBinary: false,
          ),
          error: 'Unable to decode inline SVG URI: $e',
        );
      }
    }

    final ext = _extensionFromImageMime(mime);
    final displayName = ext.isEmpty ? 'inline-image' : 'inline.$ext';
    if (!isBase64) {
      return FilePreviewPayload(
        descriptor: FilePreviewDescriptor(
          path: rawUri,
          displayName: displayName,
          extension: ext,
          mimeType: mime,
          isBinary: true,
        ),
        error: 'Unsupported non-base64 raster data URI ($mime).',
      );
    }

    try {
      final bytes = _decodeBase64Tolerant(dataPart);
      if (bytes.length > maxImageBytes) {
        return FilePreviewPayload(
          descriptor: FilePreviewDescriptor(
            path: rawUri,
            displayName: displayName,
            extension: ext,
            mimeType: mime,
            byteSize: bytes.length,
            isBinary: true,
          ),
          error: 'Image exceeds 25 MB preview limit.',
        );
      }
      final sniffed = FilePreviewDescriptor._sniffMime(bytes);
      final effectiveMime = mimeTypeOverride ?? sniffed ?? mime;
      final effectiveExt = _extensionFromImageMime(effectiveMime);
      return FilePreviewPayload(
        descriptor: FilePreviewDescriptor(
          path: rawUri,
          displayName: effectiveExt.isEmpty
              ? 'inline-image'
              : 'inline.$effectiveExt',
          extension: effectiveExt,
          mimeType: effectiveMime,
          byteSize: bytes.length,
          isBinary: true,
        ),
        bytes: bytes,
      );
    } catch (e) {
      return FilePreviewPayload(
        descriptor: FilePreviewDescriptor(
          path: rawUri,
          displayName: displayName,
          extension: ext,
          mimeType: mime,
          isBinary: true,
        ),
        error: 'Unable to decode base64 image URI: $e',
      );
    }
  }

  static FilePreviewPayload _loadRemoteImageUrl(
    String rawUrl, {
    String? mimeTypeOverride,
  }) {
    final uri = Uri.tryParse(rawUrl);
    final rawSegment =
        uri != null && uri.pathSegments.isNotEmpty
            ? uri.pathSegments.lastWhere(
                (s) => s.trim().isNotEmpty,
                orElse: () => '',
              )
            : '';
    final displayName = rawSegment.isNotEmpty
        ? _tolerantDecodePercent(rawSegment)
        : (uri?.host.isNotEmpty == true ? uri!.host : 'remote-image');
    final ext = p.extension(displayName).replaceFirst('.', '').toLowerCase();
    final extMime = FilePreviewDescriptor._mimeFromExtension(ext);
    final mime =
        mimeTypeOverride ??
        (extMime != null && extMime.startsWith('image/')
            ? extMime
            : 'image/png');
    final isSvg = ext == 'svg' || mime == 'image/svg+xml';

    return FilePreviewPayload(
      descriptor: FilePreviewDescriptor(
        path: rawUrl,
        displayName: displayName,
        extension: ext,
        mimeType: mime,
        isBinary: !isSvg,
      ),
      remoteUrl: rawUrl,
    );
  }

  static Uint8List _decodeBase64Tolerant(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    final remainder = cleaned.length % 4;
    final padded = remainder == 0
        ? cleaned
        : cleaned.padRight(cleaned.length + (4 - remainder), '=');
    return Uint8List.fromList(base64Decode(padded));
  }

  static String _tolerantDecodePercent(String input) {
    if (!input.contains('%')) return input;
    final bytes = <int>[];
    var cursor = 0;
    for (final match in _percentHexPattern.allMatches(input)) {
      if (match.start > cursor) {
        bytes.addAll(utf8.encode(input.substring(cursor, match.start)));
      }
      bytes.add(int.parse(match.group(1)!, radix: 16));
      cursor = match.end;
    }
    if (cursor < input.length) {
      bytes.addAll(utf8.encode(input.substring(cursor)));
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static String _extensionFromImageMime(String mime) => switch (mime) {
    'image/png' => 'png',
    'image/jpeg' || 'image/jpg' => 'jpg',
    'image/gif' => 'gif',
    'image/webp' => 'webp',
    'image/bmp' => 'bmp',
    'image/x-icon' || 'image/vnd.microsoft.icon' => 'ico',
    'image/svg+xml' => 'svg',
    _ => '',
  };

  /// Persists edited text back to disk safely.
  static Future<void> saveText(
    String filePath,
    String content, {
    String? workspacePath,
  }) async {
    final resolvedPath = DesktopWindow.resolveLocalPath(
      filePath,
      workspacePath: workspacePath,
    );
    final file = File(resolvedPath);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    await file.writeAsString(content, flush: true);
  }

  static Future<String?> _readGitHeadVersion(
    String filePath,
    String workspacePath,
  ) async {
    try {
      final dotGit = p.join(workspacePath, '.git');
      if (!FileSystemEntity.isDirectorySync(dotGit) &&
          !FileSystemEntity.isFileSync(dotGit)) {
        return null;
      }
      final rel = p.relative(filePath, from: workspacePath);
      if (rel.startsWith('..')) return null;
      final posixRel = rel.replaceAll('\\', '/');
      final res = await Process.run(
        'git',
        ['show', 'HEAD:$posixRel'],
        workingDirectory: workspacePath,
        stdoutEncoding: utf8,
      ).timeout(const Duration(seconds: 2));
      if (res.exitCode != 0) return null;
      return res.stdout as String;
    } catch (_) {
      return null;
    }
  }
}
