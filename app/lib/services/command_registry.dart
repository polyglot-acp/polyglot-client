import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Platform-aware keyboard shortcut descriptor (UI-framework-free).
@immutable
final class ShortcutDescriptor {
  const ShortcutDescriptor({
    required this.keyId,
    required this.macLabel,
    required this.windowsLabel,
    this.primaryModifier = true,
    this.control = false,
    this.meta = false,
    this.shift = false,
    this.alt = false,
  });

  /// Constructs a [ShortcutDescriptor] from normalized chord flags and
  /// automatically formats macOS (`⌘⇧K`, `⌥Space`) and Windows (`Ctrl+Shift+K`,
  /// `Alt+Space`) labels.
  factory ShortcutDescriptor.fromChord({
    required String keyId,
    bool primaryModifier = false,
    bool control = false,
    bool meta = false,
    bool shift = false,
    bool alt = false,
  }) {
    final normalizedKey = normalizeKeyId(keyId);
    return ShortcutDescriptor(
      keyId: normalizedKey,
      macLabel: formatLabel(
        keyId: normalizedKey,
        primaryModifier: primaryModifier,
        control: control,
        meta: meta,
        shift: shift,
        alt: alt,
        isMac: true,
      ),
      windowsLabel: formatLabel(
        keyId: normalizedKey,
        primaryModifier: primaryModifier,
        control: control,
        meta: meta,
        shift: shift,
        alt: alt,
        isMac: false,
      ),
      primaryModifier: primaryModifier,
      control: control,
      meta: meta,
      shift: shift,
      alt: alt,
    );
  }

