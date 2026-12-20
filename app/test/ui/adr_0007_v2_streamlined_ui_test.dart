import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/broadcast_config_tray.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/graph/turn_graph_tab.dart';
import 'package:polyglot/ui/features/transcript/anchor_side_branches_strip.dart';
import 'package:polyglot/ui/features/transcript/branch_entries_view.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';

/// Process runner that simulates only a specific subset of executables being
/// installed (e.g. `agy` and `codex-acp` installed, `grok` unavailable).
final class _SelectiveInstallRunner implements ProcessRunner {
  const _SelectiveInstallRunner({required this.installedCommands});

  final Set<String> installedCommands;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => installedCommands.contains(command) ? '/bin/$command' : null;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '1.0.0', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

AgentProfile _profile(String id, String name, AgentProviderKind kind) =>
    AgentProfile(id: id, name: name, command: '$id-acp', providerKind: kind);

Widget _wrapApp(
  Widget child, {
  Brightness brightness = Brightness.dark,
  Locale locale = const Locale('en'),
}) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: buildPolyglotTheme(brightness: brightness, accentId: 'supernova'),
  home: Scaffold(body: child),
);

void main() {
  final t0 = DateTime.utc(2026, 12, 17, 6, 0, 0);

  group('ADR 0007 v2 Streamlined Aerospace UI Contracts', () {
    testWidgets(
      '#1 + #4: Mainline MergedBranchGroupCard groups consecutive mergeGroupId entries with side-by-side/stacked toggle, Turn Graph collapses to single converged node, and AnchorSideBranchesStrip auto-hides when all landed',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final snapshot = SessionSnapshot(
          id: 'sess-merge-1',
          agentProfileId: 'agy',
          workspacePath: '/tmp/acme/demo-app',
          title: 'Converged Merge',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'Compare parsers'),
            AssistantMessageEntry(
              id: 'b-agy-1',
              timestamp: t0.add(const Duration(seconds: 1)),
              text: 'Pratt parser details',
              isStreaming: false,
              agentId: 'agy',
              modelLabel: 'Gemini 4 Neon',
              branchId: 'br-agy',
            ),
            AssistantMessageEntry(
              id: 'b-codex-1',
              timestamp: t0.add(const Duration(seconds: 2)),
              text: 'Recursive descent details',
              isStreaming: false,
              agentId: 'codex',
              modelLabel: 'GPT-6.2 Astra',
              branchId: 'br-codex',
            ),
            AssistantMessageEntry(
              id: 'land-agy',
              timestamp: t0.add(const Duration(seconds: 5)),
              text: 'Antigravity merged conclusion',
              isStreaming: false,
              agentId: 'agy',
              modelLabel: 'Gemini 4 Neon',
              turnDurationMs: 1450,
              turnUsage: const TokenUsage(inputTokens: 120, outputTokens: 80),
              summaryOfBranchId: 'br-agy',
              landedBy: BranchLandedBy.auto,
              mergeGroupId: 'mg-1',
            ),
            AssistantMessageEntry(
              id: 'land-codex',
              timestamp: t0.add(const Duration(seconds: 6)),
              text: 'Codex merged conclusion',
              isStreaming: false,
              agentId: 'codex',
              modelLabel: 'GPT-6.2 Astra',
              turnDurationMs: 2100,
              turnUsage: const TokenUsage(inputTokens: 150, outputTokens: 95),
              summaryOfBranchId: 'br-codex',
              landedBy: BranchLandedBy.auto,
              mergeGroupId: 'mg-1',
            ),
          ],
          entriesLoaded: true,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-agy',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              title: 'Gemini 4 Neon',
              status: SideBranchStatus.landed,
              summaryEntryId: 'land-agy',
              mergeGroupId: 'mg-1',
              landedBy: BranchLandedBy.auto,
              mainlineEpoch: 0,
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-codex',
              anchorEntryId: 'u1',
              agentProfileId: 'codex',
              title: 'GPT-6.2 Astra',
              status: SideBranchStatus.landed,
              summaryEntryId: 'land-codex',
              mergeGroupId: 'mg-1',
              landedBy: BranchLandedBy.auto,
              mainlineEpoch: 0,
              createdAt: t0,
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );

        final ctrl = SessionController.restored(
          snapshot: snapshot,
          profile: _profile('agy', 'Antigravity', AgentProviderKind.antigravity),
          processRunner: const _SelectiveInstallRunner(installedCommands: {}),
          eventBus: bus,
        );
        final composerCtrl = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(() {
          composerCtrl.dispose();
          focusNode.dispose();
          ctrl.dispose();
        });

        (String?, String?)? openedGraphTarget;

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 900,
              height: 700,
              child: TranscriptView(
                controller: ctrl,
                composerController: composerCtrl,
                composerFocusNode: focusNode,
                recentWorkspaces: const [],
                onOpenLog: () {},
                onOpenDiffInReview: (_) {},
                onRetryConnect: () {},
                onOpenTurnGraph: (sid, bid) => openedGraphTarget = (sid, bid),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // #4: All branches are landed -> inline AnchorSideBranchesStrip auto-hides!
        expect(
          find.byKey(const ValueKey<String>('anchor-branches-u1')),
          findsNothing,
        );

        // #1: Single MergedBranchGroupCard renders both replies + telemetry + inspect button.
        expect(
          find.byKey(const ValueKey<String>('merged-group-mg-1')),
          findsOneWidget,
        );
        expect(
          find.text('Merged · Gemini 4 Neon + GPT-6.2 Astra'),
          findsOneWidget,
        );
        expect(find.text('Antigravity merged conclusion'), findsOneWidget);
        expect(find.text('Codex merged conclusion'), findsOneWidget);
        expect(find.text('1.4s'), findsOneWidget);
        expect(find.text('2.1s'), findsOneWidget);

        // Toggle Side by side -> Stacked cleanly.
        await tester.tap(find.text('Stacked'));
        await tester.pumpAndSettle();
        expect(find.text('Antigravity merged conclusion'), findsOneWidget);

        // Clicking View original branch routes exact (sessionId, branchId).
        await tester.tap(
          find.byKey(const ValueKey<String>('merged-group-inspect-br-codex')),
        );
        await tester.pumpAndSettle();
        expect(openedGraphTarget, ('sess-merge-1', 'br-codex'));

        // Turn Graph renders ONE converged Lane 0 node (`tg-row-merge:mg-1`) & jumps to first entry.
        String? jumpedEntryId;
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 380,
              height: 600,
              child: TurnGraphTab(
                session: ctrl,
                onSelectEntry: (id) => jumpedEntryId = id,
              ),
            ),
            locale: const Locale('zh'),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('tg-row-merge:mg-1')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey<String>('tg-row-land-agy')), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('tg-row-land-codex')),
          findsNothing,
        );
        expect(
          find.text('已合并 · Gemini 4 Neon + GPT-6.2 Astra'),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey<String>('tg-row-merge:mg-1')));
        await tester.pumpAndSettle();
        expect(jumpedEntryId, 'land-agy');
      },
    );

    testWidgets(
      '#2: Landed branches hide follow-up input with read-only archive badge and expose Reopen branch inside ··· menu (inline strip & Turn Graph Inspector)',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final branches = <SideBranch>[
          SideBranch(
            branchId: 'br-landed',
            anchorEntryId: 'u1',
            agentProfileId: 'agy',
            title: 'Gemini 4 Neon',
            status: SideBranchStatus.landed,
            summaryEntryId: 'land-1',
            mainlineEpoch: 0,
            createdAt: t0,
          ),
          SideBranch(
            branchId: 'br-active',
            anchorEntryId: 'u1',
            agentProfileId: 'codex',
            title: 'GPT-6.2 Astra',
            status: SideBranchStatus.active,
            mainlineEpoch: 0,
            createdAt: t0,
          ),
        ];
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u1', timestamp: t0, text: 'Audit query'),
          AssistantMessageEntry(
            id: 'a-landed',
            timestamp: t0.add(const Duration(seconds: 1)),
            text: 'Archived landed reply',
            isStreaming: false,
            agentId: 'agy',
            branchId: 'br-landed',
          ),
          AssistantMessageEntry(
            id: 'a-active',
            timestamp: t0.add(const Duration(seconds: 2)),
            text: 'Active competing reply',
            isStreaming: false,
            agentId: 'codex',
            branchId: 'br-active',
          ),
          AssistantMessageEntry(
            id: 'land-1',
            timestamp: t0.add(const Duration(seconds: 3)),
            text: 'Mainline landed reply',
            isStreaming: false,
            agentId: 'agy',
            summaryOfBranchId: 'br-landed',
          ),
        ];

        // 1. Inline AnchorSideBranchesStrip: switch to landed tab -> follow-up hidden, read-only badge shown, Reopen restores input.
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 680,
              child: SingleChildScrollView(
                child: AnchorSideBranchesStrip(
                  anchorEntryId: 'u1',
                  branches: branches,
                  allEntries: entries,
                  onSendFollowup: (_, _) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branch-pill-br-landed')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('anchor-branch-readonly-br-landed')),
          findsOneWidget,
        );
        expect(find.text('Merged to mainline · Read-only'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('anchor-branch-followup-br-landed')),
          findsNothing,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branch-more-br-landed')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Reopen branch'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('anchor-branch-followup-br-landed')),
          findsOneWidget,
        );

        // 2. TurnGraphTab Inspector on landed branch: read-only archived until Reopen branch is tapped.
        final ctrl = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-ro-1',
            agentProfileId: 'agy',
            workspacePath: '/tmp/acme/demo-app',
            entries: entries,
            entriesLoaded: true,
            sideBranches: branches,
            createdAt: t0,
            updatedAt: t0,
          ),
          profile: _profile('agy', 'Antigravity', AgentProviderKind.antigravity),
          processRunner: const _SelectiveInstallRunner(installedCommands: {}),
          eventBus: bus,
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 380,
              height: 640,
              child: TurnGraphTab(
                session: ctrl,
                focusedBranchId: 'br-landed',
                focusRevision: 1,
              ),
            ),
            locale: const Locale('zh'),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('tg-inspector-readonly-br-landed')),
          findsOneWidget,
        );
        expect(find.text('已合入主线 · 只读归档'), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('tg-followup-input')), findsNothing);

        await tester.tap(find.byKey(const ValueKey<String>('tg-inspector-more')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('重新打开分支'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('tg-followup-input')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '#3 + #12: AnchorSideBranchesStrip scales 10 models in one horizontal tab strip (1 card or 2 compare) and shows Summarizing… feedback while landing',
      (tester) async {
        final branches = List<SideBranch>.generate(
          10,
          (i) => SideBranch(
            branchId: 'br-$i',
            anchorEntryId: 'u1',
            agentProfileId: i.isEven ? 'agy' : 'codex',
            title: 'Model Slot $i',
            status: SideBranchStatus.active,
            mainlineEpoch: 0,
            createdAt: t0,
          ),
        );
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u1', timestamp: t0, text: '10-model benchmark'),
          for (var i = 0; i < 10; i++)
            AssistantMessageEntry(
              id: 'msg-$i',
              timestamp: t0.add(Duration(seconds: i + 1)),
              text: 'Output from slot $i',
              isStreaming: false,
              agentId: i.isEven ? 'agy' : 'codex',
              branchId: 'br-$i',
            ),
        ];

        final adoptCompleter = Completer<void>();

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 720,
              child: SingleChildScrollView(
                child: AnchorSideBranchesStrip(
                  anchorEntryId: 'u1',
                  branches: branches,
                  allEntries: entries,
                  onAdopt: (id, {required switchAdopted}) =>
                      adoptCompleter.future,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Single horizontally scrollable tab strip, only 1 card rendered (never 10 stacked).
        expect(
          find.byKey(const ValueKey<String>('anchor-branch-tab-strip-u1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('anchor-branch-card-br-0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('anchor-branch-card-br-1')),
          findsNothing,
        );

        // Tap Adopt -> enters Summarizing… spinner state until Future settles (#12).
        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branch-adopt-br-0')),
        );
        await tester.pump();
        expect(find.text('Summarizing…'), findsOneWidget);

        adoptCompleter.complete();
        await tester.pumpAndSettle();
        expect(find.text('Summarizing…'), findsNothing);

        // BroadcastConfigTray > 4 slots displays quiet Kapton-gold concurrency warning (#3).
        final fiveSlots = List<BroadcastTargetSlot>.generate(
          5,
          (i) => BroadcastTargetSlot(
            agentId: 'agy',
            modelId: 'model-$i',
            modelName: 'Model $i',
          ),
        );
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 680,
              child: BroadcastConfigTray(
                providers: const [
                  BroadcastProviderCandidate(
                    agentId: 'agy',
                    name: 'Antigravity',
                    providerKind: AgentProviderKind.antigravity,
                  ),
                ],
                slots: fiveSlots,
                returnPolicy: BranchReturnPolicy.direct,
                onSlotsChanged: (_) {},
                onReturnPolicyChanged: (_) {},
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey<String>('broadcast-high-concurrency-warning'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '#5a + #5b + #6 + #7 + #9: Unavailable Grok excluded from Broadcast, Grok never displays Antigravity Gemini/Claude models, slots persist across mounts, and first-time Bypass Consent gates dispatch',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_v2_bc_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final db = PolyglotDatabase.inMemory();
        final registry = AgentRegistry(
          settingsService: settings,
          database: db,
          processRunner: const _SelectiveInstallRunner(
            installedCommands: <String>{'agy', 'codex-acp'},
          ),
        );
        addTearDown(() {
          registry.dispose();
          settings.dispose();
          db.close();
        });

        // Probe all built-ins: agy & codex installed, grok NOT installed!
        await registry.detectAll(checkAuth: false);
        expect(registry.detectionFor('grok')?.installed, isFalse);
        expect(registry.detectionFor('agy')?.installed, isTrue);

        // #7: Stale Antigravity models passed while active agent is Grok MUST NOT render under GROK!
        final staleAgyModelOpt = const ConfigOption(
          id: 'model',
          name: 'Model',
          category: 'model',
          type: 'select',
          currentValue: 'gemini-4-neon',
          options: <ConfigOptionChoice>[
            ConfigOptionChoice(value: 'gemini-4-neon', name: 'Gemini 4 Neon'),
            ConfigOptionChoice(
              value: 'claude-opus-5-5',
              name: 'Claude Opus 5.5',
            ),
          ],
        );
        expect(
          liveModelChoicesBelongToProvider(
            agentId: 'grok',
            liveModelIds: const ['gemini-4-neon', 'claude-opus-5-5'],
            agentRegistry: registry,
          ),
          isFalse,
        );

        // #7: Remote agents with uninstalled Grok also reject stale Antigravity models & exclude Grok from broadcast (#5b).
        final remoteAgents = <HubRemoteAgent>[
          const HubRemoteAgent(
            id: 'agy',
            name: 'Antigravity',
            providerKind: 'antigravity',
            installed: true,
            configOptions: <HubRemoteConfigOption>[
              HubRemoteConfigOption(
                id: 'model',
                name: 'Model',
                category: 'model',
                currentValue: 'gemini-4-neon',
                options: <HubRemoteConfigChoice>[
                  HubRemoteConfigChoice(
                    value: 'gemini-4-neon',
                    name: 'Gemini 4 Neon',
                  ),
                ],
              ),
            ],
          ),
          const HubRemoteAgent(
            id: 'grok',
            name: 'Grok',
            providerKind: 'grok',
            installed: false,
          ),
        ];
        expect(
          liveModelChoicesBelongToProvider(
            agentId: 'grok',
            liveModelIds: const ['gemini-4-neon'],
            remoteAgents: remoteAgents,
          ),
          isFalse,
        );
        final remoteBroadcastProviders = resolveAvailableBroadcastProviders(
          remoteAgents: remoteAgents,
          activeAgentId: 'agy',
        );
        expect(
          remoteBroadcastProviders.map((p) => p.agentId).toList(),
          <String>['agy'],
        );

        final textCtrl = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(() {
          textCtrl.dispose();
          focusNode.dispose();
        });

        // Verify ComposerBar model button does not leak stale Gemini label when on Grok.
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 680,
              child: ComposerBar(
                controller: textCtrl,
                focusNode: focusNode,
                heroMode: false,
                agentId: 'grok',
                agentName: 'Grok',
                providerKind: AgentProviderKind.grok,
                agentRegistry: registry,
                modelLabel: 'Gemini 4 Neon',
                modelConfigOption: staleAgyModelOpt,
                isAgentReady: false,
                isBusy: false,
                workspacePath: '/tmp/acme/demo-app',
                recentWorkspaces: const [],
                onSelectModel: (_) {},
                onSwitchProviderModel: (_, _) {},
                onSubmit: (_, _) {},
                onStop: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Gemini 4 Neon'), findsNothing);
        expect(find.text('Grok'), findsOneWidget);

        // #5b + #5a + #6: Open broadcast on Antigravity -> Grok excluded, slots saved, consent dialog gates dispatch!
        List<BroadcastTargetSlot>? persistedSlots;
        var consentDismissed = false;
        var broadcastCalls = 0;

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 680,
              child: ComposerBar(
                controller: textCtrl,
                focusNode: focusNode,
                heroMode: false,
                agentId: 'agy',
                agentName: 'Antigravity',
                providerKind: AgentProviderKind.antigravity,
                agentRegistry: registry,
                savedBroadcastTargets: const <BroadcastTargetSlot>[
                  BroadcastTargetSlot(
                    agentId: 'agy',
                    modelId: 'gemini-4-neon',
                    modelName: 'Gemini 4 Neon',
                    thoughtLevel: 'high',
                  ),
                  // Stale unavailable Grok slot must be filtered out (#5b)!
                  BroadcastTargetSlot(agentId: 'grok'),
                ],
                onSavedBroadcastTargetsChanged: (slots) =>
                    persistedSlots = slots,
                requireBranchBypassConsent: true,
                onDismissBranchBypassConsent: () => consentDismissed = true,
                isAgentReady: true,
                isBusy: false,
                workspacePath: '/tmp/acme/demo-app',
                recentWorkspaces: const [],
                onSubmit: (_, _) {},
                onStop: () {},
                onBroadcast:
                    (
                      text,
                      targets, {
                      required autoLand,
                      required returnPolicy,
                      required singleRound,
                      attachments = const <ComposerAttachment>[],
                    }) {
                      broadcastCalls++;
                    },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('composer-broadcast-toggle')),
        );
        await tester.pumpAndSettle();

        // Saved Gemini 4 Neon + High restored, Grok filtered out!
        expect(find.text('Gemini 4 Neon'), findsOneWidget);
        expect(find.text('High'), findsOneWidget);
        expect(find.text('Grok'), findsNothing);

        // Open "+ Add model slot" popover -> Grok is NOT listed; pick Claude Opus 5.5 on Antigravity.
        await tester.tap(
          find.byKey(const ValueKey<String>('broadcast-add-slot')),
        );
        await tester.pumpAndSettle();
        expect(find.text('GROK'), findsNothing);
        await tester.tap(
          find.byKey(
            const ValueKey<String>(
              'broadcast-popover-model-agy-claude-opus-5-5',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(persistedSlots, hasLength(2));
        expect(persistedSlots![1].agentId, 'agy');
        expect(persistedSlots![1].modelId, 'claude-opus-5-5');

        // Submit broadcast -> first-time Bypass Permission Consent Dialog appears (#6).
        textCtrl.text = 'Compare architectures';
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('composer-send-button')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('branch-bypass-consent-dialog')),
          findsOneWidget,
        );

        // Cancel preserves draft & aborts dispatch.
        await tester.tap(
          find.byKey(const ValueKey<String>('branch-bypass-consent-cancel')),
        );
        await tester.pumpAndSettle();
        expect(broadcastCalls, 0);
        expect(textCtrl.text, 'Compare architectures');

        // Re-submit, check "Don't show again", Continue -> persists dismissal & dispatches!
        await tester.tap(
          find.byKey(const ValueKey<String>('composer-send-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('branch-bypass-consent-checkbox')),
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('branch-bypass-consent-confirm')),
        );
        await tester.pumpAndSettle();

        expect(consentDismissed, isTrue);
        expect(broadcastCalls, 1);
      },
    );

    testWidgets(
      '#8: TurnGraphTab renders dashed mainlineBreak pill (EN & ZH) between disconnected filtered subgraphs',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final snapshot = SessionSnapshot(
          id: 'sess-breaks',
          agentProfileId: 'agy',
          workspacePath: '/tmp/acme/demo-app',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'Turn 1'),
            AssistantMessageEntry(
              id: 'a1',
              timestamp: t0.add(const Duration(seconds: 1)),
              text: 'Reply 1',
              isStreaming: false,
              agentId: 'agy',
            ),
            UserPromptEntry(
              id: 'u2',
              timestamp: t0.add(const Duration(seconds: 2)),
              text: 'Turn 2',
            ),
            AssistantMessageEntry(
              id: 'a2',
              timestamp: t0.add(const Duration(seconds: 3)),
              text: 'Reply 2',
              isStreaming: false,
              agentId: 'agy',
            ),
            UserPromptEntry(
              id: 'u3',
              timestamp: t0.add(const Duration(seconds: 4)),
              text: 'Turn 3',
            ),
            AssistantMessageEntry(
              id: 'b1-a',
              timestamp: t0.add(const Duration(seconds: 5)),
              text: 'Pinned branch 1',
              isStreaming: false,
              agentId: 'codex',
              branchId: 'br-1',
            ),
            AssistantMessageEntry(
              id: 'b3-a',
              timestamp: t0.add(const Duration(seconds: 6)),
              text: 'Pinned branch 3',
              isStreaming: false,
              agentId: 'codex',
              branchId: 'br-3',
            ),
          ],
          entriesLoaded: true,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-1',
              anchorEntryId: 'u1',
              agentProfileId: 'codex',
              status: SideBranchStatus.active,
              pinned: true,
              mainlineEpoch: 0,
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-3',
              anchorEntryId: 'u3',
              agentProfileId: 'codex',
              status: SideBranchStatus.active,
              pinned: true,
              mainlineEpoch: 0,
              createdAt: t0,
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );

        final ctrl = SessionController.restored(
          snapshot: snapshot,
          profile: _profile('agy', 'Antigravity', AgentProviderKind.antigravity),
          processRunner: const _SelectiveInstallRunner(installedCommands: {}),
          eventBus: bus,
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 360,
              height: 600,
              child: TurnGraphTab(session: ctrl),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Filter to Pinned -> hides a1, u2, a2 (3 hidden mainline turns) between u1 and u3!
        await tester.tap(find.text('Pinned'));
        await tester.pumpAndSettle();

        expect(find.text('··· 3 turns hidden'), findsOneWidget);
      },
    );

    testWidgets(
      '#10 + #15 + #16: TranscriptView uses inline Composer Fork Strip (no modal), hides Reset on Turn 1, and closed-interval rewinds Turn 2 with Composer pre-fill',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final tmp = Directory.systemTemp.createTempSync('polyglot_v2_tr_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final db = PolyglotDatabase.inMemory();
        final registry = AgentRegistry(
          settingsService: settings,
          database: db,
          processRunner: const _SelectiveInstallRunner(
            installedCommands: <String>{'agy', 'codex-acp'},
          ),
        );
        addTearDown(() {
          registry.dispose();
          settings.dispose();
          db.close();
        });
        await registry.detectAll(checkAuth: false);

        final ctrl = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-fork-rewind',
            agentProfileId: 'agy',
            workspacePath: '/tmp/acme/demo-app',
            entries: <TranscriptEntry>[
              UserPromptEntry(id: 'u1', timestamp: t0, text: 'First prompt'),
              AssistantMessageEntry(
                id: 'a1',
                timestamp: t0.add(const Duration(seconds: 1)),
                text: 'First answer',
                isStreaming: false,
                agentId: 'agy',
              ),
              UserPromptEntry(
                id: 'u2',
                timestamp: t0.add(const Duration(seconds: 2)),
                text: 'Second editable prompt',
              ),
              AssistantMessageEntry(
                id: 'a2',
                timestamp: t0.add(const Duration(seconds: 3)),
                text: 'Second answer',
                isStreaming: false,
                agentId: 'agy',
              ),
            ],
            entriesLoaded: true,
            createdAt: t0,
            updatedAt: t0,
          ),
          profile: _profile('agy', 'Antigravity', AgentProviderKind.antigravity),
          processRunner: const _SelectiveInstallRunner(installedCommands: {}),
          eventBus: bus,
        );
        final composerCtrl = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(() {
          composerCtrl.dispose();
          focusNode.dispose();
          ctrl.dispose();
        });

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 820,
              height: 700,
              child: TranscriptView(
                controller: ctrl,
                composerController: composerCtrl,
                composerFocusNode: focusNode,
                agentRegistry: registry,
                recentWorkspaces: const [],
                onOpenLog: () {},
                onOpenDiffInReview: (_) {},
                onRetryConnect: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // #16: Turn 1 (u1) has NO Reset button; Turn 2 (u2) HAS Reset button!
        expect(find.byKey(const ValueKey<String>('prompt-reset-u1')), findsNothing);
        expect(find.byKey(const ValueKey<String>('prompt-reset-u2')), findsOneWidget);

        // #10: Hover u1 and tap Fork -> opens inline Composer Fork Context Strip (no Dialog!).
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(find.text('First prompt')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('prompt-fork-u1')));
        await tester.pumpAndSettle();

        expect(find.byType(Dialog), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('composer-fork-strip')),
          findsOneWidget,
        );
        expect(find.text('Forking from Turn 1'), findsOneWidget);

        // Tap Create idle branch -> forks directly from u1 without needing a prompt!
        await tester.tap(
          find.byKey(const ValueKey<String>('composer-fork-create-idle')),
        );
        await tester.pumpAndSettle();
        expect(ctrl.state.sideBranches, isNotEmpty);
        expect(ctrl.state.sideBranches.first.anchorEntryId, 'u1');
        expect(
          find.byKey(const ValueKey<String>('composer-fork-strip')),
          findsNothing,
        );

        // #16: Hover u2, tap Reset -> user rewind dialog -> confirms closed-interval [u2, end] & pre-fills u2.text!
        await mouse.moveTo(tester.getCenter(find.text('Second editable prompt')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('prompt-reset-u2')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reset-confirm-proceed')),
        );
        await tester.pumpAndSettle();

        expect(composerCtrl.text, 'Second editable prompt');
        expect(
          ctrl.state.activeMainlineEntries.map((e) => e.id).toList(),
          <String>['u1', 'a1'],
        );

        // #15: In TurnGraphTab, tail assistant a1 hides Reset because nothing follows it!
        String? prefilledFromGraph;
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 360,
              height: 600,
              child: TurnGraphTab(
                session: ctrl,
                onPrefillComposer: (t) => prefilledFromGraph = t,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await mouse.moveTo(
          tester.getCenter(find.byKey(const ValueKey<String>('tg-row-a1'))),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('tg-row-reset-a1')), findsNothing);
        expect(prefilledFromGraph, isNull);
      },
    );

    testWidgets(
      '#11 + #13: polyglot_branch_peek deep-unwraps nested arguments and jumps to (sessionId, readBranchId) without falling back to caller branch; side branch renders Markdown thoughts, trace group, and telemetry footer',
      (tester) async {
        (String?, String?)? jumpedTarget;

        final peekTool = ToolCallEntry(
          id: 'tc-peek-1',
          toolCallId: 'call-peek-1',
          title: 'polyglot_app__polyglot_branch_peek',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{
            'arguments':
                '{"sessionId":"sess-target-9","branchId":"br-caller","read_branch_id":"br-peer-2"}',
          },
          timestamp: t0,
        );

        final branch = SideBranch(
          branchId: 'br-caller',
          anchorEntryId: 'u1',
          agentProfileId: 'agy',
          title: 'Gemini 4 Neon',
          status: SideBranchStatus.active,
          mainlineEpoch: 0,
          createdAt: t0,
        );
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u1', timestamp: t0, text: 'Compare'),
          ThoughtEntry(
            id: 'th-md-1',
            timestamp: t0.add(const Duration(seconds: 1)),
            startedAt: t0.add(const Duration(seconds: 1)),
            completedAt: t0.add(const Duration(seconds: 4)),
            text: 'Checking **critical** `lock_free` invariant',
            branchId: 'br-caller',
          ),
          ToolCallEntry(
            id: peekTool.id,
            toolCallId: peekTool.toolCallId,
            title: peekTool.title,
            kind: peekTool.kind,
            status: peekTool.status,
            rawInput: peekTool.rawInput,
            timestamp: t0.add(const Duration(seconds: 5)),
            branchId: 'br-caller',
          ),
          AssistantMessageEntry(
            id: 'a-br-1',
            timestamp: t0.add(const Duration(seconds: 7)),
            text: 'Verified peer output cleanly.',
            isStreaming: false,
            agentId: 'agy',
            modelLabel: 'Gemini 4 Neon',
            turnDurationMs: 2400,
            turnUsage: const TokenUsage(inputTokens: 200, outputTokens: 90),
            branchId: 'br-caller',
          ),
        ];

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 680,
              child: SingleChildScrollView(
                child: AnchorSideBranchesStrip(
                  anchorEntryId: 'u1',
                  branches: <SideBranch>[branch],
                  allEntries: entries,
                  onOpenInTurnGraph: (sid, bid) => jumpedTarget = (sid, bid),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // #13: Trace group renders both thought + tool; assistant telemetry footer renders duration + model!
        expect(
          find.byKey(const ValueKey<String>('branch-trace-group-th-md-1')),
          findsOneWidget,
        );
        expect(find.text('1 thought · 1 tool'), findsOneWidget);
        expect(find.text('2.4s'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('branch-stats-a-br-1')),
          findsOneWidget,
        );

        // Expand Markdown thought inside side branch (#13).
        await tester.tap(
          find.byKey(const ValueKey<String>('branch-thought-toggle-th-md-1')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('lock_free', findRichText: true),
          findsOneWidget,
        );

        // #11: Expand peek tool row -> shows accurate target peer & session, jump passes ('sess-target-9', 'br-peer-2')!
        expect(find.text('Peeked peer · br-peer-2'), findsOneWidget);
        await tester.tap(find.text('Peeked peer · br-peer-2'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('branch-tool-peek-target-chip')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('branch-tool-peek-session-chip')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('branch-tool-open-graph')),
        );
        await tester.pumpAndSettle();
        expect(jumpedTarget, ('sess-target-9', 'br-peer-2'));

        // Direct ToolCallRow with nested input map & peerBranchId alias also extracts cleanly.
        (String?, String?)? directJump;
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 600,
              child: ToolCallRow(
                entry: ToolCallEntry(
                  id: 'tc-peek-direct',
                  toolCallId: 'call-peek-direct',
                  title: 'polyglot_branch_peek',
                  kind: 'other',
                  status: ToolCallStatus.completed,
                  rawInput: const <String, Object?>{
                    'params': <String, Object?>{
                      'targetSessionId': 'sess-remote-42',
                      'peerBranchId': 'br-sib-7',
                    },
                  },
                  timestamp: t0,
                ),
                workspacePath: '/tmp/acme/demo-app',
                initialExpanded: true,
                onOpenTurnGraph: (sid, bid) => directJump = (sid, bid),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('branch-tool-open-graph')),
        );
        await tester.pumpAndSettle();
        expect(directJump, ('sess-remote-42', 'br-sib-7'));
      },
    );

    testWidgets(
      '#11 regression: agy acp PascalCase Arguments wrapper unwraps readBranchId and sessionId cleanly',
      (tester) async {
        (String?, String?)? jumped;
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 600,
              child: ToolCallRow(
                entry: ToolCallEntry(
                  id: 'tc-peek-agy-pascal',
                  toolCallId: 'call-peek-agy-pascal',
                  title: 'polyglot_branch_peek',
                  kind: 'other',
                  status: ToolCallStatus.completed,
                  rawInput: const <String, Object?>{
                    'Arguments': <String, Object?>{
                      'includeSiblingSummaries': true,
                      'readBranchId': 'br_demo-deepseek_0001',
                      'sessionId': 'session-example-1',
                    },
                    'ServerName': 'polyglot_app',
                    'ToolName': 'polyglot_branch_peek',
                  },
                  rawOutput: const <String, Object?>{
                    'ok': true,
                    'sessionId': 'session-example-1',
                    'mainlineEpoch': 0,
                    'mainlineDelta': <Object?>[],
                    'siblingSummaries': <Object?>[],
                    'peerEntries': <Object?>[],
                  },
                  timestamp: t0,
                ),
                workspacePath: '/tmp/acme/demo-app',
                initialExpanded: true,
                onOpenTurnGraph: (sid, bid) => jumped = (sid, bid),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Peeked peer · br_demo-deepseek_0001'),
          findsAtLeastNWidgets(1),
        );
        expect(
          find.byKey(const ValueKey<String>('branch-tool-peek-target-chip')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('branch-tool-peek-session-chip')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('branch-tool-open-graph')),
        );
        await tester.pumpAndSettle();
        expect(jumped, ('session-example-1', 'br_demo-deepseek_0001'));
      },
    );

    testWidgets(
      'Land all skips active branches with no assistant reply and surfaces land RPC errors inline',
      (tester) async {
        final t0 = DateTime.utc(2026, 4, 17, 13, 50);
        final branches = <SideBranch>[
          SideBranch(
            branchId: 'br_astra',
            anchorEntryId: 'u1',
            agentProfileId: 'codex',
            title: '6.3 Astra',
            status: SideBranchStatus.active,
            createdAt: t0,
            updatedAt: t0,
          ),
          SideBranch(
            branchId: 'br_deepseek',
            anchorEntryId: 'u1',
            agentProfileId: 'custom-deepseek',
            title: 'DeepSeek-V4-Pro',
            status: SideBranchStatus.active,
            createdAt: t0,
            updatedAt: t0,
          ),
          SideBranch(
            branchId: 'br_tool_only_neon',
            anchorEntryId: 'u1',
            agentProfileId: 'agy',
            title: 'Gemini 4 Neon',
            status: SideBranchStatus.active,
            createdAt: t0,
            updatedAt: t0,
          ),
          SideBranch(
            branchId: 'br_unstarted_grok',
            anchorEntryId: 'u1',
            agentProfileId: 'grok',
            title: 'Grok',
            status: SideBranchStatus.active,
            createdAt: t0,
            updatedAt: t0,
          ),
        ];
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u1', text: 'Recap last night', timestamp: t0),
          AssistantMessageEntry(
            id: 'a_astra',
            branchId: 'br_astra',
            text: 'Astra summary',
            isStreaming: false,
            timestamp: t0,
          ),
          AssistantMessageEntry(
            id: 'a_ds',
            branchId: 'br_deepseek',
            text: 'DeepSeek summary',
            isStreaming: false,
            timestamp: t0,
          ),
          ThoughtEntry(
            id: 'th_neon',
            branchId: 'br_tool_only_neon',
            text: 'Checking sessions...',
            startedAt: t0,
            completedAt: t0,
            timestamp: t0,
          ),
          ToolCallEntry(
            id: 'tc_neon',
            branchId: 'br_tool_only_neon',
            toolCallId: 'call_denied',
            title: 'MCP Tool polyglot_list_sessions',
            kind: 'execute',
            status: ToolCallStatus.failed,
            timestamp: t0,
          ),
          UserPromptEntry(
            id: 'u_unstarted',
            branchId: 'br_unstarted_grok',
            text: 'Recap last night',
            timestamp: t0,
          ),
        ];

        List<String>? landedIds;
        var shouldFail = false;

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 900,
              child: AnchorSideBranchesStrip(
                anchorEntryId: 'u1',
                branches: branches,
                allEntries: entries,
                onAdopt: (_, {required switchAdopted}) async {},
                onLandSelected: (ids) async {
                  if (shouldFail) {
                    throw StateError('empty_branch: no reply');
                  }
                  landedIds = ids;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Land all counts all 3 branches that executed a logical turn
        // (including thought/tool-only Neon), skipping only truly empty Grok.
        expect(find.text('Land all (3)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('anchor-branch-check-br_astra')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey<String>('anchor-branch-check-br_tool_only_neon'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey<String>('anchor-branch-check-br_unstarted_grok'),
          ),
          findsNothing,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branches-land-all')),
        );
        await tester.pumpAndSettle();
        expect(landedIds, <String>[
          'br_astra',
          'br_deepseek',
          'br_tool_only_neon',
        ]);

        // When land RPC throws, an inline error banner surfaces cleanly (never swallowed silently)
        shouldFail = true;
        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branches-land-all')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('anchor-branches-error-u1')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'LandedTraceView renders immutable landedTrace clusters expanded for tool-only turns and collapsible for prose turns',
      (tester) async {
        final t0 = DateTime.utc(2026, 12, 17, 4, 0, 0);
        final trace = <TranscriptEntry>[
          ThoughtEntry(
            id: 'lt_th_1',
            text: 'Inspecting session list.',
            startedAt: t0,
            completedAt: t0.add(const Duration(seconds: 2)),
            timestamp: t0,
          ),
          ToolCallEntry(
            id: 'lt_tc_1',
            toolCallId: 'call_lt_1',
            title: 'MCP Tool polyglot_list_sessions',
            kind: 'execute',
            status: ToolCallStatus.failed,
            timestamp: t0,
          ),
        ];

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 720,
              child: LandedTraceView(
                entries: trace,
                workspacePath: '/repo',
                expandedThoughtIds: <String>{},
                expandedToolIds: <String>{},
                keyPrefix: 'test-landed',
                initialExpanded: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('1 thought · 1 tool'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('test-landed-tool-lt_tc_1')),
          findsOneWidget,
        );
      },
    );
  });
}
