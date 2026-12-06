import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Platform-aware keyboard shortcut descriptor (UI-framework-free).
final class ShortcutDescriptor {
  const ShortcutDescriptor({
    required this.keyId,
    required this.macLabel,
    required this.windowsLabel,
    this.primaryModifier = true,
    this.shift = false,
    this.alt = false,
  });

  /// Logical key identifier (e.g., `'k'`, `'n'`, `'b'`, `'j'`, `'.'`, `'l'`).
  final String keyId;
  final String macLabel;
  final String windowsLabel;
  final bool primaryModifier;
  final bool shift;
  final bool alt;

  /// Formatted shortcut badge for the current OS.
  String get platformLabel => Platform.isMacOS ? macLabel : windowsLabel;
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
  });

  final String id;
  final String title;
  final String category;
  final String? subtitle;
  final ShortcutDescriptor? shortcut;
  final bool Function()? isEnabled;
  final FutureOr<void> Function() execute;

  /// Whether executing this command opens a modal dialog or native picker
  /// that should retain focus instead of returning focus to the composer.
  final bool opensModal;

  bool get enabled => isEnabled == null || isEnabled!();
}

/// Central command registry backing ⌘K / Ctrl+K, keyboard shortcuts, and menus.
final class CommandRegistry extends ChangeNotifier {
  final Map<String, AppCommand> _commands = <String, AppCommand>{};

  /// All registered commands in registration order.
  List<AppCommand> get commands =>
      List<AppCommand>.unmodifiable(_commands.values);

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
          final haystack =
              '${command.category} ${command.title} ${command.subtitle ?? ''}'
                  .toLowerCase();
          return tokens.every(haystack.contains);
        })
        .toList(growable: false);

    return List<AppCommand>.unmodifiable(matches);
  }
}

/// Default M1 keyboard shortcuts matching docs/UI_SPEC.md.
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
}
