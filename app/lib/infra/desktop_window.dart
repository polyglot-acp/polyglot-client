import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:nativeapi/nativeapi.dart' as native;
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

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
      if (Platform.isMacOS) {
        // cnativeapi hides standard traffic-light buttons when TitleBarStyle.hidden
        // is set; re-enable them so macOS keeps native close/minimize/zoom controls
        // inside PolyglotTitleBar's 74px leading clearance.
        window.isWindowControlButtonsVisible = true;
      }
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

  static Timer? _pendingResizeTimer;

  /// Runs [action] strictly outside any active Flutter frame phase.
  ///
  /// On Windows, synchronous Win32 `SetWindowPos` calls (from `window.setSize`,
  /// `window.bounds =`, `maximize`, `minimize`, etc.) pump `WM_SIZE`/`WM_PAINT`
  /// synchronously, which causes Flutter's embedder to invoke
  /// `SchedulerBinding.handleDrawFrame` immediately. Calling those inside
  /// `postFrameCallbacks` or `persistentCallbacks` re-enters `handleDrawFrame`
  /// and trips `_schedulerPhase == SchedulerPhase.midFrameMicrotasks`, aborting
  /// the resize paint and leaving stale/black swapchain regions.
  static void _runOutsideFrame(VoidCallback action) {
    SchedulerPhase phase;
    try {
      phase = SchedulerBinding.instance.schedulerPhase;
    } catch (_) {
      phase = SchedulerPhase.idle;
    }
    if (phase == SchedulerPhase.idle) {
      action();
    } else {
      Timer.run(action);
    }
  }

  /// Captures the current window state read-only before entering Quick-Prompt
  /// mode (without mutating Win32 geometry or triggering synchronous repaints).
  static QuickPromptWindowSnapshot? captureQuickPromptSnapshot() {
    if (!isSupported) return null;
    try {
      final window = WindowManager.instance.getCurrent();
      if (window == null) return null;
      return QuickPromptWindowSnapshot(
        wasVisible: window.isVisible,
        wasMinimized: window.isMinimized,
        wasMaximized: window.isMaximized,
        wasFocused: window.isFocused,
        bounds: window.bounds,
      );
    } catch (error) {
      debugPrint('DesktopWindow.captureQuickPromptSnapshot skipped: $error');
      return null;
    }
  }

  static native.Rectangle? _computeQuickPromptBounds({
    required double width,
    required double height,
    native.Rectangle? referenceBounds,
  }) {
    try {
      final displays = native.DisplayManager.instance.getAll();
      native.Display? targetDisplay;
      if (displays.isNotEmpty) {
        // Spotlight/Raycast style: prefer the display currently under the
        // cursor, falling back to the window's display, then primary.
        final cursor = native.DisplayManager.instance.getCursorPosition();
        for (final display in displays) {
          final wa = display.workArea;
          if (cursor.x >= wa.x &&
              cursor.x < wa.x + wa.width &&
              cursor.y >= wa.y &&
              cursor.y < wa.y + wa.height) {
            targetDisplay = display;
            break;
          }
        }
        if (targetDisplay == null && referenceBounds != null) {
          final cx = referenceBounds.x + referenceBounds.width / 2;
          final cy = referenceBounds.y + referenceBounds.height / 2;
          for (final display in displays) {
            final wa = display.workArea;
            if (cx >= wa.x &&
                cx < wa.x + wa.width &&
                cy >= wa.y &&
                cy < wa.y + wa.height) {
              targetDisplay = display;
              break;
            }
          }
        }
      }
      targetDisplay ??= native.DisplayManager.instance.getPrimary();
      if (targetDisplay == null) return null;
      final wa = targetDisplay.workArea;
      if (wa.width < width || wa.height < height) return null;
      final x = wa.x + (wa.width - width) / 2;
      // Anchor slightly above vertical center using the expanded height so
      // compact -> expanded growth never jumps or clips behind the taskbar.
      final anchorHeight = math.max(height, 470.0).clamp(height, wa.height);
      final maxOffsetY = math.max(0.0, wa.height - height);
      final y =
          wa.y +
          ((wa.height - anchorHeight) * 0.34).clamp(
            math.min(24.0, maxOffsetY),
            maxOffsetY,
          );
      return native.Rectangle(x: x, y: y, width: width, height: height);
    } catch (_) {
      return null;
    }
  }

  /// Transitions the host window into compact always-on-top Quick-Prompt mode
  /// and returns a [QuickPromptWindowSnapshot] for clean restoration later.
  ///
  /// Prefer calling [captureQuickPromptSnapshot] + `setState` first so Flutter
  /// paints `QuickPromptWindow` (never the full workbench) on the very first
  /// synchronous resize frame.
  static QuickPromptWindowSnapshot? enterQuickPromptMode({
    QuickPromptWindowSnapshot? snapshot,
    double width = 660,
    double height = 250,
  }) {
    if (!isSupported) return null;
    final snap = snapshot ?? captureQuickPromptSnapshot();
    if (snap == null) return null;
    _pendingResizeTimer?.cancel();
    _pendingResizeTimer = null;

    _runOutsideFrame(() {
      try {
        final window = WindowManager.instance.getCurrent();
        if (window == null) return;
        final clampedH = height.clamp(164.0, 560.0);
        window.minimumSize = const Size(520, 152).toNative();
        // `window.bounds = ...` performs restore/unmaximize + move + resize in
        // a single DPI-aware Win32 SetWindowPos instead of 4 separate redraws.
        final targetBounds = _computeQuickPromptBounds(
          width: width,
          height: clampedH,
          referenceBounds: snap.bounds,
        );
        if (targetBounds != null) {
          window.bounds = targetBounds;
        } else {
          if (snap.wasMinimized) {
            window.restore();
          }
          if (snap.wasMaximized) {
            window.unmaximize();
          }
          window.setSize(Size(width, clampedH).toNative(), false);
          window.center();
        }
        window.isAlwaysOnTop = true;
        if (!snap.wasVisible) {
          window.show();
        }
        window.focus();
      } catch (error) {
        debugPrint('DesktopWindow.enterQuickPromptMode skipped: $error');
      }
    });
    return snap;
  }

  /// Dynamically resizes the Quick-Prompt floating window (e.g., expanding
  /// vertically while streaming an inline response).
  ///
  /// Always deferred and coalesced via a zero-delay timer so Win32
  /// `SetWindowPos` never runs re-entrantly inside a Flutter draw frame.
  static void resizeQuickPromptWindow({
    double width = 660,
    required double height,
  }) {
    if (!isSupported) return;
    final clampedH = height.clamp(164.0, 560.0);
    _pendingResizeTimer?.cancel();
    _pendingResizeTimer = Timer(Duration.zero, () {
      _pendingResizeTimer = null;
      _runOutsideFrame(() {
        try {
          final window = WindowManager.instance.getCurrent();
          if (window == null) return;
          final currentBounds = window.bounds;
          if ((currentBounds.height - clampedH).abs() < 4 &&
              (currentBounds.width - width).abs() < 4) {
            return;
          }
          window.setSize(Size(width, clampedH).toNative(), false);
        } catch (error) {
          debugPrint('DesktopWindow.resizeQuickPromptWindow skipped: $error');
        }
      });
    });
  }

  /// Restores the host window from Quick-Prompt compact mode back to normal
  /// workbench geometry (or returns focus/minimizes if summoned from another
  /// app and dismissed without expanding).
  static void exitQuickPromptMode(
    QuickPromptWindowSnapshot? snapshot, {
    required bool expandToMain,
  }) {
    if (!isSupported) return;
    _pendingResizeTimer?.cancel();
    _pendingResizeTimer = null;
    _runOutsideFrame(() {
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
          if (!window.isVisible) {
            window.show();
          }
          window.focus();
        } else if (snapshot != null &&
            (snapshot.wasMinimized || !snapshot.wasVisible)) {
          window.minimize();
        } else if (snapshot != null && !snapshot.wasFocused) {
          window.blur();
        }
      } catch (error) {
        debugPrint('DesktopWindow.exitQuickPromptMode skipped: $error');
      }
    });
  }

  static final RegExp _windowsDrivePathRe = RegExp(r'^[A-Za-z]:[/\\]');
  static final RegExp _leadingSlashWindowsDriveRe = RegExp(r'^/[A-Za-z]:[/\\]');

  /// Returns `true` when [rawPath] uses Windows drive (`C:\...`, `C:/...`),
  /// UNC (`\\server\share`), or backslash path syntax.
  static bool isWindowsStylePath(String rawPath) {
    final trimmed = rawPath.trim();
    return _windowsDrivePathRe.hasMatch(trimmed) ||
        trimmed.startsWith(r'\\') ||
        (trimmed.contains('\\') && !trimmed.startsWith('/'));
  }

  /// Selects the matching `package:path` context (`p.windows` vs `p.posix` vs
  /// host default) based on [rawPath] and optional [workspacePath], keeping
  /// remote macOS/Linux POSIX paths POSIX on Windows and remote Windows paths
  /// Windows-style on macOS/Linux.
  static p.Context pathContextFor(String rawPath, {String? workspacePath}) {
    final trimmed = rawPath.trim();
    if (isWindowsStylePath(trimmed)) return p.windows;
    if (trimmed.startsWith('/')) return p.posix;
    final ws = workspacePath?.trim();
    if (ws != null && ws.isNotEmpty) {
      if (isWindowsStylePath(ws)) return p.windows;
      if (ws.startsWith('/')) return p.posix;
    }
    return p.context;
  }

  /// Cross-OS-safe basename handling both Windows (`C:\a\b`) and POSIX (`/a/b`)
  /// paths regardless of the local host OS.
  static String crossOsBasename(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return '';
    final ctx = pathContextFor(trimmed);
    final normalized = ctx.normalize(trimmed);
    final base = ctx.basename(normalized);
    return base.isNotEmpty ? base : trimmed;
  }

  /// Normalizes ACP file paths (handling case-insensitive `file://` URIs,
  /// `file://localhost/...` and 2-slash `file://C:/...` Windows URIs, percent-
  /// encoded local paths, Windows `/C:/...` prefixes, and resolving relative
  /// paths against [workspacePath] using the matching Windows/POSIX path
  /// semantics).
  ///
  /// When [probeFilesystem] is `false`, performs pure lexical normalization
  /// without probing disk (`File.existsSync` / `Directory.existsSync`), which
  /// security callers use before root-containment and symlink checks.
  static final RegExp _encodedPathSeparatorRe = RegExp(
    r'%(?:2[fF]|3[aA]|5[cC])',
  );

  static String resolveLocalPath(
    String rawPath, {
    String? workspacePath,
    bool probeFilesystem = true,
  }) {
    var cleaned = rawPath.trim();
    if (cleaned.toLowerCase().startsWith('file://')) {
      cleaned = _extractFileUriPath(cleaned);
      return _normalizeAndJoin(cleaned, workspacePath: workspacePath);
    }
    final rawNormalized = _normalizeAndJoin(
      cleaned,
      workspacePath: workspacePath,
    );
    if (!cleaned.contains('%')) {
      return rawNormalized;
    }
    // Preserve literal percent-encoded directory names on disk (such as Grok
    // CLI's `C:\Users\...\.grok\sessions\C%3A%5CUsers%5C...\images\foo.jpg`)
    // instead of decoding `%3A` / `%5C` / `%2F` into invalid path separators.
    if (_encodedPathSeparatorRe.hasMatch(cleaned)) {
      return rawNormalized;
    }
    if (probeFilesystem) {
      try {
        if (File(rawNormalized).existsSync() ||
            Directory(rawNormalized).existsSync()) {
          return rawNormalized;
        }
      } catch (_) {
        // Ignore cross-OS path probes that are invalid on the current host OS.
      }
    }
    cleaned = _safeDecodePercent(cleaned);
    return _normalizeAndJoin(cleaned, workspacePath: workspacePath);
  }

  static String _normalizeAndJoin(String cleanedPath, {String? workspacePath}) {
    var cleaned = cleanedPath;
    if (_leadingSlashWindowsDriveRe.hasMatch(cleaned)) {
      cleaned = cleaned.substring(1);
    }
    final ctx = pathContextFor(cleaned, workspacePath: workspacePath);
    if (workspacePath != null &&
        workspacePath.isNotEmpty &&
        !ctx.isAbsolute(cleaned)) {
      cleaned = ctx.join(workspacePath, cleaned);
    }
    return ctx.normalize(cleaned);
  }

  static String _extractFileUriPath(String input) {
    var normalized = 'file://${input.substring(7)}';
    if (normalized.toLowerCase().startsWith('file://localhost/')) {
      normalized =
          'file:///${normalized.substring('file://localhost/'.length)}';
    }
    final twoSlashWin = RegExp(
      r'^file://([A-Za-z](?::|%3A)[/\\].*)$',
      caseSensitive: false,
    ).firstMatch(normalized);
    if (twoSlashWin != null) {
      normalized = 'file:///${twoSlashWin.group(1)!.replaceAll('\\', '/')}';
    }
    var rawPathPart = normalized.substring(7);
    if (RegExp(
      r'^/[A-Za-z](?::|%3A)[/\\]',
      caseSensitive: false,
    ).hasMatch(rawPathPart)) {
      rawPathPart = rawPathPart.substring(1);
    }
    if (RegExp(
      r'^[A-Za-z]%3A[/\\]',
      caseSensitive: false,
    ).hasMatch(rawPathPart)) {
      rawPathPart = '${rawPathPart[0]}:${rawPathPart.substring(4)}';
    }
    final bodyAfterDrive = rawPathPart.replaceFirst(
      RegExp(r'^[A-Za-z]:[/\\]'),
      '',
    );
    // Preserve literal percent-encoded path segments even when naively wrapped
    // in a `file://` URI (e.g. Grok CLI session directories on Windows/POSIX).
    if (_encodedPathSeparatorRe.hasMatch(bodyAfterDrive)) {
      return rawPathPart;
    }
    final parsedUri = Uri.tryParse(normalized);
    if (parsedUri != null) {
      try {
        final isWinTarget =
            _leadingSlashWindowsDriveRe.hasMatch(parsedUri.path) ||
            parsedUri.host.isNotEmpty;
        return parsedUri.toFilePath(windows: isWinTarget);
      } catch (_) {
        var fallback = _safeDecodePercent(parsedUri.path);
        if (_leadingSlashWindowsDriveRe.hasMatch(fallback)) {
          fallback = fallback.substring(1);
        }
        return fallback;
      }
    }
    var raw = _safeDecodePercent(normalized.substring(7));
    if (_leadingSlashWindowsDriveRe.hasMatch(raw)) {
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
    String? editorCommandTemplate,
  }) async {
    if (!isSupported) return;
    final resolved = resolveLocalPath(rawPath, workspacePath: workspacePath);
    final template = editorCommandTemplate?.trim() ?? '';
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
