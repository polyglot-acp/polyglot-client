import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/knowledge/knowledge_service.dart';
import 'package:polyglot/knowledge/knowledge_sqlite_store.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/ui/design/glow_layer.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/knowledge/knowledge_ui_models.dart';
import 'package:polyglot/ui/knowledge/session_curation_pill.dart';
import 'package:polyglot/ui/shell/sidebar_panel.dart';
import 'package:polyglot/ui/shell/title_bar.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../helpers/test_fakes.dart';

void main() {
  late Directory tempRoot;
  late String projDir;
  late SettingsService settingsService;
  late WorkspaceService workspaceService;
  late PolyglotDatabase db;
  late AgentStateEventBus eventBus;
  late SessionManager sessionManager;
  late KnowledgeService knowledgeService;
  late DateTime fixedNow;
  late int clockMs;

  setUp(() async {
    fixedNow = DateTime(2026, 12, 27, 14, 0);
    clockMs = fixedNow.toUtc().millisecondsSinceEpoch;

    tempRoot = await Directory.systemTemp.createTemp('polyglot_knowledge_ui_');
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
    sessionManager = SessionManager(
      processRunner: const NoopProcessRunner(),
      eventBus: eventBus,
      database: db,
    );

    knowledgeService = KnowledgeService(
      store: KnowledgeSqliteStore.inMemory(authorityNodeId: 'desktop-primary'),
      ownsStore: true,
      clock: () => clockMs,
      autoCompactEnabled: false,
    );
  });

  tearDown(() async {
    knowledgeService.dispose();
    await sessionManager.closeAll();
    sessionManager.dispose();
    await eventBus.dispose();
    db.close();
    workspaceService.dispose();
    settingsService.dispose();
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Widget wrapShellApp(Widget child) {
    final theme = buildPolyglotTheme(
      brightness: Brightness.dark,
      accentId: 'supernova',
    );
    return MaterialApp(
      theme: theme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: PolyglotWindowScope(
          isWindowFocused: true,
          glowEnabled: false,
          fileIconThemeId: 'catppuccin',
          accentId: 'supernova',
          child: child,
        ),
      ),
    );
  }

  test('classifyKnowledgeTimeBucket partitions Today, This Week, This Month, and Earlier deterministically', () {
    final now = DateTime(2026, 12, 27, 14, 0);
    expect(
      classifyKnowledgeTimeBucket(DateTime(2026, 12, 27, 9, 30), now: now),
      KnowledgeTimeBucket.today,
    );
    expect(
      classifyKnowledgeTimeBucket(DateTime(2026, 12, 23, 18, 0), now: now),
      KnowledgeTimeBucket.thisWeek,
    );
    expect(
      classifyKnowledgeTimeBucket(DateTime(2026, 12, 5, 10, 0), now: now),
      KnowledgeTimeBucket.thisMonth,
    );
    expect(
      classifyKnowledgeTimeBucket(DateTime(2026, 11, 1, 8, 0), now: now),
      KnowledgeTimeBucket.earlier,
    );
  });

  ({String workSessionId, String personalSessionId}) seedSidebarFixture() {
    final workSession = sessionManager.createSession(
      profile: AgentPresets.agy(),
      workspacePath: projDir,
      initialTitle: 'Alpha Investigation',
    );
    final personalSession = sessionManager.createSession(
      profile: AgentPresets.agy(),
      workspacePath: '',
      initialTitle: 'Weekend Trail Plan',
    );

    knowledgeService.commitPatch(
      CurationPatch(
        patchId: 'p-seed',
        clientOpId: 'op-seed',
        baseRev: 0,
        actor: CurationActor.user,
        deviceId: 'desktop-primary',
        ops: <CurationOp>[
          const CurationOp(
            op: 'upsert_folder',
            fields: <String, Object?>{
              'folderId': 'fld-outdoors',
              'name': 'Outdoors',
              'scope': 'personalMesh',
              'retention': 'active',
              'radarEligible': true,
              'anchorTags': <String>['hiking'],
            },
          ),
          const CurationOp(
            op: 'upsert_folder',
            fields: <String, Object?>{
              'folderId': 'fld-work-iso',
              'name': 'Core Infra',
              'scope': 'isolated',
              'retention': 'active',
              'radarEligible': false,
            },
          ),
          const CurationOp(
            op: 'upsert_folder',
            fields: <String, Object?>{
              'folderId': 'fld-parked-old',
              'name': 'Legacy Notes',
              'scope': 'isolated',
              'retention': 'parked',
              'radarEligible': false,
            },
          ),
          CurationOp(
            op: 'file_session',
            fields: <String, Object?>{
              'anchor': <String, Object?>{
                'nodeId': 'desktop-primary',
                'sessionId': personalSession.state.id,
              },
              'folderId': 'fld-outdoors',
              'tags': <String>['hiking'],
              'digestSummary': 'Picked route and weather window for Saturday.',
              'userPinned': true,
            },
          ),
          const CurationOp(
            op: 'merge_tag_alias',
            fields: <String, Object?>{
              'aliasNormalized': 'trekking',
              'canonicalTagId': 'tag-hiking',
              'reason': 'synonym',
            },
          ),
        ],
        createdAtMs: clockMs,
      ),
    );

    final weekAgoMs = fixedNow
        .subtract(const Duration(days: 3))
        .toUtc()
        .millisecondsSinceEpoch;
    final monthAgoMs = fixedNow
        .subtract(const Duration(days: 15))
        .toUtc()
        .millisecondsSinceEpoch;
    final earlierMs = fixedNow
        .subtract(const Duration(days: 60))
        .toUtc()
        .millisecondsSinceEpoch;

    knowledgeService.store.upsertOverlay(
      SessionOverlay(
        anchor: const SourceAnchor(nodeId: 'pda-1', sessionId: 'sess-week'),
        folderId: 'fld-outdoors',
        topicTags: const <String>['tag-hiking'],
        digestSummary: 'Gear checklist from this week',
        updatedAtMs: weekAgoMs,
      ),
    );
    knowledgeService.store.upsertOverlay(
      SessionOverlay(
        anchor: const SourceAnchor(nodeId: 'pda-1', sessionId: 'sess-month'),
        folderId: 'fld-work-iso',
        topicTags: const <String>[],
        digestSummary: 'Benchmarks from earlier this month',
        updatedAtMs: monthAgoMs,
      ),
    );
    knowledgeService.store.upsertOverlay(
      SessionOverlay(
        anchor: const SourceAnchor(
          nodeId: 'pda-1',
          sessionId: 'sess-earlier',
        ),
        folderId: 'fld-work-iso',
        topicTags: const <String>[],
        digestSummary: 'Quarterly postmortem archive',
        updatedAtMs: earlierMs,
      ),
    );

    return (
      workSessionId: workSession.state.id,
      personalSessionId: personalSession.state.id,
    );
  }

  Widget buildSidebar({ValueChanged<String>? onSelectSession}) {
    return wrapShellApp(
      SizedBox(
        width: 300,
        child: SidebarPanel(
          isOpen: true,
          width: 300,
          sessionManager: sessionManager,
          workspaceService: workspaceService,
          knowledgeService: knowledgeService,
          clock: () => fixedNow,
          onNewSession: () {},
          onSelectSession: onSelectSession ?? (_) {},
          onCloseSession: (_) {},
          onOpenSettings: () {},
        ),
      ),
    );
  }

  testWidgets(
    'SidebarPanel Topics view filters by parked visibility, canonical tags, and transparent aliases without disturbing Projects',
    (tester) async {
      final seeded = seedSidebarFixture();
      String? selectedLocalId;

      await tester.pumpWidget(
        buildSidebar(onSelectSession: (id) => selectedLocalId = id),
      );
      await tester.pumpAndSettle();

      // Default mode is Projects — existing Git project workflow is completely intact.
      expect(find.text('PROJECTS'), findsOneWidget);
      expect(find.text('Alpha Project'), findsOneWidget);
      expect(find.text('Alpha Investigation'), findsOneWidget);

      // Switch to Topics mode.
      await tester.tap(find.byKey(const ValueKey<String>('sidebar-mode-topics')));
      await tester.pumpAndSettle();

      expect(find.text('TOPICS'), findsOneWidget);
      expect(find.text('Outdoors'), findsOneWidget);
      expect(find.text('Mesh'), findsOneWidget);
      expect(find.text('Core Infra'), findsOneWidget);
      expect(find.text('Isolated'), findsOneWidget);
      expect(find.text('Inbox'), findsOneWidget);
      expect(find.text('Weekend Trail Plan'), findsOneWidget);
      expect(
        find.text('Picked route and weather window for Saturday.'),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey<String>('knowledge-pin-lock-${seeded.personalSessionId}')),
        findsOneWidget,
      );
      // Parked folder hidden by default.
      expect(find.text('Legacy Notes'), findsNothing);

      // Toggle parked & archived visibility -> parked folder appears.
      await tester.tap(
        find.byKey(const ValueKey<String>('knowledge-toggle-parked-archived')),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Legacy Notes'),
        120,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey<String>('knowledge-topics-list')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(find.text('Legacy Notes'), findsOneWidget);
      expect(find.text('Parked'), findsOneWidget);

      // Filter by canonical tag chip `#hiking` -> filters out untagged workSession.
      await tester.tap(
        find.byKey(const ValueKey<String>('knowledge-tag-filter-tag-hiking')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Weekend Trail Plan'), findsOneWidget);
      expect(find.text('Alpha Investigation'), findsNothing);

      // Clear canonical tag filter -> untagged session returns in Inbox.
      await tester.tap(
        find.byKey(const ValueKey<String>('knowledge-tag-filter-all')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Alpha Investigation'), findsOneWidget);

      // Transparent alias folding via sidebar search: typing alias "trekking"
      // matches sessions tagged with canonical `#hiking`.
      await tester.enterText(find.byType(TextField).first, 'trekking');
      await tester.pumpAndSettle();
      expect(find.text('Weekend Trail Plan'), findsOneWidget);
      expect(find.text('Alpha Investigation'), findsNothing);
      await tester.enterText(find.byType(TextField).first, '');
      await tester.pumpAndSettle();

      // Clicking a session row selects it.
      await tester.tap(
        find.byKey(ValueKey<String>('knowledge-session-row-${seeded.workSessionId}')),
      );
      await tester.pump();
      expect(selectedLocalId, seeded.workSessionId);

      // Switch back to Projects view -> Git Projects sidebar completely intact.
      await tester.tap(
        find.byKey(const ValueKey<String>('sidebar-mode-projects')),
      );
      await tester.pumpAndSettle();
      expect(find.text('PROJECTS'), findsOneWidget);
      expect(find.text('Alpha Project'), findsOneWidget);
    },
  );

  testWidgets(
    'SidebarPanel Dynamic Time view renders all 4 rolling buckets cleanly',
    (tester) async {
      seedSidebarFixture();

      await tester.pumpWidget(buildSidebar());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey<String>('sidebar-mode-time')));
      await tester.pumpAndSettle();
      expect(find.text('TIMELINE'), findsOneWidget);
      expect(find.text('TODAY'), findsOneWidget);

      final timeScrollable = find.descendant(
        of: find.byKey(const ValueKey<String>('knowledge-time-list')),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('THIS WEEK'),
        120,
        scrollable: timeScrollable,
      );
      expect(find.text('THIS WEEK'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('THIS MONTH'),
        120,
        scrollable: timeScrollable,
      );
      expect(find.text('THIS MONTH'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('EARLIER'),
        120,
        scrollable: timeScrollable,
      );
      expect(find.text('EARLIER'), findsOneWidget);
    },
  );

  testWidgets(
    'SessionCurationPill opens filing popover to file session, toggle userPinned, fold alias tags, and edit digest',
    (tester) async {
      final session = sessionManager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: '',
        initialTitle: 'Coffee Grinder Notes',
      );

      knowledgeService.commitPatch(
        CurationPatch(
          patchId: 'p-setup',
          clientOpId: 'op-setup',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop-primary',
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-coffee',
                'name': 'Pour Over',
                'scope': 'personalMesh',
                'radarEligible': true,
                'anchorTags': <String>['coffee'],
              },
            ),
            CurationOp(
              op: 'merge_tag_alias',
              fields: <String, Object?>{
                'aliasNormalized': 'espresso',
                'canonicalTagId': 'tag-coffee',
              },
            ),
          ],
          createdAtMs: clockMs,
        ),
      );

      await tester.pumpWidget(
        wrapShellApp(
          SizedBox(
            width: 960,
            child: PolyglotTitleBar(
              isSidebarOpen: true,
              isContextPanelOpen: false,
              isPaletteOpen: false,
              isMaximized: false,
              onToggleSidebar: () {},
              onToggleContextPanel: () {},
              onOpenPalette: () {},
              sessionTitle: 'Coffee Grinder Notes',
              curationPill: SessionCurationPill(
                knowledgeService: knowledgeService,
                sessionId: session.state.id,
                sessionTitle: 'Coffee Grinder Notes',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Initially Unfiled.
      expect(find.text('Unfiled'), findsOneWidget);

      // Open filing popover by tapping the compact header curation pill.
      await tester.tap(
        find.byKey(ValueKey<String>('curation-pill-${session.state.id}')),
      );
      await tester.pumpAndSettle();

      // Select topic folder "Pour Over".
      await tester.tap(
        find.byKey(const ValueKey<String>('curation-folder-fld-coffee')),
      );
      await tester.pump();

      // Toggle userPinned lock ON.
      await tester.tap(
        find.byKey(const ValueKey<String>('curation-pin-switch')),
      );
      await tester.pump();

      // Enter alias tag "espresso" -> transparently folds to canonical `#coffee`.
      await tester.enterText(
        find.byKey(const ValueKey<String>('curation-tag-input')),
        'espresso',
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('curation-add-tag-btn')),
      );
      await tester.pump();
      expect(find.text('#coffee'), findsOneWidget);

      // Edit 1-line digest summary.
      await tester.enterText(
        find.byKey(const ValueKey<String>('curation-digest-input')),
        'Dialed burr zero-point for light roast V60.',
      );
      await tester.pump();

      // Save curation changes.
      await tester.tap(find.byKey(const ValueKey<String>('curation-save-btn')));
      await tester.pumpAndSettle();

      // Header pill reactively updates without polling.
      expect(find.text('Pour Over'), findsOneWidget);
      expect(find.text('#coffee'), findsOneWidget);

      // Underlying KnowledgeService overlay verified.
      final overlay = knowledgeService.findOverlayForSession(session.state.id);
      expect(overlay, isNotNull);
      expect(overlay!.folderId, 'fld-coffee');
      expect(overlay.userPinned, isTrue);
      expect(overlay.topicTags, equals(<String>['tag-coffee']));
      expect(
        overlay.digestSummary,
        'Dialed burr zero-point for light roast V60.',
      );
    },
  );

  testWidgets(
    'Topics header opens New Topic Folder dialog and Compaction dryRun -> apply -> undo drawer',
    (tester) async {
      // Seed 4 unfiled Inbox sessions sharing tag `travel` (triggers Inbox promotion)
      // plus 1 cold single-use orphan tag older than 30 days (triggers prune).
      final oldMs = fixedNow
          .subtract(const Duration(days: 45))
          .toUtc()
          .millisecondsSinceEpoch;
      knowledgeService.store.upsertTag(
        TagEntry(
          id: 'tag-obsolete-oneoff',
          canonicalName: 'obsolete-oneoff',
          usageCount: 1,
          lastUsedAtMs: oldMs,
          status: TagStatus.active,
        ),
      );
      for (var i = 1; i <= 4; i++) {
        knowledgeService.commitPatch(
          CurationPatch(
            patchId: 'p-inbox-$i',
            clientOpId: 'op-inbox-$i',
            baseRev: knowledgeService.currentRev,
            actor: CurationActor.agent,
            deviceId: 'desktop-primary',
            ops: <CurationOp>[
              CurationOp(
                op: 'file_session',
                fields: <String, Object?>{
                  'anchor': <String, Object?>{
                    'nodeId': 'desktop-primary',
                    'sessionId': 'sess-travel-$i',
                  },
                  'tags': const <String>['travel'],
                  'digestSummary': 'Trip idea $i',
                },
              ),
            ],
            createdAtMs: clockMs,
          ),
        );
      }

      await tester.pumpWidget(
        wrapShellApp(
          SizedBox(
            width: 300,
            child: SidebarPanel(
              isOpen: true,
              width: 300,
              sessionManager: sessionManager,
              workspaceService: workspaceService,
              knowledgeService: knowledgeService,
              clock: () => fixedNow,
              onNewSession: () {},
              onSelectSession: (_) {},
              onCloseSession: (_) {},
              onOpenSettings: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Topics view.
      await tester.tap(find.byKey(const ValueKey<String>('sidebar-mode-topics')));
      await tester.pumpAndSettle();

      // 1. Create a new Topic Folder via TopicFolderDialog.
      await tester.tap(
        find.byKey(const ValueKey<String>('knowledge-new-folder-btn')),
      );
      await tester.pumpAndSettle();
      expect(find.text('New Topic Folder'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey<String>('topic-folder-name-input')),
        'Astronomy',
      );
      final anchorTagInput = find.byKey(
        const ValueKey<String>('topic-folder-anchor-tag-input'),
      );
      await tester.ensureVisible(anchorTagInput);
      await tester.pumpAndSettle();
      await tester.enterText(anchorTagInput, 'stargazing');
      final addAnchorBtn = find.byKey(
        const ValueKey<String>('topic-folder-add-anchor-tag'),
      );
      await tester.ensureVisible(addAnchorBtn);
      await tester.tap(addAnchorBtn);
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('topic-folder-submit-btn')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Astronomy'), findsOneWidget);
      final astronomyFolder = knowledgeService.store
          .listFolders(includeArchived: false)
          .firstWhere((f) => f.name == 'Astronomy');
      expect(astronomyFolder.policy.scope, FolderScope.personalMesh);
      expect(astronomyFolder.policy.radarEligible, isTrue);
      expect(astronomyFolder.anchorTags, contains('tag-stargazing'));

      // 2. Open Compaction & Undo drawer from Topics header.
      await tester.tap(
        find.byKey(const ValueKey<String>('knowledge-open-compaction-drawer')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Taxonomy Compaction & Undo'), findsOneWidget);

      // Run dryRun preview -> displays CompactionEvalReport without mutating store.
      final revBeforeDryRun = knowledgeService.currentRev;
      await tester.tap(
        find.byKey(const ValueKey<String>('compaction-dry-run-btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('compaction-eval-report')),
        findsOneWidget,
      );
      expect(find.text('Promote to folders: Travel'), findsOneWidget);
      expect(find.text('Prune cold tags: #obsolete-oneoff'), findsOneWidget);
      expect(knowledgeService.currentRev, revBeforeDryRun);

      // Run Apply Compaction (`autoWithUndo`) -> promotes Travel folder & prunes cold tag.
      await tester.tap(
        find.byKey(const ValueKey<String>('compaction-apply-btn')),
      );
      await tester.pumpAndSettle();
      expect(knowledgeService.currentRev, revBeforeDryRun + 1);
      expect(
        knowledgeService.store
            .listFolders(includeArchived: false)
            .any((f) => f.name == 'Travel'),
        isTrue,
      );
      expect(
        knowledgeService.store.getTag('tag-obsolete-oneoff')?.status,
        TagStatus.pruned,
      );

      // Click Undo on the compaction patch -> restores pre-compaction state cleanly.
      final compactionPatch = knowledgeService.store
          .listPatchesAfter(0)
          .lastWhere((p) => p.reason == 'counter_triggered_compaction');
      await tester.tap(
        find.byKey(ValueKey<String>('patch-undo-${compactionPatch.patchId}')),
      );
      await tester.pumpAndSettle();

      expect(
        knowledgeService.store
            .listFolders(includeArchived: false)
            .any((f) => f.name == 'Travel'),
        isFalse,
      );
      expect(
        knowledgeService.store.getTag('tag-obsolete-oneoff')?.status,
        TagStatus.active,
      );
      expect(find.text('Reverted'), findsOneWidget);
    },
  );
}
