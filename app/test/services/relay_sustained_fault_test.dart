import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/hub_relay_service.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot_core/polyglot_core.dart'
    show
        HubClientConnectionConfig,
        HubClientTransport,
        HubClientTransportRpc,
        HubRelayClient;

import '../helpers/fake_acpd_engine_bridge.dart';
import '../helpers/test_fakes.dart';

/// Shared single-invariant assertion for sustained-fault quietness:
/// while a fault persists (and is proven to have fired at least
/// [minFaultTriggers] times), reconnect rate, wire traffic, and memory must
/// stay bounded instead of growing without limit.
void _expectQuietUnderSustainedFault({
  required String faultName,
  required int faultTriggerCount,
  required int minFaultTriggers,
  required int secondHalfReconnects,
  required int maxSecondHalfReconnects,
  required int totalWireBytes,
  required int maxWireBytes,
  required int rssDeltaBytes,
  required int maxRssDeltaBytes,
}) {
  expect(
    faultTriggerCount,
    greaterThanOrEqualTo(minFaultTriggers),
    reason:
        '[$faultName] fault did not fire enough times to prove quietness '
        '(faultTriggerCount=$faultTriggerCount < $minFaultTriggers)',
  );
  expect(
    secondHalfReconnects,
    lessThanOrEqualTo(maxSecondHalfReconnects),
    reason:
        '[$faultName] reconnect rate failed to quiet down '
        '(secondHalfReconnects=$secondHalfReconnects > $maxSecondHalfReconnects)',
  );
  expect(
    totalWireBytes,
    lessThanOrEqualTo(maxWireBytes),
    reason:
        '[$faultName] wire traffic grew unboundedly '
        '(totalWireBytes=$totalWireBytes > $maxWireBytes)',
  );
  expect(
    rssDeltaBytes,
    lessThanOrEqualTo(maxRssDeltaBytes),
    reason:
        '[$faultName] process RSS grew unboundedly '
        '(rssDeltaBytes=$rssDeltaBytes > $maxRssDeltaBytes)',
  );
}

enum _ProxyFaultMode {
  passthrough,
  rejectWith1009,
  abruptDisconnect,
  slowStall,
}

/// Transparent loopback HTTP + WebSocket proxy sitting between the real client
/// transport and a real Hub (either compiled `polyglot-server` or an in-process
/// 16 MiB Hub with auto-resubscribe). Records dial timestamps and wire bytes,
/// and injects persistent fault modes at the outermost network seam.
final class _FaultInjectingWsProxy {
  _FaultInjectingWsProxy._(
    this._server, {
    required this.upstreamBaseUri,
    required this.mode,
    this.onBeforeInjectClose,
  });

  final HttpServer _server;
  final Uri upstreamBaseUri;
  _ProxyFaultMode mode;
  final void Function()? onBeforeInjectClose;

