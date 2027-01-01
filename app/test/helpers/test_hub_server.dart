import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:polyglot/infra/hub_protocol.dart';

/// Unified minimal in-process Hub Protocol v1 relay server for fast,
/// deterministic C2C and reconnect/replay tests without external Go binaries.
final class TestHubServer {
  TestHubServer._(this._server);

  final HttpServer _server;
  final Map<String, ({String id, String name})> _tokens =
      <String, ({String id, String name})>{};
  final Map<String, WebSocket> _socketsByDeviceId = <String, WebSocket>{};
  final Map<String, Map<String, Object?>> _nodesById =
      <String, Map<String, Object?>>{};
  final Map<String, Set<String>> _subsBySession = <String, Set<String>>{};
  final Map<String, String> _pendingRpcWaiters = <String, String>{};
  final Map<String, _PendingFileStream> _pendingFileStreams =
      <String, _PendingFileStream>{};
  int _deviceSeq = 0;
  int _streamSeq = 0;
  int heartbeatCount = 0;
  int wsConnectCount = 0;
  bool suppressHeartbeatAck = false;

  /// When set to a device ID, the next `prompt.send` sent by that device is
  /// swallowed without forwarding to the target node and its WebSocket is
  /// dropped immediately to exercise unacked prompt replay on reconnect.
  String? dropNextPromptFromDeviceId;

  final List<Map<String, Object?>> inventoryPayloads = <Map<String, Object?>>[];
  final StreamController<Map<String, Object?>> _inventoryController =
      StreamController<Map<String, Object?>>.broadcast();
  Stream<Map<String, Object?>> get onInventoryPayload =>
      _inventoryController.stream;
  final List<Map<String, Object?>> approvalRequestedPayloads =
      <Map<String, Object?>>[];
  final List<Map<String, Object?>> promptSendPayloads =
      <Map<String, Object?>>[];
  final List<Map<String, Object?>> sessionCompactPayloads =
      <Map<String, Object?>>[];
  final List<Map<String, Object?>> childCompletedPayloads =
      <Map<String, Object?>>[];

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> dropClientSocket(String deviceId) async {
    final ws = _socketsByDeviceId[deviceId];
    if (ws != null) {
      await ws.close(WebSocketStatus.goingAway, 'simulated idle drop');
    }
  }

  static Future<TestHubServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final hub = TestHubServer._(server);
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

      final segments = req.uri.pathSegments;
      if (segments.length == 5 &&
          segments[0] == 'v1' &&
          segments[1] == 'nodes' &&
          segments[3] == 'files' &&
          segments[4] == 'raw' &&
          req.method == 'GET') {
        unawaited(_handleFileRawGet(req, Uri.decodeComponent(segments[2])));
        continue;
      }

