import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_quota.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
import 'package:polyglot/services/relay/relay_host_serialization.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/session_manager.dart';
import 'package:polyglot/session/transcript_models.dart';

final class _FakeProcessRunner implements ProcessRunner {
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
  }) async => throw UnsupportedError('Not used in unit tests');
}

void main() {
  group('RelayHostHandler inventory/session/agent/project wire contracts', () {
    late Directory tmpDir;
    late PolyglotDatabase db;
    late SettingsService settings;
    late WorkspaceService workspace;
    late AgentRegistry registry;
    late AgentStateEventBus eventBus;
    late SessionManager sessionManager;
    late List<HubEnvelope> sent;
    late String localNodeId;
    RelayHostHandler? handler;

    // Construct RelayHostHandler only after async fixture setup (such as
    // `workspace.addProjectFolder` or `registry.recordLiveCapabilities`) finishes.
    // The constructor attaches ChangeNotifier listeners that schedule a 150 ms
    // debounced `node.inventory` push whenever the host is connected and
    // registered; creating it before async disk I/O setup races that timer
    // against fixture setup under slow CI I/O.
    RelayHostHandler createHandler() {
      handler?.dispose();
      final created = RelayHostHandler(
        settingsService: settings,
        workspaceService: workspace,
        agentRegistry: registry,
        getSessionManager: () => sessionManager,
        appVersion: '0.1.0-test',
        isConnected: () => true,
        isRegisteredAsNode: () => true,
        getLocalNodeId: () => localNodeId,
        getLocalDeviceName: () => 'Example Desktop',
        sendEnvelope: sent.add,
      );
      handler = created;
      return created;
    }

    setUp(() async {
      tmpDir = Directory.systemTemp.createTempSync('relay_host_ser_contract_');
      db = PolyglotDatabase.inMemory();
      settings = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      await settings.load();
      workspace = WorkspaceService(
        settingsService: settings,
        enableWorktreeWatchers: false,
      );
      final runner = _FakeProcessRunner();
      final logBuffer = LogBuffer();
      registry = AgentRegistry(
        processRunner: runner,
        settingsService: settings,
        database: db,
        logBuffer: logBuffer,
      );
      eventBus = AgentStateEventBus();
      sessionManager = SessionManager(
        processRunner: runner,
        eventBus: eventBus,
        logBuffer: logBuffer,
        agentRegistry: registry,
        database: db,
      );
      sent = <HubEnvelope>[];
      localNodeId = 'node-example-01';
      handler = null;
    });

    tearDown(() {
      handler?.dispose();
      handler = null;
      sessionManager.dispose();
      workspace.dispose();
      registry.dispose();
      eventBus.dispose();
      db.close();
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test(
      'serializes projects and nested workspace session counts consistently in node.register and node.inventory',
      () async {
        final alphaDir = p.join(tmpDir.path, 'acme-alpha');
        final betaDir = p.join(tmpDir.path, 'acme-beta');
        final alphaRes = await workspace.addProjectFolder(
          alphaDir,
          name: 'Acme Alpha',
          createIfMissing: true,
          pinned: true,
        );
        final betaRes = await workspace.addProjectFolder(
          betaDir,
          name: 'Acme Beta',
          createIfMissing: true,
        );

        final now = DateTime.utc(2026, 12, 20, 9, 0);
        db.saveSession(
          SessionSnapshot(
            id: 'sess-a1',
            agentProfileId: 'agy',
            workspacePath: alphaRes.folder.rootPath,
            title: 'Alpha 1',
            status: SessionStatus.idle,
            createdAt: now,
            updatedAt: now,
          ),
        );
        db.saveSession(
          SessionSnapshot(
            id: 'sess-a2',
            agentProfileId: 'agy',
            workspacePath: alphaRes.folder.rootPath,
            title: 'Alpha 2',
            status: SessionStatus.idle,
            createdAt: now,
            updatedAt: now,
          ),
        );
        db.saveSession(
          SessionSnapshot(
            id: 'sess-b1',
            agentProfileId: 'agy',
            workspacePath: betaRes.folder.rootPath,
            title: 'Beta 1',
            status: SessionStatus.idle,
            createdAt: now,
            updatedAt: now,
          ),
        );
        db.saveSession(
          SessionSnapshot(
            id: 'sess-no-ws',
            agentProfileId: 'agy',
            workspacePath: '',
            title: 'Scratch Session',
            status: SessionStatus.idle,
            createdAt: now,
            updatedAt: now,
          ),
        );
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);

        final host = createHandler();
        host.sendNodeRegister();
        host.sendNodeInventory();
        expect(sent, hasLength(2));
        expect(
          sent.map((e) => e.type).toList(),
          equals(<String>[
            HubMessageType.nodeRegister,
            HubMessageType.nodeInventory,
          ]),
        );

        for (final env in sent) {
          final rawProjects = (env.payload['projects']! as List<Object?>)
              .cast<Map<String, Object?>>();
          expect(rawProjects, hasLength(2));

          final alphaJson = rawProjects.firstWhere(
            (proj) => proj['id'] == alphaRes.folder.id,
          );
          expect(alphaJson['rootPath'], alphaRes.folder.rootPath);
          expect(alphaJson['path'], alphaRes.folder.rootPath);
          expect(alphaJson['name'], 'Acme Alpha');
          expect(alphaJson['displayName'], 'Acme Alpha');
          expect(alphaJson['pinned'], isTrue);
          expect(alphaJson['exists'], isTrue);
          expect(alphaJson['sessionCount'], 2);
          expect(alphaJson['createdAtMs'], alphaRes.folder.createdAtMs);

          final parsedAlpha = HubRemoteProject.fromJson(alphaJson);
          expect(parsedAlpha.id, alphaRes.folder.id);
          expect(parsedAlpha.sessionCount, 2);
          expect(parsedAlpha.workspaces, isNotEmpty);
          expect(parsedAlpha.workspaces.first.sessionCount, 2);

          final betaJson = rawProjects.firstWhere(
            (proj) => proj['id'] == betaRes.folder.id,
          );
          final parsedBeta = HubRemoteProject.fromJson(betaJson);
          expect(parsedBeta.id, betaRes.folder.id);
          expect(parsedBeta.pinned, isFalse);
          expect(parsedBeta.sessionCount, 1);
          expect(parsedBeta.workspaces.first.sessionCount, 1);
        }
      },
    );

    test(
      'orders inventory sessions by active > pinned > newest timestamp and preserves full session wire fields',
      () async {
        final projectDir = p.join(tmpDir.path, 'acme-demo');
        final projectRes = await workspace.addProjectFolder(
          projectDir,
          name: 'Demo Repo',
          createIfMissing: true,
        );

        final t0 = DateTime.utc(2024, 1, 1, 10, 0);
        final t1 = t0.add(const Duration(minutes: 1));
        final t2 = t0.add(const Duration(minutes: 2));
        final t3 = t0.add(const Duration(minutes: 3));

        db.saveSession(
          SessionSnapshot(
            id: 'sess-active-oldest',
            agentProfileId: 'agy',
            workspacePath: projectRes.folder.rootPath,
            title: 'Active Session',
            status: SessionStatus.idle,
            entries: <TranscriptEntry>[
              UserPromptEntry(id: 'u-1', timestamp: t0, text: 'hello'),
              AssistantMessageEntry(
                id: 'a-1',
                timestamp: t0,
                text: 'hi',
                isStreaming: false,
              ),
            ],
            mainlineEpoch: 4,
            sideBranches: <SideBranch>[
              SideBranch(
                branchId: 'br-active',
                anchorEntryId: 'u-1',
                agentProfileId: 'agy',
                status: SideBranchStatus.active,
                createdAt: t0,
              ),
              SideBranch(
                branchId: 'br-landed',
                anchorEntryId: 'u-1',
                agentProfileId: 'agy',
                status: SideBranchStatus.landed,
                createdAt: t0,
              ),
            ],
            createdAt: t0,
            updatedAt: t0,
          ),
        );
        db.saveSession(
          SessionSnapshot(
            id: 'sess-pinned-old',
            agentProfileId: 'agy',
            workspacePath: projectRes.folder.rootPath,
            title: 'Pinned Session',
            pinned: true,
            status: SessionStatus.idle,
            createdAt: t1,
            updatedAt: t1,
          ),
        );
        db.saveSession(
          SessionSnapshot(
            id: 'sess-idle-older',
            agentProfileId: 'agy',
            workspacePath: '',
            title: 'Older Idle',
            status: SessionStatus.idle,
            createdAt: t2,
            updatedAt: t2,
          ),
        );
        db.saveSession(
          SessionSnapshot(
            id: 'sess-idle-newest',
            agentProfileId: 'agy',
            workspacePath: '',
            title: 'Newest Idle',
            status: SessionStatus.idle,
            createdAt: t3,
            updatedAt: t3,
          ),
        );
        db.saveSession(
          SessionSnapshot(
            id: 'sess-idle-custom',
            agentProfileId: 'agy',
            workspacePath: '',
            title: 'Initial Title',
            status: SessionStatus.idle,
            createdAt: t2,
            updatedAt: t2,
          ),
        );
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);
        sessionManager.sessionById('sess-idle-custom')!.rename(
          'Custom Renamed Title',
        );
        sessionManager.selectSession('sess-active-oldest');

        final host = createHandler();
        host.sendNodeInventory();
        expect(sent, hasLength(1));
        final sessions = (sent.single.payload['sessions']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(
          sessions.map((s) => s['id']).toList(),
          equals(<String>[
            'sess-active-oldest',
            'sess-pinned-old',
            'sess-idle-custom',
            'sess-idle-newest',
            'sess-idle-older',
          ]),
        );

        final activeJson = sessions.first;
        expect(activeJson['id'], 'sess-active-oldest');
        expect(activeJson['nodeId'], 'node-example-01');
        expect(activeJson['title'], 'Active Session');
        expect(activeJson.containsKey('customTitle'), isFalse);
        expect(activeJson['projectId'], projectRes.folder.id);
        expect(activeJson['workspacePath'], projectRes.folder.rootPath);
        expect(activeJson['hasWorkspace'], isTrue);
        expect(activeJson['agentId'], 'agy');
        expect(activeJson['isActive'], isTrue);
        expect(activeJson['entryCount'], 2);
        expect(activeJson['queuedPromptCount'], 0);
        expect(activeJson['hasPendingPermission'], isFalse);
        expect(activeJson['hasPendingQuestion'], isFalse);
        expect(activeJson['mainlineEpoch'], 4);
        expect(activeJson['activeBranchCount'], 1);
        expect(activeJson['createdAt'], t0.toIso8601String());
        expect(activeJson['updatedAt'], t0.toIso8601String());

        final parsedActive = HubRemoteSession.fromJson(activeJson);
        expect(parsedActive.id, 'sess-active-oldest');
        expect(parsedActive.nodeId, 'node-example-01');
        expect(parsedActive.projectId, projectRes.folder.id);
        expect(parsedActive.isActive, isTrue);
        expect(parsedActive.entryCount, 2);
        expect(parsedActive.mainlineEpoch, 4);
        expect(parsedActive.activeBranchCount, 1);

        // Custom-renamed session emits customTitle; workspace-less omits projectId.
        final customJson = sessions[2];
        expect(customJson['title'], 'Custom Renamed Title');
        expect(customJson['customTitle'], 'Custom Renamed Title');
        expect(customJson.containsKey('projectId'), isFalse);
        expect(customJson['hasWorkspace'], isFalse);
        expect(customJson['isActive'], isFalse);

        // Non-custom title omits customTitle.
        final newestJson = sessions[3];
        expect(newestJson.containsKey('customTitle'), isFalse);
        expect(newestJson.containsKey('projectId'), isFalse);
        expect(newestJson['hasWorkspace'], isFalse);
        expect(newestJson['isActive'], isFalse);

        // Empty localNodeId omits nodeId on serialized session headers.
        localNodeId = '';
        sent.clear();
        host.sendNodeInventory();
        final sessionsNoNode =
            (sent.single.payload['sessions']! as List<Object?>)
                .cast<Map<String, Object?>>();
        expect(sessionsNoNode.first.containsKey('nodeId'), isFalse);
      },
    );

    test(
      'serializes agent wire metadata including tierLabel, configOptions, commands, and modelConfigOptions',
      () {
        const modelOpt = ConfigOption(
          id: 'model',
          name: 'Model',
          category: 'model',
          type: 'select',
          currentValue: 'example-model-pro',
          options: <ConfigOptionChoice>[
            ConfigOptionChoice(
              value: 'example-model-pro',
              name: 'Example Pro',
            ),
            ConfigOptionChoice(
              value: 'example-model-fast',
              name: 'Example Fast',
            ),
          ],
        );
        const thoughtOpt = ConfigOption(
          id: 'thought_level',
          name: 'Thinking',
          category: 'thought_level',
          type: 'select',
          currentValue: 'high',
          options: <ConfigOptionChoice>[
            ConfigOptionChoice(value: 'low', name: 'Low'),
            ConfigOptionChoice(value: 'high', name: 'High'),
          ],
        );

        registry.recordLiveCapabilities(
          agentId: 'agy',
          configOptions: const <ConfigOption>[modelOpt, thoughtOpt],
          thoughtLevelByModel: const <String, ConfigOption?>{
            'example-model-pro': thoughtOpt,
            'example-model-fast': null,
          },
          commands: const <AvailableCommand>[
            AvailableCommand(
              name: 'review',
              description: 'Run code review',
              inputHint: '[path]',
            ),
          ],
        );
        registry.recordQuotaSnapshot(
          AgentQuotaSnapshot(
            agentId: 'agy',
            fetchedAt: DateTime.utc(2026, 12, 20, 12, 0),
            groups: const <AgentQuotaGroup>[],
            tierLabel: 'Example Pro Tier',
          ),
          persist: false,
        );

        final host = createHandler();
        host.sendNodeInventory(includeAgents: true);
        expect(sent, hasLength(1));
        final agents = (sent.single.payload['agents']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(agents, isNotEmpty);

        final agyJson = agents.firstWhere((a) => a['id'] == 'agy');
        expect(agyJson['name'], isA<String>());
        expect(agyJson['providerKind'], isA<String>());
        expect(agyJson['isBuiltIn'], isTrue);
        expect(agyJson['installed'], isFalse);
        expect(agyJson['authStatus'], 'unknown');
        expect(agyJson['tierLabel'], 'Example Pro Tier');

        final parsed = HubRemoteAgent.fromJson(agyJson);
        expect(parsed.id, 'agy');
        expect(parsed.tierLabel, 'Example Pro Tier');
        expect(
          parsed.configOptions.map((c) => c.id),
          equals(<String>['model', 'thought_level']),
        );
        expect(parsed.availableCommands.map((c) => c.name), equals(['review']));
        expect(parsed.modelConfigOptions['example-model-pro'], hasLength(1));
        expect(parsed.modelConfigOptions['example-model-fast'], isEmpty);
      },
    );

    test(
      'handleShellHighlight emits canonical platform and local shellName in ack payload',
      () async {
        final host = createHandler();
        await host.handleShellHighlight(
          HubEnvelope(
            id: 'hl-1',
            type: HubMessageType.shellHighlight,
            payload: const <String, Object?>{'command': 'git status'},
          ),
        );

        expect(sent, hasLength(1));
        final ack = sent.single;
        expect(ack.type, HubMessageType.ack);
        expect(ack.correlationId, 'hl-1');
        expect(ack.payload['ok'], isTrue);
        expect(
          ack.payload['platform'],
          isIn(const <String>['macos', 'windows', 'linux']),
        );
        expect(
          ack.payload['shellName'],
          isIn(const <String>['powershell', 'cmd', 'zsh', 'bash', 'fish', 'sh']),
        );
        expect(ack.payload['spans'], isA<List<Object?>>());
      },
    );
  });

  group('RelayHostSerialization standalone helpers', () {
    test('detectLocalShellName resolves Windows and POSIX shells deterministically', () {
      expect(
        RelayHostSerialization.detectLocalShellName(
          isWindows: true,
          environment: const <String, String>{
            'COMSPEC': r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe',
          },
        ),
        'powershell',
      );
      expect(
        RelayHostSerialization.detectLocalShellName(
          isWindows: true,
          environment: const <String, String>{'COMSPEC': 'pwsh.exe'},
        ),
        'powershell',
      );
      expect(
        RelayHostSerialization.detectLocalShellName(
          isWindows: true,
          environment: const <String, String>{
            'COMSPEC': r'C:\Windows\system32\cmd.exe',
          },
        ),
        'cmd',
      );
      expect(
        RelayHostSerialization.detectLocalShellName(
          isWindows: true,
          environment: const <String, String>{},
        ),
        'cmd',
      );

      expect(
        RelayHostSerialization.detectLocalShellName(
          isWindows: false,
          environment: const <String, String>{'SHELL': '/bin/zsh'},
        ),
        'zsh',
      );
      expect(
        RelayHostSerialization.detectLocalShellName(
          isWindows: false,
          environment: const <String, String>{'SHELL': '/usr/bin/bash'},
        ),
        'bash',
      );
      expect(
        RelayHostSerialization.detectLocalShellName(
          isWindows: false,
          environment: const <String, String>{'SHELL': '/opt/homebrew/bin/fish'},
        ),
        'fish',
      );
      expect(
        RelayHostSerialization.detectLocalShellName(
          isWindows: false,
          environment: const <String, String>{'SHELL': '/bin/dash'},
        ),
        'sh',
      );
      expect(
        RelayHostSerialization.detectLocalShellName(
          isWindows: false,
          environment: const <String, String>{},
        ),
        'sh',
      );
    });

    test('orderedSessionsForInventory enforces all five priority tiers and timestamp tie-break', () {
      final eventBus = AgentStateEventBus();
      final controllers = <SessionController>[];
      addTearDown(() {
        for (final c in controllers) {
          c.dispose();
        }
        eventBus.dispose();
      });

      SessionController makeController(SessionSnapshot snapshot) {
        final ctrl = SessionController.restored(
          snapshot: snapshot,
          profile: AgentPresets.agy(),
          eventBus: eventBus,
        );
        controllers.add(ctrl);
        return ctrl;
      }

      final base = DateTime.utc(2026, 12, 20, 8, 0);
      final idleOlder = makeController(
        SessionSnapshot(
          id: 'idle-older',
          agentProfileId: 'agy',
          workspacePath: '',
          status: SessionStatus.idle,
          createdAt: base.add(const Duration(minutes: 10)),
        ),
      );
      final idleNewer = makeController(
        SessionSnapshot(
          id: 'idle-newer',
          agentProfileId: 'agy',
          workspacePath: '',
          status: SessionStatus.idle,
          createdAt: base.add(const Duration(minutes: 11)),
          updatedAt: base.add(const Duration(minutes: 20)),
        ),
      );
      final pinned = makeController(
        SessionSnapshot(
          id: 'pinned',
          agentProfileId: 'agy',
          workspacePath: '',
          pinned: true,
          status: SessionStatus.idle,
          updatedAt: base.add(const Duration(minutes: 5)),
        ),
      );
      final connecting = makeController(
        SessionSnapshot(
          id: 'connecting',
          agentProfileId: 'agy',
          workspacePath: '',
          status: SessionStatus.connecting,
          updatedAt: base.add(const Duration(minutes: 3)),
        ),
      );
      final running = makeController(
        SessionSnapshot(
          id: 'running',
          agentProfileId: 'agy',
          workspacePath: '',
          status: SessionStatus.running,
          updatedAt: base.add(const Duration(minutes: 4)),
        ),
      );
      final pendingApproval = makeController(
        SessionSnapshot(
          id: 'pending-approval',
          agentProfileId: 'agy',
          workspacePath: '',
          status: SessionStatus.idle,
          pendingPermission: PendingPermission(
            request: const PermissionRequest(
              sessionId: 'pending-approval',
              toolCall: <String, Object?>{'toolCallId': 'tc-1'},
              options: <PermissionOption>[],
            ),
            receivedAt: base.add(const Duration(minutes: 2)),
          ),
          updatedAt: base.add(const Duration(minutes: 2)),
        ),
      );
      final active = makeController(
        SessionSnapshot(
          id: 'active',
          agentProfileId: 'agy',
          workspacePath: '',
          status: SessionStatus.idle,
          updatedAt: base,
        ),
      );

      final ordered = RelayHostSerialization.orderedSessionsForInventory(
        sessions: <SessionController>[
          idleOlder,
          pinned,
          connecting,
          idleNewer,
          pendingApproval,
          running,
          active,
        ],
        activeSessionId: 'active',
      );

      expect(
        ordered.map((c) => c.state.id).toList(),
        equals(<String>[
          'active',
          'pending-approval',
          'running',
          'connecting',
          'pinned',
          'idle-newer',
          'idle-older',
        ]),
      );
    });
  });
}
