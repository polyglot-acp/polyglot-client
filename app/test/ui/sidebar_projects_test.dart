import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/ui/design/glow_layer.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/shell/project_folder_dialog.dart';
import 'package:polyglot/ui/shell/sidebar_panel.dart';

final class _StubProcessRunner implements ProcessRunner {
  const _StubProcessRunner();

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
  late Directory tempRoot;
  late String projDir;
  late SettingsService settingsService;
  late WorkspaceService workspaceService;
  late PolyglotDatabase db;
  late AgentStateEventBus eventBus;
  late SessionManager manager;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('polyglot_sidebar_proj_');
    projDir = p.join(tempRoot.path, 'alpha');
    await Directory(projDir).create(recursive: true);

    settingsService = SettingsService(
      store: JsonStore(filePath: p.join(tempRoot.path, 'settings.json')),
    );
    await settingsService.load();
    workspaceService = WorkspaceService(settingsService: settingsService);
    await workspaceService.addProjectFolder(projDir, name: 'Alpha Project');

    db = PolyglotDatabase.inMemory();
    eventBus = AgentStateEventBus();
    manager = SessionManager(
      processRunner: const _StubProcessRunner(),
      eventBus: eventBus,
      database: db,
    );
    manager.createSession(
      profile: AgentPresets.agy(),
      workspacePath: projDir,
      initialTitle: 'Alpha Investigation',
    );
    manager.createSession(
      profile: AgentPresets.agy(),
      workspacePath: '',
      initialTitle: 'General Chat',
    );
  });

  tearDown(() async {
    await manager.closeAll();
    manager.dispose();
    await eventBus.dispose();
    db.close();
    workspaceService.dispose();
    settingsService.dispose();
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  testWidgets(
    'SidebarPanel groups sessions under persistent Projects folders and toggles collapse',
    (tester) async {
      var addTapped = false;
      final theme = buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: SidebarPanel(
                isOpen: true,
                sessionManager: manager,
                workspaceService: workspaceService,
                onAddProjectFolder: () => addTapped = true,
                onNewSession: () {},
                onSelectSession: (_) {},
                onCloseSession: (_) {},
                onOpenSettings: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Projects section, folder name, grouped session, and general session visible.
      expect(find.text('PROJECTS'), findsOneWidget);
      expect(find.text('Alpha Project'), findsOneWidget);
      expect(find.text('Alpha Investigation'), findsOneWidget);
      expect(find.text('General Chat'), findsOneWidget);

      // Tapping project folder collapses its child sessions.
      await tester.tap(find.text('Alpha Project'));
      await tester.pumpAndSettle();
      expect(find.text('Alpha Investigation'), findsNothing);
      expect(find.text('General Chat'), findsOneWidget);

      // Tapping again expands it.
      await tester.tap(find.text('Alpha Project'));
      await tester.pumpAndSettle();
      expect(find.text('Alpha Investigation'), findsOneWidget);

      // Tapping the + icon button triggers onAddProjectFolder.
      await tester.tap(find.byTooltip('Add or create project folder'));
      await tester.pump();
      expect(addTapped, isTrue);
    },
  );

  testWidgets(
    'ProjectFolderDialog.showAdd renders Aerospace tonal modal with live status badges and creates folder',
    (tester) async {
      final newDirPath = p.join(tempRoot.path, 'fresh_project');
      final theme = buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      );
      ProjectFolder? created;

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    created = await ProjectFolderDialog.showAdd(
                      context,
                      workspaceService: workspaceService,
                    );
                  },
                  child: const Text('Open Add'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Add'));
      await tester.pumpAndSettle();

      expect(find.text('Add Project Folder'), findsOneWidget);
      expect(find.text('Browse…'), findsOneWidget);
      expect(find.text('Create folder on disk if missing'), findsOneWidget);
      expect(find.text('Pin to top of Projects'), findsOneWidget);

      // Type a new non-existent absolute path -> shows WILL CREATE & Create & Add.
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), newDirPath);
      await tester.pump();
      expect(find.text('WILL CREATE'), findsOneWidget);
      expect(find.text('Create & Add'), findsOneWidget);

      // Provide a custom display name and submit (inside runAsync for real disk I/O).
      await tester.enterText(fields.at(1), 'Fresh Studio');
      await tester.pump();

      await tester.runAsync(() async {
        await tester.tap(find.text('Create & Add'));
        final deadline = DateTime.now().add(const Duration(seconds: 2));
        while (created == null && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      });
      await tester.pumpAndSettle();

      expect(created, isNotNull);
      expect(created!.displayName, 'Fresh Studio');
      expect(Directory(newDirPath).existsSync(), isTrue);
      expect(workspaceService.findProjectByPath(newDirPath), isNotNull);
    },
  );

  testWidgets(
    'ProjectFolderDialog.showEdit updates project display name and rebinds folder path',
    (tester) async {
      final existing = workspaceService.projectFolders.first;
      late String relocatedDir;
      await tester.runAsync(() async {
        relocatedDir = p.join(tempRoot.path, 'alpha_relocated');
        await Directory(relocatedDir).create(recursive: true);
      });

      final theme = buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      );
      ProjectFolder? updated;

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    updated = await ProjectFolderDialog.showEdit(
                      context,
                      workspaceService: workspaceService,
                      folder: existing,
                    );
                  },
                  child: const Text('Open Edit'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Edit'));
      await tester.pumpAndSettle();

      expect(find.text('Edit Project Folder'), findsOneWidget);
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      // First field is Folder path, second field is Display name.
      await tester.enterText(fields.at(0), relocatedDir);
      await tester.enterText(fields.at(1), 'Alpha Relocated');
      await tester.pump();

      expect(find.text('Relocate & Save'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('Relocate & Save'));
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (updated == null && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();

      expect(updated, isNotNull);
      expect(updated!.id, existing.id);
      expect(updated!.displayName, 'Alpha Relocated');
      expect(
        WorkspaceService.samePath(updated!.rootPath, relocatedDir),
        isTrue,
      );
      expect(
        WorkspaceService.samePath(
          workspaceService.findProjectById(existing.id)!.rootPath,
          relocatedDir,
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'SidebarPanel groups linked Git worktree sessions under owning Project with branch badge',
    (tester) async {
      late String wtDir;
      await tester.runAsync(() async {
        final mainGitDir = p.join(projDir, '.git');
        final wtMetaDir = p.join(mainGitDir, 'worktrees', 'feat-ui');
        wtDir = p.join(tempRoot.path, 'alpha-feat-ui');
        await Directory(wtMetaDir).create(recursive: true);
        await Directory(wtDir).create(recursive: true);
        await File(p.join(mainGitDir, 'HEAD')).writeAsString(
          'ref: refs/heads/main\n',
        );
        await File(p.join(wtMetaDir, 'HEAD')).writeAsString(
          'ref: refs/heads/feat/wt-ui\n',
        );
        await File(p.join(wtMetaDir, 'commondir')).writeAsString('../..\n');
        await File(p.join(wtDir, '.git')).writeAsString(
          'gitdir: $wtMetaDir\n',
        );
      });

      manager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: wtDir,
        initialTitle: 'Parallel Worktree Task',
      );

      final theme = buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: SidebarPanel(
                isOpen: true,
                sessionManager: manager,
                workspaceService: workspaceService,
                onNewSession: () {},
                onSelectSession: (_) {},
                onCloseSession: (_) {},
                onOpenSettings: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Worktree session groups under Alpha Project and shows its branch badge.
      expect(find.text('Alpha Project'), findsOneWidget);
      expect(find.text('Parallel Worktree Task'), findsOneWidget);
      expect(find.text('feat/wt-ui'), findsOneWidget);

      // Collapsing Alpha Project collapses BOTH main & worktree sessions together.
      await tester.tap(find.text('Alpha Project'));
      await tester.pumpAndSettle();
      expect(find.text('Alpha Investigation'), findsNothing);
      expect(find.text('Parallel Worktree Task'), findsNothing);
    },
  );

  testWidgets(
    'Hovering a project row preserves fixed row height, renders uniform 22x22 action buttons, and opens interactive actions menu',
    (tester) async {
      var renameCalled = false;
      final theme = buildPolyglotTheme(
        brightness: Brightness.light,
        accentId: 'supernova',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: SidebarPanel(
                isOpen: true,
                sessionManager: manager,
                workspaceService: workspaceService,
                onNewSession: () {},
                onNewSessionInFolder: (_) {},
                onRenameProjectFolder: (_) => renameCalled = true,
                onTogglePinProjectFolder: (_) {},
                onRemoveProjectFolder: (_) {},
                onSelectSession: (_) {},
                onCloseSession: (_) {},
                onOpenSettings: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rowFinder = find.ancestor(
        of: find.text('Alpha Project'),
        matching: find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == 30,
        ),
      );
      expect(rowFinder, findsOneWidget);
      final heightBefore = tester.getSize(rowFinder).height;
      expect(heightBefore, 30.0);

      // Hover over the project row to reveal + and ... actions.
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(rowFinder));
      await tester.pumpAndSettle();

      final heightWhileHovered = tester.getSize(rowFinder).height;
      expect(heightWhileHovered, heightBefore);

      final addButton = find.byTooltip('New session in Alpha Project');
      final menuButton = find.byTooltip('Folder actions');
      expect(addButton, findsOneWidget);
      expect(menuButton, findsOneWidget);
      expect(tester.getSize(addButton), const Size(22, 22));
      expect(tester.getSize(menuButton), const Size(22, 22));

      // Opening the menu preserves theme hover feedback (not transparent) and dispatches actions.
      await tester.tap(menuButton);
      await tester.pumpAndSettle();

      final renameFinder = find.text('Edit project…');
      expect(renameFinder, findsOneWidget);
      final menuElement = tester.element(renameFinder);
      expect(
        Theme.of(menuElement).hoverColor,
        theme.extension<PolyglotColors>()!.bgHover,
      );

      await tester.tap(renameFinder);
      await tester.pumpAndSettle();
      expect(renameCalled, isTrue);
    },
  );

  testWidgets(
    'Project with >5 worktrees shows All worktrees picker with live search filter',
    (tester) async {
      final project = workspaceService.projectFolders.first;
      final extraDirs = <String>[];
      await tester.runAsync(() async {
        for (var i = 1; i <= 6; i++) {
          final dir = p.join(tempRoot.path, 'alpha-wt-$i');
          await Directory(dir).create(recursive: true);
          extraDirs.add(dir);
          await workspaceService.attachWorkspaceFolder(project.id, dir);
        }
      });

      String? selectedWorkspace;
      final theme = buildPolyglotTheme(
        brightness: Brightness.light,
        accentId: 'supernova',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: SidebarPanel(
                isOpen: true,
                sessionManager: manager,
                workspaceService: workspaceService,
                onNewSession: () {},
                onNewSessionInFolder: (path) => selectedWorkspace = path,
                onRenameProjectFolder: (_) {},
                onTogglePinProjectFolder: (_) {},
                onRemoveProjectFolder: (_) {},
                onSelectSession: (_) {},
                onCloseSession: (_) {},
                onOpenSettings: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Badge shows 7 wt (root + 6 extra).
      expect(find.text('7 wt'), findsOneWidget);

      final rowFinder = find.ancestor(
        of: find.text('Alpha Project'),
        matching: find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == 30,
        ),
      );
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(rowFinder));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Folder actions'));
      await tester.pumpAndSettle();

      expect(find.text('All worktrees (7)…'), findsOneWidget);
      await tester.tap(find.text('All worktrees (7)…'));
      await tester.pumpAndSettle();

      expect(find.text('Alpha Project · Worktrees'), findsOneWidget);
      expect(find.textContaining('7 worktrees'), findsOneWidget);

      // Filter down to the 6th worktree and select it.
      final filterField = find.byType(TextField).last;
      await tester.enterText(filterField, 'wt-6');
      await tester.pumpAndSettle();

      expect(find.textContaining('1 of 7 matching'), findsOneWidget);
      await tester.tap(find.text('alpha-wt-6'));
      await tester.pumpAndSettle();

      expect(selectedWorkspace, extraDirs[5]);
    },
  );
}
