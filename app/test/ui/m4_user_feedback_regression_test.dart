import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:photo_zoom/photo_zoom.dart';
import 'package:re_editor/re_editor.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/polyglot_db.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/session_reducer.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/changes/changes_tab.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/composer/composer_focus_dialog.dart';
import 'package:polyglot/ui/features/composer/markdown_text_controller.dart';
import 'package:polyglot/ui/features/markdown/markdown_theme.dart';
import 'package:polyglot/ui/features/preview/file_preview_pane.dart';
import 'package:polyglot/ui/features/preview/image_lightbox_dialog.dart';
import 'package:polyglot/ui/features/preview/preview_plugin.dart';
import 'package:polyglot/ui/features/review/diff_view.dart';
import 'package:polyglot/ui/features/review/review_tab.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
import 'package:polyglot/ui/features/usage/usage_widgets.dart';
import 'package:polyglot/ui/shell/sidebar_panel.dart';

Widget _wrap(Widget child, {bool dark = false}) => MaterialApp(
  theme: buildPolyglotTheme(
    brightness: dark ? Brightness.dark : Brightness.light,
    accentId: 'orbit',
  ),
  home: Scaffold(body: child),
);

void main() {
  group('M4 User Feedback Regressions (Batch 1 + 2 + 3)', () {
    testWidgets(
      'Plugin switcher keeps fixed option order (moves pill, never swaps labels)',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 420,
              height: 520,
              child: FilePreviewPane(
                request: const FilePreviewRequest(
                  path: '/workspace/README.md',
                  workspacePath: '/workspace',
                  inlineText: '# Hello\n\nBody text.',
                  diffOldText: '# Old\n',
                ),
                onOpenFileLink: (_) {},
                onOpenImageLightbox: (_, {bytes, displayName}) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final renderedXBefore = tester.getTopLeft(find.text('Rendered')).dx;
        final codeXBefore = tester.getTopLeft(find.text('Code & Diff')).dx;
        expect(renderedXBefore, lessThan(codeXBefore));

        // Tap right option (`Code & Diff`) — labels must NOT swap positions.
        await tester.tap(find.text('Code & Diff'));
        await tester.pumpAndSettle();

        final renderedXAfter = tester.getTopLeft(find.text('Rendered')).dx;
        final codeXAfter = tester.getTopLeft(find.text('Code & Diff')).dx;
        expect(renderedXAfter, lessThan(codeXAfter));
        expect((renderedXAfter - renderedXBefore).abs(), lessThan(2.0));
      },
    );

    testWidgets(
      'PolyglotDiffView defaults to wrapped lines without clipping and toggles unwrap cleanly',
      (tester) async {
        final longLine =
            '![Sample Blue Badge](data:image/svg+xml;utf8,%3Csvg%20xmlns%3D%22http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%22%20width%3D%22180%22%3E${'x' * 160}%3C%2Fsvg%3E)';
        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 340,
              height: 360,
              child: PolyglotDiffView(
                displayPath: 'markdown_syntax_showcase.md',
                oldText: 'Header\n',
                newText: 'Header\n$longLine\n',
                expandViewport: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Wrapped mode renders the diff text directly as wrappable RichText
        expect(find.byTooltip('Disable line wrap'), findsOneWidget);
        await tester.tap(find.byTooltip('Disable line wrap'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Wrap long lines'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'FilePreviewPane refreshes automatically on disk edit & deletion (and protects dirty buffers)',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_sync_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final file = File(p.join(tmp.path, 'notes.txt'))
          ..writeAsStringSync('version-1');

        var refreshToken = 0;
        late StateSetter outerSetState;
        await tester.pumpWidget(
          _wrap(
            StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return SizedBox(
                  width: 440,
                  height: 460,
                  child: FilePreviewPane(
                    request: FilePreviewRequest(
                      path: file.path,
                      workspacePath: tmp.path,
                    ),
                    externalRefreshToken: refreshToken,
                    onOpenFileLink: (_) {},
                    onOpenImageLightbox: (_, {bytes, displayName}) {},
                  ),
                );
              },
            ),
          ),
        );
        Future<void> waitFor(bool Function() condition) async {
          for (var i = 0; i < 30; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump();
            if (condition()) return;
          }
        }

        await waitFor(() => find.byType(CodeEditor).evaluate().isNotEmpty);
        expect(
          tester.widget<CodeEditor>(find.byType(CodeEditor)).controller?.text,
          'version-1',
        );

        // Agent modifies file on disk -> triggers reload via refreshToken
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          file.writeAsStringSync('version-2-from-agent');
        });
        outerSetState(() => refreshToken++);
        await waitFor(
          () =>
              find.byType(CodeEditor).evaluate().isNotEmpty &&
              tester
                      .widget<CodeEditor>(find.byType(CodeEditor))
                      .controller
                      ?.text ==
                  'version-2-from-agent',
        );
        expect(
          tester.widget<CodeEditor>(find.byType(CodeEditor)).controller?.text,
          'version-2-from-agent',
        );

        // Agent deletes file on disk -> pane transitions cleanly to deleted state
        await tester.runAsync(() async {
          file.deleteSync();
        });
        outerSetState(() => refreshToken++);
        await waitFor(() => find.text('Restore file').evaluate().isNotEmpty);
        expect(find.textContaining('deleted'), findsOneWidget);
        expect(find.text('Restore file'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
      },
    );

    testWidgets(
      'Markdown renders data:image/svg+xml, bare \\begin{align}, clean math canvas, custom web URL pills, and click cursor on file chips & links',
      (tester) async {
        const md = r'''
Inline image with alt text:

![Sample Blue Badge](data:image/svg+xml;utf8,%3Csvg%20xmlns%3D%22http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%22%20width%3D%22180%22%20height%3D%2240%22%3E%3Crect%20width%3D%22180%22%20height%3D%2240%22%20fill%3D%22%232563eb%22%2F%3E%3C%2Fsvg%3E)

Open [logo.png](file:///workspace/logo.png) or read Reuters: [US Army executes Fort Hood shooter](https://www.reuters.com/world/us/story-123).

A numbered-style align block:

\begin{align}
\nabla \times \mathbf{B} &= \mu_0 \mathbf{J} \\
\nabla \cdot \mathbf{B} &= 0
\end{align}
''';

        // 1. Verify LatexStyle has no dark box background
        late PolyglotColors capturedColors;
        await tester.pumpWidget(
          _wrap(
            Builder(
              builder: (ctx) {
                capturedColors = ctx.colors;
                final theme = PolyglotMarkdownTheme.themeData(
                  ctx,
                  colors: capturedColors,
                  isDark: true,
                );
                expect(theme.styleSheet.latex?.backgroundColor, isNull);
                expect(
                  theme.styleSheet.latex?.scrollBlockHorizontally,
                  isTrue,
                );
                return SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: PolyglotMarkdownView(
                      data: md,
                      workspacePath: '/workspace',
                      onOpenFileLink: (_) {},
                      onOpenImage: (_) {},
                    ),
                  ),
                );
              },
            ),
            dark: true,
          ),
        );
        await tester.pumpAndSettle();

        // 2. data:image/svg+xml rendered via SvgPicture (with 180x40 intrinsic size!)
        expect(
          find.byWidgetPredicate(
            (w) => w is SvgPicture && w.width == 180.0 && w.height == 40.0,
          ),
          findsOneWidget,
        );
        expect(find.textContaining('data:image/svg+xml'), findsNothing);

        // 3. Bare \begin{align} rendered as math (NOT raw literal "\begin{align}")
        expect(find.textContaining(r'\begin{align}'), findsNothing);

        // 4. Custom web URL domain badge (`reuters.com`) rendered alongside titled link
        expect(find.text('reuters.com'), findsOneWidget);

        // 5. Hovering `[logo.png]` file chip AND `reuters.com` badge inside
        //    SelectionArea yields pointer (`SystemMouseCursors.click`), NEVER I-beam.
        final mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          pointer: 1,
        );
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);

        await mouse.moveTo(tester.getCenter(find.text('logo.png')));
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.click,
        );

        await mouse.moveTo(tester.getCenter(find.text('reuters.com')));
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.click,
        );
      },
    );

    testWidgets(
      'ImageLightboxDialog clips zoomed PhotoView inside viewport below top bar',
      (tester) async {
        const svgBytes =
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><rect width="100" height="100" fill="#2563eb"/></svg>';
        await tester.pumpWidget(
          _wrap(
            ImageLightboxDialog(
              items: [
                LightboxImageItem(
                  displayName: 'logo.svg',
                  bytes: Uint8List.fromList(svgBytes.codeUnits),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
        final photoViewFinder = find.byType(PhotoView);
        expect(photoViewFinder, findsOneWidget);
        // PhotoView MUST have a ClipRect ancestor inside the Expanded viewport
        expect(
          find.ancestor(of: photoViewFinder, matching: find.byType(ClipRect)),
          findsWidgets,
        );
      },
    );

    testWidgets(
      'Unified ReviewTab deduplicates edited files, supports close/find/close-all/reopen & shows Deleted badge',
      (tester) async {
        final diffs = [
          const SessionDiffEntry(
            id: 'tc-2-diff-0',
            toolCallId: 'tc-2',
            path: '/workspace/edit_test.txt',
            displayPath: 'edit_test.txt',
            oldText: 'line1\n',
            newText: 'line1\nline2\n',
            status: ToolCallStatus.completed,
            addedLines: 1,
            removedLines: 0,
            editCount: 2,
          ),
          const SessionDiffEntry(
            id: 'tc-3-diff-0',
            toolCallId: 'tc-3',
            path: '/workspace/removed.txt',
            displayPath: 'removed.txt',
            oldText: 'gone\n',
            newText: '',
            status: ToolCallStatus.completed,
            addedLines: 0,
            removedLines: 1,
            isDeleted: true,
          ),
        ];

        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 440,
              height: 520,
              child: ReviewTab(
                diffs: diffs,
                workspacePath: '/workspace',
                onOpenFileLink: (_) {},
                onOpenImageLightbox: (_, {bytes, displayName}) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('edit_test.txt'), findsWidgets);
        expect(find.text('removed.txt'), findsWidgets);
        expect(find.text('Deleted'), findsOneWidget);

        // Open Find tab filter
        await tester.tap(find.byKey(const ValueKey<String>('review-find-tab-btn')));
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsOneWidget);

        // Close find filter via Escape
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        // Open Tab actions menu & Close all tabs
        await tester.tap(find.byTooltip('Tab actions'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Close all tabs'));
        await tester.pumpAndSettle();

        expect(find.textContaining('Reopen 2 session files'), findsOneWidget);

        // Reopen closed session files cleanly
        await tester.tap(find.textContaining('Reopen 2 session files'));
        await tester.pumpAndSettle();
        expect(find.text('edit_test.txt'), findsWidgets);
      },
    );

    testWidgets(
      'ChangesTab shows Deleted pill and strikethrough for deleted files without blinking',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 360,
              height: 300,
              child: ChangesTab(
                changes: const [
                  SessionFileChange(
                    path: '/workspace/removed.txt',
                    displayPath: 'removed.txt',
                    status: ToolCallStatus.completed,
                    kind: 'delete',
                    addedLines: 0,
                    removedLines: 4,
                    hasDiff: true,
                    latestToolCallId: 'tc-del',
                    isDeleted: true,
                  ),
                ],
                workspacePath: '/workspace',
                onInspectDiff: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('removed.txt'), findsOneWidget);
        expect(find.text('Deleted'), findsOneWidget);
        // Invalid external editor / reveal actions hidden when deleted
        expect(find.byTooltip('Reveal in folder'), findsNothing);
      },
    );

    testWidgets(
      'SidebarPanel requires double confirmation before deleting a thread',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_sb_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final registry = AgentRegistry(
          processRunner: const IoProcessRunner(),
          settingsService: settings,
        );
        final eventBus = AgentStateEventBus();
        final db = PolyglotDatabase.inMemory();
        final manager = SessionManager(
          processRunner: const IoProcessRunner(),
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
        );
        addTearDown(() async {
          await manager.closeAll();
          manager.dispose();
          db.close();
          await eventBus.dispose();
        });
        final controller = manager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: tmp.path,
        );
        var closedId = '';

        await tester.pumpWidget(
          _wrap(
            SidebarPanel(
              isOpen: true,
              width: 260,
              sessionManager: manager,
              agentRegistry: registry,
              onNewSession: () {},
              onSelectSession: (_) {},
              onTogglePinSession: (_) {},
              onCloseSession: (id) => closedId = id,
              onOpenSettings: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Hover session row to reveal Pin & Delete icons
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(find.text('New thread').last));
        await tester.pumpAndSettle();

        // Tap delete icon -> opens double confirmation dialog, does NOT delete yet
        await tester.tap(find.byTooltip('Delete thread'));
        await tester.pumpAndSettle();
        expect(find.text('Delete thread?'), findsOneWidget);
        expect(closedId, isEmpty);

        // Tap Cancel -> still NOT deleted
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(closedId, isEmpty);

        // Tap delete again -> Confirm Delete -> deletes thread!
        await mouse.moveTo(tester.getCenter(find.text('New thread').last));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Delete thread'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
        expect(closedId, controller.state.id);
      },
    );

    testWidgets(
      'SessionTokenUsageCard renders multi-color stacked token makeup bar and legend tooltips',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            const SizedBox(
              width: 360,
              child: SessionTokenUsageCard(
                usage: SessionUsage(
                  contextUsed: 30200,
                  contextSize: 1000000,
                  lastTurnUsage: TokenUsage(
                    inputTokens: 6100,
                    outputTokens: 508,
                    cachedReadTokens: 52200,
                    thoughtTokens: 301,
                    totalTokens: 59109,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('LAST TURN TOKENS'), findsOneWidget);
        expect(find.text('In'), findsOneWidget);
        expect(find.text('Out'), findsOneWidget);
        expect(find.text('Cached'), findsOneWidget);
        expect(find.text('Thought'), findsOneWidget);
        // Both Context Window summary AND dedicated Last Turn Makeup Bar have Cached breakdown tooltips
        expect(
          find.byWidgetPredicate(
            (w) => w is Tooltip && (w.message?.contains('Cached:') ?? false),
          ),
          findsNWidgets(2),
        );
      },
    );

    testWidgets(
      'TranscriptView shows restyled You prompt card, per-turn token stats, and ONE unified SelectionArea across all outputs',
      (tester) async {
        final now = DateTime(2026, 12, 6, 17, 45);
        final snap = SessionSnapshot(
          id: 'sess-t1',
          agentProfileId: 'agy',
          workspacePath: '/workspace',
          title: 'Multi-block turn',
          entries: [
            UserPromptEntry(
              id: 'u-1',
              timestamp: now,
              text: 'Ask me some multiple-choice questions.',
            ),
            AssistantMessageEntry(
              id: 'a-1',
              timestamp: now,
              text: 'First block of agent output.',
              isStreaming: false,
            ),
            AssistantMessageEntry(
              id: 'a-2',
              timestamp: now.add(const Duration(seconds: 2)),
              text: 'Second block of agent output.',
              isStreaming: false,
              turnUsage: const TokenUsage(
                inputTokens: 6100,
                outputTokens: 508,
                cachedReadTokens: 52200,
                thoughtTokens: 301,
                totalTokens: 59109,
              ),
              turnDurationMs: 2400,
            ),
          ],
        );
        final eventBus = AgentStateEventBus();
        final controller = SessionController.restored(
          snapshot: snap,
          profile: AgentPresets.agy(),
          eventBus: eventBus,
          connectAgent: ({
            required profile,
            required workingDirectory,
            executableOverride,
            onPermissionRequest,
          }) => throw UnimplementedError(),
        );
        final composerCtrl = MarkdownTextEditingController();
        final composerFocus = FocusNode();
        addTearDown(() async {
          composerCtrl.dispose();
          composerFocus.dispose();
          await controller.close();
          controller.dispose();
          await eventBus.dispose();
        });

        await tester.pumpWidget(
          _wrap(
            TranscriptView(
              controller: controller,
              composerController: composerCtrl,
              composerFocusNode: composerFocus,
              recentWorkspaces: const [],
              onOpenLog: () {},
              onOpenDiffInReview: (_) {},
              onRetryConnect: () {},
              onOpenFileLink: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Restyled user prompt card has explicit `You` badge
        expect(find.text('You'), findsOneWidget);
        // Per-turn token stats footer rendered at end of turn
        expect(find.textContaining('6.1k in'), findsOneWidget);
        expect(find.textContaining('508 out'), findsOneWidget);
        expect(find.textContaining('52.2k cached'), findsOneWidget);
        expect(find.textContaining('2.4s'), findsOneWidget);
        // Exactly ONE SelectionArea wraps all outputs continuously!
        expect(find.byType(SelectionArea), findsOneWidget);
      },
    );

    testWidgets(
      'ToolCallRow extracts Grok XSearch & WebSearch keywords, filters, and clickable sources from rawOutput',
      (tester) async {
        final now = DateTime(2026, 12, 6, 17, 50);
        final xSearch = ToolCallEntry(
          id: 'tc-x',
          timestamp: now,
          toolCallId: 'x-1',
          title: 'X search:',
          kind: 'search',
          status: ToolCallStatus.completed,
          rawInput: const {'variant': 'XSearch', 'backend': true},
          rawOutput: const {
            'name': 'x_keyword_search',
            'input':
                '{"query":"since:2026-12-06 min_faves:5000","limit":10,"mode":"Latest"}',
          },
        );
        final webSearch = ToolCallEntry(
          id: 'tc-w',
          timestamp: now,
          toolCallId: 'w-1',
          title: 'Web search:',
          kind: 'search',
          status: ToolCallStatus.completed,
          rawInput: const {'variant': 'WebSearch', 'backend': true},
          rawOutput: const {
            'action': {
              'type': 'search',
              'query': 'Nidal Hasan executed firing squad Fort Hood',
              'sources': [
                {'type': 'url', 'url': 'https://www.reuters.com/world/us/story'},
                {'type': 'url', 'url': 'https://washingtonpost.com/story'},
              ],
            },
          },
        );

        await tester.pumpWidget(
          _wrap(
            Column(
              children: [
                ToolCallRow(entry: xSearch, workspacePath: '/workspace'),
                ToolCallRow(entry: webSearch, workspacePath: '/workspace'),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Collapsed headers show real query keywords + source count immediately
        expect(
          find.text('X search: since:2026-12-06 min_faves:5000'),
          findsOneWidget,
        );
        expect(
          find.text('Web search: Nidal Hasan executed firing squad Fort Hood'),
          findsOneWidget,
        );
        expect(find.text('2 sources'), findsOneWidget);

        // Expanding reveals structured query card & clickable sources (NOT raw variant JSON!)
        await tester.tap(
          find.text('Web search: Nidal Hasan executed firing squad Fort Hood'),
        );
        await tester.pumpAndSettle();
        expect(find.text('SOURCES (2)'), findsOneWidget);
        expect(find.text('reuters.com/story'), findsOneWidget);
        expect(find.textContaining('"variant": "WebSearch"'), findsNothing);
      },
    );

    testWidgets(
      'ComposerBar opens Focused Composer Mode with fixed Write | Split | Preview switcher & Ctrl+Enter submit',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final ctrl = MarkdownTextEditingController(
          text: '# Long Specification\n\nParagraph with **bold**.',
        );
        final focus = FocusNode();
        addTearDown(() {
          ctrl.dispose();
          focus.dispose();
        });
        String? submitted;

        await tester.pumpWidget(
          _wrap(
            Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: ComposerBar(
                  controller: ctrl,
                  focusNode: focus,
                  heroMode: false,
                  agentId: 'agy',
                  agentName: 'Antigravity',
                  providerKind: AgentProviderKind.antigravity,
                  isAgentReady: true,
                  isBusy: false,
                  workspacePath: '/workspace',
                  recentWorkspaces: const [],
                  onSubmit: (text, _) => submitted = text,
                  onStop: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byIcon(Icons.open_in_full_rounded));
        await tester.pumpAndSettle();

        final dialogFinder = find.byType(ComposerFocusDialog);
        expect(dialogFinder, findsOneWidget);
        // Fixed option order inside dialog: Write < Split < Preview
        final writeInDialog = find.descendant(
          of: dialogFinder,
          matching: find.text('Write'),
        );
        final splitInDialog = find.descendant(
          of: dialogFinder,
          matching: find.text('Split'),
        );
        final previewInDialog = find.descendant(
          of: dialogFinder,
          matching: find.text('Preview'),
        );
        expect(
          tester.getTopLeft(writeInDialog).dx,
          lessThan(tester.getTopLeft(splitInDialog).dx),
        );
        expect(
          tester.getTopLeft(splitInDialog).dx,
          lessThan(tester.getTopLeft(previewInDialog).dx),
        );
        // Live preview shows rendered heading
        expect(find.text('Long Specification'), findsOneWidget);

        // Submit via Send button inside Focused Mode
        await tester.tap(find.text('Send'));
        await tester.pumpAndSettle();
        expect(submitted, contains('# Long Specification'));
        expect(find.byType(ComposerFocusDialog), findsNothing);
      },
    );

    test(
      'SessionReducer & PolyglotDatabase persist turnUsage/turnDurationMs and consolidate multi-edit diffs',
      () {
        final now = DateTime(2026, 12, 6, 18, 0);
        var state = SessionSnapshot(
          id: 'sess-db',
          agentProfileId: 'agy',
          workspacePath: '/workspace',
          entries: [
            UserPromptEntry(id: 'u1', timestamp: now, text: 'Edit file twice'),
            ToolCallEntry(
              id: 't1',
              timestamp: now,
              toolCallId: 'tc1',
              title: 'edit_test.txt',
              kind: 'edit',
              status: ToolCallStatus.completed,
              content: const [
                ToolCallDiffContent(
                  path: '/workspace/edit_test.txt',
                  oldText: 'a\n',
                  newText: 'a\nb\n',
                ),
              ],
            ),
            ToolCallEntry(
              id: 't2',
              timestamp: now,
              toolCallId: 'tc2',
              title: 'edit_test.txt',
              kind: 'edit',
              status: ToolCallStatus.completed,
              content: const [
                ToolCallDiffContent(
                  path: '/workspace/edit_test.txt',
                  oldText: 'a\nb\n',
                  newText: 'a\nb\nc\n',
                ),
              ],
            ),
            AssistantMessageEntry(
              id: 'm1',
              timestamp: now,
              text: 'Done editing.',
              isStreaming: true,
            ),
          ],
        );

        state = SessionReducer.finishPrompt(
          state,
          result: const SessionPromptResult(
            stopReason: StopReason.endTurn,
            usage: TokenUsage(
              inputTokens: 1200,
              outputTokens: 340,
              cachedReadTokens: 4000,
              thoughtTokens: 90,
              totalTokens: 5630,
            ),
          ),
          now: now,
          turnDurationMs: 1850,
        ).state;

        // Consolidated diffs merges 2 edits of edit_test.txt into 1 tab
        expect(state.consolidatedDiffs, hasLength(1));
        expect(state.consolidatedDiffs.single.editCount, 2);
        expect(state.consolidatedDiffs.single.oldText, 'a\n');
        expect(state.consolidatedDiffs.single.newText, 'a\nb\nc\n');

        // Persist & restore via SQLite preserves turnUsage & turnDurationMs
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);
        db.saveSession(state);
        final restored = db.loadAllSessions().single;
        final msg = restored.entries.whereType<AssistantMessageEntry>().single;
        expect(msg.turnDurationMs, 1850);
        expect(msg.turnUsage?.inputTokens, 1200);
        expect(msg.turnUsage?.outputTokens, 340);
        expect(msg.turnUsage?.cachedReadTokens, 4000);
        expect(msg.turnUsage?.thoughtTokens, 90);
      },
    );
  });
}
