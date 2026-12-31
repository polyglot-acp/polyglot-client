import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/git_worktree_inspector.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/generated/app_localizations.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';
import 'package:polyglot_core/polyglot_core.dart'
    show WorkspacePathCatalog, WorkspacePathRoot;
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

final _t0 = DateTime.utc(2026, 4, 20, 10, 0);

final class _FakeGitWorktreeProcessRunner implements ProcessRunner {
  _FakeGitWorktreeProcessRunner(this.porcelainOutput);

  final String porcelainOutput;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => CommandOutput(exitCode: 0, stdout: porcelainOutput, stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => command;
}

Widget _wrapApp(Widget child) => MaterialApp(
  theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'supernova'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  group('WorkspaceService.buildPathCatalog', () {
    test('exports memoized project/worktree roots and invalidates on change', () async {
      final tmp = await Directory.systemTemp.createTemp('plg37_ws_catalog_');
      addTearDown(() async {
        if (tmp.existsSync()) await tmp.delete(recursive: true);
      });
      final mainRepo = await Directory(p.join(tmp.path, 'acme-app')).create();
      final otherRepo = await Directory(p.join(tmp.path, 'acme-core')).create();

      final settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
      );
      await settingsService.load();
      final workspaceService = WorkspaceService(
        settingsService: settingsService,
        enableWorktreeWatchers: false,
      );
      addTearDown(() {
        workspaceService.dispose();
        settingsService.dispose();
      });

      await workspaceService.addProjectFolder(mainRepo.path, name: 'acme-app');
      final snap1 = workspaceService.buildPathCatalog();
      final snap2 = workspaceService.buildPathCatalog();
      expect(identical(snap1, snap2), isTrue);
      expect(snap1.roots.any((r) => r.projectName == 'acme-app'), isTrue);

      await workspaceService.addProjectFolder(
        otherRepo.path,
        name: 'acme-core',
      );
      final snap3 = workspaceService.buildPathCatalog();
      expect(identical(snap1, snap3), isFalse);
      expect(snap3.roots.any((r) => r.projectName == 'acme-core'), isTrue);
    });

    test(
      'preserves cached bare-repo worktree branch label and deduplicates public catalog.roots',
      () async {
        final tmp = await Directory.systemTemp.createTemp('plg37_bare_wt_');
        addTearDown(() async {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        });
        final bareGitDir = await Directory(
          p.join(tmp.path, 'acme.git'),
        ).create();
        final wtMain = await Directory(p.join(tmp.path, 'wt-main')).create();
        final wtFeat = await Directory(p.join(tmp.path, 'wt-feat')).create();
        // Minimal `.git` pointer file so resolveGitCommonDirSync recognizes wtMain.
        final wtMetaDir = await Directory(
          p.join(bareGitDir.path, 'worktrees', 'wt-main'),
        ).create(recursive: true);
        await File(
          p.join(wtMetaDir.path, 'commondir'),
        ).writeAsString('../..\n');
        await File(
          p.join(wtMain.path, '.git'),
        ).writeAsString('gitdir: ${wtMetaDir.path}\n');

        final porcelain = [
          'worktree ${bareGitDir.path}',
          'bare',
          '',
          'worktree ${wtMain.path}',
          'HEAD 1111111111111111111111111111111111111111',
          'branch refs/heads/feat/bare-primary',
          '',
          'worktree ${wtFeat.path}',
          'HEAD 2222222222222222222222222222222222222222',
          'branch refs/heads/feat/bare-secondary',
          '',
        ].join('\n');

        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.load();
        final workspaceService = WorkspaceService(
          settingsService: settingsService,
          worktreeInspector: GitWorktreeInspector(
            processRunner: _FakeGitWorktreeProcessRunner(porcelain),
          ),
          enableWorktreeWatchers: false,
        );
        addTearDown(() {
          workspaceService.dispose();
          settingsService.dispose();
        });

        final added = await workspaceService.addProjectFolder(
          wtMain.path,
          name: 'acme',
        );
        await workspaceService.refreshProjectWorktrees(added.folder.id);

        final catalog = workspaceService.buildPathCatalog();
        // Deduplicated public roots: exactly wtMain and wtFeat (no duplicate rootPath fallback).
        expect(catalog.roots.length, equals(2));
        final primaryRoot = catalog.roots.singleWhere(
          (r) => WorkspaceService.samePath(r.path, wtMain.path),
        );
        expect(primaryRoot.workspaceLabel, equals('feat/bare-primary'));
        expect(primaryRoot.isMainCheckout, isFalse);

        final secondaryRoot = catalog.roots.singleWhere(
          (r) => WorkspaceService.samePath(r.path, wtFeat.path),
        );
        expect(secondaryRoot.workspaceLabel, equals('feat/bare-secondary'));
        expect(secondaryRoot.isMainCheckout, isFalse);
      },
    );
  });

