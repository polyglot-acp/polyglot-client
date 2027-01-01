import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/acpd_engine_bridge.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/desktop_knowledge_distillation_adapter.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/hooks/recent_session_digest_hook.dart';
import 'package:polyglot/session/hub_catalog_mapper.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/remote_catalog_state.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/session_manager.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/session/turn_graph_layout.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/subagents/subagents_tab.dart';
import 'package:polyglot_core/polyglot_core.dart' as hub;

import 'helpers/test_fakes.dart';

void main() {
  group('Subagent Hub v1 mapping & mainline isolation', () {
    test('maps subagent entries, subagents_replace delta, and isolates mainline + TurnGraph', () {
      final now = DateTime.utc(2026, 12, 31, 16, 0, 0);
      final base = SessionSnapshot(
        id: 'sess-sub-1',
        agentProfileId: 'agy',
        workspacePath: '/workspace',
        entries: <TranscriptEntry>[
          UserPromptEntry(id: 'u1', timestamp: now, text: 'Run parallel review'),
        ],
      );

      final snapResult = HubSessionMapper.applySnapshot(base, <String, Object?>{
        'header': <String, Object?>{
          'id': 'sess-sub-1',
          'agentId': 'agy',
          'workspacePath': '/workspace',
          'status': 'running',
        },
        'entries': <Object?>[
          <String, Object?>{
            'type': 'user_prompt',
            'id': 'u1',
            'timestamp': now.toIso8601String(),
            'text': 'Run parallel review',
          },
          <String, Object?>{
            'type': 'assistant_message',
            'id': 'a1',
            'timestamp': now.toIso8601String(),
            'text': 'Mainline answer stays intact.',
            'isStreaming': false,
          },
          <String, Object?>{
            'type': 'tool_call',
            'id': 'tc_sub_1',
            'timestamp': now.toIso8601String(),
            'toolCallId': '2b7b9664-cf50-4ec7-8a3b-0a9db694062c:call_1',
            'title': 'Read file',
            'kind': 'read',
            'status': 'completed',
            'subagentId': '2b7b9664-cf50-4ec7-8a3b-0a9db694062c',
          },
          <String, Object?>{
            'type': 'assistant_message',
            'id': 'a_sub_1',
            'timestamp': now.toIso8601String(),
            'text': 'Subagent report',
            'isStreaming': false,
            'subagentId': '2b7b9664-cf50-4ec7-8a3b-0a9db694062c',
          },
        ],
        'subagents': <Object?>[
          <String, Object?>{
            'id': '2b7b9664-cf50-4ec7-8a3b-0a9db694062c',
            'title': 'Research',
            'status': 'running',
            'entryCount': 2,
          },
        ],
      });

      final state = snapResult.state;
      expect(state.subagents, hasLength(1));
      expect(state.subagents.first.status, SubagentStatus.running);
      expect(state.activeSubagents, hasLength(1));

      // Mainline transcript and TurnGraph exclude subagent entries.
      expect(
        state.activeMainlineEntries.map((e) => e.id).toList(),
        equals(<String>['u1', 'a1']),
      );
      expect(
        state
            .entriesForSubagent('2b7b9664-cf50-4ec7-8a3b-0a9db694062c')
            .map((e) => e.id)
            .toList(),
        equals(<String>['tc_sub_1', 'a_sub_1']),
      );

      final graph = computeTurnGraphLayout(state);
      expect(
        graph.nodes.map((n) => n.entryId).whereType<String>().toList(),
        equals(<String>['u1', 'a1']),
      );

      // Apply subagents_replace delta settling the subagent.
      final deltaResult = HubSessionMapper.applyDeltaOps(state, <Map<String, Object?>>[
        <String, Object?>{
          'op': 'subagents_replace',
          'subagents': <Object?>[
            <String, Object?>{
              'id': '2b7b9664-cf50-4ec7-8a3b-0a9db694062c',
              'title': 'Research',
              'status': 'completed',
              'entryCount': 2,
            },
          ],
        },
      ]);
      expect(deltaResult.shouldPersistNow, isTrue);
      expect(deltaResult.state.subagents.single.status, SubagentStatus.completed);
      expect(deltaResult.state.activeSubagents, isEmpty);
    });

    test('HubCatalogMapper preserves subagentId across tool_call_patch, resync carryover, detail load, and empty snapshot clearing', () {
      final metaOut = <String, RemoteCatalogEntryMeta>{};
      final catalogTool = hub.ToolCallCatalogEntry(
        id: 'tc_cat_1',
        seq: 1,
        timestamp: '2026-12-31T16:00:00Z',
        toolCallId: 'call_sub_1',
        title: 'Read README',
        kind: hub.ToolCallKind.read,
        status: 'in_progress',
        durationMs: 12,
        changedFiles: const <hub.ToolFileChangeSummary>[],
        details: const <hub.DetailPartSummary>[],
        detailTag: 'live:1',
        subagentId: 'sub-abc',
      );
      final native = HubCatalogMapper.catalogEntryToNative(
        catalogTool,
        metaOut: metaOut,
        proseReassemblers: <String, hub.TextSliceReassembler>{},
      );
      expect(metaOut['tc_cat_1'], isNotNull);
      expect(native, isA<ToolCallEntry>());
      expect(native.subagentId, 'sub-abc');

      // 1. tool_call_patch must preserve subagentId (P0-1 regression).
      final base = SessionSnapshot(
        id: 'sess-cat-1',
        agentProfileId: 'agy',
        workspacePath: '/workspace',
        entries: <TranscriptEntry>[native],
        subagents: const <SubagentRecord>[
          SubagentRecord(
            id: 'sub-abc',
            title: 'Research',
            status: SubagentStatus.running,
            entryCount: 1,
          ),
        ],
      );
      final patched = HubCatalogMapper.applyCatalogDelta(
        base,
        const hub.CatalogSessionDelta(
          sessionId: 'sess-cat-1',
          seq: 2,
          ops: <Map<String, Object?>>[
            <String, Object?>{
              'op': 'tool_call_patch',
              'entryId': 'tc_cat_1',
              'toolCallId': 'call_sub_1',
              'status': 'completed',
              'detailTag': 'sha256:abcd',
            },
          ],
        ),
        profile: const AgentProfile(id: 'agy', name: 'Antigravity', command: 'agy'),
        proseReassemblers: <String, hub.TextSliceReassembler>{},
        isConnected: true,
      );
      expect(patched.state.entries.single.subagentId, 'sub-abc');
      expect(patched.state.activeMainlineEntries, isEmpty);

      // 2. applyReassembledEntryDetail must preserve subagentId (P0-1 regression).
      final reassembler = hub.EntryDetailReassembler()..applyPage(
          const hub.SessionEntryDetailResult(
            sessionId: 'sess-cat-1',
            target: hub.EntryDetailTarget(entryId: 'tc_cat_1'),
            detailTag: 'sha256:abcd',
            notModified: false,
            resetToStart: true,
            items: <hub.DetailPageItem>[
              hub.ToolOutputDetailItem(
                partIndex: 0,
                partGeneration: 'sha256:abcd',
                replaced: false,
                origin: hub.ToolOutputOrigin.contentText,
                encoding: hub.DetailTextEncoding.text,
                data: 'done',
                slice: hub.TextByteSlice(
                  offsetBytes: 0,
                  lengthBytes: 4,
                  totalBytes: 4,
                  isComplete: true,
                ),
              ),
            ],
            hasMore: false,
            nextCursor: null,
          ),
        );
      final detailed = HubCatalogMapper.applyReassembledEntryDetail(
        patched.state,
        entryId: 'tc_cat_1',
        reassembler: reassembler,
        isLoading: false,
      );
      expect(detailed.entries.single.subagentId, 'sub-abc');
      expect(detailed.activeMainlineEntries, isEmpty);

      // 3. Authoritative empty snapshot must clear stale subagents (P0-5 regression).
      final cleared = HubCatalogMapper.applyCatalogSnapshot(
        detailed,
        const hub.CatalogSessionSnapshot(
          header: <String, Object?>{'id': 'sess-cat-1', 'agentId': 'agy'},
          seq: 3,
          entries: <hub.CatalogEntry>[],
          totalEntryCount: 0,
          hasMoreBefore: false,
          nextBeforeCursor: null,
          pendingApprovalIds: <String>[],
        ),
        profile: const AgentProfile(id: 'agy', name: 'Antigravity', command: 'agy'),
        proseReassemblers: <String, hub.TextSliceReassembler>{},
        isConnected: true,
      );
      expect(cleared.subagents, isEmpty);
    });

    test('HubSessionMapper settles running subagents on error and preserves explicit running subagent entries on mainline idle', () {
      final now = DateTime.utc(2026, 12, 31, 16, 20, 0);
      final base = SessionSnapshot(
        id: 'sess-settle',
        agentProfileId: 'agy',
        workspacePath: '/workspace',
        status: SessionStatus.running,
        entries: <TranscriptEntry>[
          AssistantMessageEntry(
            id: 'main-open',
            timestamp: now,
            text: 'main',
            isStreaming: true,
          ),
          AssistantMessageEntry(
            id: 'sub-open',
            timestamp: now,
            text: 'sub running',
            isStreaming: true,
            subagentId: 'sub-running-1',
          ),
        ],
        subagents: const <SubagentRecord>[
          SubagentRecord(
            id: 'sub-running-1',
            title: 'Background worker',
            status: SubagentStatus.running,
            entryCount: 1,
          ),
        ],
      );

      // Mainline idle must NOT forcibly finalize open entries of a still-running subagent.
      final idleRes = HubSessionMapper.applyDeltaOps(base, const <Map<String, Object?>>[
        <String, Object?>{
          'op': 'status_update',
          'status': 'idle',
          'activityState': 'done',
        },
      ]);
      final mainAfterIdle = idleRes.state.entries.first as AssistantMessageEntry;
      final subAfterIdle = idleRes.state.entries.last as AssistantMessageEntry;
      expect(mainAfterIdle.isStreaming, isFalse);
      expect(subAfterIdle.isStreaming, isTrue);
      expect(idleRes.state.subagents.single.status, SubagentStatus.running);

      // Session error must settle running subagents to failed (unblocking idle reap).
      final errRes = HubSessionMapper.applyDeltaOps(idleRes.state, const <Map<String, Object?>>[
        <String, Object?>{
          'op': 'status_update',
          'status': 'error',
          'activityState': 'error',
          'detail': 'process crashed',
        },
      ]);
      expect(errRes.state.subagents.single.status, SubagentStatus.failed);
      expect(errRes.state.activeSubagents, isEmpty);
      expect((errRes.state.entries.last as AssistantMessageEntry).isStreaming, isFalse);
    });

    test('buildHandoffContext and FTS5 search exclude subagent assistant messages', () {
      final db = PolyglotDatabase.inMemory();
      addTearDown(db.close);
      final now = DateTime.utc(2026, 12, 31, 16, 25, 0);
      final snap = SessionSnapshot(
        id: 'sess-fts-sub',
        agentProfileId: 'agy',
        workspacePath: '/workspace',
        entries: <TranscriptEntry>[
          UserPromptEntry(id: 'u1', timestamp: now, text: 'hello mainline'),
          AssistantMessageEntry(
            id: 'a-main',
            timestamp: now,
            text: 'visible mainline answer',
            isStreaming: false,
          ),
          AssistantMessageEntry(
            id: 'a-sub',
            timestamp: now,
            text: 'secret_subagent_token_xyz',
            isStreaming: false,
            subagentId: 'sub-1',
          ),
        ],
      );

      final handoff = snap.buildHandoffContext();
      expect(handoff, contains('visible mainline answer'));
      expect(handoff, isNot(contains('secret_subagent_token_xyz')));

      db.saveSession(snap);
      final hits = db.searchTranscripts('secret_subagent_token_xyz');
      expect(hits, isEmpty);
    });

    test('PolyglotDatabase persists subagents + entry subagentId and settles orphaned running on cold restore', () {
      final tmp = Directory.systemTemp.createTempSync('polyglot_subagent_db_');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final dbPath = '${tmp.path}${Platform.pathSeparator}test.db';
      final db = PolyglotDatabase.open(dbPath);
      addTearDown(db.close);

      final now = DateTime.utc(2026, 12, 31, 16, 10, 0);
      final snap = SessionSnapshot(
        id: 'sess-db-sub',
        agentProfileId: 'agy',
        workspacePath: '/workspace',
        entries: <TranscriptEntry>[
          UserPromptEntry(id: 'u1', timestamp: now, text: 'hello'),
          ToolCallEntry(
            id: 'tc1',
            timestamp: now,
            toolCallId: 'sub-1:call_1',
            title: 'Read file',
            status: ToolCallStatus.completed,
            subagentId: 'sub-1',
          ),
        ],
        subagents: const <SubagentRecord>[
          SubagentRecord(
            id: 'sub-1',
            title: 'Auditor',
            status: SubagentStatus.running,
            entryCount: 1,
          ),
        ],
      );
      db.saveSession(snap);

      final loaded = db.loadAllSessions().where((s) => s.id == 'sess-db-sub').firstOrNull;
      expect(loaded, isNotNull);
      expect(loaded!.subagents, hasLength(1));
      expect(loaded.subagents.first.id, 'sub-1');
      expect(loaded.subagents.first.status, SubagentStatus.cancelled);
      final loadedTool = loaded.entries.whereType<ToolCallEntry>().single;
      expect(loadedTool.subagentId, 'sub-1');
      expect(
        loaded.activeMainlineEntries.map((TranscriptEntry e) => e.id).toList(),
        <String>['u1'],
      );
    });
  });

  group('SubagentsTab widget (Plan B)', () {
    testWidgets('renders subagent selector pills and isolated filtered entries', (
      WidgetTester tester,
    ) async {
      final now = DateTime.utc(2026, 12, 31, 16, 15, 0);
      final subagents = const <SubagentRecord>[
        SubagentRecord(
          id: 'sub-1',
          title: 'Codebase Researcher',
          status: SubagentStatus.completed,
          entryCount: 1,
        ),
        SubagentRecord(
          id: 'sub-2',
          title: 'Protocol Auditor',
          status: SubagentStatus.running,
          entryCount: 1,
        ),
      ];
      final entries = <TranscriptEntry>[
        AssistantMessageEntry(
          id: 'main-1',
          timestamp: now,
          text: 'Mainline text must not appear here',
          isStreaming: false,
        ),
        ToolCallEntry(
          id: 'sub1-tc',
          timestamp: now,
          toolCallId: 'sub-1:call_1',
          title: 'Read architecture.md',
          status: ToolCallStatus.completed,
          subagentId: 'sub-1',
        ),
        AssistantMessageEntry(
          id: 'sub2-msg',
          timestamp: now,
          text: 'Auditing diff findings',
          isStreaming: false,
          subagentId: 'sub-2',
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: SizedBox(
              width: 420,
              height: 600,
              child: SubagentsTab(
                subagents: subagents,
                entries: entries,
                workspacePath: '/workspace',
              ),
            ),
          ),
        ),
      );

      // Default picks the running subagent (`sub-2`).
      expect(find.text('Protocol Auditor'), findsWidgets);
      expect(find.text('Auditing diff findings'), findsOneWidget);
      expect(find.text('Mainline text must not appear here'), findsNothing);

      // Switching pill selects `sub-1` and displays its tool call.
      await tester.tap(find.text('Codebase Researcher'));
      await tester.pump();
      expect(find.text('Read architecture.md'), findsOneWidget);
      expect(find.text('Auditing diff findings'), findsNothing);
    });

    testWidgets(
      'auto-hydrates older persisted subagent entries when cold-restored tail window omits them',
      (WidgetTester tester) async {
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);
        final t0 = DateTime.utc(2027, 1, 1, 1, 0, 0);

        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u-old', timestamp: t0, text: 'Initial prompt'),
          ToolCallEntry(
            id: 'sub-old-tool',
            timestamp: t0.add(const Duration(seconds: 1)),
            toolCallId: 'sub-early:call_1',
            title: 'Inspect early audit artifact',
            status: ToolCallStatus.completed,
            subagentId: 'sub-early',
          ),
        ];
        // Push more than `defaultLocalTailPageLimit` (80) later mainline entries
        // so tail-only cold hydration excludes `sub-old-tool`.
        for (var i = 0; i < SessionController.defaultLocalTailPageLimit + 5; i++) {
          entries.add(
            AssistantMessageEntry(
              id: 'm-$i',
              timestamp: t0.add(Duration(seconds: 2 + i)),
              text: 'Mainline update $i',
              isStreaming: false,
            ),
          );
        }

        final persisted = SessionSnapshot(
          id: 'sess-cold-sub',
          agentProfileId: 'agy',
          workspacePath: '/workspace',
          entries: entries,
          subagents: const <SubagentRecord>[
            SubagentRecord(
              id: 'sub-early',
              title: 'Early Auditor',
              status: SubagentStatus.completed,
              entryCount: 1,
            ),
          ],
          updatedAt: t0.add(const Duration(minutes: 5)),
        );
        db.saveSession(persisted);

        final manager = SessionManager(
          processRunner: const NoopProcessRunner(),
          eventBus: AgentStateEventBus(),
          database: db,
        );
        addTearDown(manager.dispose);
        manager.restoreFromDatabase(lazyLoadEntries: true);
        manager.selectSession('sess-cold-sub');
        final controller = manager.sessionById('sess-cold-sub')!;
        expect(controller.state.hasMoreBefore, isTrue);
        expect(
          controller.state.entriesForSubagent('sub-early'),
          isEmpty,
          reason:
              'tail-only load should initially exclude the early subagent tool',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: controller,
                builder: (context, _) => SizedBox(
                  width: 420,
                  height: 600,
                  child: SubagentsTab(
                    session: controller,
                    subagents: controller.state.subagents,
                    entries: controller.state.entries,
                    workspacePath: controller.state.workspacePath,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(controller.state.hasMoreBefore, isFalse);
        expect(find.text('Inspect early audit artifact'), findsOneWidget);
      },
    );
  });

  group('Adjacent mainline read-path isolation', () {
    test(
      'readSession(mainline), searchSessions(mainline), distillation excerpt, and recent digest exclude subagent entries',
      () async {
        final tempRoot = await Directory.systemTemp.createTemp(
          'polyglot_subagent_isolation_',
        );
        addTearDown(() async {
          if (tempRoot.existsSync()) {
            await tempRoot.delete(recursive: true);
          }
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tempRoot.path, 'settings.json')),
        );
        await settingsService.load();
        final workspaceService = WorkspaceService(
          settingsService: settingsService,
        );
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);
        final agentRegistry = AgentRegistry(
          processRunner: const NoopProcessRunner(),
          settingsService: settingsService,
          database: db,
        );
        final eventBus = AgentStateEventBus();
        late SessionManager sessionManager;
        final apiService = PolyglotLocalApiService(
          workspaceService: workspaceService,
          settingsService: settingsService,
          agentRegistry: agentRegistry,
          getSessionManager: () => sessionManager,
          appVersionOverride: '1.0.0-test',
        );
        sessionManager = SessionManager(
          processRunner: const NoopProcessRunner(),
          eventBus: eventBus,
          database: db,
          agentRegistry: agentRegistry,
        );
        addTearDown(() async {
          sessionManager.dispose();
        });

        final now = DateTime.utc(2027, 1, 1, 3, 0, 0);
        final snapshot = SessionSnapshot(
          id: 'sess-mainline-guard',
          title: 'Mainline Guard Session',
          agentProfileId: 'agy',
          workspacePath: '/workspace/demo-app',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: now, text: 'Audit PLG-23'),
            AssistantMessageEntry(
              id: 'm1',
              timestamp: now.add(const Duration(seconds: 1)),
              text: 'Parent mainline summary token_main_42',
              isStreaming: false,
            ),
            ToolCallEntry(
              id: 'sub-tc-1',
              timestamp: now.add(const Duration(seconds: 2)),
              toolCallId: 'sub-1:call_1',
              title: 'Subagent hidden tool token_sub_tool_99',
              status: ToolCallStatus.completed,
              subagentId: 'sub-1',
            ),
            AssistantMessageEntry(
              id: 'sub-msg-1',
              timestamp: now.add(const Duration(seconds: 3)),
              text: 'Subagent internal draft token_sub_msg_88',
              isStreaming: false,
              subagentId: 'sub-1',
            ),
          ],
          subagents: const <SubagentRecord>[
            SubagentRecord(
              id: 'sub-1',
              title: 'PLG-23 Auditor',
              status: SubagentStatus.completed,
              entryCount: 2,
            ),
          ],
          updatedAt: now.add(const Duration(seconds: 4)),
        );
        db.saveSession(snapshot);
        sessionManager.restoreFromDatabase();
        sessionManager.selectSession('sess-mainline-guard');

        // 1. `polyglot_read_session(scope: 'mainline')` excludes subagent entries.
        final readRes = await apiService.readSession(
          sessionId: 'sess-mainline-guard',
          scope: 'mainline',
        );
        expect(readRes.statusCode, HttpStatus.ok);
        final readEntries = (readRes.body['entries'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(
          readEntries.map((e) => e['id']).toList(),
          <String>['u1', 'm1'],
        );

        // 2. `SessionManager.searchSessions(scope: 'mainline')` excludes subagent text.
        expect(
          sessionManager.searchSessions(
            'token_sub_msg_88',
            scope: 'mainline',
          ),
          isEmpty,
        );
        expect(
          sessionManager.searchSessions(
            'token_main_42',
            scope: 'mainline',
          ),
          hasLength(1),
        );

        // 3. `DesktopKnowledgeDistillationAdapter.loadBoundedTranscriptExcerpt` excludes subagent text.
        final fakeBridge = AcpdEngineBridge.custom(
          events: const Stream<Map<String, Object?>>.empty(),
          sendEnvelope: (_) => true,
        );
        addTearDown(fakeBridge.dispose);
        final distillationAdapter = DesktopKnowledgeDistillationAdapter(
          acpdEngineBridge: fakeBridge,
          getSessionManager: () => sessionManager,
          database: db,
          agentRegistry: agentRegistry,
          scratchWorkspacePath: p.join(tempRoot.path, 'scratch_workspace'),
        );
        final excerpt = await distillationAdapter.loadBoundedTranscriptExcerpt(
          'sess-mainline-guard',
          maxChars: 4000,
        );
        expect(excerpt, contains('token_main_42'));
        expect(excerpt, isNot(contains('token_sub_msg_88')));

        // 4. `RecentSessionDigestHookPlugin.loadRecentSessionsFromDatabase` ignores subagent reply.
        final digests =
            RecentSessionDigestHookPlugin.loadRecentSessionsFromDatabase(
          db,
          excludeSessionId: 'other-session',
          workspacePath: '/workspace/demo-app',
        );
        expect(digests, hasLength(1));
        expect(digests.single.lastAssistantSnippet, contains('token_main_42'));
        expect(
          digests.single.lastAssistantSnippet,
          isNot(contains('token_sub_msg_88')),
        );
      },
    );
  });
}
