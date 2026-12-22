import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/glow_layer.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/transcript/branch_entries_view.dart';
import 'package:polyglot/ui/features/transcript/thought_row.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
import 'package:polyglot/ui/shell/title_bar.dart';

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

Widget _wrapApp(Widget child) => MaterialApp(
  theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'supernova'),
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
  group('Chain-of-thought visibility toggle (Desktop)', () {
    test('AppSettings defaults showChainOfThought=true and persists false', () {
      const defaults = AppSettings();
      expect(defaults.showChainOfThought, isTrue);

      final hidden = defaults.copyWith(showChainOfThought: false);
      final restored = AppSettings.fromJson(hidden.toJson());
      expect(restored.showChainOfThought, isFalse);

      // Missing wire key falls back to true for backward compatibility.
      final legacy = AppSettings.fromJson(const <String, Object?>{});
      expect(legacy.showChainOfThought, isTrue);
    });

    testWidgets(
      'TranscriptView hides and restores mainline ThoughtEntry while keeping tools and replies',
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

        final now = DateTime.utc(2026, 12, 22, 1, 30);
        db.saveSession(
          SessionSnapshot(
            id: 'sess-cot-toggle',
            agentProfileId: AgentPresets.agy().id,
            workspacePath: '',
            title: 'CoT Toggle Test',
            status: SessionStatus.idle,
            entries: <TranscriptEntry>[
              UserPromptEntry(
                id: 'u-1',
                timestamp: now.subtract(const Duration(minutes: 2)),
                text: 'Hello catgirl',
              ),
              ThoughtEntry(
                id: 'th-1',
                timestamp: now.subtract(const Duration(minutes: 1)),
                startedAt: now.subtract(const Duration(minutes: 1)),
                completedAt: now.subtract(const Duration(seconds: 55)),
                text: 'Secret backstage reasoning text',
                agentId: AgentPresets.agy().id,
              ),
              ToolCallEntry(
                id: 'tc-1',
                timestamp: now.subtract(const Duration(seconds: 50)),
                toolCallId: 'call_1',
                title: 'Read notes.md',
                status: ToolCallStatus.completed,
                agentId: AgentPresets.agy().id,
              ),
              AssistantMessageEntry(
                id: 'a-1',
                timestamp: now,
                text: 'Visible front-stage reply!',
                isStreaming: false,
                agentId: AgentPresets.agy().id,
              ),
            ],
            createdAt: now.subtract(const Duration(minutes: 2)),
            updatedAt: now,
          ),
        );
        manager.restoreFromDatabase();
        final ctrl = manager.sessionById('sess-cot-toggle')!;
        ctrl.ensureEntriesLoaded();

        Widget buildView({required bool showCot}) => _wrapApp(
          TranscriptView(
            controller: ctrl,
            composerController: composerCtrl,
            composerFocusNode: composerFocus,
            recentWorkspaces: const [],
            onOpenLog: () {},
            onOpenDiffInReview: (_) {},
            onRetryConnect: () {},
            showChainOfThought: showCot,
          ),
        );

        await tester.pumpWidget(buildView(showCot: true));
        await tester.pumpAndSettle();
        expect(find.byType(PolyglotThoughtRow), findsOneWidget);
        expect(find.byType(ToolCallRow), findsOneWidget);
        expect(
          find.textContaining('Visible front-stage reply!', findRichText: true),
          findsOneWidget,
        );

        // Hide CoT: ThoughtEntry disappears while tool call and reply stay visible.
        await tester.pumpWidget(buildView(showCot: false));
        await tester.pumpAndSettle();
        expect(find.byType(PolyglotThoughtRow), findsNothing);
        expect(find.byType(ToolCallRow), findsOneWidget);
        expect(
          find.textContaining('Visible front-stage reply!', findRichText: true),
          findsOneWidget,
        );
        // Underlying stored entries remain untouched.
        expect(ctrl.state.entries.whereType<ThoughtEntry>().length, 1);

        // Re-enable CoT: historical ThoughtEntry immediately reappears.
        await tester.pumpWidget(buildView(showCot: true));
        await tester.pumpAndSettle();
        expect(find.byType(PolyglotThoughtRow), findsOneWidget);
      },
    );

    testWidgets(
      'LandedTraceView and SideBranchEntriesView respect showChainOfThought',
      (tester) async {
        final now = DateTime.utc(2026, 12, 22, 1, 35);
        final thought = ThoughtEntry(
          id: 'b-th-1',
          timestamp: now,
          startedAt: now,
          completedAt: now.add(const Duration(seconds: 2)),
          text: 'Branch internal thought',
        );
        final tool = ToolCallEntry(
          id: 'b-tc-1',
          timestamp: now.add(const Duration(seconds: 3)),
          toolCallId: 'call_branch_1',
          title: 'Inspect branch file',
          status: ToolCallStatus.completed,
        );
        final branch = SideBranch(
          branchId: 'br-1',
          anchorEntryId: 'u-1',
          agentProfileId: AgentPresets.agy().id,
          title: 'Branch A',
          status: SideBranchStatus.active,
          createdAt: now,
        );

        await tester.pumpWidget(
          _wrapApp(
            Column(
              children: [
                LandedTraceView(
                  entries: <TranscriptEntry>[thought, tool],
                  workspacePath: '',
                  expandedThoughtIds: <String>{},
                  expandedToolIds: <String>{},
                  keyPrefix: 'test-landed',
                  showChainOfThought: false,
                ),
                SideBranchEntriesView(
                  branch: branch,
                  entries: <TranscriptEntry>[thought, tool],
                  workspacePath: '',
                  agentNameResolver: (id) => id,
                  expandedThoughtIds: <String>{},
                  expandedToolIds: <String>{},
                  showChainOfThought: false,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(PolyglotThoughtRow), findsNothing);
        expect(find.byType(ToolCallRow), findsNWidgets(2));
      },
    );

    testWidgets('PolyglotTitleBar renders quick CoT toggle and fires callback', (
      tester,
    ) async {
      var showCot = true;
      await tester.pumpWidget(
        _wrapApp(
          StatefulBuilder(
            builder: (context, setState) => PolyglotTitleBar(
              isSidebarOpen: true,
              isContextPanelOpen: false,
              isPaletteOpen: false,
              isMaximized: false,
              onToggleSidebar: () {},
              onToggleContextPanel: () {},
              onOpenPalette: () {},
              showChainOfThought: showCot,
              onToggleChainOfThought: () => setState(() => showCot = !showCot),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final toggleFinder = find.byKey(
        const ValueKey<String>('titlebar-toggle-cot'),
      );
      expect(toggleFinder, findsOneWidget);
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(showCot, isFalse);
    });
  });
}
