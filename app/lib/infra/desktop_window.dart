import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:nativeapi/nativeapi.dart' as native;
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../services/app_settings.dart';

/// Parsed target extracted from a clickable `file://` or workspace path link,
/// including optional `#L10` or `#L10-L24` line-range fragments.
@immutable
final class FileLinkTarget {
  const FileLinkTarget({
    required this.path,
    this.startLine,
    this.endLine,
  });

  final String path;
  final int? startLine;
  final int? endLine;

  String? get lineRangeLabel {
    final s = startLine;
    if (s == null || s <= 0) return null;
    final e = endLine;
    if (e != null && e > s) return 'L$s–$e';
    return 'L$s';
  }

  /// Parses `file:///path/to/file.dart#L10-L24`, `path/file.dart:10-20`, or
  /// plain workspace-relative paths. Returns `null` for `www.*` hosts and any
  /// explicit non-`file:` URI scheme (e.g. `http:`, `https:`, `mailto:`, etc.).
  static FileLinkTarget? parse(String rawUrl, {String? workspacePath}) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('#') || lower.startsWith('www.')) {
      return null;
    }

    final isFileScheme = lower.startsWith('file://');
    final isWindowsDrive = RegExp(r'^[A-Za-z]:[/\\]').hasMatch(trimmed);
    if (!isFileScheme && !isWindowsDrive) {
      final schemeMatch = RegExp(
        r'^([a-zA-Z][a-zA-Z0-9+.-]*):(.*)$',
      ).firstMatch(trimmed);
      if (schemeMatch != null) {
        final scheme = schemeMatch.group(1)!.toLowerCase();
        final rest = schemeMatch.group(2)!;
        const nonFileSchemes = <String>{
          'http',
          'https',
          'ftp',
          'sftp',
          'ftps',
          'mailto',
          'tel',
          'sms',
          'javascript',
          'data',
          'blob',
          'about',
          'vscode',
          'vscode-insiders',
          'cursor',
          'zed',
          'ssh',
          'git',
          'ws',
          'wss',
          'urn',
          'geo',
          'chrome',
          'edge',
          'view-source',
        };
        final isLineSuffix = RegExp(
          r'^\d+(?:\s*[-–]\s*\d+|:\d+)?(?:#.*)?$',
        ).hasMatch(rest);
        if (rest.startsWith('//') ||
            nonFileSchemes.contains(scheme) ||
            !isLineSuffix) {
          return null;
        }
      }
    }

    String rawPath = trimmed;
    String? fragment;
    final hashIdx = trimmed.indexOf('#');
    if (hashIdx >= 0) {
      fragment = trimmed.substring(hashIdx + 1);
      rawPath = trimmed.substring(0, hashIdx);
    }

    if (isFileScheme) {
      rawPath = DesktopWindow._extractFileUriPath(rawPath);
    }

    int? startLine;
    int? endLine;
    if (fragment != null && fragment.isNotEmpty) {
      final m = RegExp(
        r'^L?(\d+)(?:\s*[-–]\s*L?(\d+))?$',
        caseSensitive: false,
      ).firstMatch(fragment.trim());
      if (m != null) {
        startLine = int.tryParse(m.group(1)!);
        endLine = m.group(2) != null ? int.tryParse(m.group(2)!) : startLine;
      }
    }

    // Also support trailing `:start-end`, `:line`, or `:line:col` suffix
    // (preserving Windows drive prefixes like `C:\`).
    if (startLine == null) {
      final rangeMatch = RegExp(
        r'^(.+?):(\d+)\s*[-–]\s*(\d+)$',
      ).firstMatch(rawPath);
      if (rangeMatch != null) {
        final candidatePath = rangeMatch.group(1)!;
        if (candidatePath.length > 1 &&
            !RegExp(r'^[A-Za-z]$').hasMatch(candidatePath)) {
          rawPath = candidatePath;
          startLine = int.tryParse(rangeMatch.group(2)!);
          endLine = int.tryParse(rangeMatch.group(3)!);
        }
      } else {
        final colonMatch = RegExp(
          r'^(.+?):(\d+)(?::(\d+))?$',
        ).firstMatch(rawPath);
        if (colonMatch != null) {
          final candidatePath = colonMatch.group(1)!;
          if (candidatePath.length > 1 &&
              !RegExp(r'^[A-Za-z]$').hasMatch(candidatePath)) {
            rawPath = candidatePath;
            startLine = int.tryParse(colonMatch.group(2)!);
            endLine = startLine;
          }
        }
      }
    }

    final resolved = isFileScheme
        ? DesktopWindow._normalizeAndJoin(rawPath, workspacePath: workspacePath)
        : DesktopWindow.resolveLocalPath(rawPath, workspacePath: workspacePath);
    return FileLinkTarget(
      path: resolved,
      startLine: startLine,
      endLine: endLine,
    );
  }
}

