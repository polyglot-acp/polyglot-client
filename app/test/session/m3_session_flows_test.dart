import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';

import '../helpers/fake_acpd_engine_bridge.dart';

final class _NoopProcessRunner implements ProcessRunner {
  int startCount = 0;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => '/fake/$command';

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '1.5.25', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    startCount++;
    throw UnsupportedError('Pure-Dart ACP subprocess spawn is retired');
  }
}

String _extractWireText(Map<String, Object?> payload) {
  final rawBlocks = payload['blocks'];
  if (rawBlocks is List && rawBlocks.isNotEmpty) {
    final buf = StringBuffer();
    for (final b in rawBlocks.whereType<Map<Object?, Object?>>()) {
      final t = b['text'];
      if (t is String) buf.write(t);
    }
    if (buf.isNotEmpty) return buf.toString();
  }
  return (payload['prompt'] as String?) ?? '';
}

/// Scripted Rust Hub Protocol v1 engine simulator capturing hydrate/create/
/// prompt/switch envelopes and emitting realistic `affinities_replace` +
/// assistant reply deltas (3-tier ACP resume itself is unit-tested inside
/// Rust `acpd-core`).
final class _ScriptedRustFlowEngine {
  _ScriptedRustFlowEngine() {
    engine = FakeAcpdEngineBridge(
      autoEchoPrompt: false,
      onPrompt: (eng, sess, payload, corrId) async {
        final wireText = _extractWireText(payload);
        final displayText = (payload['prompt'] as String?) ?? wireText;
        recordedPrompts.add(wireText);

        final existingAff = sess.providerAffinities[sess.agentId];
        final String acpSid;
        if (existingAff != null && existingAff['acpSessionId'] is String) {
          acpSid = existingAff['acpSessionId']! as String;
          resumedAcpSessionIds.add(acpSid);
        } else {
          final label = sess.agentId == 'codex' ? 'codex' : 'antigravity';
          acpSid = 'acp-new-$label-${++_sessionSeq}';
        }
        sess.acpSessionId = acpSid;
        sess.isColdRestored = false;

        final userEntry = <String, Object?>{
          'id': '${sess.id}-u-${++_entrySeq}',
          'type': 'user_prompt',
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'text': displayText,
        };
        sess.entries.add(userEntry);
        sess.status = 'running';
        sess.activityState = 'thinking';
        eng.emitAck(corrId, {'detail': 'accepted', 'sessionId': sess.id});
        eng.emitDelta(sess.id, [
          {'op': 'entry_append', 'entry': userEntry},
          {
            'op': 'status_update',
            'status': 'running',
            'activityState': 'thinking',
          },
        ]);

        await Future<void>.delayed(Duration.zero);
        final replyName = sess.agentId == 'codex' ? 'Codex' : 'Antigravity';
        final assistEntry = <String, Object?>{
          'id': '${sess.id}-a-${++_entrySeq}',
          'type': 'assistant_message',
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'text': 'Reply from $replyName',
          'isStreaming': false,
          'agentId': sess.agentId,
        };
        sess.entries.add(assistEntry);
        sess.providerAffinities[sess.agentId] = <String, Object?>{
          'acpSessionId': acpSid,
          'syncedEntryCount': sess.entries.length,
        };
        sess.status = 'idle';
        sess.activityState = 'done';
        eng.emitDelta(sess.id, [
          {'op': 'entry_append', 'entry': assistEntry},
          {
            'op': 'affinities_replace',
            'acpSessionId': acpSid,
            'providerAffinities': Map<String, Object?>.of(
              sess.providerAffinities,
            ),
          },
          {
            'op': 'status_update',
            'status': 'idle',
            'activityState': 'done',
            'lastStopReason': 'end_turn',
          },
        ]);
      },
    );
  }

  late final FakeAcpdEngineBridge engine;
  final List<String> recordedPrompts = <String>[];
  final List<String> resumedAcpSessionIds = <String>[];
  int _sessionSeq = 0;
  int _entrySeq = 0;

  List<Map<String, Object?>> envelopesOfType(String type) => engine
      .sentEnvelopes
      .where((e) => e['type'] == type)
      .toList(growable: false);

  void dispose() => engine.dispose();
}

