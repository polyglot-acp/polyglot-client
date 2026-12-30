import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/hub_relay_service.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/shell_assistant_service.dart';
import 'package:polyglot/services/skills_registry.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';

import '../helpers/fake_acpd_engine_bridge.dart';
import '../helpers/test_fakes.dart';
import '../helpers/test_hub_server.dart';

final class _LifecycleNodeHarness {
  _LifecycleNodeHarness._({
    required this.tmpDir,
    required this.database,
    required this.settingsService,
    required this.workspaceService,
    required this.processRunner,
    required this.fakeEngine,
    required this.agentRegistry,
    required this.eventBus,
    required this.logBuffer,
    required this.sessionManager,
    required this.localApiService,
    required this.shellAssistant,
    required this.skillsRegistry,
    required this.relayService,
  });

  static Future<_LifecycleNodeHarness> create({
    required String label,
    PolyglotDatabase? database,
    bool Function()? shouldHoldTurn,
    Duration initialReconnectDelay = const Duration(milliseconds: 50),
    Duration maxReconnectDelay = const Duration(milliseconds: 150),
  }) async {
    final tmpDir = Directory.systemTemp.createTempSync(
      'polyglot_lifecycle_$label',
    );
    final settingsService = SettingsService(
      store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
    );
    await settingsService.setCrossSessionSendPolicy(
      CrossSessionSendPolicy.allowAll,
    );
    final db = database ?? PolyglotDatabase.inMemory();
    final workspaceService = WorkspaceService(settingsService: settingsService);
    const runner = NoopProcessRunner();
    var entrySeq = 0;

    final fakeEngine = FakeAcpdEngineBridge(
      autoEchoPrompt: false,
      validateWireParity: true,
      onPrompt: (eng, sess, payload, corrId) async {
        final text = (payload['prompt'] as String?) ?? '';
        final userEntry = <String, Object?>{
          'id': '${sess.id}-u-${++entrySeq}',
          'type': 'user_prompt',
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'text': text,
          if (payload['senderDeviceName'] is String)
            'senderDeviceName': payload['senderDeviceName'],
        };
        sess.entries.add(userEntry);
        sess.status = 'running';
        sess.activityState = 'thinking';
        eng.emitAck(corrId, <String, Object?>{
          'detail': 'accepted',
          'sessionId': sess.id,
          if (payload['clientMessageId'] != null)
            'clientMessageId': payload['clientMessageId'],
        });
        eng.emitDelta(sess.id, <Map<String, Object?>>[
          <String, Object?>{'op': 'entry_append', 'entry': userEntry},
          const <String, Object?>{
            'op': 'status_update',
            'status': 'running',
            'activityState': 'thinking',
          },
        ]);
        if (shouldHoldTurn?.call() ?? false) {
          return;
        }
        Timer.run(() {
          if (sess.status == 'running') {
            eng.completeTurn(sess, assistantText: 'Echo: $text');
          }
        });
      },
    );

    final logBuffer = LogBuffer();
    final registry = AgentRegistry(
      processRunner: runner,
      settingsService: settingsService,
      database: db,
      logBuffer: logBuffer,
    )..attachAcpdEngineBridge(fakeEngine.bridge);
    final eventBus = AgentStateEventBus();
    late final SessionManager sessionManager;
    final localApiService = PolyglotLocalApiService(
      workspaceService: workspaceService,
      settingsService: settingsService,
      agentRegistry: registry,
      getSessionManager: () => sessionManager,
    );
    sessionManager = SessionManager(
      processRunner: runner,
      eventBus: eventBus,
      logBuffer: logBuffer,
      database: db,
      agentRegistry: registry,
      acpdEngineBridge: fakeEngine.bridge,
    );
    final shellAssistant = ShellAssistantService(enableZshBridge: false);
    final skillsRegistry = SkillsRegistry(homeDirectoryOverride: tmpDir.path);
    final relayService = HubRelayService(
      settingsService: settingsService,
      workspaceService: workspaceService,
      agentRegistry: registry,
      getSessionManager: () => sessionManager,
      localApiService: localApiService,
      shellAssistant: shellAssistant,
      skillsRegistry: skillsRegistry,
      logBuffer: logBuffer,
      acpdEngineBridge: fakeEngine.bridge,
      initialReconnectDelay: initialReconnectDelay,
      maxReconnectDelay: maxReconnectDelay,
    )..attachSessionManager();

    return _LifecycleNodeHarness._(
      tmpDir: tmpDir,
      database: db,
      settingsService: settingsService,
      workspaceService: workspaceService,
      processRunner: runner,
      fakeEngine: fakeEngine,
      agentRegistry: registry,
      eventBus: eventBus,
      logBuffer: logBuffer,
      sessionManager: sessionManager,
      localApiService: localApiService,
      shellAssistant: shellAssistant,
      skillsRegistry: skillsRegistry,
      relayService: relayService,
    );
  }

