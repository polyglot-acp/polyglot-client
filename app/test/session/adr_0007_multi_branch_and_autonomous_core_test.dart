import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/polyglot_local_api_server.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
import 'package:polyglot/services/relay/relay_mirror_store.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_exporter.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/session/turn_graph_layout.dart';

final class _NoopProcessRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => '/bin/$command';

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
  }) => throw UnsupportedError('Not used in unit tests');
}

AgentProfile _codexProfile() => const AgentProfile(
  id: 'codex',
  name: 'Codex',
  command: 'codex-acp',
  providerKind: AgentProviderKind.codex,
);

void main() {
  final t0 = DateTime.utc(2026, 12, 17, 1, 0, 0);

  group('ADR 0007 Wave 1 Core — Settings, Multi-Branch, Isolation, MCP & Relay', () {
    test(
      'AppSettings and SettingsService round-trip 1-round dispatch, default return policy, and autonomous branching',
      () async {
        final dir = Directory.systemTemp.createTempSync('polyglot_settings_br_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final store = JsonStore(filePath: p.join(dir.path, 'settings.json'));
        final service = SettingsService(store: store);
        await service.load();

        // Verify ADR 0007 defaults.
        expect(service.settings.broadcastSingleRoundDefault, isTrue);
        expect(
          service.settings.defaultBranchReturnPolicy,
          BranchReturnPolicy.direct,
        );
        expect(service.settings.agentAutonomousBranchingEnabled, isTrue);

        // Mutate & persist.
        await service.setBroadcastSingleRoundDefault(false);
        await service.setDefaultBranchReturnPolicy(
          BranchReturnPolicy.agentDecided,
        );
        await service.setAgentAutonomousBranchingEnabled(false);

        // Reload fresh instance from disk.
        final reloaded = SettingsService(store: store);
        await reloaded.load();
        expect(reloaded.settings.broadcastSingleRoundDefault, isFalse);
        expect(
          reloaded.settings.defaultBranchReturnPolicy,
          BranchReturnPolicy.agentDecided,
        );
        expect(reloaded.settings.agentAutonomousBranchingEnabled, isFalse);
      },
    );

    test(
      'SessionController supports additive multi-branch landBranches, orphan-free multi-sibling switchAdopted, short multi-turn land without RangeError, and non-empty forkBranch',
      () async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final snapshot = SessionSnapshot(
          id: 'sess-multi-land',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'Compare designs'),
            AssistantMessageEntry(
              id: 'b1-a1',
              timestamp: t0.add(const Duration(seconds: 1)),
              text: 'Codex turn 1 reply',
              isStreaming: false,
              agentId: 'codex',
              branchId: 'br-1',
            ),
            AssistantMessageEntry(
              id: 'b1-a2',
              timestamp: t0.add(const Duration(seconds: 2)),
              text: 'Short turn 2 reply',
              isStreaming: false,
              agentId: 'codex',
              branchId: 'br-1',
            ),
            AssistantMessageEntry(
              id: 'b2-a1',
              timestamp: t0.add(const Duration(seconds: 3)),
              text: 'Agy single-turn reply',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-2',
            ),
            AssistantMessageEntry(
              id: 'b3-a1',
              timestamp: t0.add(const Duration(seconds: 4)),
              text: 'Grok third option',
              isStreaming: false,
              agentId: 'grok',
              branchId: 'br-3',
            ),
          ],
          entriesLoaded: true,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-1',
              anchorEntryId: 'u1',
              agentProfileId: 'codex',
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-2',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-3',
              anchorEntryId: 'u1',
              agentProfileId: 'grok',
              createdAt: t0,
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );

        final ctrl = SessionController.restored(
          snapshot: snapshot,
          profile: _codexProfile(),
          processRunner: _NoopProcessRunner(),
          eventBus: bus,
        );
        addTearDown(ctrl.dispose);

        // 1. Multi-branch additive batch land (br-1 has 2 replies, short text < 2000 chars:
        //    must NOT throw RangeError and must NOT append spurious ellipsis).
        final batch = await ctrl.landBranches(
          branchIds: const <String>['br-1', 'br-2'],
          disposeUpstream: false,
        );
        expect(batch, isNotNull);
        expect(batch!.items, hasLength(2));
        expect(batch.items[0].branchId, 'br-1');
        expect(batch.items[1].branchId, 'br-2');

        final landedEntries = ctrl.state.activeMainlineEntries
            .whereType<AssistantMessageEntry>()
            .where((e) => e.summaryOfBranchId != null)
            .toList(growable: false);
        expect(landedEntries, hasLength(2));
        expect(landedEntries[0].text, 'Short turn 2 reply');
        expect(landedEntries[0].landedBy, BranchLandedBy.user);
        expect(landedEntries[1].text, 'Agy single-turn reply');

        // 2. Switching adopted to br-3 when BOTH br-1 and br-2 are landed must detach
        //    the 2nd sibling's mainline entry (zero orphan ghost entries!) and bump epoch.
        final prevEpoch = ctrl.state.mainlineEpoch;
        final sw = await ctrl.landBranch(
          branchId: 'br-3',
          switchAdopted: true,
          disposeUpstream: false,
        );
        expect(sw, isNotNull);
        expect(ctrl.state.mainlineEpoch, greaterThan(prevEpoch));
        final activeLandedAfterSwitch = ctrl.state.activeMainlineEntries
            .whereType<AssistantMessageEntry>()
            .where((e) => e.summaryOfBranchId != null)
            .toList(growable: false);
        expect(activeLandedAfterSwitch, hasLength(1));
        expect(activeLandedAfterSwitch.single.summaryOfBranchId, 'br-3');
        expect(
          ctrl.state.sideBranches
              .firstWhere((b) => b.branchId == 'br-1')
              .status,
          SideBranchStatus.active,
        );
        expect(
          ctrl.state.sideBranches
              .firstWhere((b) => b.branchId == 'br-2')
              .status,
          SideBranchStatus.active,
        );

        // 3. forkBranch without prompt must NOT append an empty UserPromptEntry.
        final beforeEntries = ctrl.state.entries.length;
        final forked = await ctrl.forkBranch(
          anchorEntryId: 'u1',
          agentProfileId: 'agy',
          title: 'Clean Fork',
        );
        expect(forked, isNotNull);
        expect(ctrl.state.entries.length, beforeEntries);
        expect(
          ctrl.state.entries.any(
            (e) => e is UserPromptEntry && e.branchId == forked!.branchId,
          ),
          isFalse,
        );
      },
    );

    test(
      'HubSessionMapper._settleOpenEntries never settles active parallel side-branch streaming entries on mainline idle, and preserves landed status on undo_reset',
      () {
        final initial = SessionSnapshot(
          id: 'sess-mapper-iso',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          status: SessionStatus.running,
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'Main turn'),
            AssistantMessageEntry(
              id: 'm-stream',
              timestamp: t0,
              text: 'Main streaming',
              isStreaming: true,
              agentId: 'codex',
            ),
            AssistantMessageEntry(
              id: 'br-stream',
              timestamp: t0,
              text: 'Branch streaming',
              isStreaming: true,
              agentId: 'agy',
              branchId: 'br-agy',
            ),
            ThoughtEntry(
              id: 'br-thought',
              timestamp: t0,
              startedAt: t0,
              text: 'Branch thinking',
              branchId: 'br-agy',
            ),
            ToolCallEntry(
              id: 'br-tool',
              timestamp: t0,
              toolCallId: 'tc-br-1',
              title: 'Inspect file',
              status: ToolCallStatus.inProgress,
              branchId: 'br-agy',
            ),
          ],
          entriesLoaded: true,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-agy',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              createdAt: t0,
            ),
          ],
          branchHandles: const <BranchHandle>[
            BranchHandle(
              branchId: 'main',
              agentProfileId: 'codex',
              acpSessionId: 'acp-main-0',
              mainlineEpoch: 0,
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );

        final settled = HubSessionMapper.applyDeltaOps(initial, const [
          {'op': 'status_update', 'status': 'idle'},
        ], now: t0.add(const Duration(seconds: 5)));

        // Mainline entry settled; side-branch entries untouched!
        final mainMsg = settled.state.entries
            .whereType<AssistantMessageEntry>()
            .firstWhere((e) => e.id == 'm-stream');
        final brMsg = settled.state.entries
            .whereType<AssistantMessageEntry>()
            .firstWhere((e) => e.id == 'br-stream');
        final brThought = settled.state.entries
            .whereType<ThoughtEntry>()
            .firstWhere((e) => e.id == 'br-thought');
        final brTool = settled.state.entries
            .whereType<ToolCallEntry>()
            .firstWhere((e) => e.id == 'br-tool');

        expect(mainMsg.isStreaming, isFalse);
        expect(brMsg.isStreaming, isTrue);
        expect(brThought.isCompleted, isFalse);
        expect(brTool.status, ToolCallStatus.inProgress);

        // mainline_reset invalidates prior-epoch branchHandles; undo preserves landed status.
        final withLanded = settled.state.copyWith(
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-agy',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              status: SideBranchStatus.landed,
              summaryEntryId: 'land-1',
              createdAt: t0,
            ),
          ],
        );
        final afterReset = HubSessionMapper.applyDeltaOps(withLanded, const [
          {
            'op': 'mainline_reset',
            'mainlineEpoch': 1,
            'detachedEntryIds': ['m-stream'],
            'detachedBranchIds': ['br-agy'],
          },
        ]);
        expect(afterReset.state.branchHandles.single.status, BranchHandleStatus.invalidated);
        expect(afterReset.state.sideBranches.single.status, SideBranchStatus.detached);

        final afterUndo = HubSessionMapper.applyDeltaOps(afterReset.state, const [
          {
            'op': 'mainline_undo_reset',
            'mainlineEpoch': 0,
            'restoredEntryIds': ['m-stream'],
            'restoredBranchIds': ['br-agy'],
          },
        ]);
        expect(afterUndo.state.sideBranches.single.status, SideBranchStatus.landed);

        // applySnapshot detects in-place SideBranch title edit with same list length.
        final snapRes = HubSessionMapper.applySnapshot(afterUndo.state, <String, Object?>{
          'header': <String, Object?>{
            'id': 'sess-mapper-iso',
            'agentId': 'codex',
            'workspacePath': '/tmp/acme/demo-app',
            'status': 'idle',
            'mainlineEpoch': 0,
          },
          'entries': afterUndo.state.entries
              .map(HubSessionMapper.entryToJson)
              .toList(growable: false),
          'sideBranches': <Object?>[
            afterUndo.state.sideBranches.single
                .copyWith(title: 'Updated Title')
                .toJson(),
          ],
          'branchHandles': afterUndo.state.branchHandles
              .map((h) => h.toJson())
              .toList(growable: false),
        });
        expect(snapRes.shouldPersistNow, isTrue);
        expect(snapRes.state.sideBranches.single.title, 'Updated Title');
      },
    );

    test(
      'Mainline isolation excludes detached and side-branch entries from handoffs, diffs, touchedFiles, isMultiModelThread, displayTitle, and Markdown export',
      () {
        final snapshot = SessionSnapshot(
          id: 'sess-iso',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u-detached',
              timestamp: t0,
              text: 'DETACHED_TITLE_LEAK',
              detached: true,
              detachedAtEpoch: 1,
            ),
            UserPromptEntry(
              id: 'u-branch',
              timestamp: t0,
              text: 'BRANCH_TITLE_LEAK',
              branchId: 'br-1',
            ),
            UserPromptEntry(
              id: 'u-main',
              timestamp: t0,
              text: 'Canonical Main Title',
            ),
            AssistantMessageEntry(
              id: 'a-main',
              timestamp: t0,
              text: 'Mainline Codex reply',
              isStreaming: false,
              agentId: 'codex',
            ),
            AssistantMessageEntry(
              id: 'a-branch',
              timestamp: t0,
              text: 'SECRET_SIDE_BRANCH_CHATTER',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-1',
            ),
            ToolCallEntry(
              id: 'tc-branch',
              timestamp: t0,
              toolCallId: 'tc-b1',
              title: 'Edit branch file',
              kind: 'edit',
              status: ToolCallStatus.completed,
              branchId: 'br-1',
              content: const <ToolCallContent>[
                ToolCallDiffContent(
                  path: '/tmp/acme/demo-app/branch_only.dart',
                  oldText: 'old',
                  newText: 'new',
                ),
              ],
            ),
            ToolCallEntry(
              id: 'tc-detached',
              timestamp: t0,
              toolCallId: 'tc-d1',
              title: 'Edit detached file',
              kind: 'edit',
              status: ToolCallStatus.completed,
              detached: true,
              detachedAtEpoch: 1,
              content: const <ToolCallContent>[
                ToolCallDiffContent(
                  path: '/tmp/acme/demo-app/detached_only.dart',
                  oldText: 'a',
                  newText: 'b',
                ),
              ],
            ),
          ],
          entriesLoaded: true,
          createdAt: t0,
          updatedAt: t0,
        );

        expect(snapshot.displayTitle, 'Canonical Main Title');
        expect(snapshot.isMultiModelThread, isFalse);
        expect(snapshot.allDiffs, isEmpty);
        expect(snapshot.diffsSince(0), isEmpty);
        expect(snapshot.touchedFiles, isEmpty);

        final handoff = snapshot.buildHandoffContext();
        expect(handoff, contains('Canonical Main Title'));
        expect(handoff, isNot(contains('SECRET_SIDE_BRANCH_CHATTER')));
        expect(handoff, isNot(contains('DETACHED_TITLE_LEAK')));

        final md = TranscriptExporter.toMarkdown(snapshot);
        expect(md, contains('Canonical Main Title'));
        expect(md, isNot(contains('SECRET_SIDE_BRANCH_CHATTER')));
        expect(md, isNot(contains('DETACHED_TITLE_LEAK')));
      },
    );

    test(
      'TurnGraphLayout recycles active lanes without crossings and retains unanchored/off-tail branches',
      () {
        final snapshot = SessionSnapshot(
          id: 'sess-layout',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'First turn'),
            UserPromptEntry(id: 'u2', timestamp: t0, text: 'Second turn'),
            AssistantMessageEntry(
              id: 'land-1',
              timestamp: t0,
              text: 'Landed br-1',
              isStreaming: false,
              agentId: 'codex',
              summaryOfBranchId: 'br-1',
            ),
            UserPromptEntry(id: 'u3', timestamp: t0, text: 'Third turn'),
          ],
          entriesLoaded: true,
          hasMoreBefore: true,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-offtail',
              anchorEntryId: 'u0-unloaded',
              agentProfileId: 'grok',
              status: SideBranchStatus.active,
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-1',
              anchorEntryId: 'u1',
              agentProfileId: 'codex',
              status: SideBranchStatus.landed,
              summaryEntryId: 'land-1',
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-2',
              anchorEntryId: 'u2',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-3',
              anchorEntryId: 'u3',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              createdAt: t0,
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );

        final layout = computeTurnGraphLayout(snapshot);
        // Unanchored branch is preserved under a synthetic earlier-anchor node.
        expect(
          layout.nodes.any((n) => n.isSyntheticAnchor && n.entryId == 'u0-unloaded'),
          isTrue,
        );
        expect(layout.nodes.any((n) => n.branchId == 'br-offtail'), isTrue);

        // br-1 reserves lane 1 until land-1, so br-2 at u2 takes lane 2 (no edge crossing!).
        final nBr1 = layout.nodes.firstWhere((n) => n.id == 'branch:br-1');
        final nBr2 = layout.nodes.firstWhere((n) => n.id == 'branch:br-2');
        final nBr3 = layout.nodes.firstWhere((n) => n.id == 'branch:br-3');
        expect(nBr1.lane, 1);
        expect(nBr2.lane, 2);
        // After land-1 frees lane 1, br-3 at u3 recycles lane 1!
        expect(nBr3.lane, 1);

        // Agent filter isolates matching provider branches cleanly.
        final agyOnly = computeTurnGraphLayout(snapshot, agentFilter: 'agy');
        final agyBranches = agyOnly.nodes
            .where((n) => n.kind == TurnGraphNodeKind.sideBranch)
            .map((n) => n.branchId)
            .toList(growable: false);
        expect(agyBranches, const <String>['br-2', 'br-3']);
      },
    );

    test(
      'PolyglotDatabase preserves paginated earlier rows when upserting tail entries, isolates FTS5 to mainline, and round-trips landedBy',
      () {
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);

        final full = SessionSnapshot(
          id: 'sess-db-paginated',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u-old-0',
              timestamp: t0,
              text: 'Ancient mainline alpha token',
            ),
            AssistantMessageEntry(
              id: 'a-old-1',
              timestamp: t0.add(const Duration(seconds: 1)),
              text: 'Ancient reply',
              isStreaming: false,
              agentId: 'codex',
            ),
            UserPromptEntry(
              id: 'u-tail-2',
              timestamp: t0.add(const Duration(seconds: 2)),
              text: 'Recent prompt',
            ),
          ],
          entriesLoaded: true,
          createdAt: t0,
          updatedAt: t0,
        );
        db.saveSession(full);

        // Simulate paginated tail view (`hasMoreBefore == true`) appending a side-branch
        // entry and a landed mainline entry.
        final paginatedTail = full.copyWith(
          entries: <TranscriptEntry>[
            full.entries.last,
            AssistantMessageEntry(
              id: 'b-entry-3',
              timestamp: t0.add(const Duration(seconds: 3)),
              text: 'SIDE_BRANCH_ONLY_PHRASE_XYZ',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-agy',
            ),
            AssistantMessageEntry(
              id: 'land-4',
              timestamp: t0.add(const Duration(seconds: 4)),
              text: 'Landed agent conclusion',
              isStreaming: false,
              agentId: 'agy',
              summaryOfBranchId: 'br-agy',
              landedBy: BranchLandedBy.agent,
            ),
          ],
          hasMoreBefore: true,
          oldestLoadedSeq: 2,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-agy',
              anchorEntryId: 'u-tail-2',
              agentProfileId: 'agy',
              status: SideBranchStatus.landed,
              summaryEntryId: 'land-4',
              landedBy: BranchLandedBy.agent,
              createdAt: t0,
            ),
          ],
        );
        db.saveSession(paginatedTail);

        final reloaded = db.loadSessionEntries('sess-db-paginated');
        expect(reloaded.map((e) => e.id).toList(), <String>[
          'u-old-0',
          'a-old-1',
          'u-tail-2',
          'b-entry-3',
          'land-4',
        ]);
        final reloadedLand = reloaded.last as AssistantMessageEntry;
        expect(reloadedLand.landedBy, BranchLandedBy.agent);

        // Mainline FTS5 must NOT leak side-branch-only text, while scope='branch' finds it.
        expect(db.searchTranscripts('SIDE_BRANCH_ONLY_PHRASE_XYZ'), isEmpty);
        final branchHits = db.searchTranscripts(
          'SIDE_BRANCH_ONLY_PHRASE_XYZ',
          scope: 'branch',
          branchId: 'br-agy',
        );
        expect(branchHits, hasLength(1));
        expect(branchHits.single.entryId, 'b-entry-3');
      },
    );

    test(
      'Branch-scoped MCP enforces max_fanout_depth=1 server-side, defaults branchId on return/peek, honors settings defaults, and scopes read_session',
      () async {
        final dir = Directory.systemTemp.createTempSync('polyglot_mcp_br_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(dir.path, 'settings.json')),
        );
        await settings.load();
        await settings.setDefaultBranchReturnPolicy(
          BranchReturnPolicy.agentDecided,
        );
        final workspace = WorkspaceService(settingsService: settings);
        final runner = _NoopProcessRunner();
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        );
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);
        final manager = SessionManager(
          processRunner: runner,
          eventBus: bus,
          agentRegistry: registry,
          database: db,
        );
        addTearDown(manager.dispose);

        final session = manager.createSession(
          profile: _codexProfile(),
          workspacePath: '/tmp/acme/demo-app',
        );
        await session.broadcastPrompt(
          prompt: 'Root mainline question',
          targets: const <BranchTargetSpec>[
            BranchTargetSpec(agentProfileId: 'agy'),
          ],
        );
        final branchId = session.state.sideBranches.single.branchId;

        final apiService = PolyglotLocalApiService(
          workspaceService: workspace,
          settingsService: settings,
          agentRegistry: registry,
          getSessionManager: () => manager,
        );
        final server = PolyglotLocalApiServer(delegate: apiService);
        await server.ensureStarted();
        addTearDown(server.close);

        // Verify branch-scoped MCP config URL generation.
        final branchCfg = server.mcpServerConfigForSession(
          session.state.id,
          branchId: branchId,
        )!;
        expect(
          branchCfg['url'],
          contains('/mcp/${session.state.id}/branches/$branchId'),
        );

        Future<Map<String, Object?>> callMcp(
          String path,
          String toolName,
          Map<String, Object?> args,
        ) async {
          final client = HttpClient();
          try {
            final req = await client.postUrl(
              Uri.parse('${server.baseUrl}$path'),
            );
            req.headers.set(
              HttpHeaders.authorizationHeader,
              'Bearer ${server.authToken}',
            );
            req.headers.contentType = ContentType.json;
            req.write(
              jsonEncode(<String, Object?>{
                'jsonrpc': '2.0',
                'id': 1,
                'method': 'tools/call',
                'params': <String, Object?>{'name': toolName, 'arguments': args},
              }),
            );
            final resp = await req.close();
            final raw = await utf8.decoder.bind(resp).join();
            final decoded = jsonDecode(raw) as Map<String, Object?>;
            final result = decoded['result']! as Map<String, Object?>;
            final content = (result['content']! as List).first! as Map<String, Object?>;
            return jsonDecode(content['text']! as String) as Map<String, Object?>;
          } finally {
            client.close();
          }
        }

        // 1. Side-branch calling polyglot_branch_fanout MUST be rejected server-side
        //    even if caller lies and passes fanoutDepth: 0!
        final nestedResp = await callMcp(
          '/mcp/${session.state.id}/branches/$branchId',
          'polyglot_branch_fanout',
          <String, Object?>{
            'prompt': 'Recursive fanout attempt',
            'targets': <String>['codex'],
            'fanoutDepth': 0,
          },
        );
        expect(nestedResp['ok'], isFalse);
        expect(nestedResp['error'], contains('max_fanout_depth_exceeded'));

        // 2. Mainline fanout omitting returnPolicy/autoLand inherits Settings (agent_decided).
        final fanoutResp = await callMcp(
          '/mcp/${session.state.id}',
          'polyglot_branch_fanout',
          <String, Object?>{
            'prompt': 'Second question',
            'targets': <String>['codex'],
          },
        );
        expect(fanoutResp['ok'], isTrue);
        expect(fanoutResp['returnPolicy'], 'agent_decided');

        // 3. Branch-scoped polyglot_branch_return works WITHOUT explicit branchId
        //    and stamps landedBy = 'agent'.
        final returnResp = await callMcp(
          '/mcp/${session.state.id}/branches/$branchId',
          'polyglot_branch_return',
          <String, Object?>{
            'summary': 'Autonomous agent conclusion',
            'disposeUpstream': false,
          },
        );
        expect(returnResp['ok'], isTrue);
        expect(returnResp['branchId'], branchId);
        final landedEntry = session.state.activeMainlineEntries
            .whereType<AssistantMessageEntry>()
            .firstWhere((e) => e.summaryOfBranchId == branchId);
        expect(landedEntry.landedBy, BranchLandedBy.agent);

        // 4. polyglot_read_session defaults to scope='mainline' (excludes side branches)
        //    and supports scope='branch'.
        await session.sendBranchPrompt(
          branchId: branchId,
          prompt: 'BRANCH_PRIVATE_FOLLOWUP',
        );
        final mainRead = await callMcp(
          '/mcp/${session.state.id}',
          'polyglot_read_session',
          <String, Object?>{'id': session.state.id},
        );
        expect(jsonEncode(mainRead['entries']), isNot(contains('BRANCH_PRIVATE_FOLLOWUP')));
        final branchRead = await callMcp(
          '/mcp/${session.state.id}',
          'polyglot_read_session',
          <String, Object?>{
            'id': session.state.id,
            'scope': 'branch',
            'branchId': branchId,
          },
        );
        expect(jsonEncode(branchRead['entries']), contains('BRANCH_PRIVATE_FOLLOWUP'));
      },
    );

    test(
      'RelayHostHandler fast cold snapshot includes branch metadata & RelayMirrorStore handles session.branch.disposed',
      () async {
        final dir = Directory.systemTemp.createTempSync('polyglot_relay_br_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(dir.path, 'settings.json')),
        );
        await settings.load();
        final workspace = WorkspaceService(settingsService: settings);
        final runner = _NoopProcessRunner();
        final logBuffer = LogBuffer();
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
          logBuffer: logBuffer,
        );
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);
        final manager = SessionManager(
          processRunner: runner,
          eventBus: bus,
          logBuffer: logBuffer,
          agentRegistry: registry,
          database: db,
        );
        addTearDown(manager.dispose);

        final coldSnap = SessionSnapshot(
          id: 'sess-cold-br',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          mainlineEpoch: 2,
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'Hello remote'),
          ],
          entriesLoaded: true,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-remote-1',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              mainlineEpoch: 2,
              createdAt: t0,
            ),
          ],
          branchHandles: const <BranchHandle>[
            BranchHandle(
              branchId: 'br-remote-1',
              agentProfileId: 'agy',
              acpSessionId: 'acp-br-1',
              mainlineEpoch: 2,
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );
        db.saveSession(coldSnap);
        manager.restoreFromDatabase(lazyLoadEntries: true);

        final sent = <HubEnvelope>[];
        final handler = RelayHostHandler(
          settingsService: settings,
          workspaceService: workspace,
          agentRegistry: registry,
          getSessionManager: () => manager,
          appVersion: '0.1.0-test',
          isConnected: () => true,
          isRegisteredAsNode: () => true,
          getLocalNodeId: () => 'node-host-1',
          getLocalDeviceName: () => 'Host Desktop',
          sendEnvelope: sent.add,
        );
        addTearDown(handler.dispose);

        await handler.handleSessionSubscribe(
          HubEnvelope(
            type: HubMessageType.sessionSubscribe,
            id: 'sub-1',
            payload: const <String, Object?>{'sessionId': 'sess-cold-br'},
          ),
        );
        expect(sent, hasLength(1));
        final snapEnv = sent.single;
        expect(snapEnv.type, HubMessageType.sessionSnapshot);
        final header = snapEnv.payload['header']! as Map<String, Object?>;
        expect(header['mainlineEpoch'], 2);
        expect(header['activeBranchCount'], 1);
        expect((snapEnv.payload['sideBranches']! as List), hasLength(1));
        expect((snapEnv.payload['branchHandles']! as List), hasLength(1));

        // Feed the snapshot into RelayMirrorStore, then verify handleBranchDisposed.
        final store = RelayMirrorStore(
          agentRegistry: registry,
          isConnected: () => true,
          findKnownSessionHeader: (_, _) => null,
          onSendPrompt: ({
            required nodeId,
            required sessionId,
            required prompt,
            dispatchMode = 'normal',
            attachments = const <ComposerAttachment>[],
            workflowModeName,
            configOverrides,
            restoreConfigAfterTurn,
            forceInterrupt = false,
          }) {},
          onCancelTurn: ({required nodeId, required sessionId}) {},
          onDecideApproval: ({
            required approvalId,
            required outcome,
            nodeId,
            sessionId,
          }) {},
          onSetSessionConfig: ({
            required nodeId,
            required sessionId,
            required configId,
            required value,
          }) async {},
          onRunShellCommand: ({
            required nodeId,
            required sessionId,
            required command,
            required sharedWithAgent,
            workspacePath,
          }) async {},
          onResubscribe: (_, _) {},
          onChanged: () {},
        );
        addTearDown(store.dispose);

        store.handleSessionSnapshot(snapEnv);
        final remoteCtrl = store.controllerFor('node-host-1', 'sess-cold-br');
        expect(remoteCtrl.state.sideBranches, hasLength(1));
        expect(
          remoteCtrl.state.branchHandles.single.status,
          BranchHandleStatus.active,
        );

        store.handleBranchDisposed(
          HubEnvelope(
            type: HubMessageType.sessionBranchDisposed,
            nodeId: 'node-host-1',
            payload: const <String, Object?>{
              'nodeId': 'node-host-1',
              'sessionId': 'sess-cold-br',
              'branchId': 'br-remote-1',
              'agentProfileId': 'agy',
              'outcome': 'deleted',
            },
          ),
        );
        expect(
          remoteCtrl.state.branchHandles.single.status,
          BranchHandleStatus.disposed,
        );
      },
    );

    test(
      'PolyglotLocalApiService.waitForBranchesSettled waits when broadcast branches have not yet landed in controller.state.sideBranches (async delta race)',
      () async {
        final dir = Directory.systemTemp.createTempSync('polyglot_wait_race_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(dir.path, 'settings.json')),
        );
        await settings.load();
        final workspace = WorkspaceService(settingsService: settings);
        final runner = _NoopProcessRunner();
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        );
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);
        final manager = SessionManager(
          processRunner: runner,
          eventBus: bus,
          agentRegistry: registry,
          database: db,
        );
        addTearDown(manager.dispose);
        final apiService = PolyglotLocalApiService(
          workspaceService: workspace,
          settingsService: settings,
          agentRegistry: registry,
          getSessionManager: () => manager,
        );

        final initial = SessionSnapshot(
          id: 'sess-wait-race',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'Fan out prompt'),
          ],
          entriesLoaded: true,
          createdAt: t0,
          updatedAt: t0,
        );
        final ctrl = SessionController.remote(
          snapshot: initial,
          profile: _codexProfile(),
          eventBus: bus,
          remoteDelegate: RemoteSessionDelegate(
            nodeId: 'node-test',
            remoteSessionId: 'sess-wait-race',
            onSendPrompt: (
              _, {
              dispatchMode = 'normal',
              attachments = const <ComposerAttachment>[],
              workflowModeName,
              configOverrides,
              restoreConfigAfterTurn,
              forceInterrupt = false,
            }) async {},
            onCancelTurn: () {},
            onRespondToPermission: (_) {},
            onSetConfigOption: ({configId, value, modelId, modeId}) async =>
                true,
          ),
        );
        addTearDown(ctrl.dispose);

        // Start waiting BEFORE br-race-1 and br-race-2 exist in ctrl.state.sideBranches.
        var completed = false;
        final waitFuture = apiService
            .waitForBranchesSettled(
              ctrl,
              const <String>{'br-race-1', 'br-race-2'},
              const Duration(seconds: 5),
            )
            .then((timedOut) {
              completed = true;
              return timedOut;
            });

        // Must NOT settle immediately while branches are missing from state.
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(completed, isFalse);

        // Delta 1: both branches arrive as running + streaming.
        ctrl.applyRemoteState(
          initial.copyWith(
            sideBranches: <SideBranch>[
              SideBranch(
                branchId: 'br-race-1',
                anchorEntryId: 'u1',
                agentProfileId: 'agy',
                status: SideBranchStatus.active,
                turnStatus: BranchTurnStatus.running,
                createdAt: t0,
              ),
              SideBranch(
                branchId: 'br-race-2',
                anchorEntryId: 'u1',
                agentProfileId: 'custom-deepseek',
                status: SideBranchStatus.active,
                turnStatus: BranchTurnStatus.running,
                createdAt: t0,
              ),
            ],
            entries: <TranscriptEntry>[
              ...initial.entries,
              AssistantMessageEntry(
                id: 'a-race-1',
                timestamp: t0,
                text: 'Partial...',
                isStreaming: true,
                agentId: 'agy',
                branchId: 'br-race-1',
              ),
            ],
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(completed, isFalse);

        // Delta 2: br-race-1 settles, br-race-2 still running -> must keep waiting.
        ctrl.applyRemoteState(
          ctrl.state.copyWith(
            sideBranches: <SideBranch>[
              ctrl.state.sideBranches[0].copyWith(
                turnStatus: BranchTurnStatus.idle,
              ),
              ctrl.state.sideBranches[1],
            ],
            entries: <TranscriptEntry>[
              initial.entries.single,
              AssistantMessageEntry(
                id: 'a-race-1',
                timestamp: t0,
                text: 'Gemini final answer',
                isStreaming: false,
                agentId: 'agy',
                branchId: 'br-race-1',
              ),
            ],
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(completed, isFalse);

        // Delta 3: br-race-2 finishes (landed) -> waiter resolves cleanly with timedOut == false.
        ctrl.applyRemoteState(
          ctrl.state.copyWith(
            sideBranches: <SideBranch>[
              ctrl.state.sideBranches[0],
              ctrl.state.sideBranches[1].copyWith(
                status: SideBranchStatus.landed,
                turnStatus: BranchTurnStatus.idle,
                summaryEntryId: 'land-race-2',
              ),
            ],
          ),
        );
        final timedOut = await waitFuture;
        expect(completed, isTrue);
        expect(timedOut, isFalse);

        // Verify unseen branch respects timeout cleanly (returns timedOut == true).
        final neverArrived = await apiService.waitForBranchesSettled(
          ctrl,
          const <String>{'br-never-arrives'},
          const Duration(milliseconds: 30),
        );
        expect(neverArrived, isTrue);
      },
    );
  });
}
