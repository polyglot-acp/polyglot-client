import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/infra/quick_prompt_bridge.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/features/quick_prompt/quick_prompt_panel_app.dart';
import 'package:polyglot/ui/shell/app_shell.dart';

void main() {
  group('extractQuickPromptTurnView', () {
    test(
      'shows live thinking and tool steps for an active turn instead of stale previous-turn markdown',
      () {
        final now = DateTime(2026, 12, 10, 16, 50);
        final snapshot = SessionSnapshot(
          id: 's1',
          agentProfileId: 'antigravity',
          workspacePath: '/tmp/repo',
          title: 'Mac Mini Patrol Work Status',
          createdAt: now,
          updatedAt: now,
          status: SessionStatus.running,
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: now, text: 'First turn'),
            AssistantMessageEntry(
              id: 'a1',
              timestamp: now,
              text: 'Previous turn verification report',
              isStreaming: false,
            ),
            UserPromptEntry(id: 'u2', timestamp: now, text: 'Check git status'),
            ThoughtEntry(
              id: 'th1',
              timestamp: now,
              text: 'Inspecting working tree changes',
              startedAt: now,
              completedAt: now,
            ),
            ToolCallEntry(
              id: 'tc1',
              timestamp: now,
              toolCallId: 'call-1',
              title: 'git status -sb && echo done',
              status: ToolCallStatus.inProgress,
              kind: 'execute',
            ),
          ],
        );

        final view = extractQuickPromptTurnView(snapshot);
        expect(view.latestAssistantMarkdown, isNull);
        expect(view.liveState, 'working');
        expect(view.liveStatus, 'git status -sb && echo done');
        expect(view.liveSteps, hasLength(2));
        expect(view.liveSteps[0].kind, 'thought');
        expect(view.liveSteps[0].status, 'completed');
        expect(view.liveSteps[1].kind, 'tool');
        expect(view.liveSteps[1].status, 'running');
      },
    );

    test(
      'keeps latest assistant markdown and clears live steps once the turn finishes',
      () {
        final now = DateTime(2026, 12, 10, 16, 51);
        final snapshot = SessionSnapshot(
          id: 's1',
          agentProfileId: 'antigravity',
          workspacePath: '/tmp/repo',
          title: 'Patrol',
          createdAt: now,
          updatedAt: now,
          status: SessionStatus.idle,
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: now, text: 'Check git status'),
            ToolCallEntry(
              id: 'tc1',
              timestamp: now,
              toolCallId: 'call-1',
              title: 'git status -sb',
              status: ToolCallStatus.completed,
            ),
            AssistantMessageEntry(
              id: 'a1',
              timestamp: now,
              text: 'Working tree is clean.',
              isStreaming: false,
            ),
          ],
        );

        final view = extractQuickPromptTurnView(snapshot);
        expect(view.latestAssistantMarkdown, 'Working tree is clean.');
        expect(view.liveState, isNull);
        expect(view.liveStatus, isNull);
        expect(view.liveSteps, isEmpty);
      },
    );
  });

  test('QuickPromptStatePayload JSON round-trips live turn fields', () {
    const payload = QuickPromptStatePayload(
      isBusy: true,
      liveState: 'working',
      liveStatus: 'git status -sb',
      liveSteps: <QuickPromptActivityStep>[
        QuickPromptActivityStep(
          kind: 'tool',
          title: 'git status -sb',
          status: 'running',
        ),
      ],
    );

    final decoded = QuickPromptStatePayload.tryDecode(payload.encode());
    expect(decoded, isNotNull);
    expect(decoded!.isBusy, isTrue);
    expect(decoded.liveState, 'working');
    expect(decoded.liveStatus, 'git status -sb');
    expect(decoded.liveSteps, hasLength(1));
    expect(decoded.liveSteps.first.title, 'git status -sb');
    expect(decoded.hasResponsePane, isTrue);
  });

  testWidgets(
    'QuickPromptPanelApp renders live steps and dismisses on Esc even when TextField is unfocused',
    (tester) async {
      var dismissCount = 0;
      const channel = MethodChannel('polyglot/quick_prompt_panel_test');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          if (call.method == 'dismiss') {
            dismissCount++;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      final bridge = QuickPromptPanelBridge(channel: channel);
      addTearDown(bridge.dispose);

      await tester.pumpWidget(
        QuickPromptPanelApp(
          bridge: bridge,
          initialState: const QuickPromptStatePayload(
            isDark: false,
            localeCode: 'zh',
            isBusy: true,
            liveState: 'working',
            liveStatus: 'git status -sb',
            liveSteps: <QuickPromptActivityStep>[
              QuickPromptActivityStep(
                kind: 'tool',
                title: 'git status -sb',
                status: 'running',
              ),
            ],
          ),
        ),
      );
      await tester.pump();

      expect(find.text('git status -sb'), findsOneWidget);

      // Explicitly clear focus from TextField to simulate scrolling/clicking outside input.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(dismissCount, 1);
    },
  );
}
