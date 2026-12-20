import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_registry.dart';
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

final class _NoopProcessRunner implements ProcessRunner {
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
  group('RelayHostHandler node.file.transfer.* forwarding', () {
    late Directory tmpDir;
    late PolyglotDatabase db;
    late SettingsService settings;
    late WorkspaceService workspace;
    late AgentRegistry registry;
    late AgentStateEventBus eventBus;
    late SessionManager sessionManager;
    late StreamController<Map<String, Object?>> engineEvents;
    late List<Map<String, Object?>> forwardedToEngine;
    late List<HubEnvelope> sentToHub;
    late RelayHostHandler handler;

    setUp(() async {
      tmpDir = Directory.systemTemp.createTempSync('relay_host_xfer_');
      db = PolyglotDatabase.inMemory();
      settings = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      await settings.load();
      workspace = WorkspaceService(settingsService: settings);
      final runner = _NoopProcessRunner();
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
      engineEvents = StreamController<Map<String, Object?>>.broadcast();
      forwardedToEngine = <Map<String, Object?>>[];
      sentToHub = <HubEnvelope>[];
      final bridge = AcpdEngineBridge.custom(
        events: engineEvents.stream,
        sendEnvelope: (raw) {
          forwardedToEngine.add(raw);
          final corr = (raw['correlationId'] as String?) ?? (raw['id'] as String?);
          engineEvents.add(<String, Object?>{
            'version': kHubProtocolVersion,
            'id': 'reply_${raw['type']}',
            'type': HubMessageType.ack,
            'correlationId': corr,
            'payload': <String, Object?>{
              'ok': true,
              'detail': 'handled_${raw['type']}',
              'transferId': (raw['payload'] as Map?)?['transferId'],
            },
          });
          return true;
        },
      );
      handler = RelayHostHandler(
        settingsService: settings,
        workspaceService: workspace,
        agentRegistry: registry,
        getSessionManager: () => sessionManager,
        appVersion: '0.5.0-test',
        isConnected: () => true,
        isRegisteredAsNode: () => true,
        getLocalNodeId: () => 'node-desktop-1',
        getLocalDeviceName: () => 'Desktop 1',
        sendEnvelope: sentToHub.add,
        acpdEngineBridge: bridge,
      );
    });

    tearDown(() async {
      handler.dispose();
      await engineEvents.close();
      sessionManager.dispose();
      registry.dispose();
      workspace.dispose();
      settings.dispose();
      db.close();
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test('forwards init, chunk, commit, and abort envelopes to Rust engine and returns correlated acks', () async {
      final types = <String>[
        HubMessageType.nodeFileTransferInit,
        HubMessageType.nodeFileTransferChunk,
        HubMessageType.nodeFileTransferCommit,
        HubMessageType.nodeFileTransferAbort,
      ];

      for (var i = 0; i < types.length; i++) {
        handler.handleNodeFileTransfer(
          HubEnvelope(
            id: 'env_$i',
            correlationId: 'corr_$i',
            type: types[i],
            nodeId: 'node-desktop-1',
            payload: <String, Object?>{
              'nodeId': 'node-desktop-1',
              'transferId': 'xfer-42',
            },
          ),
        );
      }

      await Future<void>.delayed(Duration.zero);

      expect(forwardedToEngine.map((e) => e['type']).toList(), equals(types));
      expect(sentToHub, hasLength(types.length));
      for (var i = 0; i < types.length; i++) {
        expect(sentToHub[i].type, equals(HubMessageType.ack));
        expect(sentToHub[i].correlationId, equals('corr_$i'));
        expect(sentToHub[i].payload['detail'], equals('handled_${types[i]}'));
        expect(sentToHub[i].payload['transferId'], equals('xfer-42'));
      }
    });

    test('returns engine_unavailable error when embedded Rust engine is absent', () {
      final noEngineHandler = RelayHostHandler(
        settingsService: settings,
        workspaceService: workspace,
        agentRegistry: registry,
        getSessionManager: () => sessionManager,
        appVersion: '0.5.0-test',
        isConnected: () => true,
        isRegisteredAsNode: () => true,
        getLocalNodeId: () => 'node-desktop-1',
        getLocalDeviceName: () => 'Desktop 1',
        sendEnvelope: sentToHub.add,
      );
      addTearDown(noEngineHandler.dispose);

      noEngineHandler.handleNodeFileTransfer(
        HubEnvelope(
          id: 'env_no_engine',
          correlationId: 'corr_no_engine',
          type: HubMessageType.nodeFileTransferInit,
          payload: const <String, Object?>{'transferId': 'xfer-1'},
        ),
      );

      expect(sentToHub, hasLength(1));
      expect(sentToHub.single.type, equals(HubMessageType.error));
      expect(sentToHub.single.correlationId, equals('corr_no_engine'));
      expect(sentToHub.single.payload['code'], equals('engine_unavailable'));
    });
  });
}
