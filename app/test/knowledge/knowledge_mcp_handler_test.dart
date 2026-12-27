import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/infra/polyglot_local_api_server.dart';
import 'package:polyglot/knowledge/knowledge_mcp_handler.dart';
import 'package:polyglot/knowledge/knowledge_service.dart';
import 'package:polyglot/knowledge/knowledge_sqlite_store.dart';

final class _StubLocalApiDelegate implements PolyglotLocalApiDelegate {
  @override
  String get appVersion => '1.0.0-test';

  @override
  Map<String, Object?> healthMemoryMetrics() => const <String, Object?>{};

  @override
  Future<LocalApiResponse> reapIdleSessions({
    bool includeActive = false,
    bool unloadCold = true,
    bool forceEligibleNow = true,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      Future<LocalApiResponse>.value(
        LocalApiResponse.error(HttpStatus.notImplemented, 'stub'),
      );
}

void main() {
  group('KnowledgeMcpHandler end-to-end via PolyglotLocalApiServer /mcp', () {
    late KnowledgeService service;
    late KnowledgeMcpHandler handler;
    late PolyglotLocalApiServer server;
    late HttpClient httpClient;
    late int clockMs;

    setUp(() async {
      clockMs = 1766800000000;
      service = KnowledgeService(
        store: KnowledgeSqliteStore.inMemory(authorityNodeId: 'desktop-mcp'),
        ownsStore: true,
        clock: () => clockMs,
        autoCompactEnabled: false,
      );
      handler = KnowledgeMcpHandler(knowledgeService: service);
      server = PolyglotLocalApiServer(delegate: _StubLocalApiDelegate());
      server.registerMcpExtension(handler);
      await server.ensureStarted();
      httpClient = HttpClient();
    });

    tearDown(() async {
      httpClient.close(force: true);
      await server.close();
      service.dispose();
    });

    Future<Map<String, Object?>> sendMcpRpc(
      String method, {
      Map<String, Object?>? params,
      int id = 1,
    }) async {
      final uri = Uri.parse('${server.baseUrl}/mcp');
      final req = await httpClient.postUrl(uri);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${server.authToken}');
      req.headers.contentType = ContentType.json;
      req.write(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'method': method,
          'params': ?params,
        }),
      );
      final resp = await req.close();
      final body = await utf8.decodeStream(resp);
      expect(resp.statusCode, HttpStatus.ok);
      return (jsonDecode(body) as Map<Object?, Object?>).cast<String, Object?>();
    }

    Future<({bool isError, Map<String, Object?> body})> callTool(
      String name,
      Map<String, Object?> arguments,
    ) async {
      final rpc = await sendMcpRpc(
        'tools/call',
        params: <String, Object?>{'name': name, 'arguments': arguments},
      );
      final result = (rpc['result']! as Map<Object?, Object?>).cast<String, Object?>();
      final content = (result['content']! as List<Object?>).first! as Map<Object?, Object?>;
      final decoded = (jsonDecode(content['text']! as String) as Map<Object?, Object?>)
          .cast<String, Object?>();
      return (isError: result['isError'] == true, body: decoded);
    }

    test('tools/list exposes all 5 ADR 0016 taxonomy tools with exact acpd-core schema parity', () async {
      final rpc = await sendMcpRpc('tools/list');
      final result = (rpc['result']! as Map<Object?, Object?>).cast<String, Object?>();
      final tools = (result['tools']! as List<Object?>)
          .cast<Map<Object?, Object?>>()
          .map((t) => t.cast<String, Object?>())
          .toList();

      // Exact N0 property key sets mirroring polyglot-acpd/crates/acpd-core/src/mcp/extensions.rs.
      const expectedProperties = <String, Set<String>>{
        'polyglot_taxonomy_catalog': <String>{
          'includeArchived',
          'includePruned',
          'nodeId',
        },
        'polyglot_taxonomy_list_sessions': <String>{
          'folderId',
          'tag',
          'retention',
          'sinceMs',
          'limit',
          'nodeId',
        },
        'polyglot_taxonomy_file_session': <String>{
          'sessionId',
          'sourceNodeId',
          'folderId',
          'tags',
          'proposeNewTags',
          'digestSummary',
          'userPinned',
          'nodeId',
        },
        'polyglot_taxonomy_upsert_folder': <String>{
          'folderId',
          'name',
          'icon',
          'colorToken',
          'scope',
          'retention',
          'autoFile',
          'radarEligible',
          'anchorTags',
          'archive',
          'nodeId',
        },
        'polyglot_taxonomy_compact': <String>{
          'mode',
          'expectedRev',
          'undoPatchId',
          'synonymMerges',
          'nodeId',
        },
      };

      // Verify both direct handler.toolDefinitions and HTTP /mcp tools/list.
      for (final toolList in <List<Map<String, Object?>>>[
        handler.toolDefinitions,
        tools,
      ]) {
        for (final entry in expectedProperties.entries) {
          final tool = toolList.firstWhere(
            (t) => t['name'] == entry.key,
            orElse: () => fail('Missing MCP tool ${entry.key}'),
          );
          final props = ((tool['inputSchema']! as Map)['properties']! as Map)
              .keys
              .cast<String>()
              .toSet();
          expect(
            props,
            equals(entry.value),
            reason: 'Schema properties mismatch for ${entry.key}',
          );
        }
      }
    });

    test('rejects 25th active folder with 409 folder_cap_reached without advancing rev', () async {
      for (var i = 1; i <= 24; i++) {
        final created = await callTool('polyglot_taxonomy_upsert_folder', <String, Object?>{
          'folderId': 'fld-cap-$i',
          'name': 'Topic $i',
        });
        expect(created.isError, isFalse);
      }
      expect(service.currentRev, 24);

      final overflow = await callTool('polyglot_taxonomy_upsert_folder', <String, Object?>{
        'folderId': 'fld-cap-25',
        'name': 'Topic 25',
      });
      expect(overflow.isError, isTrue);
      expect(overflow.body['ok'], isFalse);
      expect(overflow.body['conflictCode'], 'folder_cap_reached');
      expect(service.currentRev, 24);
      expect(service.store.getFolder('fld-cap-25'), isNull);
    });

    test(
      'executes full upsert_folder -> file_session -> catalog -> list_sessions -> compact(dryRun/apply/undo) lifecycle',
      () async {
        // 1. Create folder via polyglot_taxonomy_upsert_folder.
        final createFolder = await callTool('polyglot_taxonomy_upsert_folder', <String, Object?>{
          'folderId': 'fld-coffee',
          'name': 'Pour-Over Coffee',
          'scope': 'personalMesh',
          'retention': 'active',
          'autoFile': true,
          'radarEligible': true,
          'anchorTags': <String>['coffee'],
        });
        expect(createFolder.isError, isFalse);
        expect(createFolder.body['ok'], isTrue);
        expect((createFolder.body['folder']! as Map)['id'], 'fld-coffee');

        // 2. File a session into the folder with tags + proposeNewTags + digestSummary.
        final filed = await callTool('polyglot_taxonomy_file_session', <String, Object?>{
          'sessionId': 'sess-v60',
          'sourceNodeId': 'pda-pixel',
          'folderId': 'fld-coffee',
          'tags': <String>['#Coffee'],
          'proposeNewTags': <String>['v60', 'grinder', 'ignored-third-proposal'],
          'digestSummary': 'Dialed Ethiopia Washed at 93C, 1:15 ratio.',
        });
        expect(filed.isError, isFalse);
        final overlay = (filed.body['overlay']! as Map).cast<String, Object?>();
        expect(overlay['folderId'], 'fld-coffee');
        final tags = (overlay['topicTags']! as List).cast<String>();
        expect(tags, containsAll(<String>['tag-coffee', 'tag-v60', 'tag-grinder']));
        expect(tags, isNot(contains('tag-ignored-third-proposal')));

        // Also file an unfiled Inbox session to verify __inbox__ filtering.
        await callTool('polyglot_taxonomy_file_session', <String, Object?>{
          'sessionId': 'sess-inbox-1',
          'tags': <String>['coffee-beans'],
          'digestSummary': 'Comparing Kenyan AA roasters.',
        });

        // 3. Query catalog.
        final catalog = await callTool('polyglot_taxonomy_catalog', const <String, Object?>{});
        expect(catalog.isError, isFalse);
        expect((catalog.body['folders']! as List), hasLength(1));
        expect((catalog.body['tags']! as List).length, greaterThanOrEqualTo(3));

        // 4. List sessions by folder and by __inbox__.
        final listedCoffee = await callTool('polyglot_taxonomy_list_sessions', <String, Object?>{
          'folderId': 'fld-coffee',
          'tag': 'coffee',
        });
        expect(listedCoffee.isError, isFalse);
        expect(listedCoffee.body['count'], 1);

        final listedInbox = await callTool('polyglot_taxonomy_list_sessions', <String, Object?>{
          'folderId': '__inbox__',
        });
        expect(listedInbox.isError, isFalse);
        expect(listedInbox.body['count'], 1);

        // 5. Compact dryRun (does NOT mutate state).
        final revBeforeDryRun = service.currentRev;
        final dryRun = await callTool('polyglot_taxonomy_compact', <String, Object?>{
          'mode': 'dryRun',
          'synonymMerges': <Map<String, Object?>>[
            <String, Object?>{
              'aliasNormalized': 'coffee-beans',
              'canonicalTagId': 'tag-coffee',
              'reason': 'fold_synonym',
            },
          ],
        });
        expect(dryRun.isError, isFalse);
        expect(dryRun.body['mode'], 'dryRun');
        expect(service.currentRev, revBeforeDryRun);
        expect(service.store.getAlias('coffee-beans'), isNull);
        expect((dryRun.body['report']! as Map)['proposedOpCount'], 1);

        // 6. Compact apply with stale expectedRev returns 409 compaction_stale.
        final staleApply = await callTool('polyglot_taxonomy_compact', <String, Object?>{
          'mode': 'apply',
          'expectedRev': 0,
          'synonymMerges': <Map<String, Object?>>[
            <String, Object?>{
              'aliasNormalized': 'coffee-beans',
              'canonicalTagId': 'tag-coffee',
            },
          ],
        });
        expect(staleApply.isError, isTrue);
        expect(staleApply.body['conflictCode'], 'compaction_stale');

        // 7. Compact apply with matching expectedRev succeeds and folds alias.
        final applied = await callTool('polyglot_taxonomy_compact', <String, Object?>{
          'mode': 'apply',
          'expectedRev': service.currentRev,
          'synonymMerges': <Map<String, Object?>>[
            <String, Object?>{
              'aliasNormalized': 'coffee-beans',
              'canonicalTagId': 'tag-coffee',
            },
          ],
        });
        expect(applied.isError, isFalse);
        expect(applied.body['applied'], isTrue);
        final compactPatchId = applied.body['patchId']! as String;
        expect(service.store.getAlias('coffee-beans')?.canonicalTagId, 'tag-coffee');

        // Alias resolves transparently in list_sessions!
        final listedByAlias = await callTool('polyglot_taxonomy_list_sessions', <String, Object?>{
          'tag': 'coffee-beans',
        });
        expect(listedByAlias.body['count'], 2);

        // 8. Compact undo reverts the compaction patch completely.
        final undone = await callTool('polyglot_taxonomy_compact', <String, Object?>{
          'mode': 'undo',
          'undoPatchId': compactPatchId,
        });
        expect(undone.isError, isFalse);
        expect(undone.body['ok'], isTrue);
        expect(service.store.getAlias('coffee-beans'), isNull);
      },
    );
  });
}
