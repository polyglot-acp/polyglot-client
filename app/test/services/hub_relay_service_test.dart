import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/polyglot_db.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/hub_relay_service.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/empty/empty_state_view.dart';
import 'package:polyglot/ui/features/settings/relay_settings_tab.dart';
import 'package:polyglot/ui/features/settings/settings_dialog.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
import 'package:polyglot/ui/shell/remote_nodes_dialog.dart';
import 'package:polyglot/ui/shell/sidebar_panel.dart';

/// Restores real `dart:io` loopback sockets when `testWidgets` is present in
/// the same test file (Flutter's `TestWidgetsFlutterBinding` intercepts all
/// `HttpClient` calls with HTTP 400 by default).
final class _RealHttpOverrides extends HttpOverrides {}

final class _FakeAcpProcess implements ManagedProcess {
  _FakeAcpProcess({this.requirePermissionOnPrompt = false}) {
    _stdin.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handleLine);
  }

  final bool requirePermissionOnPrompt;
  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _stdin = StreamController<List<int>>();
  final _exit = Completer<int>();

  final List<String> receivedPrompts = <String>[];
  Object? _pendingPromptRpcId;
  String? _pendingPromptText;
  String? resolvedPermissionOptionId;

  @override
  int get pid => 9101;
  @override
  Stream<List<int>> get stdout => _stdout.stream;
  @override
  Stream<List<int>> get stderr => _stderr.stream;
  @override
  StreamSink<List<int>> get stdin => _stdin.sink;
  @override
  Future<int> get exitCode => _exit.future;

  void _emit(Map<String, Object?> payload) {
    if (_stdout.isClosed) return;
    _stdout.add(utf8.encode('${jsonEncode(payload)}\n'));
  }

  void _completePrompt(Object id, String reply) {
    _emit(<String, Object?>{
      'jsonrpc': '2.0',
      'method': 'session/update',
      'params': <String, Object?>{
        'sessionId': 'fake-acp-session',
        'update': <String, Object?>{
          'sessionUpdate': 'agent_message_chunk',
          'content': <String, Object?>{'type': 'text', 'text': reply},
        },
      },
    });
    _emit(<String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'result': const <String, Object?>{'stopReason': 'end_turn'},
    });
  }

  void _handleLine(String line) {
    if (line.trim().isEmpty) return;
    final msg = (jsonDecode(line) as Map<Object?, Object?>)
        .cast<String, Object?>();
    final method = msg['method'] as String?;
    final id = msg['id'];
    final params = (msg['params'] as Map<Object?, Object?>?)
        ?.cast<String, Object?>();

    // Response to our incoming session/request_permission RPC.
    if (method == null && id == 'perm-req-1') {
      final result = (msg['result'] as Map<Object?, Object?>?)
          ?.cast<String, Object?>();
      final outcome = (result?['outcome'] as Map<Object?, Object?>?)
          ?.cast<String, Object?>();
      resolvedPermissionOptionId = outcome?['optionId'] as String?;
      final promptId = _pendingPromptRpcId;
      final promptText = _pendingPromptText ?? '';
      _pendingPromptRpcId = null;
      _pendingPromptText = null;
      if (promptId != null) {
        _completePrompt(
          promptId,
          'Approved ($resolvedPermissionOptionId) and replied to: $promptText',
        );
      }
      return;
    }

    if (id == null || method == null) return;
    switch (method) {
      case 'initialize':
        _emit(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{
            'protocolVersion': 1,
            'agentCapabilities': <String, Object?>{},
          },
        });
      case 'session/new':
        _emit(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{'sessionId': 'fake-acp-session'},
        });
      case 'session/prompt':
        final blocks = params?['prompt'];
        final buf = StringBuffer();
        if (blocks is List<Object?>) {
          for (final b in blocks.whereType<Map<Object?, Object?>>()) {
            final t = b['text'];
            if (t is String) buf.write(t);
          }
        }
        final promptText = buf.toString();
        receivedPrompts.add(promptText);
        if (requirePermissionOnPrompt && resolvedPermissionOptionId == null) {
          _pendingPromptRpcId = id;
          _pendingPromptText = promptText;
          _emit(<String, Object?>{
            'jsonrpc': '2.0',
            'id': 'perm-req-1',
            'method': 'session/request_permission',
            'params': <String, Object?>{
              'sessionId': 'fake-acp-session',
              'toolCall': <String, Object?>{
                'toolCallId': 'tc-1',
                'name': 'run_command',
                'title': 'Run unit tests',
                'kind': 'execute',
                'rawInput': const <String, Object?>{'command': 'flutter test'},
              },
              'options': const <Map<String, Object?>>[
                <String, Object?>{
                  'optionId': 'allow_once',
                  'name': 'Allow once',
                  'kind': 'allow_once',
                },
                <String, Object?>{
                  'optionId': 'reject_once',
                  'name': 'Deny',
                  'kind': 'reject_once',
                },
              ],
            },
          });
        } else {
          _completePrompt(id, 'Echo from remote node: $promptText');
        }
      case 'session/cancel':
        _emit(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{},
        });
    }
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exit.isCompleted) _exit.complete(0);
    unawaited(_stdout.close());
    unawaited(_stderr.close());
    return true;
  }
}

