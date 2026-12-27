import 'dart:convert';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/knowledge/knowledge_context_radar_hook.dart';
import 'package:polyglot/knowledge/knowledge_service.dart';
import 'package:polyglot/knowledge/knowledge_sqlite_store.dart';
import 'package:polyglot/session/hooks/session_hook_pipeline.dart';
import 'package:polyglot_core/polyglot_core.dart';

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

      // 3. Personal mesh session receives personal digests, NEVER isolated/archived/own digests.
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
      expect(personalResult.prompt, isNotNull);
      expect(personalResult.prompt!, contains('[Polyglot Context Radar | rev=1]'));
      expect(personalResult.prompt!, contains('Travel & Photo'));
      expect(personalResult.prompt!, contains('Booked Kyoto hotel near Kamogawa river.'));
      expect(personalResult.prompt!, endsWith('Any restaurant tips?'));
      expect(personalResult.prompt!, isNot(contains('SECRET_WORK_TOKEN_ROTATION_PLAN_999')));
      expect(personalResult.prompt!, isNot(contains('Confidential Work Repo')));
      expect(personalResult.prompt!, isNot(contains('ARCHIVED_TRIP_SHOULD_NOT_APPEAR')));
      expect(personalResult.prompt!, isNot(contains('CURRENT_SESSION_OWN_DIGEST_EXCLUDED')));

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
    });

    test('injects radar into multimodal blocks when prompt is null', () async {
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
      expect(res.blocks, isNotNull);
      expect(res.blocks, hasLength(2));
      expect((res.blocks!.first as TextContent).text, contains('Booked Kyoto hotel'));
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
            sessionId: 'sess-perf',
            workspacePath: '/appData/scratch_workspace',
            agentId: 'agy',
            timeoutMs: 500,
            prompt: 'Quick question',
          ),
        );
        expect(res.prompt, isNotNull);
        final injectedRadar = res.prompt!.substring(
          0,
          res.prompt!.length - '\n\nQuick question'.length,
        );
        expect(utf8.encode(injectedRadar).length, lessThanOrEqualTo(1536));
      }
      sw.stop();
      final avgMs = sw.elapsedMicroseconds / (iterations * 1000.0);
      expect(
        avgMs,
        lessThan(5.0),
        reason: 'Expected < 5 ms per before_prompt radar injection, got ${avgMs.toStringAsFixed(2)} ms',
      );
    });
  });
}