  final List<DateTime> nodeWsDialTimes = <DateTime>[];
  int totalWireBytes = 0;
  int faultTriggerCount = 0;
  int snapshotFramesObserved = 0;
  bool _closed = false;
  final List<WebSocket> _openSockets = <WebSocket>[];

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  static Future<_FaultInjectingWsProxy> start({
    required Uri upstreamBaseUri,
    _ProxyFaultMode mode = _ProxyFaultMode.passthrough,
    void Function()? onBeforeInjectClose,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _FaultInjectingWsProxy._(
      server,
      upstreamBaseUri: upstreamBaseUri,
      mode: mode,
      onBeforeInjectClose: onBeforeInjectClose,
    );
    unawaited(proxy._serve());
    return proxy;
  }

  Future<void> _serve() async {
    await for (final req in _server) {
      if (WebSocketTransformer.isUpgradeRequest(req)) {
        unawaited(_proxyWebSocket(req));
      } else {
        unawaited(_proxyHttp(req));
      }
    }
  }

  Future<void> _proxyHttp(HttpRequest req) async {
    final client = HttpClient();
    try {
      final targetUri = upstreamBaseUri.resolveUri(req.uri);
      final outReq = await client.openUrl(req.method, targetUri);
      req.headers.forEach((name, values) {
        if (name.toLowerCase() == 'host') return;
        for (final v in values) {
          outReq.headers.add(name, v);
        }
      });
      await outReq.addStream(req);
      final outResp = await outReq.close();
      req.response.statusCode = outResp.statusCode;
      outResp.headers.forEach((name, values) {
        for (final v in values) {
          req.response.headers.add(name, v);
        }
      });
      await req.response.addStream(outResp);
      await req.response.close();
    } catch (_) {
      try {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } catch (_) {}
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _proxyWebSocket(HttpRequest req) async {
    nodeWsDialTimes.add(DateTime.now().toUtc());
    late final WebSocket downstream;
    try {
      downstream = await WebSocketTransformer.upgrade(req);
    } catch (_) {
      return;
    }
    _openSockets.add(downstream);

    final upstreamScheme = upstreamBaseUri.scheme == 'https' ? 'wss' : 'ws';
    final upstreamWsUri = upstreamBaseUri
        .replace(scheme: upstreamScheme)
        .resolveUri(req.uri);
    final headers = <String, Object>{};
    final auth = req.headers.value(HttpHeaders.authorizationHeader);
    if (auth != null) {
      headers[HttpHeaders.authorizationHeader] = auth;
    }

    WebSocket? upstream;
    try {
      upstream = await WebSocket.connect(
        upstreamWsUri.toString(),
        headers: headers,
      );
      _openSockets.add(upstream);
    } catch (_) {
      await downstream.close(WebSocketStatus.internalServerError, 'upstream err');
      return;
    }

    if (_closed ||
        downstream.readyState != WebSocket.open ||
        upstream.readyState != WebSocket.open) {
      try {
        await downstream.close();
      } catch (_) {}
      try {
        await upstream.close();
      } catch (_) {}
      return;
    }

    final currentMode = mode;
    var faultTriggered = false;

    void injectCloseIfNeeded() {
      if (faultTriggered) return;
      if (currentMode == _ProxyFaultMode.rejectWith1009) {
        faultTriggered = true;
        faultTriggerCount += 1;
        onBeforeInjectClose?.call();
        unawaited(
          downstream.close(WebSocketStatus.messageTooBig, 'injected 1009'),
        );
        unawaited(upstream?.close(WebSocketStatus.normalClosure, 'proxy drop'));
      } else if (currentMode == _ProxyFaultMode.abruptDisconnect) {
        faultTriggered = true;
        faultTriggerCount += 1;
        onBeforeInjectClose?.call();
        // Close without 1009 (simulates proxy masking 1009 into abnormal/1006 drop).
        unawaited(downstream.close());
        unawaited(upstream?.close());
      }
    }

    final downSub = downstream.listen(
      (data) {
        if (data is String) {
          totalWireBytes += utf8.encode(data).length;
          if (data.contains('"session.snapshot"')) {
            snapshotFramesObserved += 1;
          }
        } else if (data is List<int>) {
          totalWireBytes += data.length;
        }
        if (currentMode == _ProxyFaultMode.slowStall) {
          // Persist slowness/stall: swallow client frames so replies & heartbeat
          // acks never arrive, forcing watchdog timeout while fault persists.
          if (!faultTriggered) {
            faultTriggered = true;
            faultTriggerCount += 1;
          }
          return;
        }
        if (upstream != null && upstream.readyState == WebSocket.open) {
          try {
            upstream.add(data);
          } catch (_) {}
        }
        if (currentMode == _ProxyFaultMode.rejectWith1009 ||
            currentMode == _ProxyFaultMode.abruptDisconnect) {
          Timer(const Duration(milliseconds: 5), injectCloseIfNeeded);
        }
      },
      onDone: () {
        unawaited(upstream?.close(downstream.closeCode, downstream.closeReason));
      },
      onError: (_) {
        unawaited(upstream?.close());
      },
    );

    final upSub = upstream.listen(
      (data) {
        if (data is String) {
          totalWireBytes += utf8.encode(data).length;
        } else if (data is List<int>) {
          totalWireBytes += data.length;
        }
        if (currentMode == _ProxyFaultMode.slowStall) {
          // Only forward initial presence so the connection opens, then stall.
          if (data is String && data.contains('"node.presence"')) {
            if (downstream.readyState == WebSocket.open) {
              try {
                downstream.add(data);
              } catch (_) {}
            }
          }
          return;
        }
        if (downstream.readyState == WebSocket.open) {
          try {
            downstream.add(data);
          } catch (_) {}
        }
      },
      onDone: () {
        unawaited(
          downstream.close(upstream?.closeCode, upstream?.closeReason),
        );
      },
      onError: (_) {
        unawaited(downstream.close());
      },
    );

    await Future.any<void>(<Future<void>>[
      downstream.done.then((_) {}),
      upstream.done.then((_) {}),
    ]);
    await downSub.cancel();
    await upSub.cancel();
  }

  Future<void> close() async {
    _closed = true;
    final snapshot = List<WebSocket>.of(_openSockets);
    _openSockets.clear();
    for (final ws in snapshot) {
      try {
        await ws.close();
      } catch (_) {}
    }
    await _server.close(force: true);
  }
}

/// In-process real WebSocket Hub implementing the exact 16 MiB frame read limit
/// (`defaultMaxMessageSize = 16 << 20`) and `handleNodeRegister` auto-resubscribe
/// behavior used when `POLYGLOT_SERVER_BIN` is not provided in Dart-only CI.
final class _InProcess16MiBHub {
  _InProcess16MiBHub._(this._server);

  static const int maxMessageBytes = 16 << 20;

  final HttpServer _server;
  final Map<String, ({String id, String name})> _tokens =
      <String, ({String id, String name})>{};
  final Map<String, WebSocket> _peerSockets = <String, WebSocket>{};
  final Map<String, String> _nodeToPeer = <String, String>{};
  final Map<String, Set<String>> _subsByNodeSession = <String, Set<String>>{};
  int _seq = 0;

  Uri get baseUri => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<_InProcess16MiBHub> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final hub = _InProcess16MiBHub._(server);
    unawaited(hub._serve());
    return hub;
  }

  Future<void> _serve() async {
    await for (final req in _server) {
      if (req.uri.path == '/v1/health') {
        _writeJson(req.response, HttpStatus.ok, <String, Object?>{
          'ok': true,
          'service': 'polyglot-server',
          'version': '0.1.0-inproc',
          'protocolVersion': 1,
        });
        continue;
      }
      if (req.uri.path == '/v1/pair' && req.method == 'POST') {
        final id = 'dev_${++_seq}';
        final token = 'tok_$id';
        _tokens[token] = (id: id, name: 'Device $_seq');
        _writeJson(req.response, HttpStatus.created, <String, Object?>{
          'ok': true,
          'deviceId': id,
          'deviceName': 'Device $_seq',
          'role': 'dual',
          'token': token,
          'issuedAt': DateTime.now().toUtc().toIso8601String(),
        });
        continue;
      }
      if (req.uri.path == '/v1/pairing-codes' && req.method == 'POST') {
        _writeJson(req.response, HttpStatus.created, <String, Object?>{
          'ok': true,
          'code': 'PAIR-INPROC',
          'expiresAt': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 5))
              .toIso8601String(),
        });
        continue;
      }
      final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
      final token = auth.startsWith('Bearer ') ? auth.substring(7).trim() : '';
      final device = _tokens[token];
      if (device == null) {
        _writeJson(req.response, HttpStatus.unauthorized, const <String, Object?>{
          'ok': false,
          'error': 'Unauthorized',
        });
        continue;
      }
      if (req.uri.path == '/v1/ws' &&
          WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        unawaited(_handlePeer(device.id, ws));
        continue;
      }
      _writeJson(req.response, HttpStatus.notFound, const <String, Object?>{
        'ok': false,
        'error': 'not found',
      });
    }
  }

