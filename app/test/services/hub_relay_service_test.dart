import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/desktop_window.dart';
import 'package:polyglot/infra/file_preview_loader.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/polyglot_local_api_server.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/hub_relay_service.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/relay/relay_mirror_store.dart';
import 'package:polyglot/services/shell_assistant_service.dart';
import 'package:polyglot/services/skills_registry.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/session/user_question.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_overlays.dart';
import 'package:polyglot/ui/features/empty/empty_state_view.dart';
import 'package:polyglot/ui/features/preview/file_preview_pane.dart';
import 'package:polyglot/ui/features/preview/preview_plugin.dart';
import 'package:polyglot/ui/features/review/review_tab.dart';
import 'package:polyglot/ui/features/settings/relay_settings_tab.dart';
import 'package:polyglot/ui/features/settings/settings_dialog.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
import 'package:polyglot/ui/shell/remote_nodes_dialog.dart';
import 'package:polyglot/ui/shell/sidebar_panel.dart';

import '../helpers/fake_acpd_engine_bridge.dart';

/// Restores real `dart:io` loopback sockets when `testWidgets` is present in
/// the same test file (Flutter's `TestWidgetsFlutterBinding` intercepts all
/// `HttpClient` calls with HTTP 400 by default).
final class _RealHttpOverrides extends HttpOverrides {}

final class _LocalShellProcessRunner implements ProcessRunner {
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
    if (arguments.length >= 2 &&
        (arguments.first == '/c' || arguments.first == '-c')) {
      return const IoProcessRunner().start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
      );
    }
    throw UnsupportedError('Pure-Dart ACP subprocess spawn is retired');
  }
}

