import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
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
  }) => throw UnsupportedError('Not used in transfer tests');
}

/// Minimal real loopback HTTP + WebSocket Hub stub speaking `node.file.transfer.*`.
final class _FakeTransferHub {
  _FakeTransferHub._(this._server);

  final HttpServer _server;
  WebSocket? _ws;

  int chunkSize = 16 * 1024;
  int maxBytes = 50 * 1024 * 1024;
  int resumeOffsetOnInit = 0;
  bool alreadyCommittedOnInit = false;
  int failFirstNChunksWith503 = 0;
  int _failedCount = 0;

  final List<({int offset, bool isLast, int length})> chunkRequests =
      <({int offset, bool isLast, int length})>[];
  final Map<int, List<int>> _receivedByOffset = <int, List<int>>{};
  final List<Map<String, Object?>> initPayloads = <Map<String, Object?>>[];
  final List<Map<String, Object?>> commitPayloads = <Map<String, Object?>>[];
  final List<Map<String, Object?>> abortPayloads = <Map<String, Object?>>[];

  Uri get baseUri => Uri.parse('http://127.0.0.1:${_server.port}');

  List<int> get assembledBytes {
    final offsets = _receivedByOffset.keys.toList()..sort();
    final out = BytesBuilder(copy: false);
    for (final off in offsets) {
      out.add(_receivedByOffset[off]!);
    }
    return out.toBytes();
  }

  static Future<_FakeTransferHub> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final hub = _FakeTransferHub._(server);
    unawaited(hub._serve());
    return hub;
  }

  Future<void> _serve() async {
    await for (final req in _server) {
      final path = req.uri.path;
      if (path == '/v1/ws') {
        final ws = await WebSocketTransformer.upgrade(req);
        _ws = ws;
        ws.listen((dynamic raw) {
          if (raw is! String) return;
          final map = jsonDecode(raw) as Map<String, Object?>;
          _handleWsEnvelope(ws, map);
        });
        continue;
      }
      if (path == '/v1/nodes' && req.method == 'GET') {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, Object?>{'nodes': const []}));
        await req.response.close();
        continue;
      }
      if (req.method == 'PUT' && path.endsWith('/chunks')) {
        final offset = int.parse(req.uri.queryParameters['offset'] ?? '0');
        final isLast = req.uri.queryParameters['isLast'] == 'true';
        final body = await req.fold<BytesBuilder>(
          BytesBuilder(copy: false),
          (b, chunk) => b..add(chunk),
        );
        final chunkBytes = body.toBytes();
        final segments = path.split('/');
        final transferId = segments[segments.length - 2];
        chunkRequests.add((
          offset: offset,
          isLast: isLast,
          length: chunkBytes.length,
        ));
        if (_failedCount < failFirstNChunksWith503 && offset > 0) {
          _failedCount++;
          req.response.statusCode = HttpStatus.serviceUnavailable;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode(<String, Object?>{'error': 'transient relay hiccup'}),
          );
          await req.response.close();
          continue;
        }
        _receivedByOffset[offset] = chunkBytes;
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode(<String, Object?>{
            'transferId': transferId,
            'receivedOffset': offset + chunkBytes.length,
          }),
        );
        await req.response.close();
        continue;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    }
  }

  void _handleWsEnvelope(WebSocket ws, Map<String, Object?> env) {
    final type = env['type'] as String? ?? '';
    final id = env['id'] as String? ?? '';
    final payload =
        (env['payload'] as Map?)?.cast<String, Object?>() ??
        const <String, Object?>{};
    switch (type) {
      case HubMessageType.nodeFileTransferInit:
        initPayloads.add(payload);
        final transferId = payload['transferId'] as String? ?? '';
        final filename = payload['filename'] as String? ?? 'attachment.bin';
        final byteSize = (payload['byteSize'] as num?)?.toInt() ?? 0;
        final mimeType = payload['mimeType'] as String?;
        final isImage = mimeType?.startsWith('image/') ?? false;
        ws.add(
          jsonEncode(<String, Object?>{
            'v': kHubProtocolVersion,
            'id': 'ack-$id',
            'correlationId': id,
            'type': HubMessageType.ack,
            'ts': DateTime.now().millisecondsSinceEpoch,
            'payload': <String, Object?>{
              'ok': true,
              'transferId': transferId,
              'chunkSize': chunkSize,
              'maxBytes': maxBytes,
              'resumeOffset': resumeOffsetOnInit,
              if (alreadyCommittedOnInit) 'alreadyCommitted': true,
              if (alreadyCommittedOnInit)
                'file': <String, Object?>{
                  'resolvedPath': '/workspace/demo/.polyglot/staging/$filename',
                  'displayName': filename,
                  'byteSize': byteSize,
                  'isImage': isImage,
                  'mimeType': mimeType,
                },
            },
          }),
        );
      case HubMessageType.nodeFileTransferCommit:
        commitPayloads.add(payload);
        final lastInit = initPayloads.last;
        final filename = lastInit['filename'] as String? ?? 'attachment.bin';
        final mimeType = lastInit['mimeType'] as String?;
        final isImage = mimeType?.startsWith('image/') ?? false;
        ws.add(
          jsonEncode(<String, Object?>{
            'v': kHubProtocolVersion,
            'id': 'ack-$id',
            'correlationId': id,
            'type': HubMessageType.ack,
            'ts': DateTime.now().millisecondsSinceEpoch,
            'payload': <String, Object?>{
              'ok': true,
              'file': <String, Object?>{
                'resolvedPath': '/workspace/demo/.polyglot/staging/$filename',
                'displayName': filename,
                'byteSize': assembledBytes.length + resumeOffsetOnInit,
                'isImage': isImage,
                'mimeType': mimeType,
                'sha256': 'deadbeef',
              },
            },
          }),
        );
      case HubMessageType.nodeFileTransferAbort:
        abortPayloads.add(payload);
        ws.add(
          jsonEncode(<String, Object?>{
            'v': kHubProtocolVersion,
            'id': 'ack-$id',
            'correlationId': id,
            'type': HubMessageType.ack,
            'ts': DateTime.now().millisecondsSinceEpoch,
            'payload': const <String, Object?>{'ok': true},
          }),
        );
    }
  }

  Future<void> close() async {
    await _ws?.close();
    await _server.close(force: true);
  }
}