  /// Restores a [ShortcutDescriptor] from JSON persisted in `settings.json`.
  static ShortcutDescriptor? fromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final rawKey = raw['keyId'];
    if (rawKey is! String || rawKey.trim().isEmpty) return null;
    final primary = raw['primaryModifier'] is bool
        ? raw['primaryModifier']! as bool
        : false;
    final ctrl = raw['control'] is bool ? raw['control']! as bool : false;
    final metaFlag = raw['meta'] is bool ? raw['meta']! as bool : false;
    final shiftFlag = raw['shift'] is bool ? raw['shift']! as bool : false;
    final altFlag = raw['alt'] is bool ? raw['alt']! as bool : false;
    return ShortcutDescriptor.fromChord(
      keyId: rawKey,
      primaryModifier: primary,
      control: ctrl,
      meta: metaFlag,
      shift: shiftFlag,
      alt: altFlag,
    );
  }

  /// Normalized logical key identifier (e.g., `'k'`, `'n'`, `'.'`, `','`,
  /// `'space'`, `'enter'`, `'escape'`, `'f1'`).
  final String keyId;
  final String macLabel;
  final String windowsLabel;

  /// Cross-platform primary command modifier (`⌘` on macOS, `Ctrl` on Windows/Linux).
  final bool primaryModifier;

  /// Explicit Control modifier (distinct from `⌘` on macOS).
  final bool control;

  /// Explicit Meta / Super / Command modifier.
  final bool meta;
  final bool shift;
  final bool alt;

  /// Whether Control is effectively required on the given platform.
  bool effectiveControl({required bool isMac}) =>
      control || (!isMac && primaryModifier);

  /// Whether Meta / Command is effectively required on the given platform.
  bool effectiveMeta({required bool isMac}) =>
      meta || (isMac && primaryModifier);

  /// Whether at least one modifier key is active in this chord.
  bool get hasAnyModifier => primaryModifier || control || meta || shift || alt;

  /// Formatted shortcut badge for the current OS.
  String get platformLabel => Platform.isMacOS ? macLabel : windowsLabel;

  /// Canonical signature used for exact conflict detection on the target OS.
  String chordSignature({bool? isMac}) {
    final mac = isMac ?? Platform.isMacOS;
    final parts = <String>[
      if (effectiveControl(isMac: mac)) 'ctrl',
      if (effectiveMeta(isMac: mac)) 'meta',
      if (alt) 'alt',
      if (shift) 'shift',
      normalizeKeyId(keyId),
    ];
    return parts.join('+');
  }

  /// Formats this chord into a `nativeapi` `ShortcutManager` accelerator string
  /// (e.g., `Alt+Space`, `Ctrl+Shift+Space`, `Cmd+Shift+P`).
  String toNativeAccelerator({bool? isMac}) {
    final mac = isMac ?? Platform.isMacOS;
    final parts = <String>[
      if (effectiveControl(isMac: mac)) 'Ctrl',
      if (effectiveMeta(isMac: mac)) (mac ? 'Cmd' : 'Super'),
      if (alt) (mac ? 'Option' : 'Alt'),
      if (shift) 'Shift',
      _nativeAcceleratorKeyToken(normalizeKeyId(keyId)),
    ];
    return parts.join('+');
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'keyId': normalizeKeyId(keyId),
    'primaryModifier': primaryModifier,
    'control': control,
    'meta': meta,
    'shift': shift,
    'alt': alt,
  };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ShortcutDescriptor) return false;
    return normalizeKeyId(keyId) == normalizeKeyId(other.keyId) &&
        primaryModifier == other.primaryModifier &&
        control == other.control &&
        meta == other.meta &&
        shift == other.shift &&
        alt == other.alt;
  }

  @override
  int get hashCode => Object.hash(
    normalizeKeyId(keyId),
    primaryModifier,
    control,
    meta,
    shift,
    alt,
  );

  @override
  String toString() => 'ShortcutDescriptor($windowsLabel / $macLabel)';

  /// Normalizes raw key names into canonical lowercase identifiers.
  static String normalizeKeyId(String raw) {
    final cleaned = raw.trim().toLowerCase();
    return switch (cleaned) {
      ' ' || 'spacebar' => 'space',
      'return' => 'enter',
      'esc' => 'escape',
      'comma' => ',',
      'period' => '.',
      'slash' => '/',
      'backslash' => r'\',
      'semicolon' => ';',
      'quote' => "'",
      'minus' => '-',
      'equal' => '=',
      'leftbracket' || 'bracketleft' => '[',
      'rightbracket' || 'bracketright' => ']',
      'backquote' || 'grave' => '`',
      _ => cleaned,
    };
  }

  static String formatLabel({
    required String keyId,
    required bool primaryModifier,
    required bool control,
    required bool meta,
    required bool shift,
    required bool alt,
    required bool isMac,
  }) {
    final normalized = normalizeKeyId(keyId);
    final effCtrl = control || (!isMac && primaryModifier);
    final effMeta = meta || (isMac && primaryModifier);
    if (isMac) {
      final buf = StringBuffer();
      if (effCtrl) buf.write('⌃');
      if (alt) buf.write('⌥');
      if (shift) buf.write('⇧');
      if (effMeta) buf.write('⌘');
      buf.write(_displayKeyToken(normalized, isMac: true));
      return buf.toString();
    }
    final parts = <String>[
      if (effCtrl) 'Ctrl',
      if (alt) 'Alt',
      if (shift) 'Shift',
      if (effMeta) 'Win',
      _displayKeyToken(normalized, isMac: false),
    ];
    return parts.join('+');
  }

  static String _displayKeyToken(String keyId, {required bool isMac}) =>
      switch (keyId) {
        'space' => 'Space',
        'enter' => isMac ? '↵' : 'Enter',
        'escape' => 'Esc',
        'tab' => isMac ? '⇥' : 'Tab',
        'backspace' => isMac ? '⌫' : 'Backspace',
        'delete' => isMac ? '⌦' : 'Del',
        'up' => '↑',
        'down' => '↓',
        'left' => '←',
        'right' => '→',
        'home' => 'Home',
        'end' => 'End',
        'pageup' => 'PgUp',
        'pagedown' => 'PgDn',
        final k when k.length == 1 => k.toUpperCase(),
        final k when RegExp(r'^f([1-9]|1[0-9]|2[0-4])$').hasMatch(k) =>
          k.toUpperCase(),
        final k => k[0].toUpperCase() + k.substring(1),
      };

  static String _nativeAcceleratorKeyToken(String keyId) => switch (keyId) {
    'space' => 'Space',
    'enter' => 'Enter',
    'escape' => 'Escape',
    'tab' => 'Tab',
    'backspace' => 'Backspace',
    'delete' => 'Delete',
    'up' => 'Up',
    'down' => 'Down',
    'left' => 'Left',
    'right' => 'Right',
    'home' => 'Home',
    'end' => 'End',
    'pageup' => 'PageUp',
    'pagedown' => 'PageDown',
    ',' => 'Comma',
    '.' => 'Period',
    '/' => 'Slash',
    r'\' => 'Backslash',
    ';' => 'Semicolon',
    "'" => 'Quote',
    '-' => 'Minus',
    '=' => 'Equal',
    '[' => 'LeftBracket',
    ']' => 'RightBracket',
    '`' => 'Backquote',
    final k when k.length == 1 => k.toUpperCase(),
    final k when RegExp(r'^f([1-9]|1[0-9]|2[0-4])$').hasMatch(k) =>
      k.toUpperCase(),
    final k => k,
  };
}

/// Action registered once and shared across command palette, shortcuts, and menus.
final class AppCommand {
  const AppCommand({
    required this.id,
    required this.title,
    required this.category,
    required this.execute,
    this.subtitle,
    this.shortcut,
    this.isEnabled,
    this.opensModal = false,
    this.rebindable = true,
    this.searchAliases,
  });