  group('ToolCallRow Layer 1 + Layer 2 compaction', () {
    final catalog = WorkspacePathCatalog(
      homeDirectory: r'C:\Users\alice',
      roots: const <WorkspacePathRoot>[
        WorkspacePathRoot(
          path: r'C:\Users\alice\code\acme-app',
          projectId: 'proj-acme',
          projectName: 'acme-app',
          workspaceLabel: 'main',
          isMainCheckout: true,
        ),
        WorkspacePathRoot(
          path: r'C:\Users\alice\code\acme-app-wt-turns',
          projectId: 'proj-acme',
          projectName: 'acme-app',
          workspaceLabel: 'host-turns',
          isMainCheckout: false,
        ),
        WorkspacePathRoot(
          path: r'C:\Users\alice\code\acme-core',
          projectId: 'proj-core',
          projectName: 'acme-core',
          workspaceLabel: 'main',
          isMainCheckout: true,
        ),
      ],
    );

    const sessionWs = r'C:\Users\alice\code\acme-app';

    testWidgets(
      'compacts read File /C:/ paths, cross-worktree edits, Set-Location commands, and preserves raw preview paths',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1200, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final previewedPaths = <String>[];
        const rawReadPath =
            '/C:/Users/alice/code/acme-app/app/lib/services/README.md';
        const rawCrossWtPath =
            r'C:\Users\alice\code\acme-app-wt-turns\crates\acpd-core\src\state\turn_store.rs';

        final readEntry = ToolCallEntry(
          id: 'tc-read',
          toolCallId: 'call-read',
          title: 'File $rawReadPath',
          kind: 'read',
          status: ToolCallStatus.completed,
          locations: const <ToolCallLocation>[
            ToolCallLocation(path: rawReadPath),
          ],
          timestamp: _t0,
        );

        final editEntry = ToolCallEntry(
          id: 'tc-edit',
          toolCallId: 'call-edit',
          title: rawCrossWtPath,
          kind: 'edit',
          status: ToolCallStatus.completed,
          content: const <ToolCallContent>[
            ToolCallDiffContent(
              path: rawCrossWtPath,
              oldText: 'old',
              newText: 'new',
            ),
          ],
          timestamp: _t0,
        );

        final execEntry = ToolCallEntry(
          id: 'tc-exec',
          toolCallId: 'call-exec',
          title:
              r'Set-Location "C:\Users\alice\code\acme-app-wt-turns"; cargo check --workspace',
          kind: 'execute',
          status: ToolCallStatus.completed,
          timestamp: _t0,
        );

        await tester.pumpWidget(
          _wrapApp(
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ToolCallRow(
                  entry: readEntry,
                  workspacePath: sessionWs,
                  workspacePathCatalog: catalog,
                  onPreviewFile: previewedPaths.add,
                ),
                ToolCallRow(
                  entry: editEntry,
                  workspacePath: sessionWs,
                  workspacePathCatalog: catalog,
                  onPreviewFile: previewedPaths.add,
                ),
                ToolCallRow(
                  entry: execEntry,
                  workspacePath: sessionWs,
                  workspacePathCatalog: catalog,
                ),
              ],
            ),
          ),
        );

        // Read row strips `File /C:/.../acme-app/` without adding redundant scope badge.
        expect(find.text('app/lib/services/README.md'), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('tool-row-scope-tc-read')), findsNothing);