  void _safeSend(WebSocket ws, String data) {
    if (ws.readyState != WebSocket.open) return;
    try {
      ws.add(data);
    } catch (_) {}
  }

  Future<void> _handlePeer(String peerId, WebSocket ws) async {
    _peerSockets[peerId] = ws;
    _safeSend(
      ws,
      jsonEncode(<String, Object?>{
        'version': 1,
        'id': 'pres_${++_seq}',
        'type': 'node.presence',
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'payload': const <String, Object?>{'nodes': <Object?>[]},
      }),
    );

    try {
      await for (final raw in ws) {
        if (raw is! String) continue;
        final byteLen = utf8.encode(raw).length;
        if (byteLen > maxMessageBytes) {
          try {
            await ws.close(
              WebSocketStatus.messageTooBig,
              'read limited at ${maxMessageBytes + 1} bytes',
            );
          } catch (_) {}
          return;
        }
        final decoded = (jsonDecode(raw) as Map<Object?, Object?>)
            .cast<String, Object?>();
        final type = (decoded['type'] as String?) ?? '';
        final payload =
            (decoded['payload'] as Map<Object?, Object?>?)
                ?.cast<String, Object?>() ??
            const <String, Object?>{};
        final id = (decoded['id'] as String?) ?? '';

        if (type == 'node.register') {
          final nodeId = (payload['nodeId'] as String?) ?? peerId;
          _nodeToPeer[nodeId] = peerId;
          // Mirror polyglot-server handleNodeRegister auto-resubscribe for active subs.
          for (final entry in _subsByNodeSession.entries) {
            if (entry.value.isEmpty) continue;
            final parts = entry.key.split('\u0000');
            if (parts.length == 2 && parts[0] == nodeId) {
              _safeSend(
                ws,
                jsonEncode(<String, Object?>{
                  'version': 1,
                  'id': 'autosub_${++_seq}',
                  'type': 'session.subscribe',
                  'nodeId': nodeId,
                  'timestamp': DateTime.now().toUtc().toIso8601String(),
                  'payload': <String, Object?>{
                    'nodeId': nodeId,
                    'sessionId': parts[1],
                  },
                }),
              );
            }
          }
        } else if (type == 'session.subscribe') {
          final nodeId =
              (payload['nodeId'] as String?) ??
              (decoded['nodeId'] as String?) ??
              '';
          final sessionId = (payload['sessionId'] as String?) ?? '';
          final key = '$nodeId\u0000$sessionId';
          _subsByNodeSession.putIfAbsent(key, () => <String>{}).add(peerId);
          _safeSend(
            ws,
            jsonEncode(<String, Object?>{
              'version': 1,
              'id': 'ack_${++_seq}',
              'correlationId': id,
              'type': 'ack',
              'timestamp': DateTime.now().toUtc().toIso8601String(),
              'payload': const <String, Object?>{'ok': true},
            }),
          );
          final targetPeer = _nodeToPeer[nodeId];
          final targetWs = targetPeer != null ? _peerSockets[targetPeer] : null;
          if (targetWs != null) {
            _safeSend(targetWs, raw);
          }
        } else if (type == 'node.heartbeat') {
          _safeSend(
            ws,
            jsonEncode(<String, Object?>{
              'version': 1,
              'id': 'hb_${++_seq}',
              'correlationId': id,
              'type': 'ack',
              'timestamp': DateTime.now().toUtc().toIso8601String(),
              'payload': const <String, Object?>{'ok': true},
            }),
          );
        } else if (type == 'session.snapshot') {
          final nodeId = (decoded['nodeId'] as String?) ?? '';
          final header = (payload['header'] as Map<Object?, Object?>?)
              ?.cast<String, Object?>();
          final sessionId =
              (header?['id'] as String?) ??
              (payload['sessionId'] as String?) ??
              '';
          final subs = _subsByNodeSession['$nodeId\u0000$sessionId'];
          if (subs != null) {
            for (final subPeer in List<String>.of(subs)) {
              final subWs = _peerSockets[subPeer];
              if (subWs != null) {
                _safeSend(subWs, raw);
              }
            }
          }
        }
      }
    } catch (_) {
    } finally {
      if (_peerSockets[peerId] == ws) {
        _peerSockets.remove(peerId);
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
    final sockets = List<WebSocket>.of(_peerSockets.values);
    _peerSockets.clear();
    for (final ws in sockets) {
      try {
        await ws.close();
      } catch (_) {}
    }
    await _server.close(force: true);
  }
}

final class _StubProcessRunner implements ProcessRunner {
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
  }) async => throw UnsupportedError('Not used in sustained-fault test');
}

