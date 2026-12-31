import 'dart:convert';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/knowledge/knowledge_context_radar_hook.dart';
import 'package:polyglot/knowledge/knowledge_service.dart';
import 'package:polyglot/knowledge/knowledge_sqlite_store.dart';
import 'package:polyglot/session/hooks/session_hook_pipeline.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../helpers/fake_acpd_engine_bridge.dart';
import '../helpers/test_fakes.dart';

void main() {
  group('KnowledgeContextRadarHookPlugin', () {
    late KnowledgeService service;
    late KnowledgeContextRadarHookPlugin plugin;
    late SessionHookPipeline pipeline;

    setUp(() {
      service = KnowledgeService(
        store: KnowledgeSqliteStore.inMemory(authorityNodeId: 'desktop-radar'),
        ownsStore: true,
        clock: () => 1766800000000,
        autoCompactEnabled: false,
      );
      plugin = KnowledgeContextRadarHookPlugin(
        knowledgeService: service,
        scratchWorkspacePath: '/appData/scratch_workspace',
      );
      pipeline = SessionHookPipeline(runners: <LifecycleHookRunner>[plugin]);

      // Seed one personalMesh folder + one isolated work folder + one archived folder.
      service.commitPatch(
        CurationPatch(
          patchId: 'seed-1',
          clientOpId: 'seed-op-1',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop-radar',
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-personal',
                'name': 'Travel & Photo',
                'scope': 'personalMesh',
                'retention': 'active',
                'radarEligible': true,
                'anchorTags': <String>['travel', 'photography'],
              },
            ),
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-work',
                'name': 'Confidential Work Repo',
                'scope': 'isolated',
                'retention': 'active',
                'radarEligible': true,
                'anchorTags': <String>['prod-incident'],
              },
            ),
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-old',
                'name': 'Archived Old Trip',
                'scope': 'personalMesh',
                'retention': 'archived',
                'radarEligible': true,
              },
            ),
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'pda-phone',
                  'sessionId': 'sess-trip',
                },
                'folderId': 'fld-personal',
                'tags': <String>['travel'],
                'digestSummary': 'Booked Kyoto hotel near Kamogawa river.',
              },
            ),
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'desktop-radar',
                  'sessionId': 'sess-work-secret',
                },
                'folderId': 'fld-work',
                'tags': <String>['prod-incident'],
                'digestSummary': 'SECRET_WORK_TOKEN_ROTATION_PLAN_999',
              },
            ),
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'desktop-radar',
                  'sessionId': 'sess-archived',
                },
                'folderId': 'fld-old',
                'digestSummary': 'ARCHIVED_TRIP_SHOULD_NOT_APPEAR',
              },
            ),
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'desktop-radar',
                  'sessionId': 'sess-active-personal',
                },
                'folderId': 'fld-personal',
                'digestSummary': 'CURRENT_SESSION_OWN_DIGEST_EXCLUDED',
              },
            ),
          ],
          createdAtMs: 1766800000000,
        ),
      );
    });

    tearDown(() {
      service.dispose();
    });

    test('subscribes to before_prompt with fail_open policy', () {
      final subs = pipeline.collectProtocolSubscriptions();
      expect(subs, hasLength(1));
      expect(subs.single.event, ProtocolHookEvent.beforePrompt);
      expect(subs.single.failurePolicy, HookFailurePolicy.failOpen);
    });

    test('enforces strict zero-bleed for isolated folders and coding workspaces', () async {
      // 1. Session explicitly filed in isolated folder gets ZERO radar injection.
      final workResult = await pipeline.evaluateProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-work',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-work-secret',
          workspacePath: '',
          agentId: 'agy',
          timeoutMs: 500,
          prompt: 'Debug the gateway timeout.',
        ),
      );
      expect(workResult.action, HookAction.continueAction);
      expect(workResult.prompt, isNull);
      expect(workResult.blocks, isNull);

      // 2. Unfiled coding repository workspace is implicitly isolated (zero personal bleed).
      final repoResult = await pipeline.evaluateProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-repo',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-unfiled-code',
          workspacePath: '/repos/acme-backend',
          agentId: 'agy',
          timeoutMs: 500,
          prompt: 'Refactor SQL query.',
        ),
      );
      expect(repoResult.action, HookAction.continueAction);
      expect(repoResult.prompt, isNull);
      expect(repoResult.blocks, isNull);

      // 3. Personal mesh session receives personal digests strictly via `<polyglot_context_radar>`
      //    in `blocks` while keeping visible `prompt == null` (unmutated).
      final personalResult = await pipeline.evaluateProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-personal',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-active-personal',
          workspacePath: '/appData/scratch_workspace',
          agentId: 'agy',
          timeoutMs: 500,
          prompt: 'Any restaurant tips?',
        ),
      );
      expect(personalResult.action, HookAction.continueAction);
      expect(personalResult.prompt, isNull);
      expect(personalResult.blocks, isNotNull);
      expect(personalResult.blocks, hasLength(2));
      final radarText = (personalResult.blocks!.first as TextContent).text;
      final userText = (personalResult.blocks!.last as TextContent).text;
      expect(radarText, startsWith('<polyglot_context_radar>\n'));
      expect(radarText, endsWith('\n</polyglot_context_radar>'));
      expect(radarText, contains('[Polyglot Context Radar | rev=1]'));
      expect(radarText, contains('Travel & Photo'));
      expect(radarText, contains('polyglot_taxonomy_file_session'));
      expect(radarText, contains('polyglot_kb_crystallize'));
      expect(radarText, contains('Booked Kyoto hotel near Kamogawa river.'));
      expect(radarText, isNot(contains('SECRET_WORK_TOKEN_ROTATION_PLAN_999')));
      expect(radarText, isNot(contains('Confidential Work Repo')));
      expect(radarText, isNot(contains('ARCHIVED_TRIP_SHOULD_NOT_APPEAR')));
      expect(radarText, isNot(contains('CURRENT_SESSION_OWN_DIGEST_EXCLUDED')));
      expect(userText, 'Any restaurant tips?');

      // 4. Side-branch calls never receive mainline radar injection.
      final branchResult = await pipeline.evaluateProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-branch',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-active-personal',
          workspacePath: '/appData/scratch_workspace',
          agentId: 'agy',
          branchScope: HookBranchScope.sideBranch,
          timeoutMs: 500,
          prompt: 'Side branch check.',
        ),
      );
      expect(branchResult.prompt, isNull);
      expect(branchResult.blocks, isNull);
    });

    test('injects tagged radar into multimodal blocks when prompt is null', () async {
      final res = await pipeline.evaluateProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-blocks',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-fresh-chat',
          workspacePath: '/appData/scratch_workspace',
          agentId: 'agy',
          timeoutMs: 500,
          blocks: <ContentBlock>[TextContent('Look at this photo')],
        ),
      );
      expect(res.action, HookAction.continueAction);
      expect(res.prompt, isNull);
      expect(res.blocks, isNotNull);
      expect(res.blocks, hasLength(2));
      final radarBlock = (res.blocks!.first as TextContent).text;
      expect(radarBlock, startsWith('<polyglot_context_radar>\n'));
      expect(radarBlock, endsWith('\n</polyglot_context_radar>'));
      expect(radarBlock, contains('Booked Kyoto hotel'));
      expect((res.blocks!.last as TextContent).text, 'Look at this photo');
    });

    test('deduplicates per session + rev and resets on rev bump, compaction, provider handoff, and session end', () async {
      // Advance knowledge store from rev=1 -> rev=3.
      service.commitPatch(
        CurationPatch(
          patchId: 'seed-rev-2',
          clientOpId: 'seed-op-2',
          baseRev: service.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop-radar',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'pda-phone',
                  'sessionId': 'sess-trip-2',
                },
                'folderId': 'fld-personal',
                'digestSummary': 'Reserved Uji matcha tasting for afternoon.',
              },
            ),
          ],
          createdAtMs: 1766800001000,
        ),
      );
      service.commitPatch(
        CurationPatch(
          patchId: 'seed-rev-3',
          clientOpId: 'seed-op-3',
          baseRev: service.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop-radar',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'pda-phone',
                  'sessionId': 'sess-trip-3',
                },
                'folderId': 'fld-personal',
                'digestSummary': 'Checked Shinkansen timetable from Tokyo.',
              },
            ),
          ],
          createdAtMs: 1766800002000,
        ),
      );
      expect(service.currentRev, 3);

      HostHookInvokePayload makeInvoke({
        required String invId,
        required String sessionId,
        required String prompt,
        String agentId = 'agy',
      }) => HostHookInvokePayload(
        invocationId: invId,
        event: ProtocolHookEvent.beforePrompt,
        sessionId: sessionId,
        workspacePath: '/appData/scratch_workspace',
        agentId: agentId,
        timeoutMs: 500,
        prompt: prompt,
      );

      // Turn 1 with rev=3 injects via blocks only (`prompt == null`).
      final turn1Direct = await plugin.onProtocolHook(
        makeInvoke(invId: 'inv-t1', sessionId: 'sess-dedup', prompt: 'Turn 1'),
      );
      expect(turn1Direct, isNotNull);
      expect(turn1Direct!.prompt, isNull);
      expect(turn1Direct.blocks, hasLength(2));
      expect(
        (turn1Direct.blocks!.first as TextContent).text,
        contains('[Polyglot Context Radar | rev=3]'),
      );
      expect((turn1Direct.blocks!.last as TextContent).text, 'Turn 1');
      expect(plugin.lastInjectedRevForSession('sess-dedup'), 3);

      // Turns 2, 3, 4 with rev=3 return null (deduped).
      for (var turn = 2; turn <= 4; turn++) {
        final direct = await plugin.onProtocolHook(
          makeInvoke(
            invId: 'inv-t$turn',
            sessionId: 'sess-dedup',
            prompt: 'Turn $turn',
          ),
        );
        expect(direct, isNull, reason: 'Turn $turn at rev=3 must be deduped');
        final viaPipeline = await pipeline.evaluateProtocolHook(
          makeInvoke(
            invId: 'inv-pipe-t$turn',
            sessionId: 'sess-dedup',
            prompt: 'Turn $turn',
          ),
        );
        expect(viaPipeline.prompt, isNull);
        expect(viaPipeline.blocks, isNull);
      }

      // Independent session at rev=3 still receives its initial injection.
      final otherSession = await plugin.onProtocolHook(
        makeInvoke(
          invId: 'inv-other',
          sessionId: 'sess-independent',
          prompt: 'Hello from other session',
        ),
      );
      expect(otherSession, isNotNull);
      expect(otherSession!.prompt, isNull);
      expect(
        (otherSession.blocks!.first as TextContent).text,
        contains('[Polyglot Context Radar | rev=3]'),
      );

      // Bumping store to rev=4 injects once again, then dedupes next turn.
      service.commitPatch(
        CurationPatch(
          patchId: 'seed-rev-4',
          clientOpId: 'seed-op-4',
          baseRev: service.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop-radar',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'pda-phone',
                  'sessionId': 'sess-trip-4',
                },
                'folderId': 'fld-personal',
                'digestSummary': 'Added Arashiyama sunrise photo spot.',
              },
            ),
          ],
          createdAtMs: 1766800003000,
        ),
      );
      expect(service.currentRev, 4);

      final turn5 = await plugin.onProtocolHook(
        makeInvoke(invId: 'inv-t5', sessionId: 'sess-dedup', prompt: 'Turn 5'),
      );
      expect(turn5, isNotNull);
      expect(turn5!.prompt, isNull);
      expect(
        (turn5.blocks!.first as TextContent).text,
        contains('[Polyglot Context Radar | rev=4]'),
      );
      expect(
        (turn5.blocks!.first as TextContent).text,
        contains('Added Arashiyama sunrise photo spot.'),
      );
      expect(
        await plugin.onProtocolHook(
          makeInvoke(invId: 'inv-t6', sessionId: 'sess-dedup', prompt: 'Turn 6'),
        ),
        isNull,
      );

      // Compaction lifecycle reset allows re-injection at the same rev=4.
      pipeline.notifySessionContextReset(
        sessionId: 'sess-dedup',
        reason: 'compaction',
      );
      expect(plugin.lastInjectedRevForSession('sess-dedup'), isNull);
      final afterCompact = await plugin.onProtocolHook(
        makeInvoke(
          invId: 'inv-compact',
          sessionId: 'sess-dedup',
          prompt: 'Post-compaction turn',
        ),
      );
      expect(afterCompact, isNotNull);
      expect(afterCompact!.prompt, isNull);
      expect(
        (afterCompact.blocks!.first as TextContent).text,
        contains('[Polyglot Context Radar | rev=4]'),
      );
      expect(
        await plugin.onProtocolHook(
          makeInvoke(
            invId: 'inv-compact-2',
            sessionId: 'sess-dedup',
            prompt: 'Second post-compaction turn',
          ),
        ),
        isNull,
      );

      // Provider handoff reset (both explicit notification and agentId change) re-injects once.
      pipeline.notifySessionContextReset(
        sessionId: 'sess-dedup',
        reason: 'provider_handoff',
      );
      final afterHandoffNotify = await plugin.onProtocolHook(
        makeInvoke(
          invId: 'inv-handoff-1',
          sessionId: 'sess-dedup',
          prompt: 'After handoff notification',
          agentId: 'codex',
        ),
      );
      expect(afterHandoffNotify, isNotNull);
      expect(afterHandoffNotify!.prompt, isNull);
      expect(
        await plugin.onProtocolHook(
          makeInvoke(
            invId: 'inv-handoff-2',
            sessionId: 'sess-dedup',
            prompt: 'Same provider deduped',
            agentId: 'codex',
          ),
        ),
        isNull,
      );
      // Switching agentId directly also triggers re-injection even without explicit reset.
      final implicitProviderSwitch = await plugin.onProtocolHook(
        makeInvoke(
          invId: 'inv-handoff-3',
          sessionId: 'sess-dedup',
          prompt: 'Switched back to agy',
          agentId: 'agy',
        ),
      );
      expect(implicitProviderSwitch, isNotNull);
      expect(implicitProviderSwitch!.prompt, isNull);

      // Session end clears tracked state.
      await pipeline.runSessionEnd(
        const SessionEndHookContext(
          sessionId: 'sess-dedup',
          agentId: 'agy',
          workspacePath: '/appData/scratch_workspace',
        ),
      );
      expect(plugin.lastInjectedRevForSession('sess-dedup'), isNull);
    });

    test('strictly bounds radar to <= 1536 UTF-8 bytes and executes in < 5 ms', () async {
      // Populate 15 personalMesh folders and 60 multibyte digests.
      final ops = <CurationOp>[];
      for (var f = 1; f <= 15; f++) {
        ops.add(
          CurationOp(
            op: 'upsert_folder',
            fields: <String, Object?>{
              'folderId': 'fld-mesh-$f',
              'name': 'Topic Folder #$f 主题分类',
              'scope': 'personalMesh',
              'retention': 'active',
              'radarEligible': true,
              'anchorTags': <String>['tag-a-$f', 'tag-b-$f'],
            },
          ),
        );
      }
      for (var s = 1; s <= 60; s++) {
        ops.add(
          CurationOp(
            op: 'file_session',
            fields: <String, Object?>{
              'anchor': <String, Object?>{
                'nodeId': 'pda-node',
                'sessionId': 'sess-bulk-$s',
              },
              'folderId': 'fld-mesh-${(s % 15) + 1}',
              'digestSummary':
                  '中文多字节摘要 #$s: Discussed itinerary, coffee beans, lens choice, and weekend plans in detail.',
            },
          ),
        );
      }
      service.commitPatch(
        CurationPatch(
          patchId: 'bulk-seed',
          clientOpId: 'bulk-op',
          baseRev: service.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop-radar',
          ops: ops,
          createdAtMs: 1766800005000,
        ),
      );

      // Warm up one call, then measure median / single execution latency.
      final warmup = plugin.buildRadarForContext(
        sessionId: 'sess-new',
        workspacePath: '/appData/scratch_workspace',
      );
      expect(warmup.isolated, isFalse);
      expect(warmup.utf8ByteLength, lessThanOrEqualTo(1536));
      expect(utf8.encode(warmup.promptText).length, lessThanOrEqualTo(1536));
      expect(warmup.utf8ByteLength, greaterThan(200));

      final sw = Stopwatch()..start();
      const iterations = 10;
      for (var i = 0; i < iterations; i++) {
        final res = await pipeline.evaluateProtocolHook(
          HostHookInvokePayload(
            invocationId: 'inv-perf-$i',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 'sess-perf-$i',
            workspacePath: '/appData/scratch_workspace',
            agentId: 'agy',
            timeoutMs: 500,
            prompt: 'Quick question',
          ),
        );
        expect(res.prompt, isNull);
        expect(res.blocks, isNotNull);
        expect(res.blocks, hasLength(2));
        final wrapped = (res.blocks!.first as TextContent).text;
        expect(wrapped, startsWith('<polyglot_context_radar>\n'));
        expect(wrapped, endsWith('\n</polyglot_context_radar>'));
        final innerRadar = wrapped.substring(
          '<polyglot_context_radar>\n'.length,
          wrapped.length - '\n</polyglot_context_radar>'.length,
        );
        expect(utf8.encode(innerRadar).length, lessThanOrEqualTo(1536));
        expect((res.blocks!.last as TextContent).text, 'Quick question');
      }
      sw.stop();
      final avgMs = sw.elapsedMicroseconds / (iterations * 1000.0);
      expect(
        avgMs,
        lessThan(5.0),
        reason: 'Expected < 5 ms per before_prompt radar injection, got ${avgMs.toStringAsFixed(2)} ms',
      );
    });

    test('SessionRustRuntimeBridge compaction and provider_handoff deltas reset radar deduplication', () async {
      final fakeEngine = FakeAcpdEngineBridge();
      final eventBus = AgentStateEventBus();
      final controller = SessionController(
        id: 'sess-bridge-reset',
        profile: AgentPresets.agy(),
        workspacePath: '/appData/scratch_workspace',
        processRunner: const NoopProcessRunner(),
        eventBus: eventBus,
        acpdEngine: fakeEngine.bridge,
        hookPipeline: pipeline,
      );
      addTearDown(() async {
        await controller.close();
        await eventBus.dispose();
        fakeEngine.dispose();
      });

      await controller.ensureRustEngineHydrated();

      const invoke = HostHookInvokePayload(
        invocationId: 'inv-bridge-1',
        event: ProtocolHookEvent.beforePrompt,
        sessionId: 'sess-bridge-reset',
        workspacePath: '/appData/scratch_workspace',
        agentId: 'agy',
        timeoutMs: 500,
        prompt: 'First prompt',
      );

      // Initial injection succeeds, second prompt at same rev is deduped.
      expect(await plugin.onProtocolHook(invoke), isNotNull);
      expect(await plugin.onProtocolHook(invoke), isNull);

      // Compaction completion delta resets deduplication for this session.
      fakeEngine.emitDelta('sess-bridge-reset', <Map<String, Object?>>[
        <String, Object?>{
          'op': 'entry_append',
          'entry': <String, Object?>{
            'id': 'cmp-1',
            'type': 'compaction',
            'timestamp': '2026-12-27T00:00:00Z',
            'status': 'completed',
            'trigger': 'manual',
            'summary': 'Compacted prior turns.',
          },
        },
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(plugin.lastInjectedRevForSession('sess-bridge-reset'), isNull);
      expect(await plugin.onProtocolHook(invoke), isNotNull);
      expect(await plugin.onProtocolHook(invoke), isNull);

      // Provider handoff delta also resets deduplication for this session.
      fakeEngine.emitDelta('sess-bridge-reset', <Map<String, Object?>>[
        <String, Object?>{
          'op': 'entry_append',
          'entry': <String, Object?>{
            'id': 'ho-1',
            'type': 'provider_handoff',
            'timestamp': '2026-12-27T00:01:00Z',
            'fromAgentId': 'agy',
            'toAgentId': 'codex',
            'toAgentName': 'Codex',
          },
        },
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(plugin.lastInjectedRevForSession('sess-bridge-reset'), isNull);
    });
  });
}
