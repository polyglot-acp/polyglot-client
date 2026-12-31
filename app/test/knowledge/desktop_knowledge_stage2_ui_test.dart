import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/knowledge/knowledge_distillation_service.dart';
import 'package:polyglot/knowledge/knowledge_service.dart';
import 'package:polyglot/knowledge/knowledge_sqlite_store.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/glow_layer.dart';
import 'package:polyglot/ui/design/polyglot_icons.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/knowledge/knowledge_card_action_dialogs.dart';
import 'package:polyglot/ui/knowledge/knowledge_card_inspector.dart';
import 'package:polyglot/ui/knowledge/knowledge_card_pill.dart';
import 'package:polyglot/ui/knowledge/knowledge_jump_breadcrumb.dart';
import 'package:polyglot/ui/knowledge/knowledge_ui_models.dart';
import 'package:polyglot/ui/knowledge/session_curation_pill.dart';
import 'package:polyglot/ui/shell/remote_shell_coordinator.dart';
import 'package:polyglot/ui/shell/shell_layout_coordinator.dart';
import 'package:polyglot/ui/shell/sidebar_panel.dart';
import 'package:polyglot/ui/shell/title_bar.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:window_manager/window_manager.dart';

import '../helpers/test_fakes.dart';

final class _FakeDistillationFallbackPort implements DistillationFallbackPort {
  _FakeDistillationFallbackPort(this.responseJson);

  final String responseJson;
  int callCount = 0;

  @override
  Future<String> distillFromExcerpt({
    required String sessionId,
    required String boundedExcerpt,
    required String prompt,
  }) async {
    callCount++;
    return responseJson;
  }
}

final class _FakeDistillationForkPort implements DistillationSessionForkPort {
  _FakeDistillationForkPort(this.responseJson);

  final String responseJson;
  int forkCount = 0;
  int disposeCount = 0;

  @override
  Future<bool> supportsFork(String sessionId) async => true;

  @override
  Future<EphemeralForkHandle?> forkForCuration({
    required String sessionId,
    required String branchPurpose,
  }) async {
    forkCount++;
    return EphemeralForkHandle(forkedSessionId: 'fork-$sessionId-$forkCount');
  }

  @override
  Future<String> promptFork({
    required EphemeralForkHandle handle,
    required String prompt,
  }) async => responseJson;

  @override
  Future<void> cancelFork(EphemeralForkHandle handle) async {}