  final String id;
  final String title;
  final String category;
  final String? subtitle;

  /// Built-in default shortcut for this command (may be overridden in
  /// [CommandRegistry] via persisted user settings).
  final ShortcutDescriptor? shortcut;
  final bool Function()? isEnabled;
  final FutureOr<void> Function() execute;

  /// Whether executing this command opens a modal dialog or native picker
  /// that should retain focus instead of returning focus to the composer.
  final bool opensModal;

  /// Whether this command's shortcut can be customized in `Settings → Shortcuts`.
  final bool rebindable;

  /// Optional bilingual/keyword aliases matched by [CommandRegistry.search].
  final String? searchAliases;

  bool get enabled => isEnabled == null || isEnabled!();
}

/// Central command registry backing ⌘K / Ctrl+K, customizable keyboard shortcuts,
/// conflict detection, and menus.
final class CommandRegistry extends ChangeNotifier {
  final Map<String, AppCommand> _commands = <String, AppCommand>{};
  final Map<String, ShortcutDescriptor?> _customShortcuts =
      <String, ShortcutDescriptor?>{};

  /// All registered commands in registration order.
  List<AppCommand> get commands =>
      List<AppCommand>.unmodifiable(_commands.values);

  /// Registered commands eligible for user keybinding customization.
  List<AppCommand> get rebindableCommands => List<AppCommand>.unmodifiable(
    _commands.values.where((command) => command.rebindable),
  );

  /// Active map of user shortcut overrides (`commandId -> ShortcutDescriptor?`).
  Map<String, ShortcutDescriptor?> get customShortcuts =>
      Map<String, ShortcutDescriptor?>.unmodifiable(_customShortcuts);

  /// Replaces the active custom shortcut override map (typically synced from
  /// [SettingsService]) and notifies listeners only when changed.
  void setCustomShortcuts(Map<String, ShortcutDescriptor?> overrides) {
    if (_mapsEqual(_customShortcuts, overrides)) return;
    _customShortcuts
      ..clear()
      ..addAll(overrides);
    notifyListeners();
  }

  /// Returns the effective shortcut for [commandId], preferring any persisted
  /// override (including an explicit `null` unbind) over the built-in default.
  ShortcutDescriptor? effectiveShortcut(String commandId) {
    if (_customShortcuts.containsKey(commandId)) {
      return _customShortcuts[commandId];
    }
    return _commands[commandId]?.shortcut;
  }

  /// Convenience overload returning the effective shortcut for [command].
  ShortcutDescriptor? effectiveShortcutFor(AppCommand command) {
    if (_customShortcuts.containsKey(command.id)) {
      return _customShortcuts[command.id];
    }
    return command.shortcut;
  }

  /// Whether [commandId] currently differs from its built-in default shortcut.
  bool isCustomized(String commandId) {
    if (!_customShortcuts.containsKey(commandId)) return false;
    return _customShortcuts[commandId] != _commands[commandId]?.shortcut;
  }

  /// Returns the first registered rebindable command whose effective shortcut
  /// collides with [candidate], or `null` if [candidate] is conflict-free.
  AppCommand? findConflict(
    ShortcutDescriptor candidate, {
    String? excludingCommandId,
    bool? isMac,
  }) {
    final targetSig = candidate.chordSignature(isMac: isMac);
    for (final command in _commands.values) {
      if (!command.rebindable) continue;
      if (command.id == excludingCommandId) continue;
      final current = effectiveShortcutFor(command);
      if (current != null && current.chordSignature(isMac: isMac) == targetSig) {
        return command;
      }
    }
    return null;
  }

  /// Registers or replaces a single command by [AppCommand.id].
  void register(AppCommand command) {
    _commands[command.id] = command;
    notifyListeners();
  }

  /// Registers a batch of commands with a single notification.
  void registerAll(Iterable<AppCommand> commands) {
    for (final command in commands) {
      _commands[command.id] = command;
    }
    notifyListeners();
  }

  /// Removes a command by [id].
  void unregister(String id) {
    if (_commands.remove(id) != null) {
      notifyListeners();
    }
  }

  /// Looks up a command by [id].
  AppCommand? byId(String id) => _commands[id];

  /// Executes the command with [id] if registered and enabled.
  Future<bool> executeById(String id) async {
    final command = _commands[id];
    if (command == null || !command.enabled) return false;
    await command.execute();
    return true;
  }

  /// Filters registered commands by whitespace-separated case-insensitive tokens.
  List<AppCommand> search(String query, {bool includeDisabled = false}) {
    final tokens = query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);

