import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Category of an entry stored in [ComposerHistoryService].
enum ComposerHistoryKind {
  /// Standard AI prompt (including `/commands` or workflow prompts).
  prompt,

  /// Inline `!cmd` shell command (output shared with agent).
  shellAgentAware,

  /// Inline `!!cmd` private local-only shell command.
  shellLocalOnly,
}

/// Immutable input history entry recalled via `↑` / `↓` in `ComposerBar`.
@immutable
final class ComposerHistoryEntry {
  const ComposerHistoryEntry({
    required this.text,
    required this.kind,
    this.workflowModeName,
  });

  final String text;
  final ComposerHistoryKind kind;
  final String? workflowModeName;

  bool get isShell =>
      kind == ComposerHistoryKind.shellAgentAware ||
      kind == ComposerHistoryKind.shellLocalOnly;

  Map<String, Object?> toJson() => <String, Object?>{
        'text': text,
        'kind': kind.name,
        if (workflowModeName != null) 'workflowMode': workflowModeName,
      };

  static ComposerHistoryEntry? fromJson(Object? raw) {
    if (raw is! Map<String, Object?>) return null;
    final text = raw['text'];
    final kindRaw = raw['kind'];
    if (text is! String || text.trim().isEmpty) return null;
    final kind = switch (kindRaw) {
      'shellAgentAware' => ComposerHistoryKind.shellAgentAware,
      'shellLocalOnly' => ComposerHistoryKind.shellLocalOnly,
      _ => ComposerHistoryKind.prompt,
    };
    final wf = raw['workflowMode'];
    return ComposerHistoryEntry(
      text: text,
      kind: kind,
      workflowModeName: wf is String && wf.isNotEmpty ? wf : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComposerHistoryEntry &&
          text == other.text &&
          kind == other.kind &&
          workflowModeName == other.workflowModeName;

  @override
  int get hashCode => Object.hash(text, kind, workflowModeName);
}

/// Manages terminal-style `↑` / `↓` input history across the entire Polyglot
/// composer (normal prompts, workflow prompts, and inline `!` / `!!` shell
/// commands), persisted locally across restarts and augmented with recent
/// commands from the user's native shell history file when browsing inside
/// `!` / `!!` shell mode.
final class ComposerHistoryService extends ChangeNotifier {
  ComposerHistoryService({
    this.storageFilePath,
    this.maxEntries = 500,
    bool? loadOsShellHistory,
    Map<String, String>? environmentOverride,
    bool? isWindowsOverride,
    this.osShellHistoryFileOverride,
    List<ComposerHistoryEntry> initialEntries = const <ComposerHistoryEntry>[],
  }) : _loadOsShellHistory =
           loadOsShellHistory ??
           !Platform.environment.containsKey('FLUTTER_TEST'),
       _environment = environmentOverride,
       _isWindows = isWindowsOverride ?? Platform.isWindows {
    _entries.addAll(initialEntries);
  }

  final String? storageFilePath;
  final int maxEntries;
  final bool _loadOsShellHistory;
  final Map<String, String>? _environment;
  final bool _isWindows;
  final String? osShellHistoryFileOverride;

  /// Unified composer history ordered newest-first (`index 0` is most recent).
  final List<ComposerHistoryEntry> _entries = <ComposerHistoryEntry>[];
  List<String>? _cachedOsShellCommands;
  bool _loadedFromDisk = false;
  bool _disposed = false;
  Future<void> _persistQueue = Future<void>.value();

  /// All recorded composer entries (newest first).
  List<ComposerHistoryEntry> get entries =>
      List<ComposerHistoryEntry>.unmodifiable(_entries);

  /// Loads persisted composer history from [storageFilePath] once (best-effort).
  Future<void> load() async {
    if (_loadedFromDisk || _disposed) return;
    _loadedFromDisk = true;
    final path = storageFilePath;
    if (path == null || path.isEmpty) return;
    try {
      final file = File(path);
      if (!file.existsSync()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List<Object?>) return;
      final restored = <ComposerHistoryEntry>[];
      for (final item in decoded) {
        final entry = ComposerHistoryEntry.fromJson(item);
        if (entry != null) {
          restored.add(entry);
        }
      }
      if (restored.isEmpty || _disposed) return;
      // Preserve any commands recorded during startup before disk load finished.
      final existing = List<ComposerHistoryEntry>.from(_entries);
      _entries
        ..clear()
        ..addAll(existing);
      for (final item in restored) {
        if (!_entries.contains(item) && _entries.length < maxEntries) {
          _entries.add(item);
        }
      }
      notifyListeners();
    } catch (error) {
      debugPrint('ComposerHistoryService.load failed: $error');
    }
  }

  /// Records a submitted composer entry at the top of history (deduplicated).
  void record(
    String rawText, {
    ComposerHistoryKind kind = ComposerHistoryKind.prompt,
    String? workflowModeName,
  }) {
    if (_disposed) return;
    final text = rawText.trim();
    if (text.isEmpty) return;

    final entry = ComposerHistoryEntry(
      text: text,
      kind: kind,
      workflowModeName: kind == ComposerHistoryKind.prompt
          ? workflowModeName
          : null,
    );

    _entries.removeWhere((e) => e == entry);
    _entries.insert(0, entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    notifyListeners();
    _schedulePersist();
  }

  /// Waits for any queued disk persistence writes to finish.
  Future<void> flush() => _persistQueue;

  /// Returns history items for `↑` / `↓` navigation.
  ///
  /// When [shellOnly] is `false` (normal composer mode), returns the unified
  /// composer history (prompts + `!`/`!!` commands, newest first).
  ///
  /// When [shellOnly] is `true` (explicitly inside `!`/`!!` shell mode),
  /// returns Polyglot's recorded shell commands first, followed by deduplicated
  /// recent commands from the user's native shell history file (zsh/bash/PSReadLine).
  List<ComposerHistoryEntry> entriesForNavigation({
    required bool shellOnly,
    ComposerHistoryKind defaultShellKind = ComposerHistoryKind.shellAgentAware,
  }) {
    if (!shellOnly) {
      return List<ComposerHistoryEntry>.unmodifiable(_entries);
    }

    final result = <ComposerHistoryEntry>[];
    final seenCommands = <String>{};

    for (final entry in _entries) {
      if (!entry.isShell) continue;
      if (seenCommands.add(entry.text)) {
        result.add(entry);
      }
    }

    if (_loadOsShellHistory) {
      _cachedOsShellCommands ??= _readOsShellHistoryTail();
      for (final cmd in _cachedOsShellCommands!) {
        if (seenCommands.add(cmd)) {
          result.add(ComposerHistoryEntry(text: cmd, kind: defaultShellKind));
          if (result.length >= maxEntries) break;
        }
      }
    }

    return List<ComposerHistoryEntry>.unmodifiable(result);
  }

  void _schedulePersist() {
    final path = storageFilePath;
    if (path == null || path.isEmpty || _disposed) return;
    final payload = jsonEncode(
      _entries.map((e) => e.toJson()).toList(growable: false),
    );
    _persistQueue = _persistQueue.then((_) async {
      try {
        final file = File(path);
        final dir = file.parent;
        if (!dir.existsSync()) {
          await dir.create(recursive: true);
        }
        final tmp = File('$path.tmp');
        await tmp.writeAsString(payload, flush: true);
        await tmp.rename(path);
      } catch (error) {
        debugPrint('ComposerHistoryService._persist failed: $error');
      }
    });
  }

  List<String> _readOsShellHistoryTail() {
    final filePath = _resolveOsShellHistoryFile();
    if (filePath == null) return const <String>[];
    final file = File(filePath);
    if (!file.existsSync()) return const <String>[];

    try {
      // Read at most the trailing 128 KiB to stay fast even with huge history files.
      const maxBytes = 128 * 1024;
      final raf = file.openSync(mode: FileMode.read);
      late final List<int> rawBytes;
      var truncatedHead = false;
      try {
        final len = raf.lengthSync();
        if (len <= 0) return const <String>[];
        if (len > maxBytes) {
          raf.setPositionSync(len - maxBytes);
          truncatedHead = true;
        }
        rawBytes = raf.readSync(len > maxBytes ? maxBytes : len);
      } finally {
        raf.closeSync();
      }

      final isZshHistory = p.basename(filePath).toLowerCase().contains('zsh');
      final decodedBytes = isZshHistory ? unmetafyZshBytes(rawBytes) : rawBytes;
      final content = utf8.decode(decodedBytes, allowMalformed: true);
      final lines = const LineSplitter().convert(content);
      final startIdx = truncatedHead && lines.length > 1 ? 1 : 0;

      final parsed = parseShellHistoryLines(
        lines.sublist(startIdx),
        isZshFormat: isZshHistory,
      );
      // Reverse to newest-first and deduplicate.
      final seen = <String>{};
      final newestFirst = <String>[];
      for (var i = parsed.length - 1; i >= 0; i--) {
        final cmd = parsed[i];
        if (seen.add(cmd)) {
          newestFirst.add(cmd);
          if (newestFirst.length >= maxEntries) break;
        }
      }
      return newestFirst;
    } catch (_) {
      return const <String>[];
    }
  }

  String? _resolveOsShellHistoryFile() {
    if (osShellHistoryFileOverride != null) {
      return osShellHistoryFileOverride;
    }
    final env = _environment ?? Platform.environment;
    if (_isWindows) {
      final appData = env['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        final psHistory = p.join(
          appData,
          'Microsoft',
          'Windows',
          'PowerShell',
          'PSReadLine',
          'ConsoleHost_history.txt',
        );
        if (File(psHistory).existsSync()) return psHistory;
      }
      return null;
    }

    final histFile = env['HISTFILE']?.trim();
    if (histFile != null && histFile.isNotEmpty && File(histFile).existsSync()) {
      return histFile;
    }
    final home = env['HOME'];
    if (home == null || home.isEmpty) return null;

    final envShell = env['SHELL']?.trim() ?? '';
    final preferred = p.basename(envShell).toLowerCase() == 'bash'
        ? <String>['.bash_history', '.zsh_history']
        : <String>['.zsh_history', '.bash_history'];
    for (final name in preferred) {
      final candidate = p.join(home, name);
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  /// Decodes zsh's Meta-escaped bytes (`0x83` followed by `byte ^ 0x20`) used
  /// in `~/.zsh_history` for non-ASCII UTF-8 characters.
  static List<int> unmetafyZshBytes(List<int> input) {
    final out = <int>[];
    for (var i = 0; i < input.length; i++) {
      final b = input[i];
      if (b == 0x83 && i + 1 < input.length) {
        out.add(input[++i] ^ 0x20);
      } else {
        out.add(b);
      }
    }
    return out;
  }

  /// Parses raw lines from `~/.zsh_history` (including `: <ts>:<dur>;<cmd>`
  /// extended history and trailing-backslash multiline continuations) or plain
  /// bash/PSReadLine history files.
  static List<String> parseShellHistoryLines(
    List<String> lines, {
    required bool isZshFormat,
  }) {
    final out = <String>[];
    final current = StringBuffer();
    var continuing = false;

    for (final rawLine in lines) {
      var line = rawLine;
      if (!continuing) {
        if (isZshFormat) {
          final extMatch = _zshExtendedHistoryPrefix.firstMatch(line);
          if (extMatch != null) {
            line = line.substring(extMatch.end);
          }
        }
      }

      if (isZshFormat && line.endsWith(r'\')) {
        if (continuing) current.write('\n');
        current.write(line.substring(0, line.length - 1));
        continuing = true;
        continue;
      }

      if (continuing) {
        current.write('\n');
        current.write(line);
        final full = current.toString().trim();
        current.clear();
        continuing = false;
        if (full.isNotEmpty) out.add(full);
      } else {
        final trimmed = line.trim();
        if (trimmed.isNotEmpty) out.add(trimmed);
      }
    }

    if (continuing) {
      final full = current.toString().trim();
      if (full.isNotEmpty) out.add(full);
    }
    return out;
  }

  static final RegExp _zshExtendedHistoryPrefix = RegExp(r'^:\s*\d+:\d+;');

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
