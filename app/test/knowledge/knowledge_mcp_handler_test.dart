import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/infra/polyglot_local_api_server.dart';
import 'package:polyglot/knowledge/knowledge_mcp_handler.dart';
import 'package:polyglot/knowledge/knowledge_service.dart';
import 'package:polyglot/knowledge/knowledge_sqlite_store.dart';
import 'package:polyglot_core/polyglot_core.dart';

final class _StubLocalApiDelegate extends PolyglotLocalApiDelegate {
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

    test(
      'tools/list exposes all 5 Stage 2 polyglot_kb_* tools with exact acpd-core schema parity',
      () async {
        final rpc = await sendMcpRpc('tools/list');
        final result = (rpc['result']! as Map<Object?, Object?>)
            .cast<String, Object?>();
        final tools = (result['tools']! as List<Object?>)
            .cast<Map<Object?, Object?>>()
            .map((t) => t.cast<String, Object?>())
            .toList();

        // Exact Stage 2 schemas mirroring polyglot-acpd/crates/acpd-core/src/mcp/extensions.rs.
        const expectedKbSchemas = <
            String,
            ({
              Set<String> properties,
              List<String> required,
              bool readOnlyHint,
              bool idempotentHint,
              bool destructiveHint,
            })>{
          'polyglot_kb_crystallize': (
            properties: <String>{
              'cardId',
              'title',
              'summary',
              'entities',
              'topicTags',
              'folderId',
              'anchors',
              'scope',
              'userPinned',
              'cardKind',
              'nodeId',
            },
            required: <String>['title', 'summary'],
            readOnlyHint: false,
            idempotentHint: true,
            destructiveHint: false,
          ),
          'polyglot_kb_search': (
            properties: <String>{
              'query',
              'folderId',
              'tags',
              'cardKind',
              'includeArchived',
              'limit',
              'nodeId',
            },
            required: <String>[],
            readOnlyHint: true,
            idempotentHint: true,
            destructiveHint: false,
          ),
          'polyglot_kb_read': (
            properties: <String>{
              'cardId',
              'includeEdges',
              'includeAnchors',
              'nodeId',
            },
            required: <String>['cardId'],
            readOnlyHint: true,
            idempotentHint: true,
            destructiveHint: false,
          ),
          'polyglot_kb_link_edge': (
            properties: <String>{
              'fromCardId',
              'toCardId',
              'edgeType',
              'scope',
              'reason',
              'remove',
              'nodeId',
            },
            required: <String>['fromCardId', 'toCardId', 'edgeType'],
            readOnlyHint: false,
            idempotentHint: true,
            destructiveHint: false,
          ),
          'polyglot_kb_consolidate': (
            properties: <String>{
              'mode',
              'folderId',
              'candidateCardIds',
              'expectedRev',
              'patchId',
              'maxCandidates',
              'nodeId',
            },
            required: <String>['mode'],
            readOnlyHint: false,
            idempotentHint: true,
            destructiveHint: false,
          ),
        };

        for (final toolList in <List<Map<String, Object?>>>[
          handler.toolDefinitions,
          tools,
        ]) {
          for (final entry in expectedKbSchemas.entries) {
            final tool = toolList.firstWhere(
              (t) => t['name'] == entry.key,
              orElse: () => fail('Missing Stage 2 MCP tool ${entry.key}'),
            );
            final schema =
                (tool['inputSchema']! as Map<Object?, Object?>)
                    .cast<String, Object?>();
            final props = (schema['properties']! as Map<Object?, Object?>)
                .cast<String, Object?>();
            expect(
              props.keys.toSet(),
              equals(entry.value.properties),
              reason: 'Properties mismatch for ${entry.key}',
            );
            expect(
              schema['additionalProperties'],
              isFalse,
              reason: 'additionalProperties must be false for ${entry.key}',
            );
            final required =
                (schema['required'] as List<Object?>?)?.cast<String>() ??
                const <String>[];
            expect(
              required,
              equals(entry.value.required),
              reason: 'Required fields mismatch for ${entry.key}',
            );
            final annotations =
                (tool['annotations']! as Map<Object?, Object?>)
                    .cast<String, Object?>();
            expect(annotations['readOnlyHint'], entry.value.readOnlyHint);
            expect(annotations['idempotentHint'], entry.value.idempotentHint);
            expect(annotations['destructiveHint'], entry.value.destructiveHint);
          }

          // Verify nested constraints matching extensions.rs verbatim.
          final cryst = toolList.firstWhere(
            (t) => t['name'] == 'polyglot_kb_crystallize',
          );
          final crystProps =
              ((cryst['inputSchema']! as Map)['properties']! as Map)
                  .cast<String, Object?>();
          expect(
            (crystProps['cardKind']! as Map)['enum'],
            equals(<String>['atomic', 'moc']),
          );
          final anchorItems =
              ((crystProps['anchors']! as Map)['items']! as Map)
                  .cast<String, Object?>();
          expect(anchorItems['additionalProperties'], isFalse);
          expect(
            (anchorItems['required']! as List).cast<String>(),
            equals(<String>['nodeId', 'sessionId']),
          );

          final link = toolList.firstWhere(
            (t) => t['name'] == 'polyglot_kb_link_edge',
          );
          final linkProps =
              ((link['inputSchema']! as Map)['properties']! as Map)
                  .cast<String, Object?>();
          expect(
            (linkProps['edgeType']! as Map)['enum'],
            equals(<String>[
              'belongs_to_moc',
              'related_to',
              'supersedes',
              'contradicts',
            ]),
          );

          final consolidate = toolList.firstWhere(
            (t) => t['name'] == 'polyglot_kb_consolidate',
          );
          final consProps =
              ((consolidate['inputSchema']! as Map)['properties']! as Map)
                  .cast<String, Object?>();
          expect(
            (consProps['mode']! as Map)['enum'],
            equals(<String>['dry_run', 'apply', 'undo']),
          );
        }
      },
    );

