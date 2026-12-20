import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../infra/process_runner.dart';
import '../session/session_ports.dart';

/// A single styled UTF-16 range inside an inline `!` / `!!` shell command,
/// produced directly by the user's real shell syntax-highlighting plugin
/// (e.g. `zsh-syntax-highlighting` or `fast-syntax-highlighting`).
@immutable
final class ShellHighlightSpan {
  const ShellHighlightSpan({
    required this.start,
    required this.end,
    this.fg,
    this.bg,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.faint = false,
  });

  /// Inclusive UTF-16 code-unit start offset in the command text.
  final int start;

  /// Exclusive UTF-16 code-unit end offset in the command text.
  final int end;

  /// Terminal foreground color token (e.g. `green`, `red`, `yellow`, `#a6e3a1`, `242`).
  final String? fg;

  /// Terminal background color token, if any.
  final String? bg;

  final bool bold;
  final bool italic;
  final bool underline;
  final bool faint;

  bool get hasStyle =>
      fg != null || bg != null || bold || italic || underline || faint;

  Map<String, Object?> toJson() => <String, Object?>{
    'start': start,
    'end': end,
    if (fg != null) 'fg': fg,
    if (bg != null) 'bg': bg,
    if (bold) 'bold': true,
    if (italic) 'italic': true,
    if (underline) 'underline': true,
    if (faint) 'faint': true,
  };

  static ShellHighlightSpan? fromJson(Map<String, Object?> json) {
    final start = json['start'] is num ? (json['start']! as num).toInt() : null;
    final end = json['end'] is num ? (json['end']! as num).toInt() : null;
    if (start == null || end == null || end <= start) return null;
    return ShellHighlightSpan(
      start: start,
      end: end,
      fg: json['fg'] is String ? json['fg']! as String : null,
      bg: json['bg'] is String ? json['bg']! as String : null,
      bold: json['bold'] == true,
      italic: json['italic'] == true,
      underline: json['underline'] == true,
      faint: json['faint'] == true,
    );
  }

  bool sameStyleAs(ShellHighlightSpan other) =>
      fg == other.fg &&
      bg == other.bg &&
      bold == other.bold &&
      italic == other.italic &&
      underline == other.underline &&
      faint == other.faint;

  /// Parses zsh `region_highlight` entries (`"<start> <end> <spec>"`) into
  /// non-overlapping, sorted UTF-16 [ShellHighlightSpan] ranges.
  ///
  /// Zsh reports 0-based Unicode code-point indices; this method converts them
  /// accurately to Dart UTF-16 offsets (handling CJK and surrogate-pair emojis)
  /// and resolves overlapping entries with last-write-wins precedence matching
  /// ZLE's renderer.
  static List<ShellHighlightSpan> parseZshRegionHighlight(
    String text,
    List<String> entries,
  ) {
    if (text.isEmpty || entries.isEmpty) {
      return const <ShellHighlightSpan>[];
    }

    final cpToUtf16 = _codePointToUtf16Offsets(text);
    final cpCount = cpToUtf16.length - 1;
    if (cpCount <= 0) return const <ShellHighlightSpan>[];

    final styles = List<_CellStyle?>.filled(cpCount, null);

    for (final rawLine in entries) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final match = _regionLinePattern.firstMatch(line);
      if (match == null) continue;
      final rawStart = int.tryParse(match.group(1)!);
      final rawEnd = int.tryParse(match.group(2)!);
      final spec = match.group(3)?.trim() ?? '';
      if (rawStart == null || rawEnd == null || spec.isEmpty) continue;

      final startCp = rawStart.clamp(0, cpCount);
      final endCp = rawEnd.clamp(0, cpCount);
      if (startCp >= endCp) continue;

      final parsed = _parseZshStyleSpec(spec);
      if (parsed == null) continue;

      for (var i = startCp; i < endCp; i++) {
        if (parsed.resetAll) {
          styles[i] = null;
        } else {
          final prev = styles[i];
          styles[i] = prev == null ? parsed : prev.merge(parsed);
        }
      }
    }

    final result = <ShellHighlightSpan>[];
    var runStartCp = -1;
    _CellStyle? runStyle;

    void flush(int endCp) {
      final style = runStyle;
      if (runStartCp >= 0 && style != null && style.hasStyle) {
        final uStart = cpToUtf16[runStartCp];
        final uEnd = cpToUtf16[endCp];
        if (uStart < uEnd) {
          result.add(
            ShellHighlightSpan(
              start: uStart,
              end: uEnd,
              fg: style.fg,
              bg: style.bg,
              bold: style.bold,
              italic: style.italic,
              underline: style.underline,
              faint: style.faint,
            ),
          );
        }
      }
      runStartCp = -1;
      runStyle = null;
    }

    for (var i = 0; i < cpCount; i++) {
      final cell = styles[i];
      if (cell == null || !cell.hasStyle) {
        flush(i);
        continue;
      }
      if (runStyle == null) {
        runStartCp = i;
        runStyle = cell;
      } else if (runStyle != cell) {
        flush(i);
        runStartCp = i;
        runStyle = cell;
      }
    }
    flush(cpCount);
    return List<ShellHighlightSpan>.unmodifiable(result);
  }

  static final RegExp _regionLinePattern = RegExp(r'^(\d+)\s+(\d+)\s+(.+)$');

  static List<int> _codePointToUtf16Offsets(String text) {
    final offsets = <int>[0];
    var utf16 = 0;
    for (final rune in text.runes) {
      utf16 += rune > 0xFFFF ? 2 : 1;
      offsets.add(utf16);
    }
    return offsets;
  }

  static _CellStyle? _parseZshStyleSpec(String spec) {
    // Strip optional `memo=...` trailing metadata emitted by newer zsh versions.
    final tokens = spec
        .split(RegExp(r'[\s,]+'))
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty && !t.startsWith('memo='))
        .toList(growable: false);
    if (tokens.isEmpty) return null;

    var resetAll = false;
    String? fg;
    String? bg;
    var bold = false;
    var italic = false;
    var underline = false;
    var faint = false;

    for (final rawToken in tokens) {
      final token = rawToken.toLowerCase();
      if (token == 'none' || token == 'default') {
        resetAll = true;
        continue;
      }
      if (token.startsWith('fg=')) {
        final value = token.substring(3).trim();
        if (value.isNotEmpty && value != 'none' && value != 'default') {
          fg = value;
        }
        continue;
      }
      if (token.startsWith('bg=')) {
        final value = token.substring(3).trim();
        if (value.isNotEmpty && value != 'none' && value != 'default') {
          bg = value;
        }
        continue;
      }
      switch (token) {
        case 'bold':
          bold = true;
        case 'italic':
          italic = true;
        case 'underline':
          underline = true;
        case 'faint' || 'dim':
          faint = true;
      }
    }

    if (resetAll &&
        fg == null &&
        bg == null &&
        !bold &&
        !italic &&
        !underline &&
        !faint) {
      return const _CellStyle(resetAll: true);
    }
    if (fg == null &&
        bg == null &&
        !bold &&
        !italic &&
        !underline &&
        !faint) {
      return null;
    }
    return _CellStyle(
      fg: fg,
      bg: bg,
      bold: bold,
      italic: italic,
      underline: underline,
      faint: faint,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ShellHighlightSpan &&
          start == other.start &&
          end == other.end &&
          sameStyleAs(other);

  @override
  int get hashCode =>
      Object.hash(start, end, fg, bg, bold, italic, underline, faint);
}

