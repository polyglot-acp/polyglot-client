import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

final class _FakeHubServer {
  _FakeHubServer._(this._server);

  final HttpServer _server;
  final List<WebSocket> sockets = <WebSocket>[];
  final List<HubEnvelope> received = <HubEnvelope>[];
  final Map<String, List<int>> uploadedChunks = <String, List<int>>{};
  final Map<String, ({Uint8List bytes, String contentType, String? etag})>
  uploadedFileStreams =
      <String, ({Uint8List bytes, String contentType, String? etag})>{};
  int? nextRawFileErrorStatus;
  String? nextRawFileErrorCode;
  String? nextRawFileErrorRawBody;
  Uint8List rawFileResponseBytes = Uint8List.fromList(<int>[137, 80, 78, 71]);
  String rawFileResponseMime = 'image/png';
  String? rawFileResponseEtag = '"etag-1"';
  bool rawFileChunkedResponse = false;
  bool stallFileStreamUploads = false;
  Map<String, String> lastRawFileQuery = const <String, String>{};

  bool rejectAuth = false;
  bool respondHeartbeat = true;
  bool failNextRpcWithError = false;
  int failNextChunkUploadsWith503 = 0;
  bool holdRpcReplies = false;
  int connectCount = 0;
  int nodesListCount = 0;

  void Function(WebSocket socket, HubEnvelope env)? onEnvelope;
  void Function()? onNodesListed;

  Uri get baseUri => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<_FakeHubServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final hub = _FakeHubServer._(server);
    unawaited(hub._serve());
    return hub;
  }

  Future<void> _serve() async {
    await for (final req in _server) {
      final path = req.uri.path;
      if (path == '/v1/health') {
        await _sendJson(req.response, <String, Object?>{
          'ok': true,
          'service': 'polyglot-server',
          'version': '0.1.0-test',
          'protocolVersion': kHubProtocolVersion,
          'onlineNodes': 1,
        });
        continue;
      }
      if (path == '/v1/pair' && req.method == 'POST') {
        final body = await _readJson(req);
        await _sendJson(req.response, <String, Object?>{
          'deviceId': 'dev-mobile-1',
          'deviceName': body['deviceName'] ?? 'Phone',
          'role': body['role'] ?? 'client',
          'token': 'tok-example-123',
        });
        continue;
      }
      if (rejectAuth) {
        req.response.statusCode = HttpStatus.unauthorized;
        await _sendJson(req.response, <String, Object?>{
          'error': 'Invalid bearer token',
        });
        continue;
      }
      if (path == '/v1/nodes') {
        nodesListCount++;
        onNodesListed?.call();
        await _sendJson(req.response, <String, Object?>{
          'nodes': <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': 'node-desktop-1',
              'name': 'Workstation',
              'kind': 'desktop',
              'platform': 'windows',
              'online': true,
              'sessions': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'sess-1',
                  'nodeId': 'node-desktop-1',
                  'title': 'Existing session',
                  'agentId': 'codex',
                  'status': 'idle',
                },
              ],
            },
          ],
        });
        continue;
      }
      if (path == '/v1/pairing-codes' && req.method == 'POST') {
        await _sendJson(req.response, <String, Object?>{
          'pairingCode': 'PAIR-1234',
          'label': 'Android',
        });
        continue;
      }
      if (path.contains('/transfers/') &&
          path.endsWith('/chunks') &&
          req.method == 'PUT') {
        if (failNextChunkUploadsWith503 > 0) {
          failNextChunkUploadsWith503--;
          req.response.statusCode = HttpStatus.serviceUnavailable;
          await _sendJson(req.response, const <String, Object?>{
            'error': 'Temporary hub overload',
          });
          continue;
        }
        final transferId = path.split('/')[5];
        final offset = int.tryParse(req.uri.queryParameters['offset'] ?? '0') ?? 0;
        final builder = BytesBuilder();
        await for (final chunk in req) {
          builder.add(chunk);
        }
        final bytes = builder.takeBytes();
        uploadedChunks.putIfAbsent(transferId, () => <int>[]).addAll(bytes);
        await _sendJson(req.response, <String, Object?>{
          'transferId': transferId,
          'receivedOffset': offset + bytes.length,
        });
        continue;
      }
      if (path.endsWith('/files/raw') && req.method == 'GET') {
        lastRawFileQuery = Map<String, String>.of(req.uri.queryParameters);
        final incomingIfNoneMatch = req.headers
            .value(HttpHeaders.ifNoneMatchHeader)
            ?.trim();
        if (incomingIfNoneMatch != null &&
            incomingIfNoneMatch.isNotEmpty &&
            rawFileResponseEtag != null &&
            incomingIfNoneMatch == rawFileResponseEtag) {
          req.response.statusCode = HttpStatus.notModified;
          req.response.headers.set(
            HttpHeaders.etagHeader,
            rawFileResponseEtag!,
          );
          await req.response.close();
          continue;
        }
        if (nextRawFileErrorStatus != null) {
          final status = nextRawFileErrorStatus!;
          final code = nextRawFileErrorCode ?? 'stream_error';
          final rawBody = nextRawFileErrorRawBody;
          nextRawFileErrorStatus = null;
          nextRawFileErrorCode = null;
          nextRawFileErrorRawBody = null;
          req.response.statusCode = status;
          if (rawBody != null) {
            req.response.headers.contentType = ContentType.text;
            req.response.write(rawBody);
            await req.response.close();
            continue;
          }
          await _sendJson(req.response, <String, Object?>{
            'ok': false,
            'code': code,
            'error': 'Simulated HTTP $status',
          });
          continue;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(
          HttpHeaders.contentTypeHeader,
          rawFileResponseMime,
        );
        if (rawFileResponseEtag != null) {
          req.response.headers.set(
            HttpHeaders.etagHeader,
            rawFileResponseEtag!,
          );
        }
        if (!rawFileChunkedResponse) {
          req.response.contentLength = rawFileResponseBytes.length;
        }
        req.response.add(rawFileResponseBytes);
        await req.response.close();
        continue;
      }
      if (path.contains('/file-streams/') && req.method == 'PUT') {
        if (stallFileStreamUploads) {
          // Intentionally never consume request body or close response to
          // simulate a stalled consumer / half-open blackhole.
          continue;
        }
        final streamId = path.split('/').last;
        final builder = BytesBuilder(copy: false);
        await for (final chunk in req) {
          builder.add(chunk);
        }
        uploadedFileStreams[streamId] = (
          bytes: builder.takeBytes(),
          contentType:
              req.headers.value(HttpHeaders.contentTypeHeader) ??
              'application/octet-stream',
          etag: req.headers.value(HttpHeaders.etagHeader),
        );
        await _sendJson(req.response, <String, Object?>{
          'ok': true,
          'streamId': streamId,
        });
        continue;
      }
      if (path == '/v1/ws') {
        connectCount++;
        final socket = await WebSocketTransformer.upgrade(req);
        sockets.add(socket);
        socket.listen((raw) {
          if (raw is! String) return;
          final decoded = jsonDecode(raw) as Map<String, Object?>;
          final env = HubEnvelope.fromJson(decoded);
          received.add(env);
          _handleWsFrame(socket, env);
        });
        continue;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    }
  }

  void _handleWsFrame(WebSocket socket, HubEnvelope env) {
    if (onEnvelope != null) {
      onEnvelope!(socket, env);
    }
    if (holdRpcReplies && env.type != HubMessageType.nodeHeartbeat) {
      return;
    }
    if (failNextRpcWithError && env.type != HubMessageType.nodeHeartbeat) {
      failNextRpcWithError = false;
      sendTo(
        socket,
        HubEnvelope(
          type: HubMessageType.error,
          correlationId: env.id,
          payload: const <String, Object?>{
            'code': 'node_offline',
            'message': 'Peer offline',
          },
        ),
      );
      return;
    }
    switch (env.type) {
      case HubMessageType.nodeHeartbeat:
        if (respondHeartbeat) {
          sendTo(
            socket,
            HubEnvelope(
              type: HubMessageType.nodeHeartbeat,
              correlationId: env.id,
              payload: const <String, Object?>{'ok': true},
            ),
          );
        }
      case HubMessageType.sessionCreate:
        final initialPrompt = env.payload['initialPrompt'] as String?;
        final hasInitialPrompt =
            initialPrompt != null && initialPrompt.trim().isNotEmpty;
        sendTo(
          socket,
          HubEnvelope(
            type: HubMessageType.ack,
            correlationId: env.id,
            payload: <String, Object?>{
              'dispatched': hasInitialPrompt,
              'session': <String, Object?>{
                'id': 'sess-new',
                'nodeId': env.nodeId ?? 'node-desktop-1',
                'title': env.payload['title'] ?? 'New session',
                'agentId': env.payload['agentId'] ?? 'codex',
                'status': hasInitialPrompt ? 'running' : 'idle',
              },
            },
          ),
        );
      case HubMessageType.sessionEntriesPage:
        sendTo(
          socket,
          HubEnvelope(
            type: HubMessageType.sessionEntriesPageResult,
            correlationId: env.id,
            payload: <String, Object?>{
              'sessionId': env.payload['sessionId'] ?? 'sess-new',
              'entries': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'e-1',
                  'seq': 10,
                  'type': 'user_prompt',
                  'timestamp': '2026-01-01T00:00:00Z',
                  'text': 'hello',
                  'textSlice': <String, Object?>{
                    'offsetBytes': 0,
                    'lengthBytes': 5,
                    'totalBytes': 5,
                    'isComplete': true,
                  },
                },
              ],
              'hasMoreBefore': true,
              'nextBeforeCursor': <String, Object?>{
                'entrySeq': 10,
                'textEndByte': null,
              },
              'totalEntryCount': 42,
            },
          ),
        );
      case HubMessageType.nodeFileRead:
        sendTo(
          socket,
          HubEnvelope(
            type: HubMessageType.ack,
            correlationId: env.id,
            payload: <String, Object?>{
              'file': <String, Object?>{
                'path': env.payload['path'],
                'resolvedPath': env.payload['path'],
                'exists': true,
                'isBinary': false,
                'mimeType': 'text/plain',
                'text': 'content-v${received.length}',
              },
            },
          ),
        );
      case HubMessageType.nodeFileWrite:
        sendTo(
          socket,
          HubEnvelope(
            type: HubMessageType.ack,
            correlationId: env.id,
            payload: const <String, Object?>{'ok': true},
          ),
        );
      case HubMessageType.nodeFileTransferInit:
        sendTo(
          socket,
          HubEnvelope(
            type: HubMessageType.ack,
            correlationId: env.id,
            payload: <String, Object?>{
              'transferId': env.payload['transferId'],
              'chunkSize': 16 * 1024,
              'maxBytes': 50 * 1024 * 1024,
              'resumeOffset': 0,
            },
          ),
        );
      case HubMessageType.nodeFileTransferCommit:
        final tid = env.payload['transferId'] as String? ?? '';
        sendTo(
          socket,
          HubEnvelope(
            type: HubMessageType.ack,
            correlationId: env.id,
            payload: <String, Object?>{
              'file': <String, Object?>{
                'resolvedPath': '/tmp/staged/$tid.txt',
                'displayName': 'sample.txt',
                'byteSize': uploadedChunks[tid]?.length ?? 0,
                'isImage': false,
              },
            },
          ),
        );
      case HubMessageType.nodeSkillsList:
        sendTo(
          socket,
          HubEnvelope(
            type: HubMessageType.ack,
            correlationId: env.id,
            payload: const <String, Object?>{
              'skills': <Map<String, Object?>>[
                <String, Object?>{
                  'slug': 'seek-truth',
                  'name': 'Seek Truth',
                  'description': 'Engineering guardrail',
                },
              ],
              'commands': <Map<String, Object?>>[
                <String, Object?>{
                  'name': 'compact',
                  'description': 'Compact session',
                },
              ],
            },
          ),
        );
      case HubMessageType.sendToSession:
        sendTo(
          socket,
          HubEnvelope(
            type: HubMessageType.sendToSessionResult,
            correlationId: env.id,
            payload: const <String, Object?>{
              'ok': true,
              'sessionId': 'sess-1',
            },
          ),
        );
      default:
        break;
    }
  }

  void sendTo(WebSocket socket, HubEnvelope env) {
    if (socket.readyState == WebSocket.open) {
      socket.add(jsonEncode(env.toJson()));
    }
  }

  Future<void> closeAllSockets() async {
    for (final s in List<WebSocket>.of(sockets)) {
      await s.close();
    }
    sockets.clear();
  }

  Future<void> close() async {
    await closeAllSockets();
    await _server.close(force: true);
  }

  static Future<Map<String, Object?>> _readJson(HttpRequest req) async {
    final text = await utf8.decoder.bind(req).join();
    if (text.trim().isEmpty) return const <String, Object?>{};
    return (jsonDecode(text) as Map).cast<String, Object?>();
  }

  static Future<void> _sendJson(
    HttpResponse res,
    Map<String, Object?> payload,
  ) async {
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(payload));
    await res.close();
  }
}