String _extractRelayWirePrompt(Map<String, Object?> payload) {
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

final class _DesktopHarness {
  _DesktopHarness._({
    required this.tmpDir,
    required this.settingsService,
    required this.database,
    required this.workspaceService,
    required this.processRunner,
    required this.fakeEngine,
    required this.receivedPrompts,
    required this.getResolvedPermissionOptionId,
    required this.agentRegistry,
    required this.eventBus,
    required this.logBuffer,
    required this.sessionManager,
    required this.localApiService,
    required this.shellAssistant,
    required this.skillsRegistry,
    required this.relayService,
  });

  static Future<_DesktopHarness> create({
    required String label,
    bool requirePermissionOnPrompt = false,
    Duration heartbeatInterval = const Duration(seconds: 25),
    Duration heartbeatTimeout = const Duration(seconds: 12),
    Duration initialReconnectDelay = const Duration(seconds: 2),
    Duration maxReconnectDelay = const Duration(seconds: 30),
    bool autoReconnect = true,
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
    final runner = _LocalShellProcessRunner();
    final receivedPrompts = <String>[];
    String? resolvedPermissionOptionId;
    var entrySeq = 0;
    final fakeEngine = FakeAcpdEngineBridge(
      autoEchoPrompt: false,
      onPrompt: (eng, sess, payload, corrId) async {
        final wireText = _extractRelayWirePrompt(payload);
        final displayText = (payload['prompt'] as String?) ?? wireText;
        receivedPrompts.add(wireText);
        final userEntry = <String, Object?>{
          'id': '${sess.id}-u-${++entrySeq}',
          'type': 'user_prompt',
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'text': displayText,
          if (payload['invokedSkillLabel'] is String)
            'invokedSkillLabel': payload['invokedSkillLabel'],
          if (payload['compatNotice'] is String)
            'compatNotice': payload['compatNotice'],
          if (payload['senderDeviceName'] is String)
            'senderDeviceName': payload['senderDeviceName'],
          if (payload['sourceSessionId'] is String)
            'sourceSessionId': payload['sourceSessionId'],
          if (payload['sourceSessionTitle'] is String)
            'sourceSessionTitle': payload['sourceSessionTitle'],
          if (payload['delegationDepth'] is num)
            'delegationDepth': (payload['delegationDepth']! as num).toInt(),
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
        if (requirePermissionOnPrompt && resolvedPermissionOptionId == null) {
          unawaited(
            eng
                .requestApproval(
                  sessionId: sess.id,
                  kind: 'permission',
                  permission: const <String, Object?>{
                    'toolCallId': 'tc-1',
                    'toolName': 'run_command',
                    'title': 'Run unit tests',
                    'kind': 'execute',
                    'commandPreview': 'flutter test',
                    'options': <Map<String, Object?>>[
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
                )
                .then((outcome) {
                  resolvedPermissionOptionId = outcome['optionId'] as String?;
                  eng.completeTurn(
                    sess,
                    assistantText:
                        'Approved ($resolvedPermissionOptionId) and replied to: $wireText',
                  );
                }),
          );
        } else {
          await Future<void>.delayed(Duration.zero);
          eng.completeTurn(
            sess,
            assistantText: 'Echo from remote node: $wireText',
          );
        }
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
      heartbeatInterval: heartbeatInterval,
      heartbeatTimeout: heartbeatTimeout,
      initialReconnectDelay: initialReconnectDelay,
      maxReconnectDelay: maxReconnectDelay,
      autoReconnect: autoReconnect,
    );
    relayService.attachSessionManager();

    return _DesktopHarness._(
      tmpDir: tmpDir,
      settingsService: settingsService,
      database: db,
      workspaceService: workspaceService,
      processRunner: runner,
      fakeEngine: fakeEngine,
      receivedPrompts: receivedPrompts,
      getResolvedPermissionOptionId: () => resolvedPermissionOptionId,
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
  final SettingsService settingsService;
  final PolyglotDatabase database;
  final WorkspaceService workspaceService;
  final _LocalShellProcessRunner processRunner;
  final FakeAcpdEngineBridge fakeEngine;
  final List<String> receivedPrompts;
  final String? Function() getResolvedPermissionOptionId;
  String? get resolvedPermissionOptionId => getResolvedPermissionOptionId();
  final AgentRegistry agentRegistry;
  final AgentStateEventBus eventBus;
  final LogBuffer logBuffer;
  final SessionManager sessionManager;
  final PolyglotLocalApiService localApiService;
  final ShellAssistantService shellAssistant;
  final SkillsRegistry skillsRegistry;
  final HubRelayService relayService;

  Future<void> dispose() async {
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
  final Map<String, String> _pendingRpcWaiters = <String, String>{};
  int _deviceSeq = 0;
  int heartbeatCount = 0;
  int wsConnectCount = 0;
  bool suppressHeartbeatAck = false;
  final List<Map<String, Object?>> inventoryPayloads = <Map<String, Object?>>[];
  final List<Map<String, Object?>> approvalRequestedPayloads =
      <Map<String, Object?>>[];

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> dropClientSocket(String deviceId) async {
    final ws = _socketsByDeviceId[deviceId];
    if (ws != null) {
      await ws.close(WebSocketStatus.goingAway, 'simulated idle drop');
    }
  }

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
          _writeJson(
            req.response,
            HttpStatus.unauthorized,
            const <String, Object?>{
              'ok': false,
              'error': 'invalid or expired pairing code',
            },
          );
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

      final authHeader =
          req.headers.value(HttpHeaders.authorizationHeader) ?? '';
      final token = authHeader.startsWith('Bearer ')
          ? authHeader.substring(7).trim()
          : '';
      final device = _tokens[token];
      if (device == null) {
        _writeJson(
          req.response,
          HttpStatus.unauthorized,
          const <String, Object?>{'ok': false, 'error': 'Unauthorized'},
        );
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
        wsConnectCount++;
        _socketsByDeviceId[device.id] = ws;
        ws.listen(
          (raw) => _handleFrame(device, ws, raw as String),
          onDone: () {
            if (identical(_socketsByDeviceId[device.id], ws)) {
              _socketsByDeviceId.remove(device.id);
              _nodesById.remove(device.id);
            }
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

  void _handleFrame(
    ({String id, String name}) device,
    WebSocket ws,
    String raw,
  ) {
    final env = (jsonDecode(raw) as Map<Object?, Object?>)
        .cast<String, Object?>();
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
              payload: const <String, Object?>{
                'ok': true,
                'detail': 'registered',
              },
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
      case HubMessageType.nodeInventory:
        inventoryPayloads.add(payload);
        final nodeId =
            (payload['nodeId'] as String?) ??
            (env['nodeId'] as String?) ??
            device.id;
        final existing = _nodesById[nodeId];
        if (existing != null) {
          if (payload['projects'] != null) {
            existing['projects'] = payload['projects'];
          }
          if (payload['sessions'] != null) {
            existing['sessions'] = payload['sessions'];
          }
          if (payload['agents'] != null) {
            existing['agents'] = payload['agents'];
          }
        }
      case HubMessageType.nodeHeartbeat:
        heartbeatCount++;
        if (!suppressHeartbeatAck) {
          final nodeId =
              (payload['nodeId'] as String?) ??
              (env['nodeId'] as String?) ??
              device.id;
          _safeSend(
            ws,
            jsonEncode(
              HubEnvelope(
                type: HubMessageType.nodeHeartbeat,
                nodeId: nodeId,
                correlationId: env['id'] as String?,
                payload: <String, Object?>{
                  'nodeId': nodeId,
                  'status': payload['status'] ?? 'online',
                },
              ).toJson(),
            ),
          );
        }
      case HubMessageType.sessionSubscribe:
        final nodeId =
            (payload['nodeId'] as String?) ?? (env['nodeId'] as String?) ?? '';
        final sessionId = (payload['sessionId'] as String?) ?? '';
        _subsBySession
            .putIfAbsent('$nodeId::$sessionId', () => <String>{})
            .add(device.id);
        _safeSend(_socketsByDeviceId[nodeId], raw);
      case HubMessageType.sessionSnapshot ||
          HubMessageType.sessionDelta ||
          HubMessageType.approvalRequested:
        if (type == HubMessageType.approvalRequested) {
          approvalRequestedPayloads.add(Map<String, Object?>.of(payload));
        }
        final nodeId =
            (env['nodeId'] as String?) ??
            (payload['nodeId'] as String?) ??
            device.id;
        final sessionId =
            (payload['sessionId'] as String?) ??
            ((payload['header'] as Map?)?['id'] as String?) ??
            '';
        final subs = _subsBySession['$nodeId::$sessionId'] ?? const <String>{};
        for (final subId in subs) {
          if (subId != device.id) {
            _safeSend(_socketsByDeviceId[subId], raw);
          }
        }
      case HubMessageType.promptSend || HubMessageType.promptCancel:
        final nodeId =
            (payload['nodeId'] as String?) ?? (env['nodeId'] as String?) ?? '';
        _safeSend(_socketsByDeviceId[nodeId], raw);
      case HubMessageType.approvalDecide:
        final nodeId =
            (payload['nodeId'] as String?) ?? (env['nodeId'] as String?) ?? '';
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
            (payload['targetNodeId'] as String?) ??
            (env['nodeId'] as String?) ??
            '';
        _safeSend(_socketsByDeviceId[targetNodeId], raw);
      case HubMessageType.sendToSessionResult:
        final targetNodeId = (env['nodeId'] as String?) ?? '';
        _safeSend(_socketsByDeviceId[targetNodeId], raw);
      case HubMessageType.sessionSwitchProvider ||
          HubMessageType.promptQueueControl ||
          HubMessageType.sessionShell ||
          HubMessageType.shellHighlight ||
          HubMessageType.shellComplete ||
          HubMessageType.nodeSkillsList ||
          HubMessageType.nodeFileRead ||
          HubMessageType.nodeFileWrite ||
          HubMessageType.nodeMcpCall:
        final targetNodeId =
            (payload['nodeId'] as String?) ?? (env['nodeId'] as String?) ?? '';
        final reqId = env['id'] as String?;
        if (reqId != null && reqId.isNotEmpty) {
          _pendingRpcWaiters[reqId] = device.id;
        }
        final fwd = Map<String, Object?>.of(env)..['correlationId'] = reqId;
        _safeSend(_socketsByDeviceId[targetNodeId], jsonEncode(fwd));
      case HubMessageType.ack || HubMessageType.error:
        final corr = env['correlationId'] as String?;
        if (corr != null) {
          final waiterDeviceId = _pendingRpcWaiters.remove(corr);
          if (waiterDeviceId != null) {
            _safeSend(_socketsByDeviceId[waiterDeviceId], raw);
          }
        }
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
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw TimeoutException(
    'Condition not met within $timeout${reason != null ? ': $reason' : ''}',
  );
}

Future<Map<String, Object?>> _mcpRpc(
  PolyglotLocalApiServer server, {
  required String method,
  Map<String, Object?> params = const <String, Object?>{},
  int id = 1,
}) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse('${server.baseUrl}/mcp'));
    req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    req.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer ${server.authToken}',
    );
    req.write(
      jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    final resp = await req.close();
    final raw = await utf8.decoder.bind(resp).join();
    expect(resp.statusCode, HttpStatus.ok, reason: 'MCP response: $raw');
    return (jsonDecode(raw) as Map<Object?, Object?>).cast<String, Object?>();
  } finally {
    client.close(force: true);
  }
}

Map<String, Object?> _decodeMcpToolResult(Map<String, Object?> rpcResp) {
  final result = (rpcResp['result'] as Map<Object?, Object?>)
      .cast<String, Object?>();
  final structured = result['structuredContent'];
  if (structured is Map<Object?, Object?>) {
    return structured.cast<String, Object?>();
  }
  final content = result['content'] as List<Object?>;
  final first = (content.first as Map<Object?, Object?>)
      .cast<String, Object?>();
  return (jsonDecode(first['text']! as String) as Map<Object?, Object?>)
      .cast<String, Object?>();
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
  unawaited(proc.stderr.drain<void>());
  proc.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((
    line,
  ) {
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
    test(
      'pairs two desktops, streams snapshot/deltas, forwards prompts, and arbitrates approvals',
      () => HttpOverrides.runWithHttpOverrides(() async {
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

        expect(desktopA.resolvedPermissionOptionId, 'allow_once');
      }, _RealHttpOverrides()),
    );
  });

  group('Real polyglot-server Go binary C2C E2E', () {
    final serverBin = Platform.environment['POLYGLOT_SERVER_BIN'] ?? '';
    test(
      'full C2C roundtrip through compiled polyglot-server (pair, register, subscribe, prompt, single-winner approval, send_to_session)',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final dataDir = Directory.systemTemp.createTempSync(
          'polyglot_srv_e2e_',
        );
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
        expect(
          desktopA.relayService.isConnected,
          isTrue,
          reason:
              'desktopA not connected: state=${desktopA.relayService.connectionState} err=${desktopA.relayService.lastError}',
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
        expect(
          desktopB.relayService.isConnected,
          isTrue,
          reason:
              'desktopB not connected: state=${desktopB.relayService.connectionState} err=${desktopB.relayService.lastError}',
        );

        await _waitUntil(
          () => desktopB.relayService.remoteNodes.isNotEmpty,
          reason: 'desktopB.remoteNodes.isNotEmpty',
        );
        final nodeA = desktopB.relayService.remoteNodes.first;
        expect(nodeA.name, 'MacBook Pro A');
        expect(nodeA.sessions.any((s) => s.id == sessionA.state.id), isTrue);

        // 3. Subscribe + remote prompt + single-winner remote approval + delta stream.
        desktopB.relayService.subscribeRemoteSession(
          nodeA.nodeId,
          sessionA.state.id,
        );
        await _waitUntil(() {
          final m = desktopB.relayService.mirrorFor(
            nodeA.nodeId,
            sessionA.state.id,
          );
          return m != null && m.header?.title == 'Real Server Session';
        }, reason: 'mirror header Real Server Session');

        desktopB.relayService.sendRemotePrompt(
          nodeId: nodeA.nodeId,
          sessionId: sessionA.state.id,
          prompt: 'Verify real Go Hub relay',
        );
        await _waitUntil(() {
          final m = desktopB.relayService.mirrorFor(
            nodeA.nodeId,
            sessionA.state.id,
          );
          return m != null && m.pendingApprovals.isNotEmpty;
        }, reason: 'mirror pendingApprovals non-empty');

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
          final m = desktopB.relayService.mirrorFor(
            nodeA.nodeId,
            sessionA.state.id,
          );
          return m != null &&
              m.pendingApprovals.isEmpty &&
              m.entries.any(
                (e) =>
                    e.type == 'assistant_message' &&
                    e.text.contains('Verify real Go Hub relay'),
              );
        }, reason: 'mirror approval resolved + assistant reply');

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

        // Verify live remote title synchronization from untitled session -> first prompt auto-title.
        final untitledRemote = await desktopB.relayService.createRemoteSession(
          nodeId: nodeA.nodeId,
        );
        desktopB.relayService.subscribeRemoteSession(
          nodeA.nodeId,
          untitledRemote.id,
        );
        final untitledMirrorCtrl = desktopB.relayService.mirrorControllerFor(
          nodeA.nodeId,
          untitledRemote.id,
        );
        desktopB.relayService.sendRemotePrompt(
          nodeId: nodeA.nodeId,
          sessionId: untitledRemote.id,
          prompt: 'Inspect docs/report.md summary',
        );
        await _waitUntil(() {
          final m = desktopB.relayService.mirrorFor(
            nodeA.nodeId,
            untitledRemote.id,
          );
          final title = m?.header?.title ?? '';
          return title.contains('Inspect docs/report.md');
        }, reason: 'untitledRemote title synced');
        expect(
          untitledMirrorCtrl.state.title,
          contains('Inspect docs/report.md'),
        );
        expect(
          desktopB.relayService
              .nodeById(nodeA.nodeId)!
              .sessions
              .firstWhere((s) => s.id == untitledRemote.id)
              .title,
          contains('Inspect docs/report.md'),
        );

        // 4. Remote shell L1+L2, on-demand remote skills discovery, and remote file preview read/write over real Go server.
        final skillDir = Directory(
          p.join(desktopA.tmpDir.path, '.agents', 'skills', 'remote-deploy'),
        )..createSync(recursive: true);
        File(p.join(skillDir.path, 'SKILL.md')).writeAsStringSync(
          '---\nname: Remote Deploy\ndescription: Deploy remote service\nargument-hint: <env>\n---\nRun deploy for \$ARGUMENTS on remote host.\n',
        );
        final sampleCodeFile = File(p.join(desktopA.tmpDir.path, 'hello.dart'))
          ..writeAsStringSync('void main() => print("v1");\n');
        // Minimal valid 1x1 PNG
        final pngBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
        );
        File(p.join(desktopA.tmpDir.path, 'shot.png'))
            .writeAsBytesSync(pngBytes);

        // Remote shell L1 execution + L2 highlight/complete
        await desktopB.relayService.runRemoteShellCommand(
          nodeId: nodeA.nodeId,
          sessionId: sessionA.state.id,
          command: 'echo POLYGLOT_REMOTE_SHELL_OK',
          sharedWithAgent: true,
        );
        await _waitUntil(() {
          final m = desktopB.relayService.mirrorFor(
            nodeA.nodeId,
            sessionA.state.id,
          );
          if (m == null) return false;
          return m.entries.any(
            (e) =>
                e.type == 'local_shell' &&
                !e.isRunning &&
                e.exitCode == 0 &&
                (e.stdout.contains('POLYGLOT_REMOTE_SHELL_OK') ||
                    (e.output ?? '').contains('POLYGLOT_REMOTE_SHELL_OK')),
          );
        });
        final remoteAssistant = desktopB.relayService.remoteShellAssistantFor(
          nodeA.nodeId,
        );
        final hl = await desktopB.relayService.highlightRemoteShell(
          nodeId: nodeA.nodeId,
          command: 'echo hi',
          workspacePath: desktopA.tmpDir.path,
        );
        expect(hl.platform, isNotEmpty);
        expect(hl.shellName, isNotEmpty);
        final comp = await remoteAssistant.complete(
          'cat hel',
          cursorOffset: 7,
          cwd: desktopA.tmpDir.path,
        );
        expect(comp.items.any((i) => i.label.contains('hello.dart')), isTrue);

        // On-demand remote skills discovery (metadata only, zero body transfer)
        final skillsSnap = await desktopB.relayService.listRemoteSkills(
          nodeId: nodeA.nodeId,
          workspacePath: desktopA.tmpDir.path,
          agentId: 'agy',
        );
        final remoteSkill = skillsSnap.skills.firstWhere(
          (s) => s.slug == 'remote-deploy',
        );
        expect(remoteSkill.body, isEmpty);
        expect(remoteSkill.description, contains('Deploy remote service'));

        // Remote file preview read (code + binary PNG) & remote save write
        final readCode = await desktopB.relayService.readRemoteFile(
          nodeId: nodeA.nodeId,
          path: 'hello.dart',
          workspacePath: desktopA.tmpDir.path,
        );
        expect(readCode.exists, isTrue);
        expect(readCode.text, contains('print("v1")'));

        final readPng = await desktopB.relayService.readRemoteFile(
          nodeId: nodeA.nodeId,
          path: 'shot.png',
          workspacePath: desktopA.tmpDir.path,
        );
        expect(readPng.exists, isTrue);
        expect(readPng.isBinary, isTrue);
        expect(readPng.mimeType, 'image/png');
        expect(base64Decode(readPng.base64Bytes!), pngBytes);

        await desktopB.relayService.writeRemoteFile(
          nodeId: nodeA.nodeId,
          path: 'hello.dart',
          workspacePath: desktopA.tmpDir.path,
          text: 'void main() => print("v2-remote");\n',
        );
        expect(sampleCodeFile.readAsStringSync(), contains('v2-remote'));

        // Cross-device Polyglot MCP forwarding over real polyglot-server (`node.mcp.call`)
        final mcpServerB = PolyglotLocalApiServer(
          delegate: desktopB.localApiService,
        );
        mcpServerB.attachRemoteMcpBridge(
          onForwardRemoteMcpTool: desktopB.relayService.callRemoteMcpTool,
          onListRemoteNodes: desktopB.relayService.describeNodesForMcp,
          getLocalNodeId: () => desktopB.relayService.localNodeId,
        );
        await mcpServerB.ensureStarted();
        addTearDown(mcpServerB.close);

        final listResp = await _mcpRpc(mcpServerB, method: 'tools/list');
        final tools =
            ((listResp['result'] as Map<Object?, Object?>)['tools']
                    as List<Object?>)
                .cast<Map<Object?, Object?>>();
        expect(tools.any((t) => t['name'] == 'polyglot_list_nodes'), isTrue);
        final readTool = tools.firstWhere(
          (t) => t['name'] == 'polyglot_read_session',
        );
        final readProps =
            ((readTool['inputSchema'] as Map<Object?, Object?>)['properties']
                    as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(readProps.containsKey('nodeId'), isTrue);

        final nodesRes = _decodeMcpToolResult(
          await _mcpRpc(
            mcpServerB,
            method: 'tools/call',
            params: const <String, Object?>{
              'name': 'polyglot_list_nodes',
              'arguments': <String, Object?>{},
            },
          ),
        );
        expect(nodesRes['connected'], isTrue);
        final advertisedNodes = (nodesRes['nodes'] as List<Object?>)
            .cast<Map<Object?, Object?>>();
        expect(advertisedNodes.any((n) => n['nodeId'] == nodeA.nodeId), isTrue);

        final remoteReadRes = _decodeMcpToolResult(
          await _mcpRpc(
            mcpServerB,
            method: 'tools/call',
            params: <String, Object?>{
              'name': 'polyglot_read_session',
              'arguments': <String, Object?>{
                'id': sessionA.state.id,
                'nodeId': nodeA.nodeId,
              },
            },
          ),
        );
        expect(remoteReadRes['ok'], isTrue);
        expect(jsonEncode(remoteReadRes), contains('Verify real Go Hub relay'));

        final remoteProjDir = p.join(desktopA.tmpDir.path, 'mcp-remote-proj');
        final addProjRes = _decodeMcpToolResult(
          await _mcpRpc(
            mcpServerB,
            method: 'tools/call',
            params: <String, Object?>{
              'name': 'polyglot_add_project',
              'arguments': <String, Object?>{
                'path': remoteProjDir,
                'createIfMissing': true,
                'nodeId': nodeA.nodeId,
              },
            },
          ),
        );
        expect(addProjRes['ok'], isTrue);
        expect(Directory(remoteProjDir).existsSync(), isTrue);

        final createSessRes = _decodeMcpToolResult(
          await _mcpRpc(
            mcpServerB,
            method: 'tools/call',
            params: <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'workspacePath': remoteProjDir,
                'title': 'MCP Remote Created',
                'nodeId': nodeA.nodeId,
              },
            },
          ),
        );
        expect(createSessRes['ok'], isTrue);
        final createdRemoteSess =
            (createSessRes['session'] as Map<Object?, Object?>)
                .cast<String, Object?>();
        final createdRemoteSessId = createdRemoteSess['id']! as String;
        expect(
          desktopA.sessionManager.sessionById(createdRemoteSessId),
          isNotNull,
        );

        final sendRes = _decodeMcpToolResult(
          await _mcpRpc(
            mcpServerB,
            method: 'tools/call',
            params: <String, Object?>{
              'name': 'polyglot_send_to_session',
              'arguments': <String, Object?>{
                'sessionId': sessionA.state.id,
                'prompt': 'Cross-device MCP dispatch via Go Hub',
                'waitForTurn': true,
                'nodeId': nodeA.nodeId,
              },
            },
          ),
        );
        expect(sendRes['ok'], isTrue);
        expect(
          jsonEncode(sendRes),
          contains('Cross-device MCP dispatch via Go Hub'),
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

            await _waitUntil(
              () => desktopB.relayService.remoteNodes.isNotEmpty,
            );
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
            await _waitUntil(
              () => desktopB.relayService.remoteNodes.isNotEmpty,
            );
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
                  m.entries.where((e) => e.type == 'user_prompt').length >= 2 &&
                  m.entries.where((e) => e.type == 'assistant_message').length >=
                      2 &&
                  m.header?.status == 'idle';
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

        final manyNodes = List<HubNodeInfo>.generate(100, (i) {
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
        }, growable: false);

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

    testWidgets(
      'FilePreviewPane renders remote Markdown (with embedded remote image), Code, PNG, and SVG over HubRelayService',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final setup = await tester.runAsync(() async {
          final hub = await _InProcessRelayHub.start();
          final desktopA = await _DesktopHarness.create(label: 'prev_a_');
          final desktopB = await _DesktopHarness.create(label: 'prev_b_');
          await HttpOverrides.runWithHttpOverrides(() async {
            final docsDir = Directory(p.join(desktopA.tmpDir.path, 'docs'))
              ..createSync(recursive: true);
            File(p.join(docsDir.path, 'report.md'))
                .writeAsStringSync('# Remote Report\n\n![Shot](./shot.png)\n');
            File(p.join(docsDir.path, 'shot.png')).writeAsBytesSync(
              base64Decode(
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
              ),
            );
            File(p.join(docsDir.path, 'icon.svg')).writeAsStringSync(
              '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24"><circle cx="12" cy="12" r="10" fill="#38BDF8"/></svg>',
            );
            File(p.join(docsDir.path, 'sample.dart'))
                .writeAsStringSync('String greet() => "remote dart file";\n');

            await desktopA.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'Remote Studio',
            );
            await desktopB.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'Local Laptop',
            );
            await _waitUntil(
              () => desktopB.relayService.remoteNodes.isNotEmpty,
            );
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
        final remoteWs = setup.desktopA.tmpDir.path;

        // 1. Remote Markdown preview with embedded remote image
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
              body: FilePreviewPane(
                request: FilePreviewRequest(
                  path: 'docs/report.md',
                  workspacePath: remoteWs,
                  remoteNodeId: nodeA.nodeId,
                  remoteNodeName: nodeA.name,
                ),
                remoteFileReader:
                    (
                      nodeId,
                      path, {
                      workspacePath,
                      mimeTypeOverride,
                      diffOldTextOverride,
                      forceRefresh = false,
                    }) => setup.desktopB.relayService.readRemoteFilePayload(
                      nodeId: nodeId,
                      path: path,
                      workspacePath: workspacePath,
                      mimeTypeOverride: mimeTypeOverride,
                      diffOldTextOverride: diffOldTextOverride,
                      forceRefresh: forceRefresh,
                    ),
                remoteFileWriter: (nodeId, path, text, {workspacePath}) =>
                    setup.desktopB.relayService.writeRemoteFile(
                      nodeId: nodeId,
                      path: path,
                      text: text,
                      workspacePath: workspacePath,
                    ),
                onOpenFileLink: (_) {},
                onOpenImageLightbox: (_, {bytes, displayName}) {},
              ),
            ),
          ),
        );
        Future<void> pumpRemotePreview() async {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 250)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 150)),
          );
          await tester.pump();
        }

        await pumpRemotePreview();
        expect(find.text('Remote Studio'), findsOneWidget);
        expect(find.textContaining('Remote Report'), findsAtLeastNWidgets(1));

        // 2. Remote PNG image preview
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
              body: FilePreviewPane(
                request: FilePreviewRequest(
                  path: 'docs/shot.png',
                  workspacePath: remoteWs,
                  remoteNodeId: nodeA.nodeId,
                  remoteNodeName: nodeA.name,
                ),
                remoteFileReader:
                    (
                      nodeId,
                      path, {
                      workspacePath,
                      mimeTypeOverride,
                      diffOldTextOverride,
                      forceRefresh = false,
                    }) => setup.desktopB.relayService.readRemoteFilePayload(
                      nodeId: nodeId,
                      path: path,
                      workspacePath: workspacePath,
                      mimeTypeOverride: mimeTypeOverride,
                      diffOldTextOverride: diffOldTextOverride,
                      forceRefresh: forceRefresh,
                    ),
                remoteFileWriter: (nodeId, path, text, {workspacePath}) =>
                    setup.desktopB.relayService.writeRemoteFile(
                      nodeId: nodeId,
                      path: path,
                      text: text,
                      workspacePath: workspacePath,
                    ),
                onOpenFileLink: (_) {},
                onOpenImageLightbox: (_, {bytes, displayName}) {},
              ),
            ),
          ),
        );
        await pumpRemotePreview();
        expect(find.text('shot.png'), findsOneWidget);
        expect(find.textContaining('Failed to load'), findsNothing);

        // 3. Remote SVG preview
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
              body: FilePreviewPane(
                request: FilePreviewRequest(
                  path: 'docs/icon.svg',
                  workspacePath: remoteWs,
                  remoteNodeId: nodeA.nodeId,
                  remoteNodeName: nodeA.name,
                ),
                remoteFileReader:
                    (
                      nodeId,
                      path, {
                      workspacePath,
                      mimeTypeOverride,
                      diffOldTextOverride,
                      forceRefresh = false,
                    }) => setup.desktopB.relayService.readRemoteFilePayload(
                      nodeId: nodeId,
                      path: path,
                      workspacePath: workspacePath,
                      mimeTypeOverride: mimeTypeOverride,
                      diffOldTextOverride: diffOldTextOverride,
                      forceRefresh: forceRefresh,
                    ),
                remoteFileWriter: (nodeId, path, text, {workspacePath}) =>
                    setup.desktopB.relayService.writeRemoteFile(
                      nodeId: nodeId,
                      path: path,
                      text: text,
                      workspacePath: workspacePath,
                    ),
                onOpenFileLink: (_) {},
                onOpenImageLightbox: (_, {bytes, displayName}) {},
              ),
            ),
          ),
        );
        await pumpRemotePreview();
        expect(find.text('icon.svg'), findsOneWidget);
        expect(find.textContaining('Failed to load'), findsNothing);

        // 4. Remote Code file preview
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
              body: FilePreviewPane(
                request: FilePreviewRequest(
                  path: 'docs/sample.dart',
                  workspacePath: remoteWs,
                  remoteNodeId: nodeA.nodeId,
                  remoteNodeName: nodeA.name,
                ),
                remoteFileReader:
                    (
                      nodeId,
                      path, {
                      workspacePath,
                      mimeTypeOverride,
                      diffOldTextOverride,
                      forceRefresh = false,
                    }) => setup.desktopB.relayService.readRemoteFilePayload(
                      nodeId: nodeId,
                      path: path,
                      workspacePath: workspacePath,
                      mimeTypeOverride: mimeTypeOverride,
                      diffOldTextOverride: diffOldTextOverride,
                      forceRefresh: forceRefresh,
                    ),
                remoteFileWriter: (nodeId, path, text, {workspacePath}) =>
                    setup.desktopB.relayService.writeRemoteFile(
                      nodeId: nodeId,
                      path: path,
                      text: text,
                      workspacePath: workspacePath,
                    ),
                onOpenFileLink: (_) {},
                onOpenImageLightbox: (_, {bytes, displayName}) {},
              ),
            ),
          ),
        );
        await pumpRemotePreview();
        expect(find.text('sample.dart'), findsOneWidget);
        expect(find.textContaining('Failed to load'), findsNothing);

        // Also test remote skill execution via SkillCompatibilityBridge on Desktop A!
        final skillResult = await tester.runAsync(() async {
          final skillDir = Directory(
            p.join(remoteWs, '.agents', 'skills', 'ping-remote'),
          )..createSync(recursive: true);
          File(p.join(skillDir.path, 'SKILL.md')).writeAsStringSync(
            '---\nname: Ping Remote\ndescription: Ping remote target\n---\nPing target \$ARGUMENTS now.\n',
          );
          final snap = await setup.desktopB.relayService.listRemoteSkills(
            nodeId: nodeA.nodeId,
            workspacePath: remoteWs,
          );
          final sessA = setup.desktopA.sessionManager.createSession(
            profile: AgentPresets.agy(),
            workspacePath: remoteWs,
            initialTitle: 'Skill Exec Session',
          );
          setup.desktopB.relayService.subscribeRemoteSession(
            nodeA.nodeId,
            sessA.state.id,
          );
          setup.desktopB.relayService.sendRemotePrompt(
            nodeId: nodeA.nodeId,
            sessionId: sessA.state.id,
            prompt: '/ping-remote canary-99',
          );
          await _waitUntil(() => setup.desktopA.receivedPrompts.isNotEmpty);
          return (
            skills: snap.skills,
            sentToAgent: setup.desktopA.receivedPrompts.last,
          );
        });
        expect(skillResult!.skills.any((s) => s.slug == 'ping-remote'), isTrue);
        expect(skillResult.sentToAgent, contains('canary-99'));

        // Also verify remote mirror controller routes runLocalShellCommand -> session.shell RPC!
        final mirrorShellOk = await tester.runAsync(() async {
          final sessA = setup.desktopA.sessionManager.sessions.first;
          final mirrorCtrl = setup.desktopB.relayService.mirrorControllerFor(
            nodeA.nodeId,
            sessA.state.id,
          );
          await mirrorCtrl.runLocalShellCommand(
            'echo MIRROR_SHELL_BRIDGE_OK',
            sharedWithAgent: false,
          );
          await _waitUntil(
            () => mirrorCtrl.state.entries.any(
              (e) =>
                  e is LocalShellEntry &&
                  !e.isRunning &&
                  e.exitCode == 0 &&
                  e.combinedOutput.contains('MIRROR_SHELL_BRIDGE_OK'),
            ),
          );
          return true;
        });
        expect(mirrorShellOk, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('Cross-OS remote path resolution (Windows ↔ macOS/Linux)', () {
    test(
      'preserves POSIX and Windows paths bidirectionally regardless of host OS',
      () {
        // Windows controlling macOS/Linux POSIX workspace: must never introduce backslashes.
        expect(
          DesktopWindow.resolveLocalPath(
            'docs/report.md',
            workspacePath: '/Users/alice/mac-repo',
          ),
          '/Users/alice/mac-repo/docs/report.md',
        );
        expect(
          DesktopWindow.resolveLocalPath(
            '../assets/shot.png',
            workspacePath: '/Users/alice/mac-repo/docs',
          ),
          '/Users/alice/mac-repo/assets/shot.png',
        );
        final posixUri = FileLinkTarget.parse(
          'file:///Users/alice/mac-repo/lib/main.dart#L12-L20',
        );
        expect(posixUri, isNotNull);
        expect(posixUri!.path, '/Users/alice/mac-repo/lib/main.dart');
        expect(posixUri.startLine, 12);
        expect(posixUri.endLine, 20);

        final posixDesc = FilePreviewDescriptor.fromPath(
          '/Users/alice/mac-repo/docs/report.md',
        );
        expect(posixDesc.path, '/Users/alice/mac-repo/docs/report.md');
        expect(posixDesc.displayName, 'report.md');
        expect(posixDesc.extension, 'md');

        // macOS/Linux controlling Windows drive workspace: preserves Windows separators & drive letter.
        expect(
          DesktopWindow.resolveLocalPath(
            'docs/report.md',
            workspacePath: r'C:\Users\chen\win-repo',
          ),
          r'C:\Users\chen\win-repo\docs\report.md',
        );
        final winUri = FileLinkTarget.parse(
          'file:///C:/Users/chen/win-repo/lib/main.dart#L5',
        );
        expect(winUri, isNotNull);
        expect(winUri!.path, r'C:\Users\chen\win-repo\lib\main.dart');
        expect(winUri.startLine, 5);

        final winDesc = FilePreviewDescriptor.fromPath(
          r'C:\Users\chen\win-repo\docs\report.md',
        );
        expect(winDesc.path, r'C:\Users\chen\win-repo\docs\report.md');
        expect(winDesc.displayName, 'report.md');
        expect(winDesc.extension, 'md');

        expect(
          DesktopWindow.crossOsBasename('/Users/alice/mac-repo/'),
          'mac-repo',
        );
        expect(
          DesktopWindow.crossOsBasename(r'C:\Users\chen\win-repo\'),
          'win-repo',
        );

        // Literal percent-encoded directory names on disk (e.g. Grok CLI
        // session dirs on Windows) must NOT be decoded into nested drive paths.
        const grokEncodedPath =
            r'C:\Users\dev\.grok\sessions\C%3A%5CUsers%5Cdev%5CCode\01a26834\images\portrait.jpg';
        expect(
          DesktopWindow.resolveLocalPath(
            grokEncodedPath,
            workspacePath: r'C:\Users\dev\Code',
          ),
          grokEncodedPath,
        );
        expect(
          DesktopWindow.resolveLocalPath(
            'file:///C:/Users/dev/.grok/sessions/C%3A%5CUsers%5Cdev%5CCode/01a26834/images/portrait.jpg',
            workspacePath: r'C:\Users\dev\Code',
          ),
          grokEncodedPath,
        );
        expect(
          DesktopWindow.resolveLocalPath(
            'docs/My%20Guide.md',
            workspacePath: '/Users/alice/mac-repo',
          ),
          '/Users/alice/mac-repo/docs/My Guide.md',
        );
      },
    );

    testWidgets(
      'ReviewTab and MarkdownPreviewPlugin keep remote POSIX paths intact on Windows',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final requestedPaths = <({String nodeId, String path, String? ws})>[];
        final pngBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
        );

        Future<FilePreviewPayload> fakeRemoteReader(
          String nodeId,
          String path, {
          String? workspacePath,
          String? mimeTypeOverride,
          String? diffOldTextOverride,
          bool forceRefresh = false,
        }) async {
          requestedPaths.add((nodeId: nodeId, path: path, ws: workspacePath));
          if (path.endsWith('.md')) {
            return FilePreviewPayload(
              descriptor: FilePreviewDescriptor.fromPath(
                '/Users/alice/mac-repo/docs/report.md',
              ),
              text: '# Mac Report\n\n![Shot](../assets/shot.png)\n',
              lineCount: 3,
            );
          }
          if (path.endsWith('.png')) {
            return FilePreviewPayload(
              descriptor: FilePreviewDescriptor.fromPath(
                '/Users/alice/mac-repo/assets/shot.png',
                mimeTypeOverride: 'image/png',
                headerBytes: pngBytes,
              ),
              bytes: pngBytes,
            );
          }
          return FilePreviewPayload(
            descriptor: FilePreviewDescriptor.fromPath(
              '/Users/alice/mac-repo/lib/main.dart',
            ),
            text: 'void main() => print("mac");\n',
            diffBaselineText: diffOldTextOverride,
            lineCount: 1,
          );
        }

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
              body: ReviewTab(
                diffs: const [
                  SessionDiffEntry(
                    id: 'diff-mac-1',
                    toolCallId: 'tc-mac-1',
                    path: 'lib/main.dart',
                    displayPath: 'lib/main.dart',
                    oldText: 'void main() {}\n',
                    newText: 'void main() => print("mac");\n',
                    status: ToolCallStatus.completed,
                    addedLines: 1,
                    removedLines: 1,
                  ),
                ],
                workspacePath: '/Users/alice/mac-repo',
                remoteNodeId: 'mac-studio-1',
                remoteNodeName: 'Mac Studio',
                remoteFileReader: fakeRemoteReader,
                previewRequest: const FilePreviewRequest(
                  path: 'docs/report.md',
                  workspacePath: '/Users/alice/mac-repo',
                  remoteNodeId: 'mac-studio-1',
                  remoteNodeName: 'Mac Studio',
                ),
                previewRequestRevision: 1,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Verify remote Markdown + embedded relative image never received backslashes.
        expect(requestedPaths, isNotEmpty);
        for (final req in requestedPaths) {
          expect(
            req.path.contains('\\'),
            isFalse,
            reason: 'Unexpected backslash in ${req.path}',
          );
          if (req.ws != null) {
            expect(
              req.ws!.contains('\\'),
              isFalse,
              reason: 'Unexpected backslash in ws ${req.ws}',
            );
          }
        }
        expect(
          requestedPaths.any(
            (r) =>
                r.path == '../assets/shot.png' &&
                r.ws == '/Users/alice/mac-repo/docs',
          ),
          isTrue,
        );

        // Switch to the remote diff tab (`lib/main.dart`) and ensure it also avoids Windows path mangling.
        await tester.tap(find.text('main.dart'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          requestedPaths.any(
            (r) => r.path == 'lib/main.dart' && r.ws == '/Users/alice/mac-repo',
          ),
          isTrue,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group(
    'Cross-device Polyglot MCP & bidirectional @remote-session handoff',
    () {
      test('serializes Local→Remote, Remote→Local, and Remote→Remote session references accurately', () async {
        // 1. ComposerAttachment & PromptAttachmentSummary JSON round-trip
        final remoteAtt = ComposerAttachment.session(
          id: 'att-remote-1',
          sessionId: 'sess-remote-42',
          title: 'Fix Mac Build',
          projectName: 'polyglot',
          workspacePath: '/Users/alice/polyglot',
          sourceNodeId: 'node-mac-studio',
          sourceNodeName: 'Mac Studio',
        );
        expect(remoteAtt.isRemoteSession, isTrue);
        final roundTripped = ComposerAttachment.fromJson(remoteAtt.toJson());
        expect(roundTripped.sourceNodeId, 'node-mac-studio');
        expect(roundTripped.sourceNodeName, 'Mac Studio');
        expect(roundTripped.isRemoteSession, isTrue);

        final summary = PromptAttachmentSummary.fromAttachment(remoteAtt);
        final summaryRoundTrip = PromptAttachmentSummary.fromJson(
          summary.toJson(),
        );
        expect(summaryRoundTrip.sourceNodeId, 'node-mac-studio');
        expect(summaryRoundTrip.sourceNodeName, 'Mac Studio');
        expect(summaryRoundTrip.isRemoteSession, isTrue);

        // 2. Local agent prompt referencing a remote session includes nodeId in XML + MCP hint
        final adapter = AgentAdapterFactory.forProfile(AgentPresets.agy());
        final localBlocks = await adapter.buildPromptBlocks(
          text: 'Continue the work from this remote session',
          attachments: [remoteAtt],
          capabilities: const PromptCapabilities(),
        );
        final localText = (localBlocks.first as TextContent).text;
        expect(localText, contains('id="sess-remote-42"'));
        expect(localText, contains('nodeId="node-mac-studio"'));
        expect(localText, contains('nodeName="Mac Studio"'));
        expect(
          localText,
          contains('with id="sess-remote-42" and nodeId="node-mac-studio"'),
        );

        // 3. Remote prompt referencing a LOCAL session stamps localNodeId so the remote agent calls back
        final localAtt = ComposerAttachment.session(
          id: 'att-local-1',
          sessionId: 'sess-local-7',
          title: 'Local Analysis',
          projectName: 'win-repo',
          workspacePath: r'C:\work\win-repo',
        );
        final remoteToLocal = AgentAdapter.formatRemoteContextAttachments(
          'Pick up my local investigation',
          [localAtt],
          targetNodeId: 'node-mac-studio',
          localNodeId: 'node-win-desktop',
          localDeviceName: 'Windows Desktop',
        );
        expect(remoteToLocal, contains('id="sess-local-7"'));
        expect(remoteToLocal, contains('nodeId="node-win-desktop"'));
        expect(remoteToLocal, contains('nodeName="Windows Desktop"'));
        expect(
          remoteToLocal,
          contains('with id="sess-local-7" and nodeId="node-win-desktop"'),
        );

        // 4. Remote prompt referencing a session on the SAME remote node omits nodeId
        final remoteToSame = AgentAdapter.formatRemoteContextAttachments(
          'Check sibling session',
          [remoteAtt],
          targetNodeId: 'node-mac-studio',
          localNodeId: 'node-win-desktop',
          localDeviceName: 'Windows Desktop',
        );
        expect(remoteToSame, contains('id="sess-remote-42"'));
        expect(remoteToSame, isNot(contains('nodeId=')));

        // 5. Remote prompt referencing a session on a 3rd peer node preserves that 3rd nodeId
        final thirdPeerAtt = ComposerAttachment.session(
          id: 'att-peer-c',
          sessionId: 'sess-gpu-9',
          title: 'Training Run',
          sourceNodeId: 'node-gpu-box',
          sourceNodeName: 'GPU Box',
        );
        final remoteToThird = AgentAdapter.formatRemoteContextAttachments(
          '',
          [thirdPeerAtt],
          targetNodeId: 'node-mac-studio',
          localNodeId: 'node-win-desktop',
          localDeviceName: 'Windows Desktop',
        );
        expect(remoteToThird, contains('id="sess-gpu-9"'));
        expect(remoteToThird, contains('nodeId="node-gpu-box"'));
        expect(remoteToThird, contains('Inspect attached context (1)'));
      });

      test(
        'in-process C2C Polyglot MCP server lists nodes, reads remote sessions, creates remote projects/sessions, and dispatches prompts',
        () => HttpOverrides.runWithHttpOverrides(() async {
          final hub = await _InProcessRelayHub.start();
          final desktopA = await _DesktopHarness.create(label: 'mcp_a_');
          final desktopB = await _DesktopHarness.create(label: 'mcp_b_');
          final mcpServerB = PolyglotLocalApiServer(
            delegate: desktopB.localApiService,
          );
          mcpServerB.attachRemoteMcpBridge(
            onForwardRemoteMcpTool: desktopB.relayService.callRemoteMcpTool,
            onListRemoteNodes: desktopB.relayService.describeNodesForMcp,
            getLocalNodeId: () => desktopB.relayService.localNodeId,
          );
          await mcpServerB.ensureStarted();
          addTearDown(() async {
            await mcpServerB.close();
            await desktopB.dispose();
            await desktopA.dispose();
            await hub.close();
          });

          final sessA = desktopA.sessionManager.createSession(
            profile: AgentPresets.agy(),
            workspacePath: desktopA.tmpDir.path,
            initialTitle: 'Node A Investigation',
          );
          await sessA.sendPrompt('Inspect remote auth middleware');

          await desktopA.relayService.pairWithCode(
            serverUrl: hub.baseUrl,
            pairingCode: 'TEST-PAIR-1234',
            deviceName: 'Mac Studio A',
          );
          await desktopB.relayService.pairWithCode(
            serverUrl: hub.baseUrl,
            pairingCode: 'TEST-PAIR-1234',
            deviceName: 'Windows Workstation B',
          );
          await _waitUntil(() => desktopB.relayService.remoteNodes.isNotEmpty);
          final nodeA = desktopB.relayService.remoteNodes.first;

          // 1. tools/list advertises polyglot_list_nodes + nodeId on all 18 existing tools
          final listResp = await _mcpRpc(mcpServerB, method: 'tools/list');
          final tools =
              ((listResp['result'] as Map<Object?, Object?>)['tools']
                      as List<Object?>)
                  .cast<Map<Object?, Object?>>();
          expect(tools.length, 19);
          expect(tools.any((t) => t['name'] == 'polyglot_list_nodes'), isTrue);
          expect(tools.any((t) => t['name'] == 'polyglot_branch_fanout'), isTrue);
          expect(tools.any((t) => t['name'] == 'polyglot_branch_return'), isTrue);
          expect(tools.any((t) => t['name'] == 'polyglot_branch_peek'), isTrue);
          expect(
            tools.any((t) => t['name'] == 'polyglot_set_cot_visibility'),
            isTrue,
          );
          for (final tool in tools) {
            if (tool['name'] == 'polyglot_list_nodes') continue;
            final props =
                ((tool['inputSchema'] as Map<Object?, Object?>)['properties']
                        as Map<Object?, Object?>)
                    .cast<String, Object?>();
            expect(
              props.containsKey('nodeId'),
              isTrue,
              reason: '${tool['name']} should expose optional nodeId',
            );
          }

          // 2. polyglot_list_nodes discovers Mac Studio A
          final nodesRes = _decodeMcpToolResult(
            await _mcpRpc(
              mcpServerB,
              method: 'tools/call',
              params: const <String, Object?>{
                'name': 'polyglot_list_nodes',
                'arguments': <String, Object?>{},
              },
            ),
          );
          expect(nodesRes['connected'], isTrue);
          expect(jsonEncode(nodesRes), contains('Mac Studio A'));

          // 3. polyglot_read_session reads Desktop A's session transcript
          final readRes = _decodeMcpToolResult(
            await _mcpRpc(
              mcpServerB,
              method: 'tools/call',
              params: <String, Object?>{
                'name': 'polyglot_read_session',
                'arguments': <String, Object?>{
                  'id': sessA.state.id,
                  'nodeId': nodeA.nodeId,
                },
              },
            ),
          );
          expect(readRes['ok'], isTrue);
          expect(
            jsonEncode(readRes),
            contains('Inspect remote auth middleware'),
          );

          // 4. polyglot_add_project + polyglot_create_session + polyglot_send_to_session on Desktop A
          final remoteRepo = p.join(desktopA.tmpDir.path, 'delegated-repo');
          final addRes = _decodeMcpToolResult(
            await _mcpRpc(
              mcpServerB,
              method: 'tools/call',
              params: <String, Object?>{
                'name': 'polyglot_add_project',
                'arguments': <String, Object?>{
                  'path': remoteRepo,
                  'createIfMissing': true,
                  'nodeId': nodeA.nodeId,
                },
              },
            ),
          );
          expect(addRes['ok'], isTrue);
          expect(Directory(remoteRepo).existsSync(), isTrue);

          final createRes = _decodeMcpToolResult(
            await _mcpRpc(
              mcpServerB,
              method: 'tools/call',
              params: <String, Object?>{
                'name': 'polyglot_create_session',
                'arguments': <String, Object?>{
                  'workspacePath': remoteRepo,
                  'title': 'Delegated Build Task',
                  'nodeId': nodeA.nodeId,
                },
              },
            ),
          );
          expect(createRes['ok'], isTrue);
          final createdId =
              ((createRes['session'] as Map<Object?, Object?>)['id'])!
                  as String;

          final dispatchRes = _decodeMcpToolResult(
            await _mcpRpc(
              mcpServerB,
              method: 'tools/call',
              params: <String, Object?>{
                'name': 'polyglot_send_to_session',
                'arguments': <String, Object?>{
                  'sessionId': createdId,
                  'prompt': 'Run cargo test on remote machine',
                  'waitForTurn': true,
                  'nodeId': nodeA.nodeId,
                },
              },
            ),
          );
          expect(dispatchRes['ok'], isTrue);
          expect(
            jsonEncode(dispatchRes),
            contains('Run cargo test on remote machine'),
          );
        }, _RealHttpOverrides()),
      );

      testWidgets(
        '@ picker displays remote sessions with device badges and submits remote sourceNodeId metadata',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 860);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          final harness = await tester.runAsync(
            () => _DesktopHarness.create(label: 'mention_remote_'),
          );
          addTearDown(() => tester.runAsync(() => harness!.dispose()));

          final composerController = TextEditingController();
          final composerFocusNode = FocusNode();
          addTearDown(composerController.dispose);
          addTearDown(composerFocusNode.dispose);

          List<ComposerAttachment> submittedAttachments = const [];
          String submittedText = '';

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
                  availableSessions: const <SessionReferenceOption>[
                    SessionReferenceOption(
                      id: 'sess-local-1',
                      title: 'Local Refactor',
                      projectName: 'client',
                    ),
                    SessionReferenceOption(
                      id: 'sess-remote-99',
                      title: 'Mac Backend Debug',
                      projectName: 'server',
                      workspacePath: '/Users/alice/server',
                      remoteNodeId: 'node-mac-1',
                      remoteNodeName: 'Mac Studio',
                    ),
                  ],
                  existingSessionIds: const <String>{
                    'sess-local-1',
                    'sess-remote-99',
                  },
                  onSelectWorkspace: (_) {},
                  onSelectModel: (_) {},
                  onSwitchProviderModel: (_, _) {},
                  onSelectThoughtLevel: (_) {},
                  onSelectMode: (_) {},
                  onSubmitPrompt: (text, attachments) {
                    submittedText = text;
                    submittedAttachments = attachments;
                  },
                  onOpenSettings: () {},
                  onOpenAgentsSettings: () {},
                  onAddCustomAgent: () {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Focus composer and type `@Mac` to trigger session mention popover.
          final textField = find.byType(TextField).first;
          await tester.tap(textField);
          await tester.pump();
          composerController.value = const TextEditingValue(
            text: '@Mac',
            selection: TextSelection.collapsed(offset: 4),
          );
          await tester.pumpAndSettle();

          expect(find.text('Mac Backend Debug'), findsOneWidget);
          expect(find.text('Mac Studio'), findsOneWidget);

          // Select the remote session from the `@` popover.
          await tester.tap(find.text('Mac Backend Debug'));
          await tester.pumpAndSettle();

          // Attachment chip should display both title and remote node badge.
          expect(find.text('Mac Backend Debug'), findsOneWidget);
          expect(find.text('Mac Studio'), findsOneWidget);

          // Type handoff instruction and submit.
          composerController.value = const TextEditingValue(
            text: 'Continue fixing this bug locally',
            selection: TextSelection.collapsed(offset: 32),
          );
          await tester.pump();
          await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
          await tester.pumpAndSettle();

          expect(submittedText, 'Continue fixing this bug locally');
          expect(submittedAttachments, hasLength(1));
          expect(submittedAttachments.first.sourceSessionId, 'sess-remote-99');
          expect(submittedAttachments.first.sourceNodeId, 'node-mac-1');
          expect(submittedAttachments.first.sourceNodeName, 'Mac Studio');

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );

      test(
        'emits periodic node.heartbeat, detects silent heartbeat timeout, and auto-reconnects after unexpected Hub drop',
        () => HttpOverrides.runWithHttpOverrides(() async {
          final hub = await _InProcessRelayHub.start();
          final desktop = await _DesktopHarness.create(
            label: 'keepalive',
            heartbeatInterval: const Duration(milliseconds: 60),
            heartbeatTimeout: const Duration(milliseconds: 120),
            initialReconnectDelay: const Duration(milliseconds: 50),
            maxReconnectDelay: const Duration(milliseconds: 200),
          );
          try {
            await desktop.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'Desktop Keepalive',
            );

            // 1. Periodic node.heartbeat acks keep the connection healthy.
            await _waitUntil(
              () =>
                  hub.heartbeatCount >= 2 &&
                  desktop.relayService.lastHeartbeatAckAt != null,
            );
            expect(desktop.relayService.isConnected, isTrue);
            expect(desktop.relayService.isRegisteredAsNode, isTrue);
            expect(hub.wsConnectCount, 1);

            // 2. Unexpected Hub drop (e.g. Lightsail blue/green deploy or NAT kill)
            //    triggers automatic backoff reconnect & node re-registration.
            await hub.dropClientSocket(desktop.relayService.localNodeId);
            await _waitUntil(
              () =>
                  hub.wsConnectCount >= 2 &&
                  desktop.relayService.isConnected &&
                  desktop.relayService.isRegisteredAsNode,
            );

            // 3. Silent stalled socket (no heartbeat ack) trips the watchdog and recovers.
            final beforeStallConnects = hub.wsConnectCount;
            hub.suppressHeartbeatAck = true;
            await _waitUntil(() => hub.wsConnectCount > beforeStallConnects);
            hub.suppressHeartbeatAck = false;
            await _waitUntil(
              () =>
                  desktop.relayService.isConnected &&
                  desktop.relayService.isRegisteredAsNode,
            );

            // 4. Intentional disconnect cancels reconnect timers and stays disconnected.
            final connectsBeforeDisconnect = hub.wsConnectCount;
            await desktop.relayService.disconnect();
            await Future<void>.delayed(const Duration(milliseconds: 180));
            expect(desktop.relayService.isConnected, isFalse);
            expect(
              desktop.relayService.connectionState,
              HubRelayConnectionState.disconnected,
            );
            expect(hub.wsConnectCount, connectsBeforeDisconnect);
          } finally {
            await desktop.dispose();
            await hub.close();
          }
        }, _RealHttpOverrides()),
      );

      test(
        'republishes node.inventory with updated agents when AgentRegistry notifies',
        () => HttpOverrides.runWithHttpOverrides(() async {
          final hub = await _InProcessRelayHub.start();
          final desktop = await _DesktopHarness.create(
            label: 'agents-inventory',
            autoReconnect: false,
          );
          try {
            await desktop.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'Desktop Agents Sync',
            );
            await _waitUntil(
              () =>
                  desktop.relayService.isConnected &&
                  desktop.relayService.isRegisteredAsNode,
            );

            final beforeCount = hub.inventoryPayloads.length;
            await desktop.agentRegistry.upsertCustomProfile(
              const AgentProfile(
                id: 'custom-local-test',
                name: 'Custom Local Test',
                command: 'echo',
                args: <String>[],
                isBuiltIn: false,
                providerKind: AgentProviderKind.custom,
              ),
            );

            await _waitUntil(() {
              if (hub.inventoryPayloads.length <= beforeCount) return false;
              final latest = hub.inventoryPayloads.last;
              final rawAgents = latest['agents'];
              if (rawAgents is! List) return false;
              return rawAgents.any(
                (item) =>
                    item is Map && item['id'] == 'custom-local-test',
              );
            });

            final latestAgents =
                (hub.inventoryPayloads.last['agents']! as List)
                    .cast<Map<Object?, Object?>>();
            expect(
              latestAgents.any((a) => a['id'] == 'agy'),
              isTrue,
            );
            expect(
              latestAgents.any((a) => a['id'] == 'custom-local-test'),
              isTrue,
            );
          } finally {
            await desktop.dispose();
            await hub.close();
          }
        }, _RealHttpOverrides()),
      );

      test(
        'handles session.switch_provider RPC and republishes inventory on title_update delta',
        () => HttpOverrides.runWithHttpOverrides(() async {
          final hub = await _InProcessRelayHub.start();
          final desktopHost = await _DesktopHarness.create(
            label: 'switch-host',
            autoReconnect: false,
          );
          final desktopClient = await _DesktopHarness.create(
            label: 'switch-client',
            autoReconnect: false,
          );
          try {
            final session = desktopHost.sessionManager.createSession(
              profile: AgentPresets.agy(),
              workspacePath: desktopHost.tmpDir.path,
            );
            await desktopHost.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'Host Switch Node',
            );
            await desktopClient.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'Client Switch Node',
            );
            await _waitUntil(
              () =>
                  desktopClient.relayService.remoteNodes.isNotEmpty &&
                  desktopHost.relayService.isRegisteredAsNode,
            );
            final remoteNodeId =
                desktopClient.relayService.remoteNodes.first.nodeId;

            // Subscribe from client so session is hydrated and relayed.
            desktopClient.relayService.subscribeRemoteSession(
              remoteNodeId,
              session.state.id,
            );
            await _waitUntil(() {
              final mirror = desktopClient.relayService.mirrorFor(
                remoteNodeId,
                session.state.id,
              );
              return mirror != null && mirror.header != null;
            });

            // 1. Switch provider from agy -> codex via session.switch_provider.
            final updatedSummary = await desktopClient.relayService
                .switchRemoteSessionProvider(
                  nodeId: remoteNodeId,
                  sessionId: session.state.id,
                  targetAgentId: 'codex',
                );
            expect(updatedSummary, isNotNull);
            expect(updatedSummary!.agentId, 'codex');
            expect(session.state.agentProfileId, 'codex');

            await _waitUntil(() {
              final mirror = desktopClient.relayService.mirrorFor(
                remoteNodeId,
                session.state.id,
              );
              return mirror != null &&
                  mirror.entries.any((e) => e.type == 'provider_handoff');
            });

            // 2. Rust `title_update` delta triggers debounced `node.inventory`
            //    with the fresh session title visible to remote peers.
            final invCountBefore = hub.inventoryPayloads.length;
            desktopHost.fakeEngine.emitDelta(session.state.id, [
              {'op': 'title_update', 'title': 'Aerospace Telemetry Sync'},
            ]);
            await _waitUntil(() {
              if (hub.inventoryPayloads.length <= invCountBefore) return false;
              final latest = hub.inventoryPayloads.last;
              final rawSessions = latest['sessions'];
              if (rawSessions is! List) return false;
              return rawSessions.any(
                (item) =>
                    item is Map &&
                    item['id'] == session.state.id &&
                    item['title'] == 'Aerospace Telemetry Sync',
              );
            });
          } finally {
            await desktopClient.dispose();
            await desktopHost.dispose();
            await hub.close();
          }
        }, _RealHttpOverrides()),
      );
    },
  );

  test(
    'host forwards unsubscribed approvals, re-announces on reconnect, and mirror resolves snapshot-hydrated approvals via native controller',
    () async {
      await Future<void>.sync(
        () => HttpOverrides.runWithHttpOverrides(() async {
          final hub = await _InProcessRelayHub.start();
          final desktopHost = await _DesktopHarness.create(
            label: 'appr_host',
            initialReconnectDelay: const Duration(milliseconds: 50),
            maxReconnectDelay: const Duration(milliseconds: 150),
          );
          final desktopClient = await _DesktopHarness.create(
            label: 'appr_client',
          );
          try {
            final session = desktopHost.sessionManager.createSession(
              profile: AgentPresets.agy(),
              workspacePath: desktopHost.tmpDir.path,
              initialTitle: 'Git Push Session',
              select: true,
            );
            await session.ensureRustEngineHydrated();

            await desktopHost.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'MacBook Host',
            );
            await desktopClient.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'Windows Client',
            );
            await _waitUntil(
              () =>
                  desktopClient.relayService.remoteNodes.isNotEmpty &&
                  desktopHost.relayService.isRegisteredAsNode,
            );
            final remoteNodeId =
                desktopClient.relayService.remoteNodes.first.nodeId;

            // 1. Trigger a local approval BEFORE any remote client subscribes.
            final approvalFuture = desktopHost.fakeEngine.requestApproval(
              sessionId: session.state.id,
              kind: 'permission',
              permission: const <String, Object?>{
                'toolCallId': 'tc_push',
                'toolName': 'run_command',
                'title': 'git push origin main',
                'kind': 'execute',
                'commandPreview': 'git push origin main',
                'options': <Map<String, Object?>>[
                  {
                    'optionId': 'allow_once',
                    'name': 'Allow',
                    'kind': 'allow_once',
                  },
                  {
                    'optionId': 'reject_once',
                    'name': 'Deny',
                    'kind': 'reject_once',
                  },
                ],
              },
            );

            // Host must forward approval.requested to Hub even without subscribers.
            await _waitUntil(() => hub.approvalRequestedPayloads.isNotEmpty);
            final firstApprId =
                hub.approvalRequestedPayloads.first['approvalId'] as String;
            expect(firstApprId, isNotEmpty);

            // 2. Simulate host transport drop & auto-reconnect: active approval
            //    must be re-announced right after node.register.
            final countBeforeDrop = hub.approvalRequestedPayloads.length;
            await hub.dropClientSocket(remoteNodeId);
            await _waitUntil(
              () => hub.approvalRequestedPayloads.length > countBeforeDrop,
            );
            expect(
              hub.approvalRequestedPayloads.last['approvalId'],
              firstApprId,
            );

            // 3. Late-joining Windows Desktop client subscribes and receives
            //    ONLY session.snapshot (with pendingApprovals), then resolves via
            //    native SessionController.respondToPermission (ApprovalBar path).
            final mirrorController = desktopClient.relayService
                .mirrorControllerFor(remoteNodeId, session.state.id);
            desktopClient.relayService.subscribeRemoteSession(
              remoteNodeId,
              session.state.id,
            );
            await _waitUntil(() {
              final mirror = desktopClient.relayService.mirrorFor(
                remoteNodeId,
                session.state.id,
              );
              return mirror != null &&
                  mirror.pendingApprovals.isNotEmpty &&
                  mirrorController.state.pendingPermission != null;
            });

            mirrorController.respondToPermission(
              const PermissionSelected('allow_once'),
            );

            final outcome = await approvalFuture.timeout(
              const Duration(seconds: 5),
            );
            expect(outcome['kind'], 'permission_selected');
            expect(outcome['optionId'], 'allow_once');

            await _waitUntil(() {
              final mirror = desktopClient.relayService.mirrorFor(
                remoteNodeId,
                session.state.id,
              );
              return mirror != null &&
                  mirror.pendingApprovals.isEmpty &&
                  mirrorController.state.pendingPermission == null;
            });
          } finally {
            await desktopClient.dispose();
            await desktopHost.dispose();
            await hub.close();
          }
        }, _RealHttpOverrides()),
      );
    },
  );

  test(
    'remote mirror resolves snapshot-hydrated question approvals (accept/decline/cancel) and executes remote prompt.queue.control actions',
    () async {
      await Future<void>.sync(
        () => HttpOverrides.runWithHttpOverrides(() async {
          final hub = await _InProcessRelayHub.start();
          final desktopHost = await _DesktopHarness.create(label: 'q_host');
          final desktopClient = await _DesktopHarness.create(label: 'q_client');
          try {
            final session = desktopHost.sessionManager.createSession(
              profile: AgentPresets.agy(),
              workspacePath: desktopHost.tmpDir.path,
              initialTitle: 'Interactive Remote Session',
              select: true,
            );
            await session.ensureRustEngineHydrated();

            await desktopHost.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'MacBook Host',
            );
            await desktopClient.relayService.pairWithCode(
              serverUrl: hub.baseUrl,
              pairingCode: 'TEST-PAIR-1234',
              deviceName: 'Windows Client',
            );
            await _waitUntil(
              () =>
                  desktopClient.relayService.remoteNodes.isNotEmpty &&
                  desktopHost.relayService.isRegisteredAsNode,
            );
            final remoteNodeId =
                desktopClient.relayService.remoteNodes.first.nodeId;

            // 1. Trigger a form elicitation question BEFORE client subscribes,
            //    so client receives it purely via session.snapshot.pendingApprovals.
            final questionPayload = <String, Object?>{
              'mode': 'form',
              'elicitationId': 'elicit_env_1',
              'message': 'Select deployment target',
              'requestedSchema': <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'target': <String, Object?>{
                    'type': 'string',
                    'title': 'Target',
                    'enum': <String>['staging', 'prod'],
                  },
                },
                'required': <String>['target'],
              },
            };
            final acceptFuture = desktopHost.fakeEngine.requestApproval(
              sessionId: session.state.id,
              kind: 'question',
              question: questionPayload,
            );

            final mirrorController = desktopClient.relayService
                .mirrorControllerFor(remoteNodeId, session.state.id);
            desktopClient.relayService.subscribeRemoteSession(
              remoteNodeId,
              session.state.id,
            );
            await _waitUntil(
              () => mirrorController.state.pendingQuestion != null,
              reason: 'snapshot hydrated pendingQuestion',
            );

            await mirrorController.submitQuestionAnswers(
              const <String, UserQuestionAnswer>{
                'target': UserQuestionAnswer(selectedValues: <String>['prod']),
              },
            );
            final acceptOutcome = await acceptFuture.timeout(
              const Duration(seconds: 5),
            );
            expect(acceptOutcome['kind'], 'elicitation_accept');
            expect(acceptOutcome['content'], <String, Object?>{
              'target': 'prod',
            });
            await _waitUntil(
              () => mirrorController.state.pendingQuestion == null,
              reason: 'accepted question cleared',
            );

            // 2. Test decline (`elicitation_decline`) and cancel (`elicitation_cancel`).
            final declineFuture = desktopHost.fakeEngine.requestApproval(
              sessionId: session.state.id,
              kind: 'question',
              question: questionPayload,
            );
            await _waitUntil(
              () => mirrorController.state.pendingQuestion != null,
            );
            mirrorController.dismissPendingQuestion(decline: true);
            final declineOutcome = await declineFuture.timeout(
              const Duration(seconds: 5),
            );
            expect(declineOutcome['kind'], 'elicitation_decline');
            await _waitUntil(
              () => mirrorController.state.pendingQuestion == null,
              reason: 'declined question cleared',
            );

            final cancelFuture = desktopHost.fakeEngine.requestApproval(
              sessionId: session.state.id,
              kind: 'question',
              question: questionPayload,
            );
            await _waitUntil(
              () => mirrorController.state.pendingQuestion != null,
            );
            mirrorController.dismissPendingQuestion(decline: false);
            final cancelOutcome = await cancelFuture.timeout(
              const Duration(seconds: 5),
            );
            expect(cancelOutcome['kind'], 'elicitation_cancel');
            await _waitUntil(
              () => mirrorController.state.pendingQuestion == null,
              reason: 'cancelled question cleared',
            );

            // 3. Test remote prompt.queue.control actions (pause, remove, resume,
            //    promote, clear) while host session is busy.
            final hostRustSess =
                desktopHost.fakeEngine.sessions[session.state.id]!;
            hostRustSess.status = 'running';
            hostRustSess.activityState = 'working';
            desktopHost.fakeEngine.emitDelta(session.state.id, const [
              {
                'op': 'status_update',
                'status': 'running',
                'activityState': 'working',
              },
            ]);
            desktopClient.relayService.sendRemotePrompt(
              nodeId: remoteNodeId,
              sessionId: session.state.id,
              prompt: 'Queued step A',
              dispatchMode: 'enqueue',
            );
            desktopClient.relayService.sendRemotePrompt(
              nodeId: remoteNodeId,
              sessionId: session.state.id,
              prompt: 'Queued step B',
              dispatchMode: 'enqueue',
            );
            await _waitUntil(
              () => mirrorController.state.queuedPrompts.length == 2,
              reason: 'two queued prompts synced to mirror',
            );

            mirrorController.pauseQueue();
            await _waitUntil(
              () => mirrorController.state.isQueuePaused,
              reason: 'remote queue paused',
            );

            final firstId = mirrorController.state.queuedPrompts.first.id;
            mirrorController.removeQueuedPrompt(firstId);
            await _waitUntil(
              () =>
                  mirrorController.state.queuedPrompts.length == 1 &&
                  mirrorController.state.queuedPrompts.first.text ==
                      'Queued step B',
              reason: 'remote queue item removed',
            );

            await mirrorController.resumeQueue();
            await _waitUntil(
              () => !mirrorController.state.isQueuePaused,
              reason: 'remote queue resumed',
            );

            mirrorController.clearQueuedPrompts();
            await _waitUntil(
              () => mirrorController.state.queuedPrompts.isEmpty,
              reason: 'remote queue cleared',
            );

            // Update a queued prompt in place while paused, then clear cleanly.
            desktopClient.relayService.sendRemotePrompt(
              nodeId: remoteNodeId,
              sessionId: session.state.id,
              prompt: 'Queued step C',
              dispatchMode: 'enqueue',
            );
            await _waitUntil(
              () => mirrorController.state.queuedPrompts.length == 1,
              reason: 'queued prompt C synced',
            );
            final stepCId = mirrorController.state.queuedPrompts.first.id;
            mirrorController.updateQueuedPrompt(
              stepCId,
              text: 'Queued step C edited',
            );
            await _waitUntil(
              () =>
                  mirrorController.state.queuedPrompts.length == 1 &&
                  mirrorController.state.queuedPrompts.first.text ==
                      'Queued step C edited',
              reason: 'remote queued prompt updated in place',
            );
            mirrorController.clearQueuedPrompts();
            await _waitUntil(
              () => mirrorController.state.queuedPrompts.isEmpty,
              reason: 'remote queue cleared after update',
            );
          } finally {
            await desktopClient.dispose();
            await desktopHost.dispose();
            await hub.close();
          }
        }, _RealHttpOverrides()),
      );
    },
  );

  test(
    'remote mirror controller sends quote attachments once without pre-serializing XML into prompt',
        () async {
          final sent = <({String prompt, String dispatchMode, String? workflowModeName, List<ComposerAttachment> attachments})>[];
          final eventBus = AgentStateEventBus();
          addTearDown(() => unawaited(eventBus.dispose()));

          final controller = SessionController.remote(
            snapshot: SessionSnapshot(
              id: 'sess-remote-quote-1',
              agentProfileId: 'agy',
              workspacePath: '/workspace/demo',
              entriesLoaded: true,
            ),
            profile: AgentPresets.agy(),
            eventBus: eventBus,
            remoteDelegate: RemoteSessionDelegate(
              nodeId: 'node-remote-host',
              remoteSessionId: 'sess-remote-quote-1',
              onSendPrompt: (
                text, {
                String dispatchMode = 'normal',
                List<ComposerAttachment> attachments = const [],
                String? workflowModeName,
                Map<String, String>? configOverrides,
                Map<String, String>? restoreConfigAfterTurn,
                bool forceInterrupt = false,
              }) async {
                sent.add((
                  prompt: text,
                  dispatchMode: dispatchMode,
                  workflowModeName: workflowModeName,
                  attachments: attachments,
                ));
              },
              onCancelTurn: () {},
              onRespondToPermission: (_) {},
              onSetConfigOption: ({configId, value, modelId, modeId}) async =>
                  true,
              getLocalNodeId: () => 'node-local-client',
              getLocalDeviceName: () => 'Laptop Client',
            ),
          );
          addTearDown(controller.dispose);

          final quoteAtt = ComposerAttachment.quote(
            id: 'q-1',
            sourceSessionId: 'sess-remote-quote-1',
            sourceEntryId: 'msg_10',
            quotedText: 'Selected excerpt',
            turnIndex: 3,
            agentId: 'agy',
            comment: 'Is this right?',
          );
          final sessionAtt = ComposerAttachment.session(
            id: 's-1',
            sessionId: 'sess-local-9',
            title: 'Local Notes',
          );

          await controller.sendPrompt(
            'Follow-up question',
            attachments: [quoteAtt],
          );
          expect(sent, hasLength(1));
          expect(sent.first.prompt, 'Follow-up question');
          expect(sent.first.prompt, isNot(contains('<polyglot_quote')));
          expect(sent.first.attachments, hasLength(1));
          expect(sent.first.attachments.single.kind, ComposerAttachmentKind.quote);

          await controller.sendPrompt(
            'Compare with local session',
            attachments: [sessionAtt, quoteAtt],
          );
          expect(sent, hasLength(2));
          expect(sent.last.prompt, contains('id="sess-local-9"'));
          expect(sent.last.prompt, contains('nodeId="node-local-client"'));
          expect(sent.last.prompt, isNot(contains('<polyglot_quote')));
          expect(sent.last.attachments, hasLength(1));
          expect(sent.last.attachments.single.kind, ComposerAttachmentKind.quote);

          controller.enqueuePrompt(
            'Run queued boost task',
            workflowModeName: 'boost',
          );
          expect(sent, hasLength(3));
          expect(sent.last.prompt, 'Run queued boost task');
          expect(sent.last.dispatchMode, 'enqueue');
          expect(sent.last.workflowModeName, 'boost');
        },
      );

      test(
        'remote mirror controller switches provider including remote-only custom agents',
        () async {
          final dir = await Directory.systemTemp.createTemp('polyglot_mirror_switch_');
          addTearDown(() async {
            if (await dir.exists()) await dir.delete(recursive: true);
          });
          final settings = SettingsService(
            store: JsonStore(filePath: p.join(dir.path, 'settings.json')),
          );
          final registry = AgentRegistry(
            processRunner: _LocalShellProcessRunner(),
            settingsService: settings,
          );
          addTearDown(registry.dispose);

          final switchCalls = <({String nodeId, String sessionId, String targetAgentId, String? targetModelId})>[];
          final remoteCustomAgent = const HubRemoteAgent(
            id: 'custom-example-acp',
            name: 'Example Custom ACP',
            providerKind: 'custom',
            installed: true,
          );

          final store = RelayMirrorStore(
            agentRegistry: registry,
            isConnected: () => true,
            findKnownSessionHeader: (nodeId, sessionId) => HubRemoteSession(
              id: sessionId,
              nodeId: nodeId,
              title: 'Remote Chat',
              workspacePath: '/workspace/demo',
              agentId: 'agy',
              status: 'idle',
            ),
            findKnownRemoteAgent: (nodeId, agentId) =>
                agentId == remoteCustomAgent.id ? remoteCustomAgent : null,
            onSendPrompt: ({
              required nodeId,
              required sessionId,
              required prompt,
              dispatchMode = 'normal',
              attachments = const [],
              workflowModeName,
              configOverrides,
              restoreConfigAfterTurn,
              forceInterrupt = false,
            }) {},
            onCancelTurn: ({required nodeId, required sessionId}) {},
            onDecideApproval: ({
              required approvalId,
              required outcome,
              nodeId,
              sessionId,
            }) {},
            onSetSessionConfig: ({
              required nodeId,
              required sessionId,
              required configId,
              required value,
            }) async {},
            onSwitchProvider: ({
              required nodeId,
              required sessionId,
              required targetAgentId,
              targetModelId,
              targetThoughtLevel,
              targetModeId,
              summaryNote,
            }) async {
              switchCalls.add((
                nodeId: nodeId,
                sessionId: sessionId,
                targetAgentId: targetAgentId,
                targetModelId: targetModelId,
              ));
              return HubRemoteSession(
                id: sessionId,
                nodeId: nodeId,
                title: 'Remote Chat',
                workspacePath: '/workspace/demo',
                agentId: targetAgentId,
                status: 'idle',
              );
            },
            onRunShellCommand: ({
              required nodeId,
              required sessionId,
              required command,
              required sharedWithAgent,
              workspacePath,
            }) async {},
            onResubscribe: (_, _) {},
            onChanged: () {},
          );
          addTearDown(store.dispose);

          final controller = store.controllerFor('node-host-1', 'sess-r-1');
          expect(controller.profile.id, 'agy');

          await controller.switchProvider(
            targetProfile: const AgentProfile(
              id: 'custom-example-acp',
              name: 'Example Custom ACP',
              command: '',
              isBuiltIn: false,
              providerKind: AgentProviderKind.custom,
            ),
            targetModelId: 'model-pro',
          );

          expect(switchCalls, hasLength(1));
          expect(switchCalls.single.targetAgentId, 'custom-example-acp');
          expect(switchCalls.single.targetModelId, 'model-pro');
          expect(controller.profile.id, 'custom-example-acp');
          expect(controller.profile.name, 'Example Custom ACP');
          expect(controller.state.agentProfileId, 'custom-example-acp');
        },
      );
}
