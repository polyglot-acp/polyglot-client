import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/command_registry.dart';
import 'package:polyglot/ui/shell/context_panel.dart';
import 'package:polyglot/ui/shell/shell_command_registry.dart';
import 'package:polyglot/ui/shell/shell_layout_coordinator.dart';
import 'package:polyglot/ui/shell/shell_session_actions.dart';
import 'package:polyglot/ui/shell/sidebar_panel.dart';

void main() {
  group('buildShellShortcuts', () {
    test('preserves Ctrl+\\ / Cmd+\\ sidebar alias unless claimed by another binding', () {
      final registry = CommandRegistry();
      var sidebarToggled = 0;
      var paletteToggled = 0;

      registry.registerAll([
        AppCommand(
          id: 'palette.toggle',
          title: 'Toggle Palette',
          category: 'App',
          shortcut: DefaultShortcuts.commandPalette,
          execute: () => paletteToggled++,
        ),
      ]);

      final shortcuts = buildShellShortcuts(
        registry,
        onToggleSidebar: () => sidebarToggled++,
      );

      final backslashEntry = shortcuts.entries.where(
        (e) =>
            e.key is SingleActivator &&
            (e.key as SingleActivator).trigger == LogicalKeyboardKey.backslash,
      );
      expect(backslashEntry, hasLength(1));
      backslashEntry.single.value();
      expect(sidebarToggled, 1);

      final paletteEntry = shortcuts.entries.where(
        (e) =>
            e.key is SingleActivator &&
            (e.key as SingleActivator).trigger == LogicalKeyboardKey.keyK,
      );
      expect(paletteEntry, hasLength(1));
      paletteEntry.single.value();
      expect(paletteToggled, 1);
    });

    test('skips disabled commands and non-rebindable commands', () {
      final registry = CommandRegistry();
      var disabledRuns = 0;
      var nonRebindableRuns = 0;

      registry.registerAll([
        AppCommand(
          id: 'session.disabled',
          title: 'Disabled',
          category: 'Session',
          shortcut: ShortcutDescriptor.fromChord(
            keyId: 'j',
            primaryModifier: true,
          ),
          isEnabled: () => false,
          execute: () => disabledRuns++,
        ),
        AppCommand(
          id: 'agent.approve',
          title: 'Approve',
          category: 'Agent',
          shortcut: ShortcutDescriptor.fromChord(
            keyId: 'y',
            primaryModifier: true,
          ),
          rebindable: false,
          execute: () => nonRebindableRuns++,
        ),
      ]);

      final shortcuts = buildShellShortcuts(registry, onToggleSidebar: () {});

      final jEntry = shortcuts.entries.where(
        (e) =>
            e.key is SingleActivator &&
            (e.key as SingleActivator).trigger == LogicalKeyboardKey.keyJ,
      );
      expect(jEntry, hasLength(1));
      jEntry.single.value();
      expect(disabledRuns, 0);

      final yEntry = shortcuts.entries.where(
        (e) =>
            e.key is SingleActivator &&
            (e.key as SingleActivator).trigger == LogicalKeyboardKey.keyY,
      );
      expect(yEntry, isEmpty);
      expect(nonRebindableRuns, 0);
    });
  });

  group('normalizeShellImageSource', () {
    test('extracts embedded data:image URIs and preserves URLs/paths', () {
      expect(
        normalizeShellImageSource('  https://example.com/img.png  '),
        'https://example.com/img.png',
      );
      expect(
        normalizeShellImageSource('prefix\\data:image/png;base64,AAAA'),
        'data:image/png;base64,AAAA',
      );
      expect(
        normalizeShellImageSource('assets/diagram.svg'),
        'assets/diagram.svg',
      );
    });
  });

  group('ShellLayoutCoordinator', () {
    test('docks both panels on wide screens and enforces mutual exclusivity when narrow', () {
      final layout = ShellLayoutCoordinator();
      addTearDown(layout.dispose);

      layout.recordShellWidth(1400);
      layout.toggleSidebar();
      layout.toggleContextPanel();

      final wide = layout.computeMetrics(1400, const AppSettings());
      expect(wide.floatPanels, isFalse);
      expect(wide.effectiveSidebarOpen, isTrue);
      expect(wide.effectiveContextOpen, isTrue);

      // Shrinking below dockBothPanelsMinWidth floats and keeps only lastOpenedPanel.
      final medium = layout.computeMetrics(1000, const AppSettings());
      expect(medium.floatPanels, isTrue);
      expect(medium.effectiveSidebarOpen, isFalse);
      expect(medium.effectiveContextOpen, isTrue);

      // Toggling sidebar on narrow viewport closes context panel.
      layout.recordShellWidth(1000);
      layout.toggleSidebar();
      expect(layout.sidebarOpen, isTrue);
      expect(layout.contextPanelOpen, isFalse);
    });

    test('clamps drag resize widths and guards log tab behind developer diagnostics', () {
      final layout = ShellLayoutCoordinator();
      addTearDown(layout.dispose);

      layout.startSidebarDrag(280);
      layout.updateSidebarDrag(
        500,
        fallbackWidth: 280,
        maxWidth: SidebarPanel.maxWidth,
      );
      expect(layout.draggingSidebarWidth, SidebarPanel.maxWidth);
      expect(layout.endSidebarDrag(), SidebarPanel.maxWidth);
      expect(layout.draggingSidebarWidth, isNull);

      layout.openContextTab(
        ContextPanelTab.log,
        developerDiagnosticsEnabled: false,
      );
      expect(layout.contextPanelOpen, isFalse);

      layout.openContextTab(
        ContextPanelTab.log,
        developerDiagnosticsEnabled: true,
      );
      expect(layout.contextPanelOpen, isTrue);
      expect(layout.contextPanelTab, ContextPanelTab.log);
    });
  });

  group('ShellComposerFocusPool', () {
    test(
      'reuses session nodes and disposes removed detached session nodes',
      () {
        final pool = ShellComposerFocusPool();
        addTearDown(pool.dispose);

        expect(pool.activeFocusNode(null), same(pool.emptyFocusNode));
        final s1 = pool.focusNodeForSession('s1');
        final s2 = pool.focusNodeForSession('s2');
        expect(pool.activeFocusNode('s1'), same(s1));
        expect(pool.activeSessionNodeCount, 2);

        pool.syncActiveSessions({'s2'});
        expect(pool.activeSessionNodeCount, 1);
        expect(pool.retiredNodeCount, 0);
        expect(pool.activeFocusNode('s2'), same(s2));
      },
    );
  });
}