@immutable
final class _CellStyle {
  const _CellStyle({
    this.fg,
    this.bg,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.faint = false,
    this.resetAll = false,
  });

  final String? fg;
  final String? bg;
  final bool bold;
  final bool italic;
  final bool underline;
  final bool faint;
  final bool resetAll;

  bool get hasStyle =>
      fg != null || bg != null || bold || italic || underline || faint;

  _CellStyle merge(_CellStyle next) => _CellStyle(
        fg: next.fg ?? fg,
        bg: next.bg ?? bg,
        bold: bold || next.bold,
        italic: italic || next.italic,
        underline: underline || next.underline,
        faint: faint || next.faint,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _CellStyle &&
          fg == other.fg &&
          bg == other.bg &&
          bold == other.bold &&
          italic == other.italic &&
          underline == other.underline &&
          faint == other.faint &&
          resetAll == other.resetAll;

  @override
  int get hashCode =>
      Object.hash(fg, bg, bold, italic, underline, faint, resetAll);
}

/// Semantic kind of a Tab-completion candidate in inline `!` / `!!` shell mode.
enum ShellCompletionKind {
  alias,
  function,
  command,
  directory,
  file,
  branch,
  script,
}

/// A single Tab-completion candidate.
@immutable
final class ShellCompletionItem {
  const ShellCompletionItem({
    required this.value,
    required this.label,
    required this.kind,
    this.detail,
    this.appendSpaceOnComplete = true,
  });

  /// Escaped/formatted text inserted into the command line.
  final String value;

  /// Human-readable label shown in the popover.
  final String label;

  /// Semantic category used for badge styling.
  final ShellCompletionKind kind;

  /// Optional short description (e.g. alias expansion or package script).
  final String? detail;

  /// Whether accepting this candidate appends a trailing space automatically
  /// (`false` for directories so the user can keep pressing `Tab` deeper).
  final bool appendSpaceOnComplete;

  Map<String, Object?> toJson() => <String, Object?>{
    'value': value,
    'label': label,
    'kind': kind.name,
    if (detail != null && detail!.isNotEmpty) 'detail': detail,
    'appendSpaceOnComplete': appendSpaceOnComplete,
  };

  static ShellCompletionItem? fromJson(Map<String, Object?> json) {
    final value = json['value'] is String ? json['value']! as String : '';
    final label = json['label'] is String ? json['label']! as String : value;
    if (value.isEmpty && label.isEmpty) return null;
    final rawKind = json['kind'] is String ? json['kind']! as String : '';
    final kind = ShellCompletionKind.values.firstWhere(
      (k) => k.name == rawKind,
      orElse: () => ShellCompletionKind.command,
    );
    return ShellCompletionItem(
      value: value,
      label: label,
      kind: kind,
      detail: json['detail'] is String ? json['detail']! as String : null,
      appendSpaceOnComplete: json['appendSpaceOnComplete'] is bool
          ? json['appendSpaceOnComplete']! as bool
          : true,
    );
  }
}

/// Result of computing Tab completion at a cursor offset inside a shell command.
@immutable
final class ShellCompletionResult {
  const ShellCompletionResult({
    required this.replaceStart,
    required this.replaceEnd,
    required this.prefix,
    required this.commonPrefix,
    required this.items,
  });

  factory ShellCompletionResult.fromJson(Map<String, Object?> json) {
    final rawItems = json['items'];
    final items = <ShellCompletionItem>[];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is Map) {
          final parsed = ShellCompletionItem.fromJson(
            raw.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (parsed != null) items.add(parsed);
        }
      }
    }
    return ShellCompletionResult(
      replaceStart: json['replaceStart'] is num
          ? (json['replaceStart']! as num).toInt()
          : 0,
      replaceEnd: json['replaceEnd'] is num
          ? (json['replaceEnd']! as num).toInt()
          : 0,
      prefix: json['prefix'] is String ? json['prefix']! as String : '',
      commonPrefix: json['commonPrefix'] is String
          ? json['commonPrefix']! as String
          : '',
      items: List<ShellCompletionItem>.unmodifiable(items),
    );
  }

  final int replaceStart;
  final int replaceEnd;
  final String prefix;
  final String commonPrefix;
  final List<ShellCompletionItem> items;

  bool get isEmpty => items.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'replaceStart': replaceStart,
    'replaceEnd': replaceEnd,
    'prefix': prefix,
    'commonPrefix': commonPrefix,
    'items': [for (final item in items) item.toJson()],
  };
}

/// Common interface implemented by local [ShellAssistantService] and remote
/// Hub-backed shell assistant proxies (L2 remote terminal intelligence).
abstract interface class ShellAssistantProvider implements Listenable {
  Future<void> ensureReady();

  Future<List<ShellHighlightSpan>> highlight(String text, {String? cwd});

  Future<ShellCompletionResult> complete(
    String text, {
    required int cursorOffset,
    String? cwd,
  });
}

/// Snapshot of shell commands, aliases, functions, and builtins discovered from
/// the user's environment (`.zshrc` on Unix zsh + `$PATH` / `%PATH%`).
@immutable
final class ShellCommandIndex {
  const ShellCommandIndex({
    this.aliases = const <String, String>{},
    this.functions = const <String>{},
    this.builtins = const <String>{},
    this.pathExecutables = const <String>{},
  });

  final Map<String, String> aliases;
  final Set<String> functions;
  final Set<String> builtins;
  final Set<String> pathExecutables;

  ShellCommandIndex copyWith({
    Map<String, String>? aliases,
    Set<String>? functions,
    Set<String>? builtins,
    Set<String>? pathExecutables,
  }) {
    return ShellCommandIndex(
      aliases: aliases ?? this.aliases,
      functions: functions ?? this.functions,
      builtins: builtins ?? this.builtins,
      pathExecutables: pathExecutables ?? this.pathExecutables,
    );
  }
}