    final matches = _commands.values
        .where((command) {
          if (!includeDisabled && !command.enabled) return false;
          if (tokens.isEmpty) return true;
          final effective = effectiveShortcutFor(command);
          final haystack =
              '${command.category} ${command.title} ${command.subtitle ?? ''} '
                      '${command.searchAliases ?? ''} '
                      '${effective?.platformLabel ?? ''}'
                  .toLowerCase();
          return tokens.every(haystack.contains);
        })
        .toList(growable: false);

    return List<AppCommand>.unmodifiable(matches);
  }

  static bool _mapsEqual(
    Map<String, ShortcutDescriptor?> a,
    Map<String, ShortcutDescriptor?> b,
  ) {
    if (a.length != b.length) return false;
    for (final MapEntry(:key, :value) in a.entries) {
      if (!b.containsKey(key) || b[key] != value) return false;
    }
    return true;
  }
}

/// Default keyboard shortcuts matching docs/UI_SPEC.md.
abstract final class DefaultShortcuts {
  static const ShortcutDescriptor commandPalette = ShortcutDescriptor(
    keyId: 'k',
    macLabel: '⌘K',
    windowsLabel: 'Ctrl+K',
  );
  static const ShortcutDescriptor newSession = ShortcutDescriptor(
    keyId: 'n',
    macLabel: '⌘N',
    windowsLabel: 'Ctrl+N',
  );
  static const ShortcutDescriptor toggleSidebar = ShortcutDescriptor(
    keyId: 'b',
    macLabel: '⌘B',
    windowsLabel: 'Ctrl+B',
  );
  static const ShortcutDescriptor toggleContextPanel = ShortcutDescriptor(
    keyId: 'j',
    macLabel: '⌘J',
    windowsLabel: 'Ctrl+J',
  );
  static const ShortcutDescriptor openReview = ShortcutDescriptor(
    keyId: '1',
    macLabel: '⌘1',
    windowsLabel: 'Ctrl+1',
  );
  static const ShortcutDescriptor openPlan = ShortcutDescriptor(
    keyId: '2',
    macLabel: '⌘2',
    windowsLabel: 'Ctrl+2',
  );
  static const ShortcutDescriptor openChanges = ShortcutDescriptor(
    keyId: '3',
    macLabel: '⌘3',
    windowsLabel: 'Ctrl+3',
  );
  static const ShortcutDescriptor openUsage = ShortcutDescriptor(
    keyId: '4',
    macLabel: '⌘4',
    windowsLabel: 'Ctrl+4',
  );
  static const ShortcutDescriptor openTurnGraph = ShortcutDescriptor(
    keyId: 'g',
    macLabel: '⇧⌘G',
    windowsLabel: 'Ctrl+Shift+G',
    shift: true,
  );
  static const ShortcutDescriptor openLog = ShortcutDescriptor(
    keyId: 'l',
    macLabel: '⇧⌘L',
    windowsLabel: 'Ctrl+Shift+L',
    shift: true,
  );
  static const ShortcutDescriptor stopAgent = ShortcutDescriptor(
    keyId: '.',
    macLabel: '⌘.',
    windowsLabel: 'Ctrl+.',
  );
  static const ShortcutDescriptor focusComposer = ShortcutDescriptor(
    keyId: 'l',
    macLabel: '⌘L',
    windowsLabel: 'Ctrl+L',
  );
  static const ShortcutDescriptor findInThread = ShortcutDescriptor(
    keyId: 'f',
    macLabel: '⌘F',
    windowsLabel: 'Ctrl+F',
  );
  static const ShortcutDescriptor openSettings = ShortcutDescriptor(
    keyId: ',',
    macLabel: '⌘,',
    windowsLabel: 'Ctrl+,',
  );
  static const ShortcutDescriptor approvePermission = ShortcutDescriptor(
    keyId: 'enter',
    macLabel: '↵',
    windowsLabel: 'Enter',
    primaryModifier: false,
  );
  static const ShortcutDescriptor approvePermissionAlways = ShortcutDescriptor(
    keyId: 'enter',
    macLabel: '⌘↵',
    windowsLabel: 'Ctrl+Enter',
  );
  static const ShortcutDescriptor rejectPermission = ShortcutDescriptor(
    keyId: 'escape',
    macLabel: 'Esc',
    windowsLabel: 'Esc',
    primaryModifier: false,
  );

  /// Default M4-G Quick-Prompt global OS hotkey (`Alt+Space` / `⌥Space`).
  static const ShortcutDescriptor quickPrompt = ShortcutDescriptor(
    keyId: 'space',
    macLabel: '⌥Space',
    windowsLabel: 'Alt+Space',
    primaryModifier: false,
    alt: true,
  );

  /// Expand Quick-Prompt floating window back into the full main window.
  static const ShortcutDescriptor expandQuickPrompt = ShortcutDescriptor(
    keyId: 'enter',
    macLabel: '⌘↵',
    windowsLabel: 'Ctrl+Enter',
  );
}
