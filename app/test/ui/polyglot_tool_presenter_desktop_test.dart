import 'dart:convert';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/l10n/generated/app_localizations.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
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

        // Expanding the row reveals the shared PolyglotToolSummaryCard with its portal chip.
        await tester.tap(find.text('Created session · Worker Fix · @node-mac-01'));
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
      'renders quiet semantic cues for UI/reasoning controls and suppresses raw JSON output dumps',
      (tester) async {
        final rawJsonOutput = jsonEncode(const <String, Object?>{
          'ok': true,
          'showChainOfThought': false,
          'previous': true,
          'changed': true,
        });
        final cotEntry = ToolCallEntry(
          id: 'tc-cot',
          toolCallId: 'call-cot',
          title: 'polyglot_app__polyglot_set_cot_visibility',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{'visible': false},
          rawOutput: rawJsonOutput,
          content: <ToolCallContent>[
            ToolCallBlockContent(TextContent(rawJsonOutput)),
          ],
          timestamp: t0,
        );
        final uiModeEntry = ToolCallEntry(
          id: 'tc-ui-mode',
          toolCallId: 'call-ui-mode',
          title: 'polyglot_set_ui_mode',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{'mode': 'studio'},
          timestamp: t0,
        );
        final effortEntry = ToolCallEntry(
          id: 'tc-effort',
          toolCallId: 'call-effort',
          title: 'polyglot_set_reasoning_effort',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{'effort': 'high'},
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
                    entry: cotEntry,
                    workspacePath: '/tmp/acme/demo-app',
                    initialExpanded: true,
                  ),
                  ToolCallRow(
                    entry: uiModeEntry,
                    workspacePath: '/tmp/acme/demo-app',
                  ),
                  ToolCallRow(
                    entry: effortEntry,
                    workspacePath: '/tmp/acme/demo-app',
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('CoT · Hidden'), findsAtLeastNWidgets(1));
        expect(find.text('UI Mode · STUDIO'), findsOneWidget);
        expect(find.text('Effort · high'), findsOneWidget);
        // Raw JSON dump is suppressed for successful UI control cues.
        expect(find.textContaining('"showChainOfThought"'), findsNothing);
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

        // 1. Explicit onOpenSessionPortal receives full target (sessionId + nodeId).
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

        // 2. When onOpenSessionPortal is omitted, TranscriptView falls back to onOpenSession.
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
  });
}
