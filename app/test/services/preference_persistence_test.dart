import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/command_registry.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/empty/empty_state_view.dart';
import 'package:polyglot/ui/features/settings/settings_dialog.dart';
import 'package:polyglot/ui/shell/app_shell.dart';

final class _NoopProcessRunner implements ProcessRunner {
  const _NoopProcessRunner();

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => null;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

void main() {
  group('Per-agent preference persistence (AppSettings & SettingsService)', () {
    test(
      'persists per-agent model, thinking level, and approval mode across restarts and supports clearing',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_pref_test_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsPath = p.join(tmp.path, 'settings.json');

        final service = SettingsService(store: JsonStore(filePath: settingsPath));
        await service.setDefaultAgentId('codex');
        await service.setPreferredModelId('gpt-6.2-astra', agentId: 'codex');
        await service.setPreferredThoughtLevel('xhigh', agentId: 'codex');
        await service.setPreferredModeId('full-access', agentId: 'codex');

        await service.setPreferredModelId('gemini-4-neon', agentId: 'agy');
        await service.setPreferredThoughtLevel('high', agentId: 'agy');
        await service.setPreferredModeId(
          SessionSnapshot.bypassPermissionsModeId,
          agentId: 'agy',
        );

        // Reload in a brand-new SettingsService (simulating cold restart)
        final reloaded = SettingsService(
          store: JsonStore(filePath: settingsPath),
        );
        await reloaded.load();
        final s = reloaded.settings;

        expect(s.defaultAgentId, 'codex');
        expect(s.preferredModelForAgent('codex'), 'gpt-6.2-astra');
        expect(s.preferredThoughtLevelForAgent('codex'), 'xhigh');
        expect(s.preferredModeForAgent('codex'), 'full-access');

        expect(s.preferredModelForAgent('agy'), 'gemini-4-neon');
        expect(s.preferredThoughtLevelForAgent('agy'), 'high');
        expect(
          s.preferredModeForAgent('agy'),
          SessionSnapshot.bypassPermissionsModeId,
        );

        // Agent without explicit override inherits latest global fallback
        expect(s.preferredThoughtLevelForAgent('grok'), 'high');
        expect(
          s.preferredModeForAgent('grok'),
          SessionSnapshot.bypassPermissionsModeId,
        );

        // Clearing back to Agent default (null) removes per-agent + global for default agent
        await reloaded.setPreferredModeId(null, agentId: 'codex');
        await reloaded.setPreferredThoughtLevel(null, agentId: 'codex');
        expect(
          reloaded.settings.preferredModeByAgent.containsKey('codex'),
          isFalse,
        );
        expect(reloaded.settings.preferredModeId, isNull);
        expect(reloaded.settings.preferredThoughtLevelForAgent('codex'), isNull);

        service.dispose();
        reloaded.dispose();
      },
    );

    test('remains backwards-compatible with legacy flat settings.json', () {
      final legacy = AppSettings.fromJson(<String, Object?>{
        'defaultAgentId': 'agy',
        'preferredModelId': 'gemini-4-neon',
        'preferredThoughtLevel': 'xhigh',
        'preferredModeId': 'accept-edits',
      });
      expect(legacy.preferredModelForAgent('agy'), 'gemini-4-neon');
      expect(legacy.preferredThoughtLevelForAgent('agy'), 'xhigh');
      expect(legacy.preferredModeForAgent('agy'), 'accept-edits');
    });
  });

