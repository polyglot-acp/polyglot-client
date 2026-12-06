import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/polyglot_db.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';

/// In-memory scripted ACP JSON-RPC 2.0 server backed by [ManagedProcess].
final class _ScriptedAcpProcess implements ManagedProcess {
  _ScriptedAcpProcess({
    required this.agentName,
    required this.supportsResume,
    required this.supportsLoad,
    this.failResumeOrLoad = false,
    this.replayOnLoad = false,
    this.tierName,
    required this.recordedMethods,
    required this.recordedPrompts,
    required this.recordedResumedSessionIds,
    required this.nextSessionId,
  }) {
    _stdinController.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _handleLine,
          onDone: () {
            if (!_exitCompleter.isCompleted) _exitCompleter.complete(0);
          },
        );
  }

  final String agentName;
  final bool supportsResume;
  final bool supportsLoad;
  final bool failResumeOrLoad;
  final bool replayOnLoad;
  final String? tierName;
  final List<String> recordedMethods;
  final List<String> recordedPrompts;
  final List<String> recordedResumedSessionIds;
  final String Function(String agentName) nextSessionId;

  final _stdoutController = StreamController<List<int>>();
  final _stderrController = StreamController<List<int>>();
  final _stdinController = StreamController<List<int>>();
  final _exitCompleter = Completer<int>();

  @override
  int get pid => 4242;
  @override
  Stream<List<int>> get stdout => _stdoutController.stream;
  @override
  Stream<List<int>> get stderr => _stderrController.stream;
  @override
  StreamSink<List<int>> get stdin => _stdinController.sink;
  @override
  Future<int> get exitCode => _exitCompleter.future;

  void _send(Map<String, Object?> payload) {
    if (!_stdoutController.isClosed) {
      _stdoutController.add(utf8.encode('${jsonEncode(payload)}\n'));
    }
  }

  void _handleLine(String line) {
    if (line.trim().isEmpty) return;
    final msg = (jsonDecode(line) as Map).cast<String, Object?>();
    final id = msg['id'];
    final method = msg['method'] as String?;
    final params = (msg['params'] as Map?)?.cast<String, Object?>() ?? const {};
    if (method == null) return;
    recordedMethods.add(method);

    switch (method) {
      case 'initialize':
        _send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'protocolVersion': 1,
            'agentInfo': {'name': agentName, 'version': '2.13.0'},
            'agentCapabilities': {
              'loadSession': supportsLoad,
              'sessionCapabilities': {
                'resume': supportsResume ? <String, Object?>{} : null,
                'load': supportsLoad ? <String, Object?>{} : null,
              },
            },
          },
        });
      case 'session/new':
        final sid = nextSessionId(agentName);
        _send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'sessionId': sid,
            if (tierName != null)
              '_meta': {
                'antigravity': {
                  'tier': {'name': tierName},
                },
              },
            'configOptions': [
              {
                'id': 'model',
                'name': 'Model',
                'category': 'model',
                'type': 'select',
                'currentValue': agentName == 'Codex' ? '6.2-astra' : 'gemini-4-neon',
                'options': [
                  {
                    'value': agentName == 'Codex' ? '6.2-astra' : 'gemini-4-neon',
                    'name': agentName == 'Codex' ? '6.2 Astra' : 'Gemini 4 Neon',
                  },
                ],
              },
            ],
          },
        });
      case 'session/resume':
      case 'session/load':
        final reqSid = params['sessionId'] as String?;
        if (reqSid != null) recordedResumedSessionIds.add(reqSid);
        if (failResumeOrLoad) {
          _send({
            'jsonrpc': '2.0',
            'id': id,
            'error': {'code': -32004, 'message': 'Session expired on server'},
          });
          return;
        }
        if (method == 'session/load' && replayOnLoad) {
          // Simulate ACP history replay during session/load (must be deduplicated!)
          _send({
            'jsonrpc': '2.0',
            'method': 'session/update',
            'params': {
              'sessionId': params['sessionId'],
              'update': {
                'sessionUpdate': 'agent_message_chunk',
                'content': {'type': 'text', 'text': 'REPLAYED OLD TURN'},
              },
            },
          });
        }
        _send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'sessionId': params['sessionId'] ?? 'acp-restored',
            'configOptions': [
              {
                'id': 'model',
                'name': 'Model',
                'category': 'model',
                'type': 'select',
                'currentValue': 'gemini-4-neon',
                'options': [
                  {'value': 'gemini-4-neon', 'name': 'Gemini 4 Neon'},
                ],
              },
            ],
          },
        });
      case 'session/prompt':
        final blocks = (params['prompt'] as List<Object?>?) ?? const [];
        final promptText = blocks
            .whereType<Map<Object?, Object?>>()
            .where((b) => b['type'] == 'text')
            .map((b) => b['text']?.toString() ?? '')
            .join('\n');
        recordedPrompts.add(promptText);
        _send({
          'jsonrpc': '2.0',
          'method': 'session/update',
          'params': {
            'sessionId': params['sessionId'],
            'update': {
              'sessionUpdate': 'agent_message_chunk',
              'content': {
                'type': 'text',
                'text': 'Reply from $agentName',
              },
            },
          },
        });
        _send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'stopReason': 'end_turn'},
        });
      case 'session/set_config_option':
        _send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'configOptions': const <Object?>[]},
        });
      default:
        _send({'jsonrpc': '2.0', 'id': id, 'result': const <String, Object?>{}});
    }
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exitCompleter.isCompleted) _exitCompleter.complete(0);
    unawaited(_stdoutController.close());
    unawaited(_stderrController.close());
    unawaited(_stdinController.close());
    return true;
  }
}