final class _FakeProcessRunner implements ProcessRunner {
  _FakeProcessRunner({this.requirePermissionOnPrompt = false});

  final bool requirePermissionOnPrompt;
  final List<_FakeAcpProcess> started = <_FakeAcpProcess>[];

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => '/fake/bin/$command';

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
  }) async {
    final proc = _FakeAcpProcess(
      requirePermissionOnPrompt: requirePermissionOnPrompt,
    );
    started.add(proc);
    return proc;
  }
}

final class _DesktopHarness {
  _DesktopHarness._({
    required this.tmpDir,
    required this.settingsService,
    required this.database,
    required this.workspaceService,
    required this.processRunner,
    required this.agentRegistry,
    required this.eventBus,
    required this.logBuffer,
    required this.sessionManager,
    required this.localApiService,
    required this.relayService,
  });

  static Future<_DesktopHarness> create({
    required String label,
    bool requirePermissionOnPrompt = false,
  }) async {
    final tmpDir = Directory.systemTemp.createTempSync('polyglot_relay_$label');
    final settingsService = SettingsService(
      store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
    );
    await settingsService.setCrossSessionSendPolicy(
      CrossSessionSendPolicy.allowAll,
    );
    final db = PolyglotDatabase.inMemory();
    final workspaceService = WorkspaceService(settingsService: settingsService);
    final runner = _FakeProcessRunner(
      requirePermissionOnPrompt: requirePermissionOnPrompt,
    );
    final logBuffer = LogBuffer();
    final registry = AgentRegistry(
      processRunner: runner,
      settingsService: settingsService,
      database: db,
      logBuffer: logBuffer,
    );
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
    );
    final relayService = HubRelayService(
      settingsService: settingsService,
      workspaceService: workspaceService,
      agentRegistry: registry,
      getSessionManager: () => sessionManager,
      localApiService: localApiService,
      logBuffer: logBuffer,
    );
    relayService.attachSessionManager();

    return _DesktopHarness._(
      tmpDir: tmpDir,
      settingsService: settingsService,
      database: db,
      workspaceService: workspaceService,
      processRunner: runner,
      agentRegistry: registry,
      eventBus: eventBus,
      logBuffer: logBuffer,
      sessionManager: sessionManager,
      localApiService: localApiService,
      relayService: relayService,
    );
  }

  final Directory tmpDir;
  final SettingsService settingsService;
  final PolyglotDatabase database;
  final WorkspaceService workspaceService;
  final _FakeProcessRunner processRunner;
  final AgentRegistry agentRegistry;
  final AgentStateEventBus eventBus;
  final LogBuffer logBuffer;
  final SessionManager sessionManager;
  final PolyglotLocalApiService localApiService;
  final HubRelayService relayService;

  Future<void> dispose() async {
    await relayService.disconnect();
    relayService.dispose();
    await sessionManager.closeAll();
    sessionManager.dispose();
    localApiService.dispose();
    await eventBus.dispose();
    agentRegistry.dispose();
    workspaceService.dispose();
    logBuffer.dispose();
    settingsService.dispose();
    database.close();
    if (tmpDir.existsSync()) {
      tmpDir.deleteSync(recursive: true);
    }
  }
}

/// Minimal in-process Hub server implementing Hub Protocol v1 routes for fast,
/// deterministic CI testing without external Go binaries.
final class _InProcessRelayHub {
  _InProcessRelayHub._(this._server);