        // Cross-worktree edit shows concise worktree scope pill + relative path.
        expect(find.byKey(const ValueKey<String>('tool-row-scope-tc-edit')), findsOneWidget);
        expect(find.text('host-turns'), findsNWidgets(2)); // edit + exec
        expect(
          find.text('crates/acpd-core/src/state/turn_store.rs'),
          findsOneWidget,
        );

        // Execute row strips Set-Location into scope badge and surfaces real command.
        expect(find.byKey(const ValueKey<String>('tool-row-scope-tc-exec')), findsOneWidget);
        expect(find.text('cargo check --workspace'), findsOneWidget);

        // Hover Tooltip retains full normalized path / raw command.
        final tooltips = tester
            .widgetList<Tooltip>(find.byType(Tooltip))
            .map((t) => t.message)
            .toList();
        expect(
          tooltips,
          contains('C:/Users/alice/code/acme-app/app/lib/services/README.md'),
        );
        expect(
          tooltips,
          contains(
            r'Set-Location "C:\Users\alice\code\acme-app-wt-turns"; cargo check --workspace',
          ),
        );

        // Tapping Preview forwards the original path, never the compacted label.
        await tester.tap(find.text('Preview').first);
        await tester.pump();
        expect(previewedPaths, equals(<String>[rawReadPath]));
      },
    );

    testWidgets(
      'preserves trailing filename without overflow on 360x792 narrow viewport',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 792));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        const deepFile =
            r'C:\Users\alice\code\acme-app-wt-turns\crates\acpd-core\src\runtime\handlers\turn_store.rs';
        final deepRead = ToolCallEntry(
          id: 'tc-narrow',
          toolCallId: 'call-narrow',
          title: 'File $deepFile',
          kind: 'read',
          status: ToolCallStatus.completed,
          locations: const <ToolCallLocation>[ToolCallLocation(path: deepFile)],
          timestamp: _t0,
        );

        await tester.pumpWidget(
          _wrapApp(
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: ToolCallRow(
                entry: deepRead,
                workspacePath: sessionWs,
                workspacePathCatalog: catalog,
                onPreviewFile: (_) {},
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final pathText = tester.widget<Text>(
          find.descendant(
            of: find.byType(MiddleEllipsisPathText),
            matching: find.byType(Text),
          ),
        );
        expect(pathText.data, isNotNull);
        expect(pathText.data!, isNot(contains('…/…')));
        expect(pathText.data!, endsWith('rs'));
        expect(pathText.data!, contains('…'));
      },
    );

    testWidgets(
      'preserves full trailing filename when middle directories collapse at mid-narrow desktop width',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(520, 792));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        const deepFile =
            r'C:\Users\alice\code\acme-app-wt-turns\crates\acpd-core\src\runtime\handlers\turn_store.rs';
        final deepRead = ToolCallEntry(
          id: 'tc-mid',
          toolCallId: 'call-mid',
          title: 'File $deepFile',
          kind: 'read',
          status: ToolCallStatus.completed,
          locations: const <ToolCallLocation>[ToolCallLocation(path: deepFile)],
          timestamp: _t0,
        );

        await tester.pumpWidget(
          _wrapApp(
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: ToolCallRow(
                entry: deepRead,
                workspacePath: sessionWs,
                workspacePathCatalog: catalog,
                onPreviewFile: (_) {},
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final pathText = tester.widget<Text>(
          find.descendant(
            of: find.byType(MiddleEllipsisPathText),
            matching: find.byType(Text),
          ),
        );
        expect(pathText.data, isNotNull);
        expect(pathText.data!, endsWith('turn_store.rs'));
        expect(pathText.data!, contains('…'));
      },
    );
  });
}
