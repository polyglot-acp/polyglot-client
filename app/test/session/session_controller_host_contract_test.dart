import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/acpd_engine_bridge.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';

import '../helpers/fake_acpd_engine_bridge.dart';
import '../helpers/test_fakes.dart';

final class _DeterministicManagedProcess implements ManagedProcess {
  _DeterministicManagedProcess({
    required this.pid,
    required String stdoutText,
  }) : _stdout = Stream<List<int>>.fromIterable(
         stdoutText.isEmpty
             ? const <List<int>>[]
             : <List<int>>[utf8.encode(stdoutText)],
       ),
       _stderr = const Stream<List<int>>.empty(),
       _stdinController = StreamController<List<int>>(),
       _exitCode = Future<int>.value(0);

  @override
  final int pid;

  final Stream<List<int>> _stdout;
  final Stream<List<int>> _stderr;
  final StreamController<List<int>> _stdinController;
  final Future<int> _exitCode;

  @override
  Stream<List<int>> get stdout => _stdout;

  @override
  Stream<List<int>> get stderr => _stderr;

  @override
  StreamSink<List<int>> get stdin => _stdinController.sink;

  @override
  Future<int> get exitCode => _exitCode;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}

final class _DeterministicShellRunner extends NoopProcessRunner {
  _DeterministicShellRunner({required this.stdoutText});

  final String stdoutText;
  String? lastWorkingDirectory;
  int startCount = 0;

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    startCount++;
    lastWorkingDirectory = workingDirectory;
    return _DeterministicManagedProcess(
      pid: 4000 + startCount,
      stdoutText: stdoutText,
    );
  }
}

