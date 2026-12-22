import 'dart:ui' show PointerDeviceKind;

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/desktop_window.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/glow_layer.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';

final class _NoopProcessRunner implements ProcessRunner {
  const _NoopProcessRunner();

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => null;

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
  }) => throw UnimplementedError();
}

Future<void> _mouseDragSelect(
  WidgetTester tester,
  Offset start,
  Offset end, {
  int steps = 4,
}) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: start);
  addTearDown(gesture.removePointer);
  await gesture.down(start);
  await tester.pump(const Duration(milliseconds: 32));
  for (var i = 1; i <= steps; i++) {
    final t = i / steps;
    await gesture.moveTo(Offset.lerp(start, end, t)!);
    await tester.pump(const Duration(milliseconds: 32));
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

Widget _wrapApp(Widget child) => MaterialApp(
  theme: buildPolyglotTheme(brightness: Brightness.light, accentId: 'supernova'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(
    body: PolyglotWindowScope(
      isWindowFocused: true,
      glowEnabled: false,
      fileIconThemeId: 'catppuccin',
      accentId: 'supernova',
      child: child,
    ),
  ),
);

void main() {
  testWidgets(
    'Inline code in wrapped CJK paragraph copies in exact reading order (no jump to end)',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      String selected = '';
      await tester.pumpWidget(
        _wrapApp(
          Center(
            child: SizedBox(
              width: 340,
              child: PolyglotMarkdownView(
                data:
                    '不用推翻现在基于 `gpt_markdown` 的架构。我把视觉与选中手感拆成两块给你理清楚：',
                onSelectionTextChanged: (text) => selected = text,
                onQuoteSelection: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final viewRect = tester.getRect(find.byType(PolyglotMarkdownView));
      await _mouseDragSelect(
        tester,
        Offset(viewRect.left + 2, viewRect.top + 8),
        Offset(viewRect.right - 2, viewRect.bottom - 6),
      );

      expect(selected, contains('基于 gpt_markdown 的架构'));
      expect(selected.endsWith('gpt_markdown'), isFalse);
    },
  );

  testWidgets(
    'Inline file:// chip is selectable in reading order and still opens on tap',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      String selected = '';
      FileLinkTarget? openedTarget;
      await tester.pumpWidget(
        _wrapApp(
          Center(
            child: SizedBox(
              width: 360,
              child: PolyglotMarkdownView(
                data:
                    '切换 Provider 时没清旧状态（[engine.rs#L1336-L1350](file:///tmp/engine.rs#L1336-L1350)），导致旧模型标签残留在后续消息里。',
                onOpenFileLink: (target) => openedTarget = target,
                onSelectionTextChanged: (text) => selected = text,
                onQuoteSelection: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Tapping the chip opens the file target.
      await tester.tap(find.text('engine.rs#L1336-L1350'));
      await tester.pumpAndSettle();
      expect(openedTarget, isNotNull);
      expect(openedTarget!.path, '/tmp/engine.rs');
      expect(openedTarget!.startLine, 1336);
      expect(openedTarget!.endLine, 1350);

      // 2. Drag-selecting across the wrapped paragraph captures the chip text
      //    in its exact in-sentence reading position (not omitted, not moved to end).
      final viewRect = tester.getRect(find.byType(PolyglotMarkdownView));
      await _mouseDragSelect(
        tester,
        Offset(viewRect.left + 2, viewRect.top + 8),
        Offset(viewRect.right - 2, viewRect.bottom - 6),
      );
      expect(selected, contains('engine.rs#L1336-L1350'));
      final chipIdx = selected.indexOf('engine.rs#L1336-L1350');
      final afterIdx = selected.indexOf('导致旧模型');
      expect(chipIdx, greaterThan(0));
      expect(afterIdx, greaterThan(chipIdx));
    },
  );

  testWidgets(
    'Ordered list markers participate in selection and copy with clean line breaks',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      String selected = '';
      await tester.pumpWidget(
        _wrapApp(
          Center(
            child: SizedBox(
              width: 420,
              child: PolyglotMarkdownView(
                data: '1. Alpha first item\n2. Beta second item',
                onSelectionTextChanged: (text) => selected = text,
                onQuoteSelection: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final viewRect = tester.getRect(find.byType(PolyglotMarkdownView));
      await _mouseDragSelect(
        tester,
        Offset(viewRect.left + 2, viewRect.top + 8),
        Offset(viewRect.right - 2, viewRect.bottom - 6),
      );

      expect(selected, contains('1. Alpha first item'));
      expect(selected, contains('2. Beta second item'));
      expect(selected, contains('\n'));
    },
  );

  testWidgets(
    'TranscriptView supports seamless cross-message selection and positions floating Quote pill clear of selected text',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      final db = PolyglotDatabase.inMemory();
      final eventBus = AgentStateEventBus();
      final manager = SessionManager(
        processRunner: const _NoopProcessRunner(),
        eventBus: eventBus,
        database: db,
      );
      final composerCtrl = TextEditingController();
      final composerFocus = FocusNode();
      addTearDown(() async {
        composerCtrl.dispose();
        composerFocus.dispose();
        await manager.closeAll();
        manager.dispose();
        await eventBus.dispose();
        db.close();
      });

      final now = DateTime.utc(2026, 12, 15, 15, 0);
      db.saveSession(
        SessionSnapshot(
          id: 'sess-cross-msg',
          agentProfileId: AgentPresets.agy().id,
          workspacePath: '',
          title: 'Cross Message Selection',
          status: SessionStatus.idle,
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u-1',
              timestamp: now.subtract(const Duration(minutes: 2)),
              text: 'FirstUserQuestionAlpha',
            ),
            AssistantMessageEntry(
              id: 'a-1',
              timestamp: now.subtract(const Duration(minutes: 1)),
              text: 'FirstAssistantAnswerBeta with `inline_symbol` inside.',
              isStreaming: false,
              agentId: AgentPresets.agy().id,
            ),
            AssistantMessageEntry(
              id: 'a-2',
              timestamp: now,
              text: 'SecondAssistantAnswerGamma trailing line.',
              isStreaming: false,
              agentId: AgentPresets.agy().id,
            ),
          ],
          createdAt: now.subtract(const Duration(minutes: 2)),
          updatedAt: now,
        ),
      );
      manager.restoreFromDatabase();
      final ctrl = manager.sessionById('sess-cross-msg')!;
      ctrl.ensureEntriesLoaded();

      await tester.pumpWidget(
        _wrapApp(
          TranscriptView(
            controller: ctrl,
            composerController: composerCtrl,
            composerFocusNode: composerFocus,
            recentWorkspaces: const [],
            onOpenLog: () {},
            onOpenDiffInReview: (_) {},
            onRetryConnect: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final firstRect = tester.getRect(
        find.textContaining('FirstAssistantAnswerBeta', findRichText: true),
      );
      final secondRect = tester.getRect(
        find.textContaining('SecondAssistantAnswerGamma', findRichText: true),
      );
      await _mouseDragSelect(
        tester,
        Offset(firstRect.left + 2, firstRect.center.dy),
        Offset(secondRect.right - 2, secondRect.center.dy),
      );

      final pillFinder = find.byKey(
        const ValueKey<String>('floating-selection-quote-pill'),
      );
      expect(pillFinder, findsOneWidget);
      final pillRect = tester.getRect(pillFinder);
      // Floating pill must stay clear of the dragged lines (no vertical overlap).
      final overlapsFirst =
          pillRect.bottom > firstRect.top && pillRect.top < firstRect.bottom;
      final overlapsSecond =
          pillRect.bottom > secondRect.top && pillRect.top < secondRect.bottom;
      expect(overlapsFirst, isFalse);
      expect(overlapsSecond, isFalse);

      await tester.tap(
        find.byKey(const ValueKey<String>('floating-selection-quote-button')),
      );
      await tester.pumpAndSettle();

      // Composer quote chip receives BOTH messages in order.
      expect(
        find.textContaining('FirstAssistantAnswerBeta', findRichText: true),
        findsWidgets,
      );
      expect(
        find.textContaining('SecondAssistantAnswerGamma', findRichText: true),
        findsWidgets,
      );
      final inbox = ctrl.state; // sanity check controller alive
      expect(inbox.entries.length, 3);
    },
  );

  testWidgets(
    'Streaming-to-settled transition preserves active selection and pauses auto-scroll while selecting',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      final eventBus = AgentStateEventBus();
      final composerCtrl = TextEditingController();
      final composerFocus = FocusNode();

      final now = DateTime.utc(2026, 12, 15, 15, 5);
      final initialEntries = <TranscriptEntry>[
        for (var i = 0; i < 6; i++)
          UserPromptEntry(
            id: 'u-$i',
            timestamp: now.subtract(Duration(minutes: 10 - i)),
            text: 'Prior prompt $i\nLine two of prompt $i',
          ),
        AssistantMessageEntry(
          id: 'a-stream',
          timestamp: now,
          text:
              'SettledOpeningParagraphKeepMe selected mid stream.\n\nSecond growing paragraph...',
          isStreaming: true,
          agentId: AgentPresets.agy().id,
        ),
      ];
      final initialSnap = SessionSnapshot(
        id: 'sess-stream-sel',
        agentProfileId: AgentPresets.agy().id,
        workspacePath: '',
        title: 'Stream Selection',
        status: SessionStatus.running,
        entries: initialEntries,
        createdAt: now.subtract(const Duration(minutes: 10)),
        updatedAt: now,
      );
      final ctrl = SessionController.remote(
        snapshot: initialSnap,
        profile: AgentPresets.agy(),
        eventBus: eventBus,
        remoteDelegate: RemoteSessionDelegate(
          nodeId: 'test-node',
          remoteSessionId: 'sess-stream-sel',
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
          onSetConfigOption: ({configId, value, modelId, thoughtLevel, modeId}) async =>
              true,
        ),
      );
      addTearDown(() async {
        composerCtrl.dispose();
        composerFocus.dispose();
        ctrl.dispose();
        await eventBus.dispose();
      });

      await tester.pumpWidget(
        _wrapApp(
          SizedBox(
            height: 420,
            child: TranscriptView(
              controller: ctrl,
              composerController: composerCtrl,
              composerFocusNode: composerFocus,
              recentWorkspaces: const [],
              onOpenLog: () {},
              onOpenDiffInReview: (_) {},
              onRetryConnect: () {},
            ),
          ),
        ),
      );
      // Avoid pumpAndSettle while pulsing streaming indicator is active.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // Drag-select inside the settled opening paragraph while streaming is active.
      final targetRect = tester.getRect(
        find.textContaining('SettledOpeningParagraphKeepMe', findRichText: true),
      );
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(
        location: Offset(targetRect.left + 2, targetRect.center.dy),
      );
      addTearDown(gesture.removePointer);
      await gesture.down(Offset(targetRect.left + 2, targetRect.center.dy));
      await tester.pump(const Duration(milliseconds: 32));
      await gesture.moveTo(
        Offset(targetRect.left + 120, targetRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 32));
      await gesture.moveTo(
        Offset(targetRect.left + 220, targetRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 32));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 50));

      // Floating pill stays suppressed while actively streaming.
      expect(
        find.byKey(const ValueKey<String>('floating-selection-quote-button')),
        findsNothing,
      );

      final scrollableBefore = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      final offsetBeforeChunks = scrollableBefore.position.pixels;

      // Append many lines while selection is active: auto-scroll must stay paused.
      final extraLines = List.generate(
        18,
        (i) => 'Appended streaming line $i with plenty of content.',
      ).join('\n\n');
      ctrl.applyRemoteState(
        initialSnap.copyWith(
          entries: <TranscriptEntry>[
            ...initialEntries.take(initialEntries.length - 1),
            AssistantMessageEntry(
              id: 'a-stream',
              timestamp: now,
              text:
                  'SettledOpeningParagraphKeepMe selected mid stream.\n\n$extraLines',
              isStreaming: true,
              agentId: AgentPresets.agy().id,
            ),
          ],
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(scrollableBefore.position.pixels, closeTo(offsetBeforeChunks, 1.0));

      // Finish streaming: SelectionArea must NOT unmount and the preserved
      // selection should immediately reveal the floating Quote pill.
      ctrl.applyRemoteState(
        initialSnap.copyWith(
          status: SessionStatus.idle,
          entries: <TranscriptEntry>[
            ...initialEntries.take(initialEntries.length - 1),
            AssistantMessageEntry(
              id: 'a-stream',
              timestamp: now,
              text:
                  'SettledOpeningParagraphKeepMe selected mid stream.\n\n$extraLines',
              isStreaming: false,
              agentId: AgentPresets.agy().id,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('floating-selection-quote-button')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Thought and ToolCall expansion persists across scroll recycling in bottom-anchored long thread',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      final db = PolyglotDatabase.inMemory();
      final eventBus = AgentStateEventBus();
      final manager = SessionManager(
        processRunner: const _NoopProcessRunner(),
        eventBus: eventBus,
        database: db,
      );
      final composerCtrl = TextEditingController();
      final composerFocus = FocusNode();
      addTearDown(() async {
        composerCtrl.dispose();
        composerFocus.dispose();
        await manager.closeAll();
        manager.dispose();
        await eventBus.dispose();
        db.close();
      });

      final now = DateTime.utc(2026, 12, 15, 15, 10);
      final entries = <TranscriptEntry>[
        for (var i = 0; i < 46; i++)
          AssistantMessageEntry(
            id: 'hist-$i',
            timestamp: now.subtract(Duration(minutes: 60 - i)),
            text:
                'Historical entry #$i — filler paragraph line one.\n\nFiller paragraph line two.',
            isStreaming: false,
            agentId: AgentPresets.agy().id,
          ),
        ThoughtEntry(
          id: 'thought-persist',
          timestamp: now.subtract(const Duration(seconds: 20)),
          startedAt: now.subtract(const Duration(seconds: 25)),
          completedAt: now.subtract(const Duration(seconds: 20)),
          text: 'PersistedThoughtBodySentinel',
          agentId: AgentPresets.agy().id,
        ),
        ToolCallEntry(
          id: 'tool-persist',
          toolCallId: 'tc-persist',
          timestamp: now.subtract(const Duration(seconds: 10)),
          title: 'Run sentinel command',
          kind: 'execute',
          status: ToolCallStatus.completed,
          rawInput: const {'command': 'echo PersistedToolSentinel'},
          rawOutput: 'PersistedToolOutputSentinel',
          agentId: AgentPresets.agy().id,
        ),
        AssistantMessageEntry(
          id: 'tail-msg',
          timestamp: now,
          text: 'Final settled tail message.',
          isStreaming: false,
          agentId: AgentPresets.agy().id,
        ),
      ];
      db.saveSession(
        SessionSnapshot(
          id: 'sess-expand-persist',
          agentProfileId: AgentPresets.agy().id,
          workspacePath: '',
          title: 'Expand Persistence',
          status: SessionStatus.idle,
          entries: entries,
          createdAt: now.subtract(const Duration(hours: 1)),
          updatedAt: now,
        ),
      );
      manager.restoreFromDatabase();
      final ctrl = manager.sessionById('sess-expand-persist')!;
      ctrl.ensureEntriesLoaded();

      await tester.pumpWidget(
        _wrapApp(
          SizedBox(
            height: 460,
            child: TranscriptView(
              controller: ctrl,
              composerController: composerCtrl,
              composerFocusNode: composerFocus,
              recentWorkspaces: const [],
              onOpenLog: () {},
              onOpenDiffInReview: (_) {},
              onRetryConnect: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Expand both the thought row and tool call row.
      expect(find.text('PersistedThoughtBodySentinel'), findsNothing);
      expect(find.textContaining('PersistedToolOutputSentinel'), findsNothing);

      await tester.tap(find.textContaining('Thought for'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Run sentinel command'));
      await tester.pumpAndSettle();

      expect(find.text('PersistedThoughtBodySentinel'), findsOneWidget);
      expect(find.textContaining('PersistedToolOutputSentinel'), findsOneWidget);

      // Scroll far upward past scrollCacheExtent (600px) so the tail rows recycle.
      final scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      scrollable.position.jumpTo(scrollable.position.minScrollExtent + 100);
      await tester.pumpAndSettle();
      expect(find.text('PersistedThoughtBodySentinel'), findsNothing);

      // Scroll back to the bottom: both rows must remain expanded.
      scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('PersistedThoughtBodySentinel'), findsOneWidget);
      expect(find.textContaining('PersistedToolOutputSentinel'), findsOneWidget);
    },
  );

  testWidgets(
    'Cross-turn selection quotes as a single Turn 1–2 bound quote-comment item and renders inline in transcript',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      final db = PolyglotDatabase.inMemory();
      final eventBus = AgentStateEventBus();
      final manager = SessionManager(
        processRunner: const _NoopProcessRunner(),
        eventBus: eventBus,
        database: db,
      );
      final composerCtrl = TextEditingController();
      final composerFocus = FocusNode();
      addTearDown(() async {
        composerCtrl.dispose();
        composerFocus.dispose();
        await manager.closeAll();
        manager.dispose();
        await eventBus.dispose();
        db.close();
      });

      final now = DateTime.utc(2026, 12, 15, 15, 45);
      db.saveSession(
        SessionSnapshot(
          id: 'sess-cross-turn-quote',
          agentProfileId: AgentPresets.agy().id,
          workspacePath: '',
          title: 'Cross Turn Quote',
          status: SessionStatus.idle,
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u-1',
              timestamp: now.subtract(const Duration(minutes: 4)),
              text: 'TurnOneUserPrompt',
            ),
            AssistantMessageEntry(
              id: 'a-1',
              timestamp: now.subtract(const Duration(minutes: 3)),
              text: 'TurnOneAssistantExcerptAlpha',
              isStreaming: false,
              agentId: AgentPresets.agy().id,
            ),
            UserPromptEntry(
              id: 'u-2',
              timestamp: now.subtract(const Duration(minutes: 2)),
              text: 'TurnTwoUserPrompt',
            ),
            AssistantMessageEntry(
              id: 'a-2',
              timestamp: now.subtract(const Duration(minutes: 1)),
              text: 'TurnTwoAssistantExcerptBeta',
              isStreaming: false,
              agentId: AgentPresets.codex().id,
            ),
            UserPromptEntry(
              id: 'u-3',
              timestamp: now,
              text: '',
              attachments: <PromptAttachmentSummary>[
                PromptAttachmentSummary.fromAttachment(
                  ComposerAttachment.quote(
                    id: 'q-inline-1',
                    sourceSessionId: 'sess-cross-turn-quote',
                    sourceEntryId: 'a-1',
                    sourceEntryIds: const ['a-1', 'u-2', 'a-2'],
                    turnIndex: 1,
                    endTurnIndex: 2,
                    agentId: 'agy,codex',
                    quotedText:
                        'TurnOneAssistantExcerptAlpha\n\nTurnTwoAssistantExcerptBeta',
                    comment: 'BoundInlineCommentForCrossTurn',
                  ),
                ),
              ],
            ),
          ],
          createdAt: now.subtract(const Duration(minutes: 4)),
          updatedAt: now,
        ),
      );
      manager.restoreFromDatabase();
      final ctrl = manager.sessionById('sess-cross-turn-quote')!;
      ctrl.ensureEntriesLoaded();

      tester.view.physicalSize = const Size(1024, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _wrapApp(
          TranscriptView(
            controller: ctrl,
            composerController: composerCtrl,
            composerFocusNode: composerFocus,
            recentWorkspaces: const [],
            onOpenLog: () {},
            onOpenDiffInReview: (_) {},
            onRetryConnect: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Existing sent message renders inline quote-comment block with Turn 1–2 badge
      //    and bound comment directly inside the user prompt body.
      expect(find.text('Turn 1–2'), findsOneWidget);
      expect(
        find.textContaining(
          'BoundInlineCommentForCrossTurn',
          findRichText: true,
        ),
        findsOneWidget,
      );

      // 2. Drag-select across Turn 1 assistant message and Turn 2 assistant message.
      final firstRect = tester.getRect(
        find.textContaining('TurnOneAssistantExcerptAlpha', findRichText: true).first,
      );
      final secondRect = tester.getRect(
        find.textContaining('TurnTwoAssistantExcerptBeta', findRichText: true).first,
      );
      await _mouseDragSelect(
        tester,
        Offset(firstRect.left + 2, firstRect.center.dy),
        Offset(secondRect.right - 2, secondRect.center.dy),
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('floating-selection-quote-button')),
      );
      await tester.pumpAndSettle();

      // 3. Composer opens a bound Quote-Comment card with `Turn 1–2: ...` and a dedicated
      //    inline comment input field.
      expect(find.textContaining('Turn 1–2:'), findsOneWidget);
      final commentField = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('quote-comment-input-'),
      );
      expect(commentField, findsOneWidget);
      await tester.enterText(commentField, 'My specific review note');
      await tester.pump();
      expect(find.text('My specific review note'), findsOneWidget);

      // 4. Prompt serialization pairs each quote immediately with its bound comment
      //    and carries `turns="1-2"` + `entry_ids`.
      final quoteAtt = ComposerAttachment.quote(
        id: 'q-wire-1',
        sourceSessionId: 'sess-cross-turn-quote',
        sourceEntryId: 'a-1',
        sourceEntryIds: const ['a-1', 'u-2', 'a-2'],
        turnIndex: 1,
        endTurnIndex: 2,
        agentId: 'agy,codex',
        quotedText: 'TurnOneAssistantExcerptAlpha\n\nTurnTwoAssistantExcerptBeta',
        comment: 'My specific review note',
      );
      final blocks = await AntigravityAgentAdapter(AgentPresets.agy())
          .buildPromptBlocks(
            text: '',
            attachments: [quoteAtt],
            capabilities: const PromptCapabilities(),
          );
      expect(blocks.length, 1);
      final promptText = (blocks.first as TextContent).text;
      expect(promptText, contains('entry_id="a-1"'));
      expect(promptText, contains('entry_ids="a-1,u-2,a-2"'));
      expect(promptText, contains('turns="1-2"'));
      expect(
        promptText,
        contains('</polyglot_quote>\nComment: My specific review note'),
      );
    },
  );
}
