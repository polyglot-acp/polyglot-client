import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/l10n/generated/app_localizations.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/session_manager.dart';
import 'package:polyglot/session/transcript_exporter.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/features/composer/prompt_queue_tray.dart';
import 'package:polyglot/ui/features/transcript/transcript_search_bar.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
import 'package:polyglot/ui/features/transcript/widgets/child_completion_capsule.dart';
import 'package:polyglot/ui/shell/remote_shell_coordinator.dart';
import 'package:polyglot/ui/shell/shell_workspace_panes.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../helpers/fake_acpd_engine_bridge.dart';
import '../helpers/test_fakes.dart';

final _t0 = DateTime.utc(2026, 12, 28, 9, 30);

Widget _wrapApp(Widget child) => MaterialApp(
  theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'supernova'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

SessionController _restoredController({
  required AgentStateEventBus bus,
  required String id,
  required List<TranscriptEntry> entries,
}) => SessionController.restored(
  snapshot: SessionSnapshot(
    id: id,
    agentProfileId: 'codex',
    workspacePath: '/tmp/acme/demo-app',
    title: 'Parent Orchestrator',
    entries: entries,
    entriesLoaded: true,
    createdAt: _t0,
    updatedAt: _t0,
  ),
  profile: const AgentProfile(
    id: 'codex',
    name: 'Codex',
    command: 'codex-acp',
    providerKind: AgentProviderKind.codex,
  ),
  processRunner: const NoopProcessRunner(executablePrefix: '/bin/'),
  eventBus: bus,
);

void main() {
  group('ChildCompletionEntry model contracts', () {
    test(
      'displayTitle trims non-empty childTitle and falls back to childSessionId',
      () {
        final titled = ChildCompletionEntry(
          id: 'cc-title-1',
          timestamp: _t0,
          childSessionId: 'sess-child-1',
          childTitle: '  Audit Worker  ',
          sourceNodeId: 'desktop-ffi',
          status: ChildCompletionStatus.completed,
        );
        final blankTitle = ChildCompletionEntry(
          id: 'cc-title-2',
          timestamp: _t0,
          childSessionId: 'sess-child-2',
          childTitle: '   \t\n  ',
          sourceNodeId: 'desktop-ffi',
          status: ChildCompletionStatus.completed,
        );
        final untitled = ChildCompletionEntry(
          id: 'cc-title-3',
          timestamp: _t0,
          childSessionId: 'sess-child-3',
          sourceNodeId: 'desktop-ffi',
          status: ChildCompletionStatus.failed,
        );

        expect(titled.displayTitle, 'Audit Worker');
        expect(blankTitle.displayTitle, 'sess-child-2');
        expect(untitled.displayTitle, 'sess-child-3');
      },
    );

    test(
      'withDetached toggles tombstone state while preserving all payload fields',
      () {
        final original = ChildCompletionEntry(
          id: 'cc-detach-1',
          timestamp: _t0,
          childSessionId: 'sess-child-9',
          childTitle: 'Worker Nine',
          sourceNodeId: 'node-worker-9',
          status: ChildCompletionStatus.failed,
          summary: 'Partial summary',
          error: 'Non-zero exit code',
          branchId: 'branch-alpha',
        );

        final detached = original.withDetached(true, atEpoch: 4);
        expect(detached.id, original.id);
        expect(detached.timestamp, original.timestamp);
        expect(detached.childSessionId, original.childSessionId);
        expect(detached.childTitle, original.childTitle);
        expect(detached.sourceNodeId, original.sourceNodeId);
        expect(detached.status, original.status);
        expect(detached.summary, original.summary);
        expect(detached.error, original.error);
        expect(detached.branchId, original.branchId);
        expect(detached.subagentId, isNull);
        expect(detached.detached, isTrue);
        expect(detached.detachedAtEpoch, 4);

        final reattached = detached.withDetached(false, atEpoch: 99);
        expect(reattached.detached, isFalse);
        expect(reattached.detachedAtEpoch, isNull);
        expect(reattached.childSessionId, original.childSessionId);
        expect(reattached.branchId, original.branchId);
      },
    );

    test(
      'remains a direct sealed TranscriptEntry subtype for exhaustive matching',
      () {
        final TranscriptEntry entry = ChildCompletionEntry(
          id: 'cc-sealed-1',
          timestamp: _t0,
          childSessionId: 'sess-child-sealed',
          sourceNodeId: 'desktop-ffi',
          status: ChildCompletionStatus.cancelled,
        );

        final matched = switch (entry) {
          UserPromptEntry() => 'user',
          LocalShellEntry() => 'shell',
          ProviderHandoffEntry() => 'handoff',
          CompactionEntry() => 'compaction',
          ThoughtEntry() => 'thought',
          AssistantMessageEntry() => 'assistant',
          ToolCallEntry() => 'tool',
          ChildCompletionEntry(:final childSessionId) =>
            'child:$childSessionId',
        };

        expect(matched, 'child:sess-child-sealed');
      },
    );
  });

  group('ChildCompletionEntry persistence & snapshot structural reuse', () {
    test(
      'SQLite round-trips ChildCompletionEntry, FTS5 search, and QueuedPromptItem.isChildCompletionNotification',
      () {
        final tmpDir = Directory.systemTemp.createTempSync('pg_cc_db_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final db = PolyglotDatabase.open(p.join(tmpDir.path, 'polyglot.db'));
        addTearDown(db.close);

        final completed = ChildCompletionEntry(
          id: 'child_completion_1',
          timestamp: _t0,
          childSessionId: 'sess-child-99',
          childTitle: 'Integration Audit Worker',
          sourceNodeId: 'node-worker-2',
          status: ChildCompletionStatus.completed,
          summary: 'All 14 integration checks passed with zero regressions.',
        );
        final failed = ChildCompletionEntry(
          id: 'child_completion_2',
          timestamp: _t0.add(const Duration(seconds: 30)),
          childSessionId: 'sess-child-100',
          sourceNodeId: 'desktop-ffi',
          status: ChildCompletionStatus.failed,
          error: 'Missing lockfile entry for acme-utils.',
        );
        final cancelled = ChildCompletionEntry(
          id: 'child_completion_3',
          timestamp: _t0.add(const Duration(seconds: 45)),
          childSessionId: 'sess-child-101',
          childTitle: 'Cancelled Worker',
          sourceNodeId: 'desktop-ffi',
          status: ChildCompletionStatus.cancelled,
          detached: true,
          detachedAtEpoch: 2,
        );
        final queuedWakeup = QueuedPromptItem(
          id: 'q-wakeup-1',
          text: '[Child session sess-child-99 (node-worker-2) completed]\nDone.',
          createdAt: _t0.add(const Duration(seconds: 50)),
          sourceSessionId: 'sess-child-99',
          sourceSessionTitle: 'Integration Audit Worker',
          isChildCompletionNotification: true,
        );

        final snap = SessionSnapshot(
          id: 'sess-parent-1',
          agentProfileId: 'codex',
          workspacePath: '/repo',
          title: 'Parent Orchestrator',
          entries: <TranscriptEntry>[completed, failed, cancelled],
          queuedPrompts: <QueuedPromptItem>[queuedWakeup],
          entriesLoaded: true,
          createdAt: _t0,
          updatedAt: _t0,
        );

        db.saveSession(snap, persistQueue: true);

        final loadedSessions = db.loadAllSessions();
        expect(loadedSessions, hasLength(1));
        final reloaded = loadedSessions.single;
        expect(reloaded.queuedPrompts, hasLength(1));
        expect(
          reloaded.queuedPrompts.single.isChildCompletionNotification,
          isTrue,
        );
        expect(reloaded.queuedPrompts.single.sourceSessionId, 'sess-child-99');

        final page = db.loadSessionEntriesPage('sess-parent-1', limit: 20);
        expect(page.entries, hasLength(3));

        final rtCompleted = page.entries[0] as ChildCompletionEntry;
        expect(rtCompleted.id, 'child_completion_1');
        expect(rtCompleted.childSessionId, 'sess-child-99');
        expect(rtCompleted.childTitle, 'Integration Audit Worker');
        expect(rtCompleted.sourceNodeId, 'node-worker-2');
        expect(rtCompleted.status, ChildCompletionStatus.completed);
        expect(
          rtCompleted.summary,
          'All 14 integration checks passed with zero regressions.',
        );
        expect(rtCompleted.error, isNull);
        expect(rtCompleted.detached, isFalse);

        final rtFailed = page.entries[1] as ChildCompletionEntry;
        expect(rtFailed.childSessionId, 'sess-child-100');
        expect(rtFailed.childTitle, isNull);
        expect(rtFailed.displayTitle, 'sess-child-100');
        expect(rtFailed.status, ChildCompletionStatus.failed);
        expect(rtFailed.error, 'Missing lockfile entry for acme-utils.');

        final rtCancelled = page.entries[2] as ChildCompletionEntry;
        expect(rtCancelled.status, ChildCompletionStatus.cancelled);
        expect(rtCancelled.detached, isTrue);
        expect(rtCancelled.detachedAtEpoch, 2);

        // FTS5 indexes non-detached child_completion entries.
        final ftsHits = db.searchTranscripts('lockfile');
        expect(ftsHits, hasLength(1));
        expect(ftsHits.single.entryKind, 'child_completion');
        expect(ftsHits.single.entryId, 'child_completion_2');
      },
    );

    test(
      'HubSessionMapper.applySnapshot reuses identical ChildCompletionEntry reference when unchanged',
      () {
        final existing = ChildCompletionEntry(
          id: 'cc-1',
          timestamp: _t0,
          childSessionId: 'sess-child-1',
          childTitle: 'Audit Worker',
          sourceNodeId: 'node-worker-1',
          status: ChildCompletionStatus.completed,
          summary: 'Clean run.',
        );
        final current = SessionSnapshot(
          id: 'sess-parent-1',
          agentProfileId: 'agy',
          workspacePath: '/repo',
          entries: <TranscriptEntry>[existing],
          entriesLoaded: true,
        );

        final applied = HubSessionMapper.applySnapshot(
          current,
          <String, Object?>{
            'header': <String, Object?>{
              'id': 'sess-parent-1',
              'agentId': 'agy',
              'workspacePath': '/repo',
              'status': 'idle',
            },
            'entries': <Object?>[HubSessionMapper.entryToJson(existing)],
          },
        );
        expect(applied.state.entries, hasLength(1));
        expect(identical(applied.state.entries.single, existing), isTrue);
      },
    );

    test(
      'TranscriptExporter, in-thread search, and handoff summary handle ChildCompletionEntry',
      () {
        final entry = ChildCompletionEntry(
          id: 'cc-exp-1',
          timestamp: _t0,
          childSessionId: 'sess-child-42',
          childTitle: 'Nightly Suite',
          sourceNodeId: 'node-mac-mini',
          status: ChildCompletionStatus.completed,
          summary: 'Zero failures across 84 tests.',
        );
        final snap = SessionSnapshot(
          id: 'sess-parent-1',
          agentProfileId: 'agy',
          workspacePath: '/repo',
          entries: <TranscriptEntry>[entry],
          entriesLoaded: true,
        );

        final md = TranscriptExporter.toMarkdown(snap);
        expect(md, contains('Nightly Suite'));
        expect(md, contains('node-mac-mini'));
        expect(md, contains('Zero failures across 84 tests.'));

        final handoff = snap.buildHandoffContext();
        expect(handoff, contains('Nightly Suite'));
        expect(handoff, contains('Zero failures across 84 tests.'));

        final matches = computeInThreadMatches(snap.entries, 'Nightly Suite');
        expect(matches, hasLength(1));
        expect(matches.single.entryId, 'cc-exp-1');
      },
    );
  });

  group('ChildCompletionCapsule & TranscriptView rendering', () {
    testWidgets(
      'renders status, title fallback, resolved node name, portal navigation, and expandable summary/error',
      (tester) async {
        PolyglotSessionPortalTarget? openedTarget;
        final completedEntry = ChildCompletionEntry(
          id: 'cc-ui-1',
          timestamp: _t0,
          childSessionId: 'sess-child-99',
          childTitle: 'Integration Audit Worker',
          sourceNodeId: 'node-worker-2',
          status: ChildCompletionStatus.completed,
          summary: 'All 14 checks passed with zero regressions.',
        );
        final failedFallbackEntry = ChildCompletionEntry(
          id: 'cc-ui-2',
          timestamp: _t0,
          childSessionId: 'sess-child-long-identifier-998877',
          sourceNodeId: 'desktop-ffi',
          status: ChildCompletionStatus.failed,
          error: 'Exit code 2 in build step.',
        );
        final cancelledNoDetail = ChildCompletionEntry(
          id: 'cc-ui-3',
          timestamp: _t0,
          childSessionId: 'sess-cancel-1',
          sourceNodeId: 'node-worker-2',
          status: ChildCompletionStatus.cancelled,
        );

        await tester.pumpWidget(
          _wrapApp(
            Column(
              children: [
                ChildCompletionCapsule(
                  entry: completedEntry,
                  resolvedNodeName: 'Mac Studio',
                  onOpenSessionPortal: (t) => openedTarget = t,
                ),
                ChildCompletionCapsule(
                  entry: failedFallbackEntry,
                  resolvedNodeName: 'Workstation',
                  onOpenSessionPortal: (t) => openedTarget = t,
                ),
                ChildCompletionCapsule(
                  entry: cancelledNoDetail,
                  onOpenSessionPortal: (t) => openedTarget = t,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Child completed'), findsOneWidget);
        expect(find.text('Integration Audit Worker'), findsOneWidget);
        expect(find.text('@Mac Studio'), findsOneWidget);

        // Fallback short ID when childTitle is omitted.
        expect(find.text('Child failed'), findsOneWidget);
        expect(find.text('…998877'), findsOneWidget);
        expect(find.text('@Workstation'), findsOneWidget);

        // Cancelled entry with no summary/error hides expand toggle.
        expect(find.text('Child cancelled'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('child-completion-toggle-cc-ui-3')),
          findsNothing,
        );

        // Summary & error are collapsed by default.
        expect(
          find.text('All 14 checks passed with zero regressions.'),
          findsNothing,
        );
        expect(find.text('Exit code 2 in build step.'), findsNothing);

        // Expand summary.
        await tester.tap(
          find.byKey(const ValueKey<String>('child-completion-toggle-cc-ui-1')),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('All 14 checks passed with zero regressions.'),
          findsOneWidget,
        );

        // Expand error.
        await tester.tap(
          find.byKey(const ValueKey<String>('child-completion-toggle-cc-ui-2')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Exit code 2 in build step.'), findsOneWidget);

        // Tap portal to navigate to child session.
        await tester.tap(
          find.byKey(const ValueKey<String>('child-completion-portal-cc-ui-1')),
        );
        await tester.pump();
        expect(
          openedTarget,
          const PolyglotSessionPortalTarget(
            sessionId: 'sess-child-99',
            nodeId: 'node-worker-2',
            nodeLabel: 'Mac Studio',
            displayTitle: 'Integration Audit Worker',
          ),
        );
      },
    );

    testWidgets(
      'TranscriptView renders single ChildCompletionCapsule with resolved node name and never hides UserPromptEntry by text',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final controller = _restoredController(
          bus: bus,
          id: 'sess-parent-ui',
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u-1',
              timestamp: _t0,
              text: 'Please audit [Child session formatting] examples.',
            ),
            AssistantMessageEntry(
              id: 'a-1',
              timestamp: _t0.add(const Duration(seconds: 2)),
              text: 'Dispatched the worker.',
              isStreaming: false,
            ),
            ChildCompletionEntry(
              id: 'cc-tv-1',
              timestamp: _t0.add(const Duration(seconds: 5)),
              childSessionId: 'sess-worker-7',
              childTitle: 'Worker Seven',
              sourceNodeId: 'node-mac-1',
              status: ChildCompletionStatus.completed,
              summary: 'Benchmark improved by 18%.',
            ),
            AssistantMessageEntry(
              id: 'a-2',
              timestamp: _t0.add(const Duration(seconds: 8)),
              text: 'Worker Seven completed with an 18% improvement.',
              isStreaming: false,
            ),
          ],
        );
        addTearDown(controller.dispose);

        final composer = TextEditingController();
        final focus = FocusNode();
        addTearDown(composer.dispose);
        addTearDown(focus.dispose);

        PolyglotSessionPortalTarget? tappedPortal;

        await tester.pumpWidget(
          _wrapApp(
            TranscriptView(
              controller: controller,
              composerController: composer,
              composerFocusNode: focus,
              recentWorkspaces: const [],
              onOpenLog: () {},
              onOpenDiffInReview: (_) {},
              onRetryConnect: () {},
              resolveNodeName: (id) => id == 'node-mac-1' ? 'Mac Mini' : null,
              onOpenSessionPortal: (target) => tappedPortal = target,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Strictly one capsule rendered.
        expect(find.byType(ChildCompletionCapsule), findsOneWidget);
        expect(find.text('Worker Seven'), findsOneWidget);
        expect(find.text('@Mac Mini'), findsOneWidget);

        // UserPromptEntry containing "[Child session" text is NOT hidden by regex.
        expect(
          find.textContaining('Please audit [Child session formatting]'),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('child-completion-portal-cc-tv-1')),
        );
        await tester.pump();
        expect(tappedPortal?.sessionId, 'sess-worker-7');
        expect(tappedPortal?.nodeId, 'node-mac-1');
        expect(tappedPortal?.nodeLabel, 'Mac Mini');
      },
    );

    testWidgets(
      'PromptQueueTray renders queued child-completion wakeup cleanly without Edit action',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            PromptQueueTray(
              items: <QueuedPromptItem>[
                QueuedPromptItem(
                  id: 'q-child-1',
                  text:
                      '[Child session child-1 (node-worker-1) completed]\nFinished benchmark.',
                  createdAt: _t0,
                  sourceSessionId: 'child-1',
                  sourceSessionTitle: 'Benchmark Worker',
                  isChildCompletionNotification: true,
                ),
              ],
              isPaused: false,
              pauseReason: PromptQueuePauseReason.none,
              isBlockedByPendingPrompt: false,
              onEditItem: (_) {},
              onRemoveItem: (_) {},
              onClearAll: () {},
              onPauseQueue: () {},
              onResumeQueue: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Child update · Benchmark Worker'), findsOneWidget);
        expect(find.textContaining('[Child session'), findsNothing);
        expect(find.byTooltip('Edit queued prompt'), findsNothing);
      },
    );

    test(
      'handleShellSessionPortalNavigation treats localEngineNodeId (desktop-ffi) as local self-node only on local sessions',
      () {
        final localEvents = <String>[];
        handleShellSessionPortalNavigation(
          target: const PolyglotSessionPortalTarget(
            sessionId: 'sess_local_child',
            nodeId: 'desktop-ffi',
          ),
          hasLocalSession: (id) => id == 'sess_local_child',
          isRemoteConnected: true,
          localNodeId: 'node_desktop_paired',
          localNodeIdentity: LocalNodeIdentity(
            localEngineNodeId: 'desktop-ffi',
            pairedDeviceId: 'node_desktop_paired',
          ),
          hasRemoteNode: (id) => id == 'node_peer',
          findRemoteSessionById: (_) => null,
          onClearActiveRemoteSession: () => localEvents.add('clearRemote'),
          onSelectLocalSession: (id) => localEvents.add('local:$id'),
          onSelectRemoteSession: (n, s) => localEvents.add('remote:$n/$s'),
          onOpenTurnGraph: ([s, b]) => localEvents.add('graph:$s/$b'),
        );
        expect(localEvents, <String>['clearRemote', 'local:sess_local_child']);

        // On a remote mirror, an unrewritten legacy peer's 'desktop-ffi' must
        // NEVER be treated as our local self-node; it maps to the active peer.
        final legacyRemoteEvents = <String>[];
        handleShellSessionPortalNavigation(
          target: const PolyglotSessionPortalTarget(
            sessionId: 'sess_shared_id',
            nodeId: 'desktop-ffi',
          ),
          hasLocalSession: (id) => id == 'sess_shared_id',
          isRemoteConnected: true,
          localNodeId: 'node_desktop_paired',
          localNodeIdentity: LocalNodeIdentity(
            localEngineNodeId: 'desktop-ffi',
            pairedDeviceId: 'node_desktop_paired',
          ),
          activeRemoteSession: (
            nodeId: 'node_peer',
            sessionId: 'sess_remote_parent',
          ),
          hasRemoteNode: (id) => id == 'node_peer',
          findRemoteSessionById: (id) => id == 'sess_shared_id'
              ? (nodeId: 'node_peer', sessionId: 'sess_shared_id')
              : null,
          onClearActiveRemoteSession: () =>
              legacyRemoteEvents.add('clearRemote'),
          onSelectLocalSession: (id) => legacyRemoteEvents.add('local:$id'),
          onSelectRemoteSession: (n, s) =>
              legacyRemoteEvents.add('remote:$n/$s'),
          onOpenTurnGraph: ([s, b]) => legacyRemoteEvents.add('graph:$s/$b'),
        );
        expect(legacyRemoteEvents, <String>['remote:node_peer/sess_shared_id']);

        // On a remote mirror, tapping a child whose sourceNodeId equals our
        // paired localNodeId navigates back to the local session.
        final crossBackEvents = <String>[];
        handleShellSessionPortalNavigation(
          target: const PolyglotSessionPortalTarget(
            sessionId: 'sess_local_child',
            nodeId: 'node_desktop_paired',
          ),
          hasLocalSession: (id) => id == 'sess_local_child',
          isRemoteConnected: true,
          localNodeId: 'node_desktop_paired',
          localNodeIdentity: LocalNodeIdentity(
            localEngineNodeId: 'desktop-ffi',
            pairedDeviceId: 'node_desktop_paired',
          ),
          activeRemoteSession: (
            nodeId: 'node_peer',
            sessionId: 'sess_remote_parent',
          ),
          hasRemoteNode: (id) => id == 'node_peer',
          findRemoteSessionById: (_) => null,
          onClearActiveRemoteSession: () => crossBackEvents.add('clearRemote'),
          onSelectLocalSession: (id) => crossBackEvents.add('local:$id'),
          onSelectRemoteSession: (n, s) => crossBackEvents.add('remote:$n/$s'),
          onOpenTurnGraph: ([s, b]) => crossBackEvents.add('graph:$s/$b'),
        );
        expect(
          crossBackEvents,
          <String>['clearRemote', 'local:sess_local_child'],
        );

        // RemoteShellCoordinator.resolveNodeDisplayName never misattributes
        // 'desktop-ffi' to a local name on remote mirrors.
        final coordinator = RemoteShellCoordinator();
        addTearDown(coordinator.dispose);
        expect(
          coordinator.resolveNodeDisplayName(
            'desktop-ffi',
            isRemoteMirror: true,
          ),
          isNull,
        );
      },
    );

    test(
      'RelayHostHandler rewrites local desktop-ffi sourceNodeId on outbound subscribe, entries page, and live delta while preserving remote peers',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('pg_cc_relay_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
        );
        await settingsService.load();
        final db = PolyglotDatabase.open(p.join(tmpDir.path, 'polyglot.db'));
        addTearDown(db.close);
        final workspaceService = WorkspaceService(
          settingsService: settingsService,
        );
        final runner = const NoopProcessRunner(executablePrefix: '/bin/');
        final fakeEngine = FakeAcpdEngineBridge(autoEchoPrompt: false);
        addTearDown(fakeEngine.dispose);
        final logBuffer = LogBuffer();
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settingsService,
          database: db,
          logBuffer: logBuffer,
        )..attachAcpdEngineBridge(fakeEngine.bridge);
        addTearDown(registry.dispose);
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final localChildEntry = ChildCompletionEntry(
          id: 'cc-local-1',
          timestamp: _t0,
          childSessionId: 'sess-child-local',
          childTitle: 'Local Worker',
          sourceNodeId: 'desktop-ffi',
          status: ChildCompletionStatus.completed,
          summary: 'Local checks passed.',
        );
        final peerChildEntry = ChildCompletionEntry(
          id: 'cc-peer-1',
          timestamp: _t0.add(const Duration(seconds: 5)),
          childSessionId: 'sess-child-peer',
          childTitle: 'Remote Peer Worker',
          sourceNodeId: 'node_peer_mac',
          status: ChildCompletionStatus.failed,
          error: 'Remote step failed.',
        );
        final persistedSnap = SessionSnapshot(
          id: 'sess-parent-relay',
          agentProfileId: 'codex',
          workspacePath: '/repo',
          title: 'Parent Relay',
          entries: <TranscriptEntry>[localChildEntry, peerChildEntry],
          entriesLoaded: true,
          createdAt: _t0,
          updatedAt: _t0,
        );
        db.saveSession(persistedSnap);

        final manager = SessionManager(
          processRunner: runner,
          eventBus: bus,
          logBuffer: logBuffer,
          database: db,
          agentRegistry: registry,
          acpdEngineBridge: fakeEngine.bridge,
        )..restoreFromDatabase(lazyLoadEntries: true);
        addTearDown(manager.dispose);

        final outbound = <HubEnvelope>[];
        final handler = RelayHostHandler(
          settingsService: settingsService,
          workspaceService: workspaceService,
          agentRegistry: registry,
          getSessionManager: () => manager,
          appVersion: '0.9.0',
          isConnected: () => true,
          isRegisteredAsNode: () => true,
          getLocalNodeId: () => 'node_desktop_host',
          getLocalDeviceName: () => 'Desktop Host',
          sendEnvelope: outbound.add,
          acpdEngineBridge: fakeEngine.bridge,
        );
        addTearDown(handler.dispose);

        // 1. Cold SQLite fast-path `session.subscribe`
        await handler.handleSessionSubscribe(
          HubEnvelope(
            type: HubMessageType.sessionSubscribe,
            id: 'sub-1',
            payload: const <String, Object?>{'sessionId': 'sess-parent-relay'},
          ),
        );
        final snapEnv = outbound.lastWhere(
          (e) => e.type == HubMessageType.sessionSnapshot,
        );
        final snapEntries = (snapEnv.payload['entries']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(snapEntries[0]['sourceNodeId'], 'node_desktop_host');
        expect(snapEntries[1]['sourceNodeId'], 'node_peer_mac');

        // 2. `session.entries.page`
        await handler.handleSessionEntriesPage(
          HubEnvelope(
            type: HubMessageType.sessionEntriesPage,
            id: 'page-1',
            payload: const <String, Object?>{
              'nodeId': 'node_desktop_host',
              'sessionId': 'sess-parent-relay',
              'beforeCursor': null,
              'maxEntries': 10,
            },
          ),
        );
        final pageEnv = outbound.lastWhere((e) => e.correlationId == 'page-1');
        expect(pageEnv.type, HubMessageType.sessionEntriesPageResult);
        final pageEntries = (pageEnv.payload['entries']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(pageEntries[0]['sourceNodeId'], 'node_desktop_host');
        expect(pageEntries[1]['sourceNodeId'], 'node_peer_mac');

        // 3. Live Rust `session.delta` (`entry_append`)
        fakeEngine.emit(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': generateHubMessageId(),
          'type': HubMessageType.sessionDelta,
          'payload': <String, Object?>{
            'sessionId': 'sess-parent-relay',
            'seq': 42,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'type': 'child_completion',
                  'id': 'cc-live-local',
                  'timestamp': _t0.toIso8601String(),
                  'childSessionId': 'sess-child-live',
                  'childTitle': 'Live Local Child',
                  'sourceNodeId': 'desktop-ffi',
                  'status': 'completed',
                  'summary': 'Live done.',
                },
              },
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'type': 'child_completion',
                  'id': 'cc-live-peer',
                  'timestamp': _t0.toIso8601String(),
                  'childSessionId': 'sess-child-live-peer',
                  'childTitle': 'Live Peer Child',
                  'sourceNodeId': 'node_peer_mac',
                  'status': 'cancelled',
                },
              },
            ],
          },
        });
        await Future<void>.delayed(Duration.zero);

        final deltaEnv = outbound.lastWhere(
          (e) => e.type == HubMessageType.sessionDelta,
        );
        final ops = (deltaEnv.payload['ops']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(
          (ops[0]['entry']! as Map<String, Object?>)['sourceNodeId'],
          'node_desktop_host',
        );
        expect(
          (ops[1]['entry']! as Map<String, Object?>)['sourceNodeId'],
          'node_peer_mac',
        );
      },
    );

    testWidgets(
      'TranscriptView with completed ChildCompletionCapsule stays overflow-free at 360x792 both collapsed and expanded',
      (tester) async {
        tester.view.physicalSize = const Size(360, 792);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final longEntry = ChildCompletionEntry(
          id: 'cc-narrow-1',
          timestamp: _t0,
          childSessionId: 'sess-very-long-child-session-identifier-123456',
          childTitle:
              'Extremely Long Delegated Cross-Device Worker Session Title That Should Ellipsize Cleanly',
          sourceNodeId: 'node-super-long-remote-workstation-name-01',
          status: ChildCompletionStatus.completed,
          summary:
              'All 42 cross-device verification checks completed cleanly with zero layout regressions.',
        );
        final controller = _restoredController(
          bus: bus,
          id: 'sess-narrow-parent',
          entries: <TranscriptEntry>[longEntry],
        );
        addTearDown(controller.dispose);

        final composer = TextEditingController();
        final focus = FocusNode();
        addTearDown(composer.dispose);
        addTearDown(focus.dispose);

        await tester.pumpWidget(
          _wrapApp(
            TranscriptView(
              controller: controller,
              composerController: composer,
              composerFocusNode: focus,
              recentWorkspaces: const [],
              onOpenLog: () {},
              onOpenDiffInReview: (_) {},
              onRetryConnect: () {},
              resolveNodeName: (_) =>
                  'Very Long Workstation Device Name On LAN',
              onOpenSessionPortal: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(ChildCompletionCapsule), findsOneWidget);
        expect(find.text('Summary'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('child-completion-toggle-cc-narrow-1')),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Hide summary'), findsOneWidget);
        expect(
          find.textContaining('All 42 cross-device verification checks'),
          findsOneWidget,
        );
      },
    );
  });
}