/// Provides native inline shell intelligence for `!` / `!!` composer mode:
/// 1. **Real-plugin Zsh syntax highlighting** (macOS/Linux when `zsh` has
///    `zsh-syntax-highlighting` or `fast-syntax-highlighting` installed,
///    including `zsh-defer` setups). If the user has no plugin (or on Windows),
///    the helper exits immediately and highlighting stays off (clean monospace).
/// 2. **`.zshrc` alias & function awareness**: discovers aliases/functions once
///    and signals [needsRcForCommand] so `SessionController` only sources
///    `~/.zshrc` when a command actually invokes a user alias/function.
/// 3. **Cross-platform `Tab` completion** (macOS, Linux, Windows): commands,
///    aliases, functions, workspace/absolute/`~/` paths, `git` branches &
///    changed files, and `package.json` scripts.
final class ShellAssistantService extends ChangeNotifier
    implements ShellAssistantProvider, ShellAssistantPort {
  ShellAssistantService({
    ProcessRunner? processRunner,
    bool? enableZshBridge,
    Map<String, String>? environmentOverride,
    bool? isWindowsOverride,
    this.zshExecutableOverride,
    this.zshrcPathOverride,
    ShellCommandIndex? initialIndex,
  }) : _processRunner = processRunner ?? const IoProcessRunner(),
       _isWindows = isWindowsOverride ?? Platform.isWindows,
       _environment = environmentOverride,
       _enableZshBridge =
           enableZshBridge ??
           (!(isWindowsOverride ?? Platform.isWindows) &&
               !Platform.environment.containsKey('FLUTTER_TEST')),
       _index = initialIndex ?? const ShellCommandIndex();

  final ProcessRunner _processRunner;
  final bool _isWindows;
  final Map<String, String>? _environment;
  final String? zshExecutableOverride;
  final String? zshrcPathOverride;
  final bool _enableZshBridge;

  ShellCommandIndex _index;
  bool _pathScanned = false;
  Future<void>? _pathScanFuture;

  // Persistent headless zsh bridge state (active ONLY if user has _zsh_highlight)
  ManagedProcess? _zshProcess;
  StreamSubscription<String>? _zshStdoutSub;
  Future<void>? _bridgeInitFuture;
  bool _bridgeInitialized = false;
  bool _hasSyntaxHighlighter = false;
  DateTime? _loadedZshrcMtime;
  String? _lastBridgeCwd;
  int _highlightSeq = 0;
  final Map<int, Completer<List<String>>> _pendingHighlights =
      <int, Completer<List<String>>>{};
  bool _disposed = false;

  // Streaming parser state for zsh bridge stdout
  bool _readingIndex = false;
  final Map<String, String> _incomingAliases = <String, String>{};
  final Set<String> _incomingFunctions = <String>{};
  final Set<String> _incomingBuiltins = <String>{};
  int? _activeHighlightSeq;
  final List<String> _activeHighlightLines = <String>[];
  Completer<void>? _bridgeReadyCompleter;

  /// Current command/alias/function index.
  ShellCommandIndex get index => _index;

  /// Whether the user's real `zsh` syntax-highlighting plugin is active.
  bool get hasSyntaxHighlighter => _hasSyntaxHighlighter;

  Map<String, String> get _effectiveEnv =>
      _environment ??
      DesktopShellEnvironment.loadedShellEnv ??
      Platform.environment;

  String? get _zshrcPath {
    if (zshrcPathOverride != null) return zshrcPathOverride;
    final home = _effectiveEnv['HOME'];
    if (home == null || home.isEmpty) return null;
    return p.join(home, '.zshrc');
  }

  DateTime? _currentZshrcMtime() {
    final path = _zshrcPath;
    if (path == null) return null;
    try {
      final stat = File(path).statSync();
      if (stat.type == FileSystemEntityType.notFound) return null;
      return stat.modified;
    } catch (_) {
      return null;
    }
  }

  /// Lazily initializes `$PATH` indexing and (on Unix zsh) the headless plugin
  /// bridge. Safe to call repeatedly; restarts automatically if `~/.zshrc`
  /// mtime changed since last load.
  @override
  Future<void> ensureReady() async {
    if (_disposed) return;

    // Kick off PATH scan once in parallel.
    _pathScanFuture ??= _scanPathExecutables();

    if (!_enableZshBridge || _isWindows) {
      await _pathScanFuture;
      return;
    }

    final currentMtime = _currentZshrcMtime();
    if (_bridgeInitialized &&
        _loadedZshrcMtime != null &&
        currentMtime != null &&
        currentMtime != _loadedZshrcMtime) {
      await _shutdownBridge();
      _bridgeInitialized = false;
      _bridgeInitFuture = null;
    }

    if (_bridgeInitialized) return;
    _bridgeInitFuture ??= _initZshBridge(zshrcMtime: currentMtime);
    await _bridgeInitFuture;
  }

  /// Queries the user's real zsh syntax-highlighting plugin for [command]
  /// evaluated in [cwd]. Returns an empty list if no real plugin is installed,
  /// on Windows, or if [command] is empty.
  @override
  Future<List<ShellHighlightSpan>> highlight(
    String command, {
    String? cwd,
  }) async {
    if (_disposed || command.isEmpty || _isWindows || !_enableZshBridge) {
      return const <ShellHighlightSpan>[];
    }
    await ensureReady();
    if (_disposed || !_hasSyntaxHighlighter || _zshProcess == null) {
      return const <ShellHighlightSpan>[];
    }

    final proc = _zshProcess;
    if (proc == null) return const <ShellHighlightSpan>[];

    final sanitizedText = command.replaceAll('\u0000', '');
    final seq = ++_highlightSeq;
    final completer = Completer<List<String>>();
    _pendingHighlights[seq] = completer;

    try {
      if (cwd != null && cwd.isNotEmpty && cwd != _lastBridgeCwd) {
        final cleanCwd = cwd.replaceAll('\u0000', '');
        if (Directory(cleanCwd).existsSync()) {
          _lastBridgeCwd = cleanCwd;
          proc.stdin.add(utf8.encode('C\t$cleanCwd\u0000'));
        }
      }
      proc.stdin.add(utf8.encode('H\t$seq\t$sanitizedText\u0000'));
      final sink = proc.stdin;
      if (sink is IOSink) {
        await sink.flush();
      }

      final lines = await completer.future.timeout(
        const Duration(milliseconds: 600),
        onTimeout: () {
          _pendingHighlights.remove(seq);
          return const <String>[];
        },
      );
      if (_disposed || lines.isEmpty) {
        return const <ShellHighlightSpan>[];
      }
      return ShellHighlightSpan.parseZshRegionHighlight(sanitizedText, lines);
    } catch (_) {
      _pendingHighlights.remove(seq);
      return const <ShellHighlightSpan>[];
    }
  }

  /// Returns `true` if [command] invokes any alias or function discovered from
  /// the user's `.zshrc`, or any non-path command word absent from `$PATH` and
  /// shell builtins (catching newly added or deferred `.zshrc` commands).
  @override
  bool needsRcForCommand(String command) {
    if (_isWindows) return false;
    final words = extractCommandPositionWords(command);
    if (words.isEmpty) return false;
    for (final word in words) {
      if (_index.aliases.containsKey(word) ||
          _index.functions.contains(word)) {
        return true;
      }
      if (_pathScanned &&
          !_looksLikePath(word) &&
          !_index.builtins.contains(word) &&
          !_posixBuiltins.contains(word) &&
          !_index.pathExecutables.contains(word)) {
        return true;
      }
    }
    return false;
  }

  /// Wraps [command] for `zsh -c` so `~/.zshrc` aliases and functions are
  /// expanded at parse time via `eval` (avoiding interactive TTY/prompt noise).
  @override
  String wrapZshRcCommand(String command) => buildZshRcCommand(command);

  static String buildZshRcCommand(String command) {
    final singleQuoted = "'${command.replaceAll("'", "'\\''")}'";
    return 'setopt aliases; [[ -f ~/.zshrc ]] && source ~/.zshrc >/dev/null 2>&1; eval -- $singleQuoted';
  }

  /// Extracts every command-position word from a shell pipeline/chain
  /// (handling `|`, `&&`, `||`, `;`, leading `VAR=val`, and `sudo`/`env`).
  static List<String> extractCommandPositionWords(String command) {
    final words = <String>[];
    final segments = _splitCommandSegments(command);
    for (final seg in segments) {
      final tokens = _tokenizeShellSegment(seg);
      for (final token in tokens) {
        if (token.isEmpty) continue;
        // Skip inline environment variable assignments (`FOO=bar cmd`).
        if (_envAssignmentPattern.hasMatch(token)) continue;
        // Skip transparent command wrappers (`sudo`, `env`, `time`, `noglob`).
        if (_commandWrappers.contains(token)) continue;
        words.add(token);
        break;
      }
    }
    return words;
  }

  static final RegExp _envAssignmentPattern = RegExp(
    r'^[A-Za-z_][A-Za-z0-9_]*=',
  );

  static const Set<String> _commandWrappers = <String>{
    'sudo',
    'env',
    'time',
    'noglob',
    'nocorrect',
    'command',
    'builtin',
    'exec',
  };

  /// Computes cross-platform Tab-completion candidates at [cursorOffset] in
  /// [input], relative to [cwd].
  @override
  Future<ShellCompletionResult> complete(
    String input, {
    required int cursorOffset,
    String? cwd,
    int limit = 40,
  }) async {
    final safeCursor = cursorOffset.clamp(0, input.length);
    if (!_pathScanned) {
      _pathScanFuture ??= _scanPathExecutables();
      await _pathScanFuture;
    }
    if (_enableZshBridge &&
        !_isWindows &&
        !_bridgeInitialized &&
        _bridgeInitFuture != null) {
      await _bridgeInitFuture!.timeout(
        const Duration(milliseconds: 350),
        onTimeout: () {},
      );
    }

    final ctx = _analyzeCursorContext(input, safeCursor);
    final rawPrefix = ctx.rawPrefix;
    final unquotedPrefix = ctx.unquotedPrefix;

    final candidates = <ShellCompletionItem>[];

    if (ctx.isCommandPosition && !_looksLikePath(unquotedPrefix)) {
      candidates.addAll(_completeCommandName(unquotedPrefix, limit: limit));
    } else {
      // 1. Context-aware git subcommand completions (branches & changed files).
      if (ctx.commandName == 'git' &&
          ctx.argIndex >= 2 &&
          !_looksLikePath(unquotedPrefix)) {
        final sub = ctx.firstArg?.toLowerCase();
        if (sub != null && _gitBranchSubcommands.contains(sub)) {
          final branches = await _completeGitBranches(
            cwd,
            unquotedPrefix,
            limit: limit,
          );
          candidates.addAll(branches);
        }
        if (sub != null && _gitStatusFileSubcommands.contains(sub)) {
          final changed = await _completeGitChangedFiles(
            cwd,
            unquotedPrefix,
            quoteChar: ctx.quoteChar,
            limit: limit,
          );
          candidates.addAll(changed);
        }
      }

      // 2. Context-aware package.json script completion (`npm/pnpm/yarn/bun run`).
      if (ctx.commandName != null &&
          _isPackageScriptPosition(
            ctx.commandName!,
            ctx.firstArg,
            ctx.argIndex,
          ) &&
          !_looksLikePath(unquotedPrefix)) {
        candidates.addAll(_completePackageScripts(cwd, unquotedPrefix));
      }

      // 3. Filesystem path completion (workspace-relative, absolute, or `~/`).
      final existingValues = candidates.map((c) => c.value).toSet();
      for (final pathItem in _completePath(
        cwd: cwd,
        rawPrefix: rawPrefix,
        unquotedPrefix: unquotedPrefix,
        quoteChar: ctx.quoteChar,
        limit: limit,
      )) {
        if (existingValues.add(pathItem.value)) {
          candidates.add(pathItem);
        }
      }
    }

    final limited = candidates.length > limit
        ? candidates.sublist(0, limit)
        : candidates;
    final commonPrefix = _longestCommonPrefix(
      limited.map((item) => item.value).toList(growable: false),
    );

    return ShellCompletionResult(
      replaceStart: ctx.replaceStart,
      replaceEnd: safeCursor,
      prefix: rawPrefix,
      commonPrefix: commonPrefix,
      items: List<ShellCompletionItem>.unmodifiable(limited),
    );
  }

  List<ShellCompletionItem> _completeCommandName(
    String prefix, {
    required int limit,
  }) {
    final lowerPrefix = prefix.toLowerCase();
    final seen = <String>{};
    final items = <ShellCompletionItem>[];

    bool matches(String name) {
      if (prefix.isEmpty) return true;
      return name.toLowerCase().startsWith(lowerPrefix);
    }

    // 1. User aliases first.
    final aliasKeys = _index.aliases.keys.where(matches).toList()..sort();
    for (final name in aliasKeys) {
      if (!seen.add(name)) continue;
      items.add(
        ShellCompletionItem(
          value: name,
          label: name,
          kind: ShellCompletionKind.alias,
          detail: _index.aliases[name],
        ),
      );
      if (items.length >= limit) return items;
    }

    // 2. User shell functions.
    final fnNames = _index.functions.where(matches).toList()..sort();
    for (final name in fnNames) {
      if (!seen.add(name)) continue;
      items.add(
        ShellCompletionItem(
          value: name,
          label: name,
          kind: ShellCompletionKind.function,
          detail: 'function',
        ),
      );
      if (items.length >= limit) return items;
    }

    // 3. Builtins + PATH executables sorted cleanly (case-insensitive, and when
    // prefix is empty, standard lowercase CLI tools rank ahead of macOS
    // CamelCase/numeric system daemons like `2to3-3.12` or `AssetCache*`).
    final cmdPool = <String>{
      ..._index.builtins,
      ..._index.pathExecutables,
      ...(_isWindows ? _windowsCmdBuiltins : _posixBuiltins),
    };
    final matchedCmds = cmdPool.where(matches).toList()
      ..sort((a, b) {
        if (prefix.isEmpty) {
          final aStd = _isStandardLowercaseCmd(a);
          final bStd = _isStandardLowercaseCmd(b);
          if (aStd != bStd) return aStd ? -1 : 1;
        }
        final cmp = a.toLowerCase().compareTo(b.toLowerCase());
        return cmp != 0 ? cmp : a.compareTo(b);
      });
    for (final name in matchedCmds) {
      if (!seen.add(name)) continue;
      items.add(
        ShellCompletionItem(
          value: name,
          label: name,
          kind: ShellCompletionKind.command,
        ),
      );
      if (items.length >= limit) return items;
    }
    return items;
  }

  Future<List<ShellCompletionItem>> _completeGitBranches(
    String? cwd,
    String prefix, {
    required int limit,
  }) async {
    if (cwd == null || cwd.isEmpty || !Directory(cwd).existsSync()) {
      return const <ShellCompletionItem>[];
    }
    try {
      final res = await _processRunner.run(
        'git',
        const <String>[
          'for-each-ref',
          '--format=%(refname:short)',
          'refs/heads',
          'refs/remotes',
        ],
        workingDirectory: cwd,
        timeout: const Duration(milliseconds: 1200),
      );
      if (res.exitCode != 0) return const <ShellCompletionItem>[];
      final lowerPrefix = prefix.toLowerCase();
      final seen = <String>{};
      final items = <ShellCompletionItem>[];
      for (final rawLine in const LineSplitter().convert(res.stdout)) {
        final branch = rawLine.trim();
        if (branch.isEmpty || branch.endsWith('/HEAD')) continue;
        if (!branch.toLowerCase().startsWith(lowerPrefix)) continue;
        if (!seen.add(branch)) continue;
        items.add(
          ShellCompletionItem(
            value: branch,
            label: branch,
            kind: ShellCompletionKind.branch,
            detail: 'branch',
          ),
        );
        if (items.length >= limit) break;
      }
      return items;
    } catch (_) {
      return const <ShellCompletionItem>[];
    }
  }

  Future<List<ShellCompletionItem>> _completeGitChangedFiles(
    String? cwd,
    String prefix, {
    required String? quoteChar,
    required int limit,
  }) async {
    if (cwd == null || cwd.isEmpty || !Directory(cwd).existsSync()) {
      return const <ShellCompletionItem>[];
    }
    try {
      final res = await _processRunner.run(
        'git',
        const <String>['status', '--porcelain'],
        workingDirectory: cwd,
        timeout: const Duration(milliseconds: 1200),
      );
      if (res.exitCode != 0) return const <ShellCompletionItem>[];
      final lowerPrefix = prefix.toLowerCase();
      final items = <ShellCompletionItem>[];
      for (final line in const LineSplitter().convert(res.stdout)) {
        if (line.length < 4) continue;
        final status = line.substring(0, 2).trim();
        var filePath = line.substring(3).trim();
        final arrow = filePath.indexOf(' -> ');
        if (arrow >= 0) {
          filePath = filePath.substring(arrow + 4).trim();
        }
        if (filePath.startsWith('"') && filePath.endsWith('"')) {
          filePath = filePath.substring(1, filePath.length - 1);
        }
        if (filePath.isEmpty) continue;
        if (!filePath.toLowerCase().startsWith(lowerPrefix)) continue;
        final isDir = filePath.endsWith('/');
        items.add(
          ShellCompletionItem(
            value: _formatPathForShell(filePath, quoteChar: quoteChar),
            label: filePath,
            kind: isDir
                ? ShellCompletionKind.directory
                : ShellCompletionKind.file,
            detail: status.isEmpty ? 'git' : 'git $status',
            appendSpaceOnComplete: !isDir,
          ),
        );
        if (items.length >= limit) break;
      }
      return items;
    } catch (_) {
      return const <ShellCompletionItem>[];
    }
  }

  List<ShellCompletionItem> _completePackageScripts(
    String? cwd,
    String prefix,
  ) {
    if (cwd == null || cwd.isEmpty) return const <ShellCompletionItem>[];
    final pkgFile = File(p.join(cwd, 'package.json'));
    if (!pkgFile.existsSync()) return const <ShellCompletionItem>[];
    try {
      final decoded = jsonDecode(pkgFile.readAsStringSync());
      if (decoded is! Map<String, Object?>) return const <ShellCompletionItem>[];
      final scripts = decoded['scripts'];
      if (scripts is! Map<String, Object?>) {
        return const <ShellCompletionItem>[];
      }
      final lowerPrefix = prefix.toLowerCase();
      final names = scripts.keys
          .where((k) => k.toLowerCase().startsWith(lowerPrefix))
          .toList()
        ..sort();
      return names
          .map(
            (name) => ShellCompletionItem(
              value: name,
              label: name,
              kind: ShellCompletionKind.script,
              detail: scripts[name]?.toString(),
            ),
          )
          .toList(growable: false);
    } catch (_) {
      return const <ShellCompletionItem>[];
    }
  }

  List<ShellCompletionItem> _completePath({
    required String? cwd,
    required String rawPrefix,
    required String unquotedPrefix,
    required String? quoteChar,
    required int limit,
  }) {
    final home = _isWindows
        ? (_effectiveEnv['USERPROFILE'] ?? _effectiveEnv['HOME'])
        : _effectiveEnv['HOME'];
    final useBackslash =
        _isWindows && unquotedPrefix.contains('\\') && !unquotedPrefix.contains('/');
    final sep = useBackslash ? '\\' : '/';

    String dirDisplayPrefix;
    String searchDirPath;
    String namePrefix;

    final lastSlash = math.max(
      unquotedPrefix.lastIndexOf('/'),
      _isWindows ? unquotedPrefix.lastIndexOf('\\') : -1,
    );

    if (lastSlash >= 0) {
      dirDisplayPrefix = unquotedPrefix.substring(0, lastSlash + 1);
      namePrefix = unquotedPrefix.substring(lastSlash + 1);
      var expandedDir = dirDisplayPrefix;
      if (expandedDir == '~/' ||
          expandedDir == '~\\' ||
          expandedDir.startsWith('~/') ||
          expandedDir.startsWith('~\\')) {
        if (home == null || home.isEmpty) return const <ShellCompletionItem>[];
        expandedDir = '$home${expandedDir.substring(1)}';
      }
      if (p.isAbsolute(expandedDir)) {
        searchDirPath = expandedDir;
      } else {
        final base = (cwd != null && cwd.isNotEmpty)
            ? cwd
            : Directory.current.path;
        searchDirPath = p.join(base, expandedDir);
      }
    } else if (unquotedPrefix == '~' && home != null && home.isNotEmpty) {
      return <ShellCompletionItem>[
        ShellCompletionItem(
          value: '~$sep',
          label: '~$sep',
          kind: ShellCompletionKind.directory,
          detail: 'home',
          appendSpaceOnComplete: false,
        ),
      ];
    } else {
      dirDisplayPrefix = '';
      namePrefix = unquotedPrefix;
      searchDirPath = (cwd != null && cwd.isNotEmpty)
          ? cwd
          : Directory.current.path;
    }

    final dir = Directory(searchDirPath);
    if (!dir.existsSync()) return const <ShellCompletionItem>[];

    final showHidden = namePrefix.startsWith('.');
    final caseInsensitive = _isWindows || Platform.isMacOS;
    final needle = caseInsensitive ? namePrefix.toLowerCase() : namePrefix;

    final dirs = <ShellCompletionItem>[];
    final files = <ShellCompletionItem>[];

    try {
      for (final entity in dir.listSync(followLinks: true)) {
        final name = p.basename(entity.path);
        if (name.isEmpty) continue;
        if (!showHidden && name.startsWith('.')) continue;
        final hay = caseInsensitive ? name.toLowerCase() : name;
        if (!hay.startsWith(needle)) continue;

        final isDir =
            entity is Directory ||
            FileSystemEntity.isDirectorySync(entity.path);
        final display = '$dirDisplayPrefix$name${isDir ? sep : ''}';
        final formatted = _formatPathForShell(display, quoteChar: quoteChar);
        final item = ShellCompletionItem(
          value: formatted,
          label: display,
          kind: isDir
              ? ShellCompletionKind.directory
              : ShellCompletionKind.file,
          detail: isDir ? 'dir' : null,
          appendSpaceOnComplete: !isDir,
        );
        if (isDir) {
          dirs.add(item);
        } else {
          files.add(item);
        }
      }
    } catch (_) {
      return const <ShellCompletionItem>[];
    }

    dirs.sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    files.sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    final merged = <ShellCompletionItem>[...dirs, ...files];
    return merged.length > limit ? merged.sublist(0, limit) : merged;
  }

  String _formatPathForShell(String path, {required String? quoteChar}) {
    if (quoteChar != null) {
      return '$quoteChar$path';
    }
    if (!path.contains(' ') &&
        !path.contains('(') &&
        !path.contains(')') &&
        !path.contains('&')) {
      return path;
    }
    if (_isWindows) {
      return '"$path"';
    }
    return path
        .replaceAll('\\', '\\\\')
        .replaceAll(' ', r'\ ')
        .replaceAll('(', r'\(')
        .replaceAll(')', r'\)')
        .replaceAll('&', r'\&');
  }

  Future<void> _scanPathExecutables() async {
    if (_pathScanned || _disposed) return;
    final pathEnv = _effectiveEnv['PATH'] ?? _effectiveEnv['Path'] ?? '';
    if (pathEnv.isEmpty) {
      _pathScanned = true;
      return;
    }

    final separator = _isWindows ? ';' : ':';
    final pathext = _isWindows
        ? (_effectiveEnv['PATHEXT'] ?? '.COM;.EXE;.BAT;.CMD;.PS1')
              .split(';')
              .map((e) => e.trim().toLowerCase())
              .where((e) => e.isNotEmpty)
              .toSet()
        : const <String>{};

    final found = <String>{};
    final visitedDirs = <String>{};

    for (final rawDir in pathEnv.split(separator)) {
      final dirPath = rawDir.trim();
      if (dirPath.isEmpty || !visitedDirs.add(dirPath)) continue;
      final dir = Directory(dirPath);
      if (!dir.existsSync()) continue;
      try {
        for (final entity in dir.listSync(followLinks: false)) {
          final name = p.basename(entity.path);
          if (name.isEmpty || name.startsWith('.')) continue;
          if (_isWindows) {
            final lower = name.toLowerCase();
            final ext = p.extension(lower);
            if (pathext.contains(ext)) {
              final stem = p.basenameWithoutExtension(name);
              if (stem.isNotEmpty) found.add(stem);
            }
          } else {
            try {
              final stat = entity.statSync();
              if (stat.type == FileSystemEntityType.directory) continue;
              // Executable bit (owner/group/other).
              if ((stat.mode & 0x49) != 0) {
                found.add(name);
              }
            } catch (_) {
              // Skip broken symlinks or unreadable entries.
            }
          }
        }
      } catch (_) {
        // Skip unreadable PATH directories.
      }
    }

    _pathScanned = true;
    if (_disposed) return;
    _index = _index.copyWith(
      pathExecutables: Set<String>.unmodifiable(found),
    );
  }

  String? _resolveZshExecutable() {
    if (zshExecutableOverride != null) return zshExecutableOverride;
    final envShell = _effectiveEnv['SHELL']?.trim();
    if (envShell != null &&
        envShell.isNotEmpty &&
        p.basename(envShell).toLowerCase() == 'zsh' &&
        File(envShell).existsSync()) {
      return envShell;
    }
    if (File('/bin/zsh').existsSync()) return '/bin/zsh';
    if (File('/usr/bin/zsh').existsSync()) return '/usr/bin/zsh';
    return null;
  }

  Future<void> _initZshBridge({required DateTime? zshrcMtime}) async {
    final zsh = _resolveZshExecutable();
    if (zsh == null) {
      _bridgeInitialized = true;
      _hasSyntaxHighlighter = false;
      return;
    }

    _loadedZshrcMtime = zshrcMtime;
    _incomingAliases.clear();
    _incomingFunctions.clear();
    _incomingBuiltins.clear();
    _readingIndex = false;
    _activeHighlightSeq = null;
    _activeHighlightLines.clear();
    final readyCompleter = Completer<void>();
    _bridgeReadyCompleter = readyCompleter;

    try {
      final proc = await _processRunner.start(
        zsh,
        <String>['-ic', _zshHelperScript],
        environment: <String, String>{
          ..._effectiveEnv,
          'TERM': 'xterm-256color',
          'ZSH_AUTOSUGGEST_MANUAL_REBIND': '1',
          'POWERLEVEL9K_INSTANT_PROMPT': 'off',
        },
      );
      if (_disposed) {
        proc.kill();
        return;
      }
      _zshProcess = proc;

      // Drain stderr silently so broken/chatty user rc hooks never block pipe buffers.
      unawaited(proc.stderr.drain<void>().catchError((_) {}));

      _zshStdoutSub = proc.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(
            _onZshStdoutLine,
            onDone: _onZshBridgeClosed,
            onError: (_) => _onZshBridgeClosed(),
          );

      await readyCompleter.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () {
          // Slow/hung rc file: give up cleanly without stalling the UI.
          unawaited(_shutdownBridge());
        },
      );
    } catch (error) {
      debugPrint('ShellAssistantService zsh bridge failed: $error');
      await _shutdownBridge();
    } finally {
      _bridgeInitialized = true;
      if (!readyCompleter.isCompleted) {
        readyCompleter.complete();
      }
      _bridgeReadyCompleter = null;
    }
  }

  void _onZshStdoutLine(String line) {
    if (_disposed) return;

    if (line == '__POLYGLOT_INDEX_BEGIN__') {
      _readingIndex = true;
      return;
    }
    if (line == '__POLYGLOT_INDEX_END__') {
      _readingIndex = false;
      _index = _index.copyWith(
        aliases: Map<String, String>.unmodifiable(_incomingAliases),
        functions: Set<String>.unmodifiable(_incomingFunctions),
        builtins: Set<String>.unmodifiable(_incomingBuiltins),
      );
      notifyListeners();
      return;
    }
    if (_readingIndex) {
      final parts = line.split('\t');
      if (parts.length >= 2) {
        final kind = parts[0];
        final name = parts[1];
        if (name.isNotEmpty) {
          switch (kind) {
            case 'A':
              _incomingAliases[name] = parts.length >= 3 ? parts[2] : '';
            case 'F':
              _incomingFunctions.add(name);
            case 'B':
              _incomingBuiltins.add(name);
          }
        }
      }
      return;
    }

    if (line == '__POLYGLOT_READY__:1') {
      _hasSyntaxHighlighter = true;
      notifyListeners();
      final ready = _bridgeReadyCompleter;
      if (ready != null && !ready.isCompleted) {
        ready.complete();
      }
      return;
    }
    if (line == '__POLYGLOT_READY__:0') {
      _hasSyntaxHighlighter = false;
      notifyListeners();
      final ready = _bridgeReadyCompleter;
      if (ready != null && !ready.isCompleted) {
        ready.complete();
      }
      unawaited(_shutdownBridge());
      return;
    }

    if (line.startsWith('__POLYGLOT_H_BEGIN__ ')) {
      _activeHighlightSeq = int.tryParse(
        line.substring('__POLYGLOT_H_BEGIN__ '.length).trim(),
      );
      _activeHighlightLines.clear();
      return;
    }
    if (line.startsWith('__POLYGLOT_H_END__ ')) {
      final seq = int.tryParse(
        line.substring('__POLYGLOT_H_END__ '.length).trim(),
      );
      final completer = seq != null ? _pendingHighlights.remove(seq) : null;
      if (completer != null && !completer.isCompleted) {
        completer.complete(List<String>.unmodifiable(_activeHighlightLines));
      }
      _activeHighlightSeq = null;
      _activeHighlightLines.clear();
      return;
    }
    if (_activeHighlightSeq != null) {
      _activeHighlightLines.add(line);
    }
  }

  void _onZshBridgeClosed() {
    for (final completer in _pendingHighlights.values) {
      if (!completer.isCompleted) {
        completer.complete(const <String>[]);
      }
    }
    _pendingHighlights.clear();
    _activeHighlightSeq = null;
    _activeHighlightLines.clear();
    _zshProcess = null;
    final ready = _bridgeReadyCompleter;
    if (ready != null && !ready.isCompleted) {
      ready.complete();
    }
  }

  Future<void> _shutdownBridge() async {
    final proc = _zshProcess;
    _zshProcess = null;
    _lastBridgeCwd = null;
    final sub = _zshStdoutSub;
    _zshStdoutSub = null;
    if (proc != null) {
      try {
        proc.stdin.add(utf8.encode('Q\u0000'));
        unawaited(proc.stdin.close().catchError((_) {}));
      } catch (_) {}
      proc.kill();
    }
    await sub?.cancel();
    _onZshBridgeClosed();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_shutdownBridge());
    super.dispose();
  }

  static const String _zshHelperScript = r'''
setopt no_beep no_monitor 2>/dev/null
if (( ! ${+functions[_zsh_highlight]} && ${#_zsh_defer_tasks} )); then
  local _p_task _p_cmd
  for _p_task in "${_zsh_defer_tasks[@]}"; do
    _p_cmd="${_p_task#* }"
    _p_cmd="${_p_cmd#* }"
    if [[ "$_p_cmd" == *highlighting* ]]; then
      eval "$_p_cmd" >/dev/null 2>&1
    fi
  done
  _zsh_defer_tasks=()
fi

print -r -- "__POLYGLOT_INDEX_BEGIN__"
local _p_k
for _p_k in ${(ko)aliases}; do
  print -r -- "A	$_p_k	${aliases[$_p_k]//[$'\r\n']/ }"
done
for _p_k in ${(ko)functions}; do
  [[ "$_p_k" == _* || "$_p_k" == .* || "$_p_k" == -* ]] && continue
  print -r -- "F	$_p_k"
done
for _p_k in ${(ko)builtins}; do
  print -r -- "B	$_p_k"
done
print -r -- "__POLYGLOT_INDEX_END__"

if (( ! ${+functions[_zsh_highlight]} )); then
  print -r -- "__POLYGLOT_READY__:0"
  exit 0
fi

print -r -- "__POLYGLOT_READY__:1"

local _p_msg _p_rest _p_seq _p_hl
while IFS= read -r -d '' _p_msg; do
  case "$_p_msg" in
    Q)
      break
      ;;
    C$'\t'*)
      builtin cd -q -- "${_p_msg#C$'\t'}" 2>/dev/null
      ;;
    H$'\t'*)
      _p_rest="${_p_msg#H$'\t'}"
      _p_seq="${_p_rest%%$'\t'*}"
      BUFFER="${_p_rest#*$'\t'}"
      CURSOR=${#BUFFER}
      region_highlight=()
      _zsh_highlight 2>/dev/null
      print -r -- "__POLYGLOT_H_BEGIN__ $_p_seq"
      for _p_hl in "${region_highlight[@]}"; do
        print -r -- "$_p_hl"
      done
      print -r -- "__POLYGLOT_H_END__ $_p_seq"
      ;;
  esac
done
''';

  static bool _isStandardLowercaseCmd(String name) {
    if (name.isEmpty) return false;
    final first = name.codeUnitAt(0);
    if (first < 0x61 || first > 0x7A) return false; // must start with 'a'..'z'
    return name == name.toLowerCase();
  }

  static bool _looksLikePath(String token) {
    return token.contains('/') ||
        token.contains('\\') ||
        token == '.' ||
        token == '..' ||
        token == '~' ||
        token.startsWith('~');
  }

  static bool _isPackageScriptPosition(
    String commandName,
    String? firstArg,
    int argIndex,
  ) {
    final cmd = commandName.toLowerCase();
    if ((cmd == 'npm' || cmd == 'pnpm' || cmd == 'bun' || cmd == 'yarn') &&
        argIndex == 2 &&
        firstArg?.toLowerCase() == 'run') {
      return true;
    }
    if ((cmd == 'yarn' || cmd == 'pnpm') && argIndex == 1) {
      return true;
    }
    return false;
  }

  static const Set<String> _gitBranchSubcommands = <String>{
    'checkout',
    'switch',
    'merge',
    'rebase',
    'branch',
    'cherry-pick',
    'reset',
    'log',
    'diff',
    'show',
    'push',
    'pull',
  };

  static const Set<String> _gitStatusFileSubcommands = <String>{
    'add',
    'restore',
    'diff',
    'checkout',
    'reset',
  };

  static const Set<String> _posixBuiltins = <String>{
    'alias',
    'bg',
    'cd',
    'command',
    'echo',
    'eval',
    'exec',
    'exit',
    'export',
    'fg',
    'history',
    'jobs',
    'kill',
    'local',
    'printf',
    'pwd',
    'read',
    'set',
    'source',
    'test',
    'time',
    'type',
    'ulimit',
    'umask',
    'unalias',
    'unset',
    'wait',
    'which',
  };

  static const Set<String> _windowsCmdBuiltins = <String>{
    'assoc',
    'call',
    'cd',
    'chdir',
    'cls',
    'color',
    'copy',
    'date',
    'del',
    'dir',
    'echo',
    'endlocal',
    'erase',
    'exit',
    'findstr',
    'for',
    'ftype',
    'if',
    'md',
    'mkdir',
    'mklink',
    'more',
    'move',
    'path',
    'pause',
    'popd',
    'pushd',
    'rd',
    'rem',
    'ren',
    'rename',
    'rmdir',
    'set',
    'setlocal',
    'start',
    'taskkill',
    'tasklist',
    'time',
    'title',
    'type',
    'ver',
    'vol',
    'where',
  };

  static String _longestCommonPrefix(List<String> values) {
    if (values.isEmpty) return '';
    if (values.length == 1) return values.first;
    var prefix = values.first;
    for (var i = 1; i < values.length; i++) {
      final candidate = values[i];
      var len = 0;
      final maxLen = math.min(prefix.length, candidate.length);
      while (len < maxLen &&
          prefix.codeUnitAt(len) == candidate.codeUnitAt(len)) {
        len++;
      }
      prefix = prefix.substring(0, len);
      if (prefix.isEmpty) break;
    }
    return prefix;
  }

  static List<String> _splitCommandSegments(String command) {
    final segments = <String>[];
    final buf = StringBuffer();
    String? quote;
    var escaped = false;

    for (var i = 0; i < command.length; i++) {
      final ch = command[i];
      if (escaped) {
        buf.write(ch);
        escaped = false;
        continue;
      }
      if (quote != "'" && ch == '\\') {
        buf.write(ch);
        escaped = true;
        continue;
      }
      if (quote != null) {
        buf.write(ch);
        if (ch == quote) quote = null;
        continue;
      }
      if (ch == "'" || ch == '"') {
        quote = ch;
        buf.write(ch);
        continue;
      }
      if (ch == ';' || ch == '|' || ch == '\n') {
        segments.add(buf.toString());
        buf.clear();
        if (ch == '|' && i + 1 < command.length && command[i + 1] == '|') {
          i++;
        }
        continue;
      }
      if (ch == '&' && i + 1 < command.length && command[i + 1] == '&') {
        segments.add(buf.toString());
        buf.clear();
        i++;
        continue;
      }
      buf.write(ch);
    }
    if (buf.isNotEmpty) {
      segments.add(buf.toString());
    }
    return segments;
  }

  static List<String> _tokenizeShellSegment(String segment) {
    final tokens = <String>[];
    final buf = StringBuffer();
    String? quote;
    var escaped = false;

    void flush() {
      if (buf.isNotEmpty) {
        tokens.add(buf.toString());
        buf.clear();
      }
    }

    for (var i = 0; i < segment.length; i++) {
      final ch = segment[i];
      if (escaped) {
        buf.write(ch);
        escaped = false;
        continue;
      }
      if (quote != "'" && ch == '\\') {
        escaped = true;
        continue;
      }
      if (quote != null) {
        if (ch == quote) {
          quote = null;
        } else {
          buf.write(ch);
        }
        continue;
      }
      if (ch == "'" || ch == '"') {
        quote = ch;
        continue;
      }
      if (ch == ' ' || ch == '\t') {
        flush();
        continue;
      }
      buf.write(ch);
    }
    flush();
    return tokens;
  }

  _CursorContext _analyzeCursorContext(String input, int cursor) {
    final before = input.substring(0, cursor);

    // Locate the start of the active command segment (after the last unquoted
    // `|`, `||`, `&&`, `;`, or newline).
    var segStart = 0;
    String? quote;
    var escaped = false;
    for (var i = 0; i < before.length; i++) {
      final ch = before[i];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (!_isWindows && quote != "'" && ch == '\\') {
        escaped = true;
        continue;
      }
      if (quote != null) {
        if (ch == quote) quote = null;
        continue;
      }
      if (ch == "'" || ch == '"') {
        quote = ch;
        continue;
      }
      if (ch == ';' || ch == '\n') {
        segStart = i + 1;
      } else if (ch == '|') {
        segStart = (i + 1 < before.length && before[i + 1] == '|') ? i + 2 : i + 1;
        if (i + 1 < before.length && before[i + 1] == '|') i++;
      } else if (ch == '&' && i + 1 < before.length && before[i + 1] == '&') {
        segStart = i + 2;
        i++;
      }
    }

    // Tokenize the active segment up to cursor, tracking each token's start offset.
    final tokens = <({int start, String raw, String unquoted, String? quote})>[];
    var i = segStart;
    while (i < before.length) {
      while (i < before.length && (before[i] == ' ' || before[i] == '\t')) {
        i++;
      }
      if (i >= before.length) break;
      final tokenStart = i;
      final buf = StringBuffer();
      String? tokQuote;
      var tokEscaped = false;
      String? openingQuote;
      while (i < before.length) {
        final ch = before[i];
        if (tokEscaped) {
          buf.write(ch);
          tokEscaped = false;
          i++;
          continue;
        }
        if (!_isWindows && tokQuote != "'" && ch == '\\') {
          tokEscaped = true;
          i++;
          continue;
        }
        if (tokQuote != null) {
          if (ch == tokQuote) {
            tokQuote = null;
          } else {
            buf.write(ch);
          }
          i++;
          continue;
        }
        if (ch == "'" || ch == '"') {
          tokQuote = ch;
          openingQuote ??= ch;
          i++;
          continue;
        }
        if (ch == ' ' || ch == '\t') {
          break;
        }
        buf.write(ch);
        i++;
      }
      tokens.add((
        start: tokenStart,
        raw: before.substring(tokenStart, i),
        unquoted: buf.toString(),
        quote: tokQuote ?? openingQuote,
      ));
    }

    final endsWithSpace =
        before.length > segStart &&
        (before.endsWith(' ') || before.endsWith('\t')) &&
        quote == null &&
        !escaped;

    if (endsWithSpace || tokens.isEmpty) {
      final cmdTokens = tokens
          .map((t) => t.unquoted)
          .where((t) => !_envAssignmentPattern.hasMatch(t))
          .toList(growable: false);
      final isCmd = cmdTokens.isEmpty ||
          (cmdTokens.length == 1 && _commandWrappers.contains(cmdTokens.first));
      final effectiveCmd = cmdTokens.isNotEmpty ? cmdTokens.first : null;
      final effectiveFirstArg = cmdTokens.length >= 2 ? cmdTokens[1] : null;
      return _CursorContext(
        replaceStart: cursor,
        rawPrefix: '',
        unquotedPrefix: '',
        quoteChar: null,
        isCommandPosition: isCmd,
        commandName: effectiveCmd,
        firstArg: effectiveFirstArg,
        argIndex: cmdTokens.length,
      );
    }

    final active = tokens.last;
    final preceding = tokens
        .sublist(0, tokens.length - 1)
        .map((t) => t.unquoted)
        .where((t) => !_envAssignmentPattern.hasMatch(t))
        .toList(growable: false);
    final isCmd = preceding.isEmpty ||
        (preceding.length == 1 && _commandWrappers.contains(preceding.first));
    final effectiveCmd = preceding.isNotEmpty ? preceding.first : null;
    final effectiveFirstArg = preceding.length >= 2 ? preceding[1] : null;
    return _CursorContext(
      replaceStart: active.start,
      rawPrefix: active.raw,
      unquotedPrefix: active.unquoted,
      quoteChar: active.quote,
      isCommandPosition: isCmd,
      commandName: effectiveCmd,
      firstArg: effectiveFirstArg,
      argIndex: preceding.length,
    );
  }
}

final class _CursorContext {
  const _CursorContext({
    required this.replaceStart,
    required this.rawPrefix,
    required this.unquotedPrefix,
    required this.quoteChar,
    required this.isCommandPosition,
    required this.commandName,
    required this.firstArg,
    required this.argIndex,
  });

  final int replaceStart;
  final String rawPrefix;
  final String unquotedPrefix;
  final String? quoteChar;
  final bool isCommandPosition;
  final String? commandName;
  final String? firstArg;
  final int argIndex;
}