    test(
      'enforces Stage 2 KB lifecycle: strict validation, GroundingValidator, FolderScope.isolated zero-bleed, Anti-False-Supersede, userPinned protection, and consolidate dry_run/apply/undo',
      () async {
        // Create one personalMesh folder and one isolated folder, and file sessions inside each.
        await callTool('polyglot_taxonomy_upsert_folder', <String, Object?>{
          'folderId': 'fld-mesh',
          'name': 'Engineering Mesh',
          'scope': 'personalMesh',
          'radarEligible': true,
        });
        await callTool('polyglot_taxonomy_upsert_folder', <String, Object?>{
          'folderId': 'fld-secret',
          'name': 'Private Vault',
          'scope': 'isolated',
          'radarEligible': false,
        });
        await callTool('polyglot_taxonomy_file_session', <String, Object?>{
          'sessionId': 'sess-mesh-caller',
          'folderId': 'fld-mesh',
          'tags': <String>['sqlite'],
        });
        await callTool('polyglot_taxonomy_file_session', <String, Object?>{
          'sessionId': 'sess-iso-caller',
          'folderId': 'fld-secret',
          'tags': <String>['sqlite'],
        });

        // 1. Undeclared property is rejected cleanly (additionalProperties: false).
        final undeclared = await callTool('polyglot_kb_search', <String, Object?>{
          'query': 'test',
          'unexpectedFlag': true,
        });
        expect(undeclared.isError, isTrue);
        expect(undeclared.body['error'] as String, contains('Undeclared property'));

        // 2. Crystallize atomic cards in mesh + isolated folders.
        final meshCard1 = await callTool('polyglot_kb_crystallize', <String, Object?>{
          'cardId': 'card-m-1',
          'title': 'SQLite FTS5 Setup',
          'summary': 'Use unicode61 with CJK bigram sidecar column.',
          'entities': <String>['FTS5', 'unicode61'],
          'topicTags': <String>['sqlite'],
          'folderId': 'fld-mesh',
          'scope': 'desktop',
          'anchors': <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': 'desktop-mcp',
              'sessionId': 'sess-m-1',
              'entryId': 'e-1',
            },
          ],
        });
        expect(meshCard1.isError, isFalse);
        expect(meshCard1.body['ok'], isTrue);