/// Saved host window state restored when exiting Quick-Prompt floating mode.
@immutable
final class QuickPromptWindowSnapshot {
  const QuickPromptWindowSnapshot({
    required this.wasVisible,
    required this.wasMinimized,
    required this.wasMaximized,
    required this.wasFocused,
    required this.bounds,
  });

  final bool wasVisible;
  final bool wasMinimized;
  final bool wasMaximized;
  final bool wasFocused;
  final native.Rectangle bounds;
}

/// Safe facade over `window_manager` and desktop shell file utilities.
abstract final class DesktopWindow {
  static bool get isSupported =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  /// Applies initial window geometry and hidden native title bar on desktop.
  static void configureInitialWindow() {
    if (!isSupported) return;
    try {
      final window = WindowManager.instance.getCurrent();
      if (window == null) return;
      window.title = 'Polyglot';
      window.titleBarStyle = TitleBarStyle.hidden;
      window.setSize(const Size(1200, 780).toNative(), false);
      window.minimumSize = const Size(760, 520).toNative();
      window.center();
    } catch (error) {
      debugPrint('DesktopWindow.configureInitialWindow skipped: $error');
    }
  }

  static Window? get current {
    if (!isSupported) return null;
    try {
      return WindowManager.instance.getCurrent();
    } catch (_) {
      return null;
    }
  }

  /// Transitions the host window into compact always-on-top Quick-Prompt mode
  /// and returns a [QuickPromptWindowSnapshot] for clean restoration later.
  static QuickPromptWindowSnapshot? enterQuickPromptMode({
    double width = 660,
    double height = 250,
  }) {
    if (!isSupported) return null;
    try {
      final window = WindowManager.instance.getCurrent();
      if (window == null) return null;
      final snapshot = QuickPromptWindowSnapshot(
        wasVisible: window.isVisible,
        wasMinimized: window.isMinimized,
        wasMaximized: window.isMaximized,
        wasFocused: window.isFocused,
        bounds: window.bounds,
      );
      if (snapshot.wasMinimized) {
        window.restore();
      }
      if (snapshot.wasMaximized) {
        window.unmaximize();
      }
      window.minimumSize = const Size(520, 152).toNative();
      window.setSize(Size(width, height).toNative(), false);
      window.center();
      window.isAlwaysOnTop = true;
      window.show();
      window.focus();
      return snapshot;
    } catch (error) {
      debugPrint('DesktopWindow.enterQuickPromptMode skipped: $error');
      return null;
    }
  }

  /// Dynamically resizes the Quick-Prompt floating window (e.g., expanding
  /// vertically while streaming an inline response).
  static void resizeQuickPromptWindow({
    double width = 660,
    required double height,
  }) {
    if (!isSupported) return;
    try {
      final window = WindowManager.instance.getCurrent();
      if (window == null) return;
      final currentBounds = window.bounds;
      final clampedH = height.clamp(164.0, 560.0);
      if ((currentBounds.height - clampedH).abs() < 4 &&
          (currentBounds.width - width).abs() < 4) {
        return;
      }
      window.setSize(Size(width, clampedH).toNative(), false);
    } catch (error) {
      debugPrint('DesktopWindow.resizeQuickPromptWindow skipped: $error');
    }
  }