      if (segments.length == 5 &&
          segments[0] == 'v1' &&
          segments[1] == 'nodes' &&
          segments[3] == 'file-streams' &&
          req.method == 'PUT') {
        unawaited(
          _handleFileStreamPut(
            req,
            Uri.decodeComponent(segments[2]),
            Uri.decodeComponent(segments[4]),
          ),
        );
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
        if (!_inventoryController.isClosed) {
          _inventoryController.add(payload);
        }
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
      case HubMessageType.promptSend:
        promptSendPayloads.add(Map<String, Object?>.of(payload));
        if (dropNextPromptFromDeviceId == device.id) {
          dropNextPromptFromDeviceId = null;
          unawaited(dropClientSocket(device.id));
          return;
        }
        final nodeId =
            (payload['nodeId'] as String?) ?? (env['nodeId'] as String?) ?? '';
        final reqId = env['id'] as String?;
        if (reqId != null && reqId.isNotEmpty) {
          _pendingRpcWaiters[reqId] = device.id;
        }
        final fwd = Map<String, Object?>.of(env)..['correlationId'] = reqId;
        _safeSend(_socketsByDeviceId[nodeId], jsonEncode(fwd));
      case HubMessageType.promptCancel:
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
      case HubMessageType.orchestrationChildCompleted:
        childCompletedPayloads.add(Map<String, Object?>.of(payload));
        final parentNodeId = (payload['parentNodeId'] as String?)?.trim() ?? '';
        if (parentNodeId.isNotEmpty && parentNodeId != device.id) {
          _safeSend(_socketsByDeviceId[parentNodeId], raw);
        }
        for (final entry in _socketsByDeviceId.entries) {
          if (entry.key == device.id || entry.key == parentNodeId) continue;
          if (!_nodesById.containsKey(entry.key)) {
            _safeSend(entry.value, raw);
          }
        }
      case HubMessageType.sessionCreate ||
          HubMessageType.sessionConfigSet ||
          HubMessageType.sessionSwitchProvider ||
          HubMessageType.sessionCompact ||
          HubMessageType.promptQueueControl ||
          HubMessageType.sessionShell ||
          HubMessageType.shellHighlight ||
          HubMessageType.shellComplete ||
          HubMessageType.nodeSkillsList ||
          HubMessageType.nodeFileRead ||
          HubMessageType.nodeFileWrite ||
          HubMessageType.nodeMcpCall ||
          HubMessageType.sessionEntriesPage ||
          HubMessageType.sessionEntryDetailGet ||
          HubMessageType.sessionDiffsRead:
        if (type == HubMessageType.sessionCompact) {
          sessionCompactPayloads.add(Map<String, Object?>.of(payload));
        }
        final targetNodeId =
            (payload['nodeId'] as String?) ?? (env['nodeId'] as String?) ?? '';
        final reqId = env['id'] as String?;
        if (reqId != null && reqId.isNotEmpty) {
          _pendingRpcWaiters[reqId] = device.id;
        }
        final fwd = Map<String, Object?>.of(env)..['correlationId'] = reqId;
        _safeSend(_socketsByDeviceId[targetNodeId], jsonEncode(fwd));
      case HubMessageType.ack ||
          HubMessageType.error ||
          HubMessageType.sessionEntriesPageResult ||
          HubMessageType.sessionEntryDetailResult ||
          HubMessageType.sessionDiffsResult:
        final corr = env['correlationId'] as String?;
        if (corr != null) {
          final waiterDeviceId = _pendingRpcWaiters.remove(corr);
          if (waiterDeviceId != null) {
            _safeSend(_socketsByDeviceId[waiterDeviceId], raw);
          }
        }
      case HubMessageType.nodeFileStreamError:
        final streamId = (payload['streamId'] as String?)?.trim() ?? '';
        final pending = _pendingFileStreams.remove(streamId);
        if (pending != null && !pending.ready.isCompleted) {
          pending.ready.complete((
            errorStatus: (payload['statusCode'] as num?)?.toInt() ??
                HttpStatus.badGateway,
            errorCode: (payload['code'] as String?) ?? 'stream_error',
            errorMessage:
                (payload['message'] as String?) ?? 'Node file stream error',
            contentType: '',
            contentLength: null,
            etag: (payload['etag'] as String?)?.trim(),
          ));
        }
    }
  }

  Future<void> _handleFileRawGet(HttpRequest req, String nodeId) async {
    final path = req.uri.queryParameters['path']?.trim() ?? '';
    final sessionId = req.uri.queryParameters['sessionId']?.trim() ?? '';
    final entryId = req.uri.queryParameters['entryId']?.trim() ?? '';
    final assetId = req.uri.queryParameters['assetId']?.trim() ?? '';
    final traceEntryId = req.uri.queryParameters['traceEntryId']?.trim();
    final hasPathMode = path.isNotEmpty;
    final hasAssetMode =
        sessionId.isNotEmpty && entryId.isNotEmpty && assetId.isNotEmpty;
    if (hasPathMode == hasAssetMode) {
      _writeJson(req.response, HttpStatus.badRequest, const <String, Object?>{
        'ok': false,
        'code': 'invalid_payload',
        'error':
            'Provide either path OR (sessionId, entryId, assetId) query parameters',
      });
      return;
    }
    final nodeInfo = _nodesById[nodeId];
    final targetDeviceId = (nodeInfo?['deviceId'] as String?) ?? nodeId;
    final nodeSocket = _socketsByDeviceId[targetDeviceId];
    if (nodeSocket == null || nodeSocket.readyState != WebSocket.open) {
      _writeJson(
        req.response,
        HttpStatus.serviceUnavailable,
        <String, Object?>{
          'ok': false,
          'code': 'node_offline',
          'error': 'node "$nodeId" is offline',
        },
      );
      return;
    }

    final streamId = 'fs_${++_streamSeq}';
    final pending = _PendingFileStream(nodeId: nodeId);
    _pendingFileStreams[streamId] = pending;
    final wsPath = req.uri.queryParameters['workspacePath']?.trim();
    final maxWidth = int.tryParse(req.uri.queryParameters['maxWidth'] ?? '');
    final ifNoneMatch = req.headers
        .value(HttpHeaders.ifNoneMatchHeader)
        ?.trim();
    final Map<String, Object?> source = hasPathMode
        ? <String, Object?>{
            'kind': 'path',
            'path': path,
            if (wsPath != null && wsPath.isNotEmpty) 'workspacePath': wsPath,
          }
        : <String, Object?>{
            'kind': 'entry_asset',
            'sessionId': sessionId,
            'entryId': entryId,
            'traceEntryId':
                (traceEntryId != null && traceEntryId.isNotEmpty)
                ? traceEntryId
                : null,
            'assetId': assetId,
          };

    _safeSend(
      nodeSocket,
      jsonEncode(
        HubEnvelope(
          type: HubMessageType.nodeFileStreamPull,
          nodeId: nodeId,
          payload: <String, Object?>{
            'nodeId': nodeId,
            'streamId': streamId,
            'source': source,
            if (maxWidth != null && maxWidth > 0) 'maxWidth': maxWidth,
            if (ifNoneMatch != null && ifNoneMatch.isNotEmpty)
              'ifNoneMatch': ifNoneMatch,
          },
        ).toJson(),
      ),
    );

    try {
      final hs = await pending.ready.future.timeout(
        const Duration(seconds: 10),
      );
      if (hs.errorStatus == HttpStatus.notModified) {
        req.response.statusCode = HttpStatus.notModified;
        final etag = (hs.etag != null && hs.etag!.isNotEmpty)
            ? hs.etag
            : ifNoneMatch;
        if (etag != null && etag.isNotEmpty) {
          req.response.headers.set(HttpHeaders.etagHeader, etag);
        }
        await req.response.close();
        return;
      }
      if (hs.errorStatus != null) {
        _writeJson(req.response, hs.errorStatus!, <String, Object?>{
          'ok': false,
          'code': hs.errorCode ?? 'stream_error',
          'error': hs.errorMessage ?? 'Stream failed',
        });
        return;
      }
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(
        HttpHeaders.contentTypeHeader,
        hs.contentType.isNotEmpty ? hs.contentType : 'application/octet-stream',
      );
      if (hs.contentLength != null && hs.contentLength! >= 0) {
        req.response.contentLength = hs.contentLength!;
      }
      if (hs.etag != null && hs.etag!.isNotEmpty) {
        req.response.headers.set(HttpHeaders.etagHeader, hs.etag!);
      }
      await req.response.addStream(pending.controller.stream);
      await req.response.close();
    } on TimeoutException {
      _writeJson(
        req.response,
        HttpStatus.gatewayTimeout,
        const <String, Object?>{
          'ok': false,
          'code': 'stream_timeout',
          'error': 'timed out waiting for node file stream',
        },
      );
    } finally {
      _pendingFileStreams.remove(streamId);
      if (!pending.controller.isClosed) {
        unawaited(pending.controller.close());
      }
    }
  }

  Future<void> _handleFileStreamPut(
    HttpRequest req,
    String nodeId,
    String streamId,
  ) async {
    final pending = _pendingFileStreams[streamId];
    if (pending == null || pending.nodeId != nodeId) {
      _writeJson(req.response, HttpStatus.notFound, const <String, Object?>{
        'ok': false,
        'code': 'stream_not_found',
        'error': 'file stream not found',
      });
      return;
    }
    if (!pending.ready.isCompleted) {
      pending.ready.complete((
        errorStatus: null,
        errorCode: null,
        errorMessage: null,
        contentType:
            req.headers.value(HttpHeaders.contentTypeHeader) ??
            'application/octet-stream',
        contentLength: req.contentLength >= 0 ? req.contentLength : null,
        etag: req.headers.value(HttpHeaders.etagHeader),
      ));
    }
    var written = 0;
    try {
      await for (final chunk in req) {
        written += chunk.length;
        if (!pending.controller.isClosed) {
          pending.controller.add(chunk);
        }
      }
      await pending.controller.close();
      _writeJson(req.response, HttpStatus.ok, <String, Object?>{
        'ok': true,
        'streamId': streamId,
        'bytesWritten': written,
      });
    } catch (err) {
      if (!pending.controller.isClosed) {
        pending.controller.addError(err);
        await pending.controller.close();
      }
      _writeJson(req.response, HttpStatus.conflict, <String, Object?>{
        'ok': false,
        'code': 'stream_aborted',
        'error': err.toString(),
      });
    }
  }

  void _writeJson(HttpResponse resp, int status, Map<String, Object?> body) {
    resp.statusCode = status;
    resp.headers.contentType = ContentType.json;
    resp.write(jsonEncode(body));
    unawaited(resp.close());
  }

  Future<void> close() async {
    if (!_inventoryController.isClosed) {
      await _inventoryController.close();
    }
    for (final ws in _socketsByDeviceId.values.toList()) {
      await ws.close();
    }
    await _server.close(force: true);
  }
}

final class _PendingFileStream {
  _PendingFileStream({required this.nodeId});

  final String nodeId;
  final Completer<
    ({
      int? errorStatus,
      String? errorCode,
      String? errorMessage,
      String contentType,
      int? contentLength,
      String? etag,
    })
  >
  ready = Completer();
  final StreamController<List<int>> controller = StreamController<List<int>>();
}
