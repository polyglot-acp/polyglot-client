import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart' show Listenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/acpd_ffi_service.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/acpd_engine_bridge.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';

import 'helpers/test_fakes.dart';

/// Waits for [predicate] by subscribing to [listenable] notifications without
/// polling or fixed delays, failing with a descriptive [TimeoutException] if
/// the outer [timeout] expires.
Future<void> _waitForListenable(
  Listenable listenable,
  bool Function() predicate, {
  required String description,
  Duration timeout = const Duration(seconds: 15),
}) async {
  if (predicate()) return;
  final completer = Completer<void>();
  void onNotify() {
    if (!completer.isCompleted && predicate()) {
      completer.complete();
    }
  }

  listenable.addListener(onNotify);
  try {
    if (predicate()) return;
    await completer.future.timeout(
      timeout,
      onTimeout: () => throw TimeoutException(
        'Timed out after ${timeout.inSeconds}s waiting for $description',
        timeout,
      ),
    );
  } finally {
    listenable.removeListener(onNotify);
  }
}

void main() {
  final nativeBindings = AcpdFfiBindings.tryOpen();

  group('Rust acpd-ffi Surface 2 (acpd_engine_*) full Flutter cutover E2E', () {
    test(
      'SessionManager runs live turn, permission round-trip, SQLite persistence, '
      'stateless cold hydrate + Tier-1 resume + bypass auto-allow, local shell ledger, '
      'provider switch, and zero-diff RelayHostHandler forwarding',
      () async {
        if (nativeBindings == null) {
          markTestSkipped('acpd_ffi shared library not found on this machine');
          return;
        }

        final tempDir = await Directory.systemTemp.createTemp(
          'flutter_surface2_e2e_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final mockScript = File(
          '${tempDir.path}${Platform.pathSeparator}mock_surface2_acp.dart',
        );
        await mockScript.writeAsString(_mockSurface2AgentDart);

        const runner = IoProcessRunner();
        final dartExec = await runner.findExecutable('dart');
        expect(dartExec, isNotNull, reason: 'dart executable should be on PATH');

        final profileA = AgentProfile(
          id: 'mock-surface2-a',
          name: 'Mock Surface2 A',
          command: dartExec!,
          args: <String>[mockScript.path, '--label=AgentA'],
          providerKind: AgentProviderKind.custom,
          isBuiltIn: false,
        );
        final profileB = AgentProfile(
          id: 'mock-surface2-b',
          name: 'Mock Surface2 B',
          command: dartExec,
          args: <String>[mockScript.path, '--label=AgentB'],
          providerKind: AgentProviderKind.custom,
          isBuiltIn: false,
        );

        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);
        db.saveCustomAgentProfile(profileA);
        db.saveCustomAgentProfile(profileB);

        final settings = SettingsService(
          store: JsonStore(
            filePath: '${tempDir.path}${Platform.pathSeparator}settings.json',
          ),
        );
        addTearDown(settings.dispose);

        final logBuffer = LogBuffer();
        addTearDown(logBuffer.dispose);

        // ------------------------------------------------------------------
        // Phase 1: Fresh session on embedded Rust Surface 2 + manual approval
        // ------------------------------------------------------------------
        final ffi1 = AcpdFfiService.initialize(
          dataDir: tempDir.path,
          nodeId: 'desktop-s2-1',
          nodeName: 'Surface2 Desktop',
          logBuffer: logBuffer,
          registerAsShared: false,
        );
        final bridge1 = AcpdEngineBridge(ffiService: ffi1);
        final eventBus1 = AgentStateEventBus();
        final mgr1 = SessionManager(
          processRunner: runner,
          eventBus: eventBus1,
          logBuffer: logBuffer,
          database: db,
          acpdEngineBridge: bridge1,
        );

        var phase1Disposed = false;
        Future<void> disposePhase1() async {
          if (phase1Disposed) return;
          phase1Disposed = true;
          await mgr1.closeAll();
          mgr1.dispose();
          bridge1.dispose();
          ffi1.dispose();
          await eventBus1.dispose();
        }
        addTearDown(disposePhase1);

        final permRequested = Completer<PermissionRequest>();
        final session1 = mgr1.createSession(
          profile: profileA,
          workspacePath: tempDir.path,
          initialTitle: 'Surface 2 E2E Thread',
          onPermissionRequested: (req) {
            if (!permRequested.isCompleted) permRequested.complete(req);
          },
        );
        expect(session1.isRustEngineBacked, isTrue);

        final turn1Future = session1.sendPrompt('First Rust Surface2 turn');

        final permReq = await permRequested.future.timeout(
          const Duration(seconds: 15),
        );
        expect(permReq.options, isNotEmpty);
        expect(session1.state.pendingPermission, isNotNull);

        session1.respondToPermission(const PermissionSelected('allow_once'));
        await turn1Future.timeout(const Duration(seconds: 15));

        expect(session1.state.status, SessionStatus.idle);
        expect(session1.state.pendingPermission, isNull);
        expect(session1.state.acpSessionId, 's2-acp-1');
        expect(session1.state.providerSessions[profileA.id]?.acpSessionId, 's2-acp-1');
        expect(session1.lastRustSeq, greaterThan(0));

        final assistantEntries1 = session1.state.entries
            .whereType<AssistantMessageEntry>()
            .toList();
        expect(assistantEntries1, isNotEmpty);
        expect(
          assistantEntries1.last.text,
          contains('[AgentA|new|opt=allow_once] First Rust Surface2 turn'),
        );

        // Verify local !shell entry syncs into Rust ledger via session.entry.append.
        final shellEntry = await session1.runLocalShellCommand(
          'echo surface2_shell_ok',
          sharedWithAgent: true,
        );
        expect(shellEntry, isNotNull);
        expect(shellEntry!.stdout, contains('surface2_shell_ok'));

        var snapEntries = const <Object?>[];
        await waitUntilCondition(() {
          return snapEntries.any(
            (e) =>
                e is Map &&
                e['type'] == 'local_shell' &&
                (e['stdout'] as String? ?? '').contains('surface2_shell_ok'),
          );
        }, triggers: <Stream<Object?>>[
          Stream<void>.periodic(const Duration(milliseconds: 10)).asyncMap<void>((_) async {
            final snap = await bridge1.subscribeSession(session1.state.id);
            snapEntries = (snap['entries'] as List?) ?? const <Object?>[];
          }),
        ]);
        expect(
          snapEntries.any(
            (e) =>
                e is Map &&
                e['type'] == 'local_shell' &&
                (e['stdout'] as String? ?? '').contains('surface2_shell_ok'),
          ),
          isTrue,
          reason: 'Rust ledger must hold host-executed LocalShellEntry',
        );

        // Persist cleanly and destroy Rust engine #1 completely (proving zero disk DB in Rust).
        final sessionId = session1.state.id;
        await disposePhase1();

        // ------------------------------------------------------------------
        // Phase 2: Fresh stateless Rust engine #2 hydrates from polyglot.db,
        // runs Tier-1 session/resume, auto-allows permission via bypass mode,
        // switches provider, and forwards zero-diff deltas via RelayHostHandler
        // ------------------------------------------------------------------
        final ffi2 = AcpdFfiService.initialize(
          dataDir: tempDir.path,
          nodeId: 'desktop-s2-2',
          nodeName: 'Surface2 Desktop Restarted',
          logBuffer: logBuffer,
          registerAsShared: false,
        );
        addTearDown(ffi2.dispose);
        final registry2 = AgentRegistry(
          processRunner: runner,
          settingsService: settings,
          database: db,
          logBuffer: logBuffer,
        );
        addTearDown(registry2.dispose);
        final bridge2 = AcpdEngineBridge(
          ffiService: ffi2,
          agentRegistry: registry2,
        );
        addTearDown(bridge2.dispose);
        final eventBus2 = AgentStateEventBus();
        addTearDown(eventBus2.dispose);

        final mgr2 = SessionManager(
          processRunner: runner,
          eventBus: eventBus2,
          logBuffer: logBuffer,
          database: db,
          agentRegistry: registry2,
          acpdEngineBridge: bridge2,
        );
        addTearDown(() async {
          await mgr2.closeAll();
          mgr2.dispose();
        });

        var permissionUiPromptedAfterRestart = false;
        mgr2.restoreFromDatabase(
          onPermissionRequested: (_) => permissionUiPromptedAfterRestart = true,
        );
        final restored = mgr2.sessionById(sessionId);
        expect(restored, isNotNull);
        expect(restored!.isRustEngineBacked, isTrue);
        expect(restored.state.isColdRestored, isTrue);
        expect(restored.state.providerSessions[profileA.id]?.acpSessionId, 's2-acp-1');

        // Re-register profileA with real executable/args into restored controller
        // via providers.upsert before sending Turn 2.
        await bridge2.ensureProviderProfile(profileA);
        await restored.selectMode(SessionSnapshot.bypassPermissionsModeId);
        expect(restored.state.bypassPermissions, isTrue);

        await restored
            .sendPrompt('Second turn after stateless restart')
            .timeout(const Duration(seconds: 15));

        expect(
          permissionUiPromptedAfterRestart,
          isFalse,
          reason: 'Rust bypassPermissions must auto-allow with zero UI round-trip',
        );
        expect(restored.state.status, SessionStatus.idle);
        final assistantEntries2 = restored.state.entries
            .whereType<AssistantMessageEntry>()
            .toList();
        expect(
          assistantEntries2.last.text,
          contains('[AgentA|resumed:s2-acp-1|opt=allow_always]'),
          reason: 'Rust must perform Tier-1 native session/resume from hydrated affinity',
        );

        // Provider switch mid-thread inside Rust.
        await restored.switchProvider(targetProfile: profileB);
        await _waitForListenable(
          restored,
          () =>
              restored.state.agentProfileId == profileB.id &&
              restored.state.entries.whereType<ProviderHandoffEntry>().isNotEmpty,
          description: 'provider switch to ${profileB.id} with ProviderHandoffEntry',
        );
        expect(restored.state.agentProfileId, profileB.id);
        expect(
          restored.state.entries.whereType<ProviderHandoffEntry>(),
          isNotEmpty,
        );

        // Turn 3 on Agent B + zero-diff RelayHostHandler forwarding!
        final workspaceService = WorkspaceService(settingsService: settings);
        addTearDown(workspaceService.dispose);
        final relayedOut = <HubEnvelope>[];
        final forwardedSnapshot = Completer<void>();
        final hostHandler = RelayHostHandler(
          settingsService: settings,
          workspaceService: workspaceService,
          agentRegistry: registry2,
          getSessionManager: () => mgr2,
          acpdEngineBridge: bridge2,
          appVersion: '0.1.0-test',
          isConnected: () => true,
          isRegisteredAsNode: () => true,
          getLocalNodeId: () => 'paired-node-99',
          getLocalDeviceName: () => 'Test Host',
          sendEnvelope: (envelope) {
            relayedOut.add(envelope);
            if (envelope.type == HubMessageType.sessionSnapshot &&
                !forwardedSnapshot.isCompleted) {
              forwardedSnapshot.complete();
            }
          },
        );
        addTearDown(hostHandler.dispose);

        await hostHandler.handleSessionSubscribe(
          HubEnvelope(
            type: HubMessageType.sessionSubscribe,
            id: 'sub-remote-1',
            payload: <String, Object?>{'sessionId': sessionId},
          ),
        );
        await forwardedSnapshot.future.timeout(
          const Duration(seconds: 15),
          onTimeout: () => throw TimeoutException(
            'Timed out after 15s waiting for RelayHostHandler sessionSnapshot',
          ),
        );
        final forwardedSnaps = relayedOut
            .where((e) => e.type == HubMessageType.sessionSnapshot)
            .toList();
        expect(forwardedSnaps, isNotEmpty);
        expect(forwardedSnaps.first.nodeId, 'paired-node-99');

        await hostHandler.handlePromptSend(
          HubEnvelope(
            type: HubMessageType.promptSend,
            id: 'remote-prompt-1',
            payload: <String, Object?>{
              'sessionId': sessionId,
              'prompt': 'Remote prompt via zero-diff Rust relay',
              'clientMessageId': 'cmid-zero-diff-1',
            },
          ),
        );

        // Wait until Agent B finishes turn and zero-diff deltas flow to both
        // local restored controller and remote relayedOut!
        await _waitForListenable(
          restored,
          () =>
              restored.state.status == SessionStatus.idle &&
              restored.state.entries.whereType<AssistantMessageEntry>().any(
                (e) =>
                    e.text.contains('[AgentB|new|opt=allow_always]') &&
                    e.text.contains('Remote prompt via zero-diff Rust relay'),
              ),
          description: 'AgentB remote turn completion and idle status',
        );

        final agentBAnswers = restored.state.entries
            .whereType<AssistantMessageEntry>()
            .where((e) => e.text.contains('[AgentB|'))
            .toList();
        expect(agentBAnswers, isNotEmpty);
        expect(
          relayedOut.any(
            (e) =>
                e.type == HubMessageType.sessionDelta &&
                e.nodeId == 'paired-node-99',
          ),
          isTrue,
          reason: 'RelayHostHandler must forward raw Rust session.delta with rewritten nodeId',
        );
        expect(
          relayedOut.any(
            (e) =>
                e.type == HubMessageType.ack &&
                e.correlationId == 'remote-prompt-1',
          ),
          isTrue,
          reason: 'RelayHostHandler must forward correlated Rust prompt ack',
        );
      },
      timeout: const Timeout(Duration(seconds: 45)),
    );

    test(
      'Rust Surface 2 strict-FIFO prompt queue controls (enqueue while blocked, update, pause, resume, auto-drain)',
      () async {
        if (nativeBindings == null) {
          markTestSkipped('acpd_ffi shared library not found on this machine');
          return;
        }

        final tempDir = await Directory.systemTemp.createTemp(
          'flutter_surface2_queue_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final mockScript = File(
          '${tempDir.path}${Platform.pathSeparator}mock_surface2_acp.dart',
        );
        await mockScript.writeAsString(_mockSurface2AgentDart);

        const runner = IoProcessRunner();
        final dartExec = await runner.findExecutable('dart');
        expect(dartExec, isNotNull);

        final profile = AgentProfile(
          id: 'mock-queue-agent',
          name: 'Mock Queue Agent',
          command: dartExec!,
          args: <String>[mockScript.path, '--label=QueueBot'],
          providerKind: AgentProviderKind.custom,
          isBuiltIn: false,
        );

        final ffi = AcpdFfiService.initialize(
          dataDir: tempDir.path,
          nodeId: 'desktop-queue-1',
          nodeName: 'Queue Desktop',
          registerAsShared: false,
        );
        final bridge = AcpdEngineBridge(ffiService: ffi);
        final eventBus = AgentStateEventBus();
        final mgr = SessionManager(
          processRunner: runner,
          eventBus: eventBus,
          acpdEngineBridge: bridge,
        );
        addTearDown(() async {
          await mgr.closeAll();
          mgr.dispose();
          bridge.dispose();
          ffi.dispose();
          await eventBus.dispose();
        });

        final permCount = <PermissionRequest>[];
        final firstPerm = Completer<void>();
        final session = mgr.createSession(
          profile: profile,
          workspacePath: tempDir.path,
          onPermissionRequested: (req) {
            permCount.add(req);
            if (!firstPerm.isCompleted) firstPerm.complete();
          },
        );

        // Start Turn 1; it pauses waiting on manual permission approval.
        final turn1 = session.sendPrompt('Turn 1');
        await firstPerm.future.timeout(const Duration(seconds: 15));

        // Enqueue 2 prompts sequentially while Turn 1 is waiting on approval so
        // async FFI envelope dispatch cannot reorder alpha and beta before
        // Rust appends them to the FIFO queue.
        session.enqueuePrompt('Queued alpha');
        await _waitForListenable(
          session,
          () =>
              session.state.queuedPrompts.length == 1 &&
              session.state.queuedPrompts.first.text == 'Queued alpha',
          description: 'QueueReplace containing Queued alpha',
        );
        session.enqueuePrompt('Queued beta');
        await _waitForListenable(
          session,
          () =>
              session.state.queuedPrompts.length == 2 &&
              session.state.queuedPrompts.first.text == 'Queued alpha' &&
              session.state.queuedPrompts.last.text == 'Queued beta',
          description: 'QueueReplace containing Queued alpha followed by Queued beta',
        );
        expect(session.state.queuedPrompts.length, 2);
        final firstQueuedId = session.state.queuedPrompts.first.id;

        // Update first item text and pause queue (strict FIFO order preserved).
        session.updateQueuedPrompt(firstQueuedId, text: 'Queued alpha edited');
        session.pauseQueue();
        await _waitForListenable(
          session,
          () =>
              session.state.isQueuePaused &&
              session.state.queuedPrompts.length == 2 &&
              session.state.queuedPrompts.first.text == 'Queued alpha edited' &&
              session.state.queuedPrompts.last.text == 'Queued beta',
          description: 'queue pause and edit of first queued prompt',
        );

        expect(session.state.isQueuePaused, isTrue);
        expect(session.state.queuedPrompts.first.text, 'Queued alpha edited');
        expect(session.state.queuedPrompts.last.text, 'Queued beta');

        // Switch to bypass-permissions (which auto-approves Turn 1 + all future turns).
        await session.selectMode(SessionSnapshot.bypassPermissionsModeId);
        await turn1.timeout(const Duration(seconds: 15));

        // Because queue is paused, neither queued prompt drained yet!
        await _waitForListenable(
          session,
          () => session.state.status == SessionStatus.idle,
          description: 'session to reach idle after Turn 1 while queue is paused',
        );
        expect(session.state.queuedPrompts.length, 2);

        // Resume queue -> Rust drains 'Queued alpha edited' then 'Queued beta' in strict FIFO order!
        await session.resumeQueue();
        await _waitForListenable(
          session,
          () =>
              session.state.queuedPrompts.isEmpty &&
              session.state.status == SessionStatus.idle &&
              session.state.entries
                  .whereType<AssistantMessageEntry>()
                  .any((e) => e.text.contains('Queued beta')),
          description: 'paused queue to drain Queued alpha edited and Queued beta',
        );

        expect(session.state.queuedPrompts, isEmpty);
        final replies = session.state.entries
            .whereType<AssistantMessageEntry>()
            .map((e) => e.text)
            .toList();
        final alphaIdx = replies.indexWhere(
          (t) => t.contains('Queued alpha edited'),
        );
        final betaIdx = replies.indexWhere((t) => t.contains('Queued beta'));
        expect(alphaIdx, greaterThanOrEqualTo(0));
        expect(betaIdx, greaterThan(alphaIdx));
      },
      timeout: const Timeout(Duration(seconds: 45)),
    );
  });
}