Future<({HubRelayService relay, Directory tmpDir, PolyglotDatabase db})>
_createConnectedRelay(_FakeTransferHub hub) async {
  final tmpDir = Directory.systemTemp.createTempSync('polyglot_xfer_test_');
  final settingsService = SettingsService(
    store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
  );
  await settingsService.setHubRelayConfig(
    enabled: true,
    url: hub.baseUri.toString(),
    token: 'test-token',
    deviceId: 'client-demo',
    deviceName: 'Test Client',
    nodeId: 'client-demo',
    shareLocalNode: false,
  );
  final db = PolyglotDatabase.inMemory();
  final workspaceService = WorkspaceService(settingsService: settingsService);
  final runner = _StubProcessRunner();
  final registry = AgentRegistry(
    processRunner: runner,
    settingsService: settingsService,
  );
  final eventBus = AgentStateEventBus();
  final logBuffer = LogBuffer();
  late final SessionManager sessionManager;
  sessionManager = SessionManager(
    processRunner: runner,
    eventBus: eventBus,
    logBuffer: logBuffer,
    database: db,
    agentRegistry: registry,
  );
  final relay = HubRelayService(
    settingsService: settingsService,
    workspaceService: workspaceService,
    agentRegistry: registry,
    getSessionManager: () => sessionManager,
    autoReconnect: false,
  );
  await relay.connect();
  expect(relay.isConnected, isTrue);
  return (relay: relay, tmpDir: tmpDir, db: db);
}