void main() {
  group('M3 Cold Restore, Hydration & Cross-Provider Relay Flows (Rust Engine)', () {
    late Directory tempDir;
    late PolyglotDatabase db;
    late SettingsService settings;
    late AgentStateEventBus eventBus;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('polyglot_flows_');
      db = PolyglotDatabase.inMemory();
      settings = SettingsService(
        store: JsonStore(filePath: p.join(tempDir.path, 'settings.json')),
      );
      eventBus = AgentStateEventBus();
    });

    tearDown(() async {
      await eventBus.dispose();
      settings.dispose();
      db.close();
      await tempDir.delete(recursive: true);
    });

    SessionSnapshot seedColdSession() {
      final t0 = DateTime.utc(2026, 12, 6, 2, 0, 0);
      final snap = SessionSnapshot(
        id: 'cold-1',
        agentProfileId: 'agy',
        workspacePath: tempDir.path,
        acpSessionId: 'acp-orig-777',
        title: 'Build M3 storage',
        participatingAgentIds: const ['agy'],
        createdAt: t0,
        updatedAt: t0,
        entries: [
          UserPromptEntry(id: 'u1', timestamp: t0, text: 'Add SQLite storage'),
          AssistantMessageEntry(
            id: 'a1',
            timestamp: t0.add(const Duration(seconds: 3)),
            text: 'Added WAL SQLite persistence.',
            isStreaming: false,
            agentId: 'agy',
            modelId: 'gemini-4-neon',
            modelLabel: 'Gemini 4 Neon',
          ),
        ],
      );
      db.saveSession(snap);
      return snap;
    }

    test(
      'Tier 1 cold restore sends 0 engine RPCs; first prompt hydrates providerAffinities and resumes acpSessionId',
      () async {
        seedColdSession();
        final runner = _NoopProcessRunner();
        final scripted = _ScriptedRustFlowEngine();
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        )..attachAcpdEngineBridge(scripted.engine.bridge);
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
          acpdEngineBridge: scripted.engine.bridge,
        );

        manager.restoreFromDatabase();
        expect(manager.sessions, hasLength(1));
        expect(manager.sessions.single.state.isColdRestored, isTrue);
        // Strictly 0% idle CPU: zero subprocesses and zero Rust hydrate RPCs on launch!
        expect(runner.startCount, equals(0));
        expect(scripted.engine.hydratedSessionIds, isEmpty);
        expect(scripted.engine.createdSessionIds, isEmpty);

        // Sending next prompt hydrates SQLite state + affinity into Rust and resumes acp-orig-777.
        await manager.sessions.single.sendPrompt('Continue with tests');
        expect(scripted.engine.hydratedSessionIds, contains('cold-1'));
        expect(scripted.resumedAcpSessionIds, contains('acp-orig-777'));
        expect(
          manager.sessions.single.state.acpSessionId,
          equals('acp-orig-777'),
        );
        expect(manager.sessions.single.state.isColdRestored, isFalse);

        await manager.closeAll();
        manager.dispose();
        scripted.dispose();
        registry.dispose();
      },
    );

    test(
      'cold hydration preserves existing SQLite transcript without duplicating entries across turns',
      () async {
        seedColdSession();
        final runner = _NoopProcessRunner();
        final scripted = _ScriptedRustFlowEngine();
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        )..attachAcpdEngineBridge(scripted.engine.bridge);
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
          acpdEngineBridge: scripted.engine.bridge,
        );

        manager.restoreFromDatabase();
        await manager.sessions.single.sendPrompt('Next step');

        final hydratePayload =
            (scripted.envelopesOfType('session.hydrate').single['payload']!
                    as Map)
                .cast<String, Object?>();
        expect(hydratePayload['entries'], hasLength(2));
        final texts = manager.sessions.single.state.entries
            .whereType<AssistantMessageEntry>()
            .map((e) => e.text)
            .toList();
        expect(
          texts,
          equals(['Added WAL SQLite persistence.', 'Reply from Antigravity']),
        );

        await manager.closeAll();
        manager.dispose();
        scripted.dispose();
        registry.dispose();
      },
    );

    test(
      'cold hydration supplies structured handoffSummary to Rust for Tier-3 fallback while keeping transcript clean',
      () async {
        seedColdSession();
        final runner = _NoopProcessRunner();
        final scripted = _ScriptedRustFlowEngine();
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        )..attachAcpdEngineBridge(scripted.engine.bridge);
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
          acpdEngineBridge: scripted.engine.bridge,
        );

        manager.restoreFromDatabase();
        await manager.sessions.single.sendPrompt('Pick up where we left off');

        final hydratePayload =
            (scripted.envelopesOfType('session.hydrate').single['payload']!
                    as Map)
                .cast<String, Object?>();
        final summary = hydratePayload['handoffSummary'] as String?;
        expect(summary, isNotNull);
        expect(summary, contains('## Previous Conversation Summary'));
        expect(summary, contains('Added WAL SQLite persistence.'));

        // User-visible transcript remains clean (no raw XML tags shown!)
        final userEntry = manager.sessions.single.state.entries
            .whereType<UserPromptEntry>()
            .last;
        expect(userEntry.text, equals('Pick up where we left off'));

        await manager.closeAll();
        manager.dispose();
        scripted.dispose();
        registry.dispose();
      },
    );

    test(
      'in-thread switchProvider relay & 1-click forkForReview hand off seamlessly across providers',
      () async {
        final runner = _NoopProcessRunner();
        final scripted = _ScriptedRustFlowEngine();
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        )..attachAcpdEngineBridge(scripted.engine.bridge);
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
          acpdEngineBridge: scripted.engine.bridge,
        );

        final session = manager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: tempDir.path,
          initialTitle: 'Unify ACP adapters',
        );
        await session.sendPrompt('Implement adapter layer');
        expect(session.state.participatingAgentIds, equals(['agy']));

        // Switch mid-thread from Antigravity -> Codex
        await session.switchProvider(
          targetProfile: AgentPresets.codex(),
          targetModelId: '6.2-astra',
          cachedCapabilities: registry.capabilitiesFor('codex'),
        );
        expect(session.state.agentProfileId, equals('codex'));
        expect(session.state.participatingAgentIds, equals(['agy', 'codex']));
        expect(
          session.state.entries.whereType<ProviderHandoffEntry>(),
          hasLength(1),
        );
        expect(
          scripted.envelopesOfType('session.switch_provider'),
          hasLength(1),
        );

        // Next prompt routes to Codex cleanly
        await session.sendPrompt('Review the implementation');
        final codexReply = session.state.entries
            .whereType<AssistantMessageEntry>()
            .last;
        expect(codexReply.agentId, equals('codex'));
        expect(codexReply.text, equals('Reply from Codex'));

        // 1-click Fork & Review spawns a linked child session with custom prompt
        final forked = await manager.forkForReview(
          source: session,
          reviewerProfile: AgentPresets.codex(),
          modelId: '6.2-astra',
          thoughtLevel: 'xhigh',
          modeId: 'read-only',
          customPrompt: 'Audit SQLite locking and Windows .cmd resolution.',
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(forked.state.parentSessionId, equals(session.state.id));
        expect(forked.state.title, equals('Review: Unify ACP adapters'));
        expect(
          scripted.recordedPrompts.last,
          contains('<polyglot_review_handoff>'),
        );
        expect(
          scripted.recordedPrompts.last,
          contains('Audit SQLite locking and Windows .cmd resolution.'),
        );

        await manager.closeAll();
        manager.dispose();
        scripted.dispose();
        registry.dispose();
      },
    );

    test(
      'folderless session passes a valid scratch cwd to Rust session.create and persists hasWorkspace == false',
      () async {
        final runner = _NoopProcessRunner();
        final scripted = _ScriptedRustFlowEngine();
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        )..attachAcpdEngineBridge(scripted.engine.bridge);
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
          acpdEngineBridge: scripted.engine.bridge,
        );

        final session = manager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: '',
        );
        expect(session.state.hasWorkspace, isFalse);

        await session.sendPrompt('Explain Dart isolates briefly');
        final createPayload =
            (scripted.envelopesOfType('session.create').single['payload']!
                    as Map)
                .cast<String, Object?>();
        final effectiveCwd = createPayload['workspacePath'] as String? ?? '';
        expect(effectiveCwd, isNotEmpty);
        expect(Directory(effectiveCwd).existsSync(), isTrue);
        expect(session.state.hasWorkspace, isFalse);
        expect(
          session.state.entries.whereType<AssistantMessageEntry>().single.text,
          equals('Reply from Antigravity'),
        );

        // Persisted in SQLite as folderless
        final saved = db.loadAllSessions();
        expect(saved.single.hasWorkspace, isFalse);

        await manager.closeAll();
        manager.dispose();
        scripted.dispose();
        registry.dispose();
      },
    );

    test(
      'pending provider handoff banner updates when switching models and disappears when reverting to origin provider',
      () async {
        final runner = _NoopProcessRunner();
        final scripted = _ScriptedRustFlowEngine();
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        )..attachAcpdEngineBridge(scripted.engine.bridge);
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
          acpdEngineBridge: scripted.engine.bridge,
        );

        final session = manager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: tempDir.path,
        );
        await session.sendPrompt('Hello from Antigravity');
        final originalAcpId = session.state.acpSessionId;

        // 1. Switch from Antigravity -> Codex (6.2 Astra)
        await session.switchProvider(
          targetProfile: AgentPresets.codex(),
          targetModelId: '6.2-astra',
          cachedCapabilities: registry.capabilitiesFor('codex'),
        );
        var handoffs = session.state.entries
            .whereType<ProviderHandoffEntry>()
            .toList();
        expect(handoffs, hasLength(1));
        expect(handoffs.single.toAgentId, equals('codex'));
        expect(handoffs.single.toModelLabel, equals('6.2 Astra'));

        // 2. Before sending a turn, switch model within Codex -> 6.1 Sol
        await session.selectModel('6.1-sol');
        handoffs = session.state.entries
            .whereType<ProviderHandoffEntry>()
            .toList();
        expect(handoffs, hasLength(1));
        expect(handoffs.single.toModelLabel, equals('6.1 Sol'));

        // 3. Before sending a turn, switch BACK to Antigravity -> banner disappears!
        await session.switchProvider(
          targetProfile: AgentPresets.agy(),
          targetModelId: 'gemini-4-neon',
          cachedCapabilities: registry.capabilitiesFor('agy'),
        );
        expect(
          session.state.entries.whereType<ProviderHandoffEntry>(),
          isEmpty,
        );
        expect(session.state.participatingAgentIds, equals(['agy']));
        expect(session.state.acpSessionId, equals(originalAcpId));

        await manager.closeAll();
        manager.dispose();
        scripted.dispose();
        registry.dispose();
      },
    );

    test(
      'per-provider session affinity tracks each provider session across round-trip switches and SQLite persistence',
      () async {
        final runner = _NoopProcessRunner();
        final scripted = _ScriptedRustFlowEngine();
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        )..attachAcpdEngineBridge(scripted.engine.bridge);
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
          acpdEngineBridge: scripted.engine.bridge,
        );

        final session = manager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: tempDir.path,
          initialTitle: 'Affinity Round Trip',
        );

        // Turn 1: Antigravity creates its native ACP session affinity.
        await session.sendPrompt('Remember secret codeword ORION-42');
        final agySessionId = session.state.acpSessionId!;
        expect(agySessionId, contains('antigravity'));
        expect(
          session.state.providerSessions['agy']?.acpSessionId,
          equals(agySessionId),
        );

        // Switch Antigravity -> Codex (first visit to Codex creates Codex affinity).
        await session.switchProvider(
          targetProfile: AgentPresets.codex(),
          targetModelId: '6.2-astra',
          cachedCapabilities: registry.capabilitiesFor('codex'),
        );
        await session.sendPrompt('Summarize what Neon said');
        final codexSessionId = session.state.acpSessionId!;
        expect(codexSessionId, contains('codex'));

        // Switch BACK Codex -> Antigravity: restores agySessionId affinity and marks cold-restored.
        await session.switchProvider(
          targetProfile: AgentPresets.agy(),
          targetModelId: 'gemini-4-neon',
          cachedCapabilities: registry.capabilitiesFor('agy'),
        );
        expect(session.state.acpSessionId, equals(agySessionId));
        expect(session.state.isColdRestored, isTrue);

        await session.sendPrompt('Do you still remember our codeword?');
        expect(scripted.resumedAcpSessionIds, contains(agySessionId));
        expect(session.state.acpSessionId, equals(agySessionId));

        // Switch BACK Antigravity -> Codex: restores codexSessionId affinity cleanly.
        await session.switchProvider(
          targetProfile: AgentPresets.codex(),
          targetModelId: '6.2-astra',
          cachedCapabilities: registry.capabilitiesFor('codex'),
        );
        expect(session.state.acpSessionId, equals(codexSessionId));
        await session.sendPrompt('Confirm final state');
        expect(scripted.resumedAcpSessionIds, contains(codexSessionId));

        // SQLite cold restart preserves BOTH providers' affinity sessions!
        final restoredSnapshots = db.loadAllSessions();
        expect(restoredSnapshots, hasLength(1));
        final restored = restoredSnapshots.single;
        expect(
          restored.providerSessions['agy']?.acpSessionId,
          equals(agySessionId),
        );
        expect(
          restored.providerSessions['codex']?.acpSessionId,
          equals(codexSessionId),
        );

        await manager.closeAll();
        manager.dispose();
        scripted.dispose();
        registry.dispose();
      },
    );

    test(
      'buildHandoffContext never lets verbose tool calls evict earlier dialogue turns',
      () {
        final now = DateTime.utc(2026, 12, 6, 11, 35);
        final entries = <TranscriptEntry>[
          UserPromptEntry(
            id: 'u1',
            timestamp: now,
            text: 'Original requirement: preserve Neon memory ORION-99.',
          ),
          AssistantMessageEntry(
            id: 'a1',
            timestamp: now,
            text: 'Acknowledged ORION-99 and drafted plan.',
            isStreaming: false,
            agentId: 'agy',
            modelLabel: 'Gemini 4 Neon',
          ),
          for (var i = 0; i < 20; i++)
            ToolCallEntry(
              id: 't$i',
              toolCallId: 'tc$i',
              timestamp: now,
              title: 'Run diagnostic step $i',
              status: ToolCallStatus.completed,
              agentId: 'codex',
            ),
        ];

        final snapshot = SessionSnapshot(
          id: 's-tools',
          agentProfileId: 'codex',
          workspacePath: tempDir.path,
          entries: entries,
        );
        final handoff = snapshot.buildHandoffContext();
        expect(handoff, contains('ORION-99'));
        expect(handoff, contains('Acknowledged ORION-99 and drafted plan.'));
      },
    );
  });
}