  final Directory tmpDir;
  final PolyglotDatabase database;
  final SettingsService settingsService;
  final WorkspaceService workspaceService;
  final NoopProcessRunner processRunner;
  final FakeAcpdEngineBridge fakeEngine;
  final AgentRegistry agentRegistry;
  final AgentStateEventBus eventBus;
  final LogBuffer logBuffer;
  final SessionManager sessionManager;
  final PolyglotLocalApiService localApiService;
  final ShellAssistantService shellAssistant;
  final SkillsRegistry skillsRegistry;
  final HubRelayService relayService;

  Future<void> dispose({bool closeDatabase = true}) async {
    await relayService.disconnect();
    relayService.dispose();
    shellAssistant.dispose();
    skillsRegistry.dispose();
    await sessionManager.closeAll();
    sessionManager.dispose();
    fakeEngine.dispose();
    localApiService.dispose();
    await eventBus.dispose();
    agentRegistry.dispose();
    workspaceService.dispose();
    logBuffer.dispose();
    settingsService.dispose();
    if (closeDatabase) {
      database.close();
    }
    if (tmpDir.existsSync()) {
      tmpDir.deleteSync(recursive: true);
    }
  }
}

void main() {
  test(
    'canonical lifecycle backbone: send -> enqueue -> cancel/pause -> local & remote compaction -> WS reconnect replay -> cold SQLite hydrate',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final hub = await TestHubServer.start();
      final sharedHostDb = PolyglotDatabase.inMemory();
      var holdNextTurn = true;
      final host = await _LifecycleNodeHarness.create(
        label: 'host_',
        database: sharedHostDb,
        shouldHoldTurn: () => holdNextTurn,
      );
      final client = await _LifecycleNodeHarness.create(label: 'client_');
      var hostDisposed = false;

      addTearDown(() async {
        await client.dispose();
        if (!hostDisposed) {
          await host.dispose(closeDatabase: false);
        }
        sharedHostDb.close();
        await hub.close();
      });

      final hostSession = host.sessionManager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: host.tmpDir.path,
        initialTitle: 'Lifecycle Backbone Session',
        select: true,
      );
      final sessionId = hostSession.state.id;
      await hostSession.ensureRustEngineHydrated();

      await host.relayService.pairWithCode(
        serverUrl: hub.baseUrl,
        pairingCode: 'TEST-PAIR-1234',
        deviceName: 'Host Mac Studio',
      );
      await client.relayService.pairWithCode(
        serverUrl: hub.baseUrl,
        pairingCode: 'TEST-PAIR-1234',
        deviceName: 'Client Windows Desktop',
      );
      await waitUntilCondition(
        () =>
            client.relayService.remoteNodes.isNotEmpty &&
            host.relayService.isRegisteredAsNode,
        reason: 'client discovered host node',
      );
      final hostNodeId = client.relayService.remoteNodes.first.nodeId;
      final mirrorCtrl = client.relayService.mirrorControllerFor(
        hostNodeId,
        sessionId,
      );
      client.relayService.subscribeRemoteSession(
        hostNodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
      );
      await waitUntilCondition(
        () => mirrorCtrl.state.title == 'Lifecycle Backbone Session',
        reason: 'mirror hydrated initial snapshot',
      );

      // Stage 1: send -> enqueue -> cancel/pause -> resume across host & mirror.
      final turn1 = hostSession.sendPrompt('Audit gateway contract');
      await waitUntilCondition(
        () =>
            hostSession.state.status == SessionStatus.running &&
            mirrorCtrl.state.status == SessionStatus.running,
        reason: 'active turn synced to host and mirror',
      );

      hostSession.enqueuePrompt('Follow-up migration check');
      await waitUntilCondition(
        () =>
            hostSession.state.queuedPrompts.length == 1 &&
            mirrorCtrl.state.queuedPrompts.length == 1,
        reason: 'queued prompt synced to both tracks',
      );

      hostSession.cancelTurn();
      await turn1.timeout(const Duration(seconds: 5));
      await waitUntilCondition(
        () =>
            hostSession.state.status == SessionStatus.idle &&
            hostSession.state.isQueuePaused &&
            hostSession.state.queuePauseReason ==
                PromptQueuePauseReason.cancelled &&
            mirrorCtrl.state.status == SessionStatus.idle &&
            mirrorCtrl.state.isQueuePaused &&
            mirrorCtrl.state.queuePauseReason ==
                PromptQueuePauseReason.cancelled,
        reason: 'cancelTurn paused queue symmetrically on host and mirror',
      );

      holdNextTurn = false;
      await hostSession.resumeQueue();
      await waitUntilCondition(
        () =>
            hostSession.state.queuedPrompts.isEmpty &&
            mirrorCtrl.state.queuedPrompts.isEmpty &&
            hostSession.state.entries.whereType<AssistantMessageEntry>().any(
              (e) => e.text == 'Echo: Follow-up migration check',
            ) &&
            mirrorCtrl.state.entries.whereType<AssistantMessageEntry>().any(
              (e) => e.text == 'Echo: Follow-up migration check',
            ),
        reason: 'resumed queue drained and synced reply to both tracks',
      );

      // Stage 2: dual-track compactSession symmetry (local host + remote mirror).
      await hostSession.compactSession(
        instructions: 'Preserve local invariants',
      );
      await waitUntilCondition(
        () =>
            hostSession.state.entries.whereType<CompactionEntry>().length ==
                1 &&
            mirrorCtrl.state.entries.whereType<CompactionEntry>().length == 1,
        reason: 'local compaction entry synced to host and mirror',
      );
      final localCompaction = hostSession.state.entries
          .whereType<CompactionEntry>()
          .single;
      expect(localCompaction.status, CompactionStatus.completed);
      expect(localCompaction.trigger, CompactionTrigger.manual);
      expect(localCompaction.tokensBefore, 180000);
      expect(localCompaction.tokensAfter, 24000);
      expect(localCompaction.summary, contains('Preserve local invariants'));
      expect(hostSession.state.usage.contextUsed, 24000);
      expect(mirrorCtrl.state.usage.contextUsed, 24000);

      await mirrorCtrl.compactSession(
        instructions: 'Preserve remote invariants',
      );
      await waitUntilCondition(
        () =>
            hub.sessionCompactPayloads.length == 1 &&
            hostSession.state.entries.whereType<CompactionEntry>().length ==
                2 &&
            mirrorCtrl.state.entries.whereType<CompactionEntry>().length == 2,
        reason: 'remote session.compact routed to host and mirrored back',
      );
      expect(
        hub.sessionCompactPayloads.single['instructions'],
        'Preserve remote invariants',
      );
      expect(
        hostSession.state.entries.whereType<CompactionEntry>().last.summary,
        contains('Preserve remote invariants'),
      );
      expect(
        mirrorCtrl.state.entries.whereType<CompactionEntry>().last.summary,
        contains('Preserve remote invariants'),
      );

      // Stage 3: WS drop before prompt ack -> auto-reconnect idempotent replay.
      final connectsBeforeDrop = hub.wsConnectCount;
      hub.dropNextPromptFromDeviceId = client.relayService.localNodeId;
      await mirrorCtrl.sendPrompt('Survive transient WS drop');

      await waitUntilCondition(
        () =>
            hub.wsConnectCount > connectsBeforeDrop &&
            hostSession.state.entries.whereType<AssistantMessageEntry>().any(
              (e) => e.text == 'Echo: Survive transient WS drop',
            ) &&
            mirrorCtrl.state.entries.whereType<AssistantMessageEntry>().any(
              (e) => e.text == 'Echo: Survive transient WS drop',
            ),
        reason: 'unacked prompt replayed after reconnect and completed cleanly',
      );

      final replayAttempts = hub.promptSendPayloads
          .where((p) => p['prompt'] == 'Survive transient WS drop')
          .toList(growable: false);
      expect(replayAttempts, hasLength(2));
      expect(
        replayAttempts[0]['clientMessageId'],
        isNotNull,
        reason: 'client prompt carries idempotency key',
      );
      expect(
        replayAttempts[1]['clientMessageId'],
        equals(replayAttempts[0]['clientMessageId']),
        reason: 'reconnect replay reuses exact clientMessageId',
      );
      final hostMatchingPrompts = hostSession.state.entries
          .whereType<UserPromptEntry>()
          .where((e) => e.text == 'Survive transient WS drop')
          .length;
      expect(
        hostMatchingPrompts,
        1,
        reason: 'idempotent replay executed exactly once on host',
      );

      // Stage 4: cold SQLite hydrate after disposing host manager + engine.
      await waitUntilCondition(
        () => sharedHostDb
            .loadSessionEntries(sessionId)
            .whereType<AssistantMessageEntry>()
            .any((e) => e.text == 'Echo: Survive transient WS drop'),
        reason: 'SQLite persisted final assistant reply before cold restart',
      );

      await host.dispose(closeDatabase: false);
      hostDisposed = true;

      final restoredEngine = FakeAcpdEngineBridge(validateWireParity: true);
      final restoredLog = LogBuffer();
      final restoredSettings = SettingsService(
        store: JsonStore(
          filePath: p.join(client.tmpDir.path, 'restored_settings.json'),
        ),
      );
      const restoredRunner = NoopProcessRunner();
      final restoredRegistry = AgentRegistry(
        processRunner: restoredRunner,
        settingsService: restoredSettings,
        database: sharedHostDb,
        logBuffer: restoredLog,
      )..attachAcpdEngineBridge(restoredEngine.bridge);
      final restoredBus = AgentStateEventBus();
      final restoredManager = SessionManager(
        processRunner: restoredRunner,
        eventBus: restoredBus,
        logBuffer: restoredLog,
        database: sharedHostDb,
        agentRegistry: restoredRegistry,
        acpdEngineBridge: restoredEngine.bridge,
      );
      addTearDown(() async {
        await restoredManager.closeAll();
        restoredManager.dispose();
        restoredEngine.dispose();
        await restoredBus.dispose();
        restoredRegistry.dispose();
        restoredLog.dispose();
        restoredSettings.dispose();
      });

      restoredManager.restoreFromDatabase(lazyLoadEntries: true);
      final restoredSession = restoredManager.sessionById(sessionId);
      expect(restoredSession, isNotNull);
      expect(restoredSession!.state.entriesLoaded, isFalse);

      restoredSession.ensureEntriesLoaded();
      await restoredSession.ensureRustEngineHydrated();

      expect(restoredSession.state.entriesLoaded, isTrue);
      expect(restoredEngine.hydratedSessionIds, contains(sessionId));
      expect(
        restoredSession.state.entries.whereType<CompactionEntry>(),
        hasLength(2),
      );
      expect(
        restoredSession.state.entries.whereType<AssistantMessageEntry>().any(
          (e) => e.text == 'Echo: Follow-up migration check',
        ),
        isTrue,
      );
      expect(
        restoredSession.state.entries.whereType<AssistantMessageEntry>().any(
          (e) => e.text == 'Echo: Survive transient WS drop',
        ),
        isTrue,
      );
      expect(
        restoredEngine.sentEnvelopes.any(
          (e) => e['type'] == HubMessageType.sessionSubscribe ||
              e['type'] == 'session.hydrate',
        ),
        isTrue,
      );
    }, PassthroughHttpOverrides()),
  );
}