void main() {
  group('HubClientTransport (pure-Dart host-free)', () {
    late _FakeHubServer hub;

    setUp(() async {
      hub = await _FakeHubServer.start();
    });

    tearDown(() async {
      await hub.close();
    });

    test('pairs, connects, lists nodes, executes correlated RPCs & file cache', () async {
      final unhandled = <HubEnvelope>[];
      final inventoryUpdates = <String>[];
      final inventoryDone = Completer<void>();
      final snapshotDone = Completer<void>();
      late HubClientConnectionConfig currentConfig;

      final transport = HubClientTransport(
        configProvider: () => currentConfig,
        onUnhandledEnvelope: (env) {
          unhandled.add(env);
          if (env.type == HubMessageType.sessionSnapshot &&
              !snapshotDone.isCompleted) {
            snapshotDone.complete();
          }
        },
        onNodeInventorySessions: (nodeId, sessions) {
          inventoryUpdates.add('$nodeId:${sessions.length}');
          if (!inventoryDone.isCompleted) {
            inventoryDone.complete();
          }
        },
      );
      addTearDown(transport.dispose);

      final health = await transport.testConnection(hub.baseUri.toString());
      expect(health.ok, isTrue);
      expect(health.protocolVersion, kHubProtocolVersion);

      final pair = await transport.pairWithCode(
        serverUrl: hub.baseUri.toString(),
        pairingCode: 'PAIR-CODE',
        deviceName: 'Pixel PDA',
        role: 'client',
      );
      expect(pair.deviceId, 'dev-mobile-1');

      currentConfig = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: pair.token,
        localNodeId: pair.deviceId,
        localDeviceName: pair.deviceName,
      );

      await transport.connect();
      expect(transport.isConnected, isTrue);
      expect(transport.remoteNodes().map((n) => n.nodeId), ['node-desktop-1']);

      final code = await transport.mintPairingCode(label: 'Tablet');
      expect(code.pairingCode, 'PAIR-1234');

      // Session create updates local node directory.
      final created = await transport.createRemoteSession(
        nodeId: 'node-desktop-1',
        agentId: 'codex',
        title: 'Mobile Task',
      );
      expect(created.id, 'sess-new');
      expect(
        transport.findKnownSessionHeader('node-desktop-1', 'sess-new')?.title,
        'Mobile Task',
      );

      // Atomic create + initialPrompt dispatch reports dispatched: true.
      final atomic = await transport.createRemoteSessionWithResult(
        nodeId: 'node-desktop-1',
        agentId: 'codex',
        title: 'Atomic Task',
        initialPrompt: 'Run diagnostics',
        reasoningEffort: 'high',
      );
      expect(atomic.session.id, 'sess-new');
      expect(atomic.dispatched, isTrue);

      // Entries pagination.
      final page = await transport.fetchRemoteSessionEntriesPage(
        nodeId: 'node-desktop-1',
        sessionId: 'sess-new',
      );
      expect(page.entries.length, 1);
      expect(page.hasMoreBefore, isTrue);
      expect(page.nextBeforeCursor?.entrySeq, 10);
      expect(page.totalEntryCount, 42);

      // Remote skills raw listing.
      final skillsRaw = await transport.listRemoteSkillsRaw(
        nodeId: 'node-desktop-1',
      );
      expect(skillsRaw.skills.single.slug, 'seek-truth');
      expect(skillsRaw.commands.single.name, 'compact');

      // Remote file read caches result until writeRemoteFile invalidates it.
      final firstRead = await transport.readRemoteFile(
        nodeId: 'node-desktop-1',
        path: 'README.md',
      );
      final cachedRead = await transport.readRemoteFile(
        nodeId: 'node-desktop-1',
        path: 'README.md',
      );
      expect(cachedRead.text, firstRead.text);

      await transport.writeRemoteFile(
        nodeId: 'node-desktop-1',
        path: 'README.md',
        text: 'updated',
      );
      final afterWriteRead = await transport.readRemoteFile(
        nodeId: 'node-desktop-1',
        path: 'README.md',
      );
      expect(afterWriteRead.text, isNot(firstRead.text));

      // Chunked file upload.
      final progress = <int>[];
      final payloadBytes = List<int>.generate(24 * 1024, (i) => i % 251);
      final staged = await transport.uploadFileToRemoteNode(
        nodeId: 'node-desktop-1',
        filename: 'sample.txt',
        bytes: payloadBytes,
        transferId: 'xfer_test_1',
        onProgress: progress.add,
      );
      expect(staged.byteSize, payloadBytes.length);
      expect(progress.first, 0);
      expect(progress.last, 100);

      // Cross-device dispatch RPC.
      final dispatchRes = await transport.dispatchToRemoteSession(
        targetNodeId: 'node-desktop-1',
        prompt: 'run checks',
      );
      expect(dispatchRes['ok'], isTrue);

      // Hub error rejects correlated RPC cleanly.
      hub.failNextRpcWithError = true;
      await expectLater(
        transport.listRemoteSkillsRaw(nodeId: 'node-desktop-1'),
        throwsA(
          isA<HubRelayException>().having((e) => e.code, 'code', 'node_offline'),
        ),
      );

      // Incoming node.inventory + unhandled session.snapshot dispatch cleanly.
      final serverSocket = hub.sockets.single;
      hub.sendTo(
        serverSocket,
        HubEnvelope(
          type: HubMessageType.nodeInventory,
          nodeId: 'node-desktop-1',
          payload: const <String, Object?>{
            'nodeId': 'node-desktop-1',
            'sessions': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'sess-9',
                'nodeId': 'node-desktop-1',
                'title': 'Updated',
                'agentId': 'codex',
                'status': 'running',
              },
            ],
          },
        ),
      );
      hub.sendTo(
        serverSocket,
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-desktop-1',
          payload: const <String, Object?>{'sessionId': 'sess-9', 'seq': 3},
        ),
      );

      await Future.wait(<Future<void>>[
        inventoryDone.future.timeout(const Duration(seconds: 2)),
        snapshotDone.future.timeout(const Duration(seconds: 2)),
      ]);
      expect(inventoryUpdates, contains('node-desktop-1:1'));
      expect(unhandled.map((e) => e.type), contains(HubMessageType.sessionSnapshot));

      await transport.disconnect(clearError: true);
      expect(transport.connectionState, HubRelayConnectionState.disconnected);
    });

    test('reconnects automatically on unexpected drop and heartbeat timeout', () async {
      final reconnected = Completer<void>();
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-1',
        localNodeId: 'node-self',
        registerAsNode: true,
      );
      final transport = HubClientTransport(
        configProvider: () => config,
        heartbeatInterval: const Duration(milliseconds: 40),
        heartbeatTimeout: const Duration(milliseconds: 80),
        initialReconnectDelay: const Duration(milliseconds: 30),
        maxReconnectDelay: const Duration(milliseconds: 100),
        onConnected: ({required config, required isAutoReconnect, required preserveMirrors}) {
          if (isAutoReconnect && !reconnected.isCompleted) {
            reconnected.complete();
          }
        },
      );
      addTearDown(transport.dispose);

      await transport.connect();
      transport.markRegisteredAsNode();
      expect(hub.connectCount, 1);

      // Stop answering heartbeats -> watchdog should close & auto-reconnect.
      hub.respondHeartbeat = false;
      await reconnected.future.timeout(const Duration(seconds: 3));
      expect(hub.connectCount, greaterThanOrEqualTo(2));
      expect(transport.isConnected, isTrue);
    });

    test('does not auto-reconnect on HTTP 401 auth failure', () async {
      hub.rejectAuth = true;
      final logs = <String>[];
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'revoked-token',
      );
      final transport = HubClientTransport(
        configProvider: () => config,
        initialReconnectDelay: const Duration(milliseconds: 10),
        maxReconnectDelay: const Duration(milliseconds: 20),
        onLog: logs.add,
      );
      addTearDown(transport.dispose);

      await transport.connect();
      expect(transport.connectionState, HubRelayConnectionState.error);
      expect(transport.lastError, contains('401'));
      expect(
        logs.any((l) => l.contains('Scheduling Relay Hub reconnect')),
        isFalse,
      );
      expect(hub.connectCount, 0);
    });

    test('reconnects on unexpected server socket drop preserving callback order', () async {
      final events = <String>[];
      final reconnected = Completer<void>();
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-drop',
      );
      hub.onNodesListed = () => events.add('refreshNodes');
      final transport = HubClientTransport(
        configProvider: () => config,
        initialReconnectDelay: const Duration(milliseconds: 20),
        maxReconnectDelay: const Duration(milliseconds: 50),
        onUnexpectedDisconnect: () => events.add('unexpectedDisconnect'),
        onConnected: ({required config, required isAutoReconnect, required preserveMirrors}) {
          events.add('onConnected:auto=$isAutoReconnect:preserve=$preserveMirrors');
        },
        onAfterConnectedRefresh: ({required isAutoReconnect, required preserveMirrors}) {
          events.add('onAfterRefresh:auto=$isAutoReconnect:preserve=$preserveMirrors');
          if (isAutoReconnect && !reconnected.isCompleted) {
            reconnected.complete();
          }
        },
      );
      addTearDown(transport.dispose);

      await transport.connect();
      events.clear();

      await hub.closeAllSockets();
      await reconnected.future.timeout(const Duration(seconds: 3));
      expect(
        events,
        equals(<String>[
          'unexpectedDisconnect',
          'onConnected:auto=true:preserve=true',
          'refreshNodes',
          'onAfterRefresh:auto=true:preserve=true',
        ]),
      );
    });

    test(
      'increases reconnect backoff up to maxReconnectDelay when repeatedly kicked immediately after connecting',
      () async {
        final scheduledDelaysMs = <int>[];
        final fiveScheduled = Completer<void>();
        final delayPattern = RegExp(
          r'Scheduling Relay Hub reconnect attempt #\d+ in (\d+)ms\.',
        );
        final config = HubClientConnectionConfig(
          serverUrl: hub.baseUri.toString(),
          token: 'tok-kick-loop',
        );
        final transport = HubClientTransport(
          configProvider: () => config,
          heartbeatInterval: Duration.zero,
          initialReconnectDelay: const Duration(milliseconds: 20),
          maxReconnectDelay: const Duration(milliseconds: 100),
          onAfterConnectedRefresh: ({
            required isAutoReconnect,
            required preserveMirrors,
          }) {
            if (scheduledDelaysMs.length < 5) {
              Timer.run(() => unawaited(hub.closeAllSockets()));
            }
          },
          onLog: (msg) {
            final match = delayPattern.firstMatch(msg);
            if (match != null) {
              scheduledDelaysMs.add(int.parse(match.group(1)!));
              if (scheduledDelaysMs.length >= 5 && !fiveScheduled.isCompleted) {
                fiveScheduled.complete();
              }
            }
          },
        );
        addTearDown(transport.dispose);

        await transport.connect();
        await fiveScheduled.future.timeout(const Duration(seconds: 5));

        expect(scheduledDelaysMs.take(5).toList(), equals([20, 40, 80, 100, 100]));
      },
    );

    test(
      'keeps increasing reconnect backoff when each connection lasts 33s before WebSocket 1009 close and blocks verbatim resend of triggering content',
      () async {
        final scheduledDelaysMs = <int>[];
        final fiveScheduled = Completer<void>();
        final postBlockConnected = Completer<void>();
        var fakeNow = DateTime.utc(2026, 12, 30, 0, 30);
        final delayPattern = RegExp(
          r'Scheduling Relay Hub reconnect attempt #\d+ in (\d+)ms\.',
        );
        final config = HubClientConnectionConfig(
          serverUrl: hub.baseUri.toString(),
          token: 'tok-1009-33s',
          localNodeId: 'node-desktop-1',
        );
        final triggeringPayload = <String, Object?>{
          'sessionId': 'sess-oversize-1009',
          'blob': 'X' * 4096,
        };
        late HubClientTransport transport;
        transport = HubClientTransport(
          configProvider: () => config,
          clock: () => fakeNow,
          heartbeatInterval: Duration.zero,
          initialReconnectDelay: const Duration(milliseconds: 20),
          maxReconnectDelay: const Duration(milliseconds: 100),
          // Intentionally shorter than 33s to prove duration alone never resets on 1009.
          reconnectBackoffResetDelay: const Duration(seconds: 30),
          onAfterConnectedRefresh: ({
            required isAutoReconnect,
            required preserveMirrors,
          }) {
            if (scheduledDelaysMs.length < 5) {
              Timer.run(() async {
                // Deliver a business ack and stay connected 33s (> 30s reset delay),
                // then trigger a 1009 (Message Too Big) close from the peer.
                for (final ws in List<WebSocket>.of(hub.sockets)) {
                  if (ws.readyState != WebSocket.open) continue;
                  ws.add(
                    jsonEncode(
                      HubEnvelope(
                        type: HubMessageType.ack,
                        nodeId: 'node-desktop-1',
                        payload: const <String, Object?>{
                          'detail': 'up_to_date',
                          'nodeId': 'node-desktop-1',
                          'sessionId': 'sess-oversize-1009',
                        },
                      ).toJson(),
                    ),
                  );
                }
                if (scheduledDelaysMs.isEmpty) {
                  // On first cycle, send the offending payload right before 1009.
                  transport.sendIfOpen(
                    HubEnvelope(
                      type: HubMessageType.sessionSnapshot,
                      nodeId: 'node-desktop-1',
                      correlationId: 'sub-initial',
                      payload: triggeringPayload,
                    ),
                  );
                }
                fakeNow = fakeNow.add(const Duration(seconds: 33));
                for (final ws in List<WebSocket>.of(hub.sockets)) {
                  if (ws.readyState != WebSocket.open) continue;
                  await ws.close(
                    WebSocketStatus.messageTooBig,
                    'read limited at 16777217 bytes',
                  );
                }
              });
            } else if (!postBlockConnected.isCompleted) {
              postBlockConnected.complete();
            }
          },
          onLog: (msg) {
            final match = delayPattern.firstMatch(msg);
            if (match != null) {
              scheduledDelaysMs.add(int.parse(match.group(1)!));
              if (scheduledDelaysMs.length >= 5 && !fiveScheduled.isCompleted) {
                fiveScheduled.complete();
              }
            }
          },
        );
        addTearDown(transport.dispose);

        await transport.connect();
        await fiveScheduled.future.timeout(const Duration(seconds: 5));

        // Every 33s connection ended with 1009 -> backoff MUST strictly grow up to max.
        expect(
          scheduledDelaysMs.take(5).toList(),
          equals([20, 40, 80, 100, 100]),
        );

        // Once reconnected, verbatim resend of the exact triggering payload MUST be blocked,
        // returning an explicit payload_too_large error instead of resending verbatim.
        await postBlockConnected.future.timeout(const Duration(seconds: 5));
        hub.received.clear();
        transport.sendIfOpen(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-desktop-1',
            correlationId: 'sub-retry',
            payload: Map<String, Object?>.of(triggeringPayload),
          ),
        );
        // Modified (smaller/budgeted) payload MUST still be allowed through.
        transport.sendIfOpen(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-desktop-1',
            correlationId: 'sub-budgeted',
            payload: const <String, Object?>{
              'sessionId': 'sess-oversize-1009',
              'blob': 'trimmed',
            },
          ),
        );

        // Wait until the budgeted frame reaches the server.
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (hub.received.where((e) => e.correlationId == 'sub-budgeted').isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }

        expect(
          hub.received.where(
            (e) =>
                e.type == HubMessageType.sessionSnapshot &&
                e.correlationId == 'sub-retry',
          ),
          isEmpty,
        );
        final errReply = hub.received.firstWhere(
          (e) =>
              e.type == HubMessageType.error && e.correlationId == 'sub-retry',
        );
        expect(errReply.payload['code'], 'payload_too_large');
        expect(
          hub.received.where(
            (e) =>
                e.type == HubMessageType.sessionSnapshot &&
                e.correlationId == 'sub-budgeted',
          ),
          hasLength(1),
        );
      },
    );

    test(
      'does not reset reconnect backoff on non-1009 disconnect without business confirmation, and resets only after both stability and business ack',
      () async {
        final scheduledDelaysMs = <int>[];
        final noAckConnected = Completer<void>();
        final afterNoAckDrop = Completer<void>();
        final withAckConnected = Completer<void>();
        final ackReceived = Completer<void>();
        final afterAckDrop = Completer<void>();
        var fakeNow = DateTime.utc(2026, 12, 30, 1, 20);
        final delayPattern = RegExp(
          r'Scheduling Relay Hub reconnect attempt #\d+ in (\d+)ms\.',
        );
        final config = HubClientConnectionConfig(
          serverUrl: hub.baseUri.toString(),
          token: 'tok-stable-ack-reset',
          localNodeId: 'node-desktop-1',
        );
        final transport = HubClientTransport(
          configProvider: () => config,
          clock: () => fakeNow,
          heartbeatInterval: Duration.zero,
          initialReconnectDelay: const Duration(milliseconds: 20),
          maxReconnectDelay: const Duration(milliseconds: 100),
          onSubscribeUpToDate: (_, _) {
            if (!ackReceived.isCompleted) {
              ackReceived.complete();
            }
          },
          onAfterConnectedRefresh: ({
            required isAutoReconnect,
            required preserveMirrors,
          }) {
            if (scheduledDelaysMs.length < 2) {
              Timer.run(() => unawaited(hub.closeAllSockets()));
            } else if (scheduledDelaysMs.length == 2 &&
                !noAckConnected.isCompleted) {
              noAckConnected.complete();
            } else if (scheduledDelaysMs.length == 3 &&
                !withAckConnected.isCompleted) {
              withAckConnected.complete();
            }
          },
          onLog: (msg) {
            final match = delayPattern.firstMatch(msg);
            if (match != null) {
              scheduledDelaysMs.add(int.parse(match.group(1)!));
              if (scheduledDelaysMs.length == 3 &&
                  !afterNoAckDrop.isCompleted) {
                afterNoAckDrop.complete();
              } else if (scheduledDelaysMs.length == 4 &&
                  !afterAckDrop.isCompleted) {
                afterAckDrop.complete();
              }
            }
          },
        );
        addTearDown(transport.dispose);

        await transport.connect();
        await noAckConnected.future.timeout(const Duration(seconds: 5));
        expect(scheduledDelaysMs, equals([20, 40]));

        // Stay connected > 60s WITHOUT any business confirmation, then drop (non-1009).
        // Backoff must NOT reset -> grows to 80ms.
        fakeNow = fakeNow.add(const Duration(seconds: 65));
        await hub.closeAllSockets();
        await afterNoAckDrop.future.timeout(const Duration(seconds: 5));
        expect(scheduledDelaysMs, equals([20, 40, 80]));

        // Next connection receives a real business confirmation AND stays open > 60s,
        // then drops cleanly (non-1009) -> backoff resets to initialReconnectDelay (20ms).
        await withAckConnected.future.timeout(const Duration(seconds: 5));
        for (final ws in List<WebSocket>.of(hub.sockets)) {
          if (ws.readyState != WebSocket.open) continue;
          ws.add(
            jsonEncode(
              HubEnvelope(
                type: HubMessageType.ack,
                nodeId: 'node-desktop-1',
                payload: const <String, Object?>{
                  'detail': 'up_to_date',
                  'nodeId': 'node-desktop-1',
                  'sessionId': 'sess-1',
                },
              ).toJson(),
            ),
          );
        }
        await ackReceived.future.timeout(const Duration(seconds: 5));
        fakeNow = fakeNow.add(const Duration(seconds: 65));
        await hub.closeAllSockets();
        await afterAckDrop.future.timeout(const Duration(seconds: 5));

        expect(scheduledDelaysMs, equals([20, 40, 80, 20]));
      },
    );

    test(
      'drops in-flight unacknowledged prompt replay after WebSocket 1009 close so reconnect does not resend it verbatim',
      () async {
        final reconnected = Completer<void>();
        final config = HubClientConnectionConfig(
          serverUrl: hub.baseUri.toString(),
          token: 'tok-1009-prompt',
          localNodeId: 'node-desktop-1',
        );
        final transport = HubClientTransport(
          configProvider: () => config,
          heartbeatInterval: Duration.zero,
          initialReconnectDelay: const Duration(milliseconds: 20),
          maxReconnectDelay: const Duration(milliseconds: 100),
          onAfterConnectedRefresh: ({
            required isAutoReconnect,
            required preserveMirrors,
          }) {
            if (isAutoReconnect && !reconnected.isCompleted) {
              reconnected.complete();
            }
          },
        );
        addTearDown(transport.dispose);

        await transport.connect();
        hub.received.clear();

        // Send a prompt and immediately close from peer with 1009 (Message Too Big).
        transport.sendRemotePrompt(
          nodeId: 'node-desktop-1',
          sessionId: 'sess-1009-prompt',
          prompt: 'payload that server rejects with 1009',
        );
        expect(transport.pendingPromptRetries, hasLength(1));

        for (final ws in List<WebSocket>.of(hub.sockets)) {
          if (ws.readyState != WebSocket.open) continue;
          await ws.close(WebSocketStatus.messageTooBig, 'message too big');
        }

        await reconnected.future.timeout(const Duration(seconds: 5));
        expect(transport.pendingPromptRetries, isEmpty);
        // Only the initial send (at most 1) occurred; zero verbatim replays after 1009.
        final promptFrames = hub.received
            .where((e) => e.type == HubMessageType.promptSend)
            .toList();
        expect(promptFrames.length, lessThanOrEqualTo(1));
      },
    );

    test('fails pending RPC and dispatch waiters cleanly on disconnect and clears standalone config', () async {
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-standalone',
      );
      final transport = HubClientTransport(autoReconnect: false);
      addTearDown(transport.dispose);

      await transport.connect(config: config);
      hub.holdRpcReplies = true;

      final pendingRpc = transport.listRemoteSkillsRaw(nodeId: 'node-desktop-1');
      final pendingDispatch = transport.dispatchToRemoteSession(
        targetNodeId: 'node-desktop-1',
        prompt: 'wait',
      );

      final rpcExpectation = expectLater(
        pendingRpc,
        throwsA(isA<HubRelayException>()),
      );
      final dispatchExpectation = expectLater(
        pendingDispatch,
        throwsA(isA<HubRelayException>()),
      );

      await transport.disconnect(clearError: true, clearConfig: true);
      await Future.wait(<Future<void>>[rpcExpectation, dispatchExpectation]);

      await expectLater(
        transport.mintPairingCode(),
        throwsA(isA<HubRelayException>()),
      );
    });

    test('retries transient 503 chunk uploads and evicts remote file LRU cache', () async {
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-lru',
      );
      final transport = HubClientTransport(
        configProvider: () => config,
        maxRemoteFileCacheEntries: 2,
      );
      addTearDown(transport.dispose);
      await transport.connect();

      // Transient 503 on first chunk attempt succeeds on retry.
      hub.failNextChunkUploadsWith503 = 1;
      final staged = await transport.uploadFileToRemoteNode(
        nodeId: 'node-desktop-1',
        filename: 'retry.txt',
        bytes: const <int>[1, 2, 3, 4],
        transferId: 'xfer_retry_1',
      );
      expect(staged.byteSize, 4);

      // LRU capacity 2: reading a, b, then c evicts a.
      final a1 = await transport.readRemoteFile(nodeId: 'node-desktop-1', path: 'a.txt');
      await transport.readRemoteFile(nodeId: 'node-desktop-1', path: 'b.txt');
      await transport.readRemoteFile(nodeId: 'node-desktop-1', path: 'c.txt');
      final a2 = await transport.readRemoteFile(nodeId: 'node-desktop-1', path: 'a.txt');
      expect(a2.text, isNot(a1.text));
    });

    test('concurrent manual connect() closes stale attempt without leaking sockets', () async {
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-race',
      );
      final transport = HubClientTransport(
        configProvider: () => config,
        autoReconnect: false,
      );
      addTearDown(transport.dispose);

      await Future.wait(<Future<void>>[
        transport.connect(),
        transport.connect(),
      ]);
      expect(transport.isConnected, isTrue);
      final openSockets = hub.sockets
          .where((s) => s.readyState == WebSocket.open)
          .length;
      expect(openSockets, lessThanOrEqualTo(1));
    });

    test('cancels upload immediately when HubRelayCancellationToken is triggered', () async {
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-1',
      );
      final transport = HubClientTransport(configProvider: () => config);
      addTearDown(transport.dispose);
      await transport.connect();

      final token = HubRelayCancellationToken()..cancel();
      await expectLater(
        transport.uploadFileToRemoteNode(
          nodeId: 'node-desktop-1',
          filename: 'a.bin',
          bytes: const <int>[1, 2, 3],
          cancelToken: token,
        ),
        throwsA(isA<HubRelayCancelledException>()),
      );
    });

    test('replays unacknowledged prompts with stable clientMessageId on auto-reconnect and retires on ack/error', () async {
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-prompt-retry',
        localDeviceName: 'Phone Client',
      );
      var now = DateTime.utc(2026, 12, 21, 12, 0, 0);
      final firstPromptReceived = Completer<HubEnvelope>();
      final replayedPromptReceived = Completer<HubEnvelope>();
      final errPromptReceived = Completer<HubEnvelope>();
      final stalePromptReceived = Completer<HubEnvelope>();
      final firstReconnectDone = Completer<void>();
      final secondReconnectDone = Completer<void>();

      var promptFramesSeen = 0;
      hub.onEnvelope = (socket, env) {
        if (env.type != HubMessageType.promptSend) return;
        promptFramesSeen++;
        if (env.payload['prompt'] == 'fail me') {
          if (!errPromptReceived.isCompleted) errPromptReceived.complete(env);
          hub.sendTo(
            socket,
            HubEnvelope(
              type: HubMessageType.error,
              correlationId: env.id,
              payload: const <String, Object?>{
                'code': 'session_not_found',
                'message': 'missing session',
              },
            ),
          );
          return;
        }
        if (env.payload['prompt'] == 'stale prompt') {
          if (!stalePromptReceived.isCompleted) {
            stalePromptReceived.complete(env);
          }
          // Hold ack so the prompt remains pending until it expires before reconnect.
          return;
        }
        if (promptFramesSeen == 1) {
          // Simulate drop before ack returns for the first attempt.
          if (!firstPromptReceived.isCompleted) {
            firstPromptReceived.complete(env);
          }
          return;
        }
        // Second attempt (replayed after reconnect): Hub replies with
        // correlation-only ack(duplicate_ignored) without clientMessageId.
        if (!replayedPromptReceived.isCompleted) {
          replayedPromptReceived.complete(env);
        }
        hub.sendTo(
          socket,
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: 'node-desktop-1',
            correlationId: env.id,
            payload: const <String, Object?>{
              'ok': true,
              'detail': 'duplicate_ignored',
            },
          ),
        );
      };

      final errProcessed = Completer<void>();
      var reconnectCount = 0;
      final transport = HubClientTransport(
        configProvider: () => config,
        initialReconnectDelay: const Duration(milliseconds: 20),
        maxReconnectDelay: const Duration(milliseconds: 40),
        promptRetryMaxAge: const Duration(minutes: 2),
        clock: () => now,
        onLog: (msg) {
          if (msg.contains('session_not_found') && !errProcessed.isCompleted) {
            errProcessed.complete();
          }
        },
        onAfterConnectedRefresh: ({required isAutoReconnect, required preserveMirrors}) {
          if (!isAutoReconnect) return;
          reconnectCount++;
          if (reconnectCount == 1 && !firstReconnectDone.isCompleted) {
            firstReconnectDone.complete();
          } else if (reconnectCount == 2 && !secondReconnectDone.isCompleted) {
            secondReconnectDone.complete();
          }
        },
      );
      addTearDown(transport.dispose);

      await transport.connect();

      // Send a prompt with workflowModeName & enqueue mode; no ack arrives before drop.
      transport.sendRemotePrompt(
        nodeId: 'node-desktop-1',
        sessionId: 'sess-1',
        prompt: 'queue this task',
        dispatchMode: 'enqueue',
        workflowModeName: 'boost',
        configOverrides: const <String, String>{'mode': 'plan'},
      );
      final initialEnv = await firstPromptReceived.future.timeout(
        const Duration(seconds: 3),
      );
      final cmid = initialEnv.payload['clientMessageId'] as String?;
      expect(cmid, isNotNull);
      expect(cmid, isNotEmpty);
      expect(initialEnv.payload['workflowModeName'], 'boost');
      expect(initialEnv.payload['dispatchMode'], 'enqueue');
      expect(transport.pendingPromptRetries, hasLength(1));

      // Also send a prompt that explicitly errors -> must NOT be replayed on reconnect.
      transport.sendRemotePrompt(
        nodeId: 'node-desktop-1',
        sessionId: 'sess-missing',
        prompt: 'fail me',
      );
      await errPromptReceived.future.timeout(const Duration(seconds: 3));
      await errProcessed.future.timeout(const Duration(seconds: 3));
      // Sync barrier on the same WebSocket guarantees _handleIncomingEnvelope finished retiring it.
      await transport.listRemoteSkillsRaw(nodeId: 'node-desktop-1');
      expect(transport.pendingPromptRetries, hasLength(1));

      // Drop socket -> auto-reconnect should replay ONLY the unacked prompt with same clientMessageId.
      await hub.closeAllSockets();
      await firstReconnectDone.future.timeout(const Duration(seconds: 3));
      final replayedEnv = await replayedPromptReceived.future.timeout(
        const Duration(seconds: 3),
      );
      expect(replayedEnv.id, isNot(initialEnv.id));
      expect(replayedEnv.payload['clientMessageId'], cmid);
      expect(replayedEnv.payload['dispatchMode'], 'enqueue');
      expect(replayedEnv.payload['workflowModeName'], 'boost');
      expect(replayedEnv.payload['senderDeviceName'], 'Phone Client');
      expect(replayedEnv.payload['configOverrides'], const <String, String>{'mode': 'plan'});

      // Sync barrier on the same WebSocket guarantees the preceding duplicate_ignored ack was processed.
      await transport.listRemoteSkillsRaw(nodeId: 'node-desktop-1');
      expect(transport.pendingPromptRetries, isEmpty);

      // Register an expired prompt and advance injected clock beyond promptRetryMaxAge.
      transport.sendRemotePrompt(
        nodeId: 'node-desktop-1',
        sessionId: 'sess-1',
        prompt: 'stale prompt',
      );
      await stalePromptReceived.future.timeout(const Duration(seconds: 3));
      expect(transport.pendingPromptRetries, hasLength(1));
      now = now.add(const Duration(minutes: 5));
      final sentBeforeSecondReconnect = hub.received
          .where((e) => e.type == HubMessageType.promptSend)
          .length;

      await hub.closeAllSockets();
      await secondReconnectDone.future.timeout(const Duration(seconds: 3));
      expect(transport.pendingPromptRetries, isEmpty);
      final sentAfterSecondReconnect = hub.received
          .where((e) => e.type == HubMessageType.promptSend)
          .length;
      expect(sentAfterSecondReconnect, sentBeforeSecondReconnect);
    });

    test('streams raw binary files over HTTP and forbids WS base64Bytes', () async {
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-1',
        localNodeId: 'node-mobile-1',
      );
      final transport = HubClientTransport(configProvider: () => config);
      addTearDown(transport.dispose);

      // 1. HubRemoteFileReadResult must never serialize base64Bytes.
      const readRes = HubRemoteFileReadResult(
        path: 'img.png',
        resolvedPath: '/repo/img.png',
        exists: true,
        isBinary: true,
        mimeType: 'image/png',
        byteSize: 4,
      );
      expect(readRes.toJson().containsKey('base64Bytes'), isFalse);

      // 2. fetchRemoteFileBytes downloads raw binary bytes & forwards query/headers.
      hub.rawFileResponseBytes = Uint8List.fromList(<int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      ]);
      hub.rawFileResponseMime = 'image/png';
      hub.rawFileResponseEtag = '"abc-123"';

      final downloaded = await transport.fetchRemoteFileBytes(
        nodeId: 'node-desktop-1',
        path: 'assets/shot.png',
        workspacePath: '/repo',
        maxWidth: 720,
      );
      expect(downloaded.bytes, hub.rawFileResponseBytes);
      expect(downloaded.mimeType, 'image/png');
      expect(downloaded.etag, '"abc-123"');
      expect(downloaded.notModified, isFalse);
      expect(downloaded.contentLength, hub.rawFileResponseBytes.length);
      expect(hub.lastRawFileQuery['path'], 'assets/shot.png');
      expect(hub.lastRawFileQuery['workspacePath'], '/repo');
      expect(hub.lastRawFileQuery['maxWidth'], '720');

      // 2b. Conditional If-None-Match matching ETag returns 304 notModified with empty bytes.
      final notMod = await transport.fetchRemoteFileBytes(
        nodeId: 'node-desktop-1',
        path: 'assets/shot.png',
        workspacePath: '/repo',
        maxWidth: 720,
        ifNoneMatch: '"abc-123"',
      );
      expect(notMod.notModified, isTrue);
      expect(notMod.bytes, isEmpty);
      expect(notMod.etag, '"abc-123"');

      // 3. Error status codes (404 / 429 / 504) surface cleanly via HubRelayException.
      for (final pair in const <(int, String)>[
        (404, 'file_not_found'),
        (429, 'too_many_streams'),
        (504, 'stream_timeout'),
      ]) {
        hub.nextRawFileErrorStatus = pair.$1;
        hub.nextRawFileErrorCode = pair.$2;
        await expectLater(
          transport.fetchRemoteFileBytes(
            nodeId: 'node-desktop-1',
            path: 'missing.png',
          ),
          throwsA(
            isA<HubRelayException>()
                .having((e) => e.statusCode, 'statusCode', pair.$1)
                .having((e) => e.code, 'code', pair.$2),
          ),
        );
      }

      // 4. uploadNodeFileStream streams raw bytes via PUT /file-streams/{streamId}.
      final uploadBytes = Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6]);
      await transport.uploadNodeFileStream(
        nodeId: 'node-desktop-1',
        streamId: 'fs_test_99',
        body: Stream<List<int>>.value(uploadBytes),
        contentType: 'image/gif',
        contentLength: uploadBytes.length,
        etag: '"gif-etag"',
      );
      final uploaded = hub.uploadedFileStreams['fs_test_99'];
      expect(uploaded, isNotNull);
      expect(uploaded!.bytes, uploadBytes);
      expect(uploaded.contentType, 'image/gif');
      expect(uploaded.etag, '"gif-etag"');
    });

    test('aborts stalled uploadNodeFileStream on timeout and cancels source stream', () async {
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-timeout',
        localNodeId: 'node-desktop-1',
      );
      final transport = HubClientTransport(configProvider: () => config);
      addTearDown(transport.dispose);

      hub.stallFileStreamUploads = true;
      final sourceCancelled = Completer<void>();
      final stalledController = StreamController<List<int>>(
        onCancel: () {
          if (!sourceCancelled.isCompleted) {
            sourceCancelled.complete();
          }
        },
      );
      addTearDown(() async {
        if (!stalledController.isClosed) {
          await stalledController.close();
        }
      });

      // Emit one chunk, then stall indefinitely (never close).
      stalledController.add(Uint8List.fromList(<int>[1, 2, 3, 4]));

      await expectLater(
        transport.uploadNodeFileStream(
          nodeId: 'node-desktop-1',
          streamId: 'fs_stalled_1',
          body: stalledController.stream,
          contentType: 'application/octet-stream',
          timeout: const Duration(milliseconds: 120),
        ),
        throwsA(
          isA<HubRelayException>()
              .having((e) => e.statusCode, 'statusCode', 504)
              .having((e) => e.code, 'code', 'stream_timeout'),
        ),
      );

      // Upstream file handle subscription must be cancelled cleanly.
      await sourceCancelled.future.timeout(const Duration(seconds: 2));
    });

    test('enforces maxBytes cap in fetchRemoteFileBytes for declared and chunked responses', () async {
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-cap',
        localNodeId: 'node-mobile-1',
      );
      final transport = HubClientTransport(configProvider: () => config);
      addTearDown(transport.dispose);

      hub.rawFileResponseBytes = Uint8List.fromList(List<int>.filled(2048, 0x42));
      hub.rawFileResponseMime = 'image/png';

      // 1. Declared Content-Length > maxBytes fails with 413 file_too_large.
      hub.rawFileChunkedResponse = false;
      await expectLater(
        transport.fetchRemoteFileBytes(
          nodeId: 'node-desktop-1',
          path: 'huge.png',
          maxBytes: 1024,
        ),
        throwsA(
          isA<HubRelayException>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.requestEntityTooLarge)
              .having((e) => e.code, 'code', 'file_too_large'),
        ),
      );

      // 2. Chunked response (unknown Content-Length) > maxBytes fails with 413 file_too_large.
      hub.rawFileChunkedResponse = true;
      await expectLater(
        transport.fetchRemoteFileBytes(
          nodeId: 'node-desktop-1',
          path: 'huge_chunked.png',
          maxBytes: 1024,
        ),
        throwsA(
          isA<HubRelayException>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.requestEntityTooLarge)
              .having((e) => e.code, 'code', 'file_too_large'),
        ),
      );

      // 3. Exact limit succeeds cleanly.
      final ok = await transport.fetchRemoteFileBytes(
        nodeId: 'node-desktop-1',
        path: 'exact.png',
        maxBytes: 2048,
      );
      expect(ok.bytes.length, 2048);

      // 4. Oversized non-2xx error body is capped cleanly at 64 KiB.
      hub.nextRawFileErrorStatus = HttpStatus.badGateway;
      hub.nextRawFileErrorRawBody = 'X' * (256 * 1024);
      await expectLater(
        transport.fetchRemoteFileBytes(
          nodeId: 'node-desktop-1',
          path: 'huge_err.png',
        ),
        throwsA(
          isA<HubRelayException>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.badGateway)
              .having((e) => e.message.length, 'bounded error message', lessThanOrEqualTo(64 * 1024 + 64)),
        ),
      );
    });

    test('resolves arbitrary correlated result envelopes by pending correlationId without hardcoded type allowlist', () async {
      final unhandled = <HubEnvelope>[];
      final unhandledDone = Completer<void>();
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-generic-rpc',
      );
      hub.onEnvelope = (socket, env) {
        if (env.type == 'session.search') {
          hub.sendTo(
            socket,
            HubEnvelope(
              type: 'session.search.result',
              correlationId: env.id,
              payload: const <String, Object?>{
                'ok': true,
                'hits': <String>['sess-1'],
              },
            ),
          );
        }
      };

      final transport = HubClientTransport(
        configProvider: () => config,
        onUnhandledEnvelope: (env) {
          unhandled.add(env);
          if (env.type == 'session.search.result' &&
              !unhandledDone.isCompleted) {
            unhandledDone.complete();
          }
        },
      );
      addTearDown(transport.dispose);

      await transport.connect();
      final res = await transport.sendCorrelatedRpc(
        HubEnvelope(
          type: 'session.search',
          nodeId: 'node-desktop-1',
          payload: const <String, Object?>{'query': 'hello'},
        ),
        timeoutMessage: 'Timed out waiting for session.search.result',
      );
      expect(res['ok'], isTrue);
      expect(res['hits'], equals(<String>['sess-1']));
      expect(unhandled, isEmpty);

      // An unsolicited/untracked result frame with unknown correlationId still
      // falls through to onUnhandledEnvelope instead of being silently dropped.
      hub.sendTo(
        hub.sockets.single,
        HubEnvelope(
          type: 'session.search.result',
          correlationId: 'untracked-corr-id',
          payload: const <String, Object?>{'ok': true},
        ),
      );
      await unhandledDone.future.timeout(const Duration(seconds: 2));
      expect(unhandled.single.correlationId, 'untracked-corr-id');
    });

    test('never swallows push/stream frames or hijacks dispatch waiters when a push carries a tracked correlationId', () async {
      final unhandled = <HubEnvelope>[];
      final snapshotSeen = Completer<void>();
      final childCompletedSeen = Completer<void>();
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-no-hijack',
      );
      hub.holdRpcReplies = true;
      hub.onEnvelope = (socket, env) {
        if (env.type == 'session.search') {
          // Push a session.snapshot sharing the RPC's correlationId BEFORE the
          // real `.result` reply arrives. The snapshot MUST reach
          // onUnhandledEnvelope and must NOT resolve the RPC waiter.
          hub.sendTo(
            socket,
            HubEnvelope(
              type: HubMessageType.sessionSnapshot,
              correlationId: env.id,
              payload: const <String, Object?>{'sessionId': 'sess-1', 'seq': 7},
            ),
          );
          hub.sendTo(
            socket,
            HubEnvelope(
              type: 'session.search.result',
              correlationId: env.id,
              payload: const <String, Object?>{'ok': true, 'fromResult': true},
            ),
          );
        } else if (env.type == HubMessageType.sendToSession) {
          // Push an orchestration.child_completed sharing the dispatch RPC's
          // correlationId BEFORE the real send_to_session.result arrives.
          hub.sendTo(
            socket,
            HubEnvelope(
              type: HubMessageType.orchestrationChildCompleted,
              correlationId: env.id,
              payload: const <String, Object?>{'childSessionId': 'child-1'},
            ),
          );
          hub.sendTo(
            socket,
            HubEnvelope(
              type: HubMessageType.sendToSessionResult,
              correlationId: env.id,
              payload: const <String, Object?>{'ok': true, 'realDispatch': true},
            ),
          );
        }
      };

      final transport = HubClientTransport(
        configProvider: () => config,
        onUnhandledEnvelope: (env) {
          unhandled.add(env);
          if (env.type == HubMessageType.sessionSnapshot &&
              !snapshotSeen.isCompleted) {
            snapshotSeen.complete();
          }
          if (env.type == HubMessageType.orchestrationChildCompleted &&
              !childCompletedSeen.isCompleted) {
            childCompletedSeen.complete();
          }
        },
      );
      addTearDown(transport.dispose);

      await transport.connect();
      final rpcRes = await transport.sendCorrelatedRpc(
        HubEnvelope(
          type: 'session.search',
          nodeId: 'node-desktop-1',
          payload: const <String, Object?>{'query': 'hi'},
        ),
        timeoutMessage: 'Timed out waiting for session.search.result',
      );
      expect(rpcRes['fromResult'], isTrue);
      await snapshotSeen.future.timeout(const Duration(seconds: 2));

      final dispatchRes = await transport.dispatchToRemoteSession(
        targetNodeId: 'node-desktop-1',
        prompt: 'ping',
      );
      expect(dispatchRes['realDispatch'], isTrue);
      await childCompletedSeen.future.timeout(const Duration(seconds: 2));
      expect(
        unhandled.map((e) => e.type),
        containsAll(<String>[
          HubMessageType.sessionSnapshot,
          HubMessageType.orchestrationChildCompleted,
        ]),
      );
    });

    test('does not let inbound host.hook.result hijack _ackWaiters even when correlationId matches', () async {
      final unhandled = <HubEnvelope>[];
      final hookResultSeen = Completer<void>();
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-hook-result',
      );
      hub.holdRpcReplies = true;
      hub.onEnvelope = (socket, env) {
        if (env.type == 'session.search') {
          hub.sendTo(
            socket,
            HubEnvelope(
              type: HubMessageType.hostHookResult,
              correlationId: env.id,
              payload: const <String, Object?>{'hookId': 'hk-1', 'ok': true},
            ),
          );
          hub.sendTo(
            socket,
            HubEnvelope(
              type: 'session.search.result',
              correlationId: env.id,
              payload: const <String, Object?>{'ok': true, 'actualReply': true},
            ),
          );
        }
      };

      final transport = HubClientTransport(
        configProvider: () => config,
        onUnhandledEnvelope: (env) {
          unhandled.add(env);
          if (env.type == HubMessageType.hostHookResult &&
              !hookResultSeen.isCompleted) {
            hookResultSeen.complete();
          }
        },
      );
      addTearDown(transport.dispose);

      await transport.connect();
      final res = await transport.sendCorrelatedRpc(
        HubEnvelope(
          type: 'session.search',
          nodeId: 'node-desktop-1',
          payload: const <String, Object?>{'query': 'hook'},
        ),
        timeoutMessage: 'Timed out waiting for session.search.result',
      );
      expect(res['actualReply'], isTrue);
      await hookResultSeen.future.timeout(const Duration(seconds: 2));
      expect(unhandled.single.type, HubMessageType.hostHookResult);
    });

    test('subscribeRemoteSession serializes required trigger and correlates up_to_date acks without payload sessionId', () async {
      final observedSubscribes = <Map<String, Object?>>[];
      final upToDateCallbacks = <({String nodeId, String sessionId})>[];
      final secondAckSeen = Completer<void>();
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-subscribe-trigger',
      );
      hub.onEnvelope = (socket, env) {
        if (env.type == HubMessageType.sessionSubscribe) {
          observedSubscribes.add(Map<String, Object?>.of(env.payload));
          // Mirror polyglot-server protocol.NewAckEnvelope: correlationId +
          // nodeId + detail="up_to_date", intentionally omitting sessionId.
          hub.sendTo(
            socket,
            HubEnvelope(
              type: HubMessageType.ack,
              correlationId: env.id,
              nodeId: env.nodeId,
              payload: const <String, Object?>{
                'ok': true,
                'detail': 'up_to_date',
              },
            ),
          );
        }
      };

      final transport = HubClientTransport(
        configProvider: () => config,
        onSubscribeUpToDate: (nodeId, sessionId) {
          upToDateCallbacks.add((nodeId: nodeId, sessionId: sessionId));
          if (upToDateCallbacks.length == 2 && !secondAckSeen.isCompleted) {
            secondAckSeen.complete();
          }
        },
      );
      addTearDown(transport.dispose);

      await transport.connect();
      transport.subscribeRemoteSession(
        'node-desktop-1',
        'sess-manual',
        trigger: HubSubscribeTrigger.manual,
      );
      transport.subscribeRemoteSession(
        'node-desktop-1',
        'sess-auto',
        trigger: HubSubscribeTrigger.auto,
        fromSeq: 12,
      );

      await secondAckSeen.future.timeout(const Duration(seconds: 2));
      expect(observedSubscribes.length, 2);
      expect(observedSubscribes[0]['trigger'], 'manual');
      expect(observedSubscribes[0]['sessionId'], 'sess-manual');
      expect(observedSubscribes[1]['trigger'], 'auto');
      expect(observedSubscribes[1]['sessionId'], 'sess-auto');
      expect(observedSubscribes[1]['fromSeq'], 12);
      expect(upToDateCallbacks, <({String nodeId, String sessionId})>[
        (nodeId: 'node-desktop-1', sessionId: 'sess-manual'),
        (nodeId: 'node-desktop-1', sessionId: 'sess-auto'),
      ]);
    });

    test('forwards correlated and unsolicited auto_resubscribe_paused errors via onAutoResubscribePaused', () async {
      final pausedEvents = <({String nodeId, String sessionId})>[];
      final secondPaused = Completer<void>();
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-subscribe-paused',
      );
      hub.onEnvelope = (socket, env) {
        if (env.type == HubMessageType.sessionSubscribe) {
          // 1. Correlated auto_resubscribe_paused (omitting sessionId in payload).
          hub.sendTo(
            socket,
            HubEnvelope(
              type: HubMessageType.error,
              correlationId: env.id,
              nodeId: env.nodeId,
              payload: const <String, Object?>{
                'code': 'auto_resubscribe_paused',
                'message': 'auto-resubscribe paused for node',
              },
            ),
          );
          // 2. Unsolicited per-node auto_resubscribe_paused (no correlationId).
          hub.sendTo(
            socket,
            HubEnvelope(
              type: HubMessageType.error,
              nodeId: env.nodeId,
              payload: const <String, Object?>{
                'code': 'auto_resubscribe_paused',
                'message': 'auto-resubscribe paused on reconnect',
              },
            ),
          );
        }
      };

      final transport = HubClientTransport(
        configProvider: () => config,
        onAutoResubscribePaused: (nodeId, sessionId) {
          pausedEvents.add((nodeId: nodeId, sessionId: sessionId));
          if (pausedEvents.length == 2 && !secondPaused.isCompleted) {
            secondPaused.complete();
          }
        },
      );
      addTearDown(transport.dispose);

      await transport.connect();
      transport.subscribeRemoteSession(
        'node-desktop-1',
        'sess-paused',
        trigger: HubSubscribeTrigger.auto,
      );

      await secondPaused.future.timeout(const Duration(seconds: 2));
      expect(pausedEvents, <({String nodeId, String sessionId})>[
        (nodeId: 'node-desktop-1', sessionId: 'sess-paused'),
        (nodeId: 'node-desktop-1', sessionId: ''),
      ]);
    });

    test('cancelRemoteBackgroundTask sends correlated session.background_task.cancel RPC', () async {
      final config = HubClientConnectionConfig(
        serverUrl: hub.baseUri.toString(),
        token: 'tok-bg-cancel',
      );
      HubEnvelope? captured;
      hub.onEnvelope = (socket, env) {
        if (env.type == HubMessageType.sessionBackgroundTaskCancel) {
          captured = env;
          hub.sendTo(
            socket,
            HubEnvelope(
              type: HubMessageType.ack,
              correlationId: env.id,
              nodeId: env.nodeId,
              payload: const <String, Object?>{
                'ok': true,
                'detail': 'background_task_cancelled',
              },
            ),
          );
        }
      };

      final transport = HubClientTransport(configProvider: () => config);
      addTearDown(transport.dispose);

      await transport.connect();
      await transport.cancelRemoteBackgroundTask(
        nodeId: 'node-desktop-1',
        sessionId: 'sess-1',
        taskId: 'bg-task-42',
      );

      expect(captured, isNotNull);
      expect(captured!.type, HubMessageType.sessionBackgroundTaskCancel);
      expect(captured!.nodeId, 'node-desktop-1');
      expect(captured!.payload, <String, Object?>{
        'nodeId': 'node-desktop-1',
        'sessionId': 'sess-1',
        'taskId': 'bg-task-42',
      });
    });

    test(
      'preserves updated peerPublicKey and directHints across node.presence and node.inventory',
      () async {
        final config = HubClientConnectionConfig(
          serverUrl: hub.baseUri.toString(),
          token: 'tok-direct-hints',
        );
        final presenceApplied = Completer<void>();
        final inventoryApplied = Completer<void>();
        late HubClientTransport transport;
        transport = HubClientTransport(
          configProvider: () => config,
          onStateChanged: () {
            final node = transport.allNodes
                .where((n) => n.nodeId == 'node-desktop-1')
                .firstOrNull;
            if (node == null) return;
            if (!presenceApplied.isCompleted &&
                node.directHints?.lanAddrs.contains('192.0.2.10:37890') == true) {
              presenceApplied.complete();
            }
            if (!inventoryApplied.isCompleted &&
                node.directHints?.lanAddrs.contains('192.0.2.20:37890') == true) {
              inventoryApplied.complete();
            }
          },
        );
        addTearDown(transport.dispose);

        await transport.connect();
        final serverSocket = hub.sockets.single;

        hub.sendTo(
          serverSocket,
          HubEnvelope(
            type: HubMessageType.nodePresence,
            payload: const <String, Object?>{
              'nodes': <Map<String, Object?>>[
                <String, Object?>{
                  'nodeId': 'node-desktop-1',
                  'name': 'Desktop',
                  'platform': 'windows',
                  'online': true,
                  'peerPublicKey':
                      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                  'directHints': <String, Object?>{
                    'lanAddrs': <String>['192.0.2.10:37890'],
                    'irohEndpointId':
                        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                    'irohRelayUrl': 'https://relay.example.com',
                    'certFingerprint':
                        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
                  },
                },
              ],
            },
          ),
        );
        await presenceApplied.future.timeout(const Duration(seconds: 2));
        final afterPresence = transport.allNodes.firstWhere(
          (n) => n.nodeId == 'node-desktop-1',
        );
        expect(
          afterPresence.peerPublicKey,
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        );
        expect(afterPresence.directHints?.lanAddrs, <String>['192.0.2.10:37890']);
        expect(
          afterPresence.directHints?.irohRelayUrl,
          'https://relay.example.com',
        );

        hub.sendTo(
          serverSocket,
          HubEnvelope(
            type: HubMessageType.nodeInventory,
            nodeId: 'node-desktop-1',
            payload: const <String, Object?>{
              'nodeId': 'node-desktop-1',
              'sessions': <Map<String, Object?>>[],
              'peerPublicKey':
                  'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
              'directHints': <String, Object?>{
                'lanAddrs': <String>['192.0.2.20:37890'],
                'certFingerprint':
                    'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd',
              },
            },
          ),
        );
        await inventoryApplied.future.timeout(const Duration(seconds: 2));
        final afterInventory = transport.allNodes.firstWhere(
          (n) => n.nodeId == 'node-desktop-1',
        );
        expect(
          afterInventory.peerPublicKey,
          'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
        );
        expect(afterInventory.directHints?.lanAddrs, <String>['192.0.2.20:37890']);
        expect(
          afterInventory.directHints?.certFingerprint,
          'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd',
        );
      },
    );
  });
}