void main() {
  group('SessionController <-> SessionRuntimeHost delegation contracts', () {
    test(
      'buffers shared !cmd shell context via host, injects into next prompt, and restores on prompt RPC failure',
      () async {
        var now = DateTime.utc(2026, 12, 20, 10, 0, 0);
        final tempDir = Directory.systemTemp.createTempSync(
          'polyglot_host_contract_',
        );
        final bus = AgentStateEventBus();
        final db = PolyglotDatabase.inMemory();
        final shellRunner = _DeterministicShellRunner(
          stdoutText: 'shell-token-42\n',
        );
        final fakeEngine = FakeAcpdEngineBridge(autoEchoPrompt: true);
        final ctrl = SessionController(
          id: 'sess-shell-handoff',
          profile: AgentPresets.agy(),
          workspacePath: tempDir.path,
          processRunner: shellRunner,
          eventBus: bus,
          database: db,
          acpdEngine: fakeEngine.bridge,
          clock: () => now,
        );
        addTearDown(() async {
          await ctrl.close();
          ctrl.dispose();
          fakeEngine.dispose();
          await bus.dispose();
          db.close();
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        // 1. Shared local shell command buffers context and persists via host.
        now = now.add(const Duration(seconds: 5));
        final shellEntry = await ctrl.runLocalShellCommand(
          'echo shell-token-42',
          sharedWithAgent: true,
        );
        expect(shellEntry, isNotNull);
        expect(shellEntry!.stdout, contains('shell-token-42'));
        expect(shellEntry.timestamp, now);
        expect(shellRunner.lastWorkingDirectory, tempDir.path);
        expect(ctrl.pendingShellContextCount, 1);
        expect(ctrl.state.entries.whereType<LocalShellEntry>(), hasLength(1));

        // 2. Successful prompt consumes buffered shell context and forwards it.
        now = now.add(const Duration(seconds: 5));
        await ctrl.sendPrompt('Analyze the shell output');
        expect(ctrl.pendingShellContextCount, 0);
        final promptEnv = fakeEngine.sentEnvelopes.lastWhere(
          (e) => e['type'] == HubMessageType.promptSend,
        );
        final payload = (promptEnv['payload'] as Map).cast<String, Object?>();
        final blocks = (payload['blocks'] as List? ?? const <Object?>[])
            .whereType<Map<Object?, Object?>>()
            .map((b) => b['text']?.toString() ?? '')
            .join('\n');
        expect(
          '${payload['prompt'] ?? ''}\n$blocks',
          contains('shell-token-42'),
        );

        // 3. When prompt.send fails before acceptance, host restores pending shell context.
        final failingEvents = StreamController<Map<String, Object?>>.broadcast();
        final failingBridge = AcpdEngineBridge.custom(
          events: failingEvents.stream,
          sendEnvelope: (env) {
            final type = env['type'] as String? ?? '';
            final id = env['id'] as String? ?? '';
            scheduleMicrotask(() {
              if (failingEvents.isClosed) return;
              if (type == HubMessageType.promptSend) {
                failingEvents.add(<String, Object?>{
                  'version': kHubProtocolVersion,
                  'id': generateHubMessageId(),
                  'type': HubMessageType.error,
                  'correlationId': id,
                  'payload': const <String, Object?>{
                    'code': 'internal_error',
                    'message': 'simulated prompt rpc rejection',
                  },
                });
              } else {
                failingEvents.add(<String, Object?>{
                  'version': kHubProtocolVersion,
                  'id': generateHubMessageId(),
                  'type': HubMessageType.ack,
                  'correlationId': id,
                  'payload': const <String, Object?>{'ok': true},
                });
              }
            });
            return true;
          },
        );
        final failingCtrl = SessionController(
          id: 'sess-shell-rollback',
          profile: AgentPresets.agy(),
          workspacePath: '/workspace/acme/demo-app',
          processRunner: shellRunner,
          eventBus: bus,
          acpdEngine: failingBridge,
          clock: () => now,
        );
        addTearDown(() async {
          await failingCtrl.close();
          failingCtrl.dispose();
          failingBridge.dispose();
          await failingEvents.close();
        });

        await failingCtrl.runLocalShellCommand(
          'echo shell-token-42',
          sharedWithAgent: true,
        );
        expect(failingCtrl.pendingShellContextCount, 1);

        await failingCtrl.sendPrompt('Will fail on RPC');
        expect(failingCtrl.pendingShellContextCount, 1);
      },
    );

    test(
      'routes remote mirror operations through RemoteSessionDelegate and resets stale config on provider switch',
      () async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final calls = <String>[];
        final delegate = RemoteSessionDelegate(
          nodeId: 'node-remote-1',
          remoteSessionId: 'remote-sess-1',
          onSendPrompt:
              (
                text, {
                String dispatchMode = 'send',
                List<ComposerAttachment> attachments = const [],
                String? workflowModeName,
                Map<String, String>? configOverrides,
                Map<String, String>? restoreConfigAfterTurn,
                bool forceInterrupt = false,
                HostTurnMeta? turnMeta,
              }) async {
                calls.add('send:$dispatchMode:$text');
              },
          onCancelTurn: () => calls.add('cancel'),
          onRespondToPermission: (outcome) => calls.add(
            switch (outcome) {
              PermissionSelected(:final optionId) => 'perm:$optionId',
              PermissionCancelled() => 'perm:cancelled',
            },
          ),
          onRespondToQuestion: (_) => calls.add('question'),
          onSetConfigOption: ({configId, value, modelId, modeId}) async {
            calls.add(
              'config:${configId ?? ''}:${value ?? ''}:${modelId ?? ''}:${modeId ?? ''}',
            );
            return true;
          },
          onCompactSession: ({instructions}) async {
            calls.add('compact:${instructions ?? ''}');
          },
          onRunShellCommand: (cmd, {required sharedWithAgent}) async {
            calls.add('shell:$sharedWithAgent:$cmd');
          },
          onResetMainline: (anchorEntryId, {includeAnchor = false, reason}) async {
            calls.add('reset:$anchorEntryId:$includeAnchor');
            return null;
          },
          onUndoMainlineReset: () async {
            calls.add('undoReset');
            return true;
          },
          onDisposeBranch: ({required branchId, agentProfileId, required reason}) async {
            calls.add('disposeBranch:$branchId:${reason.name}');
          },
        );

        final t0 = DateTime.utc(2026, 12, 20, 12, 0, 0);
        final ctrl = SessionController.remote(
          snapshot: SessionSnapshot(
            id: 'remote-sess-1',
            agentProfileId: 'agy',
            workspacePath: '/workspace/acme/demo-app',
            entriesLoaded: true,
            pendingPermission: PendingPermission(
              request: const PermissionRequest(
                sessionId: 'remote-sess-1',
                toolCall: <String, Object?>{
                  'toolCallId': 'tc-1',
                  'title': 'Run test',
                },
                options: <PermissionOption>[
                  PermissionOption(
                    optionId: 'allow_once',
                    name: 'Allow Once',
                    kind: 'allow_once',
                  ),
                ],
              ),
              receivedAt: t0,
            ),
            configOptions: const <ConfigOption>[
              ConfigOption(
                id: 'model',
                name: 'Model',
                type: 'select',
                category: 'model',
                currentValue: 'model-a',
                options: <ConfigOptionChoice>[
                  ConfigOptionChoice(value: 'model-a', name: 'Model A'),
                  ConfigOptionChoice(value: 'model-b', name: 'Model B'),
                ],
              ),
              ConfigOption(
                id: 'mode',
                name: 'Mode',
                type: 'select',
                category: 'mode',
                currentValue: 'default',
                options: <ConfigOptionChoice>[
                  ConfigOptionChoice(value: 'default', name: 'Default'),
                  ConfigOptionChoice(value: 'plan', name: 'Plan'),
                ],
              ),
            ],
            createdAt: t0,
            updatedAt: t0,
          ),
          profile: AgentPresets.agy(),
          eventBus: bus,
          remoteDelegate: delegate,
          clock: () => t0,
        );
        addTearDown(() async {
          await ctrl.close();
          ctrl.dispose();
        });

        var notifications = 0;
        ctrl.addListener(() => notifications++);

        expect(ctrl.isRemoteMirror, isTrue);
        expect(ctrl.isRustEngineBacked, isFalse);

        await ctrl.sendPrompt('hello remote');
        ctrl.cancelTurn();
        await ctrl.selectModel('model-b');
        await ctrl.selectMode('plan');
        await ctrl.compactSession(instructions: 'keep summary');
        ctrl.respondToPermission(const PermissionSelected('allow_once'));
        await ctrl.runLocalShellCommand('ls', sharedWithAgent: false);
        await ctrl.resetMainline('entry-1');
        expect(await ctrl.undoLastMainlineReset(), isTrue);
        await ctrl.disposeBranch(
          branchId: 'br-1',
          reason: BranchDisposalReason.pruned,
        );

        expect(
          calls,
          containsAllInOrder(<String>[
            'send:normal:hello remote',
            'cancel',
            'config:model:model-b:model-b:',
            'config:mode:plan::plan',
            'compact:keep summary',
            'perm:allow_once',
            'shell:false:ls',
            'reset:entry-1:false',
            'undoReset',
            'disposeBranch:br-1:pruned',
          ]),
        );

        // Switching remote profile clears stale config options and notifies listeners.
        final prevNotifications = notifications;
        ctrl.applyRemoteState(
          ctrl.state,
          profile: AgentPresets.codex(),
        );
        expect(ctrl.profile.id, 'codex');
        expect(ctrl.state.agentProfileId, 'codex');
        expect(ctrl.state.configOptions, isEmpty);
        expect(notifications, greaterThan(prevNotifications));
      },
    );

    test(
      'propagates plan updates, metadata changes, and deterministic activity timestamps',
      () async {
        var now = DateTime.utc(2026, 12, 20, 14, 0, 0);
        final bus = AgentStateEventBus();
        final db = PolyglotDatabase.inMemory();
        var metadataChangedCount = 0;
        final ctrl = SessionController(
          id: 'sess-meta-plan',
          profile: AgentPresets.agy(),
          workspacePath: '/workspace/acme/demo-app',
          processRunner: const NoopProcessRunner(),
          eventBus: bus,
          database: db,
          onMetadataChanged: () => metadataChangedCount++,
          clock: () => now,
        );
        addTearDown(() async {
          await ctrl.close();
          ctrl.dispose();
          await bus.dispose();
          db.close();
        });

        var notifications = 0;
        ctrl.addListener(() => notifications++);

        now = now.add(const Duration(seconds: 30));
        ctrl.applyExternalPlan(const <PlanEntry>[
          PlanEntry(content: 'Step 1', status: 'in_progress', priority: 'high'),
        ]);
        expect(ctrl.state.plan, hasLength(1));
        expect(ctrl.lastActivityAt, now);
        expect(notifications, 1);

        now = now.add(const Duration(seconds: 30));
        ctrl.rename('Renamed Contract Session');
        ctrl.setPinned(true);
        expect(ctrl.state.title, 'Renamed Contract Session');
        expect(ctrl.state.pinned, isTrue);
        expect(metadataChangedCount, 2);

        final saved = db
            .loadAllSessions()
            .firstWhere((s) => s.id == 'sess-meta-plan');
        expect(saved.title, 'Renamed Contract Session');
        expect(saved.pinned, isTrue);
        expect(saved.plan, hasLength(1));
      },
    );
  });
}