  group('Smart cross-agent / cross-model resolution', () {
    test(
      'clamps thinking level to nearest supported effort instead of resetting',
      () {
        const cappedModel = ConfigOption(
          id: 'thought_level',
          name: 'Thinking Level',
          category: 'thought_level',
          type: 'select',
          currentValue: 'medium',
          options: [
            ConfigOptionChoice(value: 'low', name: 'Low'),
            ConfigOptionChoice(value: 'medium', name: 'Medium'),
            ConfigOptionChoice(value: 'high', name: 'High'),
          ],
        );
        expect(
          AgentAdapter.resolvePreferredThoughtLevel(cappedModel, 'xhigh'),
          'high',
        );
        expect(
          AgentAdapter.resolvePreferredThoughtLevel(cappedModel, 'extra_high'),
          'high',
        );
        expect(
          AgentAdapter.resolvePreferredThoughtLevel(cappedModel, 'minimal'),
          'low',
        );
        expect(
          AgentAdapter.resolvePreferredThoughtLevel(cappedModel, 'low'),
          'low',
        );
      },
    );

    test(
      'preserves bypass-permissions universally and maps modes semantically across providers',
      () {
        const agyModes = ConfigOption(
          id: 'mode',
          name: 'Mode',
          category: 'mode',
          type: 'select',
          currentValue: 'default',
          options: [
            ConfigOptionChoice(value: 'default', name: 'Default'),
            ConfigOptionChoice(value: 'accept-edits', name: 'Accept edits'),
            ConfigOptionChoice(value: 'auto', name: 'Auto'),
            ConfigOptionChoice(value: 'plan', name: 'Plan'),
          ],
        );

        expect(
          AgentAdapter.resolvePreferredModeId(
            agyModes,
            SessionSnapshot.bypassPermissionsModeId,
          ),
          SessionSnapshot.bypassPermissionsModeId,
        );
        expect(
          AgentAdapter.resolvePreferredModeId(agyModes, 'full-access'),
          'auto',
        );
        expect(
          AgentAdapter.resolvePreferredModeId(agyModes, 'read-only'),
          'plan',
        );
        expect(
          AgentAdapter.resolvePreferredModeId(agyModes, 'workspace-access'),
          'accept-edits',
        );
      },
    );
  });

  group('SQLite bypassPermissions persistence', () {
    test(
      'persists and restores bypassPermissions on existing sessions across DB reopen',
      () {
        final tmp = Directory.systemTemp.createTempSync('polyglot_db_bypass_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final dbPath = p.join(tmp.path, 'polyglot.db');

        final db1 = PolyglotDatabase.open(dbPath);
        final snap = SessionSnapshot(
          id: 'sess-bypass-1',
          agentProfileId: 'agy',
          workspacePath: tmp.path,
          bypassPermissions: true,
          createdAt: DateTime.utc(2026, 12, 8),
          updatedAt: DateTime.utc(2026, 12, 8),
        );
        db1.saveSession(snap);
        db1.close();

        final db2 = PolyglotDatabase.open(dbPath);
        final eventBus = AgentStateEventBus();
        final manager = SessionManager(
          processRunner: const _NoopProcessRunner(),
          eventBus: eventBus,
          database: db2,
        );
        addTearDown(() async {
          await manager.closeAll();
          manager.dispose();
          await eventBus.dispose();
          db2.close();
        });

        final headers = db2.loadSessionHeaders();
        expect(headers, hasLength(1));
        expect(headers.single.bypassPermissions, isTrue);
        expect(
          headers.single.currentModeId,
          SessionSnapshot.bypassPermissionsModeId,
        );

        manager.restoreFromDatabase();
        expect(manager.sessions, hasLength(1));
        expect(manager.sessions.single.state.bypassPermissions, isTrue);
        expect(
          manager.sessions.single.state.currentModeId,
          SessionSnapshot.bypassPermissionsModeId,
        );
      },
    );

    test(
      'SessionController.selectMode persists bypassPermissions toggle to SQLite',
      () async {
        final db = PolyglotDatabase.inMemory();
        final eventBus = AgentStateEventBus();
        final manager = SessionManager(
          processRunner: const _NoopProcessRunner(),
          eventBus: eventBus,
          database: db,
        );
        addTearDown(() async {
          await manager.closeAll();
          manager.dispose();
          await eventBus.dispose();
          db.close();
        });

        final controller = manager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: '',
        );

        await controller.selectMode(SessionSnapshot.bypassPermissionsModeId);
        expect(controller.state.bypassPermissions, isTrue);
        expect(
          db.loadAllSessions().single.bypassPermissions,
          isTrue,
        );

        await controller.selectMode('default');
        expect(controller.state.bypassPermissions, isFalse);
        expect(
          db.loadAllSessions().single.bypassPermissions,
          isFalse,
        );
      },
    );
  });

