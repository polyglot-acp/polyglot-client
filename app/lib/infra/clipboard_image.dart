import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:nativeapi/nativeapi.dart' as native;
import 'package:path/path.dart' as p;

import 'app_paths.dart';

/// Raw image payload captured from the OS clipboard (UI-free infra model).
@immutable
final class ClipboardImagePayload {
  const ClipboardImagePayload({
    required this.bytes,
    required this.mimeType,
    required this.displayName,
    this.savedPath,
  });

  final Uint8List bytes;
  final String mimeType;
  final String displayName;
  final String? savedPath;
}

/// Non-text clipboard payload captured on `Ctrl+V` / `⌘V` inside a composer.
@immutable
final class ClipboardPastePayload {
  const ClipboardPastePayload({
    this.image,
    this.filePaths = const [],
  });

  final ClipboardImagePayload? image;
  final List<String> filePaths;

  bool get isEmpty => image == null && filePaths.isEmpty;
}

/// Fail-open cross-platform clipboard image & file-path reader powered by
/// `nativeapi.Clipboard` (Windows + macOS).
abstract final class ClipboardImageReader {
  static const int maxImageBytes = 16 * 1024 * 1024;

  /// Synchronous fast-path check returning `true` only when the OS clipboard
  /// holds an image or file paths AND does not hold plain text.
  ///
  /// Used inside `onKeyEvent` on `Ctrl+V` / `⌘V` so ordinary text paste passes
  /// straight through to Flutter's `TextField` with zero latency.
  static bool hasNonTextAttachmentSync() {
    if (kIsWeb) return false;
    if (!(Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
      return false;
    }
    try {
      final clipboard = native.Clipboard.instance;
      if (!clipboard.isSupported()) return false;
      if (clipboard.hasText()) return false;
      return clipboard.hasImage() || clipboard.hasFilePaths();
    } catch (_) {
      return false;
    }
  }

  /// Reads non-text attachments (screenshot images or copied OS file paths)
  /// from the system clipboard.
  ///
  /// Returns `null` when the clipboard holds plain text (so normal text paste
  /// runs untouched), when unsupported, or in headless/test environments.
  static Future<ClipboardPastePayload?> readNonTextAttachments({
    Directory? cacheDirectory,
  }) async {
    if (kIsWeb) return null;
    if (!(Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
      return null;
    }

    try {
      final clipboard = native.Clipboard.instance;
      if (!clipboard.isSupported()) return null;

      // Never hijack normal text paste when text is present on the clipboard.
      if (clipboard.hasText()) return null;

      if (clipboard.hasFilePaths()) {
        final paths = await clipboard.readFilePathsAsync();
        final valid = paths
            .map((path) => path.trim())
            .where((path) => path.isNotEmpty)
            .toList(growable: false);
        if (valid.isNotEmpty) {
          return ClipboardPastePayload(filePaths: valid);
        }
      }

      if (clipboard.hasImage()) {
        final nativeImage = await clipboard.readImageAsync();
        if (nativeImage == null) return null;
        try {
          final payload = await _extractImagePayload(
            nativeImage,
            cacheDirectory: cacheDirectory,
          );
          if (payload != null) {
            return ClipboardPastePayload(image: payload);
          }
        } finally {
          nativeImage.dispose();
        }
      }
    } catch (error) {
      debugPrint('ClipboardImageReader.readNonTextAttachments skipped: $error');
    }
    return null;
  }

  /// Strips an optional `data:<mime>;base64,` URI header and decodes raw bytes.
  static ({Uint8List bytes, String mimeType})? decodeBase64Image(
    String rawData,
  ) {
    final trimmed = rawData.trim();
    if (trimmed.isEmpty) return null;
    var mimeType = 'image/png';
    var base64Body = trimmed;
    if (trimmed.toLowerCase().startsWith('data:')) {
      final commaIdx = trimmed.indexOf(',');
      if (commaIdx <= 0) return null;
      final header = trimmed.substring(5, commaIdx);
      final semiIdx = header.indexOf(';');
      if (semiIdx > 0) {
        final extracted = header.substring(0, semiIdx).trim();
        if (extracted.isNotEmpty) mimeType = extracted;
      }
      base64Body = trimmed.substring(commaIdx + 1);
    }
    try {
      final bytes = base64Decode(base64Body.replaceAll(RegExp(r'\s+'), ''));
      if (bytes.isEmpty || bytes.length > maxImageBytes) return null;
      return (bytes: Uint8List.fromList(bytes), mimeType: mimeType);
    } catch (_) {
      return null;
    }
  }

  /// Persists a base64-encoded image payload (e.g. uploaded from a remote Web
  /// client over Hub Protocol v1) into the local `clipboard_cache` directory so
  /// both Desktop thumbnails/lightbox and on-demand remote `node.file.read`
  /// previews resolve to a real host file path without bloating SQLite.
  static Future<String?> persistBase64Image(
    String rawData, {
    String? mimeType,
    Directory? cacheDirectory,
    int suffixIndex = 0,
  }) async {
    final decoded = decodeBase64Image(rawData);
    if (decoded == null) return null;
    final effectiveMime =
        (mimeType != null &&
            mimeType.trim().isNotEmpty &&
            !rawData.trim().toLowerCase().startsWith('data:'))
        ? mimeType.trim().toLowerCase()
        : decoded.mimeType.toLowerCase();
    final ext = switch (effectiveMime) {
      'image/jpeg' || 'image/jpg' => 'jpg',
      'image/webp' => 'webp',
      'image/gif' => 'gif',
      'image/bmp' => 'bmp',
      _ => 'png',
    };

    final now = DateTime.now();
    final stamp =
        '${now.year.toString().padLeft(4, '0')}'
        '${now.month.toString().padLeft(2, '0')}'
        '${now.day.toString().padLeft(2, '0')}_'
        '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}'
        '${now.second.toString().padLeft(2, '0')}_'
        '${now.millisecond.toString().padLeft(3, '0')}';
    final fileName = 'clipboard_remote_${stamp}_$suffixIndex.$ext';

    Directory? targetDir = cacheDirectory;
    if (targetDir == null) {
      try {
        final paths = AppPaths.resolve();
        targetDir = Directory(p.join(paths.appDataDir, 'clipboard_cache'));
      } catch (_) {
        targetDir = Directory.systemTemp;
      }
    }

    try {
      if (!targetDir.existsSync()) {
        targetDir.createSync(recursive: true);
      }
      _pruneOldCacheFiles(targetDir);
      final candidatePath = p.join(targetDir.path, fileName);
      final file = File(candidatePath);
      await file.writeAsBytes(decoded.bytes, flush: true);
      return candidatePath;
    } catch (_) {
      return null;
    }
  }

  static Future<ClipboardImagePayload?> _extractImagePayload(
    native.Image nativeImage, {
    Directory? cacheDirectory,
  }) async {
    final now = DateTime.now();
    final stamp =
        '${now.year.toString().padLeft(4, '0')}'
        '${now.month.toString().padLeft(2, '0')}'
        '${now.day.toString().padLeft(2, '0')}_'
        '${now.hour.toString().padLeft(2, '0')}'
        '${now.minute.toString().padLeft(2, '0')}'
        '${now.second.toString().padLeft(2, '0')}_'
        '${now.millisecond.toString().padLeft(3, '0')}';
    final fileName = 'clipboard_$stamp.png';

    Directory? targetDir = cacheDirectory;
    if (targetDir == null) {
      try {
        final paths = AppPaths.resolve();
        targetDir = Directory(p.join(paths.appDataDir, 'clipboard_cache'));
      } catch (_) {
        targetDir = Directory.systemTemp;
      }
    }

    String? savedPath;
    Uint8List? bytes;
    var mimeType = 'image/png';

    try {
      if (!targetDir.existsSync()) {
        targetDir.createSync(recursive: true);
      }
      _pruneOldCacheFiles(targetDir);
      final candidatePath = p.join(targetDir.path, fileName);
      if (nativeImage.saveToFile(candidatePath)) {
        final file = File(candidatePath);
        if (file.existsSync()) {
          final fileBytes = await file.readAsBytes();
          if (fileBytes.isNotEmpty && fileBytes.length <= maxImageBytes) {
            savedPath = candidatePath;
            bytes = fileBytes;
          }
        }
      }
    } catch (_) {
      // Fall back to in-memory base64 encoding below.
    }

    if (bytes == null) {
      final rawBase64 = nativeImage.toBase64();
      if (rawBase64 != null && rawBase64.isNotEmpty) {
        final decoded = decodeBase64Image(rawBase64);
        if (decoded != null) {
          bytes = decoded.bytes;
          mimeType = decoded.mimeType;
        }
      }
    }

    if (bytes == null || bytes.isEmpty) return null;
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    return ClipboardImagePayload(
      bytes: bytes,
      mimeType: mimeType,
      displayName: 'Screenshot $hh-$mm-$ss.png',
      savedPath: savedPath,
    );
  }

  static void _pruneOldCacheFiles(Directory dir) {
    try {
      final cutoff = DateTime.now().subtract(const Duration(hours: 24));
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        if (!p.basename(entity.path).startsWith('clipboard_')) continue;
        final modified = entity.statSync().modified;
        if (modified.isBefore(cutoff)) {
          entity.deleteSync();
        }
      }
    } catch (_) {
      // Best-effort cache cleanup.
    }
  }
}