void main() {
  group('HubRelayService node.file.transfer client', () {
    test('uploads multi-chunk payload with transient 503 retry and returns staged remote path', () async {
      final hub = await _FakeTransferHub.start();
      hub.chunkSize = 16 * 1024;
      hub.failFirstNChunksWith503 = 1;
      final env = await _createConnectedRelay(hub);
      try {
        // 40 KiB payload -> 3 chunks (16 KiB + 16 KiB + 8 KiB).
        final payload = Uint8List.fromList(
          List<int>.generate(40 * 1024, (i) => i % 251),
        );
        final progressEvents = <int>[];

        final result = await env.relay.uploadFileToRemoteNode(
          nodeId: 'node-demo',
          filename: 'screenshot.png',
          bytes: payload,
          mimeType: 'image/png',
          sessionId: 'sess-demo',
          workspacePath: '/workspace/demo',
          transferId: 'xfer_test_001',
          onProgress: progressEvents.add,
        );

        expect(
          result.resolvedPath,
          '/workspace/demo/.polyglot/staging/screenshot.png',
        );
        expect(result.displayName, 'screenshot.png');
        expect(result.isImage, isTrue);
        expect(result.mimeType, 'image/png');
        expect(result.byteSize, payload.length);
        expect(hub.assembledBytes, equals(payload));

        // 3 chunks + 1 retry on chunk #2 = 4 HTTP PUT requests.
        expect(hub.chunkRequests.length, 4);
        expect(hub.chunkRequests.first.offset, 0);
        expect(hub.chunkRequests.first.isLast, isFalse);
        expect(hub.chunkRequests.last.offset, 32 * 1024);
        expect(hub.chunkRequests.last.isLast, isTrue);

        expect(hub.initPayloads.single['transferId'], 'xfer_test_001');
        expect(hub.commitPayloads.single['transferId'], 'xfer_test_001');
        expect(progressEvents.first, 0);
        expect(progressEvents.last, 100);
      } finally {
        env.relay.dispose();
        env.db.close();
        await hub.close();
        if (env.tmpDir.existsSync()) env.tmpDir.deleteSync(recursive: true);
      }
    });

    test(
      'honors resumeOffset on retry and skips already uploaded prefix',
      () async {
        final hub = await _FakeTransferHub.start();
        hub.chunkSize = 16 * 1024;
        hub.resumeOffsetOnInit = 16 * 1024;
        final env = await _createConnectedRelay(hub);
        try {
          final payload = Uint8List.fromList(
            List<int>.generate(24 * 1024, (i) => (i * 7) % 256),
          );
          final result = await env.relay.uploadFileToRemoteNode(
            nodeId: 'node-demo',
            filename: 'notes.txt',
            bytes: payload,
            mimeType: 'text/plain',
            transferId: 'xfer_resume_002',
          );

          expect(
            result.resolvedPath,
            '/workspace/demo/.polyglot/staging/notes.txt',
          );
          expect(hub.chunkRequests.length, 1);
          expect(hub.chunkRequests.single.offset, 16 * 1024);
          expect(hub.chunkRequests.single.length, 8 * 1024);
          expect(hub.chunkRequests.single.isLast, isTrue);
          expect(hub.assembledBytes, equals(payload.sublist(16 * 1024)));
        } finally {
          env.relay.dispose();
          env.db.close();
          await hub.close();
          if (env.tmpDir.existsSync()) env.tmpDir.deleteSync(recursive: true);
        }
      },
    );

    test(
      'short-circuits immediately when init reports alreadyCommitted',
      () async {
        final hub = await _FakeTransferHub.start();
        hub.alreadyCommittedOnInit = true;
        final env = await _createConnectedRelay(hub);
        try {
          final payload = Uint8List.fromList(utf8.encode('already staged'));
          final result = await env.relay.uploadFileToRemoteNode(
            nodeId: 'node-demo',
            filename: 'dup.png',
            bytes: payload,
            mimeType: 'image/png',
            transferId: 'xfer_dup_003',
          );

          expect(
            result.resolvedPath,
            '/workspace/demo/.polyglot/staging/dup.png',
          );
          expect(hub.chunkRequests, isEmpty);
          expect(hub.commitPayloads, isEmpty);
        } finally {
          env.relay.dispose();
          env.db.close();
          await hub.close();
          if (env.tmpDir.existsSync()) env.tmpDir.deleteSync(recursive: true);
        }
      },
    );

    test('supports cancellation token and sends abort RPC cleanly', () async {
      final hub = await _FakeTransferHub.start();
      final env = await _createConnectedRelay(hub);
      try {
        final token = HubRelayCancellationToken()..cancel();
        await expectLater(
          env.relay.uploadFileToRemoteNode(
            nodeId: 'node-demo',
            filename: 'cancelled.bin',
            bytes: Uint8List(32),
            cancelToken: token,
          ),
          throwsA(isA<HubRelayCancelledException>()),
        );
        expect(hub.initPayloads, isEmpty);

        await env.relay.abortRemoteFileTransfer(
          nodeId: 'node-demo',
          transferId: 'xfer_abort_004',
          reason: 'removed_by_user',
        );
        expect(hub.abortPayloads.single['transferId'], 'xfer_abort_004');
        expect(hub.abortPayloads.single['reason'], 'removed_by_user');
      } finally {
        env.relay.dispose();
        env.db.close();
        await hub.close();
        if (env.tmpDir.existsSync()) env.tmpDir.deleteSync(recursive: true);
      }
    });
  });

  group('ComposerAttachment remote upload wire hygiene', () {
    test('omits client-only upload fields and bytesBase64 for remotely staged files', () {
      final localImg = ComposerAttachment.image(
        id: 'att-1',
        displayName: 'clip.png',
        mimeType: 'image/png',
        bytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
        path: '/local/cache/clip.png',
      );
      final staged = localImg.copyWithUploadState(
        path: '/workspace/demo/.polyglot/staging/clip.png',
        clearRelativePath: true,
        transferId: 'xfer_wire_005',
        uploadStatus: ComposerAttachmentUploadStatus.ready,
        uploadProgress: 100,
        localSourcePath: '/local/cache/clip.png',
      );

      final wire = staged.toJson();
      expect(wire['path'], '/workspace/demo/.polyglot/staging/clip.png');
      expect(wire.containsKey('bytesBase64'), isFalse);
      expect(wire.containsKey('transferId'), isFalse);
      expect(wire.containsKey('uploadStatus'), isFalse);
      expect(wire.containsKey('uploadProgress'), isFalse);
      expect(wire.containsKey('uploadError'), isFalse);
      expect(wire.containsKey('localSourcePath'), isFalse);
      expect(staged.bytes, isNotNull);
      expect(staged.localSourcePath, '/local/cache/clip.png');
    });

    test('preserves bytesBase64 for unstaged in-memory local images', () {
      final memoryImg = ComposerAttachment.image(
        id: 'att-2',
        displayName: 'paste.png',
        mimeType: 'image/png',
        bytes: Uint8List.fromList(<int>[10, 20, 30]),
      );
      final wire = memoryImg.toJson();
      expect(wire['bytesBase64'], isA<String>());
      expect(wire.containsKey('uploadStatus'), isFalse);
    });
  });
}