  /// Restores the host window from Quick-Prompt compact mode back to normal
  /// workbench geometry (or minimizes back to background if summoned while
  /// unfocused/minimized and dismissed without expanding).
  static void exitQuickPromptMode(
    QuickPromptWindowSnapshot? snapshot, {
    required bool expandToMain,
  }) {
    if (!isSupported) return;
    try {
      final window = WindowManager.instance.getCurrent();
      if (window == null) return;
      window.isAlwaysOnTop = false;
      window.minimumSize = const Size(760, 520).toNative();
      if (snapshot != null &&
          snapshot.bounds.width >= 760 &&
          snapshot.bounds.height >= 520) {
        window.bounds = snapshot.bounds;
      } else {
        window.setSize(const Size(1200, 780).toNative(), false);
        window.center();
      }
      if (snapshot?.wasMaximized == true) {
        window.maximize();
      }
      if (expandToMain) {
        window.show();
        window.focus();
      } else if (snapshot != null &&
          (snapshot.wasMinimized || !snapshot.wasVisible || !snapshot.wasFocused)) {
        window.minimize();
      }
    } catch (error) {
      debugPrint('DesktopWindow.exitQuickPromptMode skipped: $error');
    }
  }

  /// Normalizes ACP file paths (handling case-insensitive `file://` URIs,
  /// `file://localhost/...` and 2-slash `file://C:/...` Windows URIs, percent-
  /// encoded local paths, Windows `/C:/...` prefixes, and resolving relative
  /// paths against [workspacePath]).
  static String resolveLocalPath(String rawPath, {String? workspacePath}) {
    var cleaned = rawPath.trim();
    if (cleaned.toLowerCase().startsWith('file://')) {
      cleaned = _extractFileUriPath(cleaned);
    } else {
      cleaned = _safeDecodePercent(cleaned);
    }
    return _normalizeAndJoin(cleaned, workspacePath: workspacePath);
  }

  static String _normalizeAndJoin(String cleanedPath, {String? workspacePath}) {
    var cleaned = cleanedPath;
    if (Platform.isWindows &&
        RegExp(r'^/[A-Za-z]:[/\\]').hasMatch(cleaned)) {
      cleaned = cleaned.substring(1);
    }
    if (workspacePath != null &&
        workspacePath.isNotEmpty &&
        !p.isAbsolute(cleaned)) {
      cleaned = p.join(workspacePath, cleaned);
    }
    return p.normalize(cleaned);
  }

  static String _extractFileUriPath(String input) {
    var normalized = 'file://${input.substring(7)}';
    if (normalized.toLowerCase().startsWith('file://localhost/')) {
      normalized =
          'file:///${normalized.substring('file://localhost/'.length)}';
    }
    final twoSlashWin = RegExp(
      r'^file://([A-Za-z]:[/\\].*)$',
      caseSensitive: false,
    ).firstMatch(normalized);
    if (twoSlashWin != null) {
      normalized = 'file:///${twoSlashWin.group(1)!.replaceAll('\\', '/')}';
    }
    final parsedUri = Uri.tryParse(normalized);
    if (parsedUri != null) {
      try {
        final isWinTarget =
            Platform.isWindows ||
            RegExp(r'^/[A-Za-z]:[/\\]').hasMatch(parsedUri.path);
        return parsedUri.toFilePath(windows: isWinTarget);
      } catch (_) {
        var fallback = _safeDecodePercent(parsedUri.path);
        if (Platform.isWindows &&
            RegExp(r'^/[A-Za-z]:[/\\]').hasMatch(fallback)) {
          fallback = fallback.substring(1);
        }
        return fallback;
      }
    }
    var raw = _safeDecodePercent(normalized.substring(7));
    if (Platform.isWindows && RegExp(r'^/[A-Za-z]:[/\\]').hasMatch(raw)) {
      raw = raw.substring(1);
    }
    return raw;
  }

  static String _safeDecodePercent(String input) {
    if (!input.contains('%')) return input;
    try {
      return Uri.decodeFull(input);
    } catch (_) {
      return input;
    }
  }