const String _mockSurface2AgentDart = r'''
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  var label = 'Agent';
  for (final a in args) {
    if (a.startsWith('--label=')) {
      label = a.substring('--label='.length);
    }
  }

  void send(Map<String, Object?> obj) => stdout.writeln(jsonEncode(obj));

  var nextServerReqId = 9000;
  final pendingReplies = <int, Completer<Map<String, Object?>>>{};
  var sessionOrigin = 'new';
  var activeSessionId = 's2-acp-1';

  Future<Map<String, Object?>> sendRequest(
    String method,
    Map<String, Object?> params,
  ) {
    final reqId = nextServerReqId++;
    final c = Completer<Map<String, Object?>>();
    pendingReplies[reqId] = c;
    send({'jsonrpc': '2.0', 'id': reqId, 'method': method, 'params': params});
    return c.future;
  }

  final lines = stdin.transform(utf8.decoder).transform(const LineSplitter());
  await for (final line in lines) {
    if (line.trim().isEmpty) continue;
    final msg = jsonDecode(line) as Map<String, Object?>;
    final method = msg['method'] as String?;
    final id = msg['id'];

    if (method == null && id is int) {
      final c = pendingReplies.remove(id);
      if (c != null && !c.isCompleted) {
        c.complete(msg);
      }
      continue;
    }

    switch (method) {
      case 'initialize':
        send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'protocolVersion': 1,
            'agentCapabilities': {
              'loadSession': true,
              'sessionCapabilities': {
                'resume': <String, Object?>{},
                'load': <String, Object?>{},
              },
            },
            'agentInfo': {'name': label, 'version': '1.0.0'},
          },
        });
      case 'session/new':
        sessionOrigin = 'new';
        activeSessionId = 's2-acp-1';
        send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'sessionId': activeSessionId},
        });
      case 'session/resume':
        final params = (msg['params'] as Map?)?.cast<String, Object?>() ?? const {};
        final sid = (params['sessionId'] as String?) ?? 's2-acp-1';
        activeSessionId = sid;
        sessionOrigin = 'resumed:$sid';
        send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'sessionId': activeSessionId},
        });
      case 'session/prompt':
        final params = (msg['params'] as Map?)?.cast<String, Object?>() ?? const {};
        final sid = (params['sessionId'] as String?) ?? activeSessionId;
        final promptBlocks = (params['prompt'] as List?) ?? const [];
        final textParts = <String>[];
        for (final b in promptBlocks) {
          if (b is Map && b['type'] == 'text' && b['text'] is String) {
            textParts.add(b['text'] as String);
          }
        }
        final userText = textParts.join('\n').trim();

        // Run prompt asynchronously so stdin reader stays unblocked for the
        // permission reply!
        unawaited(() async {
          final permResp = await sendRequest('session/request_permission', {
            'sessionId': sid,
            'toolCall': {
              'toolCallId': 'tc_perm_1',
              'title': 'Run verification command',
              'kind': 'execute',
            },
            'options': [
              {
                'optionId': 'allow_once',
                'name': 'Allow once',
                'kind': 'allow_once',
              },
              {
                'optionId': 'allow_always',
                'name': 'Always allow',
                'kind': 'allow_always',
              },
            ],
          });
          final resultObj = (permResp['result'] as Map?)?.cast<String, Object?>();
          final outcomeObj = (resultObj?['outcome'] as Map?)?.cast<String, Object?>();
          final chosenOpt = (outcomeObj?['optionId'] as String?) ?? 'cancelled';

          send({
            'jsonrpc': '2.0',
            'method': 'session/update',
            'params': {
              'sessionId': sid,
              'update': {
                'sessionUpdate': 'agent_message_chunk',
                'content': {
                  'type': 'text',
                  'text': '[$label|$sessionOrigin|opt=$chosenOpt] $userText',
                },
              },
            },
          });
          await Future<void>.delayed(const Duration(milliseconds: 25));
          send({
            'jsonrpc': '2.0',
            'id': id,
            'result': {'stopReason': 'end_turn'},
          });
        }());
      case 'session/cancel':
        break;
      default:
        if (id != null) {
          send({
            'jsonrpc': '2.0',
            'id': id,
            'error': {'code': -32601, 'message': 'Method not found: $method'},
          });
        }
    }
  }
}
''';