final class _ScriptedProcessRunner implements ProcessRunner {
  _ScriptedProcessRunner({
    required this.supportsResume,
    required this.supportsLoad,
    this.failResumeOrLoad = false,
    this.replayOnLoad = false,
  });

  final bool supportsResume;
  final bool supportsLoad;
  final bool failResumeOrLoad;
  final bool replayOnLoad;

  int startCount = 0;
  int _sessionSeq = 0;
  final List<String> recordedMethods = [];
  final List<String> recordedPrompts = [];
  final List<String> recordedResumedSessionIds = [];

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
  }) async {
    startCount++;
    final isCodex =
        executable.contains('npx') ||
        arguments.any((a) => a.contains('codex'));
    return _ScriptedAcpProcess(
      agentName: isCodex ? 'Codex' : 'Antigravity',
      supportsResume: supportsResume,
      supportsLoad: supportsLoad,
      failResumeOrLoad: failResumeOrLoad,
      replayOnLoad: replayOnLoad,
      tierName: isCodex ? null : 'Google AI Ultra',
      recordedMethods: recordedMethods,
      recordedPrompts: recordedPrompts,
      recordedResumedSessionIds: recordedResumedSessionIds,
      nextSessionId: (name) => 'acp-new-${name.toLowerCase()}-${++_sessionSeq}',
    );
  }
}

