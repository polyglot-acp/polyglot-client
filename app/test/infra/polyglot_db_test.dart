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
  });
}