  /// Reveals [rawPath] in Explorer (Windows), Finder (macOS), or the system
  /// file manager (Linux). Fails silently if unavailable.
  static Future<void> revealInFileManager(
    String rawPath, {
    String? workspacePath,
  }) async {
    if (!isSupported) return;
    final resolved = resolveLocalPath(rawPath, workspacePath: workspacePath);
    try {
      if (Platform.isWindows) {
        final exists =
            File(resolved).existsSync() || Directory(resolved).existsSync();
        if (exists) {
          await Process.start('explorer.exe', ['/select,$resolved']);
        } else {
          final parent = p.dirname(resolved);
          await Process.start('explorer.exe', [parent]);
        }
      } else if (Platform.isMacOS) {
        await Process.start('open', ['-R', resolved]);
      } else {
        await Process.start('xdg-open', [p.dirname(resolved)]);
      }
    } catch (error) {
      debugPrint('DesktopWindow.revealInFileManager failed: $error');
    }
  }

  /// Opens [rawPath] in the user's configured external editor (e.g. VS Code,
  /// Cursor, Zed, custom command template) with optional `{line}` jump, falling
  /// back cleanly to the system default application.
  static Future<void> openInExternalEditor(
    String rawPath, {
    String? workspacePath,
    int? line,
    AppSettings? settings,
  }) async {
    if (!isSupported) return;
    final resolved = resolveLocalPath(rawPath, workspacePath: workspacePath);
    final template = settings?.effectiveExternalEditorCommand.trim() ?? '';
    if (template.isEmpty) {
      await openInDefaultApp(resolved, workspacePath: workspacePath);
      return;
    }

    final targetLine = (line != null && line > 0) ? line : 1;
    final tokens = _tokenizeCommandTemplate(
      template,
      file: resolved,
      line: '$targetLine',
    );
    if (tokens.isEmpty) {
      await openInDefaultApp(resolved, workspacePath: workspacePath);
      return;
    }

    try {
      await Process.start(
        tokens.first,
        tokens.sublist(1),
        mode: ProcessStartMode.detached,
        runInShell: Platform.isWindows,
      );
    } catch (error) {
      debugPrint(
        'DesktopWindow.openInExternalEditor failed ($tokens), falling back: $error',
      );
      await openInDefaultApp(resolved, workspacePath: workspacePath);
    }
  }

  /// Splits a command template like `code --goto "{file}:{line}"` into argv
  /// tokens while substituting `{file}` and `{line}` safely.
  static List<String> _tokenizeCommandTemplate(
    String template, {
    required String file,
    required String line,
  }) {
    final tokens = <String>[];
    final current = StringBuffer();
    String? quote;
    for (var i = 0; i < template.length; i++) {
      final ch = template[i];
      if (quote != null) {
        if (ch == quote) {
          quote = null;
        } else {
          current.write(ch);
        }
      } else if (ch == '"' || ch == "'") {
        quote = ch;
      } else if (ch == ' ' || ch == '\t') {
        if (current.isNotEmpty) {
          tokens.add(
            current
                .toString()
                .replaceAll('{file}', file)
                .replaceAll('{line}', line),
          );
          current.clear();
        }
      } else {
        current.write(ch);
      }
    }
    if (current.isNotEmpty) {
      tokens.add(
        current
            .toString()
            .replaceAll('{file}', file)
            .replaceAll('{line}', line),
      );
    }
    return tokens;
  }

  /// Opens [rawPath] in the user's default editor/application.
  static Future<void> openInDefaultApp(
    String rawPath, {
    String? workspacePath,
  }) async {
    if (!isSupported) return;
    final resolved = resolveLocalPath(rawPath, workspacePath: workspacePath);
    try {
      if (Platform.isWindows) {
        await Process.start(
          'cmd',
          ['/c', 'start', '', resolved],
          runInShell: false,
        );
      } else if (Platform.isMacOS) {
        await Process.start('open', [resolved]);
      } else {
        await Process.start('xdg-open', [resolved]);
      }
    } catch (error) {
      debugPrint('DesktopWindow.openInDefaultApp failed: $error');
    }
  }
}
