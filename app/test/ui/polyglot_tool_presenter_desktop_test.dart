import 'dart:convert';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/l10n/generated/app_localizations.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/features/graph/turn_graph_tab.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
import 'package:polyglot/ui/shell/shell_workspace_panes.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../helpers/test_fakes.dart';

Widget _wrapApp(Widget child) => MaterialApp(
  theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'supernova'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  final t0 = DateTime.utc(2026, 4, 20, 10, 0);

  group('Desktop ToolCallRow Polyglot MCP presentation & session portals', () {
    testWidgets(
      'renders clickable session portal chip inline and in expanded card for polyglot_create_session',
      (tester) async {
        final openedTargets = <PolyglotSessionPortalTarget>[];
        final entry = ToolCallEntry(
          id: 'tc-create-sess',
          toolCallId: 'call-create-sess',
          title: 'mcp__polyglot_app__polyglot_create_session',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{
            'title': 'Worker Fix',
            'agentId': 'codex',
            'nodeId': 'node-mac-01',
          },
          rawOutput: const <String, Object?>{
            'ok': true,
            'session': <String, Object?>{
              'id': 'sess_target_001',
              'title': 'Worker Fix',
              'agentId': 'codex',
            },
          },
          timestamp: t0,
        );

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 680,
              child: ToolCallRow(
                entry: entry,
                workspacePath: '/tmp/acme/demo-app',
                onOpenSessionPortal: openedTargets.add,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('SESSION'), findsOneWidget);
        expect(
          find.text('Created session · Worker Fix · @node-mac-01'),
          findsOneWidget,
        );

        final inlinePortal = find.byKey(
          const ValueKey<String>('tool-row-portal-tc-create-sess'),
        );
        expect(inlinePortal, findsOneWidget);
        await tester.tap(inlinePortal);
        await tester.pumpAndSettle();

        expect(openedTargets, hasLength(1));
        expect(openedTargets.single.sessionId, 'sess_target_001');
        expect(openedTargets.single.nodeId, 'node-mac-01');
        expect(openedTargets.single.displayTitle, 'Worker Fix');

        await tester.tap(
          find.text('Created session · Worker Fix · @node-mac-01'),
        );
        await tester.pumpAndSettle();

        final cardPortal = find.byKey(
          const ValueKey<String>(
            'polyglot-tool-card-portal-polyglot_create_session',
          ),
        );
        expect(cardPortal, findsOneWidget);
        await tester.tap(cardPortal);
        await tester.pumpAndSettle();

        expect(openedTargets, hasLength(2));
        expect(openedTargets.last.sessionId, 'sess_target_001');
      },
    );

    testWidgets(
      'ToolCallRow stays overflow-free at 240px and 360px narrow widths',
      (tester) async {
        final openedTargets = <PolyglotSessionPortalTarget>[];
        final entry = ToolCallEntry(
          id: 'tc-narrow-portal',
          toolCallId: 'call-narrow-portal',
          title: 'polyglot_create_session',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{
            'nodeId': 'node-remote-studio-01',
            'nodeName': 'Studio Host',
          },
          rawOutput: const <String, Object?>{
            'ok': true,
            'session': <String, Object?>{
              'id': 'sess_very_long_target_identifier_001',
              'title': 'Extremely Long Session Title For Narrow Column Audit',
            },
          },
          timestamp: t0,
        );

        // 1. Narrow 240px inspector/branch column: hides inline chip to prevent overflow,
        //    and reveals full-width portal chip inside expanded summary card.
        await tester.pumpWidget(
          _wrapApp(
            Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 240,
                child: ToolCallRow(
                  entry: entry,
                  workspacePath: '/tmp/acme/demo-app',
                  onOpenSessionPortal: openedTargets.add,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('tool-row-portal-tc-narrow-portal')),
          findsNothing,
        );
        expect(
          tester.getRect(find.byType(ToolCallRow)).right,
          lessThanOrEqualTo(240.0),
        );

        await tester.tap(find.text('SESSION'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final expandedPortal = find.byKey(
          const ValueKey<String>(
            'polyglot-tool-card-portal-polyglot_create_session',
          ),
        );
        expect(expandedPortal, findsOneWidget);
        expect(tester.getRect(expandedPortal).right, lessThanOrEqualTo(240.0));
        await tester.tap(expandedPortal);
        await tester.pumpAndSettle();
        expect(openedTargets, hasLength(1));

        // 2. 360px narrow viewport: inline portal chip stays visible, clickable, and inside bounds.
        await tester.pumpWidget(
          _wrapApp(
            Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 360,
                child: ToolCallRow(
                  entry: entry,
                  workspacePath: '/tmp/acme/demo-app',
                  onOpenSessionPortal: openedTargets.add,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final inlinePortal = find.byKey(
          const ValueKey<String>('tool-row-portal-tc-narrow-portal'),
        );
        expect(inlinePortal, findsOneWidget);
        expect(tester.getRect(inlinePortal).right, lessThanOrEqualTo(360.0));
        await tester.tap(inlinePortal);
        await tester.pumpAndSettle();
        expect(openedTargets, hasLength(2));
      },
    );

    testWidgets(
      'suppresses raw JSON for successful UI controls but preserves error output for rejected reasoning effort',
      (tester) async {
        final rawSuccessJson = jsonEncode(const <String, Object?>{
          'ok': true,
          'showChainOfThought': false,
          'previous': true,
          'changed': true,
        });
        final rawRejectedJson = jsonEncode(const <String, Object?>{
          'ok': false,
          'nodeId': 'node-1',
          'sessionId': 'sess_1',
          'optionId': 'reasoning_effort',
          'reason': 'lower_bound_rejected',
          'previous': 'medium',
          'current': 'medium',
          'available': <String>['medium', 'high'],
        });

        final cotEntry = ToolCallEntry(
          id: 'tc-cot',
          toolCallId: 'call-cot',
          title: 'polyglot_app__polyglot_set_cot_visibility',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{'visible': false},
          rawOutput: rawSuccessJson,
          content: <ToolCallContent>[
            ToolCallBlockContent(TextContent(rawSuccessJson)),
          ],
          timestamp: t0,
        );
        final rejectedEffortEntry = ToolCallEntry(
          id: 'tc-effort-rejected',
          toolCallId: 'call-effort-rejected',
          title: 'polyglot_set_reasoning_effort',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{'effort': 'low'},
          rawOutput: rawRejectedJson,
          content: <ToolCallContent>[
            ToolCallBlockContent(TextContent(rawRejectedJson)),
          ],
          timestamp: t0,
        );

        final mcpErrorCotEntry = ToolCallEntry(
          id: 'tc-cot-mcp-error',
          toolCallId: 'call-cot-mcp-error',
          title: 'polyglot_set_cot_visibility',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{'visible': false},
          rawOutput: const <String, Object?>{
            'isError': true,
            'content': <Object?>[
              <String, Object?>{
                'type': 'text',
                'text': 'Reasoning visibility toggle unsupported',
              },
            ],
          },
          content: const <ToolCallContent>[
            ToolCallBlockContent(
              TextContent('Reasoning visibility toggle unsupported'),
            ),
          ],
          timestamp: t0,
        );

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 680,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ToolCallRow(
                      entry: cotEntry,
                      workspacePath: '/tmp/acme/demo-app',
                      initialExpanded: true,
                    ),
                    ToolCallRow(
                      entry: rejectedEffortEntry,
                      workspacePath: '/tmp/acme/demo-app',
                      initialExpanded: true,
                    ),
                    ToolCallRow(
                      entry: mcpErrorCotEntry,
                      workspacePath: '/tmp/acme/demo-app',
                      initialExpanded: true,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('CoT · Hidden'), findsAtLeastNWidgets(1));
        // Raw JSON dump is suppressed for successful UI control cues.
        expect(find.textContaining('"showChainOfThought"'), findsNothing);

        // Rejected TD-003 reasoning effort surfaces its error title AND keeps diagnostic output visible.
        expect(find.text('Effort · Lower-bound rejected'), findsOneWidget);
        expect(find.textContaining('lower_bound_rejected'), findsOneWidget);

        // MCP isError: true plain-text error renders failed title & preserves output.
        expect(find.text('CoT · Failed'), findsOneWidget);
        expect(
          find.textContaining('Reasoning visibility toggle unsupported'),
          findsAtLeastNWidgets(1),
        );
      },
    );

    testWidgets(
      'renders concise phone-use cues and passes 3rd-party MCP tools through untouched',
      (tester) async {
        final phoneEntry = ToolCallEntry(
          id: 'tc-phone-click',
          toolCallId: 'call-phone-click',
          title: 'polyglot_phone__pu_click',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{
            'x': 412,
            'y': 880,
            'label': 'Confirm',
          },
          timestamp: t0,
        );
        final thirdPartyEntry = ToolCallEntry(
          id: 'tc-github',
          toolCallId: 'call-github',
          title: 'github__create_issue',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{'title': 'Bug report'},
          timestamp: t0,
        );

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 680,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ToolCallRow(
                    entry: phoneEntry,
                    workspacePath: '/tmp/acme/demo-app',
                    onOpenSessionPortal: (_) {},
                  ),
                  ToolCallRow(
                    entry: thirdPartyEntry,
                    workspacePath: '/tmp/acme/demo-app',
                    onOpenSessionPortal: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('PHONE'), findsOneWidget);
        expect(find.text('Tap · Confirm (412, 880)'), findsOneWidget);
        expect(find.text('github__create_issue'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('tool-row-portal-tc-github')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'TranscriptView routes session portal chip taps through onOpenSessionPortal and falls back to onOpenSession',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final controller = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-host-1',
            agentProfileId: 'codex',
            workspacePath: '/tmp/acme/demo-app',
            title: 'Coordinator',
            entries: <TranscriptEntry>[
              UserPromptEntry(id: 'u1', timestamp: t0, text: 'Delegate task'),
              ToolCallEntry(
                id: 'tc-dispatch-1',
                toolCallId: 'call-dispatch-1',
                title: 'polyglot_send_to_session',
                kind: 'other',
                status: ToolCallStatus.completed,
                rawInput: const <String, Object?>{
                  'sessionId': 'sess_child_77',
                  'nodeId': 'node-remote-2',
                  'prompt': 'Build & verify',
                },
                rawOutput: const <String, Object?>{
                  'ok': true,
                  'session': <String, Object?>{
                    'id': 'sess_child_77',
                    'title': 'Child Worker',
                  },
                },
                timestamp: t0.add(const Duration(seconds: 1)),
              ),
            ],
            entriesLoaded: true,
            createdAt: t0,
            updatedAt: t0,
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
        addTearDown(controller.dispose);

        final composer = TextEditingController();
        final focus = FocusNode();
        addTearDown(composer.dispose);
        addTearDown(focus.dispose);

        PolyglotSessionPortalTarget? directPortal;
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
              onOpenSessionPortal: (target) => directPortal = target,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final portalChip = find.byKey(
          const ValueKey<String>('tool-row-portal-tc-dispatch-1'),
        );
        expect(portalChip, findsOneWidget);
        await tester.tap(portalChip);
        await tester.pumpAndSettle();

        expect(directPortal, isNotNull);
        expect(directPortal!.sessionId, 'sess_child_77');
        expect(directPortal!.nodeId, 'node-remote-2');
        expect(directPortal!.displayTitle, 'Child Worker');

        String? fallbackOpenedSessionId;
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
              onOpenSession: (id) => fallbackOpenedSessionId = id,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(portalChip);
        await tester.pumpAndSettle();
        expect(fallbackOpenedSessionId, 'sess_child_77');
      },
    );

    testWidgets(
      'TurnGraphTab Branch Inspector forwards onOpenSessionPortal from side-branch tool rows',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final controller = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-graph-1',
            agentProfileId: 'codex',
            workspacePath: '/tmp/acme/demo-app',
            title: 'Graph Host',
            entries: <TranscriptEntry>[
              UserPromptEntry(id: 'u1', timestamp: t0, text: 'Fan out'),
              ToolCallEntry(
                id: 'tc-branch-portal',
                toolCallId: 'call-branch-portal',
                title: 'polyglot_create_session',
                kind: 'other',
                status: ToolCallStatus.completed,
                branchId: 'br_inspect_1',
                rawOutput: const <String, Object?>{
                  'ok': true,
                  'session': <String, Object?>{
                    'id': 'sess_from_branch_99',
                    'title': 'Spawned Helper',
                  },
                },
                timestamp: t0.add(const Duration(seconds: 1)),
              ),
            ],
            sideBranches: <SideBranch>[
              SideBranch(
                branchId: 'br_inspect_1',
                anchorEntryId: 'u1',
                agentProfileId: 'codex',
                title: 'Inspector Branch',
                status: SideBranchStatus.active,
                mainlineEpoch: 0,
                createdAt: t0,
              ),
            ],
            entriesLoaded: true,
            createdAt: t0,
            updatedAt: t0,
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
        addTearDown(controller.dispose);

        PolyglotSessionPortalTarget? openedFromInspector;
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 480,
              height: 700,
              child: TurnGraphTab(
                session: controller,
                focusedBranchId: 'br_inspect_1',
                focusRevision: 1,
                onOpenSessionPortal: (target) => openedFromInspector = target,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final inspectorPortal = find.byKey(
          const ValueKey<String>('tool-row-portal-tc-branch-portal'),
        );
        expect(inspectorPortal, findsOneWidget);
        await tester.tap(inspectorPortal);
        await tester.pumpAndSettle();

        expect(openedFromInspector, isNotNull);
        expect(openedFromInspector!.sessionId, 'sess_from_branch_99');
        expect(openedFromInspector!.displayTitle, 'Spawned Helper');
      },
    );
  });

  group('Desktop shell session portal routing contract', () {
    test(
      'routes local, remote, remote+branch, and guards self-node and disconnected/unknown nodes',
      () {
        final events = <String>[];

        void dispatch(
          PolyglotSessionPortalTarget target, {
          Set<String> localSessions = const <String>{'sess_local'},
          bool connected = true,
          String? localNodeId = 'node_self',
          Set<String> remoteNodes = const <String>{'node_peer'},
          Map<String, String> remoteSessions = const <String, String>{
            'sess_remote': 'node_peer',
          },
        }) {
          handleShellSessionPortalNavigation(
            target: target,
            hasLocalSession: localSessions.contains,
            isRemoteConnected: connected,
            localNodeId: localNodeId,
            hasRemoteNode: remoteNodes.contains,
            findRemoteSessionById: (id) {
              final node = remoteSessions[id];
              return node != null ? (nodeId: node, sessionId: id) : null;
            },
            onClearActiveRemoteSession: () => events.add('clearRemote'),
            onSelectLocalSession: (id) => events.add('local:$id'),
            onSelectRemoteSession: (nodeId, sessionId) =>
                events.add('remote:$nodeId/$sessionId'),
            onOpenTurnGraph: ([sessionId, branchId]) =>
                events.add('graph:$sessionId/$branchId'),
          );
        }

        // 1. Connected remote session WITH branchId selects remote AND opens Turn Graph.
        dispatch(
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_remote',
            nodeId: 'node_peer',
            branchId: 'br_42',
          ),
        );
        expect(events, <String>[
          'remote:node_peer/sess_remote',
          'graph:null/br_42',
        ]);

        // 2. Self-node echo routes locally and NEVER calls onSelectRemoteSession.
        events.clear();
        dispatch(
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_local',
            nodeId: 'node_self',
          ),
        );
        expect(events, <String>['clearRemote', 'local:sess_local']);

        // 3. Disconnected relay refuses unknown remote target without polluting state.
        events.clear();
        dispatch(
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_remote',
            nodeId: 'node_peer',
          ),
          connected: false,
        );
        expect(events, isEmpty);

        // 4. Unknown remote node refuses remote selection without polluting state.
        events.clear();
        dispatch(
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_ghost',
            nodeId: 'node_unknown',
            branchId: 'br_99',
          ),
        );
        expect(events, isEmpty);

        // 5. Local session with branchId clears remote and opens Turn Graph.
        events.clear();
        dispatch(
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_local',
            branchId: 'br_local_1',
          ),
        );
        expect(events, <String>['clearRemote', 'graph:sess_local/br_local_1']);
      },
    );
  });
}