void main() {
  group('M3 3-Tier Resume & Cross-Provider Relay Flows', () {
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
      'Tier 1 cold restore starts 0 processes, Tier 2a uses native session/resume',
      () async {
        seedColdSession();
        final runner = _ScriptedProcessRunner(
          supportsResume: true,
          supportsLoad: true,
        );
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        );
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
        );

        manager.restoreFromDatabase();
        expect(manager.sessions, hasLength(1));
        expect(manager.sessions.single.state.isColdRestored, isTrue);
        // Strictly 0% idle CPU: zero subprocesses spawned on launch!
        expect(runner.startCount, equals(0));

        // Sending next prompt triggers native session/resume (NOT session/new)
        await manager.sessions.single.sendPrompt('Continue with tests');
        expect(runner.startCount, equals(1));
        expect(runner.recordedMethods, contains('session/resume'));
        expect(runner.recordedMethods, isNot(contains('session/new')));
        expect(
          manager.sessions.single.state.acpSessionId,
          equals('acp-orig-777'),
        );
        expect(manager.sessions.single.state.isColdRestored, isFalse);

        await manager.closeAll();
        manager.dispose();
        registry.dispose();
      },
    );

    test(
      'Tier 2b uses session/load and deduplicates replayed ACP history',
      () async {
        seedColdSession();
        final runner = _ScriptedProcessRunner(
          supportsResume: false,
          supportsLoad: true,
          replayOnLoad: true,
        );
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        );
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
        );

        manager.restoreFromDatabase();
        await manager.sessions.single.sendPrompt('Next step');

        expect(runner.recordedMethods, contains('session/load'));
        // Original 2 entries + new UserPromptEntry + new AssistantMessageEntry = 4
        // (replayed "REPLAYED OLD TURN" MUST NOT appear or duplicate!)
        final texts = manager.sessions.single.state.entries
            .whereType<AssistantMessageEntry>()
            .map((e) => e.text)
            .toList();
        expect(texts, isNot(contains(contains('REPLAYED OLD TURN'))));
        expect(texts, equals(['Added WAL SQLite persistence.', 'Reply from Antigravity']));

        await manager.closeAll();
        manager.dispose();
        registry.dispose();
      },
    );

    test(
      'Tier 3 falls back cleanly to session/new + structured SQLite handoff when resume fails',
      () async {
        seedColdSession();
        final runner = _ScriptedProcessRunner(
          supportsResume: true,
          supportsLoad: true,
          failResumeOrLoad: true,
        );
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        );
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
        );

        manager.restoreFromDatabase();
        await manager.sessions.single.sendPrompt('Pick up where we left off');

        expect(runner.recordedMethods, contains('session/new'));
        expect(runner.recordedPrompts.single, contains('<polyglot_handoff_context>'));
        expect(runner.recordedPrompts.single, contains('Added WAL SQLite persistence.'));
        // User-visible transcript remains clean (no raw XML tags shown!)
        final userEntry = manager.sessions.single.state.entries
            .whereType<UserPromptEntry>()
            .last;
        expect(userEntry.text, equals('Pick up where we left off'));

        await manager.closeAll();
        manager.dispose();
        registry.dispose();
      },
    );

    test(
      'in-thread switchProvider relay & 1-click forkForReview hand off seamlessly across providers',
      () async {
        final runner = _ScriptedProcessRunner(
          supportsResume: true,
          supportsLoad: true,
        );
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        );
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
        );

        final session = manager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: tempDir.path,
          initialTitle: 'Unify ACP adapters',
        );
        await session.sendPrompt('Implement adapter layer');
        expect(session.state.participatingAgentIds, equals(['agy']));
        expect(registry.tierLabelFor('agy'), equals('Google AI Ultra'));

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

        // Next prompt connects to Codex and carries structured handoff context
        await session.sendPrompt('Review the implementation');
        expect(runner.recordedPrompts.last, contains('<polyglot_handoff_context>'));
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
          runner.recordedPrompts.last,
          contains('<polyglot_review_handoff>'),
        );
        expect(
          runner.recordedPrompts.last,
          contains('Audit SQLite locking and Windows .cmd resolution.'),
        );

        await manager.closeAll();
        manager.dispose();
        registry.dispose();
      },
    );

    test(
      'folderless session connects with a valid empty scratch cwd and persists hasWorkspace == false',
      () async {
        final runner = _ScriptedProcessRunner(
          supportsResume: true,
          supportsLoad: true,
        );
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        );
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
        );

        final session = manager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: '',
        );
        expect(session.state.hasWorkspace, isFalse);

        await session.sendPrompt('Explain Dart isolates briefly');
        expect(session.state.isConnected, isTrue);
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
        registry.dispose();
      },
    );

    test(
      'pending provider handoff banner updates when switching models and disappears when reverting to origin provider',
      () async {
        final runner = _ScriptedProcessRunner(
          supportsResume: true,
          supportsLoad: true,
        );
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        );
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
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
        registry.dispose();
      },
    );

    test(
      'per-provider session affinity natively resumes each provider session on round-trip switches with delta-only handoff and SQLite persistence',
      () async {
        final runner = _ScriptedProcessRunner(
          supportsResume: true,
          supportsLoad: true,
        );
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        );
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
        );

        final session = manager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: tempDir.path,
          initialTitle: 'Affinity Round Trip',
        );

        // Turn 1: Antigravity (Neon) creates its own native ACP session
        await session.sendPrompt('Remember secret codeword ORION-42');
        final agySessionId = session.state.acpSessionId!;
        expect(agySessionId, contains('antigravity'));
        expect(
          session.state.providerSessions['agy']?.acpSessionId,
          equals(agySessionId),
        );

        // Switch Antigravity -> Codex (first visit to Codex: new session + FULL handoff)
        await session.switchProvider(
          targetProfile: AgentPresets.codex(),
          targetModelId: '6.2-astra',
          cachedCapabilities: registry.capabilitiesFor('codex'),
        );
        await session.sendPrompt('Summarize what Neon said');
        final codexSessionId = session.state.acpSessionId!;
        expect(codexSessionId, contains('codex'));
        expect(
          runner.recordedPrompts.last,
          contains('## Previous Conversation Summary'),
        );
        expect(
          runner.recordedPrompts.last,
          contains('Remember secret codeword ORION-42'),
        );
        expect(
          runner.recordedPrompts.last,
          contains('Reply from Antigravity'),
        );

        // Switch BACK Codex -> Antigravity: MUST natively resume agySessionId
        // and send ONLY delta handoff (Codex's turn), NOT duplicating Turn 1!
        await session.switchProvider(
          targetProfile: AgentPresets.agy(),
          targetModelId: 'gemini-4-neon',
          cachedCapabilities: registry.capabilitiesFor('agy'),
        );
        expect(session.state.acpSessionId, equals(agySessionId));
        expect(session.state.isColdRestored, isTrue);

        await session.sendPrompt('Do you still remember our codeword?');
        expect(runner.recordedResumedSessionIds, contains(agySessionId));
        expect(session.state.acpSessionId, equals(agySessionId));
        expect(
          runner.recordedPrompts.last,
          contains('## Updates Since Your Last Turn (via Other Provider)'),
        );
        expect(
          runner.recordedPrompts.last,
          contains('Summarize what Neon said'),
        );
        expect(
          runner.recordedPrompts.last,
          contains('Reply from Codex'),
        );
        expect(
          runner.recordedPrompts.last,
          isNot(contains('Remember secret codeword ORION-42')),
        );

        // Switch BACK Antigravity -> Codex: MUST natively resume codexSessionId
        // and send ONLY delta of Antigravity's Turn 3!
        await session.switchProvider(
          targetProfile: AgentPresets.codex(),
          targetModelId: '6.2-astra',
          cachedCapabilities: registry.capabilitiesFor('codex'),
        );
        expect(session.state.acpSessionId, equals(codexSessionId));
        await session.sendPrompt('Confirm final state');
        expect(runner.recordedResumedSessionIds, contains(codexSessionId));
        expect(
          runner.recordedPrompts.last,
          contains('Do you still remember our codeword?'),
        );
        expect(
          runner.recordedPrompts.last,
          isNot(contains('Summarize what Neon said')),
        );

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
        registry.dispose();
      },
    );

    test(
      'return-visit Tier-3 fallback upgrades delta to FULL handoff when native resume fails',
      () async {
        final runner = _ScriptedProcessRunner(
          supportsResume: true,
          supportsLoad: true,
          failResumeOrLoad: true,
        );
        final registry = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
        );
        final manager = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          database: db,
          agentRegistry: registry,
        );

        final session = manager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: tempDir.path,
        );
        await session.sendPrompt('Remember secret codeword ORION-42');

        await session.switchProvider(
          targetProfile: AgentPresets.codex(),
          cachedCapabilities: registry.capabilitiesFor('codex'),
        );
        await session.sendPrompt('Codex intermediate check');

        // Return to Antigravity when server rejects resume/load: must fall back
        // to session/new AND upgrade handoff to FULL conversation summary!
        await session.switchProvider(
          targetProfile: AgentPresets.agy(),
          cachedCapabilities: registry.capabilitiesFor('agy'),
        );
        await session.sendPrompt('What was our original codeword?');

        expect(
          runner.recordedPrompts.last,
          contains('## Previous Conversation Summary'),
        );
        expect(
          runner.recordedPrompts.last,
          contains('Remember secret codeword ORION-42'),
        );
        expect(
          runner.recordedPrompts.last,
          contains('Codex intermediate check'),
        );

        await manager.closeAll();
        manager.dispose();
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
