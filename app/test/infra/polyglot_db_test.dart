import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/transcript_models.dart';

void main() {
  group('PolyglotDatabase (native sqlite3)', () {
    late PolyglotDatabase db;

    setUp(() {
      db = PolyglotDatabase.inMemory();
    });

    tearDown(() {
      db.close();
    });

    test(
      'persists and cold-restores cross-provider sessions, entries, diffs, plans, and pinning',
      () {
        final t0 = DateTime.utc(2026, 12, 6, 1, 0, 0);
        final snap1 = SessionSnapshot(
          id: 'sess-relay-1',
          agentProfileId: 'codex',
          workspacePath: r'C:\workspace\polyglot',
          acpSessionId: 'acp-codex-99',
          title: 'Refactor unified ACP adapter',
          pinned: true,
          parentSessionId: null,
          participatingAgentIds: const ['agy', 'codex'],
          activeTierLabel: 'ChatGPT Plus',
          createdAt: t0,
          updatedAt: t0.add(const Duration(minutes: 4)),
          plan: const [
            PlanEntry(content: 'Define AgentAdapter', status: 'completed'),
            PlanEntry(content: 'Wire Codex preset', status: 'in_progress'),
            PlanEntry(content: 'Add SQLite store', status: 'pending'),
          ],
          entries: [
            UserPromptEntry(
              id: 'e-1',
              timestamp: t0,
              text: 'Build the unified AgentAdapter layer.',
              attachments: const [
                PromptAttachmentSummary(
                  displayName: 'agent_adapter.dart',
                  kind: ComposerAttachmentKind.file,
                  path: 'lib/agents/agent_adapter.dart',
                ),
              ],
            ),
            ThoughtEntry(
              id: 'e-2',
              timestamp: t0.add(const Duration(seconds: 2)),
              startedAt: t0.add(const Duration(seconds: 2)),
              text: 'Mapping capability slots across providers...',
              completedAt: t0.add(const Duration(seconds: 5)),
            ),
            ToolCallEntry(
              id: 'e-3',
              timestamp: t0.add(const Duration(seconds: 6)),
              toolCallId: 'call_edit_adapter',
              title: 'Edit agent_adapter.dart',
              kind: 'edit',
              status: ToolCallStatus.completed,
              locations: const [
                ToolCallLocation(path: r'C:\workspace\polyglot\lib\agents\agent_adapter.dart'),
              ],
              content: const [
                ToolCallDiffContent(
                  path: r'C:\workspace\polyglot\lib\agents\agent_adapter.dart',
                  oldText: '// old',
                  newText: 'abstract class AgentAdapter {}',
                ),
              ],
            ),
            AssistantMessageEntry(
              id: 'e-4',
              timestamp: t0.add(const Duration(seconds: 9)),
              text: 'Implemented AgentAdapter with dynamic slots.',
              isStreaming: false,
              agentId: 'agy',
              modelId: 'gemini-4-neon',
              modelLabel: 'Gemini 4 Neon',
            ),
            ProviderHandoffEntry(
              id: 'e-5',
              timestamp: t0.add(const Duration(minutes: 2)),
              fromAgentId: 'agy',
              toAgentId: 'codex',
              toAgentName: 'Codex',
              toModelLabel: '6.2 Astra',
            ),
            AssistantMessageEntry(
              id: 'e-6',
              timestamp: t0.add(const Duration(minutes: 3)),
              text: 'Reviewed adapter slots — looks solid.',
              isStreaming: false,
              agentId: 'codex',
              modelId: '6.2-astra',
              modelLabel: '6.2 Astra',
            ),
          ],
          configOptions: const [
            ConfigOption(
              id: 'model',
              name: 'Model',
              category: 'model',
              type: 'select',
              currentValue: '6.2-astra',
              options: [
                ConfigOptionChoice(value: '6.2-astra', name: '6.2 Astra'),
              ],
            ),
          ],
          availableCommands: const [
            AvailableCommand(name: 'review', description: 'Review diff'),
          ],
          usage: const SessionUsage(
            contextUsed: 12000,
            contextSize: 200000,
            lastTurnUsage: TokenUsage(totalTokens: 12000),
          ),
        );

        final snap2 = SessionSnapshot(
          id: 'sess-unpinned-2',
          agentProfileId: 'agy',
          workspacePath: r'C:\workspace\polyglot',
          title: 'Earlier unpinned session',
          pinned: false,
          participatingAgentIds: const ['agy'],
          createdAt: t0,
          updatedAt: t0.add(const Duration(minutes: 10)),
        );

        db.saveSession(snap2);
        db.saveSession(snap1);

        final loaded = db.loadAllSessions();
        expect(loaded, hasLength(2));
        // Pinned sessions always sort ahead of newer unpinned sessions
        expect(loaded[0].id, equals('sess-relay-1'));
        expect(loaded[0].isColdRestored, isTrue);
        expect(loaded[0].pinned, isTrue);
        expect(loaded[0].agentProfileId, equals('codex'));
        expect(loaded[0].acpSessionId, equals('acp-codex-99'));
        expect(loaded[0].participatingAgentIds, equals(['agy', 'codex']));
        expect(loaded[0].activeTierLabel, equals('ChatGPT Plus'));
        expect(loaded[0].plan, hasLength(3));
        expect(loaded[0].entries, hasLength(6));

        final restoredPrompt = loaded[0].entries[0] as UserPromptEntry;
        expect(restoredPrompt.attachments, hasLength(1));
        expect(
          restoredPrompt.attachments.single.displayName,
          equals('agent_adapter.dart'),
        );

        final restoredTool = loaded[0].entries[2] as ToolCallEntry;
        expect(restoredTool.diffs, hasLength(1));
        expect(
          restoredTool.diffs.single.newText,
          equals('abstract class AgentAdapter {}'),
        );

        final restoredHandoff = loaded[0].entries[4] as ProviderHandoffEntry;
        expect(restoredHandoff.fromAgentId, equals('agy'));
        expect(restoredHandoff.toAgentId, equals('codex'));
        expect(restoredHandoff.toModelLabel, equals('6.2 Astra'));

        final restoredCodexMsg = loaded[0].entries[5] as AssistantMessageEntry;
        expect(restoredCodexMsg.agentId, equals('codex'));
        expect(restoredCodexMsg.modelLabel, equals('6.2 Astra'));

        // Unpin flips sort order so newer snap2 comes first
        db.setSessionPinned('sess-relay-1', false);
        final reordered = db.loadAllSessions();
        expect(reordered[0].id, equals('sess-unpinned-2'));

        // Delete removes session & cascading entries
        db.deleteSession('sess-relay-1');
        expect(db.loadAllSessions(), hasLength(1));
      },
    );

    test(
      'persists custom ACP profiles, cached capability profiles, and storage stats',
      () {
        const custom = AgentProfile(
          id: 'custom-goose',
          name: 'Goose ACP',
          command: 'goose',
          args: ['acp'],
          env: {'GOOSE_PROVIDER': 'anthropic'},
          providerKind: AgentProviderKind.custom,
          isBuiltIn: false,
        );
        db.saveCustomAgentProfile(custom);

        final profiles = db.loadCustomAgentProfiles();
        expect(profiles, hasLength(1));
        expect(profiles.single.id, equals('custom-goose'));
        expect(profiles.single.command, equals('goose'));
        expect(profiles.single.args, equals(['acp']));
        expect(profiles.single.env['GOOSE_PROVIDER'], equals('anthropic'));

        const caps = AgentCapabilityProfile(
          agentId: 'agy',
          agentName: 'Antigravity',
          agentVersion: '1.5.25',
          tierLabel: 'Google AI Ultra',
          capabilities: AgentCapabilities(
            loadSession: true,
            sessionCapabilities: SessionCapabilities(resume: true, load: true),
          ),
          configOptions: [
            ConfigOption(
              id: 'model',
              name: 'Model',
              category: 'model',
              type: 'select',
              currentValue: 'gemini-4-neon',
              options: [
                ConfigOptionChoice(value: 'gemini-4-neon', name: 'Gemini 4 Neon'),
                ConfigOptionChoice(value: 'claude-opus-5-5', name: 'Claude Opus 5.5'),
              ],
            ),
          ],
          commands: [
            AvailableCommand(name: 'status', description: 'Show status'),
          ],
        );
        db.saveCapabilityProfile(caps);

        final allCaps = db.loadAllCapabilityProfiles();
        expect(allCaps['agy']?.tierLabel, equals('Google AI Ultra'));
        expect(allCaps['agy']?.modelCount, equals(2));
        expect(allCaps['agy']?.capabilities.sessionCapabilities.resume, isTrue);

        final stats = db.readStorageStats(totalAgentCount: 3);
        expect(stats.agentCount, equals(3));
        expect(stats.cachedModelCount, equals(2));

        db.deleteCustomAgentProfile('custom-goose');
        expect(db.loadCustomAgentProfiles(), isEmpty);
      },
    );

    test(
      'loadSessionEntriesPage returns indexed reverse-chronological pages',
      () {
        final now = DateTime(2026, 12, 14, 2, 30);
        final entries = <TranscriptEntry>[
          for (var i = 0; i < 7; i++)
            UserPromptEntry(
              id: 'u-$i',
              timestamp: now.add(Duration(seconds: i)),
              text: 'Prompt #$i',
            ),
        ];
        db.saveSession(
          SessionSnapshot(
            id: 'sess-paged',
            agentProfileId: 'agy',
            workspacePath: '/repo',
            title: 'Paged Session',
            status: SessionStatus.idle,
            entries: entries,
            createdAt: now,
            updatedAt: now.add(const Duration(seconds: 7)),
          ),
        );

        final tail = db.loadSessionEntriesPage('sess-paged', limit: 3);
        expect(tail.totalEntryCount, equals(7));
        expect(tail.hasMoreBefore, isTrue);
        expect(tail.oldestSeq, equals(4));
        expect(tail.seqs, equals([4, 5, 6]));
        expect(
          tail.entries.map((e) => (e as UserPromptEntry).text).toList(),
          equals(['Prompt #4', 'Prompt #5', 'Prompt #6']),
        );

        final prev = db.loadSessionEntriesPage(
          'sess-paged',
          limit: 3,
          beforeSeq: tail.oldestSeq,
        );
        expect(prev.totalEntryCount, equals(7));
        expect(prev.hasMoreBefore, isTrue);
        expect(prev.oldestSeq, equals(1));
        expect(prev.seqs, equals([1, 2, 3]));
        expect(
          prev.entries.map((e) => (e as UserPromptEntry).text).toList(),
          equals(['Prompt #1', 'Prompt #2', 'Prompt #3']),
        );

        final first = db.loadSessionEntriesPage(
          'sess-paged',
          limit: 3,
          beforeSeq: prev.oldestSeq,
        );
        expect(first.totalEntryCount, equals(7));
        expect(first.hasMoreBefore, isFalse);
        expect(first.oldestSeq, equals(0));
        expect(first.seqs, equals([0]));
        expect(
          (first.entries.single as UserPromptEntry).text,
          equals('Prompt #0'),
        );
      },
    );

    test(
      'round-trips all 8 TranscriptEntry variants, landedTrace, cold-restore settling, and non-JSON-safe raw tool payloads',
      () {
        final t0 = DateTime.utc(2026, 12, 15, 8, 0, 0);
        const hostMeta = HostTurnMeta(
          origin: TurnOrigin.host,
          presentation: TurnPresentation.pill,
          touchActivityTimestamp: false,
          hostTurnId: 'ht-codec-1',
          pillMeta: HostTurnPillMeta(
            label: 'Automated check',
            icon: 'sparkle',
          ),
        );

        final entries = <TranscriptEntry>[
          UserPromptEntry(
            id: 'e-user',
            timestamp: t0,
            text: 'Run full check',
            invokedSkillLabel: '/verify',
            compatNotice: 'compat-fallback',
            isSteered: true,
            sourceSessionId: 'sess-origin-1',
            sourceSessionTitle: 'Origin Session',
            delegationDepth: 2,
            senderDeviceName: 'Test-Mobile',
            branchId: 'branch-a',
            detached: true,
            detachedAtEpoch: 3,
            turnMeta: hostMeta,
          ),
          ThoughtEntry(
            id: 'e-thought',
            timestamp: t0.add(const Duration(seconds: 1)),
            text: 'Checking invariants',
            startedAt: t0.add(const Duration(seconds: 1)),
            completedAt: t0.add(const Duration(seconds: 4)),
            agentId: 'agy',
            modelId: 'gemini-4-neon',
            modelLabel: 'Gemini 4 Neon',
            branchId: 'branch-a',
            subagentId: 'sub-1',
            turnMeta: hostMeta,
          ),
          AssistantMessageEntry(
            id: 'e-assistant',
            timestamp: t0.add(const Duration(seconds: 5)),
            text: 'Merged branch result.',
            isStreaming: true,
            messageId: 'msg-42',
            agentId: 'codex',
            modelId: 'codex-1',
            modelLabel: 'Codex 1',
            turnUsage: const TokenUsage(
              inputTokens: 300,
              outputTokens: 120,
              totalTokens: 420,
            ),
            turnDurationMs: 1850,
            summaryOfBranchId: 'branch-a',
            landedBy: BranchLandedBy.agent,
            mergeGroupId: '  mg-7  ',
            subagentId: '   ',
            landedTrace: <TranscriptEntry>[
              ThoughtEntry(
                id: 'lt-1',
                timestamp: t0.add(const Duration(seconds: 2)),
                text: 'Branch thought',
                startedAt: t0.add(const Duration(seconds: 2)),
                completedAt: t0.add(const Duration(seconds: 3)),
                modelId: 'codex-1',
                modelLabel: 'Codex 1',
              ),
              ToolCallEntry(
                id: 'lt-2',
                timestamp: t0.add(const Duration(seconds: 3)),
                toolCallId: 'call-branch-1',
                title: 'Read file',
                kind: 'read',
                status: ToolCallStatus.completed,
                locations: const [
                  ToolCallLocation(
                    path: '/workspace/demo-app/README.md',
                    line: 10,
                  ),
                ],
                content: const [
                  ToolCallDiffContent(
                    path: '/workspace/demo-app/README.md',
                    oldText: 'a',
                    newText: 'b',
                  ),
                ],
                rawInput: const {'path': 'README.md'},
                rawOutput: const {'ok': true},
              ),
            ],
            turnMeta: hostMeta,
          ),
          ToolCallEntry(
            id: 'e-tool',
            timestamp: t0.add(const Duration(seconds: 6)),
            toolCallId: 'call-safe-1',
            title: 'Inspect payload',
            kind: 'execute',
            status: ToolCallStatus.failed,
            rawInput: const {'cmd': 'status', 'retries': 1},
            // Non-JSON-encodable object must be stripped safely rather than throwing.
            rawOutput: Object(),
            agentId: 'codex',
            subagentId: 'sub-tool-1',
            turnMeta: hostMeta,
          ),
          ProviderHandoffEntry(
            id: 'e-handoff',
            timestamp: t0.add(const Duration(seconds: 7)),
            fromAgentId: 'agy',
            toAgentId: 'codex',
            toAgentName: 'Codex',
            toModelLabel: 'Codex 1',
            summaryNote: 'Handed off after audit',
            branchId: 'branch-a',
            detached: true,
            detachedAtEpoch: 4,
          ),
          LocalShellEntry(
            id: 'e-shell',
            timestamp: t0.add(const Duration(seconds: 8)),
            command: 'git status',
            workingDirectory: '/workspace/demo-app',
            stdout: 'On branch main',
            stderr: '',
            exitCode: 0,
            isRunning: true,
            sharedWithAgent: false,
            contextDelivered: true,
            durationMs: 45,
          ),
          CompactionEntry(
            id: 'e-compact-orphan',
            timestamp: t0.add(const Duration(seconds: 9)),
            status: CompactionStatus.inProgress,
            trigger: CompactionTrigger.auto,
            summary: 'Partial summary',
            tokensBefore: 120000,
            tokensAfter: 32000,
          ),
          CompactionEntry(
            id: 'e-compact-done',
            timestamp: t0.add(const Duration(seconds: 10)),
            status: CompactionStatus.completed,
            trigger: CompactionTrigger.manual,
            summary: 'Compacted cleanly',
            tokensBefore: 90000,
            tokensAfter: 18000,
            error: 'minor warning',
          ),
          ChildCompletionEntry(
            id: 'e-child',
            timestamp: t0.add(const Duration(seconds: 11)),
            childSessionId: 'sess-child-1',
            childTitle: 'Audit Worker',
            sourceNodeId: 'node-1',
            status: ChildCompletionStatus.completed,
            summary: 'All green',
          ),
        ];

        db.saveSession(
          SessionSnapshot(
            id: 'sess-codec-contract',
            agentProfileId: 'codex',
            workspacePath: '/workspace/demo-app',
            title: 'Codec Contract Session',
            entries: entries,
            createdAt: t0,
            updatedAt: t0.add(const Duration(seconds: 12)),
          ),
        );

        final loaded = db.loadSessionEntries('sess-codec-contract');
        expect(loaded, hasLength(9));

        final user = loaded[0] as UserPromptEntry;
        expect(user.invokedSkillLabel, equals('/verify'));
        expect(user.compatNotice, equals('compat-fallback'));
        expect(user.isSteered, isTrue);
        expect(user.sourceSessionId, equals('sess-origin-1'));
        expect(user.sourceSessionTitle, equals('Origin Session'));
        expect(user.delegationDepth, equals(2));
        expect(user.senderDeviceName, equals('Test-Mobile'));
        expect(user.branchId, equals('branch-a'));
        expect(user.detached, isTrue);
        expect(user.detachedAtEpoch, equals(3));
        expect(user.turnMeta, equals(hostMeta));

        final thought = loaded[1] as ThoughtEntry;
        expect(
          thought.startedAt.millisecondsSinceEpoch,
          equals(t0.add(const Duration(seconds: 1)).millisecondsSinceEpoch),
        );
        expect(
          thought.completedAt?.millisecondsSinceEpoch,
          equals(t0.add(const Duration(seconds: 4)).millisecondsSinceEpoch),
        );
        expect(thought.agentId, equals('agy'));
        expect(thought.modelId, equals('gemini-4-neon'));
        expect(thought.subagentId, equals('sub-1'));
        expect(thought.turnMeta, equals(hostMeta));

        final assistant = loaded[2] as AssistantMessageEntry;
        expect(assistant.isStreaming, isFalse);
        expect(assistant.messageId, equals('msg-42'));
        expect(assistant.turnUsage?.totalTokens, equals(420));
        expect(assistant.turnDurationMs, equals(1850));
        expect(assistant.summaryOfBranchId, equals('branch-a'));
        expect(assistant.landedBy, equals(BranchLandedBy.agent));
        expect(assistant.mergeGroupId, equals('mg-7'));
        expect(assistant.subagentId, isNull);
        expect(assistant.landedTrace, hasLength(2));
        final landedThought = assistant.landedTrace[0] as ThoughtEntry;
        expect(landedThought.text, equals('Branch thought'));
        expect(landedThought.agentId, equals('codex'));
        final landedTool = assistant.landedTrace[1] as ToolCallEntry;
        expect(landedTool.toolCallId, equals('call-branch-1'));
        expect(landedTool.rawInput, equals({'path': 'README.md'}));
        expect(landedTool.rawOutput, equals({'ok': true}));

        final tool = loaded[3] as ToolCallEntry;
        expect(tool.status, equals(ToolCallStatus.failed));
        expect(tool.rawInput, equals({'cmd': 'status', 'retries': 1}));
        expect(tool.rawOutput, isNull);
        expect(tool.subagentId, equals('sub-tool-1'));

        final handoff = loaded[4] as ProviderHandoffEntry;
        expect(handoff.summaryNote, equals('Handed off after audit'));
        expect(handoff.detached, isTrue);
        expect(handoff.detachedAtEpoch, equals(4));

        final shell = loaded[5] as LocalShellEntry;
        expect(shell.command, equals('git status'));
        expect(shell.workingDirectory, equals('/workspace/demo-app'));
        expect(shell.stdout, equals('On branch main'));
        expect(shell.exitCode, equals(0));
        expect(shell.isRunning, isFalse);
        expect(shell.sharedWithAgent, isFalse);
        expect(shell.contextDelivered, isTrue);
        expect(shell.durationMs, equals(45));

        final orphanCompaction = loaded[6] as CompactionEntry;
        expect(orphanCompaction.status, equals(CompactionStatus.cancelled));
        expect(orphanCompaction.trigger, equals(CompactionTrigger.auto));
        expect(orphanCompaction.tokensBefore, equals(120000));
        expect(orphanCompaction.tokensAfter, equals(32000));

        final doneCompaction = loaded[7] as CompactionEntry;
        expect(doneCompaction.status, equals(CompactionStatus.completed));
        expect(doneCompaction.trigger, equals(CompactionTrigger.manual));
        expect(doneCompaction.summary, equals('Compacted cleanly'));
        expect(doneCompaction.error, equals('minor warning'));

        final child = loaded[8] as ChildCompletionEntry;
        expect(child.childSessionId, equals('sess-child-1'));
        expect(child.childTitle, equals('Audit Worker'));
        expect(child.sourceNodeId, equals('node-1'));
        expect(child.status, equals(ChildCompletionStatus.completed));
        expect(child.summary, equals('All green'));

        final byId = db.loadSessionEntryById('sess-codec-contract', 'e-shell');
        expect(byId, isNotNull);
        expect(byId!.seq, equals(5));
        expect((byId.entry as LocalShellEntry).command, equals('git status'));

        final toolsOnly = db.loadSessionToolCallEntries('sess-codec-contract');
        expect(toolsOnly, hasLength(1));
        expect(toolsOnly.single.id, equals('e-tool'));
      },
    );
  });
}