Future<int> _allocateFreePort() async {
  final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = srv.port;
  await srv.close();
  return port;
}

Future<({Process proc, String pairingCode, Uri baseUri})>
_startRealPolyglotServer({
  required String binaryPath,
  required String dataDir,
}) async {
  final port = await _allocateFreePort();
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
  final baseUri = Uri.parse('http://127.0.0.1:$port');
  const client = HubRelayClient();
  for (var i = 0; i < 60; i++) {
    try {
      await client.checkHealth(baseUri);
      break;
    } catch (_) {
      final tick = Completer<void>();
      Timer(const Duration(milliseconds: 25), tick.complete);
      await tick.future;
    }
  }
  return (proc: proc, pairingCode: code, baseUri: baseUri);
}

Future<void> _waitForWindow(Duration duration) {
  final completer = Completer<void>();
  Timer(duration, completer.complete);
  return completer.future;
}

void main() {
  final serverBin = Platform.environment['POLYGLOT_SERVER_BIN'] ?? '';
  final useRealGoServer = serverBin.isNotEmpty && File(serverBin).existsSync();

  group('Sustained fault quietness (Real Hub + Real Client Transport)', () {
    test(
      'oversized 19 MiB session stays quiet without reconnect/traffic/memory storm',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final tmpDir = Directory.systemTemp.createTempSync(
          'polyglot_fault_oversized_',
        );
        Process? serverProc;
        _InProcess16MiBHub? inprocHub;
        _FaultInjectingWsProxy? proxy;
        late final HubRelayService desktopHost;
        late final HubClientTransport subscriber;

        try {
          late final Uri hubBaseUri;
          late final String pairCode1;
          if (useRealGoServer) {
            final boot = await _startRealPolyglotServer(
              binaryPath: serverBin,
              dataDir: p.join(tmpDir.path, 'hub_data'),
            );
            serverProc = boot.proc;
            hubBaseUri = boot.baseUri;
            pairCode1 = boot.pairingCode;
          } else {
            inprocHub = await _InProcess16MiBHub.start();
            hubBaseUri = inprocHub.baseUri;
            pairCode1 = 'PAIR-INPROC';
          }

          proxy = await _FaultInjectingWsProxy.start(
            upstreamBaseUri: hubBaseUri,
            mode: _ProxyFaultMode.passthrough,
          );

          final settingsService = SettingsService(
            store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
          );
          final db = PolyglotDatabase.inMemory();
          final workspaceService = WorkspaceService(
            settingsService: settingsService,
          );
          final runner = _StubProcessRunner();
          final fakeEngine = FakeAcpdEngineBridge();
          final logBuffer = LogBuffer();
          final agentRegistry = AgentRegistry(
            processRunner: runner,
            settingsService: settingsService,
            database: db,
            logBuffer: logBuffer,
          )..attachAcpdEngineBridge(fakeEngine.bridge);
          final sessionManager = SessionManager(
            processRunner: runner,
            eventBus: AgentStateEventBus(),
            logBuffer: logBuffer,
            database: db,
            agentRegistry: agentRegistry,
            acpdEngineBridge: fakeEngine.bridge,
          );

          desktopHost = HubRelayService(
            settingsService: settingsService,
            workspaceService: workspaceService,
            agentRegistry: agentRegistry,
            getSessionManager: () => sessionManager,
            heartbeatInterval: const Duration(seconds: 25),
            heartbeatTimeout: const Duration(seconds: 12),
            initialReconnectDelay: const Duration(milliseconds: 50),
            maxReconnectDelay: const Duration(milliseconds: 400),
            autoReconnect: true,
          );

          // Populate a session mirroring the 2026-12-30 incident: 3 tool calls
          // with large inline base64 image payloads totaling ~19 MiB (> 16 MiB Hub cap).
          const oversizedSessionId = 'sess-oversized-19m';
          final now = DateTime.utc(2026, 12, 30, 0, 32);
          final chunk33M = 'A' * (3300 * 1024); // ~3.3 MiB each field -> ~6.6 MiB per entry
          final entries = <TranscriptEntry>[
            UserPromptEntry(id: 'u-0', timestamp: now, text: 'start'),
            for (var i = 0; i < 3; i++)
              ToolCallEntry(
                id: 'tool_big_$i',
                timestamp: now.add(Duration(minutes: i + 1)),
                toolCallId: 'tc_big_$i',
                title: 'generate_image_$i',
                kind: 'other',
                status: ToolCallStatus.completed,
                content: <ToolCallContent>[
                  ToolCallBlockContent(
                    ContentBlock.fromJson(<String, Object?>{
                      'type': 'image',
                      'mimeType': 'image/png',
                      'data': chunk33M,
                    }),
                  ),
                ],
                rawOutput: <String, Object?>{'result': chunk33M},
              ),
          ];
          db.saveSession(
            SessionSnapshot(
              id: oversizedSessionId,
              agentProfileId: AgentPresets.agy().id,
              workspacePath: tmpDir.path,
              title: 'Oversized Snapshot Session',
              status: SessionStatus.idle,
              entries: entries,
              createdAt: now,
              updatedAt: now.add(const Duration(minutes: 5)),
            ),
          );
          sessionManager.restoreFromDatabase(lazyLoadEntries: true);

          await desktopHost.pairWithCode(
            serverUrl: proxy.baseUrl,
            pairingCode: pairCode1,
            deviceName: 'Desktop Oversized Host',
          );

          // Mint a second pairing code and connect a real HubClientTransport subscriber.
          final minted = await desktopHost.mintPairingCode(
            ttlSeconds: 180,
            label: 'Fault Subscriber',
          );
          const relayClient = HubRelayClient();
          final subPair = await relayClient.pair(
            hubBaseUri,
            pairingCode: minted.pairingCode,
            deviceName: 'Fault Subscriber',
            role: 'client',
          );

          var targetNodeWasOnline = true;
          subscriber = HubClientTransport(
            configProvider: () => HubClientConnectionConfig(
              serverUrl: hubBaseUri.toString(),
              token: subPair.token,
              localNodeId: subPair.deviceId,
              localDeviceName: 'Fault Subscriber',
              registerAsNode: false,
            ),
            autoReconnect: false,
            onStateChanged: () {
              // Mirror real polyglot-mobile PdaController presence handling:
              // when the watched host node transitions offline -> online, re-subscribe.
              final hostOnline = subscriber.allNodes.any(
                (n) => n.nodeId == desktopHost.localNodeId && n.online,
              );
              if (hostOnline && !targetNodeWasOnline && subscriber.isConnected) {
                subscriber.subscribeRemoteSession(
                  desktopHost.localNodeId,
                  oversizedSessionId,
                  trigger: HubSubscribeTrigger.auto,
                );
              }
              targetNodeWasOnline = hostOnline;
            },
          );
          await subscriber.connect();

          final rssStart = ProcessInfo.currentRss;
          final windowStart = DateTime.now().toUtc();
          proxy.totalWireBytes = 0;

          // Subscribe to the 19 MiB session and observe for a sustained window.
          subscriber.subscribeRemoteSession(
            desktopHost.localNodeId,
            oversizedSessionId,
            trigger: HubSubscribeTrigger.manual,
          );

          const totalWindow = Duration(milliseconds: 1400);
          final midpoint = windowStart.add(const Duration(milliseconds: 700));
          await _waitForWindow(totalWindow);

          final secondHalfReconnects = proxy.nodeWsDialTimes
              .where((t) => t.isAfter(midpoint))
              .length;
          final rssDelta = ProcessInfo.currentRss - rssStart;

          _expectQuietUnderSustainedFault(
            faultName: 'oversized_19MiB_snapshot',
            faultTriggerCount: proxy.snapshotFramesObserved,
            minFaultTriggers: 1,
            secondHalfReconnects: secondHalfReconnects,
            maxSecondHalfReconnects: 1,
            totalWireBytes: proxy.totalWireBytes,
            maxWireBytes: 24 * 1024 * 1024, // bounded below 2x16MiB storm
            rssDeltaBytes: rssDelta,
            maxRssDeltaBytes: 160 * 1024 * 1024,
          );
        } finally {
          subscriber.dispose();
          desktopHost.dispose();
          await proxy?.close();
          await inprocHub?.close();
          serverProc?.kill();
          await serverProc?.exitCode;
          if (tmpDir.existsSync()) {
            try {
              tmpDir.deleteSync(recursive: true);
            } catch (_) {}
          }
        }
      }, PassthroughHttpOverrides()),
    );

    for (final spec in <({String name, _ProxyFaultMode mode, bool advance33s})>[
      (
        name: 'persistent_rejected_1009_33s_dwell',
        mode: _ProxyFaultMode.rejectWith1009,
        advance33s: true,
      ),
      (
        name: 'persistent_proxy_masked_disconnect_1006',
        mode: _ProxyFaultMode.abruptDisconnect,
        advance33s: false,
      ),
      (
        name: 'persistent_slow_stall_watchdog',
        mode: _ProxyFaultMode.slowStall,
        advance33s: false,
      ),
    ]) {
      test(
        '${spec.name} settles to bounded reconnect rate, traffic, and memory',
        () => HttpOverrides.runWithHttpOverrides(() async {
          final tmpDir = Directory.systemTemp.createTempSync(
            'polyglot_fault_${spec.name}_',
          );
          Process? serverProc;
          _InProcess16MiBHub? inprocHub;
          _FaultInjectingWsProxy? proxy;
          late final HubClientTransport transport;

          try {
            late final Uri hubBaseUri;
            late final String pairCode;
            if (useRealGoServer) {
              final boot = await _startRealPolyglotServer(
                binaryPath: serverBin,
                dataDir: p.join(tmpDir.path, 'hub_data'),
              );
              serverProc = boot.proc;
              hubBaseUri = boot.baseUri;
              pairCode = boot.pairingCode;
            } else {
              inprocHub = await _InProcess16MiBHub.start();
              hubBaseUri = inprocHub.baseUri;
              pairCode = 'PAIR-INPROC';
            }

            const relayClient = HubRelayClient();
            final paired = await relayClient.pair(
              hubBaseUri,
              pairingCode: pairCode,
              deviceName: 'Fault Client ${spec.name}',
              role: 'dual',
            );

            var fakeNow = DateTime.utc(2026, 12, 30, 0, 40, 0);
            proxy = await _FaultInjectingWsProxy.start(
              upstreamBaseUri: hubBaseUri,
              mode: spec.mode,
              onBeforeInjectClose: spec.advance33s
                  ? () {
                      // Advance controllable clock by 33s per connection dwell.
                      fakeNow = fakeNow.add(const Duration(seconds: 33));
                    }
                  : null,
            );

            transport = HubClientTransport(
              configProvider: () => HubClientConnectionConfig(
                serverUrl: proxy!.baseUrl,
                token: paired.token,
                localNodeId: paired.deviceId,
                localDeviceName: 'Fault Client',
                registerAsNode: true,
              ),
              shouldReconnect: () => true,
              heartbeatInterval: const Duration(milliseconds: 60),
              heartbeatTimeout: const Duration(milliseconds: 100),
              initialReconnectDelay: const Duration(milliseconds: 40),
              maxReconnectDelay: const Duration(milliseconds: 640),
              autoReconnect: true,
              clock: () => fakeNow,
              onConnected: ({
                required config,
                required isAutoReconnect,
                required preserveMirrors,
              }) {
                transport.sendIfOpen(
                  HubEnvelope(
                    type: HubMessageType.nodeRegister,
                    nodeId: config.localNodeId,
                    payload: <String, Object?>{
                      'nodeId': config.localNodeId,
                      'name': config.localDeviceName,
                      'kind': 'desktop',
                      'platform': 'test',
                      'appVersion': '1.0.0',
                      'protocolVersion': 1,
                    },
                  ),
                );
                transport.markRegisteredAsNode();
              },
            );

            final rssStart = ProcessInfo.currentRss;
            final windowStart = DateTime.now().toUtc();
            await transport.connect();

            // Observe for 1.5s: with initial=40ms -> 80 -> 160 -> 320 -> 640ms,
            // fixed code quiets down to <= 2 dials in the second half (750ms..1500ms).
            // Pre-incident code resets backoff on every open -> 5..15+ dials in second half.
            const totalWindow = Duration(milliseconds: 1500);
            final midpoint = windowStart.add(const Duration(milliseconds: 750));
            await _waitForWindow(totalWindow);

            final secondHalfReconnects = proxy.nodeWsDialTimes
                .where((t) => t.isAfter(midpoint))
                .length;
            final rssDelta = ProcessInfo.currentRss - rssStart;

            _expectQuietUnderSustainedFault(
              faultName: spec.name,
              faultTriggerCount: proxy.faultTriggerCount,
              minFaultTriggers: 3,
              secondHalfReconnects: secondHalfReconnects,
              maxSecondHalfReconnects: 2,
              totalWireBytes: proxy.totalWireBytes,
              maxWireBytes: 2 * 1024 * 1024,
              rssDeltaBytes: rssDelta,
              maxRssDeltaBytes: 64 * 1024 * 1024,
            );
          } finally {
            transport.dispose();
            await proxy?.close();
            await inprocHub?.close();
            serverProc?.kill();
            await serverProc?.exitCode;
            if (tmpDir.existsSync()) {
              try {
                tmpDir.deleteSync(recursive: true);
              } catch (_) {}
            }
          }
        }, PassthroughHttpOverrides()),
      );
    }
  });
}
