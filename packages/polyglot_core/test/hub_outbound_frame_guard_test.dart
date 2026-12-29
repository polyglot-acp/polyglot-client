import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

final class _CaptureHubServer {
  _CaptureHubServer._(this._server);

  final HttpServer _server;
  final List<HubEnvelope> received = <HubEnvelope>[];
  final List<WebSocket> sockets = <WebSocket>[];

  Uri get baseUri => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<_CaptureHubServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final hub = _CaptureHubServer._(server);
    unawaited(hub._serve());
    return hub;
  }

  Future<void> _serve() async {
    await for (final req in _server) {
      if (req.uri.path == '/v1/nodes') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, Object?>{'nodes': const []}));
        await req.response.close();
        continue;
      }
      if (req.uri.path == '/v1/ws') {
        final ws = await WebSocketTransformer.upgrade(req);
        sockets.add(ws);
        ws.listen((raw) {
          if (raw is! String) return;
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            received.add(
              HubEnvelope.fromJson(
                decoded.map((k, v) => MapEntry(k.toString(), v)),
              ),
            );
          }
        });
        continue;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    }
  }

  Future<void> close() async {
    for (final ws in sockets) {
      await ws.close();
    }
    await _server.close(force: true);
  }
}

void main() {
  group('HubClientTransport outbound frame size guard', () {
    late _CaptureHubServer server;
    late List<String> logs;
    late HubClientTransport transport;

    setUp(() async {
      server = await _CaptureHubServer.start();
      logs = <String>[];
      transport = HubClientTransport(
        autoReconnect: false,
        onLog: logs.add,
      );
      await transport.connect(
        config: HubClientConnectionConfig(
          serverUrl: server.baseUri.toString(),
          token: 'tok-guard-test',
          localNodeId: 'node-desktop-1',
          localDeviceName: 'Desktop',
        ),
      );
      server.received.clear();
      logs.clear();
    });

    tearDown(() async {
      transport.dispose();
      await server.close();
    });

    test(
      'blocks oversized correlated response on any message type, logs type/sessionId/bytes, and returns explicit error to requester',
      () async {
        // ~13 MiB payload exceeds outbound guard while staying testable in RAM.
        final hugeBlob = 'x' * (13 * 1024 * 1024);
        transport.sendIfOpen(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-desktop-1',
            correlationId: 'req-sub-99',
            payload: <String, Object?>{
              'header': <String, Object?>{'id': 'sess-huge-1'},
              'blob': hugeBlob,
            },
          ),
        );

        await Future<void>.delayed(const Duration(milliseconds: 100));

        // Oversized snapshot must NEVER be transmitted on the wire.
        expect(
          server.received.where((e) => e.type == HubMessageType.sessionSnapshot),
          isEmpty,
        );

        // Requester receives an explicit correlated error frame instead.
        final errFrames = server.received
            .where((e) => e.type == HubMessageType.error)
            .toList();
        expect(errFrames, hasLength(1));
        expect(errFrames.single.correlationId, 'req-sub-99');
        expect(errFrames.single.payload['code'], 'payload_too_large');

        // Log must include message type, sessionId, and byte count.
        final combinedLogs = logs.join('\n');
        expect(combinedLogs, contains(HubMessageType.sessionSnapshot));
        expect(combinedLogs, contains('sess-huge-1'));
        expect(combinedLogs, matches(RegExp(r'\d{8,}')));
      },
    );

    test(
      'blocks oversized outbound multi-byte UTF-8 frame even when Dart String.length is below limit',
      () async {
        // 4.5M Chinese chars => 4.5M UTF-16 units (< 12M), but ~13.5 MiB UTF-8 (> 12 MiB)!
        final hugeCjk = '汉' * 4500000;
        await expectLater(
          () => transport.sendCorrelatedRpc(
            HubEnvelope(
              type: HubMessageType.nodeFileWrite,
              nodeId: 'node-desktop-1',
              payload: <String, Object?>{
                'sessionId': 'sess-cjk-rpc',
                'text': hugeCjk,
              },
            ),
            timeoutMessage: 'timed out',
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'payload_too_large',
            ),
          ),
        );

        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(server.received, isEmpty);
        final combinedLogs = logs.join('\n');
        expect(combinedLogs, contains(HubMessageType.nodeFileWrite));
        expect(combinedLogs, contains('sess-cjk-rpc'));
      },
    );

    test(
      'blocks oversized session.delta and invokes onBlockedSessionDelta resync callback instead of silent drop',
      () async {
        final blockedDeltas = <({String sessionId, int bytes})>[];
        final deltaTransport = HubClientTransport(
          autoReconnect: false,
          onLog: logs.add,
          onBlockedSessionDelta: (sessionId, _, byteLength) {
            blockedDeltas.add((sessionId: sessionId, bytes: byteLength));
          },
        );
        addTearDown(deltaTransport.dispose);
        await deltaTransport.connect(
          config: HubClientConnectionConfig(
            serverUrl: server.baseUri.toString(),
            token: 'tok-delta-guard',
            localNodeId: 'node-desktop-1',
            localDeviceName: 'Desktop',
          ),
        );
        server.received.clear();
        logs.clear();

        deltaTransport.sendIfOpen(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'node-desktop-1',
            payload: <String, Object?>{
              'sessionId': 'sess-delta-giant',
              'seq': 9,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tool-huge',
                    'type': 'tool_call',
                    'blob': 'Z' * (13 * 1024 * 1024),
                  },
                },
              ],
            },
          ),
        );

        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(
          server.received.where((e) => e.type == HubMessageType.sessionDelta),
          isEmpty,
        );
        expect(blockedDeltas, hasLength(1));
        expect(blockedDeltas.single.sessionId, 'sess-delta-giant');
        expect(blockedDeltas.single.bytes, greaterThan(12 * 1024 * 1024));
        expect(logs.join('\n'), contains('sess-delta-giant'));
      },
    );
  });
}
