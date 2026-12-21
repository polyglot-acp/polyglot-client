import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/acpd_engine_bridge.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/relay/relay_mirror_store.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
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

AgentProfile _agyProfile() => const AgentProfile(
  id: 'agy',
  name: 'Antigravity',
  command: 'agy',
  args: <String>['acp'],
  providerKind: AgentProviderKind.antigravity,
);

AgentProfile _codexProfile() => const AgentProfile(
  id: 'codex',
  name: 'Codex',
  command: 'codex-acp',
  providerKind: AgentProviderKind.codex,
);

AgentProfile _grokProfile() => const AgentProfile(
  id: 'grok',
  name: 'Grok',
  command: 'grok-acp',
  providerKind: AgentProviderKind.grok,
);

void main() {
  final t0 = DateTime.utc(2026, 12, 17, 4, 0, 0);

  group('ADR 0007 v2 Wave 1 Core Contracts (#1, #3, #5a, #6, #7, #8, #9, #12, #14, #15, #16)', () {
    test(
      'Settings & BroadcastTargetSlot (#5a, #6, #9): JSON round-trip, equality, toBranchTargetSpec, consent flag, and 2-mode UI mapping',
      () async {
        final dir = Directory.systemTemp.createTempSync('polyglot_v2_prefs_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final store = JsonStore(filePath: p.join(dir.path, 'settings.json'));
        final service = SettingsService(store: store);
        await service.load();

        expect(service.settings.savedBroadcastTargets, isEmpty);
        expect(service.settings.branchBypassConsentDismissed, isFalse);
        expect(
          service.settings.effectiveUiBranchReturnPolicy,
          BranchReturnPolicy.direct,
        );

        const slotA = BroadcastTargetSlot(
          agentId: 'agy',
          modelId: 'gemini-4-neon',
          modelName: 'Gemini 4 Neon',
          thoughtLevel: 'high',
        );
        const slotAEqual = BroadcastTargetSlot(
          agentId: 'agy',
          modelId: 'gemini-4-neon',
          modelName: 'Gemini 4 Neon',
          thoughtLevel: 'high',
        );
        const slotB = BroadcastTargetSlot(
          agentId: 'codex',
          modelId: 'gpt-6.2-astra',
          modelName: 'GPT-6.2 Astra',
          thoughtLevel: 'xhigh',
        );
        expect(slotA, equals(slotAEqual));
        expect(slotA.hashCode, equals(slotAEqual.hashCode));
        expect(slotA, isNot(equals(slotB)));

        final spec = slotA.toBranchTargetSpec(bypassPermissions: true);
        expect(spec.agentProfileId, 'agy');
        expect(spec.title, 'Gemini 4 Neon');
        expect(spec.bypassPermissions, isTrue);
        expect(spec.configOverrides, const <String, String>{
          'model': 'gemini-4-neon',
          'thought_level': 'high',
        });

        await service.setSavedBroadcastTargets(const <BroadcastTargetSlot>[
          slotA,
          slotB,
        ]);
        await service.setBranchBypassConsentDismissed(true);
        await service.setDefaultBranchReturnPolicy(
          BranchReturnPolicy.agentDecided,
        );

        final reloaded = SettingsService(store: store);
        await reloaded.load();
        expect(
          reloaded.settings.savedBroadcastTargets,
          const <BroadcastTargetSlot>[slotA, slotB],
        );
        expect(reloaded.settings.branchBypassConsentDismissed, isTrue);
        // Wire compatibility preserved while 2-mode UI helper maps agentDecided -> manual.
        expect(
          reloaded.settings.defaultBranchReturnPolicy,
          BranchReturnPolicy.agentDecided,
        );
        expect(
          reloaded.settings.effectiveUiBranchReturnPolicy,
          BranchReturnPolicy.manual,
        );
        expect(BranchReturnPolicy.direct.normalizedUiMode, BranchReturnPolicy.direct);
        expect(BranchReturnPolicy.manual.normalizedUiMode, BranchReturnPolicy.manual);
        expect(
          BranchReturnPolicy.agentDecided.normalizedUiMode,
          BranchReturnPolicy.manual,
        );
        expect(BranchReturnPolicy.direct.isDirectMode, isTrue);
        expect(BranchReturnPolicy.agentDecided.isSideBranchMode, isTrue);

        // Capping saved slots at kMaxBroadcastTargets (10).
        final twelveSlots = List<BroadcastTargetSlot>.generate(
          12,
          (i) => BroadcastTargetSlot(agentId: 'agy', modelId: 'model-$i'),
        );
        await reloaded.setSavedBroadcastTargets(twelveSlots);
        expect(reloaded.settings.savedBroadcastTargets, hasLength(10));
      },
    );

    test(
      'Converged Merge Group (#1): landBranches, sequential additive land, SQLite & Mapper round-trip, and single Lane 0 node in TurnGraphLayout',
      () async {
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final snapshot = SessionSnapshot(
          id: 'sess-v2-merge',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'Compare parsers'),
            AssistantMessageEntry(
              id: 'b1-a1',
              timestamp: t0.add(const Duration(seconds: 1)),
              text: 'Antigravity Pratt parser proposal',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-agy',
            ),
            AssistantMessageEntry(
              id: 'b2-a1',
              timestamp: t0.add(const Duration(seconds: 2)),
              text: 'Codex recursive descent proposal',
              isStreaming: false,
              agentId: 'codex',
              branchId: 'br-codex',
            ),
            AssistantMessageEntry(
              id: 'b3-a1',
              timestamp: t0.add(const Duration(seconds: 3)),
              text: 'Grok PEG proposal',
              isStreaming: false,
              agentId: 'grok',
              branchId: 'br-grok',
            ),
          ],
          entriesLoaded: true,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-agy',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-codex',
              anchorEntryId: 'u1',
              agentProfileId: 'codex',
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-grok',
              anchorEntryId: 'u1',
              agentProfileId: 'grok',
              createdAt: t0,
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );
        db.saveSession(snapshot);

        final ctrl = SessionController.restored(
          snapshot: snapshot,
          profile: _codexProfile(),
          processRunner: _NoopProcessRunner(),
          eventBus: bus,
          database: db,
        );
        addTearDown(ctrl.dispose);

        // 1. Batch land br-agy + br-codex -> share ONE mergeGroupId.
        final batch = await ctrl.landBranches(
          branchIds: const <String>['br-agy', 'br-codex'],
          disposeUpstream: false,
        );
        expect(batch, isNotNull);
        expect(batch!.mergeGroupId, isNotNull);
        expect(batch.mergeGroupId, isNotEmpty);
        final mg = batch.mergeGroupId!;
        expect(batch.items[0].mergeGroupId, mg);
        expect(batch.items[1].mergeGroupId, mg);

        final landedEntries = ctrl.state.activeMainlineEntries
            .whereType<AssistantMessageEntry>()
            .where((e) => e.summaryOfBranchId != null)
            .toList(growable: false);
        expect(landedEntries, hasLength(2));
        expect(landedEntries[0].mergeGroupId, mg);
        expect(landedEntries[1].mergeGroupId, mg);

        // 2. Sequential additive land of 3rd sibling reuses the SAME mergeGroupId.
        final third = await ctrl.landBranch(
          branchId: 'br-grok',
          disposeUpstream: false,
        );
        expect(third, isNotNull);
        expect(third!.mergeGroupId, mg);

        // 3. SQLite + HubSessionMapper round-trip preserves mergeGroupId & landedAt.
        db.saveSession(ctrl.state);
        final reloaded = db.loadAllSessions().single;
        final reloadedLanded = reloaded.activeMainlineEntries
            .whereType<AssistantMessageEntry>()
            .where((e) => e.summaryOfBranchId != null)
            .toList(growable: false);
        expect(reloadedLanded, hasLength(3));
        for (final entry in reloadedLanded) {
          expect(entry.mergeGroupId, mg);
          final wire = HubSessionMapper.entryToJson(entry);
          final decoded =
              HubSessionMapper.entryFromJson(wire) as AssistantMessageEntry;
          expect(decoded.mergeGroupId, mg);
        }
        for (final br in reloaded.sideBranches) {
          expect(br.mergeGroupId, mg);
          expect(br.landedAt, isNotNull);
        }

        // 4. TurnGraphLayout collapses all 3 consecutive landed entries into ONE Lane 0 node!
        final withNextTurn = reloaded.copyWith(
          entries: <TranscriptEntry>[
            ...reloaded.entries,
            UserPromptEntry(
              id: 'u2',
              timestamp: t0.add(const Duration(seconds: 20)),
              text: 'Follow-up after merge',
            ),
          ],
          sideBranches: <SideBranch>[
            ...reloaded.sideBranches,
            SideBranch(
              branchId: 'br-after',
              anchorEntryId: 'u2',
              agentProfileId: 'agy',
              createdAt: t0.add(const Duration(seconds: 21)),
            ),
          ],
        );
        final layout = computeTurnGraphLayout(withNextTurn);
        final landedNodes = layout.nodes
            .where((n) => n.kind == TurnGraphNodeKind.mainlineLanded)
            .toList(growable: false);
        expect(landedNodes, hasLength(1));
        final mergeNode = landedNodes.single;
        expect(mergeNode.lane, 0);
        expect(mergeNode.isMergedGroup, isTrue);
        expect(mergeNode.mergeGroupId, mg);
        expect(mergeNode.id, 'merge:$mg');
        expect(
          mergeNode.mergedBranchIds,
          const <String>['br-agy', 'br-codex', 'br-grok'],
        );
        expect(mergeNode.mergedEntryIds, hasLength(3));
        expect(mergeNode.label, 'Antigravity + Codex + Grok');

        // All 3 branch land edges converge into that single Lane 0 row!
        final landEdges = layout.edges
            .where((e) => e.kind == TurnGraphEdgeKind.land)
            .toList(growable: false);
        expect(landEdges, hasLength(3));
        for (final edge in landEdges) {
          expect(edge.toRow, mergeNode.row);
          expect(edge.toLane, 0);
        }
        // Lanes 1..3 freed after the converged merge node so br-after recycles Lane 1!
        final afterNode = layout.nodes.firstWhere(
          (n) => n.branchId == 'br-after',
        );
        expect(afterNode.lane, 1);
      },
    );

    test(
      'TurnGraphLayout (#8): emits TurnGraphEdgeKind.mainlineBreak with exact skippedTurns when filters hide intermediate mainline turns',
      () {
        final snapshot = SessionSnapshot(
          id: 'sess-v2-breaks',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'Turn 1'),
            AssistantMessageEntry(
              id: 'a1',
              timestamp: t0.add(const Duration(seconds: 1)),
              text: 'Reply 1',
              isStreaming: false,
              agentId: 'codex',
            ),
            UserPromptEntry(
              id: 'u2',
              timestamp: t0.add(const Duration(seconds: 2)),
              text: 'Turn 2',
            ),
            AssistantMessageEntry(
              id: 'a2',
              timestamp: t0.add(const Duration(seconds: 3)),
              text: 'Reply 2',
              isStreaming: false,
              agentId: 'codex',
            ),
            UserPromptEntry(
              id: 'u3',
              timestamp: t0.add(const Duration(seconds: 4)),
              text: 'Turn 3',
            ),
          ],
          entriesLoaded: true,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-1',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-3',
              anchorEntryId: 'u3',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              createdAt: t0.add(const Duration(seconds: 4)),
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );

        // Unfiltered: consecutive mainline turns have solid mainline edges, zero breaks.
        final full = computeTurnGraphLayout(snapshot);
        expect(
          full.edges.where((e) => e.kind == TurnGraphEdgeKind.mainlineBreak),
          isEmpty,
        );
        expect(
          full.edges.where((e) => e.kind == TurnGraphEdgeKind.mainline),
          hasLength(4),
        );

        // Filtered to active branches: only u1 (orig 0) and u3 (orig 4) remain -> 3 turns skipped!
        final filtered = computeTurnGraphLayout(
          snapshot,
          filter: TurnGraphFilter.active,
        );
        final breaks = filtered.edges
            .where((e) => e.kind == TurnGraphEdgeKind.mainlineBreak)
            .toList(growable: false);
        expect(breaks, hasLength(1));
        expect(breaks.single.skippedTurns, 3);
        expect(
          filtered.edges.where((e) => e.kind == TurnGraphEdgeKind.mainline),
          isEmpty,
        );
      },
    );

    test(
      'Reset Mainline (#14, #15, #16): un-lands dangling landed branch + lossless Undo, no-op tail guard, closed-interval [U_k, end], and U_1 rejection',
      () async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final landedAt = t0.add(const Duration(seconds: 6));
        final snapshot = SessionSnapshot(
          id: 'sess-v2-reset',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          acpSessionId: 'acp-main-0',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'First turn U1'),
            AssistantMessageEntry(
              id: 'a1',
              timestamp: t0.add(const Duration(seconds: 1)),
              text: 'First reply A1',
              isStreaming: false,
              agentId: 'codex',
            ),
            UserPromptEntry(
              id: 'u2',
              timestamp: t0.add(const Duration(seconds: 2)),
              text: 'Second turn U2',
            ),
            AssistantMessageEntry(
              id: 'b1-msg',
              timestamp: t0.add(const Duration(seconds: 3)),
              text: 'Branch rooted at U1',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-survive',
            ),
            AssistantMessageEntry(
              id: 'land-survive',
              timestamp: landedAt,
              text: 'Landed conclusion after U2',
              isStreaming: false,
              agentId: 'agy',
              summaryOfBranchId: 'br-survive',
              landedBy: BranchLandedBy.user,
              mergeGroupId: 'mg-survive',
            ),
          ],
          entriesLoaded: true,
          mainlineEpoch: 0,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-survive',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              status: SideBranchStatus.landed,
              summaryEntryId: 'land-survive',
              mergeGroupId: 'mg-survive',
              landedAt: landedAt,
              landedBy: BranchLandedBy.user,
              createdAt: t0,
            ),
          ],
          providerSessions: const <String, ProviderSessionAffinity>{
            'codex': ProviderSessionAffinity(
              acpSessionId: 'acp-main-0',
              syncedEntryCount: 4,
              mainlineEpoch: 0,
            ),
          },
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

        // #16a: Inclusive reset on first turn U1 MUST be rejected (`cannot_reset_first_turn`).
        await expectLater(
          ctrl.resetMainline('u1', includeAnchor: true),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('cannot_reset_first_turn'),
            ),
          ),
        );
        expect(ctrl.state.mainlineEpoch, 0);
        expect(ctrl.canUndoMainlineReset, isFalse);

        // #15a: Tail no-op reset on last mainline entry must NOT bump epoch or clobber state.
        final tailNoOp = await ctrl.resetMainline('land-survive');
        expect(tailNoOp, isNotNull);
        expect(tailNoOp!.noOp, isTrue);
        expect(tailNoOp.mainlineEpoch, 0);
        expect(ctrl.state.mainlineEpoch, 0);
        expect(ctrl.state.acpSessionId, 'acp-main-0');
        expect(ctrl.canUndoMainlineReset, isFalse);

        // #16b + #14: Closed-interval reset `[u2, end]` detaches `u2` AND `land-survive`,
        // keeping `br-survive` (anchored at `u1`) alive while reverting it from `landed` -> `active`!
        final reset = await ctrl.resetMainline('u2', includeAnchor: true);
        expect(reset, isNotNull);
        expect(reset!.noOp, isFalse);
        expect(reset.mainlineEpoch, 1);
        expect(
          reset.detachedEntryIds,
          unorderedEquals(const <String>['u2', 'land-survive']),
        );
        expect(reset.detachedBranchIds, isEmpty);
        expect(reset.unlandedBranchIds, const <String>['br-survive']);
        expect(
          ctrl.state.activeMainlineEntries.map((e) => e.id),
          const <String>['u1', 'a1'],
        );
        final unlandedBranch = ctrl.state.sideBranches.single;
        expect(unlandedBranch.status, SideBranchStatus.active);
        expect(unlandedBranch.summaryEntryId, isNull);
        expect(unlandedBranch.landedAt, isNull);
        expect(unlandedBranch.landedBy, isNull);
        expect(unlandedBranch.mergeGroupId, isNull);
        expect(ctrl.canUndoMainlineReset, isTrue);

        // #15b: Calling tail reset on `a1` now is a no-op and MUST NOT overwrite the undo snapshot!
        final secondNoOp = await ctrl.resetMainline('a1');
        expect(secondNoOp, isNotNull);
        expect(secondNoOp!.noOp, isTrue);
        expect(ctrl.state.mainlineEpoch, 1);
        expect(ctrl.canUndoMainlineReset, isTrue);

        // #14 Undo: restores `u2`, `land-survive`, AND restores `br-survive` back to `landed`
        // with its exact `summaryEntryId`, `landedAt`, `landedBy`, and `mergeGroupId`!
        final undone = await ctrl.undoLastMainlineReset();
        expect(undone, isTrue);
        expect(ctrl.state.mainlineEpoch, 0);
        expect(
          ctrl.state.activeMainlineEntries.map((e) => e.id),
          const <String>['u1', 'a1', 'u2', 'land-survive'],
        );
        final restoredBranch = ctrl.state.sideBranches.single;
        expect(restoredBranch.status, SideBranchStatus.landed);
        expect(restoredBranch.summaryEntryId, 'land-survive');
        expect(restoredBranch.landedAt, landedAt);
        expect(restoredBranch.landedBy, BranchLandedBy.user);
        expect(restoredBranch.mergeGroupId, 'mg-survive');
      },
    );

    test(
      'HubSessionMapper (#14, #15): un-lands dangling landed branches on mainline_reset delta, restores on undo, and skips no-op resets',
      () {
        final landedAt = t0.add(const Duration(seconds: 4));
        final initial = SessionSnapshot(
          id: 'sess-mapper-v2',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          acpSessionId: 'acp-0',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'Root'),
            AssistantMessageEntry(
              id: 'land-1',
              timestamp: landedAt,
              text: 'Landed summary',
              isStreaming: false,
              agentId: 'agy',
              summaryOfBranchId: 'br-1',
              landedBy: BranchLandedBy.agent,
              mergeGroupId: 'mg-1',
            ),
          ],
          entriesLoaded: true,
          mainlineEpoch: 0,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-1',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              status: SideBranchStatus.landed,
              summaryEntryId: 'land-1',
              mergeGroupId: 'mg-1',
              landedAt: landedAt,
              landedBy: BranchLandedBy.agent,
              createdAt: t0,
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );

        // No-op reset leaves epoch & acpSessionId untouched.
        final noOpRes = HubSessionMapper.applyDeltaOps(initial, const [
          {
            'op': 'mainline_reset',
            'mainlineEpoch': 0,
            'detachedEntryIds': <String>[],
            'detachedBranchIds': <String>[],
            'noOp': true,
          },
        ]);
        expect(noOpRes.state.mainlineEpoch, 0);
        expect(noOpRes.state.acpSessionId, 'acp-0');

        // Real reset detaching `land-1` un-lands `br-1`.
        final resetRes = HubSessionMapper.applyDeltaOps(initial, const [
          {
            'op': 'mainline_reset',
            'mainlineEpoch': 1,
            'detachedEntryIds': <String>['land-1'],
            'detachedBranchIds': <String>[],
            'unlandedBranchIds': <String>['br-1'],
          },
        ]);
        expect(resetRes.state.sideBranches.single.status, SideBranchStatus.active);
        expect(resetRes.state.sideBranches.single.summaryEntryId, isNull);
        expect(resetRes.state.sideBranches.single.mergeGroupId, isNull);
        expect(resetRes.state.sideBranches.single.landedBy, isNull);

        // Undo restores `land-1` and re-links `br-1` as `landed` with original metadata.
        final undoRes = HubSessionMapper.applyDeltaOps(resetRes.state, const [
          {
            'op': 'mainline_undo_reset',
            'mainlineEpoch': 0,
            'restoredEntryIds': <String>['land-1'],
            'restoredBranchIds': <String>[],
          },
        ]);
        final b = undoRes.state.sideBranches.single;
        expect(b.status, SideBranchStatus.landed);
        expect(b.summaryEntryId, 'land-1');
        expect(b.landedBy, BranchLandedBy.agent);
        expect(b.mergeGroupId, 'mg-1');
      },
    );

    test(
      'Broadcast target cap (#3) & Wire Bridge (#1, #12, #16): allows 10 targets, rejects 11, and forwards includeAnchor/mergeGroupId/skipSummarization',
      () async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final sentEnvelopes = <Map<String, Object?>>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final bridge = AcpdEngineBridge.custom(
          events: events.stream,
          sendEnvelope: (env) {
            sentEnvelopes.add(env);
            final id = env['id'] as String?;
            final type = env['type'] as String? ?? '';
            Future<void>.microtask(() {
              if (type == 'session.mainline.reset') {
                events.add(<String, Object?>{
                  'type': 'session.mainline.reset.result',
                  'correlationId': id,
                  'payload': <String, Object?>{
                    'anchorEntryId': 'u2',
                    'previousEpoch': 0,
                    'mainlineEpoch': 1,
                    'detachedEntryIds': <String>['u2'],
                    'detachedBranchIds': <String>[],
                    'unlandedBranchIds': <String>['br-1'],
                    'noOp': false,
                  },
                });
              } else if (type == 'session.branch.land') {
                events.add(<String, Object?>{
                  'type': 'session.branch.land.result',
                  'correlationId': id,
                  'payload': <String, Object?>{
                    'branchId': 'br-1',
                    'summaryEntryId': 'land-1',
                    'directInserted': false,
                    'disposedUpstream': true,
                    'mergeGroupId': 'mg-wire-1',
                    'summarized': true,
                    'mainlineEpoch': 1,
                  },
                });
              } else if (type == 'session.branch.land_batch') {
                events.add(<String, Object?>{
                  'type': 'session.branch.land_batch.result',
                  'correlationId': id,
                  'payload': <String, Object?>{
                    'mainlineEpoch': 1,
                    'mergeGroupId': 'mg-batch-1',
                    'items': <Map<String, Object?>>[
                      <String, Object?>{
                        'branchId': 'br-1',
                        'summaryEntryId': 'land-1',
                        'directInserted': false,
                        'disposedUpstream': true,
                        'summarized': true,
                      },
                    ],
                  },
                });
              } else {
                events.add(<String, Object?>{
                  'type': 'ack',
                  'correlationId': id,
                  'payload': const <String, Object?>{'ok': true},
                });
              }
            });
            return true;
          },
        );
        addTearDown(bridge.dispose);

        // Verify bridge wire payloads carry includeAnchor, mergeGroupId, skipSummarization.
        final resetRes = await bridge.resetMainline(
          sessionId: 'sess-wire',
          anchorEntryId: 'u2',
          includeAnchor: true,
        );
        expect(resetRes['unlandedBranchIds'], const <String>['br-1']);
        final resetPayload =
            sentEnvelopes.last['payload']! as Map<String, Object?>;
        expect(resetPayload['includeAnchor'], isTrue);

        final landRes = await bridge.landBranch(
          sessionId: 'sess-wire',
          branchId: 'br-1',
          mergeGroupId: 'mg-wire-1',
          skipSummarization: true,
        );
        expect(landRes['summarized'], isTrue);
        final landPayload =
            sentEnvelopes.last['payload']! as Map<String, Object?>;
        expect(landPayload['mergeGroupId'], 'mg-wire-1');
        expect(landPayload['skipSummarization'], isTrue);

        final batchRes = await bridge.landBranchesBatch(
          sessionId: 'sess-wire',
          branchIds: const <String>['br-1'],
          mergeGroupId: 'mg-batch-1',
          skipSummarization: true,
        );
        expect(batchRes['mergeGroupId'], 'mg-batch-1');
        final batchPayload =
            sentEnvelopes.last['payload']! as Map<String, Object?>;
        expect(batchPayload['mergeGroupId'], 'mg-batch-1');
        expect(batchPayload['skipSummarization'], isTrue);

        // Verify SessionController allows 10 targets and rejects 11.
        final offlineCtrl = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-cap-10',
            agentProfileId: 'codex',
            workspacePath: '/tmp/acme/demo-app',
            entries: <TranscriptEntry>[
              UserPromptEntry(id: 'u1', timestamp: t0, text: 'Root'),
            ],
            entriesLoaded: true,
            createdAt: t0,
            updatedAt: t0,
          ),
          profile: _codexProfile(),
          processRunner: _NoopProcessRunner(),
          eventBus: bus,
        );
        addTearDown(offlineCtrl.dispose);

        final tenTargets = List<BranchTargetSpec>.generate(
          10,
          (i) => BranchTargetSpec(
            agentProfileId: 'agy',
            title: 'Slot $i',
            configOverrides: <String, String>{'model': 'model-$i'},
          ),
        );
        final spawned = await offlineCtrl.broadcastPrompt(
          prompt: 'Evaluate 10 models',
          targets: tenTargets,
        );
        expect(spawned, hasLength(10));

        final elevenTargets = <BranchTargetSpec>[
          ...tenTargets,
          const BranchTargetSpec(agentProfileId: 'codex'),
        ];
        await expectLater(
          offlineCtrl.broadcastPrompt(
            prompt: 'Too many models',
            targets: elevenTargets,
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('max_fanout_targets_exceeded'),
            ),
          ),
        );

        // Verify PolyglotLocalApiService also allows 10 and rejects 11.
        final dir = Directory.systemTemp.createTempSync('polyglot_v2_api_');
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
        final manager = SessionManager(
          processRunner: runner,
          eventBus: bus,
          agentRegistry: registry,
          database: db,
        );
        addTearDown(manager.dispose);
        final sess = manager.createSession(
          profile: _codexProfile(),
          workspacePath: '/tmp/acme/demo-app',
        );
        final api = PolyglotLocalApiService(
          workspaceService: workspace,
          settingsService: settings,
          agentRegistry: registry,
          getSessionManager: () => manager,
        );
        final ok10 = await api.branchFanout(
          sessionId: sess.state.id,
          prompt: '10 targets via MCP',
          targets: List<Map<String, Object?>>.generate(
            10,
            (i) => <String, Object?>{'agentProfileId': 'agy', 'title': 'M$i'},
          ),
        );
        expect(ok10.statusCode, HttpStatus.ok);
        final bad11 = await api.branchFanout(
          sessionId: sess.state.id,
          prompt: '11 targets via MCP',
          targets: List<Map<String, Object?>>.generate(
            11,
            (i) => <String, Object?>{'agentProfileId': 'agy'},
          ),
        );
        expect(bad11.statusCode, HttpStatus.badRequest);
        expect(bad11.body['error'], contains('max_fanout_targets_exceeded'));
      },
    );

    test(
      'Provider switch stale configOptions guard (#7): SessionController, HubSessionMapper, and RelayMirrorStore never leak Antigravity models onto Grok',
      () async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        const agyConfigOptions = <ConfigOption>[
          ConfigOption(
            id: 'model',
            name: 'Model',
            category: 'model',
            type: 'select',
            currentValue: 'gemini-4-neon',
            options: <ConfigOptionChoice>[
              ConfigOptionChoice(
                value: 'gemini-4-neon',
                name: 'Gemini 4 Neon',
              ),
              ConfigOptionChoice(
                value: 'claude-opus-5-5',
                name: 'Claude Opus 5.5',
              ),
            ],
          ),
        ];

        final recordedCapabilities = <String, List<ConfigOption>>{};
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final bridge = AcpdEngineBridge.custom(
          events: events.stream,
          sendEnvelope: (env) {
            final id = env['id'] as String?;
            final type = env['type'] as String? ?? '';
            Future<void>.microtask(() {
              if (type == 'session.hydrate') {
                // Simulate Rust emitting a snapshot for the OLD provider ('agy')
                // carrying Antigravity's Gemini/Claude configOptions during hydrate!
                events.add(<String, Object?>{
                  'type': 'session.snapshot',
                  'payload': <String, Object?>{
                    'seq': 1,
                    'header': <String, Object?>{
                      'id': 'sess-v2-switch',
                      'agentId': 'agy',
                      'workspacePath': '/tmp/acme/demo-app',
                      'status': 'idle',
                    },
                    'entries': const <Object?>[],
                    'configOptions': agyConfigOptions
                        .map((c) => c.toJson())
                        .toList(growable: false),
                  },
                });
                events.add(<String, Object?>{
                  'type': 'ack',
                  'correlationId': id,
                  'payload': const <String, Object?>{'ok': true},
                });
              } else if (type == 'session.switch_provider') {
                // Simulate Rust clearing configOptions for Grok (omitted on wire!).
                events.add(<String, Object?>{
                  'type': 'session.snapshot',
                  'payload': <String, Object?>{
                    'seq': 2,
                    'header': <String, Object?>{
                      'id': 'sess-v2-switch',
                      'agentId': 'grok',
                      'workspacePath': '/tmp/acme/demo-app',
                      'status': 'idle',
                    },
                    'entries': const <Object?>[],
                  },
                });
                events.add(<String, Object?>{
                  'type': 'ack',
                  'correlationId': id,
                  'payload': const <String, Object?>{'ok': true},
                });
              } else {
                events.add(<String, Object?>{
                  'type': 'ack',
                  'correlationId': id,
                  'payload': const <String, Object?>{'ok': true},
                });
              }
            });
            return true;
          },
        );
        addTearDown(bridge.dispose);

        final ctrl = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-v2-switch',
            agentProfileId: 'agy',
            workspacePath: '/tmp/acme/demo-app',
            configOptions: agyConfigOptions,
            models: const SessionModels(
              currentModelId: 'gemini-4-neon',
              availableModels: <ModelInfo>[
                ModelInfo(modelId: 'gemini-4-neon', name: 'Gemini 4 Neon'),
              ],
            ),
            activeTierLabel: 'Google AI Ultra',
            entriesLoaded: true,
            createdAt: t0,
            updatedAt: t0,
          ),
          profile: _agyProfile(),
          acpdEngine: bridge,
          processRunner: _NoopProcessRunner(),
          eventBus: bus,
          onLiveCapabilities: ({
            required agentId,
            initResult,
            sessionResult,
            configOptions,
            commands,
          }) {
            if (configOptions != null) {
              recordedCapabilities[agentId] = configOptions;
            }
          },
        );
        addTearDown(ctrl.dispose);

        await ctrl.switchProvider(
          targetProfile: _grokProfile(),
          cachedCapabilities: null,
        );

        // 1. Grok MUST NOT inherit Antigravity's configOptions, models, or tier!
        expect(ctrl.profile.id, 'grok');
        expect(ctrl.state.agentProfileId, 'grok');
        expect(ctrl.state.configOptions, isEmpty);
        expect(ctrl.state.models, isNull);
        expect(ctrl.state.activeTierLabel, isNull);

        // 2. Hydration snapshot for 'agy' MUST NEVER poison Grok's capabilities cache!
        expect(recordedCapabilities.containsKey('grok'), isFalse);

        // 3. Stale out-of-order 'agy' snapshot arriving AFTER switching to 'grok' is dropped!
        events.add(<String, Object?>{
          'type': 'session.snapshot',
          'payload': <String, Object?>{
            'seq': 3,
            'header': <String, Object?>{
              'id': 'sess-v2-switch',
              'agentId': 'agy',
              'workspacePath': '/tmp/acme/demo-app',
              'status': 'idle',
            },
            'entries': const <Object?>[],
            'configOptions': agyConfigOptions
                .map((c) => c.toJson())
                .toList(growable: false),
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(ctrl.state.agentProfileId, 'grok');
        expect(ctrl.state.configOptions, isEmpty);
        expect(recordedCapabilities.containsKey('grok'), isFalse);

        // 4. HubSessionMapper.applySnapshot clears stale configOptions on provider change when omitted.
        const agySnap = SessionSnapshot(
          id: 'sess-map-switch',
          agentProfileId: 'agy',
          workspacePath: '/tmp/acme/demo-app',
          configOptions: agyConfigOptions,
          activeTierLabel: 'Google AI Ultra',
        );
        final mappedToGrok = HubSessionMapper.applySnapshot(
          agySnap,
          const <String, Object?>{
            'header': <String, Object?>{
              'id': 'sess-map-switch',
              'agentId': 'grok',
              'status': 'idle',
            },
            'entries': <Object?>[],
          },
        );
        expect(mappedToGrok.state.agentProfileId, 'grok');
        expect(mappedToGrok.state.configOptions, isEmpty);
        expect(mappedToGrok.state.activeTierLabel, isNull);

        // 5. RelayMirrorStore clears stale Antigravity configOptions on remote provider switch.
        final dir = Directory.systemTemp.createTempSync('polyglot_v2_mirror_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(dir.path, 'settings.json')),
        );
        await settings.load();
        final registry = AgentRegistry(
          processRunner: _NoopProcessRunner(),
          settingsService: settings,
        );
        final mirrorStore = RelayMirrorStore(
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
          onSwitchProvider: ({
            required nodeId,
            required sessionId,
            required targetAgentId,
            targetModelId,
            targetThoughtLevel,
            targetModeId,
            summaryNote,
          }) async => HubRemoteSession(
            id: sessionId,
            nodeId: nodeId,
            title: 'Remote Session',
            agentId: targetAgentId,
            status: 'idle',
          ),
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
        addTearDown(mirrorStore.dispose);

        mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-remote-1',
            payload: <String, Object?>{
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-remote-switch',
                'nodeId': 'node-remote-1',
                'agentId': 'agy',
                'title': 'Remote Session',
                'status': 'idle',
              },
              'entries': const <Object?>[],
              'configOptions': agyConfigOptions
                  .map((c) => c.toJson())
                  .toList(growable: false),
            },
          ),
        );
        final remoteCtrl = mirrorStore.controllerFor(
          'node-remote-1',
          'sess-remote-switch',
        );
        expect(remoteCtrl.state.configOptions, hasLength(1));

        await remoteCtrl.switchProvider(targetProfile: _grokProfile());
        expect(remoteCtrl.state.agentProfileId, 'grok');
        expect(remoteCtrl.state.configOptions, isEmpty);
      },
    );
  });
}