        // User pins a dedicated card -> autonomous MCP agent cannot overwrite it.
        final pinnedByUser = service.crystallizeCard(
          cardId: 'card-m-pinned',
          title: 'User Pinned Decision',
          summary: 'Immutable user-authored invariant.',
          entities: const <String>['UserPinned'],
          topicTags: const <String>['sqlite'],
          updateFolder: true,
          folderId: 'fld-mesh',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: 'desktop-mcp', sessionId: 'sess-m-pinned'),
          ],
          scope: 'desktop',
          userPinned: true,
          actor: CurationActor.user,
          reason: 'user_pin_card',
        );
        expect(pinnedByUser.result.ok, isTrue);
        expect(service.store.getCard('card-m-pinned')?.userPinned, isTrue);

        final pinnedOverwrite = await callTool('polyglot_kb_crystallize', <String, Object?>{
          'cardId': 'card-m-pinned',
          'title': 'Agent Attempted Overwrite',
          'summary': 'Should be blocked by userPinned.',
          'folderId': 'fld-mesh',
          'anchors': <Map<String, Object?>>[
            <String, Object?>{'nodeId': 'desktop-mcp', 'sessionId': 'sess-m-pinned'},
          ],
        });
        expect(pinnedOverwrite.isError, isTrue);
        expect(service.store.getCard('card-m-pinned')?.title, 'User Pinned Decision');

        final meshCard2 = await callTool('polyglot_kb_crystallize', <String, Object?>{
          'cardId': 'card-m-2',
          'title': 'SQLite FTS5 Tuning',
          'summary': 'Keep median latency under 5ms on 1,000 cards.',
          'entities': <String>['FTS5', '5ms'],
          'topicTags': <String>['sqlite'],
          'folderId': 'fld-mesh',
          'scope': 'desktop',
          'anchors': <Map<String, Object?>>[
            <String, Object?>{'nodeId': 'desktop-mcp', 'sessionId': 'sess-m-2'},
          ],
        });
        expect(meshCard2.isError, isFalse);

        final meshCardMobileScope = await callTool('polyglot_kb_crystallize', <String, Object?>{
          'cardId': 'card-m-mobile',
          'title': 'Mobile SQLite Cache',
          'summary': 'PDA cache uses lightweight SQLite mirror.',
          'topicTags': <String>['sqlite'],
          'folderId': 'fld-mesh',
          'scope': 'mobile',
          'anchors': <Map<String, Object?>>[
            <String, Object?>{'nodeId': 'desktop-mcp', 'sessionId': 'sess-m-3'},
          ],
        });
        expect(meshCardMobileScope.isError, isFalse);

        final isoCard = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbCrystallize,
          args: const <String, Object?>{
            'cardId': 'card-iso-1',
            'title': 'Isolated FTS5 Secret',
            'summary': 'Top secret isolated SQLite credential note.',
            'entities': <String>['FTS5'],
            'topicTags': <String>['sqlite'],
            'folderId': 'fld-secret',
            'anchors': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': 'desktop-mcp',
                'sessionId': 'sess-iso-1',
              },
            ],
          },
          context: const McpCallContext(callerSessionId: 'sess-iso-caller'),
        );
        expect(isoCard!.statusCode, HttpStatus.ok);

        // R2 regression: updating card-m-1 without passing entities preserves verbatim entities[].
        final partialUpdate = await callTool('polyglot_kb_crystallize', <String, Object?>{
          'cardId': 'card-m-1',
          'title': 'SQLite FTS5 Setup',
          'summary': 'Use unicode61 with CJK bigram sidecar column (updated).',
          'folderId': 'fld-mesh',
        });
        expect(partialUpdate.isError, isFalse);
        expect(
          service.store.getCard('card-m-1')?.entities,
          equals(<String>['FTS5', 'unicode61']),
        );

        // R1 regression: crystallize, link_edge, and consolidate enforce FolderScope.isolated fail-closed.
        final stealIsoCard = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbCrystallize,
          args: const <String, Object?>{
            'cardId': 'card-iso-1',
            'title': 'Hijacked',
            'summary': 'Attempted move to mesh.',
            'folderId': 'fld-mesh',
            'anchors': <Map<String, Object?>>[
              <String, Object?>{'nodeId': 'desktop-mcp', 'sessionId': 'sess-m-1'},
            ],
          },
          context: const McpCallContext(callerSessionId: 'sess-mesh-caller'),
        );
        expect(stealIsoCard!.statusCode, HttpStatus.forbidden);
        expect(stealIsoCard.body['conflictCode'], 'isolation_boundary_crossed');
        expect(service.store.getCard('card-iso-1')?.folderId, 'fld-secret');

        final isoWriteToMesh = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbCrystallize,
          args: const <String, Object?>{
            'cardId': 'card-iso-leak',
            'title': 'Attempted Leak',
            'summary': 'Isolated caller writing into mesh.',
            'folderId': 'fld-mesh',
            'anchors': <Map<String, Object?>>[
              <String, Object?>{'nodeId': 'desktop-mcp', 'sessionId': 'sess-iso-1'},
            ],
          },
          context: const McpCallContext(callerSessionId: 'sess-iso-caller'),
        );
        expect(isoWriteToMesh!.statusCode, HttpStatus.forbidden);
        expect(isoWriteToMesh.body['conflictCode'], 'isolation_boundary_crossed');

        // Isolated caller omitting folderId auto-pins the new card into fld-secret (never Inbox).
        final isoDefaultFolder = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbCrystallize,
          args: const <String, Object?>{
            'cardId': 'card-iso-2',
            'title': 'Isolated Note 2',
            'summary': 'Auto-filed into isolated folder.',
            'entities': <String>['FTS5'],
            'topicTags': <String>['sqlite'],
          },
          context: const McpCallContext(callerSessionId: 'sess-iso-caller'),
        );
        expect(isoDefaultFolder!.statusCode, HttpStatus.ok);
        expect(service.store.getCard('card-iso-2')?.folderId, 'fld-secret');

        // Non-isolated caller cannot link edges between two isolated cards.
        final meshMutateIsoEdge = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbLinkEdge,
          args: const <String, Object?>{
            'fromCardId': 'card-iso-1',
            'toCardId': 'card-iso-2',
            'edgeType': 'related_to',
          },
          context: const McpCallContext(callerSessionId: 'sess-mesh-caller'),
        );
        expect(meshMutateIsoEdge!.statusCode, HttpStatus.forbidden);
        expect(meshMutateIsoEdge.body['conflictCode'], 'isolation_boundary_crossed');

        // Non-isolated caller cannot consolidate isolated folder or isolated candidateCardIds.
        final meshConsolidateIsoFolder = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbConsolidate,
          args: const <String, Object?>{
            'mode': 'dry_run',
            'folderId': 'fld-secret',
          },
          context: const McpCallContext(callerSessionId: 'sess-mesh-caller'),
        );
        expect(meshConsolidateIsoFolder!.statusCode, HttpStatus.forbidden);
        expect(
          meshConsolidateIsoFolder.body['conflictCode'],
          'isolation_boundary_crossed',
        );

        final meshConsolidateIsoCard = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbConsolidate,
          args: const <String, Object?>{
            'mode': 'dry_run',
            'candidateCardIds': <String>['card-iso-1'],
          },
          context: const McpCallContext(callerSessionId: 'sess-mesh-caller'),
        );
        expect(meshConsolidateIsoCard!.statusCode, HttpStatus.forbidden);
        expect(
          meshConsolidateIsoCard.body['conflictCode'],
          'isolation_boundary_crossed',
        );

        // Unscoped dry_run from non-isolated caller never leaks isolated cards in funnel.
        final meshUnscopedDryRun = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbConsolidate,
          args: const <String, Object?>{'mode': 'dry_run'},
          context: const McpCallContext(callerSessionId: 'sess-mesh-caller'),
        );
        expect(meshUnscopedDryRun!.statusCode, HttpStatus.ok);
        final funnelCards =
            ((meshUnscopedDryRun.body['funnel']! as Map)['relatedCardIds']!
                    as List)
                .cast<String>();
        expect(funnelCards, isNot(contains('card-iso-1')));
        expect(funnelCards, isNot(contains('card-iso-2')));

        // 3. GroundingValidator rejects uncited Auto-MOC without advancing rev.
        final revBeforeBadMoc = service.currentRev;
        final badMoc = await callTool('polyglot_kb_crystallize', <String, Object?>{
          'cardId': 'moc-ungrounded',
          'cardKind': 'moc',
          'title': 'Ungrounded MOC',
          'summary': 'Contains no card citations at all.',
          'folderId': 'fld-mesh',
        });
        expect(badMoc.isError, isTrue);
        expect(badMoc.body['conflictCode'], 'grounding_failed');
        expect(service.currentRev, revBeforeBadMoc);

        // 4. FolderScope.isolated zero-bleed in search, read, and link_edge.
        final defaultSearch = await callTool('polyglot_kb_search', <String, Object?>{
          'query': 'FTS5',
        });
        expect(defaultSearch.isError, isFalse);
        final defaultIds = (defaultSearch.body['cards']! as List)
            .cast<Map<Object?, Object?>>()
            .map((c) => c['id'])
            .toList();
        expect(defaultIds, containsAll(<String>['card-m-1', 'card-m-2']));
        expect(defaultIds, isNot(contains('card-iso-1')));

        // Even explicitly passing folderId='fld-secret' from a non-isolated caller returns 0 cards.
        final meshBypassAttempt = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbSearch,
          args: const <String, Object?>{
            'query': 'FTS5',
            'folderId': 'fld-secret',
          },
          context: const McpCallContext(callerSessionId: 'sess-mesh-caller'),
        );
        expect(meshBypassAttempt!.statusCode, HttpStatus.ok);
        expect(meshBypassAttempt.body['cards'], isEmpty);

        // Caller inside fld-secret sees ONLY fld-secret cards (zero mesh bleed).
        final isoSearch = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbSearch,
          args: const <String, Object?>{'query': 'FTS5'},
          context: const McpCallContext(callerSessionId: 'sess-iso-caller'),
        );
        expect(isoSearch!.statusCode, HttpStatus.ok);
        final isoIds = (isoSearch.body['cards']! as List)
            .cast<Map<Object?, Object?>>()
            .map((c) => c['id'])
            .toList();
        expect(isoIds, containsAll(<String>['card-iso-1', 'card-iso-2']));
        expect(isoIds, isNot(contains('card-m-1')));

        // Reading isolated card from non-isolated caller fails with 403 isolation_boundary_crossed.
        final blockedRead = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbRead,
          args: const <String, Object?>{'cardId': 'card-iso-1'},
          context: const McpCallContext(callerSessionId: 'sess-mesh-caller'),
        );
        expect(blockedRead!.statusCode, HttpStatus.forbidden);
        expect(blockedRead.body['conflictCode'], 'isolation_boundary_crossed');

        // Caller inside fld-secret can read card-iso-1 and toggle includeAnchors=false.
        final allowedIsoRead = await handler.handleToolCall(
          toolName: KnowledgeMcpHandler.toolKbRead,
          args: const <String, Object?>{
            'cardId': 'card-iso-1',
            'includeAnchors': false,
          },
          context: const McpCallContext(callerSessionId: 'sess-iso-caller'),
        );
        expect(allowedIsoRead!.statusCode, HttpStatus.ok);
        expect(allowedIsoRead.body.containsKey('anchors'), isFalse);
        expect((allowedIsoRead.body['card']! as Map).containsKey('anchors'), isFalse);

        final crossIsoEdge = await callTool('polyglot_kb_link_edge', <String, Object?>{
          'fromCardId': 'card-m-1',
          'toCardId': 'card-iso-1',
          'edgeType': 'related_to',
        });
        expect(crossIsoEdge.isError, isTrue);
        expect(crossIsoEdge.body['conflictCode'], 'isolation_boundary_crossed');

        // 5. Anti-False-Supersede: rejects mismatched scope, allows same scope, supports remove=true.
        final badSupersede = await callTool('polyglot_kb_link_edge', <String, Object?>{
          'fromCardId': 'card-m-mobile',
          'toCardId': 'card-m-1',
          'edgeType': 'supersedes',
        });
        expect(badSupersede.isError, isTrue);
        expect(badSupersede.body['conflictCode'], 'invalid_supersedes_scope');

        final okSupersede = await callTool('polyglot_kb_link_edge', <String, Object?>{
          'fromCardId': 'card-m-2',
          'toCardId': 'card-m-1',
          'edgeType': 'supersedes',
          'scope': 'desktop',
        });
        expect(okSupersede.isError, isFalse);
        expect(okSupersede.body['ok'], isTrue);

        // Non-destructive: old card remains readable and carries the incoming supersedes edge + anchors.
        final readOld = await callTool('polyglot_kb_read', <String, Object?>{
          'cardId': 'card-m-1',
          'includeEdges': true,
          'includeAnchors': true,
        });
        expect(readOld.isError, isFalse);
        expect((readOld.body['edges']! as List), hasLength(1));
        expect((readOld.body['anchors']! as List), hasLength(1));

        final removeEdge = await callTool('polyglot_kb_link_edge', <String, Object?>{
          'fromCardId': 'card-m-2',
          'toCardId': 'card-m-1',
          'edgeType': 'supersedes',
          'remove': true,
        });
        expect(removeEdge.isError, isFalse);
        final readAfterRemove = await callTool('polyglot_kb_read', <String, Object?>{
          'cardId': 'card-m-1',
          'includeEdges': true,
        });
        expect((readAfterRemove.body['edges']! as List), isEmpty);

        // 6. Seed 3 more mesh sqlite cards (total 6) and run polyglot_kb_consolidate dry_run/apply/undo.
        for (var i = 4; i <= 6; i++) {
          final seeded = await callTool('polyglot_kb_crystallize', <String, Object?>{
            'cardId': 'card-m-$i',
            'title': 'SQLite Pattern $i',
            'summary': 'SQLite WAL and FTS5 note #$i.',
            'topicTags': <String>['sqlite'],
            'folderId': 'fld-mesh',
            'anchors': <Map<String, Object?>>[
              <String, Object?>{'nodeId': 'desktop-mcp', 'sessionId': 'sess-m-$i'},
            ],
          });
          expect(seeded.isError, isFalse);
        }

        // Bounded candidateCardIds restricts consolidation evaluation cleanly.
        final scopedDryRun = await callTool('polyglot_kb_consolidate', <String, Object?>{
          'mode': 'dry_run',
          'folderId': 'fld-mesh',
          'candidateCardIds': <String>['card-m-1', 'card-m-2'],
        });
        expect(scopedDryRun.isError, isFalse);
        expect((scopedDryRun.body['report']! as Map)['proposedOpCount'], 0);

        final dryRun = await callTool('polyglot_kb_consolidate', <String, Object?>{
          'mode': 'dry_run',
          'folderId': 'fld-mesh',
        });
        expect(dryRun.isError, isFalse);
        expect(dryRun.body['mode'], 'dry_run');
        expect((dryRun.body['report']! as Map)['proposedOpCount'], greaterThan(0));

        final staleApply = await callTool('polyglot_kb_consolidate', <String, Object?>{
          'mode': 'apply',
          'folderId': 'fld-mesh',
          'expectedRev': 0,
        });
        expect(staleApply.isError, isTrue);
        expect(staleApply.body['conflictCode'], 'compaction_stale');

        final applied = await callTool('polyglot_kb_consolidate', <String, Object?>{
          'mode': 'apply',
          'folderId': 'fld-mesh',
          'expectedRev': service.currentRev,
        });
        expect(applied.isError, isFalse);
        expect(applied.body['applied'], isTrue);
        final consolidatePatchId = applied.body['patchId']! as String;

        // Searching with cardKind='moc' finds the newly synthesized grounded Auto-MOC.
        final mocSearch = await callTool('polyglot_kb_search', <String, Object?>{
          'cardKind': 'moc',
          'folderId': 'fld-mesh',
        });
        expect(mocSearch.isError, isFalse);
        expect((mocSearch.body['cards']! as List), hasLength(1));

        // Undo via polyglot_kb_consolidate(mode: 'undo', patchId: ...) reverts cleanly.
        final undone = await callTool('polyglot_kb_consolidate', <String, Object?>{
          'mode': 'undo',
          'patchId': consolidatePatchId,
        });
        expect(undone.isError, isFalse);
        expect(undone.body['ok'], isTrue);

        final mocSearchAfterUndo = await callTool('polyglot_kb_search', <String, Object?>{
          'cardKind': 'moc',
          'folderId': 'fld-mesh',
        });
        expect((mocSearchAfterUndo.body['cards']! as List), isEmpty);
      },
    );
  });
}