  @override
  Future<void> disposeFork(EphemeralForkHandle handle) async {
    disposeCount++;
  }
}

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
    fixedNow = DateTime(2026, 12, 27, 16, 0);
    clockMs = fixedNow.toUtc().millisecondsSinceEpoch;

    tempRoot = await Directory.systemTemp.createTemp('polyglot_kb_stage2_ui_');
    projDir = p.join(tempRoot.path, 'repo');
    await Directory(projDir).create(recursive: true);

    settingsService = SettingsService(
      store: JsonStore(filePath: p.join(tempRoot.path, 'settings.json')),
    );
    await settingsService.load();
    workspaceService = WorkspaceService(settingsService: settingsService);
    await workspaceService.addProjectFolder(projDir, name: 'Repo');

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

  void seedFolders() {
    knowledgeService.upsertFolder(
      folderId: 'fld-arch',
      name: 'Architecture',
      scope: FolderScope.personalMesh.wireValue,
      retention: RetentionState.active.wireValue,
      radarEligible: true,
      actor: CurationActor.user,
      reason: 'seed_mesh_folder',
    );
    knowledgeService.upsertFolder(
      folderId: 'fld-secret',
      name: 'Secret Vault',
      scope: FolderScope.isolated.wireValue,
      retention: RetentionState.active.wireValue,
      radarEligible: false,
      actor: CurationActor.user,
      reason: 'seed_isolated_folder',
    );
  }

  testWidgets(
    'Sidebar KB mode switches cleanly, runs instant FTS5 search, filters kind/folder/tag, and enforces FolderScope.isolated',
    (tester) async {
      seedFolders();

      final s1 = sessionManager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: projDir,
        initialTitle: 'SQLite Lock Debugging',
      );

      knowledgeService.crystallizeCard(
        cardId: 'card-sqlite-busy',
        title: 'WAL busy_timeout prevents SQLITE_BUSY',
        summary: 'Setting busy_timeout=5000 prevents transient lock errors.',
        entities: const <String>['ECONNRESET99', 'PRAGMA busy_timeout'],
        topicTags: const <String>['sqlite'],
        updateFolder: true,
        folderId: 'fld-arch',
        anchors: <SourceAnchor>[
          SourceAnchor(
            nodeId: 'desktop-primary',
            sessionId: s1.state.id,
            entryId: 'entry-42',
          ),
        ],
        actor: CurationActor.user,
        reason: 'seed_atomic',
      );

      knowledgeService.crystallizeCard(
        cardId: 'moc-storage',
        title: 'Storage Reliability Hub',
        summary: '- Configure WAL busy timeout [#card-sqlite-busy]\n- Keep sidecar DB separate [#card-sqlite-busy]',
        entities: const <String>['polyglot_knowledge.db'],
        topicTags: const <String>['sqlite'],
        updateFolder: true,
        folderId: 'fld-arch',
        kind: KnowledgeCardKind.moc,
        actor: CurationActor.librarian,
        reason: 'seed_moc',
      );

      knowledgeService.crystallizeCard(
        cardId: 'card-secret-token',
        title: 'Internal Vault Key Rotation',
        summary: 'Strict isolated runbook for key rotation.',
        entities: const <String>['VAULT_ROTATE_99'],
        topicTags: const <String>['security'],
        updateFolder: true,
        folderId: 'fld-secret',
        anchors: const <SourceAnchor>[
          SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-secret'),
        ],
        actor: CurationActor.user,
        reason: 'seed_isolated_card',
      );

      await tester.pumpWidget(
        wrapShellApp(
          SizedBox(
            width: 320,
            height: 700,
            child: SidebarPanel(
              isOpen: true,
              width: 320,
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

      // Switch to KB mode via 4-segment KnowledgeModeSwitcher.
      await tester.tap(
        find.byKey(const ValueKey<String>('sidebar-mode-cards')),
      );
      await tester.pumpAndSettle();

      expect(find.text('KNOWLEDGE BASE (2)'), findsOneWidget);
      expect(
        find.text('WAL busy_timeout prevents SQLITE_BUSY'),
        findsOneWidget,
      );
      expect(find.text('Storage Reliability Hub'), findsOneWidget);
      // Isolated folder card MUST NOT appear in unscoped "All Mesh" view.
      expect(find.text('Internal Vault Key Rotation'), findsNothing);

      // Kind filter: Auto-MOC only.
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-kind-filter-moc')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Storage Reliability Hub'), findsOneWidget);
      expect(find.text('WAL busy_timeout prevents SQLITE_BUSY'), findsNothing);

      // Kind filter: Atomic only.
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-kind-filter-atomic')),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('WAL busy_timeout prevents SQLITE_BUSY'),
        findsOneWidget,
      );
      expect(find.text('Storage Reliability Hub'), findsNothing);

      // Reset to All kinds and run instant local FTS5 search on verbatim entity.
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-kind-filter-all')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey<String>('kb-cards-search-input')),
        'ECONNRESET99',
      );
      await tester.pumpAndSettle();
      expect(
        find.text('WAL busy_timeout prevents SQLITE_BUSY'),
        findsOneWidget,
      );
      expect(find.text('Storage Reliability Hub'), findsNothing);
      // Even searching an isolated entity from "All Mesh" MUST NOT leak it.
      await tester.enterText(
        find.byKey(const ValueKey<String>('kb-cards-search-input')),
        'VAULT_ROTATE_99',
      );
      await tester.pumpAndSettle();
      expect(find.text('Internal Vault Key Rotation'), findsNothing);

      // Clear search and explicitly open the isolated folder -> shows banner + badge.
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-cards-search-clear')),
      );
      await tester.pumpAndSettle();
      final secretFolderChip = find.byKey(
        const ValueKey<String>('kb-folder-filter-fld-secret'),
      );
      await tester.ensureVisible(secretFolderChip);
      await tester.pumpAndSettle();
      await tester.tap(secretFolderChip);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('kb-isolated-scope-banner')),
        findsOneWidget,
      );
      expect(find.text('Internal Vault Key Rotation'), findsOneWidget);
      expect(
        find.byKey(
          const ValueKey<String>('kb-card-isolated-card-secret-token'),
        ),
        findsOneWidget,
      );
      expect(find.text('WAL busy_timeout prevents SQLITE_BUSY'), findsNothing);
    },
  );

  testWidgets(
    'KnowledgeCardInspector renders verbatim entities, typed edges, 1-click neighbor nav, isolation defense-in-depth, and distillSession',
    (tester) async {
      seedFolders();

      final s1 = sessionManager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: projDir,
        initialTitle: 'Graph Design Thread',
      );
      sessionManager.selectSession(s1.state.id);

      final forkPort = _FakeDistillationForkPort(
        '{"cards":[{"title":"Distilled Fork Insight","summary":"Extracted via warm curation fork.","entities":["SessionForkPort"],"topicTags":["architecture"],"cardKind":"atomic"}]}',
      );
      final fallbackPort = _FakeDistillationFallbackPort('');
      knowledgeService.attachDistillationService(
        KnowledgeDistillationService(
          knowledgeService: knowledgeService,
          forkPort: forkPort,
          fallbackPort: fallbackPort,
        ),
      );

      knowledgeService.crystallizeCard(
        cardId: 'card-alpha',
        title: 'Alpha Card',
        summary: 'Primary architectural insight.',
        entities: const <String>['KnowledgeEngine', 'ERR_CAS_409'],
        topicTags: const <String>['architecture'],
        updateFolder: true,
        folderId: 'fld-arch',
        anchors: <SourceAnchor>[
          SourceAnchor(
            nodeId: 'desktop-primary',
            sessionId: s1.state.id,
            entryId: 'entry-10',
          ),
        ],
        actor: CurationActor.user,
        reason: 'seed_alpha',
      );
      knowledgeService.crystallizeCard(
        cardId: 'moc-arch',
        title: 'Architecture Auto-MOC',
        summary: '- Core invariant [#card-alpha]',
        topicTags: const <String>['architecture'],
        updateFolder: true,
        folderId: 'fld-arch',
        kind: KnowledgeCardKind.moc,
        actor: CurationActor.librarian,
        reason: 'seed_moc',
      );
      knowledgeService.crystallizeCard(
        cardId: 'card-old',
        title: 'Legacy Polling Approach',
        summary: 'Superseded polling loop.',
        updateFolder: true,
        folderId: 'fld-arch',
        anchors: <SourceAnchor>[
          SourceAnchor(nodeId: 'desktop-primary', sessionId: s1.state.id),
        ],
        actor: CurationActor.user,
        reason: 'seed_old',
      );
      knowledgeService.crystallizeCard(
        cardId: 'card-iso-secret',
        title: 'Isolated Secret Note',
        summary: 'Must never appear as a neighbor of card-alpha.',
        updateFolder: true,
        folderId: 'fld-secret',
        anchors: const <SourceAnchor>[
          SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-secret'),
        ],
        actor: CurationActor.user,
        reason: 'seed_iso',
      );

      knowledgeService.linkEdge(
        fromCardId: 'card-alpha',
        toCardId: 'moc-arch',
        edgeType: KnowledgeEdgeKind.belongsToMoc,
        actor: CurationActor.user,
      );
      knowledgeService.linkEdge(
        fromCardId: 'card-alpha',
        toCardId: 'card-old',
        edgeType: KnowledgeEdgeKind.supersedes,
        actor: CurationActor.user,
      );
      // Defense-in-depth: inject a forged cross-isolation edge directly into
      // the store bypassing engine validation and prove UI/readCardWithGraph
      // never displays it.
      knowledgeService.store.upsertEdge(
        KnowledgeEdge(
          id: 'forged-cross-iso',
          fromId: 'card-alpha',
          toId: 'card-iso-secret',
          kind: KnowledgeEdgeKind.relatedTo,
          createdAtMs: clockMs,
        ),
      );

      await tester.pumpWidget(
        wrapShellApp(
          Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => KnowledgeCardInspector.show(
                context,
                knowledgeService: knowledgeService,
                cardId: 'card-alpha',
                sessionManager: sessionManager,
                activeSessionId: s1.state.id,
              ),
              child: const Text('Open Inspector'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Inspector'));
      await tester.pumpAndSettle();

      // Verbatim entities preserved exact-case.
      expect(
        find.byKey(const ValueKey<String>('kb-entity-chip-KnowledgeEngine')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('kb-entity-chip-ERR_CAS_409')),
        findsOneWidget,
      );
      expect(find.text('→ part_of'), findsOneWidget);
      expect(find.text('→ supersedes'), findsOneWidget);
      expect(find.text('Architecture Auto-MOC'), findsOneWidget);
      expect(find.text('Legacy Polling Approach'), findsOneWidget);
      // Forged cross-isolation edge MUST be hidden!
      expect(find.text('Isolated Secret Note'), findsNothing);

      // 1-click neighbor navigation via readCardWithGraph.
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-edge-nav-moc-arch')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('kb-inspector-card-moc-arch')),
        findsOneWidget,
      );
      expect(find.text('Auto-MOC'), findsWidgets);

      // Navigate back to card-alpha.
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-inspector-back-btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('kb-inspector-card-card-alpha')),
        findsOneWidget,
      );

      // Trigger Distill Session -> KB quick action via native fork port.
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-inspector-distill-btn')),
      );
      await tester.pumpAndSettle();
      expect(forkPort.forkCount, 1);
      expect(forkPort.disposeCount, 1);
      expect(
        knowledgeService
            .searchCards(query: 'SessionForkPort', folderId: 'fld-arch')
            .length,
        1,
      );
      // Zero chat bubbles injected into originating session transcript.
      expect(s1.state.entries, isEmpty);
    },
  );

  testWidgets(
    'Non-chat KnowledgeCardPill supports 1-tap Undo, isolation filtering, and Auto-MOC dryRun -> apply -> undo with zero chat bubbles',
    (tester) async {
      seedFolders();

      final s1 = sessionManager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: projDir,
        initialTitle: 'Architecture Planning',
      );
      sessionManager.selectSession(s1.state.id);
      knowledgeService.fileSession(
        sessionId: s1.state.id,
        updateFolder: true,
        folderId: 'fld-arch',
        actor: CurationActor.user,
        reason: 'file_to_mesh',
      );

      await tester.pumpWidget(
        wrapShellApp(
          Column(
            children: [
              PolyglotTitleBar(
                isSidebarOpen: false,
                isContextPanelOpen: false,
                isPaletteOpen: false,
                isMaximized: false,
                onToggleSidebar: () {},
                onToggleContextPanel: () {},
                onOpenPalette: () {},
                sessionTitle: s1.state.title,
                curationPill: SessionCurationPill(
                  knowledgeService: knowledgeService,
                  sessionId: s1.state.id,
                ),
                knowledgePill: KnowledgeCardPill(
                  knowledgeService: knowledgeService,
                  sessionManager: sessionManager,
                  activeSessionId: s1.state.id,
                ),
              ),
              Builder(
                builder: (context) => ElevatedButton(
                  key: const ValueKey<String>('open-consolidate-dialog-btn'),
                  onPressed: () => KnowledgeConsolidateDialog.show(
                    context,
                    knowledgeService: knowledgeService,
                    folderId: 'fld-arch',
                  ),
                  child: const Text('Open Consolidate'),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Initially no KB activity pill.
      expect(
        find.byKey(const ValueKey<String>('kb-activity-pill')),
        findsNothing,
      );

      // Crystallize a card in the isolated folder -> MUST NOT leak into the
      // personalMesh session's KnowledgeCardPill!
      knowledgeService.crystallizeCard(
        cardId: 'card-iso-only',
        title: 'Top Secret Vault Key',
        summary: 'Isolated note',
        updateFolder: true,
        folderId: 'fld-secret',
        anchors: const <SourceAnchor>[
          SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-secret'),
        ],
        actor: CurationActor.agent,
        reason: 'agent_isolated_capture',
      );
      await tester.pumpAndSettle();
      expect(find.text('Top Secret Vault Key'), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('kb-activity-pill')),
        findsNothing,
      );

      // Crystallize a card in fld-arch -> compact non-chat pill appears!
      final captured = knowledgeService.crystallizeCard(
        cardId: 'card-live-1',
        title: 'Decoupled SQLite Sidecar',
        summary: 'Zero lines added to polyglot_db.dart.',
        topicTags: const <String>['sqlite'],
        updateFolder: true,
        folderId: 'fld-arch',
        anchors: <SourceAnchor>[
          SourceAnchor(nodeId: 'desktop-primary', sessionId: s1.state.id),
        ],
        actor: CurationActor.agent,
        reason: 'agent_capture',
      );
      expect(captured.result.ok, isTrue);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('kb-activity-pill')),
        findsOneWidget,
      );
      expect(find.text('Decoupled SQLite Sidecar'), findsOneWidget);

      // 1-tap Undo on KnowledgeCardPill reverts the card cleanly.
      await tester.tap(find.byKey(const ValueKey<String>('kb-pill-undo-btn')));
      await tester.pumpAndSettle();
      expect(knowledgeService.store.getCard('card-live-1'), isNull);
      expect(
        find.byKey(const ValueKey<String>('kb-activity-pill')),
        findsNothing,
      );

      // Seed 4 unclustered atomic cards in fld-arch to satisfy Auto-MOC
      // high-hysteresis threshold (>= 4 cards).
      for (var i = 1; i <= 4; i++) {
        knowledgeService.crystallizeCard(
          cardId: 'card-cluster-$i',
          title: 'SQLite Invariant $i',
          summary: 'Verified WAL concurrency detail #$i.',
          entities: <String>['WAL_MODE_$i'],
          topicTags: const <String>['sqlite'],
          updateFolder: true,
          folderId: 'fld-arch',
          anchors: <SourceAnchor>[
            SourceAnchor(
              nodeId: 'desktop-primary',
              sessionId: s1.state.id,
              entryId: 'e-$i',
            ),
          ],
          actor: CurationActor.user,
          reason: 'seed_cluster_$i',
        );
      }
      await tester.pumpAndSettle();

      // Open Consolidation dialog -> Preview (Dry Run) -> Apply -> Undo.
      await tester.tap(
        find.byKey(const ValueKey<String>('open-consolidate-dialog-btn')),
      );
      await tester.pumpAndSettle();

      final revBeforeDryRun = knowledgeService.currentRev;
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-consolidate-dry-run-btn')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('kb-consolidate-report')),
        findsOneWidget,
      );
      expect(find.text('New MOCs: 1'), findsOneWidget);
      // Dry run MUST NOT mutate rev!
      expect(knowledgeService.currentRev, revBeforeDryRun);

      // Apply Consolidation -> creates Auto-MOC.
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-consolidate-apply-btn')),
      );
      await tester.pumpAndSettle();
      final mocsAfterApply = knowledgeService.searchCards(
        folderId: 'fld-arch',
        kind: KnowledgeCardKind.moc,
      );
      expect(mocsAfterApply.length, 1);

      // 1-tap Undo inside consolidation dialog reverts Auto-MOC cleanly.
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-consolidate-undo-btn')),
      );
      await tester.pumpAndSettle();
      final mocsAfterUndo = knowledgeService.searchCards(
        folderId: 'fld-arch',
        kind: KnowledgeCardKind.moc,
      );
      expect(mocsAfterUndo, isEmpty);
      // Original 4 atomic cards intact and zero chat bubbles injected!
      expect(
        knowledgeService
            .searchCards(folderId: 'fld-arch', kind: KnowledgeCardKind.atomic)
            .length,
        4,
      );
      expect(s1.state.entries, isEmpty);
    },
  );

  test(
    'KnowledgeJumpBreadcrumbController enforces bounded LIFO return stack',
    () {
      final ctrl = KnowledgeJumpBreadcrumbController(maxDepth: 3);
      addTearDown(ctrl.dispose);

      expect(ctrl.isEmpty, isTrue);
      for (var i = 1; i <= 5; i++) {
        ctrl.pushOrigin(
          KnowledgeJumpOrigin(
            nodeId: 'desktop',
            sessionId: 'sess-$i',
            sessionTitle: 'Session $i',
            entryId: 'e-$i',
          ),
        );
      }
      // Oldest entries (1, 2) evicted cleanly so depth stays strictly <= maxDepth.
      expect(ctrl.depth, 3);
      expect(ctrl.currentOrigin?.sessionId, 'sess-5');

      // Duplicate consecutive push coalesces cleanly.
      ctrl.pushOrigin(
        const KnowledgeJumpOrigin(
          nodeId: 'desktop',
          sessionId: 'sess-5',
          sessionTitle: 'Session 5',
          entryId: 'e-5',
        ),
      );
      expect(ctrl.depth, 3);

      expect(ctrl.popOrigin()?.sessionId, 'sess-5');
      expect(ctrl.popOrigin()?.sessionId, 'sess-4');
      expect(ctrl.popOrigin()?.sessionId, 'sess-3');
      expect(ctrl.popOrigin(), isNull);
    },
  );

  testWidgets(
    'SourceAnchor jump navigates to anchored session/entry and Jump Breadcrumb returns in 1 tap',
    (tester) async {
      seedFolders();

      final sessionA = sessionManager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: projDir,
        initialTitle: 'Origin Session A',
      );
      final sessionB = sessionManager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: projDir,
        initialTitle: 'Evidence Session B',
      );
      sessionManager.selectSession(sessionA.state.id);

      knowledgeService.crystallizeCard(
        cardId: 'card-anchored',
        title: 'Verified Root Cause',
        summary: 'Found race condition in reconnect handler.',
        updateFolder: true,
        folderId: 'fld-arch',
        anchors: <SourceAnchor>[
          SourceAnchor(
            nodeId: 'desktop-primary',
            sessionId: sessionB.state.id,
            entryId: 'entry-b7',
          ),
        ],
        actor: CurationActor.user,
        reason: 'seed_anchored_card',
      );

      final breadcrumbs = KnowledgeJumpBreadcrumbController();
      final layout = ShellLayoutCoordinator();
      final remoteCoordinator = RemoteShellCoordinator(relayService: null);
      addTearDown(() {
        breadcrumbs.dispose();
        layout.dispose();
        remoteCoordinator.dispose();
      });

      final nav = bindShellKnowledgeNavigation(
        breadcrumbs: breadcrumbs,
        sessionManager: sessionManager,
        remoteCoordinator: remoteCoordinator,
        layout: layout,
        knowledgeService: knowledgeService,
        currentEntryId: 'entry-a1',
        onClearRemote: () {},
        onSelectRemote: (_, _) {},
      );

      await tester.pumpWidget(
        wrapShellApp(
          Column(
            children: [
              PolyglotTitleBar(
                isSidebarOpen: true,
                isContextPanelOpen: false,
                isPaletteOpen: false,
                isMaximized: false,
                onToggleSidebar: () {},
                onToggleContextPanel: () {},
                onOpenPalette: () {},
                jumpBreadcrumb: KnowledgeJumpBreadcrumb(
                  controller: breadcrumbs,
                  onReturnToOrigin: nav.onReturnToOrigin,
                ),
              ),
              Expanded(
                child: SizedBox(
                  width: 320,
                  child: SidebarPanel(
                    isOpen: true,
                    width: 320,
                    sessionManager: sessionManager,
                    workspaceService: workspaceService,
                    knowledgeService: knowledgeService,
                    onJumpToAnchor: nav.onJumpToAnchor,
                    clock: () => fixedNow,
                    onNewSession: () {},
                    onSelectSession: sessionManager.selectSession,
                    onCloseSession: (_) {},
                    onOpenSettings: () {},
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to KB mode and open card inspector.
      await tester.tap(
        find.byKey(const ValueKey<String>('sidebar-mode-cards')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-card-row-card-anchored')),
      );
      await tester.pumpAndSettle();

      // Tap SourceAnchor row -> jumps to Session B + entry-b7 & pushes breadcrumb.
      await tester.tap(
        find.byKey(ValueKey<String>('kb-anchor-row-${sessionB.state.id}-0')),
      );
      await tester.pumpAndSettle();

      expect(sessionManager.activeSessionId, sessionB.state.id);
      expect(layout.directJumpEntryId, 'entry-b7');
      expect(
        find.byKey(const ValueKey<String>('kb-jump-breadcrumb-pill')),
        findsOneWidget,
      );
      expect(find.text('Back to Origin Session A · #entry-a1'), findsOneWidget);

      // 1-tap Jump Breadcrumb return restores Session A + entry-a1 cleanly.
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-jump-breadcrumb-back-btn')),
      );
      await tester.pumpAndSettle();

      expect(sessionManager.activeSessionId, sessionA.state.id);
      expect(layout.directJumpEntryId, 'entry-a1');
      expect(
        find.byKey(const ValueKey<String>('kb-jump-breadcrumb-pill')),
        findsNothing,
      );

      // R4: manual-note and unresolvable anchors must NOT push bogus
      // breadcrumbs or jump the currently open session's transcript.
      nav.onJumpToAnchor(
        const SourceAnchor(
          nodeId: 'desktop-primary',
          sessionId: 'manual-note',
          entryId: 'bogus-entry',
        ),
        sourceLabel: 'Manual Note',
      );
      nav.onJumpToAnchor(
        const SourceAnchor(
          nodeId: 'desktop-primary',
          sessionId: 'non-existent-session',
          entryId: 'ghost-entry',
        ),
        sourceLabel: 'Ghost Card',
      );
      expect(breadcrumbs.isEmpty, isTrue);
      expect(sessionManager.activeSessionId, sessionA.state.id);
      expect(layout.directJumpEntryId, 'entry-a1');
    },
  );

  testWidgets(
    'Isolation hardening (R1/R2/R3): unscoped inspector fails closed, isolated delete_edge/delete_card never leak to pill, and unscoped headlines redact isolated titles',
    (tester) async {
      seedFolders();

      final isoA = knowledgeService.crystallizeCard(
        cardId: 'card-iso-a',
        title: 'Internal Vault Key Rotation',
        summary: 'Secret rotation schedule.',
        updateFolder: true,
        folderId: 'fld-secret',
        anchors: const <SourceAnchor>[
          SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-secret-1'),
        ],
        actor: CurationActor.user,
        reason: 'seed_iso_a',
      );
      final isoB = knowledgeService.crystallizeCard(
        cardId: 'card-iso-b',
        title: 'HSM Recovery Runbook',
        summary: 'Offline recovery steps.',
        updateFolder: true,
        folderId: 'fld-secret',
        anchors: const <SourceAnchor>[
          SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-secret-1'),
        ],
        actor: CurationActor.user,
        reason: 'seed_iso_b',
      );
      expect(isoA.result.ok, isTrue);
      expect(isoB.result.ok, isTrue);

      // R3: Unscoped history drawer headline MUST redact isolated card title,
      // while matching isolated callerFolderId may see it.
      final patches = KnowledgeUiActions.listRecentPatches(
        knowledgeService,
        limit: 10,
      );
      final isoAPatch = patches.firstWhere(
        (p) => p.patch.ops.any((o) => o['id'] == 'card-iso-a'),
      );
      expect(isoAPatch.headline, 'Captured isolated knowledge card');
      expect(
        isoAPatch.headline,
        isNot(contains('Internal Vault Key Rotation')),
      );
      expect(
        formatCurationPatchHeadline(
          isoAPatch.patch,
          knowledgeService.store,
          callerFolderId: 'fld-secret',
        ),
        'Captured card "Internal Vault Key Rotation"',
      );

      // R2: Link then unlink (delete_edge with edgeId only) inside fld-secret
      // MUST NOT leak into personalMesh / Inbox KnowledgeCardPill.
      knowledgeService.linkEdge(
        fromCardId: 'card-iso-a',
        toCardId: 'card-iso-b',
        edgeType: KnowledgeEdgeKind.relatedTo,
        actor: CurationActor.user,
      );
      final unlinkRes = knowledgeService.linkEdge(
        fromCardId: 'card-iso-a',
        toCardId: 'card-iso-b',
        edgeType: KnowledgeEdgeKind.relatedTo,
        remove: true,
        actor: CurationActor.user,
      );
      expect(unlinkRes.result.ok, isTrue);
      expect(
        findLatestKnowledgeCardActivity(
          knowledgeService: knowledgeService,
          activeFolderId: 'fld-arch',
        ),
        isNull,
      );
      expect(
        findLatestKnowledgeCardActivity(
          knowledgeService: knowledgeService,
          activeFolderId: null,
        ),
        isNull,
      );

      // R2: delete_card inside fld-secret MUST NOT leak into personalMesh pill.
      final delPatch = knowledgeService.commitPatch(
        CurationPatch(
          patchId: 'patch-iso-del',
          baseRev: knowledgeService.currentRev,
          clientOpId: 'op-iso-del',
          deviceId: 'desktop-primary',
          createdAtMs: fixedNow.millisecondsSinceEpoch,
          ops: const <CurationOp>[
            CurationOp(
              op: 'delete_card',
              fields: <String, Object?>{'id': 'card-iso-b'},
            ),
          ],
          actor: CurationActor.user,
          reason: 'remove_iso_card',
        ),
      );
      expect(delPatch.ok, isTrue);
      expect(
        findLatestKnowledgeCardActivity(
          knowledgeService: knowledgeService,
          activeFolderId: 'fld-arch',
        ),
        isNull,
      );

      // R1: Unscoped caller (callerFolderId: null) opening an isolated card
      // in KnowledgeCardInspector MUST fail closed.
      await tester.pumpWidget(
        wrapShellApp(
          Builder(
            builder: (context) => ElevatedButton(
              key: const ValueKey<String>('open-unscoped-iso-btn'),
              onPressed: () => KnowledgeCardInspector.show(
                context,
                knowledgeService: knowledgeService,
                cardId: 'card-iso-a',
                callerFolderId: null,
              ),
              child: const Text('Inspect Isolated'),
            ),
          ),
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('open-unscoped-iso-btn')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Knowledge Card Unavailable'), findsOneWidget);
      expect(find.text('Internal Vault Key Rotation'), findsNothing);
    },
  );

  testWidgets(
    'Title bar layout (R5/S6): 800px and 920px desktop widths render full chrome + both Stage 2 pills with zero RenderFlex overflow',
    (tester) async {
      seedFolders();
      final s1 = sessionManager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: projDir,
        initialTitle: 'Tight Desktop Width Verification Session',
      );
      knowledgeService.fileSession(
        sessionId: s1.state.id,
        folderId: 'fld-arch',
        actor: CurationActor.user,
        reason: 'seed_file_titlebar',
      );
      knowledgeService.crystallizeCard(
        cardId: 'card-titlebar-fit',
        title: 'Long Knowledge Card Title That Must Ellipsize Cleanly',
        summary: 'Verifies compact title bar fit.',
        updateFolder: true,
        folderId: 'fld-arch',
        anchors: <SourceAnchor>[
          SourceAnchor(nodeId: 'desktop-primary', sessionId: s1.state.id),
        ],
        actor: CurationActor.agent,
        reason: 'agent_capture',
      );

      final breadcrumbs = KnowledgeJumpBreadcrumbController();
      addTearDown(breadcrumbs.dispose);
      breadcrumbs.pushOrigin(
        const KnowledgeJumpOrigin(
          nodeId: 'desktop-primary',
          sessionId: 'sess-prev',
          sessionTitle: 'Previous Architecture Review Session',
          entryId: 'entry-42',
        ),
      );

      for (final width in const <double>[760, 800, 920]) {
        await tester.pumpWidget(
          wrapShellApp(
            Center(
              child: SizedBox(
                width: width,
                child: PolyglotTitleBar(
                  isSidebarOpen: true,
                  isContextPanelOpen: false,
                  isPaletteOpen: false,
                  isMaximized: false,
                  onToggleSidebar: () {},
                  onToggleContextPanel: () {},
                  onOpenPalette: () {},
                  showChainOfThought: true,
                  onToggleChainOfThought: () {},
                  onOpenQuickPrompt: () {},
                  sessionTitle: s1.state.title,
                  workspaceLabel: 'polyglot-desktop',
                  planProgress: const PlanProgress(
                    completed: 3,
                    inProgress: 1,
                    total: 5,
                  ),
                  onOpenPlan: () {},
                  onForkReview: () {},
                  curationPill: SessionCurationPill(
                    knowledgeService: knowledgeService,
                    sessionId: s1.state.id,
                  ),
                  knowledgePill: KnowledgeCardPill(
                    knowledgeService: knowledgeService,
                    sessionManager: sessionManager,
                    activeSessionId: s1.state.id,
                  ),
                  jumpBreadcrumb: KnowledgeJumpBreadcrumb(
                    controller: breadcrumbs,
                    onReturnToOrigin: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('kb-jump-breadcrumb-pill')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('kb-activity-pill')),
          findsOneWidget,
        );
      }
    },
  );

  testWidgets(
    'Title bar right rail stays pinned to right edge on wide desktop widths with knowledgePill shown and after dismiss',
    (tester) async {
      tester.view.physicalSize = const Size(1800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      seedFolders();
      knowledgeService.crystallizeCard(
        cardId: 'card-wide-align',
        title: '2026-12-29 练球复盘记录与发球机方案',
        summary: 'Verifies wide title bar right-edge alignment.',
        updateFolder: true,
        folderId: 'fld-arch',
        anchors: const <SourceAnchor>[
          SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-wide'),
        ],
        actor: CurationActor.agent,
        reason: 'agent_capture',
      );

      final breadcrumbs = KnowledgeJumpBreadcrumbController();
      addTearDown(breadcrumbs.dispose);

      Future<void> pumpWideTitleBar({
        required double width,
        bool includeBreadcrumb = false,
      }) async {
        await tester.pumpWidget(
          wrapShellApp(
            Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: PolyglotTitleBar(
                  isSidebarOpen: true,
                  isContextPanelOpen: false,
                  isPaletteOpen: false,
                  isMaximized: false,
                  onToggleSidebar: () {},
                  onToggleContextPanel: () {},
                  onOpenPalette: () {},
                  showChainOfThought: true,
                  onToggleChainOfThought: () {},
                  onOpenQuickPrompt: () {},
                  knowledgePill: KnowledgeCardPill(
                    knowledgeService: knowledgeService,
                    sessionManager: sessionManager,
                  ),
                  jumpBreadcrumb: includeBreadcrumb
                      ? KnowledgeJumpBreadcrumb(
                          controller: breadcrumbs,
                          onReturnToOrigin: (_) {},
                        )
                      : null,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
      }

      void expectRightRailPinned() {
        final barRect = tester.getRect(find.byType(PolyglotTitleBar));
        final titleRect = tester.getRect(find.text('Polyglot'));
        // Title stays mathematically centered inside the title bar.
        expect(titleRect.center.dx, closeTo(barRect.center.dx, 1.0));

        if (!Platform.isMacOS) {
          final captionButtons = find.byType(WindowCaptionButton);
          expect(captionButtons, findsNWidgets(3));
          final closeRect = tester.getRect(captionButtons.last);
          expect(closeRect.right, closeTo(barRect.right, 0.5));
          expect(closeRect.left, greaterThan(titleRect.right));
        } else {
          final ctxBtnRect = tester.getRect(
            find.byIcon(PolyglotIcons.contextPanel),
          );
          expect(barRect.right - ctxBtnRect.right, lessThanOrEqualTo(24.0));
          expect(ctxBtnRect.left, greaterThan(titleRect.right));
        }
      }

      for (final width in const <double>[1440, 1680]) {
        await pumpWideTitleBar(width: width);
        final pillRect = tester.getRect(
          find.byKey(const ValueKey<String>('kb-activity-pill')),
        );
        final titleRect = tester.getRect(find.text('Polyglot'));
        expect(pillRect.left, greaterThan(titleRect.right));
        expectRightRailPinned();
      }

      // With both jumpBreadcrumb and knowledgePill active simultaneously.
      breadcrumbs.pushOrigin(
        const KnowledgeJumpOrigin(
          nodeId: 'desktop-primary',
          sessionId: 'sess-origin',
          sessionTitle: 'Origin Session',
        ),
      );
      await pumpWideTitleBar(width: 1680, includeBreadcrumb: true);
      expectRightRailPinned();

      // Dismissing KnowledgeCardPill (which leaves it as SizedBox.shrink()
      // while knowledgePill remains non-null) must keep right rail pinned.
      await tester.tap(
        find.byKey(const ValueKey<String>('kb-pill-dismiss-btn')),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        find.byKey(const ValueKey<String>('kb-activity-pill')),
        findsNothing,
      );
      expectRightRailPinned();
    },
  );
}
