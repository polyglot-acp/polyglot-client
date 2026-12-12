import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/infra/polyglot_plan_mcp_server.dart';

void main() {
  group('PolyglotPlanMcpServer', () {
    late PolyglotPlanMcpServer server;
    late HttpClient client;

    setUp(() async {
      server = PolyglotPlanMcpServer();
      await server.ensureStarted();
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await server.close();
    });

    Future<(int, String)> postRpc(
      String url, {
      String? authHeader,
      required Map<String, Object?> body,
    }) async {
      final req = await client.postUrl(Uri.parse(url));
      req.headers.contentType = ContentType.json;
      if (authHeader != null) {
        req.headers.set(HttpHeaders.authorizationHeader, authHeader);
      }
      req.write(jsonEncode(body));
      final resp = await req.close();
      final text = await utf8.decoder.bind(resp).join();
      return (resp.statusCode, text);
    }

    test(
      'enforces Bearer auth, serves initialize + tools/list, and routes update_plan strictly to session',
      () async {
        final received = <List<PlanEntry>>[];
        server.registerSession('sess-codex-1', received.add);

        final cfg = server.mcpServerConfigForSession('sess-codex-1')!;
        final url = cfg['url']! as String;
        final headers = (cfg['headers']! as List).cast<Map<String, Object?>>();
        final authHeader = headers.first['value']! as String;

        // 1. Missing/wrong Bearer token rejected with 401
        final (unauthCode, _) = await postRpc(
          url,
          body: const {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'},
        );
        expect(unauthCode, equals(HttpStatus.unauthorized));

        // 2. Initialize + tools/list succeed with Bearer token
        final (initCode, initText) = await postRpc(
          url,
          authHeader: authHeader,
          body: const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'initialize',
            'params': {'protocolVersion': '2025-06-18'},
          },
        );
        expect(initCode, equals(HttpStatus.ok));
        expect(jsonDecode(initText)['result']['serverInfo']['name'], 'polyglot_plan');

        final (listCode, listText) = await postRpc(
          url,
          authHeader: authHeader,
          body: const {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'},
        );
        expect(listCode, equals(HttpStatus.ok));
        final tools = jsonDecode(listText)['result']['tools'] as List<Object?>;
        expect(tools, hasLength(1));
        expect((tools.single as Map)['name'], equals('update_plan'));
        expect(
          ((tools.single as Map)['annotations'] as Map)['readOnlyHint'],
          isTrue,
        );

        // 3. Valid tools/call routes cleanly to the session callback
        final (callCode, callText) = await postRpc(
          url,
          authHeader: authHeader,
          body: const {
            'jsonrpc': '2.0',
            'id': 3,
            'method': 'tools/call',
            'params': {
              'name': 'update_plan',
              'arguments': {
                'steps': [
                  {'title': 'Inspect protocol', 'status': 'completed'},
                  {'title': 'Wire MCP server', 'status': 'in_progress'},
                  {'title': 'Verify live Codex', 'status': 'pending'},
                ],
              },
            },
          },
        );
        expect(callCode, equals(HttpStatus.ok));
        expect(jsonDecode(callText)['result']['isError'], isFalse);
        expect(received, hasLength(1));
        expect(received.single.map((e) => '${e.status}:${e.content}'), [
          'completed:Inspect protocol',
          'in_progress:Wire MCP server',
          'pending:Verify live Codex',
        ]);

        // 4. Malformed arguments return isError: true without corrupting state
        final (badCode, badText) = await postRpc(
          url,
          authHeader: authHeader,
          body: const {
            'jsonrpc': '2.0',
            'id': 4,
            'method': 'tools/call',
            'params': {'name': 'update_plan', 'arguments': {'steps': 'oops'}},
          },
        );
        expect(badCode, equals(HttpStatus.ok));
        expect(jsonDecode(badText)['result']['isError'], isTrue);
        expect(received, hasLength(1));
      },
    );
  });
}
