import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/approval/cross_session_approval_bar.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';

Widget _wrapApp(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: buildPolyglotTheme(
    brightness: Brightness.dark,
    accentId: AppSettings.defaultAccentColorId,
  ),
  home: Scaffold(body: child),
);

void main() {
  group('M4.5 Phase 3 — UI Attribution & Approval Bar', () {
    testWidgets(
      'CrossSessionApprovalBar renders metadata and dispatches user decisions',
      (tester) async {
        CrossSessionApprovalDecision? chosen;
        String? jumpedSessionId;

        final sameProjectRequest = PendingCrossSessionDispatch(
          id: 'dispatch-1',
          callerSessionId: 'sess-alpha',
          callerSessionTitle: 'Alpha Coordinator',
          targetSessionId: 'sess-beta',
          targetSessionTitle: 'Beta Worker',
          targetProjectName: 'Polyglot',
          prompt: 'Implement hub-protocol-v1 schema and run tests.',
          delegationChain: const <String>['sess-alpha'],
          delegationDepth: 1,
          maxDelegationDepth: 2,
          isSameProject: true,
          willCreateSession: false,
          createdAt: DateTime(2026, 12, 11),
        );

        await tester.pumpWidget(
          _wrapApp(
            Center(
              child: SizedBox(
                width: 640,
                child: CrossSessionApprovalBar(
                  request: sameProjectRequest,
                  additionalPendingCount: 2,
                  onJumpToSession: (id) => jumpedSessionId = id,
                  onDecide: (decision) => chosen = decision,
                ),
              ),
            ),
          ),
        );

        expect(find.text('DISPATCH'), findsOneWidget);
        expect(find.text('Send prompt to Beta Worker'), findsOneWidget);
        expect(find.text('From: Alpha Coordinator'), findsOneWidget);
        expect(find.text('Depth 1/2'), findsOneWidget);
        expect(find.text('+2 more'), findsOneWidget);
        expect(
          find.text('Implement hub-protocol-v1 schema and run tests.'),
          findsOneWidget,
        );

        await tester.tap(find.text('From: Alpha Coordinator'));
        await tester.pump();
        expect(jumpedSessionId, 'sess-alpha');

        await tester.tap(find.text('Allow in project'));
        await tester.pump();
        expect(chosen, CrossSessionApprovalDecision.allowSameProject);

        await tester.tap(find.text('Deny'));
        await tester.pump();
        expect(chosen, CrossSessionApprovalDecision.deny);

        await tester.tap(find.text('Allow once'));
        await tester.pump();
        expect(chosen, CrossSessionApprovalDecision.allowOnce);
      },
    );

    testWidgets(
      'UserPromptCard displays clickable From session attribution pill and handles deleted origin',
      (tester) async {
        String? openedSession;
        final eventBus = AgentStateEventBus();
        addTearDown(eventBus.dispose);

        final snapshot = SessionSnapshot(
          id: 'sess-target',
          agentProfileId: 'agy',
          workspacePath: '/tmp/polyglot',
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'entry-1',
              timestamp: DateTime(2026, 12, 11, 10, 0),
              text: 'Please review PR #60',
              sourceSessionId: 'sess-origin',
              sourceSessionTitle: 'Release Planner',
              delegationDepth: 1,
            ),
          ],
        );

        final controller = SessionController.restored(
          snapshot: snapshot,
          profile: AgentPresets.agy(),
          eventBus: eventBus,
          connectAgent: ({
            required profile,
            required workingDirectory,
            executableOverride,
            onPermissionRequest,
          }) => throw UnimplementedError(),
        );
        addTearDown(controller.dispose);

        final composerCtrl = TextEditingController();
        final composerFocus = FocusNode();
        addTearDown(composerCtrl.dispose);
        addTearDown(composerFocus.dispose);

        await tester.pumpWidget(
          _wrapApp(
            TranscriptView(
              controller: controller,
              composerController: composerCtrl,
              composerFocusNode: composerFocus,
              recentWorkspaces: const [],
              onOpenDiffInReview: (_) {},
              onOpenLog: () {},
              onRetryConnect: () {},
              existingSessionIds: const <String>{'sess-origin', 'sess-target'},
              onOpenSession: (id) => openedSession = id,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final badgeFinder = find.text('From session: Release Planner');
        expect(badgeFinder, findsOneWidget);
        await tester.tap(badgeFinder);
        await tester.pump();
        expect(openedSession, 'sess-origin');

        // Re-pump with origin deleted -> tapping does not navigate.
        openedSession = null;
        await tester.pumpWidget(
          _wrapApp(
            TranscriptView(
              controller: controller,
              composerController: composerCtrl,
              composerFocusNode: composerFocus,
              recentWorkspaces: const [],
              onOpenDiffInReview: (_) {},
              onOpenLog: () {},
              onRetryConnect: () {},
              existingSessionIds: const <String>{'sess-target'},
              onOpenSession: (id) => openedSession = id,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('From session: Release Planner'), findsOneWidget);
        await tester.tap(find.text('From session: Release Planner'));
        await tester.pump();
        expect(openedSession, isNull);
      },
    );
  });
}
