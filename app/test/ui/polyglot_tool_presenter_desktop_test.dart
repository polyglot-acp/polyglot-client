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

final _t0 = DateTime.utc(2026, 4, 20, 10, 0);

Widget _wrapApp(Widget child) => MaterialApp(
  theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'supernova'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

ToolCallEntry _toolEntry({
  required String id,
  required String title,
  String kind = 'other',
  ToolCallStatus status = ToolCallStatus.completed,
  Object? rawInput,
  Object? rawOutput,
  List<ToolCallContent> content = const <ToolCallContent>[],
  String? branchId,
}) => ToolCallEntry(
  id: id,
  toolCallId: 'call-$id',
  title: title,
  kind: kind,
  status: status,
  rawInput: rawInput,
  rawOutput: rawOutput,
  content: content,
  branchId: branchId,
  timestamp: _t0,
);

SessionController _restoredController({
  required AgentStateEventBus bus,
  required String id,
  required String title,
  required List<TranscriptEntry> entries,
  List<SideBranch> sideBranches = const <SideBranch>[],
}) => SessionController.restored(
  snapshot: SessionSnapshot(
    id: id,
    agentProfileId: 'codex',
    workspacePath: '/tmp/acme/demo-app',
    title: title,
    entries: entries,
    sideBranches: sideBranches,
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
  group('Desktop ToolCallRow Polyglot MCP presentation & session portals', () {
    testWidgets(
      'renders clickable session portals (including agy kind:execute) and ignores shell commands',
      (tester) async {
        final openedTargets = <PolyglotSessionPortalTarget>[];
        final created = _toolEntry(
          id: 'tc-create',
          title: 'mcp__polyglot_app__polyglot_create_session',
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
        );
        // Real agy acp MCP wire shape: kind='execute' + 'MCP Tool <name>'
        final agyExecute = _toolEntry(
          id: 'tc-agy-exec',
          title: 'MCP Tool polyglot_send_to_session',
          kind: 'execute',
          rawInput: const <String, Object?>{'sessionId': 'sess_agy_2'},
          rawOutput: const <String, Object?>{
            'ok': true,
            'session': <String, Object?>{
              'id': 'sess_agy_2',
              'title': 'Agy Peer',
            },
          },
        );
        final shellExec = _toolEntry(
          id: 'tc-shell',
          title: 'pu_status',
          kind: 'execute',
          rawInput: const <String, Object?>{'command': 'pu_status --json'},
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
                      entry: created,
                      workspacePath: '/tmp/acme/demo-app',
                      onOpenSessionPortal: openedTargets.add,
                    ),
                    ToolCallRow(
                      entry: agyExecute,
                      workspacePath: '/tmp/acme/demo-app',
                      onOpenSessionPortal: openedTargets.add,
                    ),
                    ToolCallRow(
                      entry: shellExec,
                      workspacePath: '/tmp/acme/demo-app',
                      onOpenSessionPortal: openedTargets.add,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Created session · Worker Fix · @node-mac-01'),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey<String>('tool-row-portal-tc-create')));
        await tester.pumpAndSettle();
        expect(openedTargets.single.sessionId, 'sess_target_001');
        expect(openedTargets.single.nodeId, 'node-mac-01');

        // Expand card and tap card portal
        await tester.tap(find.text('Created session · Worker Fix · @node-mac-01'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey<String>(
              'polyglot-tool-card-portal-polyglot_create_session',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(openedTargets, hasLength(2));

        // agy execute portal navigates cleanly; shell execute stays non-classified.
        await tester.tap(find.byKey(const ValueKey<String>('tool-row-portal-tc-agy-exec')));
        await tester.pumpAndSettle();
        expect(openedTargets.last.sessionId, 'sess_agy_2');
        expect(find.text('PHONE'), findsNothing);
      },
    );

    testWidgets(
      'ToolCallRow stays overflow-free at 240px and 360px narrow widths',
      (tester) async {
        final openedTargets = <PolyglotSessionPortalTarget>[];
        final entry = _toolEntry(
          id: 'tc-narrow',
          title: 'polyglot_create_session',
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
        );

        // 240px column: hides inline chip, reveals full-width portal in expanded card.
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
        expect(find.byKey(const ValueKey<String>('tool-row-portal-tc-narrow')), findsNothing);
        expect(tester.getRect(find.byType(ToolCallRow)).right, lessThanOrEqualTo(240.0));

        await tester.tap(find.text('SESSION'));
        await tester.pumpAndSettle();
        final expandedPortal = find.byKey(
          const ValueKey<String>('polyglot-tool-card-portal-polyglot_create_session'),
        );
        expect(tester.getRect(expandedPortal).right, lessThanOrEqualTo(240.0));
        await tester.tap(expandedPortal);
        await tester.pumpAndSettle();
        expect(openedTargets, hasLength(1));

        // 360px column: inline portal chip stays visible and inside bounds.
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
        final inlinePortal = find.byKey(const ValueKey<String>('tool-row-portal-tc-narrow'));
        expect(tester.getRect(inlinePortal).right, lessThanOrEqualTo(360.0));
        await tester.tap(inlinePortal);
        await tester.pumpAndSettle();
        expect(openedTargets, hasLength(2));
      },
    );

    testWidgets(
      'suppresses raw JSON on UI success, surfaces errors across all 3 families, and passes 3rd-party tools through',
      (tester) async {
        final okCotJson = jsonEncode(const <String, Object?>{
          'ok': true,
          'showChainOfThought': false,
          'changed': true,
        });
        final rejectedEffortJson = jsonEncode(const <String, Object?>{
          'ok': false,
          'reason': 'lower_bound_rejected',
          'current': 'medium',
        });
        final deniedSendJson = jsonEncode(const <String, Object?>{
          'ok': false,
          'denied': true,
          'error': 'cross_session_policy_denied',
        });

        final entries = <ToolCallEntry>[
          _toolEntry(
            id: 'tc-cot',
            title: 'polyglot_app__polyglot_set_cot_visibility',
            rawInput: const <String, Object?>{'visible': false},
            rawOutput: okCotJson,
            content: <ToolCallContent>[ToolCallBlockContent(TextContent(okCotJson))],
          ),
          _toolEntry(
            id: 'tc-effort-err',
            title: 'polyglot_set_reasoning_effort',
            rawInput: const <String, Object?>{'effort': 'low'},
            rawOutput: rejectedEffortJson,
            content: <ToolCallContent>[
              ToolCallBlockContent(TextContent(rejectedEffortJson)),
            ],
          ),
          _toolEntry(
            id: 'tc-send-denied',
            title: 'polyglot_send_to_session',
            rawInput: const <String, Object?>{'sessionId': 'sess_denied_1'},
            rawOutput: <String, Object?>{
              'isError': true,
              'content': <Object?>[
                <String, Object?>{'type': 'text', 'text': deniedSendJson},
              ],
            },
            content: <ToolCallContent>[
              ToolCallBlockContent(TextContent(deniedSendJson)),
            ],
          ),
          _toolEntry(
            id: 'tc-send-acp-failed',
            title: 'MCP Tool polyglot_send_to_session',
            kind: 'execute',
            status: ToolCallStatus.failed,
            rawInput: const <String, Object?>{'sessionId': 'sess_missing_404'},
            rawOutput: 'Permission rejected',
          ),
          _toolEntry(
            id: 'tc-phone',
            title: 'polyglot_phone__pu_click',
            rawInput: const <String, Object?>{'x': 412, 'y': 880, 'label': 'Confirm'},
          ),
          _toolEntry(
            id: 'tc-github',
            title: 'github__create_issue',
            rawInput: const <String, Object?>{'title': 'Bug report'},
          ),
        ];

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 680,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final entry in entries)
                      ToolCallRow(
                        entry: entry,
                        workspacePath: '/tmp/acme/demo-app',
                        initialExpanded: entry.id != 'tc-phone' && entry.id != 'tc-github',
                        onOpenSessionPortal: (_) {},
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('CoT · Hidden'), findsAtLeastNWidgets(1));
        expect(find.textContaining('"showChainOfThought"'), findsNothing);

        expect(find.text('Effort · Lower-bound rejected'), findsOneWidget);
        expect(find.textContaining('lower_bound_rejected'), findsOneWidget);

        // Denied & ACP-failed session portals surface error titles and suppress dead portal chips.
        expect(find.text('Send to session · Denied'), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('tool-row-portal-tc-send-denied')), findsNothing);
        expect(find.textContaining('cross_session_policy_denied'), findsAtLeastNWidgets(1));

        expect(find.text('Send to session · Failed'), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('tool-row-portal-tc-send-acp-failed')), findsNothing);
        expect(find.textContaining('Permission rejected'), findsAtLeastNWidgets(1));

        expect(find.text('PHONE'), findsOneWidget);
        expect(find.text('Tap · Confirm (412, 880)'), findsOneWidget);
        expect(find.text('github__create_issue'), findsOneWidget);
      },
    );

    testWidgets(
      'TranscriptView and TurnGraphTab forward onOpenSessionPortal and TranscriptView falls back to onOpenSession',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final controller = _restoredController(
          bus: bus,
          id: 'sess-host-1',
          title: 'Coordinator',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: _t0, text: 'Delegate'),
            _toolEntry(
              id: 'tc-dispatch',
              title: 'polyglot_send_to_session',
              rawInput: const <String, Object?>{
                'sessionId': 'sess_child_77',
                'nodeId': 'node-remote-2',
              },
              rawOutput: const <String, Object?>{
                'ok': true,
                'session': <String, Object?>{
                  'id': 'sess_child_77',
                  'title': 'Child Worker',
                },
              },
            ),
            _toolEntry(
              id: 'tc-branch-portal',
              title: 'polyglot_create_session',
              branchId: 'br_inspect_1',
              rawOutput: const <String, Object?>{
                'ok': true,
                'session': <String, Object?>{
                  'id': 'sess_from_branch_99',
                  'title': 'Spawned Helper',
                },
              },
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
              createdAt: _t0,
            ),
          ],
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
              onOpenSessionPortal: (t) => directPortal = t,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final chip = find.byKey(const ValueKey<String>('tool-row-portal-tc-dispatch'));
        await tester.tap(chip);
        await tester.pumpAndSettle();
        expect(directPortal?.sessionId, 'sess_child_77');
        expect(directPortal?.nodeId, 'node-remote-2');

        String? fallbackSessionId;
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
              onOpenSession: (id) => fallbackSessionId = id,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(chip);
        await tester.pumpAndSettle();
        expect(fallbackSessionId, 'sess_child_77');

        PolyglotSessionPortalTarget? inspectorPortal;
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 480,
              height: 700,
              child: TurnGraphTab(
                session: controller,
                focusedBranchId: 'br_inspect_1',
                focusRevision: 1,
                onOpenSessionPortal: (t) => inspectorPortal = t,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('tool-row-portal-tc-branch-portal')),
        );
        await tester.pumpAndSettle();
        expect(inspectorPortal?.sessionId, 'sess_from_branch_99');
      },
    );
  });

  group('Desktop shell session portal routing contract', () {
    test(
      'routes local, remote, remote+branch, activeRemoteSession fallback, and guards invalid nodes',
      () {
        final events = <String>[];

        void dispatch(
          PolyglotSessionPortalTarget target, {
          Set<String> localSessions = const <String>{'sess_local'},
          bool connected = true,
          String? localNodeId = 'node_self',
          ({String nodeId, String sessionId})? activeRemoteSession,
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
            activeRemoteSession: activeRemoteSession,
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

        // 1. Connected remote + branch selects remote AND opens Turn Graph.
        dispatch(
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_remote',
            nodeId: 'node_peer',
            branchId: 'br_42',
          ),
        );
        expect(events, <String>['remote:node_peer/sess_remote', 'graph:null/br_42']);

        // 2. Self-node echo routes locally.
        events.clear();
        dispatch(
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_local',
            nodeId: 'node_self',
          ),
        );
        expect(events, <String>['clearRemote', 'local:sess_local']);

        // 3. Disconnected relay or unknown node refuses without state pollution.
        events.clear();
        dispatch(
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_remote',
            nodeId: 'node_peer',
          ),
          connected: false,
        );
        dispatch(
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_ghost',
            nodeId: 'node_unknown',
            branchId: 'br_99',
          ),
        );
        expect(events, isEmpty);

        // 4. Local session + branch clears remote and opens Turn Graph.
        events.clear();
        dispatch(
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_local',
            branchId: 'br_local_1',
          ),
        );
        expect(events, <String>['clearRemote', 'graph:sess_local/br_local_1']);

        // 5. Remote-local MCP call omitting nodeId for a session beyond top-50
        //    inventory cache falls back to activeRemoteSession's node (R3).
        events.clear();
        dispatch(
          const PolyglotSessionPortalTarget(sessionId: 'sess_uncached_remote_51'),
          activeRemoteSession: (nodeId: 'node_peer', sessionId: 'sess_remote'),
        );
        expect(events, <String>['remote:node_peer/sess_uncached_remote_51']);

        // 6. Tapping a branch on the already-active remote mirror opens Turn Graph directly.
        events.clear();
        dispatch(
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_uncached_remote_51',
            branchId: 'br_remote_1',
          ),
          activeRemoteSession: (
            nodeId: 'node_peer',
            sessionId: 'sess_uncached_remote_51',
          ),
        );
        expect(events, <String>['graph:null/br_remote_1']);
      },
    );
  });
}