  final HttpServer _server;
  final Map<String, ({String id, String name})> _tokens =
      <String, ({String id, String name})>{};
  final Map<String, WebSocket> _socketsByDeviceId = <String, WebSocket>{};
  final Map<String, Map<String, Object?>> _nodesById =
      <String, Map<String, Object?>>{};
  final Map<String, Set<String>> _subsBySession = <String, Set<String>>{};
  int _deviceSeq = 0;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  static Future<_InProcessRelayHub> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final hub = _InProcessRelayHub._(server);
    unawaited(hub._serve());
    return hub;
  }

  Future<void> _serve() async {
    await for (final req in _server) {
      if (req.uri.path == '/v1/health') {
        _writeJson(req.response, HttpStatus.ok, <String, Object?>{
          'ok': true,
          'service': 'polyglot-server',
          'version': '0.1.0-test',
          'protocolVersion': 1,
          'onlineNodes': _nodesById.length,
        });
        continue;
      }

      if (req.uri.path == '/v1/pair' && req.method == 'POST') {
        final bodyStr = await utf8.decoder.bind(req).join();
        final body = (jsonDecode(bodyStr) as Map<Object?, Object?>)
            .cast<String, Object?>();
        final code = (body['pairingCode'] as String?) ?? '';
        if (code != 'TEST-PAIR-1234') {
          _writeJson(req.response, HttpStatus.unauthorized, const <String, Object?>{
            'ok': false,
            'error': 'invalid or expired pairing code',
          });
          continue;
        }
        final id = 'dev_${++_deviceSeq}';
        final token = 'tok_$id';
        final name = (body['deviceName'] as String?) ?? 'Device $_deviceSeq';
        _tokens[token] = (id: id, name: name);
        _writeJson(req.response, HttpStatus.created, <String, Object?>{
          'ok': true,
          'deviceId': id,
          'deviceName': name,
          'role': (body['role'] as String?) ?? 'dual',
          'token': token,
          'issuedAt': DateTime.now().toUtc().toIso8601String(),
        });
        continue;
      }

      final authHeader = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
      final token = authHeader.startsWith('Bearer ')
          ? authHeader.substring(7).trim()
          : '';
      final device = _tokens[token];
      if (device == null) {
        _writeJson(req.response, HttpStatus.unauthorized, const <String, Object?>{
          'ok': false,
          'error': 'Unauthorized',
        });
        continue;
      }

      if (req.uri.path == '/v1/nodes') {
        _writeJson(req.response, HttpStatus.ok, <String, Object?>{
          'ok': true,
          'protocolVersion': 1,
          'nodes': _nodesById.values.toList(growable: false),
        });
        continue;
      }

      if (req.uri.path == '/v1/ws') {
        final ws = await WebSocketTransformer.upgrade(req);
        _socketsByDeviceId[device.id] = ws;
        ws.listen(
          (raw) => _handleFrame(device, ws, raw as String),
          onDone: () {
            _socketsByDeviceId.remove(device.id);
            _nodesById.remove(device.id);
          },
        );
        continue;
      }

      _writeJson(req.response, HttpStatus.notFound, const <String, Object?>{
        'ok': false,
        'error': 'Not found',
      });
    }
  }

  void _safeSend(WebSocket? ws, String data) {
    if (ws == null || ws.readyState != WebSocket.open) return;
    try {
      ws.add(data);
    } catch (_) {
      // Peer closed concurrently during teardown.
    }
  }

  void _handleFrame(({String id, String name}) device, WebSocket ws, String raw) {
    final env = (jsonDecode(raw) as Map<Object?, Object?>).cast<String, Object?>();
    final type = env['type'] as String? ?? '';
    final payload = ((env['payload'] as Map<Object?, Object?>?) ?? const {})
        .cast<String, Object?>();

    switch (type) {
      case HubMessageType.nodeRegister:
        final nodeId = (payload['nodeId'] as String?) ?? device.id;
        _nodesById[nodeId] = <String, Object?>{
          'nodeId': nodeId,
          'deviceId': device.id,
          'name': payload['name'] ?? device.name,
          'kind': payload['kind'] ?? 'desktop',
          'platform': payload['platform'] ?? 'macos',
          'online': true,
          'status': 'online',
          'projects': payload['projects'] ?? const <Object?>[],
          'sessions': payload['sessions'] ?? const <Object?>[],
        };
        _safeSend(
          ws,
          jsonEncode(
            HubEnvelope(
              type: HubMessageType.ack,
              nodeId: nodeId,
              correlationId: env['id'] as String?,
              payload: const <String, Object?>{'ok': true, 'detail': 'registered'},
            ).toJson(),
          ),
        );
        final presence = jsonEncode(
          HubEnvelope(
            type: HubMessageType.nodePresence,
            payload: <String, Object?>{
              'nodes': _nodesById.values.toList(growable: false),
            },
          ).toJson(),
        );
        for (final entry in _socketsByDeviceId.entries) {
          if (entry.key != device.id) _safeSend(entry.value, presence);
        }
      case HubMessageType.sessionSubscribe:
        final nodeId = (payload['nodeId'] as String?) ?? (env['nodeId'] as String?) ?? '';
        final sessionId = (payload['sessionId'] as String?) ?? '';
        _subsBySession.putIfAbsent('$nodeId::$sessionId', () => <String>{}).add(device.id);
        _safeSend(_socketsByDeviceId[nodeId], raw);
      case HubMessageType.sessionSnapshot ||
          HubMessageType.sessionDelta ||
          HubMessageType.approvalRequested:
        final nodeId = (env['nodeId'] as String?) ?? (payload['nodeId'] as String?) ?? device.id;
        final sessionId = (payload['sessionId'] as String?) ??
            ((payload['header'] as Map?)?['id'] as String?) ??
            '';
        final subs = _subsBySession['$nodeId::$sessionId'] ?? const <String>{};
        for (final subId in subs) {
          if (subId != device.id) {
            _safeSend(_socketsByDeviceId[subId], raw);
          }
        }
      case HubMessageType.promptSend || HubMessageType.promptCancel:
        final nodeId = (payload['nodeId'] as String?) ?? (env['nodeId'] as String?) ?? '';
        _safeSend(_socketsByDeviceId[nodeId], raw);
      case HubMessageType.approvalDecide:
        final nodeId = (payload['nodeId'] as String?) ?? (env['nodeId'] as String?) ?? '';
        final sessionId = (payload['sessionId'] as String?) ?? '';
        _safeSend(_socketsByDeviceId[nodeId], raw);
        final resolved = jsonEncode(
          HubEnvelope(
            type: HubMessageType.approvalResolved,
            nodeId: nodeId,
            payload: <String, Object?>{
              'approvalId': payload['approvalId'],
              'nodeId': nodeId,
              'sessionId': sessionId,
              'winnerDeviceId': device.id,
              'resolvedAt': DateTime.now().toUtc().toIso8601String(),
              'outcome': payload['outcome'],
            },
          ).toJson(),
        );
        final subs = _subsBySession['$nodeId::$sessionId'] ?? const <String>{};
        for (final subId in subs) {
          _safeSend(_socketsByDeviceId[subId], resolved);
        }
      case HubMessageType.sendToSession:
        final targetNodeId =
            (payload['targetNodeId'] as String?) ?? (env['nodeId'] as String?) ?? '';
        _safeSend(_socketsByDeviceId[targetNodeId], raw);
      case HubMessageType.sendToSessionResult:
        final targetNodeId = (env['nodeId'] as String?) ?? '';
        _safeSend(_socketsByDeviceId[targetNodeId], raw);
    }
  }

  void _writeJson(HttpResponse resp, int status, Map<String, Object?> body) {
    resp.statusCode = status;
    resp.headers.contentType = ContentType.json;
    resp.write(jsonEncode(body));
    unawaited(resp.close());
  }

  Future<void> close() async {
    for (final ws in _socketsByDeviceId.values.toList()) {
      await ws.close();
    }
    await _server.close(force: true);
  }
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw TimeoutException('Condition not met within $timeout');
}

