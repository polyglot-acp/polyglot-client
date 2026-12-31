import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/glow_layer.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/transcript/branch_entries_view.dart';
import 'package:polyglot/ui/features/transcript/thought_row.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
import 'package:polyglot/ui/shell/title_bar.dart';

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
  testWidgets(
    'CoT visibility persists in AppSettings and toggles thoughts across TitleBar, TranscriptView, LandedTraceView, and SideBranchEntriesView',
    (tester) async {
      // 1. Settings default, roundtrip, and legacy fallback.
      const defaults = AppSettings();
      expect(defaults.showChainOfThought, isTrue);
      expect(
        AppSettings.fromJson(
          defaults.copyWith(showChainOfThought: false).toJson(),
        ).showChainOfThought,
        isFalse,
      );
      expect(
        AppSettings.fromJson(const <String, Object?>{}).showChainOfThought,
        isTrue,
      );

      // 2. Single lightweight remote-delegate controller (zero SQLite/SessionManager scaffold).
      final now = DateTime.utc(2026, 12, 22, 1, 30);
      final eventBus = AgentStateEventBus();
      final composerCtrl = TextEditingController();
      final composerFocus = FocusNode();
      final thought = ThoughtEntry(
        id: 'th-1',
        timestamp: now,
        startedAt: now,
        completedAt: now.add(const Duration(seconds: 5)),
        text: 'Secret backstage reasoning text',
        agentId: AgentPresets.agy().id,
      );
      final tool = ToolCallEntry(
        id: 'tc-1',
        timestamp: now.add(const Duration(seconds: 6)),
        toolCallId: 'call_1',
        title: 'Read notes.md',
        status: ToolCallStatus.completed,
        agentId: AgentPresets.agy().id,
      );
      final controller = SessionController.remote(
        snapshot: SessionSnapshot(
          id: 'sess-cot-toggle',
          agentProfileId: AgentPresets.agy().id,
          workspacePath: '',
          title: 'CoT Toggle Test',
          status: SessionStatus.idle,
          entriesLoaded: true,
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u-1', timestamp: now, text: 'Hello'),
            thought,
            tool,
            AssistantMessageEntry(
              id: 'a-1',
              timestamp: now.add(const Duration(seconds: 10)),
              text: 'Visible front-stage reply!',
              isStreaming: false,
              agentId: AgentPresets.agy().id,
            ),
          ],
          createdAt: now,
          updatedAt: now,
        ),
        profile: AgentPresets.agy(),
        eventBus: eventBus,
        remoteDelegate: RemoteSessionDelegate(
          nodeId: 'node-cot',
          remoteSessionId: 'sess-cot-toggle',
          onSendPrompt: (_, {
            String dispatchMode = 'normal',
            List<dynamic> attachments = const <dynamic>[],
            String? workflowModeName,
            Map<String, String>? configOverrides,
            Map<String, String>? restoreConfigAfterTurn,
            bool forceInterrupt = false, Object? turnMeta,
          }) async {},
          onCancelTurn: () {},
          onRespondToPermission: (_) {},
          onSetConfigOption: ({configId, value, modelId, modeId}) async => true,
        ),
      );
      addTearDown(() async {
        controller.dispose();
        composerCtrl.dispose();
        composerFocus.dispose();
        await eventBus.dispose();
      });

      final branch = SideBranch(
        branchId: 'br-1',
        anchorEntryId: 'u-1',
        agentProfileId: AgentPresets.agy().id,
        title: 'Branch A',
        status: SideBranchStatus.active,
        createdAt: now,
      );

      var showCot = true;
      await tester.pumpWidget(
        _wrapApp(
          StatefulBuilder(
            builder: (context, setState) => Column(
              children: [
                PolyglotTitleBar(
                  isSidebarOpen: true,
                  isContextPanelOpen: false,
                  isPaletteOpen: false,
                  isMaximized: false,
                  onToggleSidebar: () {},
                  onToggleContextPanel: () {},
                  onOpenPalette: () {},
                  showChainOfThought: showCot,
                  onToggleChainOfThought: () =>
                      setState(() => showCot = !showCot),
                ),
                Expanded(
                  child: TranscriptView(
                    controller: controller,
                    composerController: composerCtrl,
                    composerFocusNode: composerFocus,
                    recentWorkspaces: const [],
                    onOpenLog: () {},
                    onOpenDiffInReview: (_) {},
                    onRetryConnect: () {},
                    showChainOfThought: showCot,
                  ),
                ),
                LandedTraceView(
                  entries: <TranscriptEntry>[thought, tool],
                  workspacePath: '',
                  expandedThoughtIds: <String>{},
                  expandedToolIds: <String>{},
                  keyPrefix: 'test-landed',
                  initialExpanded: true,
                  showChainOfThought: showCot,
                ),
                SideBranchEntriesView(
                  branch: branch,
                  entries: <TranscriptEntry>[thought, tool],
                  workspacePath: '',
                  agentNameResolver: (id) => id,
                  expandedThoughtIds: <String>{},
                  expandedToolIds: <String>{},
                  showChainOfThought: showCot,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Initially visible across mainline + landed trace + side branch.
      expect(find.byType(PolyglotThoughtRow), findsNWidgets(3));
      expect(find.byType(ToolCallRow), findsNWidgets(3));
      expect(
        find.textContaining('Visible front-stage reply!', findRichText: true),
        findsOneWidget,
      );

      // Tap quick CoT toggle in TitleBar -> all ThoughtRows hide, tools/replies & state remain.
      await tester.tap(find.byKey(const ValueKey<String>('titlebar-toggle-cot')));
      await tester.pumpAndSettle();
      expect(showCot, isFalse);
      expect(find.byType(PolyglotThoughtRow), findsNothing);
      expect(find.byType(ToolCallRow), findsNWidgets(3));
      expect(controller.state.entries.whereType<ThoughtEntry>().length, 1);

      // Tap again -> historical ThoughtRows immediately reappear.
      await tester.tap(find.byKey(const ValueKey<String>('titlebar-toggle-cot')));
      await tester.pumpAndSettle();
      expect(showCot, isTrue);
      expect(find.byType(PolyglotThoughtRow), findsNWidgets(3));
    },
  );
}