  group('UI live sync (SettingsDialog & AppShell)', () {
    testWidgets(
      'SettingsDialog Agents tab displays and persists Default Approval & Thinking levels',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tmp = Directory.systemTemp.createTempSync('polyglot_pref_ui_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final db = PolyglotDatabase.inMemory();
        final registry = AgentRegistry(
          settingsService: settingsService,
          database: db,
          processRunner: const _NoopProcessRunner(),
        );
        addTearDown(() {
          registry.dispose();
          db.close();
          settingsService.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'orbit',
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SettingsDialog(
                settingsService: settingsService,
                agentRegistry: registry,
                initialTab: SettingsTab.agents,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Default Approval & Thinking'), findsOneWidget);

        // Tap Bypass permissions
        final bypassChip = find.byKey(
          const ValueKey<String>('settings-default-mode-bypass-permissions'),
        );
        await tester.ensureVisible(bypassChip);
        await tester.tap(bypassChip);
        await tester.pumpAndSettle();
        expect(
          settingsService.settings.preferredModeForAgent('agy'),
          SessionSnapshot.bypassPermissionsModeId,
        );

        // Tap Extra thinking level
        final xhighChip = find.byKey(
          const ValueKey<String>('settings-default-thought-xhigh'),
        );
        await tester.ensureVisible(xhighChip);
        await tester.tap(xhighChip);
        await tester.pumpAndSettle();
        expect(
          settingsService.settings.preferredThoughtLevelForAgent('agy'),
          'xhigh',
        );

        // Reset approval level back to Agent default
        final resetModeChip = find.byKey(
          const ValueKey<String>('settings-default-mode-agent-default'),
        );
        await tester.ensureVisible(resetModeChip);
        await tester.tap(resetModeChip);
        await tester.pumpAndSettle();
        expect(settingsService.settings.preferredModeForAgent('agy'), isNull);
      },
    );

    testWidgets(
      'AppShell syncs EmptyStateView live when Settings change and preserves approval mode on model switch',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tmp = Directory.systemTemp.createTempSync('polyglot_shell_pref_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final workspaceService = WorkspaceService(
          settingsService: settingsService,
          enableWorktreeWatchers: false,
        );
        final db = PolyglotDatabase.inMemory();
        final registry = AgentRegistry(
          settingsService: settingsService,
          database: db,
          processRunner: const _NoopProcessRunner(),
        );
        final eventBus = AgentStateEventBus();
        final sessionManager = SessionManager(
          processRunner: const _NoopProcessRunner(),
          database: db,
          eventBus: eventBus,
        );
        final commandRegistry = CommandRegistry();
        final logBuffer = LogBuffer();

        addTearDown(() async {
          await sessionManager.closeAll();
          sessionManager.dispose();
          await eventBus.dispose();
          db.close();
          registry.dispose();
          commandRegistry.dispose();
          logBuffer.dispose();
          workspaceService.dispose();
          settingsService.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'orbit',
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: AppShell(
              settingsService: settingsService,
              workspaceService: workspaceService,
              sessionManager: sessionManager,
              commandRegistry: commandRegistry,
              agentRegistry: registry,
              logBuffer: logBuffer,
              autoDetectOnInit: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Update Settings dynamically AFTER AppShell.initState()
        await tester.runAsync(() async {
          await settingsService.setPreferredModeId(
            SessionSnapshot.bypassPermissionsModeId,
            agentId: 'agy',
          );
          await settingsService.setPreferredThoughtLevel(
            'xhigh',
            agentId: 'agy',
          );
        });
        await tester.pumpAndSettle();

        final emptyBefore = tester.widget<EmptyStateView>(
          find.byType(EmptyStateView),
        );
        expect(
          emptyBefore.selectedModeId,
          SessionSnapshot.bypassPermissionsModeId,
        );
        expect(emptyBefore.selectedThoughtLevel, 'xhigh');

        // Switch model within Antigravity (e.g. to claude-sonnet-5-5):
        // approval mode MUST stay bypass-permissions (not wiped!)
        emptyBefore.onSelectModel('claude-sonnet-5-5');
        await tester.pumpAndSettle();

        final emptyAfterModelSwitch = tester.widget<EmptyStateView>(
          find.byType(EmptyStateView),
        );
        expect(
          emptyAfterModelSwitch.selectedModeId,
          SessionSnapshot.bypassPermissionsModeId,
        );

        // Changing Default Agent in Settings updates EmptyStateView immediately
        await tester.runAsync(() async {
          await settingsService.setDefaultAgentId('codex');
        });
        await tester.pumpAndSettle();

        final emptyAfterAgentSwitch = tester.widget<EmptyStateView>(
          find.byType(EmptyStateView),
        );
        expect(emptyAfterAgentSwitch.selectedAgentId, 'codex');
        // Codex had no separate mode override yet -> inherits bypass-permissions!
        expect(
          emptyAfterAgentSwitch.selectedModeId,
          SessionSnapshot.bypassPermissionsModeId,
        );
      },
    );
  });
}