Future<int> _allocateFreePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<({Process proc, String pairingCode})> _startRealPolyglotServer({
  required String binaryPath,
  required int port,
  required String dataDir,
}) async {
  final proc = await Process.start(binaryPath, <String>[
    '--addr',
    '127.0.0.1:$port',
    '--data-dir',
    dataDir,
    '--pair',
  ]);
  final codeCompleter = Completer<String>();
  final codeRe = RegExp(r'Polyglot pairing code:\s*([A-Z0-9-]+)');
  proc.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen((line) {
        final match = codeRe.firstMatch(line);
        if (match != null && !codeCompleter.isCompleted) {
          codeCompleter.complete(match.group(1)!);
        }
      });
  final code = await codeCompleter.future.timeout(const Duration(seconds: 10));
  // Wait briefly for HTTP listener to bind.
  const client = HubRelayClient();
  final baseUri = Uri.parse('http://127.0.0.1:$port');
  await _waitUntil(() => true, timeout: const Duration(milliseconds: 50));
  for (var i = 0; i < 40; i++) {
    try {
      await client.checkHealth(baseUri);
      break;
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
  return (proc: proc, pairingCode: code);
}

void main() {
  group('HubProtocol URL & envelope helpers', () {
    test('parseHubBaseUri normalizes schemes and trailing slashes', () {
      expect(
        parseHubBaseUri('127.0.0.1:8787/').toString(),
        'http://127.0.0.1:8787',
      );
      expect(
        parseHubBaseUri('wss://hub.example.com/relay/').toString(),
        'https://hub.example.com/relay',
      );
      expect(
        resolveHubEndpoint(
          parseHubBaseUri('https://hub.example.com/relay'),
          '/v1/ws',
          ws: true,
        ).toString(),
        'wss://hub.example.com/relay/v1/ws',
      );
      expect(
        () => parseHubBaseUri('ftp://hub.example.com'),
        throwsA(isA<HubRelayException>()),
      );
    });

    test('AppPaths.resolve honors POLYGLOT_APP_DATA_DIR for isolated local instances', () {
      final isolated = AppPaths.resolve(
        environment: const <String, String>{
          'POLYGLOT_APP_DATA_DIR': '/tmp/polyglot-instance-b',
        },
      );
      expect(isolated.appDataDir, p.normalize('/tmp/polyglot-instance-b'));
      expect(
        isolated.settingsFilePath,
        p.join(p.normalize('/tmp/polyglot-instance-b'), 'settings.json'),
      );
      expect(
        isolated.databaseFilePath,
        p.join(p.normalize('/tmp/polyglot-instance-b'), 'polyglot.db'),
      );
    });

    test('HubEnvelope roundtrips JSON cleanly', () {
      final env = HubEnvelope(
        id: 'msg_test_1',
        type: HubMessageType.nodeRegister,
        nodeId: 'node-a',
        payload: const <String, Object?>{'name': 'MacBook Pro'},
      );
      final parsed = HubEnvelope.fromJson(env.toJson());
      expect(parsed.version, 1);
      expect(parsed.id, 'msg_test_1');
      expect(parsed.type, HubMessageType.nodeRegister);
      expect(parsed.nodeId, 'node-a');
      expect(parsed.payload['name'], 'MacBook Pro');
    });
  });

  group('HubRelayService C2C flows (in-process Hub)', () {
    test('pairs two desktops, streams snapshot/deltas, forwards prompts, and arbitrates approvals', () => HttpOverrides.runWithHttpOverrides(() async {
      final hub = await _InProcessRelayHub.start();
      final desktopA = await _DesktopHarness.create(
        label: 'a_',
        requirePermissionOnPrompt: true,
      );
      final desktopB = await _DesktopHarness.create(label: 'b_');
      addTearDown(() async {
        await desktopB.dispose();
        await desktopA.dispose();
        await hub.close();
      });

      final sessionA = desktopA.sessionManager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: desktopA.tmpDir.path,
        initialTitle: 'Relay E2E Session',
      );

      final health = await desktopA.relayService.testConnection(hub.baseUrl);
      expect(health.ok, isTrue);
      expect(health.protocolVersion, 1);

      await desktopA.relayService.pairWithCode(
        serverUrl: hub.baseUrl,
        pairingCode: 'TEST-PAIR-1234',
        deviceName: 'Desktop A',
      );
      await desktopB.relayService.pairWithCode(
        serverUrl: hub.baseUrl,
        pairingCode: 'TEST-PAIR-1234',
        deviceName: 'Desktop B',
      );

      expect(desktopA.settingsService.settings.hasHubRelayPairing, isTrue);
      expect(desktopA.relayService.isConnected, isTrue);
      expect(desktopB.relayService.isConnected, isTrue);

      await _waitUntil(() => desktopB.relayService.remoteNodes.isNotEmpty);
      final remoteA = desktopB.relayService.remoteNodes.first;
      expect(remoteA.name, 'Desktop A');
      expect(remoteA.sessions.any((s) => s.id == sessionA.state.id), isTrue);

      // Desktop B subscribes to Desktop A's session and receives snapshot.
      desktopB.relayService.subscribeRemoteSession(
        remoteA.nodeId,
        sessionA.state.id,
      );
      await _waitUntil(() {
        final mirror = desktopB.relayService.mirrorFor(
          remoteA.nodeId,
          sessionA.state.id,
        );
        return mirror != null && mirror.header?.title == 'Relay E2E Session';
      });

      // Desktop B sends a remote prompt -> Desktop A requests permission.
      desktopB.relayService.sendRemotePrompt(
        nodeId: remoteA.nodeId,
        sessionId: sessionA.state.id,
        prompt: 'Run tests remotely',
      );
      await _waitUntil(() {
        final mirror = desktopB.relayService.mirrorFor(
          remoteA.nodeId,
          sessionA.state.id,
        );
        return mirror != null && mirror.pendingApprovals.isNotEmpty;
      });

      final pendingApproval = desktopB.relayService
          .mirrorFor(remoteA.nodeId, sessionA.state.id)!
          .pendingApprovals
          .first;
      expect(pendingApproval.permission?.title, 'Run unit tests');
      expect(pendingApproval.permission?.commandPreview, 'flutter test');

      // Desktop B approves -> Desktop A completes turn & streams reply back.
      desktopB.relayService.decideRemoteApproval(
        approvalId: pendingApproval.approvalId,
        nodeId: remoteA.nodeId,
        sessionId: sessionA.state.id,
        outcome: HubApprovalOutcome.permissionSelected('allow_once'),
      );

      await _waitUntil(() {
        final mirror = desktopB.relayService.mirrorFor(
          remoteA.nodeId,
          sessionA.state.id,
        );
        if (mirror == null) return false;
        return mirror.pendingApprovals.isEmpty &&
            mirror.entries.any(
              (e) =>
                  e.type == 'assistant_message' &&
                  e.text.contains('Approved (allow_once)'),
            );
      });

      expect(desktopA.processRunner.started.first.resolvedPermissionOptionId, 'allow_once');
    }, _RealHttpOverrides()));
  });

  group('Real polyglot-server Go binary C2C E2E', () {
    final serverBin = Platform.environment['POLYGLOT_SERVER_BIN'] ?? '';
    test(
      'full C2C roundtrip through compiled polyglot-server (pair, register, subscribe, prompt, single-winner approval, send_to_session)',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final dataDir = Directory.systemTemp.createTempSync('polyglot_srv_e2e_');
        final port = await _allocateFreePort();
        final serverUrl = 'http://127.0.0.1:$port';
        Process? serverProc;

        final desktopA = await _DesktopHarness.create(
          label: 'real_a_',
          requirePermissionOnPrompt: true,
        );
        final desktopB = await _DesktopHarness.create(label: 'real_b_');

        addTearDown(() async {
          await desktopB.dispose();
          await desktopA.dispose();
          serverProc?.kill();
          await serverProc?.exitCode;
          if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
        });

        // 1. Start real polyglot-server once & pair Desktop A.
        final boot = await _startRealPolyglotServer(
          binaryPath: serverBin,
          port: port,
          dataDir: dataDir.path,
        );
        serverProc = boot.proc;

        final health = await desktopA.relayService.testConnection(serverUrl);
        expect(health.ok, isTrue);
        expect(health.service, 'polyglot-server');

        final sessionA = desktopA.sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: desktopA.tmpDir.path,
          initialTitle: 'Real Server Session',
        );

        await desktopA.relayService.pairWithCode(
          serverUrl: serverUrl,
          pairingCode: boot.pairingCode,
          deviceName: 'MacBook Pro A',
        );

        // 2. Desktop A mints a second single-use pairing code live (zero server restart) for Desktop B.
        final minted = await desktopA.relayService.mintPairingCode(
          ttlSeconds: 180,
          label: 'Workstation B',
        );
        expect(minted.pairingCode, isNotEmpty);

        await desktopB.relayService.pairWithCode(
          serverUrl: serverUrl,
          pairingCode: minted.pairingCode,
          deviceName: 'Workstation B',
        );

        await _waitUntil(() => desktopB.relayService.remoteNodes.isNotEmpty);
        final nodeA = desktopB.relayService.remoteNodes.first;
        expect(nodeA.name, 'MacBook Pro A');
        expect(nodeA.sessions.any((s) => s.id == sessionA.state.id), isTrue);

        // 3. Subscribe + remote prompt + single-winner remote approval + delta stream.
        desktopB.relayService.subscribeRemoteSession(
          nodeA.nodeId,
          sessionA.state.id,
        );
        await _waitUntil(() {
          final m = desktopB.relayService.mirrorFor(nodeA.nodeId, sessionA.state.id);
          return m != null && m.header?.title == 'Real Server Session';
        });

        desktopB.relayService.sendRemotePrompt(
          nodeId: nodeA.nodeId,
          sessionId: sessionA.state.id,
          prompt: 'Verify real Go Hub relay',
        );
        await _waitUntil(() {
          final m = desktopB.relayService.mirrorFor(nodeA.nodeId, sessionA.state.id);
          return m != null && m.pendingApprovals.isNotEmpty;
        });

        final approval = desktopB.relayService
            .mirrorFor(nodeA.nodeId, sessionA.state.id)!
            .pendingApprovals
            .first;
        desktopB.relayService.decideRemoteApproval(
          approvalId: approval.approvalId,
          nodeId: nodeA.nodeId,
          sessionId: sessionA.state.id,
          outcome: HubApprovalOutcome.permissionSelected('allow_once'),
        );

        await _waitUntil(() {
          final m = desktopB.relayService.mirrorFor(nodeA.nodeId, sessionA.state.id);
          return m != null &&
              m.pendingApprovals.isEmpty &&
              m.entries.any(
                (e) =>
                    e.type == 'assistant_message' &&
                    e.text.contains('Verify real Go Hub relay'),
              );
        });

        // 4. Cross-device orchestration.send_to_session routed through real Go Hub.
        final dispatchRes = await desktopB.relayService.dispatchToRemoteSession(
          targetNodeId: nodeA.nodeId,
          sessionId: sessionA.state.id,
          prompt: 'Second turn via send_to_session',
          waitForTurn: true,
        );
        expect(dispatchRes['ok'], isTrue);
        expect(dispatchRes['dispatched'], isTrue);
        expect(dispatchRes['completed'], isTrue);
        expect(
          dispatchRes['assistantReply'],
          contains('Second turn via send_to_session'),
        );

        // 5. Remote session.create & session.config.set routed through real Go Hub.
        final createdRemote = await desktopB.relayService.createRemoteSession(
          nodeId: nodeA.nodeId,
          title: 'Created Remotely From B',
        );
        expect(createdRemote.id, isNotEmpty);
        expect(createdRemote.title, 'Created Remotely From B');
        expect(
          desktopA.sessionManager.sessionById(createdRemote.id),
          isNotNull,
        );

        await desktopB.relayService.setRemoteSessionConfig(
          nodeId: nodeA.nodeId,
          sessionId: createdRemote.id,
          configId: 'mode',
          value: 'bypass-permissions',
        );
        expect(
          desktopA.sessionManager
              .sessionById(createdRemote.id)!
              .state
              .bypassPermissions,
          isTrue,
        );
      }, _RealHttpOverrides()),
      skip: serverBin.isEmpty || !File(serverBin).existsSync()
          ? 'Set POLYGLOT_SERVER_BIN to run live E2E against compiled polyglot-server'
          : false,
    );
  });

  group('RelaySettingsTab & SettingsDialog integration', () {
    testWidgets('renders Chinese localization cleanly inside SettingsDialog', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1440, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final harness = await _DesktopHarness.create(label: 'ui_');
      addTearDown(harness.dispose);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: SettingsDialog(
              settingsService: harness.settingsService,
              agentRegistry: harness.agentRegistry,
              hubRelayService: harness.relayService,
              initialTab: SettingsTab.relay,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(RelaySettingsTab), findsOneWidget);
      expect(find.text('远程中继'), findsAtLeastNWidgets(1));
      expect(find.text('自托管中继服务器'), findsOneWidget);
      expect(find.text('配对并连接'), findsOneWidget);
      expect(find.text('未连接'), findsOneWidget);
    });

    testWidgets(
      'SidebarPanel and native TranscriptView render remote projects & sessions as first-class items',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final setup = await tester.runAsync(() async {
          final hub = await _InProcessRelayHub.start();
          final desktopA = await _DesktopHarness.create(label: 'ui_first_a_');
          final desktopB = await _DesktopHarness.create(label: 'ui_first_b_');

          await HttpOverrides.runWithHttpOverrides(() async {
            final projDir = Directory(
              p.join(desktopA.tmpDir.path, 'alpha-repo'),
            )..createSync(recursive: true);
            await desktopA.workspaceService.addProjectFolder(projDir.path);
            final sessA = desktopA.sessionManager.createSession(
              profile: AgentPresets.agy(),
              workspacePath: projDir.path,
              initialTitle: 'Remote Feature Work',
            );

            await desktopA.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'Mac Studio A',
            );
            await desktopB.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'Laptop B',
            );

            await _waitUntil(() => desktopB.relayService.remoteNodes.isNotEmpty);
            final nodeA = desktopB.relayService.remoteNodes.first;
            desktopB.relayService.subscribeRemoteSession(
              nodeA.nodeId,
              sessA.state.id,
            );
            await _waitUntil(() {
              final m = desktopB.relayService.mirrorFor(
                nodeA.nodeId,
                sessA.state.id,
              );
              return m != null && m.header?.title == 'Remote Feature Work';
            });
          }, _RealHttpOverrides());
          return (hub: hub, desktopA: desktopA, desktopB: desktopB);
        });
        final hub = setup!.hub;
        final desktopA = setup.desktopA;
        final desktopB = setup.desktopB;
        addTearDown(() async {
          await tester.runAsync(() async {
            await desktopB.dispose();
            await desktopA.dispose();
            await hub.close();
          });
        });

        final nodeA = desktopB.relayService.remoteNodes.first;
        final remoteSess = nodeA.sessions.first;
        final remoteController = desktopB.relayService.mirrorControllerFor(
          nodeA.nodeId,
          remoteSess.id,
        );
        final composerController = TextEditingController();
        final composerFocusNode = FocusNode();
        addTearDown(() {
          composerController.dispose();
          composerFocusNode.dispose();
        });
        String? clickedSessionId;

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildPolyglotTheme(
              brightness: Brightness.light,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: Row(
                children: [
                  SidebarPanel(
                    isOpen: true,
                    sessionManager: desktopB.sessionManager,
                    workspaceService: desktopB.workspaceService,
                    hubRelayService: desktopB.relayService,
                    selectedRemoteSession: (
                      nodeId: nodeA.nodeId,
                      sessionId: remoteSess.id,
                    ),
                    onSelectRemoteSession: (_, sid) => clickedSessionId = sid,
                    onNewSession: () {},
                    onSelectSession: (_) {},
                    onCloseSession: (_) {},
                    onOpenSettings: () {},
                  ),
                  Expanded(
                    child: TranscriptView(
                      controller: remoteController,
                      composerController: composerController,
                      composerFocusNode: composerFocusNode,
                      recentWorkspaces: const [],
                      onOpenLog: () {},
                      onOpenDiffInReview: (_) {},
                      onRetryConnect: () {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Remote project & remote session both appear first-class in Sidebar with origin badge.
        expect(find.text('alpha-repo'), findsAtLeastNWidgets(1));
        expect(find.text('Remote Feature Work'), findsOneWidget);
        expect(find.text('Mac Studio A'), findsAtLeastNWidgets(1));

        await tester.tap(find.text('Remote Feature Work'));
        await tester.pump();
        expect(clickedSessionId, remoteSess.id);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'EmptyStateView Deep Space uplink mode & mixed-device prompt attribution',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final setup = await tester.runAsync(() async {
          final hub = await _InProcessRelayHub.start();
          final desktopA = await _DesktopHarness.create(label: 'ux_a_');
          final desktopB = await _DesktopHarness.create(label: 'ux_b_');
          await HttpOverrides.runWithHttpOverrides(() async {
            final projDir = Directory(
              p.join(desktopA.tmpDir.path, 'patrol-bot'),
            )..createSync(recursive: true);
            await desktopA.workspaceService.addProjectFolder(projDir.path);
            final sessA = desktopA.sessionManager.createSession(
              profile: AgentPresets.agy(),
              workspacePath: projDir.path,
              initialTitle: 'Patrol Check',
            );
            await desktopA.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'Mac mini',
            );
            await desktopB.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'MacBook Pro',
            );
            await _waitUntil(() => desktopB.relayService.remoteNodes.isNotEmpty);
            final nodeA = desktopB.relayService.remoteNodes.first;
            desktopB.relayService.subscribeRemoteSession(
              nodeA.nodeId,
              sessA.state.id,
            );
            await sessA.sendPrompt('local check from mini');
            desktopB.relayService.sendRemotePrompt(
              nodeId: nodeA.nodeId,
              sessionId: sessA.state.id,
              prompt: 'remote check from macbook',
            );
            await _waitUntil(() {
              final m = desktopB.relayService.mirrorFor(
                nodeA.nodeId,
                sessA.state.id,
              );
              return m != null &&
                  m.entries
                          .where((e) => e.type == 'user_prompt')
                          .length >=
                      2;
            });
          }, _RealHttpOverrides());
          return (hub: hub, desktopA: desktopA, desktopB: desktopB);
        });
        addTearDown(() async {
          await tester.runAsync(() async {
            await setup!.desktopB.dispose();
            await setup.desktopA.dispose();
            await setup.hub.close();
          });
        });

        final nodeA = setup!.desktopB.relayService.remoteNodes.first;
        final remoteSess = nodeA.sessions.first;
        final remoteController = setup.desktopB.relayService
            .mirrorControllerFor(nodeA.nodeId, remoteSess.id);
        final composerController = TextEditingController();
        final composerFocusNode = FocusNode();
        addTearDown(() {
          composerController.dispose();
          composerFocusNode.dispose();
        });

        // 1. Mixed-device prompts show both sender device names in TranscriptView.
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildPolyglotTheme(
              brightness: Brightness.light,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: TranscriptView(
                controller: remoteController,
                composerController: composerController,
                composerFocusNode: composerFocusNode,
                recentWorkspaces: const [],
                hostDeviceName: nodeA.name,
                onOpenLog: () {},
                onOpenDiffInReview: (_) {},
                onRetryConnect: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Mac mini'), findsAtLeastNWidgets(1));
        expect(find.text('MacBook Pro'), findsAtLeastNWidgets(1));

        // 2. EmptyStateView switches into Deep Space Telemetry uplink mode.
        String? selectedNode = nodeA.nodeId;
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: StatefulBuilder(
              builder: (context, setLocalState) => Scaffold(
                body: EmptyStateView(
                  composerController: composerController,
                  composerFocusNode: composerFocusNode,
                  agentRegistry: setup.desktopB.agentRegistry,
                  selectedAgentId: 'agy',
                  selectedModelId: null,
                  selectedThoughtLevel: null,
                  selectedModeId: null,
                  workspacePath: '',
                  recentWorkspaces: const [],
                  remoteNodes: [nodeA],
                  selectedRemoteNodeId: selectedNode,
                  remoteWorkspacePath: nodeA.projects.first.rootPath,
                  onSelectRemoteTarget: (id, {workspacePath}) =>
                      setLocalState(() => selectedNode = id),
                  onSelectWorkspace: (_) {},
                  onSelectModel: (_) {},
                  onSwitchProviderModel: (_, _) {},
                  onSelectThoughtLevel: (_) {},
                  onSelectMode: (_) {},
                  onSubmitPrompt: (_, _) {},
                  onOpenSettings: () {},
                  onOpenAgentsSettings: () {},
                  onAddCustomAgent: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('composer-remote-uplink-pill')),
          findsOneWidget,
        );
        expect(find.text('patrol-bot'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('composer-remote-uplink-exit')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('composer-remote-uplink-pill')),
          findsNothing,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '100 remote devices collapse cleanly across Hero strip, RemoteNodesDialog search, and disable local ! shell in remote mode',
      (tester) async {
        final harness = await tester.runAsync(
          () => _DesktopHarness.create(label: 'scale100_'),
        );
        addTearDown(() => tester.runAsync(() => harness!.dispose()));

        final manyNodes = List<HubNodeInfo>.generate(
          100,
          (i) {
            final numStr = (i + 1).toString().padLeft(3, '0');
            return HubNodeInfo(
              nodeId: 'dev_node_$numStr',
              deviceId: 'dev_node_$numStr',
              name: i == 72 ? 'gpu-node-073' : 'fleet-box-$numStr',
              kind: 'desktop',
              platform: i.isEven ? 'linux' : 'macos',
              arch: 'arm64',
              online: i < 95,
              projects: [
                HubRemoteProject(
                  id: 'proj_$numStr',
                  rootPath: '/srv/work/repo-$numStr',
                  displayName: 'repo-$numStr',
                ),
              ],
            );
          },
          growable: false,
        );

        final composerController = TextEditingController();
        final composerFocusNode = FocusNode();
        addTearDown(composerController.dispose);
        addTearDown(composerFocusNode.dispose);

        String? selectedNode;
        var localShellInvocations = 0;

        tester.view.physicalSize = const Size(1280, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: StatefulBuilder(
              builder: (context, setLocalState) => Scaffold(
                body: EmptyStateView(
                  composerController: composerController,
                  composerFocusNode: composerFocusNode,
                  agentRegistry: harness!.agentRegistry,
                  selectedAgentId: 'agy',
                  selectedModelId: null,
                  selectedThoughtLevel: null,
                  selectedModeId: null,
                  workspacePath: '',
                  recentWorkspaces: const [],
                  remoteNodes: manyNodes,
                  selectedRemoteNodeId: selectedNode,
                  onSelectRemoteTarget: (id, {workspacePath}) =>
                      setLocalState(() => selectedNode = id),
                  onSelectWorkspace: (_) {},
                  onSelectModel: (_) {},
                  onSwitchProviderModel: (_, _) {},
                  onSelectThoughtLevel: (_) {},
                  onSelectMode: (_) {},
                  onSubmitPrompt: (_, _) {},
                  onRunShellCommand: (cmd, {required sharedWithAgent}) {
                    localShellInvocations += 1;
                  },
                  onOpenSettings: () {},
                  onOpenAgentsSettings: () {},
                  onAddCustomAgent: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Hero strip collapses 100 devices to top 3 + "+97 台" overflow pill.
        expect(
          find.byKey(const ValueKey<String>('hero-more-devices-pill')),
          findsOneWidget,
        );
        expect(find.text('+97 台'), findsOneWidget);
        expect(find.text('gpu-node-073'), findsNothing);

        // Open searchable RemoteNodesDialog, search for device #73, and select.
        await tester.tap(
          find.byKey(const ValueKey<String>('hero-more-devices-pill')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('remote-nodes-dialog')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey<String>('remote-nodes-dialog-search')),
          '073',
        );
        await tester.pumpAndSettle();
        expect(find.text('gpu-node-073'), findsOneWidget);

        await tester.tap(find.text('gpu-node-073'));
        await tester.pumpAndSettle();

        expect(selectedNode, 'dev_node_073');
        // Pill shows node name cleanly without any "深空" copy.
        expect(
          find.byKey(const ValueKey<String>('composer-remote-uplink-pill')),
          findsOneWidget,
        );
        expect(find.textContaining('深空'), findsNothing);
        expect(find.text('gpu-node-073'), findsAtLeastNWidgets(1));

        // Typing `!pwd` in remote Hero mode must NOT trigger local shell mode.
        composerController.text = '!pwd';
        await tester.pumpAndSettle();
        expect(localShellInvocations, 0);

        // Sorting places selected node first, online before offline.
        final sorted = sortRemoteNodesForDisplay(
          manyNodes,
          selectedNodeId: 'dev_node_073',
        );
        expect(sorted.first.nodeId, 'dev_node_073');
        expect(sorted.last.online, isFalse);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
