import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/git_worktree_inspector.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/polyglot_local_api_server.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/acpd_engine_bridge.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/session_manager.dart';
import 'package:polyglot/session/transcript_models.dart';

import '../helpers/fake_acpd_engine_bridge.dart';
import '../helpers/test_fakes.dart';

Future<({int statusCode, Map<String, Object?> body})> _sendJson(
  HttpClient client,
  String method,
  String url, {
  String? bearerToken,
  Map<String, Object?>? payload,
}) async {
  final req = await client.openUrl(method, Uri.parse(url));
  req.headers.contentType = ContentType.json;
  if (bearerToken != null) {
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
  }
  if (payload != null) {
    req.write(jsonEncode(payload));
  }
  final resp = await req.close();
  final raw = await utf8.decoder.bind(resp).join();
  final decoded = raw.trim().isEmpty
      ? const <String, Object?>{}
      : (jsonDecode(raw) as Map<Object?, Object?>).cast<String, Object?>();
  return (statusCode: resp.statusCode, body: decoded);
}

void main() {
  group('WorkspaceService persistent project folders', () {
    late Directory tempRoot;
    late SettingsService settingsService;
    late WorkspaceService workspaceService;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('polyglot_projects_');
      settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tempRoot.path, 'settings.json')),
      );
      await settingsService.load();
      workspaceService = WorkspaceService(settingsService: settingsService);
    });

    tearDown(() async {
      workspaceService.dispose();
      settingsService.dispose();
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'supports createIfMissing, alias rename, pin sorting, and safe removal',
      () async {
        final missingDir = p.join(tempRoot.path, 'new_repo');

        // 1. Missing directory rejected when createIfMissing is false.
        await expectLater(
          () => workspaceService.addProjectFolder(missingDir),
          throwsA(
            isA<WorkspaceFolderException>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );

        // 2. Relative path rejected with 400.
        await expectLater(
          () => workspaceService.addProjectFolder('relative/path'),
          throwsA(
            isA<WorkspaceFolderException>().having(
              (e) => e.statusCode,
              'statusCode',
              400,
            ),
          ),
        );

        // 3. createIfMissing creates folder on disk & persists in settings.
        final added = await workspaceService.addProjectFolder(
          missingDir,
          name: 'Alpha Repo',
          createIfMissing: true,
          selectActive: true,
        );
        expect(added.createdOnDisk, isTrue);
        expect(added.alreadyRegistered, isFalse);
        expect(Directory(missingDir).existsSync(), isTrue);
        expect(added.folder.displayName, 'Alpha Repo');
        expect(workspaceService.activeWorkspacePath, p.normalize(missingDir));

        // 4. Add second folder and pin it -> floats ahead of unpinned folder.
        final secondDir = p.join(tempRoot.path, 'beta_repo');
        await Directory(secondDir).create(recursive: true);
        final second = await workspaceService.addProjectFolder(secondDir);
        expect(second.createdOnDisk, isFalse);
        expect(second.folder.displayName, 'beta_repo');

        await workspaceService.updateProjectFolder(
          second.folder.id,
          name: 'Beta Pinned',
          pinned: true,
        );
        expect(
          workspaceService.projectFolders.map((f) => f.displayName).toList(),
          <String>['Beta Pinned', 'Alpha Repo'],
        );

        // 5. recentWorkspaces surfaces registered projects with custom names.
        final recents = workspaceService.recentWorkspaces(limit: 5);
        expect(recents.first.displayName, 'Beta Pinned');

        // 6. Removal removes from Projects list WITHOUT deleting disk dir.
        final removed = await workspaceService.removeProjectFolder(
          added.folder.id,
        );
        expect(removed, isTrue);
        expect(Directory(missingDir).existsSync(), isTrue);
        expect(workspaceService.projectFolders.length, 1);
      },
    );
  });

  group('PolyglotLocalApiServer (REST + MCP)', () {
    late Directory tempRoot;
    late String discoveryPath;
    late SettingsService settingsService;
    late WorkspaceService workspaceService;
    late PolyglotDatabase database;
    late AgentRegistry agentRegistry;
    late AgentStateEventBus eventBus;
    late SessionManager sessionManager;
    late PolyglotLocalApiService apiService;
    late PolyglotLocalApiServer apiServer;
    late HttpClient client;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('polyglot_local_api_');
      discoveryPath = p.join(tempRoot.path, 'api.json');
      settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tempRoot.path, 'settings.json')),
      );
      await settingsService.load();
      workspaceService = WorkspaceService(settingsService: settingsService);
      database = PolyglotDatabase.inMemory();
      agentRegistry = AgentRegistry(
        processRunner: const NoopProcessRunner(),
        settingsService: settingsService,
        database: database,
      );
      eventBus = AgentStateEventBus();
      apiService = PolyglotLocalApiService(
        workspaceService: workspaceService,
        settingsService: settingsService,
        agentRegistry: agentRegistry,
        getSessionManager: () => sessionManager,
        appVersionOverride: '1.0.0-test',
      );
      apiServer = PolyglotLocalApiServer(
        delegate: apiService,
        discoveryFilePath: discoveryPath,
      );
      sessionManager = SessionManager(
        processRunner: const NoopProcessRunner(),
        eventBus: eventBus,
        database: database,
        agentRegistry: agentRegistry,
        localApiServer: apiServer,
        shouldAttachLocalApiMcp: () => true,
      );
      await apiServer.ensureStarted();
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await apiServer.close();
      await sessionManager.closeAll();
      sessionManager.dispose();
      await eventBus.dispose();
      agentRegistry.dispose();
      database.close();
      workspaceService.dispose();
      settingsService.dispose();
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'writes discovery api.json, enforces Bearer auth, and serves projects & sessions REST CRUD',
      () async {
        // 1. Discovery file written with host/port/token/endpoints.
        final discoveryFile = File(discoveryPath);
        expect(discoveryFile.existsSync(), isTrue);
        final discovery = (jsonDecode(await discoveryFile.readAsString())
                as Map<Object?, Object?>)
            .cast<String, Object?>();
        expect(discovery['host'], '127.0.0.1');
        expect(discovery['port'], apiServer.port);
        expect(discovery['token'], apiServer.authToken);
        final baseUrl = discovery['baseUrl']! as String;
        final token = discovery['token']! as String;

        // 2. Unauthenticated REST & MCP calls rejected with 401.
        final unauthRest = await _sendJson(client, 'GET', '$baseUrl/v1/health');
        expect(unauthRest.statusCode, HttpStatus.unauthorized);
        final unauthMcp = await _sendJson(
          client,
          'POST',
          '$baseUrl/mcp',
          payload: const {'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
        );
        expect(unauthMcp.statusCode, HttpStatus.unauthorized);

        // 3. Health check succeeds with Bearer token.
        final health = await _sendJson(
          client,
          'GET',
          '$baseUrl/v1/health',
          bearerToken: token,
        );
        expect(health.statusCode, HttpStatus.ok);
        expect(health.body['ok'], isTrue);
        expect(health.body['version'], '1.0.0-test');

        // 4. POST /v1/projects creates disk directory & registers project.
        final folderPath = p.join(tempRoot.path, 'workspace_a');
        final createdFolder = await _sendJson(
          client,
          'POST',
          '$baseUrl/v1/projects',
          bearerToken: token,
          payload: <String, Object?>{
            'path': folderPath,
            'name': 'Workspace A',
            'createIfMissing': true,
            'selectActive': true,
          },
        );
        expect(createdFolder.statusCode, HttpStatus.created);
        expect(createdFolder.body['createdOnDisk'], isTrue);
        expect(Directory(folderPath).existsSync(), isTrue);
        final folderObj =
            (createdFolder.body['folder']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        final folderId = folderObj['id']! as String;
        expect(folderObj['displayName'], 'Workspace A');

        // 5. POST /v1/sessions creates a session under that folder.
        final createdSession = await _sendJson(
          client,
          'POST',
          '$baseUrl/v1/sessions',
          bearerToken: token,
          payload: <String, Object?>{
            'folderPath': folderPath,
            'agentId': AgentPresets.agy().id,
            'title': 'Initial Thread',
            'select': true,
          },
        );
        expect(createdSession.statusCode, HttpStatus.created);
        final sessionObj =
            (createdSession.body['session']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        final sessionId = sessionObj['id']! as String;
        expect(sessionObj['title'], 'Initial Thread');
        expect(sessionObj['workspacePath'], p.normalize(folderPath));
        expect(sessionManager.activeSessionId, sessionId);

        // 6. GET /v1/projects reflects sessionCount == 1.
        final listedFolders = await _sendJson(
          client,
          'GET',
          '$baseUrl/v1/projects',
          bearerToken: token,
        );
        expect(listedFolders.statusCode, HttpStatus.ok);
        final foldersList = (listedFolders.body['folders']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
        expect(foldersList.length, 1);
        expect(foldersList.first['sessionCount'], 1);

        // 7. PATCH /v1/sessions/<id> renames and pins session.
        final patchedSession = await _sendJson(
          client,
          'PATCH',
          '$baseUrl/v1/sessions/${Uri.encodeComponent(sessionId)}',
          bearerToken: token,
          payload: const <String, Object?>{
            'title': 'Renamed Thread',
            'pinned': true,
          },
        );
        expect(patchedSession.statusCode, HttpStatus.ok);
        final patchedObj =
            (patchedSession.body['session']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(patchedObj['title'], 'Renamed Thread');
        expect(patchedObj['pinned'], isTrue);

        // 8. GET /v1/sessions?folderPath=...&pinned=true returns match.
        final filtered = await _sendJson(
          client,
          'GET',
          '$baseUrl/v1/sessions?folderPath=${Uri.encodeQueryComponent(folderPath)}&pinned=true',
          bearerToken: token,
        );
        expect(filtered.statusCode, HttpStatus.ok);
        expect((filtered.body['sessions']! as List<Object?>).length, 1);

        // 9. PATCH /v1/projects/<id> renames project & DELETE removes it cleanly.
        final patchedFolder = await _sendJson(
          client,
          'PATCH',
          '$baseUrl/v1/projects/${Uri.encodeComponent(folderId)}',
          bearerToken: token,
          payload: const <String, Object?>{'name': 'Renamed WS', 'pinned': true},
        );
        expect(patchedFolder.statusCode, HttpStatus.ok);
        expect(
          (patchedFolder.body['folder']! as Map<Object?, Object?>)['displayName'],
          'Renamed WS',
        );

        final deletedSession = await _sendJson(
          client,
          'DELETE',
          '$baseUrl/v1/sessions/${Uri.encodeComponent(sessionId)}',
          bearerToken: token,
        );
        expect(deletedSession.statusCode, HttpStatus.ok);
        expect(sessionManager.sessionById(sessionId), isNull);

        final deletedFolder = await _sendJson(
          client,
          'DELETE',
          '$baseUrl/v1/projects/${Uri.encodeComponent(folderId)}',
          bearerToken: token,
        );
        expect(deletedFolder.statusCode, HttpStatus.ok);
        expect(workspaceService.projectFolders, isEmpty);
        expect(Directory(folderPath).existsSync(), isTrue);

        // 10. Closing server cleans up api.json.
        await apiServer.close();
        expect(discoveryFile.existsSync(), isFalse);
      },
    );

    test(
      'serves Streamable HTTP MCP endpoint (/mcp) with folder & session tools',
      () async {
        final cfg = apiServer.mcpServerConfig()!;
        expect(cfg['name'], PolyglotLocalApiServer.mcpServerName);
        final mcpUrl = cfg['url']! as String;
        final token = apiServer.authToken!;

        // 1. initialize
        final initResp = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'initialize',
            'params': <String, Object?>{'protocolVersion': '2025-06-18'},
          },
        );
        expect(initResp.statusCode, HttpStatus.ok);
        final initResult =
            (initResp.body['result']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(
          (initResult['serverInfo']! as Map<Object?, Object?>)['name'],
          'polyglot_app',
        );

        // 2. tools/list exposes the 10 canonical project/worktree/session tools
        // (while legacy polyglot_*_folder aliases remain callable in tools/call).
        final listResp = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/list',
            'params': <String, Object?>{},
          },
        );
        final tools =
            ((listResp.body['result']! as Map<Object?, Object?>)['tools']!
                    as List<Object?>)
                .cast<Map<Object?, Object?>>();
        final toolNames = tools.map((t) => t['name']! as String).toSet();
        expect(
          toolNames,
          containsAll(<String>[
            'polyglot_list_projects',
            'polyglot_add_project',
            'polyglot_update_project',
            'polyglot_remove_project',
            'polyglot_list_worktrees',
            'polyglot_create_worktree',
            'polyglot_list_sessions',
            'polyglot_create_session',
            'polyglot_update_session',
            'polyglot_delete_session',
            'polyglot_read_session',
            'polyglot_search_sessions',
            'polyglot_read_session_diffs',
            'polyglot_send_to_session',
            'polyglot_branch_fanout',
            'polyglot_branch_return',
            'polyglot_branch_peek',
            'polyglot_set_ui_mode',
            'polyglot_list_nodes',
          ]),
        );
        expect(toolNames, isNot(contains('polyglot_set_cot_visibility')));
        expect(toolNames.length, 19);

        // 2b. tools/call -> polyglot_set_ui_mode (query, room, studio+force, invalid)
        //     and rejection of removed legacy polyglot_set_cot_visibility.
        final uiModeQuery = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 20,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{},
            },
          },
        );
        final uiModeQueryResult =
            (uiModeQuery.body['result']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(uiModeQueryResult['isError'], isFalse);
        final uiModeQueryPayload =
            (jsonDecode(
                  ((uiModeQueryResult['content']! as List).first!
                          as Map)['text']!
                      as String,
                )
                as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(uiModeQueryPayload['ok'], isTrue);
        expect(uiModeQueryPayload['mode'], 'studio');
        expect(uiModeQueryPayload['currentMode'], 'studio');
        expect(uiModeQueryPayload['previousMode'], 'studio');
        expect(uiModeQueryPayload['applied'], isFalse);
        expect(uiModeQueryPayload['changed'], isFalse);
        expect(uiModeQueryPayload['visible'], isTrue);
        expect(uiModeQueryPayload['showChainOfThought'], isTrue);

        final uiModeRoom = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 21,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'room'},
            },
          },
        );
        final uiModeRoomResult =
            (uiModeRoom.body['result']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(uiModeRoomResult['isError'], isFalse);
        final uiModeRoomPayload =
            (jsonDecode(
                  ((uiModeRoomResult['content']! as List).first!
                          as Map)['text']!
                      as String,
                )
                as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(uiModeRoomPayload['ok'], isTrue);
        expect(uiModeRoomPayload['mode'], 'room');
        expect(uiModeRoomPayload['currentMode'], 'room');
        expect(uiModeRoomPayload['previousMode'], 'studio');
        expect(uiModeRoomPayload['applied'], isTrue);
        expect(uiModeRoomPayload['changed'], isTrue);
        expect(uiModeRoomPayload['visible'], isFalse);
        expect(uiModeRoomPayload['showChainOfThought'], isFalse);
        expect(settingsService.settings.showChainOfThought, isFalse);

        final uiModeStudio = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 22,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'studio', 'force': true},
            },
          },
        );
        final uiModeStudioResult =
            (uiModeStudio.body['result']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(uiModeStudioResult['isError'], isFalse);
        final uiModeStudioPayload =
            (jsonDecode(
                  ((uiModeStudioResult['content']! as List).first!
                          as Map)['text']!
                      as String,
                )
                as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(uiModeStudioPayload['ok'], isTrue);
        expect(uiModeStudioPayload['mode'], 'studio');
        expect(uiModeStudioPayload['currentMode'], 'studio');
        expect(uiModeStudioPayload['previousMode'], 'room');
        expect(uiModeStudioPayload['applied'], isTrue);
        expect(uiModeStudioPayload['changed'], isTrue);
        expect(uiModeStudioPayload['forced'], isTrue);
        expect(uiModeStudioPayload['visible'], isTrue);
        expect(uiModeStudioPayload['showChainOfThought'], isTrue);
        expect(settingsService.settings.showChainOfThought, isTrue);

        final uiModeBad = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 23,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'compact'},
            },
          },
        );
        final uiModeBadResult =
            (uiModeBad.body['result']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(uiModeBadResult['isError'], isTrue);

        final uiModeBadForce = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 24,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'room', 'force': 'yes'},
            },
          },
        );
        final uiModeBadForceResult =
            (uiModeBadForce.body['result']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(uiModeBadForceResult['isError'], isTrue);

        final legacyCotCall = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 25,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_cot_visibility',
              'arguments': <String, Object?>{'visible': false},
            },
          },
        );
        final legacyCotError =
            (legacyCotCall.body['error']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(legacyCotError['code'], -32602);
        expect(
          legacyCotError['message'],
          contains('polyglot_set_cot_visibility'),
        );

        // 3. tools/call -> polyglot_add_folder + polyglot_create_session.
        final mcpDir = p.join(tempRoot.path, 'mcp_project');
        final addCall = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 3,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_add_folder',
              'arguments': <String, Object?>{
                'path': mcpDir,
                'name': 'MCP Project',
                'createIfMissing': true,
              },
            },
          },
        );
        final addResult =
            (addCall.body['result']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(addResult['isError'], isFalse);
        expect(Directory(mcpDir).existsSync(), isTrue);

        final createCall = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 4,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'folderPath': mcpDir,
                'title': 'MCP Session',
              },
            },
          },
        );
        final createResult =
            (createCall.body['result']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(createResult['isError'], isFalse);
        final contentText =
            ((createResult['content']! as List<Object?>).first!
                    as Map<Object?, Object?>)['text']!
                as String;
        final createdPayload =
            (jsonDecode(contentText) as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(createdPayload['ok'], isTrue);
        expect(sessionManager.sessions.length, 1);
        expect(sessionManager.sessions.first.state.displayTitle, 'MCP Session');
      },
    );

    test(
      'decouples Projects from Git worktrees, auto-groups worktree sessions, and serves /v1/projects/{id}/worktrees',
      () async {
        // Set up a synthetic Git main checkout + linked worktree on disk.
        final mainRepo = p.join(tempRoot.path, 'polyglot_repo');
        final mainGitDir = p.join(mainRepo, '.git');
        final wtMetaDir = p.join(mainGitDir, 'worktrees', 'feat-wt');
        final wtDir = p.join(tempRoot.path, 'polyglot_repo-feat-wt');
        await Directory(wtMetaDir).create(recursive: true);
        await Directory(wtDir).create(recursive: true);
        await File(p.join(mainGitDir, 'HEAD')).writeAsString(
          'ref: refs/heads/main\n',
        );
        await File(p.join(wtMetaDir, 'HEAD')).writeAsString(
          'ref: refs/heads/feat/worktree-base\n',
        );
        await File(p.join(wtMetaDir, 'commondir')).writeAsString('../..\n');
        await File(p.join(wtDir, '.git')).writeAsString(
          'gitdir: $wtMetaDir\n',
        );

        // Verify zero-subprocess GitWorktreeInspector resolution.
        expect(
          GitWorktreeInspector.resolveGitCommonDirSync(mainRepo),
          p.normalize(mainGitDir),
        );
        expect(
          GitWorktreeInspector.resolveGitCommonDirSync(wtDir),
          p.normalize(mainGitDir),
        );
        expect(
          GitWorktreeInspector.resolveHeadBranchSync(wtDir),
          'feat/worktree-base',
        );

        // Verify porcelain parser.
        final parsed = GitWorktreeInspector.parsePorcelainWorktreeList(
          'worktree $mainRepo\n'
          'HEAD 1111111111111111111111111111111111111111\n'
          'branch refs/heads/main\n'
          '\n'
          'worktree $wtDir\n'
          'HEAD 2222222222222222222222222222222222222222\n'
          'branch refs/heads/feat/worktree-base\n',
        );
        expect(parsed.length, 2);
        expect(parsed[0].kind, WorkspaceKind.main);
        expect(parsed[1].kind, WorkspaceKind.worktree);
        expect(parsed[1].branch, 'feat/worktree-base');

        final baseUrl = apiServer.baseUrl!;
        final token = apiServer.authToken!;

        // 1. Register main repo via POST /v1/projects.
        final addMain = await _sendJson(
          client,
          'POST',
          '$baseUrl/v1/projects',
          bearerToken: token,
          payload: <String, Object?>{'path': mainRepo, 'name': 'Polyglot Repo'},
        );
        expect(addMain.statusCode, HttpStatus.created);
        final projectObj =
            (addMain.body['project']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        final projectId = projectObj['id']! as String;
        expect(projectObj['isGitRepo'], isTrue);
        expect(projectObj['gitCommonDir'], p.normalize(mainGitDir));

        // 2. Adding the linked worktree links under the EXISTING project rather
        // than duplicating a second top-level project.
        final addWt = await _sendJson(
          client,
          'POST',
          '$baseUrl/v1/projects',
          bearerToken: token,
          payload: <String, Object?>{'path': wtDir},
        );
        expect(addWt.statusCode, HttpStatus.ok);
        expect(addWt.body['linkedToExistingProject'], isTrue);
        expect(workspaceService.projects.length, 1);

        // 3. Create one session in main checkout and one in the linked worktree.
        final sMain = await _sendJson(
          client,
          'POST',
          '$baseUrl/v1/sessions',
          bearerToken: token,
          payload: <String, Object?>{
            'projectId': projectId,
            'title': 'Main Session',
          },
        );
        expect(sMain.statusCode, HttpStatus.created);
        final sWt = await _sendJson(
          client,
          'POST',
          '$baseUrl/v1/sessions',
          bearerToken: token,
          payload: <String, Object?>{
            'workspacePath': wtDir,
            'title': 'Worktree Session',
          },
        );
        expect(sWt.statusCode, HttpStatus.created);
        final sWtObj =
            (sWt.body['session']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(sWtObj['projectId'], projectId);
        expect(sWtObj['worktreeBranch'], 'feat/worktree-base');

        // 4. GET /v1/sessions?projectId=... returns BOTH sessions across worktrees!
        final byProject = await _sendJson(
          client,
          'GET',
          '$baseUrl/v1/sessions?projectId=${Uri.encodeQueryComponent(projectId)}',
          bearerToken: token,
        );
        expect(byProject.statusCode, HttpStatus.ok);
        expect((byProject.body['sessions']! as List<Object?>).length, 2);

        // 5. GET /v1/projects/{id}/worktrees lists main + linked worktree.
        final wtList = await _sendJson(
          client,
          'GET',
          '$baseUrl/v1/projects/${Uri.encodeComponent(projectId)}/worktrees?refresh=false',
          bearerToken: token,
        );
        expect(wtList.statusCode, HttpStatus.ok);
        expect((wtList.body['worktrees']! as List<Object?>).length, 2);

        // 6. POST /v1/projects/{id}/worktrees with kind=linked_folder attaches a non-Git dir.
        final linkedDir = p.join(tempRoot.path, 'extra_docs');
        final attachResp = await _sendJson(
          client,
          'POST',
          '$baseUrl/v1/projects/${Uri.encodeComponent(projectId)}/worktrees',
          bearerToken: token,
          payload: <String, Object?>{
            'kind': 'linked_folder',
            'path': linkedDir,
            'createIfMissing': true,
          },
        );
        expect(attachResp.statusCode, HttpStatus.created);
        expect(Directory(linkedDir).existsSync(), isTrue);
        expect(
          workspaceService.resolveProjectForWorkspace(linkedDir)?.id,
          projectId,
        );
      },
    );

    test(
      'serves read-only cross-session REST & MCP APIs (transcript, search, diffs) and serializes session/quote attachments',
      () async {
        final baseUrl = apiServer.baseUrl!;
        final mcpUrl = '$baseUrl/mcp';
        final token = apiServer.authToken!;

        final repoDir = p.join(tempRoot.path, 'cross_repo');
        await Directory(repoDir).create(recursive: true);
        final addedProj = await workspaceService.addProjectFolder(
          repoDir,
          name: 'Cross Repo',
        );
        final projectId = addedProj.folder.id;

        // Seed a persisted session directly into SQLite with transcript, plan, and file diff.
        const seededId = 'sess-seed-read-1';
        final now = DateTime.now().toUtc();
        final seededSnap = SessionSnapshot(
          id: seededId,
          agentProfileId: AgentPresets.agy().id,
          workspacePath: repoDir,
          title: 'Auth Token Investigation',
          status: SessionStatus.idle,
          activityState: AgentActivityState.done,
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'e-1',
              timestamp: now.subtract(const Duration(minutes: 2)),
              text: 'Why does refresh token rotation return 401?',
            ),
            ThoughtEntry(
              id: 'e-2',
              timestamp: now.subtract(const Duration(minutes: 1)),
              text: 'Inspecting JWT verifier clock skew',
              startedAt: now.subtract(const Duration(minutes: 1)),
              completedAt: now.subtract(const Duration(seconds: 55)),
              agentId: AgentPresets.agy().id,
            ),
            ToolCallEntry(
              id: 'e-3',
              timestamp: now.subtract(const Duration(seconds: 50)),
              toolCallId: 'tc-edit-auth',
              title: 'Edit auth_verifier.dart',
              kind: 'edit',
              status: ToolCallStatus.completed,
              content: <ToolCallContent>[
                ToolCallDiffContent(
                  path: p.join(repoDir, 'lib', 'auth_verifier.dart'),
                  oldText: 'const skew = Duration.zero;',
                  newText: 'const skew = Duration(seconds: 30);',
                ),
              ],
            ),
            AssistantMessageEntry(
              id: 'e-4',
              timestamp: now.subtract(const Duration(seconds: 40)),
              text: 'Root cause: missing clock skew leeway in auth_verifier.dart.',
              isStreaming: false,
              agentId: AgentPresets.agy().id,
              modelLabel: 'Gemini 4 Neon',
            ),
          ],
          plan: const <PlanEntry>[
            PlanEntry(content: 'Add 30s clock skew leeway', status: 'completed'),
          ],
          createdAt: now.subtract(const Duration(minutes: 2)),
          updatedAt: now,
        );
        database.saveSession(seededSnap);
        sessionManager.restoreFromDatabase();

        // 1. REST GET /v1/sessions/{id}/transcript (default omits thoughts, includes plan).
        final trResp = await _sendJson(
          client,
          'GET',
          '$baseUrl/v1/sessions/$seededId/transcript?includeDiffs=true',
          bearerToken: token,
        );
        expect(trResp.statusCode, HttpStatus.ok);
        expect(trResp.body['ok'], isTrue);
        expect(trResp.body['totalTurns'], 1);
        final trEntries = (trResp.body['entries']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
        expect(trEntries.map((e) => e['type']).toList(), <String>[
          'user_prompt',
          'tool_call',
          'assistant_message',
        ]);
        expect((trResp.body['plan']! as List<Object?>).length, 1);
        expect((trResp.body['diffs']! as List<Object?>).length, 1);

        // 2. REST GET /v1/sessions/search?q=...&projectId=...
        final searchResp = await _sendJson(
          client,
          'GET',
          '$baseUrl/v1/sessions/search?q=${Uri.encodeQueryComponent('clock skew')}&projectId=${Uri.encodeQueryComponent(projectId)}',
          bearerToken: token,
        );
        expect(searchResp.statusCode, HttpStatus.ok);
        final hits = (searchResp.body['hits']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
        expect(hits.length, 1);
        expect(hits.first['sessionId'], seededId);
        expect(hits.first['projectId'], projectId);

        // 3. REST GET /v1/sessions/{id}/diffs?includeContent=true
        final diffsResp = await _sendJson(
          client,
          'GET',
          '$baseUrl/v1/sessions/$seededId/diffs?includeContent=true',
          bearerToken: token,
        );
        expect(diffsResp.statusCode, HttpStatus.ok);
        final diffsList = (diffsResp.body['diffs']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
        expect(diffsList.length, 1);
        expect(diffsList.first['newText'], contains('Duration(seconds: 30)'));

        // 4. MCP polyglot_read_session + polyglot_search_sessions + polyglot_read_session_diffs
        final mcpRead = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 20,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_read_session',
              'arguments': <String, Object?>{
                'id': seededId,
                'includeThoughts': true,
              },
            },
          },
        );
        final mcpReadText =
            (((mcpRead.body['result']! as Map<Object?, Object?>)['content']!
                        as List<Object?>)
                    .first!
                as Map<Object?, Object?>)['text']!
                as String;
        final mcpReadPayload =
            (jsonDecode(mcpReadText) as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(mcpReadPayload['ok'], isTrue);
        expect((mcpReadPayload['entries']! as List<Object?>).length, 4);

        final mcpDiffs = await _sendJson(
          client,
          'POST',
          mcpUrl,
          bearerToken: token,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 21,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_read_session_diffs',
              'arguments': <String, Object?>{'id': seededId},
            },
          },
        );
        final mcpDiffsText =
            (((mcpDiffs.body['result']! as Map<Object?, Object?>)['content']!
                        as List<Object?>)
                    .first!
                as Map<Object?, Object?>)['text']!
                as String;
        final mcpDiffsPayload =
            (jsonDecode(mcpDiffsText) as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(mcpDiffsPayload['diffCount'], 1);

        // 5. Attachment JSON round-trip + AgentAdapter XML prompt block serialization.
        final sessionAtt = ComposerAttachment.session(
          id: 'att-s1',
          sessionId: seededId,
          title: 'Auth Token Investigation',
          projectName: 'Cross Repo',
          workspacePath: repoDir,
        );
        final quoteAtt = ComposerAttachment.quote(
          id: 'att-q1',
          sourceSessionId: seededId,
          sourceEntryId: 'e-4',
          quotedText: 'missing clock skew leeway in auth_verifier.dart',
          turnIndex: 1,
          agentId: AgentPresets.agy().id,
        );
        expect(
          ComposerAttachment.fromJson(sessionAtt.toJson()).sourceSessionId,
          seededId,
        );
        expect(
          ComposerAttachment.fromJson(quoteAtt.toJson()).quotedText,
          'missing clock skew leeway in auth_verifier.dart',
        );

        final adapter = AgentAdapterFactory.forProfile(AgentPresets.agy());
        final blocks = await adapter.buildPromptBlocks(
          text: 'Please double check this fix.',
          attachments: <ComposerAttachment>[sessionAtt, quoteAtt],
          capabilities: const PromptCapabilities(),
        );
        final promptText = (blocks.first as TextContent).text;
        expect(
          promptText,
          contains('<polyglot_referenced_session id="$seededId"'),
        );
        expect(promptText, contains('polyglot_read_session'));
        expect(
          promptText,
          contains(
            '<polyglot_quote session_id="$seededId" entry_id="e-4" turn="1"',
          ),
        );
        expect(
          promptText,
          contains('missing clock skew leeway in auth_verifier.dart'),
        );
        expect(promptText, endsWith('Please double check this fix.'));
      },
    );

    test(
      'event-driven Git worktree watcher refreshes cached worktrees automatically after external git worktree add/remove',
      () async {
        final gitRepo = p.join(tempRoot.path, 'watched_repo');
        await Directory(gitRepo).create(recursive: true);
        final init = await Process.run('git', <String>[
          'init',
          '-b',
          'main',
        ], workingDirectory: gitRepo);
        if (init.exitCode != 0) return; // Skip cleanly if git is unavailable.
        await Process.run('git', <String>[
          'config',
          'user.email',
          'test@polyglot.local',
        ], workingDirectory: gitRepo);
        await Process.run('git', <String>[
          'config',
          'user.name',
          'Polyglot Test',
        ], workingDirectory: gitRepo);
        await File(p.join(gitRepo, 'README.md')).writeAsString('hello\n');
        await Process.run('git', <String>[
          'add',
          '.',
        ], workingDirectory: gitRepo);
        await Process.run('git', <String>[
          'commit',
          '-m',
          'init',
        ], workingDirectory: gitRepo);

        final watchedService = WorkspaceService(
          settingsService: settingsService,
          worktreeWatchDebounce: const Duration(milliseconds: 80),
        );
        addTearDown(watchedService.dispose);

        final added = await watchedService.addProjectFolder(gitRepo);
        final projectId = added.folder.id;
        expect(watchedService.workspacesForProject(projectId).length, 1);

        // External `git worktree add` triggers automatic debounced refresh (zero polling).
        final wtPath = p.join(tempRoot.path, 'watched_repo_wt1');
        final addWt = await Process.run('git', <String>[
          'worktree',
          'add',
          '-b',
          'feat/auto-watch',
          wtPath,
        ], workingDirectory: gitRepo);
        expect(addWt.exitCode, 0, reason: addWt.stderr.toString());

        Future<void> waitForCount(int expected) async {
          final deadline = DateTime.now().add(const Duration(seconds: 5));
          while (DateTime.now().isBefore(deadline)) {
            if (watchedService.workspacesForProject(projectId).length ==
                expected) {
              return;
            }
            await Future<void>.delayed(const Duration(milliseconds: 80));
          }
        }

        await waitForCount(2);
        expect(watchedService.workspacesForProject(projectId).length, 2);

        // External `git worktree remove` also auto-updates back to 1!
        final rmWt = await Process.run('git', <String>[
          'worktree',
          'remove',
          '--force',
          wtPath,
        ], workingDirectory: gitRepo);
        expect(rmWt.exitCode, 0, reason: rmWt.stderr.toString());

        await waitForCount(1);
        expect(watchedService.workspacesForProject(projectId).length, 1);
      },
    );

    test(
      'auto-heals project rootPath via fallback gitCommonDir when recorded worktree is deleted, anchors new linked worktrees to main checkout, and supports manual rootPath rebinding',
      () async {
        final resolvedTemp = await tempRoot.resolveSymbolicLinks();
        final gitRepo = p.join(resolvedTemp, 'heal_repo');
        await Directory(gitRepo).create(recursive: true);
        final initRes = await Process.run('git', const <String>[
          'init',
        ], workingDirectory: gitRepo);
        if (initRes.exitCode != 0) return;

        await Process.run('git', const <String>[
          'config',
          'user.email',
          'test@polyglot.local',
        ], workingDirectory: gitRepo);
        await Process.run('git', const <String>[
          'config',
          'user.name',
          'Polyglot Test',
        ], workingDirectory: gitRepo);
        await File(p.join(gitRepo, 'README.md')).writeAsString('# heal\n');
        await Process.run('git', const <String>[
          'add',
          '.',
        ], workingDirectory: gitRepo);
        await Process.run('git', const <String>[
          'commit',
          '-m',
          'init',
        ], workingDirectory: gitRepo);

        final wtPath = p.join(resolvedTemp, 'heal_repo_wt1');
        final addWt = await Process.run('git', <String>[
          'worktree',
          'add',
          '-b',
          'feat/temp-wt',
          wtPath,
        ], workingDirectory: gitRepo);
        expect(addWt.exitCode, 0, reason: addWt.stderr.toString());

        // 1. Adding a linked worktree as a new project anchors rootPath to main
        // checkout while keeping the chosen worktree as active workspace.
        final addedFromWt = await workspaceService.addProjectFolder(
          wtPath,
          selectActive: true,
        );
        expect(
          WorkspaceService.samePath(addedFromWt.folder.rootPath, gitRepo),
          isTrue,
        );
        expect(
          WorkspaceService.samePath(
            workspaceService.activeWorkspacePath!,
            wtPath,
          ),
          isTrue,
        );

        // 2. Simulate a legacy/existing project whose rootPath pointed to the
        // linked worktree that gets deleted on disk while gitCommonDir survives.
        final commonDir = GitWorktreeInspector.resolveGitCommonDirSync(gitRepo)!;
        await settingsService.update((current) {
          final mutated = current.projectFolders
              .map(
                (f) => f.id == addedFromWt.folder.id
                    ? f.copyWith(rootPath: wtPath, gitCommonDir: commonDir)
                    : f,
              )
              .toList(growable: false);
          return current.copyWith(
            projectFolders: List<ProjectRecord>.unmodifiable(mutated),
          );
        });
        await workspaceService.selectWorkspace(wtPath);

        final rmWt = await Process.run('git', <String>[
          'worktree',
          'remove',
          '--force',
          wtPath,
        ], workingDirectory: gitRepo);
        expect(rmWt.exitCode, 0, reason: rmWt.stderr.toString());
        expect(Directory(wtPath).existsSync(), isFalse);

        final refreshed = await workspaceService.refreshProjectWorktrees(
          addedFromWt.folder.id,
        );
        expect(refreshed.any((e) => e.existsOnDisk), isTrue);
        final healedProject = workspaceService.findProjectById(
          addedFromWt.folder.id,
        )!;
        expect(
          WorkspaceService.samePath(healedProject.rootPath, gitRepo),
          isTrue,
        );
        expect(
          WorkspaceService.samePath(
            workspaceService.activeWorkspacePath!,
            gitRepo,
          ),
          isTrue,
        );

        // 3. Bare-repo porcelain fallback picks surviving `main` worktree over
        // arbitrary feature worktrees without falsely tagging them WorkspaceKind.main.
        final bareWtFeat = p.join(tempRoot.path, 'bare_wt_feat');
        final bareWtMain = p.join(tempRoot.path, 'bare_wt_main');
        await Directory(bareWtFeat).create(recursive: true);
        await Directory(bareWtMain).create(recursive: true);
        final parsedBare = GitWorktreeInspector.parsePorcelainWorktreeList('''
worktree ${p.join(tempRoot.path, 'repo.git')}
bare

worktree $bareWtFeat
HEAD 1111111
branch refs/heads/feat/abc

worktree $bareWtMain
HEAD 2222222
branch refs/heads/main
''');
        expect(parsedBare.length, 2);
        expect(parsedBare.every((e) => e.kind == WorkspaceKind.worktree), isTrue);
        expect(
          WorkspaceService.samePath(
            GitWorktreeInspector.resolveBestSurvivingRoot(parsedBare)!,
            bareWtMain,
          ),
          isTrue,
        );

        // 4. Manual rootPath rebinding via updateProjectFolder preserves id/name
        // and updates gitCommonDir (clearing it when moving to a non-Git folder).
        final plainDir = p.join(tempRoot.path, 'plain_rebind_dir');
        await Directory(plainDir).create(recursive: true);
        final rebound = await workspaceService.updateProjectFolder(
          healedProject.id,
          rootPath: plainDir,
          name: 'Rebound Project',
          pinned: true,
        );
        expect(rebound, isNotNull);
        expect(rebound!.id, healedProject.id);
        expect(rebound.displayName, 'Rebound Project');
        expect(rebound.pinned, isTrue);
        expect(WorkspaceService.samePath(rebound.rootPath, plainDir), isTrue);
        expect(rebound.gitCommonDir, isNull);
      },
    );

    test(
      'ADR 0015: exposes GET /v1/health memory telemetry, POST /v1/sessions/reap-idle, and rejects non-object JSON or bogus project route',
      () async {
        final baseUrl = apiServer.baseUrl!;
        final token = apiServer.authToken!;

        final health = await _sendJson(
          client,
          'GET',
          '$baseUrl/v1/health',
          bearerToken: token,
        );
        expect(health.statusCode, HttpStatus.ok);
        final mem = health.body['memory']! as Map<String, Object?>;
        expect((mem['rssBytes']! as int), greaterThan(0));
        expect(mem['sessionCount'], isA<int>());
        expect(mem['reaper'], isA<Map<Object?, Object?>>());

        // Valid POST /v1/sessions/reap-idle succeeds without duplicating health `memory`.
        final reapOk = await _sendJson(
          client,
          'POST',
          '$baseUrl/v1/sessions/reap-idle',
          bearerToken: token,
          payload: const <String, Object?>{
            'includeActive': true,
            'unloadCold': true,
            'forceEligibleNow': true,
          },
        );
        expect(reapOk.statusCode, HttpStatus.ok);
        expect(reapOk.body['ok'], isTrue);
        expect(reapOk.body['totalDisconnectedCount'], 0);
        expect(reapOk.body.containsKey('memory'), isFalse);

        // Non-object (`[]`) and syntactically malformed (`{bad`) JSON must return 400.
        for (final invalidBody in const <String>['[]', '{bad']) {
          final badReq = await client.openUrl(
            'POST',
            Uri.parse('$baseUrl/v1/sessions/reap-idle'),
          );
          badReq.headers.contentType = ContentType.json;
          badReq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
          badReq.write(invalidBody);
          final badResp = await badReq.close();
          await badResp.drain<void>();
          expect(badResp.statusCode, HttpStatus.badRequest, reason: invalidBody);
        }

        // `/v1/projects/reap-idle` must NOT exist as a reap route.
        final wrongRoute = await _sendJson(
          client,
          'POST',
          '$baseUrl/v1/projects/reap-idle',
          bearerToken: token,
          payload: const <String, Object?>{},
        );
        expect(wrongRoute.statusCode, isNot(HttpStatus.ok));
      },
    );

    test(
      'echoes canonical nodeId and nodeName in MCP session tool responses (local and forwarded remote)',
      () async {
        final mcpUrl = '${apiServer.baseUrl!}/mcp';
        final token = apiServer.authToken!;

        apiServer.attachRemoteMcpBridge(
          getLocalNodeId: () => 'dev_desktop_local_1',
          onListRemoteNodes: () => const <String, Object?>{
            'ok': true,
            'connected': true,
            'localNodeId': 'dev_desktop_local_1',
            'localDeviceName': 'Workstation Alpha',
            'nodes': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': 'dev_remote_peer_2',
                'name': 'Lab Linux Box',
                'online': true,
              },
            ],
          },
          onForwardRemoteMcpTool: ({
            required nodeId,
            required toolName,
            required args,
            callerSessionId,
            delegationChain = const <String>[],
          }) async {
            // Simulate a remote peer returning bare JSON without nodeId/nodeName.
            return LocalApiResponse.ok(<String, Object?>{
              'ok': true,
              'session': <String, Object?>{
                'id': 'session-remote-brand-new',
                'title': 'Remote Worker',
              },
            });
          },
        );

        Future<Map<String, Object?>> callMcp(
          int id,
          String name,
          Map<String, Object?> args,
        ) async {
          final res = await _sendJson(
            client,
            'POST',
            mcpUrl,
            bearerToken: token,
            payload: <String, Object?>{
              'jsonrpc': '2.0',
              'id': id,
              'method': 'tools/call',
              'params': <String, Object?>{'name': name, 'arguments': args},
            },
          );
          final result =
              (res.body['result']! as Map<Object?, Object?>)
                  .cast<String, Object?>();
          expect(result['isError'], isFalse, reason: '$name failed: $result');
          final text =
              ((result['content']! as List<Object?>).first!
                      as Map<Object?, Object?>)['text']!
                  as String;
          return (jsonDecode(text) as Map<Object?, Object?>)
              .cast<String, Object?>();
        }

        // 1. Local Desktop calls: create, read, read_diffs all echo local nodeId & nodeName.
        final created = await callMcp(101, 'polyglot_create_session', const {
          'title': 'Echo Test Session',
        });
        expect(created['nodeId'], 'dev_desktop_local_1');
        expect(created['nodeName'], 'Workstation Alpha');
        final createdSession =
            (created['session']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        final sid = createdSession['id']! as String;
        expect(createdSession['nodeId'], 'dev_desktop_local_1');

        final read = await callMcp(102, 'polyglot_read_session', {'id': sid});
        expect(read['nodeId'], 'dev_desktop_local_1');
        expect(read['nodeName'], 'Workstation Alpha');

        final diffs = await callMcp(103, 'polyglot_read_session_diffs', {
          'id': sid,
        });
        expect(diffs['nodeId'], 'dev_desktop_local_1');
        expect(diffs['nodeName'], 'Workstation Alpha');

        // 2. Forwarded remote calls (create, send, read, read_diffs) stamp target nodeId & nodeName.
        for (final tool in const <String>[
          'polyglot_create_session',
          'polyglot_send_to_session',
          'polyglot_read_session',
          'polyglot_read_session_diffs',
        ]) {
          final remote = await callMcp(110, tool, <String, Object?>{
            'nodeId': 'dev_remote_peer_2',
            'id': 'session-remote-brand-new',
            'prompt': 'ping',
          });
          expect(remote['nodeId'], 'dev_remote_peer_2', reason: tool);
          expect(remote['nodeName'], 'Lab Linux Box', reason: tool);
          expect(
            (remote['session']! as Map<Object?, Object?>)['nodeId'],
            'dev_remote_peer_2',
            reason: tool,
          );
        }
      },
    );

    test(
      'polyglot_create_session supports empty-shell creation and atomic initialPrompt + reasoningEffort dispatch',
      () async {
        final receivedPrompts = <({String sessionId, String prompt})>[];
        final fakeEngine = FakeAcpdEngineBridge(
          autoEchoPrompt: false,
          onPrompt: (eng, sess, payload, corrId) async {
            final prompt = (payload['prompt'] as String?) ?? '';
            receivedPrompts.add((sessionId: sess.id, prompt: prompt));
            eng.emitAck(corrId, {'detail': 'accepted', 'sessionId': sess.id});
            eng.completeTurn(sess, assistantText: 'Handled: $prompt');
          },
        );
        addTearDown(fakeEngine.dispose);

        final wiredRegistry = AgentRegistry(
          processRunner: const NoopProcessRunner(),
          settingsService: settingsService,
          database: database,
        )..attachAcpdEngineBridge(fakeEngine.bridge);
        addTearDown(wiredRegistry.dispose);
        wiredRegistry.recordLiveCapabilities(
          agentId: AgentPresets.agy().id,
          configOptions: const <ConfigOption>[
            ConfigOption(
              id: 'thought_level',
              name: 'Thinking Effort',
              type: 'select',
              category: 'thought_level',
              currentValue: 'medium',
              options: <ConfigOptionChoice>[
                ConfigOptionChoice(value: 'low', name: 'Low'),
                ConfigOptionChoice(value: 'medium', name: 'Medium'),
                ConfigOptionChoice(value: 'high', name: 'High'),
              ],
            ),
          ],
        );

        late final SessionManager wiredManager;
        final wiredApiService = PolyglotLocalApiService(
          workspaceService: workspaceService,
          settingsService: settingsService,
          agentRegistry: wiredRegistry,
          getSessionManager: () => wiredManager,
          appVersionOverride: '1.0.0-test',
        );
        addTearDown(wiredApiService.dispose);

        final wiredServer = PolyglotLocalApiServer(delegate: wiredApiService);
        addTearDown(wiredServer.close);

        wiredManager = SessionManager(
          processRunner: const NoopProcessRunner(),
          eventBus: eventBus,
          database: database,
          agentRegistry: wiredRegistry,
          acpdEngineBridge: fakeEngine.bridge,
          localApiServer: wiredServer,
        );
        addTearDown(() async {
          await wiredManager.closeAll();
          wiredManager.dispose();
        });
        await wiredServer.ensureStarted();

        final wiredMcpUrl = '${wiredServer.baseUrl!}/mcp';
        final wiredToken = wiredServer.authToken!;

        // 1. Verify MCP tool schema advertises initialPrompt & reasoningEffort.
        final toolsResp = await _sendJson(
          client,
          'POST',
          wiredMcpUrl,
          bearerToken: wiredToken,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 200,
            'method': 'tools/list',
          },
        );
        final tools =
            (((toolsResp.body['result']! as Map<Object?, Object?>)['tools']!)
                    as List<Object?>)
                .cast<Map<Object?, Object?>>();
        final createTool = tools.firstWhere(
          (t) => t['name'] == 'polyglot_create_session',
        );
        final props =
            ((createTool['inputSchema']! as Map<Object?, Object?>)['properties']!
                    as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(props.containsKey('initialPrompt'), isTrue);
        expect(props.containsKey('reasoningEffort'), isTrue);

        Future<Map<String, Object?>> callCreate(
          int id,
          Map<String, Object?> args,
        ) async {
          final res = await _sendJson(
            client,
            'POST',
            wiredMcpUrl,
            bearerToken: wiredToken,
            payload: <String, Object?>{
              'jsonrpc': '2.0',
              'id': id,
              'method': 'tools/call',
              'params': <String, Object?>{
                'name': 'polyglot_create_session',
                'arguments': args,
              },
            },
          );
          final result =
              (res.body['result']! as Map<Object?, Object?>)
                  .cast<String, Object?>();
          expect(result['isError'], isFalse, reason: '$result');
          final text =
              ((result['content']! as List<Object?>).first!
                      as Map<Object?, Object?>)['text']!
                  as String;
          return (jsonDecode(text) as Map<Object?, Object?>)
              .cast<String, Object?>();
        }

        // 2. Empty-shell path preserves backwards-compatible non-dispatched response.
        final emptyPayload = await callCreate(201, const <String, Object?>{
          'title': 'Empty Shell',
        });
        expect(emptyPayload['ok'], isTrue);
        expect(emptyPayload['dispatched'], isFalse);
        final emptySession =
            (emptyPayload['session']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(emptyPayload['sessionId'], emptySession['id']);
        expect(receivedPrompts, isEmpty);

        // 3. Atomic-dispatch path creates session, applies reasoningEffort, and dispatches initialPrompt.
        final atomicPayload = await callCreate(202, const <String, Object?>{
          'title': 'Atomic Worker',
          'initialPrompt': 'Analyze memory footprint on desktop',
          'reasoningEffort': 'high',
        });
        expect(atomicPayload['ok'], isTrue);
        expect(atomicPayload['dispatched'], isTrue);
        final atomicSessionId = atomicPayload['sessionId']! as String;
        final atomicSession =
            (atomicPayload['session']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(atomicSession['id'], atomicSessionId);
        expect(atomicSession['title'], 'Atomic Worker');

        final controller = wiredManager.sessionById(atomicSessionId);
        expect(controller, isNotNull);
        expect(
          controller!.state.thoughtLevelConfigOption?.currentValue,
          'high',
        );

        await waitUntilCondition(
          () => receivedPrompts.any(
            (p) =>
                p.sessionId == atomicSessionId &&
                p.prompt == 'Analyze memory footprint on desktop',
          ),
          reason: 'atomic initialPrompt dispatched to engine',
        );
      },
    );

    test(
      'branchPeek projects mainlineDelta, siblingSummaries, and peerEntries across all supported entry types',
      () async {
        const sessionId = 'sess-branch-peek-contract';
        final t0 = DateTime.utc(2026, 6, 1, 10, 0, 0);
        final seeded = SessionSnapshot(
          id: sessionId,
          agentProfileId: AgentPresets.agy().id,
          workspacePath: tempRoot.path,
          title: 'Branch Peek Contract',
          mainlineEpoch: 2,
          status: SessionStatus.idle,
          activityState: AgentActivityState.done,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-caller',
              anchorEntryId: 'u-anchor',
              agentProfileId: AgentPresets.agy().id,
              status: SideBranchStatus.active,
              turnStatus: BranchTurnStatus.idle,
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-peer',
              anchorEntryId: 'u-anchor',
              agentProfileId: AgentPresets.agy().id,
              status: SideBranchStatus.landed,
              summaryEntryId: 'a-landed',
              landedBy: BranchLandedBy.agent,
              turnStatus: BranchTurnStatus.idle,
              createdAt: t0,
            ),
          ],
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u-anchor',
              timestamp: t0,
              text: 'Anchor prompt',
            ),
            UserPromptEntry(
              id: 'u-delta',
              timestamp: t0.add(const Duration(seconds: 1)),
              text: 'Follow-up mainline prompt',
            ),
            AssistantMessageEntry(
              id: 'a-landed',
              timestamp: t0.add(const Duration(seconds: 2)),
              text: 'Peer branch landed summary',
              isStreaming: false,
              agentId: AgentPresets.agy().id,
              summaryOfBranchId: 'br-peer',
              landedBy: BranchLandedBy.agent,
            ),
            ToolCallEntry(
              id: 'tc-delta',
              timestamp: t0.add(const Duration(seconds: 3)),
              toolCallId: 'tc-1',
              title: 'Edit service.dart',
              kind: 'edit',
              status: ToolCallStatus.completed,
              content: const <ToolCallContent>[
                ToolCallDiffContent(
                  path: 'lib/service.dart',
                  oldText: 'old',
                  newText: 'new',
                ),
              ],
            ),
            ChildCompletionEntry(
              id: 'cc-delta',
              timestamp: t0.add(const Duration(seconds: 4)),
              childSessionId: 'sess-child-1',
              childTitle: 'Sub Worker',
              sourceNodeId: 'node-local',
              status: ChildCompletionStatus.completed,
              summary: 'Sub-task finished cleanly',
            ),
            AssistantMessageEntry(
              id: 'a-peer-1',
              timestamp: t0.add(const Duration(seconds: 5)),
              text: 'Peer branch detail reply',
              isStreaming: false,
              agentId: AgentPresets.agy().id,
              branchId: 'br-peer',
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );
        database.saveSession(seeded);
        sessionManager.restoreFromDatabase();

        final resp = await apiService.branchPeek(
          sessionId: sessionId,
          branchId: 'br-caller',
          readBranchId: 'br-peer',
        );
        expect(resp.statusCode, HttpStatus.ok);
        expect(resp.body['ok'], isTrue);
        expect(resp.body['mainlineEpoch'], 2);

        final delta = (resp.body['mainlineDelta']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(delta.map((e) => e['id']).toList(), <String>[
          'u-delta',
          'a-landed',
          'tc-delta',
          'cc-delta',
        ]);
        expect(delta[0]['text'], 'Follow-up mainline prompt');
        expect(delta[1]['summaryOfBranchId'], 'br-peer');
        expect(delta[1]['landedBy'], 'agent');
        expect(delta[1]['isStreaming'], isFalse);
        expect(delta[2]['toolCallId'], 'tc-1');
        expect(delta[2]['kind'], 'edit');
        expect(delta[2]['status'], 'completed');
        expect(delta[2]['diffFiles'], <String>['lib/service.dart']);
        expect(delta[3]['childSessionId'], 'sess-child-1');
        expect(delta[3]['childTitle'], 'Sub Worker');
        expect(delta[3]['sourceNodeId'], 'node-local');
        expect(delta[3]['status'], 'completed');
        expect(delta[3]['summary'], 'Sub-task finished cleanly');

        final siblings = (resp.body['siblingSummaries']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(siblings.length, 1);
        expect(siblings.single['branchId'], 'br-peer');

        final peers = (resp.body['peerEntries']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(peers.length, 1);
        expect(peers.single['id'], 'a-peer-1');
        expect(peers.single['branchId'], 'br-peer');
        expect(peers.single['text'], 'Peer branch detail reply');
      },
    );

    test(
      'branchFanout projects latestReplyPreview with 500-char cap and summaryEntryId fallback when waitForCompletion is true',
      () async {
        final t0 = DateTime.utc(2026, 6, 1, 11, 0, 0);
        final longReply = ' ${'x' * 520} ';
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        String? activeSessionId;
        final brDirect = SideBranch(
          branchId: 'br-direct',
          anchorEntryId: 'u-root',
          agentProfileId: AgentPresets.agy().id,
          status: SideBranchStatus.active,
          turnStatus: BranchTurnStatus.idle,
          createdAt: t0,
        );
        final brSummary = SideBranch(
          branchId: 'br-summary',
          anchorEntryId: 'u-root',
          agentProfileId: AgentPresets.agy().id,
          status: SideBranchStatus.landed,
          summaryEntryId: 'sum-br-2',
          turnStatus: BranchTurnStatus.idle,
          createdAt: t0,
        );

        final bridge = AcpdEngineBridge.custom(
          events: events.stream,
          sendEnvelope: (env) {
            final id = env['id'] as String?;
            final type = env['type'] as String? ?? '';
            final payload = (env['payload'] as Map<Object?, Object?>?) ??
                const <Object?, Object?>{};
            unawaited(
              Future<void>.microtask(() {
                if (type == 'session.hydrate') {
                  final sid = (payload['sessionId'] as String?) ??
                      activeSessionId ??
                      'sess-fanout';
                  events.add(<String, Object?>{
                    'type': 'session.snapshot',
                    'payload': <String, Object?>{
                      'seq': 1,
                      'header': <String, Object?>{
                        'id': sid,
                        'agentId': AgentPresets.agy().id,
                        'workspacePath': tempRoot.path,
                        'status': 'idle',
                      },
                      'entries': <Map<String, Object?>>[
                        <String, Object?>{
                          'id': 'u-root',
                          'type': 'user_prompt',
                          'timestamp': t0.toIso8601String(),
                          'text': 'Root prompt',
                        },
                      ],
                    },
                  });
                  events.add(<String, Object?>{
                    'type': 'ack',
                    'correlationId': id,
                    'payload': const <String, Object?>{'ok': true},
                  });
                } else if (type == 'session.branch.broadcast') {
                  final sid = (payload['sessionId'] as String?) ??
                      activeSessionId ??
                      'sess-fanout';
                  events.add(<String, Object?>{
                    'type': 'session.snapshot',
                    'payload': <String, Object?>{
                      'seq': 2,
                      'header': <String, Object?>{
                        'id': sid,
                        'agentId': AgentPresets.agy().id,
                        'workspacePath': tempRoot.path,
                        'status': 'idle',
                      },
                      'sideBranches': <Map<String, Object?>>[
                        brDirect.toJson(),
                        brSummary.toJson(),
                      ],
                      'entries': <Map<String, Object?>>[
                        <String, Object?>{
                          'id': 'u-root',
                          'type': 'user_prompt',
                          'timestamp': t0.toIso8601String(),
                          'text': 'Root prompt',
                        },
                        <String, Object?>{
                          'id': 'a-direct',
                          'type': 'assistant_message',
                          'timestamp': t0.toIso8601String(),
                          'text': longReply,
                          'isStreaming': false,
                          'branchId': 'br-direct',
                        },
                        <String, Object?>{
                          'id': 'sum-br-2',
                          'type': 'assistant_message',
                          'timestamp': t0.toIso8601String(),
                          'text': '  Landed summary fallback  ',
                          'isStreaming': false,
                        },
                      ],
                    },
                  });
                  events.add(<String, Object?>{
                    'type': 'session.branch.broadcast.result',
                    'correlationId': id,
                    'payload': <String, Object?>{
                      'branches': <Map<String, Object?>>[
                        brDirect.toJson(),
                        brSummary.toJson(),
                      ],
                    },
                  });
                } else if (id != null) {
                  events.add(<String, Object?>{
                    'type': 'ack',
                    'correlationId': id,
                    'payload': const <String, Object?>{'ok': true},
                  });
                }
              }),
            );
            return true;
          },
        );
        addTearDown(bridge.dispose);

        final wiredRegistry = AgentRegistry(
          processRunner: const NoopProcessRunner(),
          settingsService: settingsService,
          database: database,
        )..attachAcpdEngineBridge(bridge);
        addTearDown(wiredRegistry.dispose);

        late final SessionManager wiredManager;
        final wiredApi = PolyglotLocalApiService(
          workspaceService: workspaceService,
          settingsService: settingsService,
          agentRegistry: wiredRegistry,
          getSessionManager: () => wiredManager,
        );
        addTearDown(wiredApi.dispose);

        wiredManager = SessionManager(
          processRunner: const NoopProcessRunner(),
          eventBus: eventBus,
          database: database,
          agentRegistry: wiredRegistry,
          acpdEngineBridge: bridge,
        );
        addTearDown(() async {
          await wiredManager.closeAll();
          wiredManager.dispose();
        });

        final ctrl = wiredManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: tempRoot.path,
        );
        activeSessionId = ctrl.state.id;

        final waitedResp = await wiredApi.branchFanout(
          sessionId: ctrl.state.id,
          prompt: 'Compare approaches',
          targets: <Map<String, Object?>>[
            <String, Object?>{'agentProfileId': AgentPresets.agy().id},
            <String, Object?>{'agentProfileId': AgentPresets.agy().id},
          ],
          waitForCompletion: true,
        );
        expect(waitedResp.statusCode, HttpStatus.ok);
        expect(waitedResp.body['waitedForCompletion'], isTrue);
        expect(waitedResp.body.containsKey('timedOut'), isFalse);
        final projected = (waitedResp.body['branches']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(projected.length, 2);
        expect(projected[0]['branchId'], 'br-direct');
        expect(projected[0]['latestReplyPreview'], '${'x' * 500}…');
        expect(projected[1]['branchId'], 'br-summary');
        expect(projected[1]['latestReplyPreview'], 'Landed summary fallback');

        final asyncResp = await wiredApi.branchFanout(
          sessionId: ctrl.state.id,
          prompt: 'Fire and forget',
          targets: <Map<String, Object?>>[
            <String, Object?>{'agentProfileId': AgentPresets.agy().id},
          ],
          waitForCompletion: false,
        );
        expect(asyncResp.statusCode, HttpStatus.ok);
        final asyncBranches = (asyncResp.body['branches']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(asyncBranches.first.containsKey('latestReplyPreview'), isFalse);
      },
    );

    test(
      'waitForBranchesSettled deterministically handles streaming, thoughts, tool calls, null turnStatus, detached branches, and timeouts via FakeAsync',
      () {
        FakeAsync().run((async) {
          final t0 = DateTime.utc(2026, 6, 1, 12, 0, 0);
          final initial = SessionSnapshot(
            id: 'sess-wait-fake-async',
            agentProfileId: AgentPresets.agy().id,
            workspacePath: tempRoot.path,
            entries: <TranscriptEntry>[
              UserPromptEntry(id: 'u1', timestamp: t0, text: 'Fanout'),
            ],
            entriesLoaded: true,
            createdAt: t0,
            updatedAt: t0,
          );
          final ctrl = SessionController.remote(
            snapshot: initial,
            profile: AgentPresets.agy(),
            eventBus: eventBus,
            remoteDelegate: RemoteSessionDelegate(
              nodeId: 'node-test',
              remoteSessionId: 'sess-wait-fake-async',
              onSendPrompt: (
                _, {
                dispatchMode = 'normal',
                attachments = const <ComposerAttachment>[],
                workflowModeName,
                configOverrides,
                restoreConfigAfterTurn,
                forceInterrupt = false,
                Object? turnMeta,
              }) async {},
              onCancelTurn: () {},
              onRespondToPermission: (_) {},
              onSetConfigOption: ({configId, value, modelId, modeId}) async =>
                  true,
            ),
          );
          addTearDown(ctrl.dispose);

          bool? settledTimedOut;
          unawaited(
            apiService
                .waitForBranchesSettled(
                  ctrl,
                  const <String>{'br-a', 'br-b'},
                  const Duration(seconds: 10),
                )
                .then((v) => settledTimedOut = v),
          );

          // 1. Branches absent -> still waiting.
          async.elapse(const Duration(seconds: 1));
          expect(settledTimedOut, isNull);

          // 2. br-a active with null turnStatus and no assistant reply;
          //    br-b active with incomplete ThoughtEntry.
          ctrl.applyRemoteState(
            initial.copyWith(
              sideBranches: <SideBranch>[
                SideBranch(
                  branchId: 'br-a',
                  anchorEntryId: 'u1',
                  agentProfileId: AgentPresets.agy().id,
                  status: SideBranchStatus.active,
                  createdAt: t0,
                ),
                SideBranch(
                  branchId: 'br-b',
                  anchorEntryId: 'u1',
                  agentProfileId: AgentPresets.agy().id,
                  status: SideBranchStatus.active,
                  turnStatus: BranchTurnStatus.idle,
                  createdAt: t0,
                ),
              ],
              entries: <TranscriptEntry>[
                ...initial.entries,
                ThoughtEntry(
                  id: 'th-b',
                  timestamp: t0,
                  text: 'Thinking...',
                  startedAt: t0,
                  branchId: 'br-b',
                ),
              ],
            ),
          );
          async.flushMicrotasks();
          expect(settledTimedOut, isNull);

          // 3. br-a has streaming assistant; br-b thought done but tool call inProgress.
          ctrl.applyRemoteState(
            ctrl.state.copyWith(
              entries: <TranscriptEntry>[
                initial.entries.single,
                AssistantMessageEntry(
                  id: 'a-a',
                  timestamp: t0,
                  text: 'Streaming...',
                  isStreaming: true,
                  branchId: 'br-a',
                ),
                ThoughtEntry(
                  id: 'th-b',
                  timestamp: t0,
                  text: 'Done thinking',
                  startedAt: t0,
                  completedAt: t0.add(const Duration(seconds: 1)),
                  branchId: 'br-b',
                ),
                ToolCallEntry(
                  id: 'tc-b',
                  timestamp: t0,
                  toolCallId: 'tc-b-1',
                  title: 'Running tool',
                  status: ToolCallStatus.inProgress,
                  branchId: 'br-b',
                ),
              ],
            ),
          );
          async.flushMicrotasks();
          expect(settledTimedOut, isNull);

          // 4. br-a finishes streaming (even with null turnStatus, assistant entry present);
          //    br-b transitions to detached -> settles immediately with timedOut == false.
          ctrl.applyRemoteState(
            ctrl.state.copyWith(
              sideBranches: <SideBranch>[
                ctrl.state.sideBranches[0],
                ctrl.state.sideBranches[1].copyWith(
                  status: SideBranchStatus.detached,
                ),
              ],
              entries: <TranscriptEntry>[
                initial.entries.single,
                AssistantMessageEntry(
                  id: 'a-a',
                  timestamp: t0,
                  text: 'Complete reply',
                  isStreaming: false,
                  branchId: 'br-a',
                ),
              ],
            ),
          );
          async.flushMicrotasks();
          expect(settledTimedOut, isFalse);

          // 5. Missing branch expires cleanly at exact timeout boundary.
          bool? missingTimedOut;
          unawaited(
            apiService
                .waitForBranchesSettled(
                  ctrl,
                  const <String>{'br-never-appears'},
                  const Duration(seconds: 5),
                )
                .then((v) => missingTimedOut = v),
          );
          async.elapse(const Duration(seconds: 4));
          expect(missingTimedOut, isNull);
          async.elapse(const Duration(seconds: 1));
          expect(missingTimedOut, isTrue);
        });
      },
    );

    test(
      'readSession serializes all transcript entry variants and applies deterministic truncation',
      () async {
        const sessionId = 'sess-transcript-serialize-contract';
        final t0 = DateTime.utc(2026, 6, 1, 13, 0, 0);
        final longText = 'z' * 400;
        final seeded = SessionSnapshot(
          id: sessionId,
          agentProfileId: AgentPresets.agy().id,
          workspacePath: tempRoot.path,
          title: 'Serialization Contract',
          status: SessionStatus.idle,
          activityState: AgentActivityState.done,
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'e-user',
              timestamp: t0,
              text: longText,
              isSteered: true,
              sourceSessionId: 'sess-parent',
              sourceSessionTitle: 'Parent Session',
              delegationDepth: 2,
            ),
            ThoughtEntry(
              id: 'e-thought',
              timestamp: t0.add(const Duration(seconds: 1)),
              text: longText,
              startedAt: t0.add(const Duration(seconds: 1)),
              completedAt: t0.add(const Duration(seconds: 2)),
              agentId: AgentPresets.agy().id,
            ),
            ProviderHandoffEntry(
              id: 'e-handoff',
              timestamp: t0.add(const Duration(seconds: 3)),
              fromAgentId: 'codex',
              toAgentId: AgentPresets.agy().id,
              toAgentName: 'Antigravity',
              toModelLabel: 'Gemini 4 Neon',
              summaryNote: 'Switching for deep analysis',
            ),
            CompactionEntry(
              id: 'e-compact',
              timestamp: t0.add(const Duration(seconds: 4)),
              status: CompactionStatus.completed,
              trigger: CompactionTrigger.auto,
              summary: 'Compacted earlier turns',
              tokensBefore: 120000,
              tokensAfter: 35000,
            ),
            ChildCompletionEntry(
              id: 'e-child',
              timestamp: t0.add(const Duration(seconds: 5)),
              childSessionId: 'sess-child-9',
              childTitle: 'Audit Worker',
              sourceNodeId: 'node-a',
              status: ChildCompletionStatus.failed,
              error: 'Exit code 1',
            ),
            LocalShellEntry(
              id: 'e-shell-private',
              timestamp: t0.add(const Duration(seconds: 6)),
              command: 'secret-cmd',
              workingDirectory: tempRoot.path,
              stdout: 'hidden',
              exitCode: 0,
              sharedWithAgent: false,
            ),
            LocalShellEntry(
              id: 'e-shell-shared',
              timestamp: t0.add(const Duration(seconds: 7)),
              command: 'echo hi',
              workingDirectory: tempRoot.path,
              stdout: longText,
              exitCode: 0,
              sharedWithAgent: true,
            ),
            ToolCallEntry(
              id: 'e-tool',
              timestamp: t0.add(const Duration(seconds: 8)),
              toolCallId: 'tc-9',
              title: 'Run tests',
              kind: 'execute',
              status: ToolCallStatus.completed,
              rawOutput: longText,
            ),
            AssistantMessageEntry(
              id: 'e-asst',
              timestamp: t0.add(const Duration(seconds: 9)),
              text: longText,
              isStreaming: false,
              agentId: AgentPresets.agy().id,
              modelLabel: 'Gemini 4 Neon',
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );
        database.saveSession(seeded);
        sessionManager.restoreFromDatabase();

        final resp = await apiService.readSession(
          sessionId: sessionId,
          includeThoughts: true,
          includeToolOutput: true,
          maxCharsPerEntry: 300,
        );
        expect(resp.statusCode, HttpStatus.ok);
        final entries = (resp.body['entries']! as List<Object?>)
            .cast<Map<String, Object?>>();

        // Private LocalShellEntry must be omitted; remaining 8 entries serialized.
        expect(entries.map((e) => e['id']).toList(), <String>[
          'e-user',
          'e-thought',
          'e-handoff',
          'e-compact',
          'e-child',
          'e-shell-shared',
          'e-tool',
          'e-asst',
        ]);

        final expectedTruncated = '${'z' * 300}\n…[truncated]';
        expect(entries[0]['type'], 'user_prompt');
        expect(entries[0]['text'], expectedTruncated);
        expect(entries[0]['truncated'], isTrue);
        expect(entries[0]['isSteered'], isTrue);
        expect(entries[0]['sourceSessionId'], 'sess-parent');
        expect(entries[0]['delegationDepth'], 2);

        expect(entries[1]['type'], 'thought');
        expect(entries[1]['text'], expectedTruncated);
        expect(entries[1]['truncated'], isTrue);

        expect(entries[2]['type'], 'provider_handoff');
        expect(entries[2]['fromAgentId'], 'codex');
        expect(entries[2]['toAgentName'], 'Antigravity');
        expect(entries[2]['summaryNote'], 'Switching for deep analysis');

        expect(entries[3]['type'], 'compaction');
        expect(entries[3]['status'], 'completed');
        expect(entries[3]['trigger'], 'auto');
        expect(entries[3]['tokensBefore'], 120000);
        expect(entries[3]['tokensAfter'], 35000);

        expect(entries[4]['type'], 'child_completion');
        expect(entries[4]['status'], 'failed');
        expect(entries[4]['error'], 'Exit code 1');

        expect(entries[5]['type'], 'local_shell');
        expect(entries[5]['command'], 'echo hi');
        expect(entries[5]['output'], expectedTruncated);
        expect(entries[5]['outputTruncated'], isTrue);

        expect(entries[6]['type'], 'tool_call');
        expect(entries[6]['output'], expectedTruncated);
        expect(entries[6]['truncated'], isTrue);

        expect(entries[7]['type'], 'assistant_message');
        expect(entries[7]['text'], expectedTruncated);
        expect(entries[7]['truncated'], isTrue);
      },
    );
  });

  group('WorkspaceService Win32 worktree watcher EACCES resilience', () {
    late Directory tempRoot;
    late SettingsService settingsService;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp(
        'polyglot_wt_eacces_',
      );
      settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tempRoot.path, 'settings.json')),
      );
      await settingsService.load();
    });

    tearDown(() async {
      settingsService.dispose();
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'survives EACCES (OS Error 5) on .git/worktrees existsSync during watcher callback, releases handle, and re-attaches when worktrees reappear',
      () async {
        final repoDir = p.join(tempRoot.path, 'win_repo');
        final gitDir = p.join(repoDir, '.git');
        final worktreesDir = p.join(gitDir, 'worktrees');
        final wt1Dir = p.join(tempRoot.path, 'win_repo_wt1');
        final wt2Dir = p.join(tempRoot.path, 'win_repo_wt2');
        final wt3Dir = p.join(tempRoot.path, 'win_repo_wt3');
        await Directory(p.join(worktreesDir, 'wt1')).create(recursive: true);
        await Directory(wt1Dir).create(recursive: true);
        await File(p.join(gitDir, 'HEAD')).writeAsString(
          'ref: refs/heads/main\n',
        );

        var porcelainOutput = _porcelainWorktrees(<(String, String)>[
          (repoDir, 'main'),
          (wt1Dir, 'feat/wt1'),
        ]);
        final harness = _WorktreeWatcherFaultHarness(
          commonDir: gitDir,
          worktreesDir: worktreesDir,
        );
        addTearDown(harness.dispose);

        final uncaughtErrors = <Object>[];
        final bodyDone = Completer<void>();

        unawaited(
          runZonedGuarded(
            () async {
              try {
                await IOOverrides.runWithIOOverrides(
                  () async {
                    final service = WorkspaceService(
                      settingsService: settingsService,
                      worktreeInspector: GitWorktreeInspector(
                        processRunner: _DynamicPorcelainRunner(
                          () => porcelainOutput,
                        ),
                      ),
                      worktreeWatchDebounce: const Duration(milliseconds: 20),
                    );
                    addTearDown(service.dispose);

                    final added = await service.addProjectFolder(repoDir);
                    final projectId = added.folder.id;

                    expect(service.workspacesForProject(projectId).length, 2);
                    expect(harness.activeCommonWatchers, 1);
                    expect(harness.activeWorktreesWatchers, 1);

                    // Simulate Win32 STATUS_DELETE_PENDING (OS Error 5: Access is denied)
                    // when `git worktree remove` deletes the last worktree while the
                    // recursive worktrees watcher still holds a directory handle.
                    harness.worktreesExistsError = FileSystemException(
                      'Access is denied',
                      worktreesDir,
                      const OSError('Access is denied', 5),
                    );
                    porcelainOutput = _porcelainWorktrees(<(String, String)>[
                      (repoDir, 'main'),
                    ]);

                    final removedCompleter = Completer<void>();
                    void onRemoved() {
                      if (service.workspacesForProject(projectId).length == 1 &&
                          !removedCompleter.isCompleted) {
                        removedCompleter.complete();
                      }
                    }

                    service.addListener(onRemoved);
                    // Actually remove `.git/worktrees` on disk so the real OS
                    // watcher on `.git` delivers a genuine FileSystemEvent while
                    // `worktreesExistsError` deterministically injects OS Error 5.
                    await Directory(worktreesDir).delete(recursive: true);
                    await removedCompleter.future.timeout(
                      const Duration(seconds: 3),
                    );
                    service.removeListener(onRemoved);

                    expect(uncaughtErrors, isEmpty);
                    // Old worktreesSub MUST be cancelled so Windows releases the
                    // directory handle; commonSub MUST stay alive.
                    expect(harness.activeWorktreesWatchers, 0);
                    expect(harness.activeCommonWatchers, 1);
                    expect(service.workspacesForProject(projectId).length, 1);

                    // Simulate a subsequent `git worktree add` recreating `.git/worktrees`.
                    harness.worktreesExistsError = null;
                    await Directory(wt2Dir).create(recursive: true);
                    porcelainOutput = _porcelainWorktrees(<(String, String)>[
                      (repoDir, 'main'),
                      (wt2Dir, 'feat/wt2'),
                    ]);

                    final readdedCompleter = Completer<void>();
                    void onReadded() {
                      if (service.workspacesForProject(projectId).length == 2 &&
                          harness.activeWorktreesWatchers == 1 &&
                          !readdedCompleter.isCompleted) {
                        readdedCompleter.complete();
                      }
                    }

                    service.addListener(onReadded);
                    await Directory(
                      p.join(worktreesDir, 'wt2'),
                    ).create(recursive: true);
                    await readdedCompleter.future.timeout(
                      const Duration(seconds: 3),
                    );
                    service.removeListener(onReadded);

                    expect(harness.activeCommonWatchers, 1);
                    expect(harness.activeWorktreesWatchers, 1);
                    expect(service.workspacesForProject(projectId).length, 2);

                    // Verify the re-attached worktreesSub actively delivers nested events.
                    await Directory(wt3Dir).create(recursive: true);
                    porcelainOutput = _porcelainWorktrees(<(String, String)>[
                      (repoDir, 'main'),
                      (wt2Dir, 'feat/wt2'),
                      (wt3Dir, 'feat/wt3'),
                    ]);
                    final thirdCompleter = Completer<void>();
                    void onThird() {
                      if (service.workspacesForProject(projectId).length == 3 &&
                          !thirdCompleter.isCompleted) {
                        thirdCompleter.complete();
                      }
                    }

                    service.addListener(onThird);
                    await File(
                      p.join(worktreesDir, 'wt3', 'HEAD'),
                    ).create(recursive: true);
                    await thirdCompleter.future.timeout(
                      const Duration(seconds: 3),
                    );
                    service.removeListener(onThird);

                    expect(service.workspacesForProject(projectId).length, 3);
                  },
                  _FaultIOOverrides(harness),
                );
                if (!bodyDone.isCompleted) {
                  bodyDone.complete();
                }
              } catch (error, stackTrace) {
                if (!bodyDone.isCompleted) {
                  bodyDone.completeError(error, stackTrace);
                }
              }
            },
            (error, stackTrace) {
              uncaughtErrors.add(error);
              if (!bodyDone.isCompleted) {
                bodyDone.completeError(error, stackTrace);
              }
            },
          ),
        );

        await bodyDone.future;
        expect(uncaughtErrors, isEmpty);
      },
    );

    test(
      'keeps commonDir watcher alive when worktreesDir.watch throws EACCES (TOCTOU) and re-attaches on recovery',
      () async {
        final repoDir = p.join(tempRoot.path, 'toctou_repo');
        final gitDir = p.join(repoDir, '.git');
        final worktreesDir = p.join(gitDir, 'worktrees');
        final wt1Dir = p.join(tempRoot.path, 'toctou_repo_wt1');
        await Directory(p.join(worktreesDir, 'wt1')).create(recursive: true);
        await Directory(wt1Dir).create(recursive: true);
        await File(p.join(gitDir, 'HEAD')).writeAsString(
          'ref: refs/heads/main\n',
        );

        var porcelainOutput = _porcelainWorktrees(<(String, String)>[
          (repoDir, 'main'),
        ]);
        final harness = _WorktreeWatcherFaultHarness(
          commonDir: gitDir,
          worktreesDir: worktreesDir,
        )..worktreesWatchError = FileSystemException(
          'Access is denied',
          worktreesDir,
          const OSError('Access is denied', 5),
        );
        addTearDown(harness.dispose);

        await IOOverrides.runWithIOOverrides(
          () async {
            final service = WorkspaceService(
              settingsService: settingsService,
              worktreeInspector: GitWorktreeInspector(
                processRunner: _DynamicPorcelainRunner(() => porcelainOutput),
              ),
              worktreeWatchDebounce: const Duration(milliseconds: 20),
            );
            addTearDown(service.dispose);

            final added = await service.addProjectFolder(repoDir);
            final projectId = added.folder.id;

            // Even though worktreesDir.watch threw EACCES (5), commonDir watcher
            // must remain attached instead of tearing down the whole project watch.
            expect(harness.activeCommonWatchers, 1);
            expect(harness.activeWorktreesWatchers, 0);

            // Once the transient EACCES clears, the next commonDir event or
            // debounced refresh re-attaches the recursive worktrees watcher.
            harness.worktreesWatchError = null;
            porcelainOutput = _porcelainWorktrees(<(String, String)>[
              (repoDir, 'main'),
              (wt1Dir, 'feat/recovered'),
            ]);

            final recovered = Completer<void>();
            void onRecovered() {
              if (service.workspacesForProject(projectId).length == 2 &&
                  harness.activeWorktreesWatchers == 1 &&
                  !recovered.isCompleted) {
                recovered.complete();
              }
            }

            service.addListener(onRecovered);
            // Mutate an entry directly inside `.git` (`HEAD`) so non-recursive
            // commonDir watchers on both Windows and Linux (inotify) deliver a
            // deterministic event and trigger refresh + worktreesSub re-attach.
            await File(p.join(gitDir, 'HEAD')).writeAsString(
              'ref: refs/heads/feat/recovered\n',
            );
            await recovered.future.timeout(const Duration(seconds: 3));
            service.removeListener(onRecovered);

            expect(harness.activeCommonWatchers, 1);
            expect(harness.activeWorktreesWatchers, 1);
            expect(service.workspacesForProject(projectId).length, 2);
          },
          _FaultIOOverrides(harness),
        );
      },
    );

    test(
      'releases worktreesSub on stream EACCES error and treats EACCES existsSync during refresh as non-existent',
      () async {
        final repoDir = p.join(tempRoot.path, 'stream_err_repo');
        final gitDir = p.join(repoDir, '.git');
        final worktreesDir = p.join(gitDir, 'worktrees');
        final wt1Dir = p.join(tempRoot.path, 'stream_err_wt1');
        await Directory(p.join(worktreesDir, 'wt1')).create(recursive: true);
        await Directory(wt1Dir).create(recursive: true);
        await File(p.join(gitDir, 'HEAD')).writeAsString(
          'ref: refs/heads/main\n',
        );

        var porcelainOutput = _porcelainWorktrees(<(String, String)>[
          (repoDir, 'main'),
          (wt1Dir, 'feat/wt1'),
        ]);
        final harness = _WorktreeWatcherFaultHarness(
          commonDir: gitDir,
          worktreesDir: worktreesDir,
        );
        addTearDown(harness.dispose);

        await IOOverrides.runWithIOOverrides(
          () async {
            final service = WorkspaceService(
              settingsService: settingsService,
              worktreeInspector: GitWorktreeInspector(
                processRunner: _DynamicPorcelainRunner(() => porcelainOutput),
              ),
              worktreeWatchDebounce: const Duration(milliseconds: 20),
            );
            addTearDown(service.dispose);

            final added = await service.addProjectFolder(repoDir);
            final projectId = added.folder.id;
            expect(harness.activeCommonWatchers, 1);
            expect(harness.activeWorktreesWatchers, 1);

            // Inject EACCES error into the active worktrees watcher stream while
            // wt1Dir is also in STATUS_DELETE_PENDING during refresh.
            harness.extraExistsErrors[p.normalize(wt1Dir)] =
                FileSystemException(
                  'Access is denied',
                  wt1Dir,
                  const OSError('Access is denied', 5),
                );
            harness.worktreesExistsError = FileSystemException(
              'Access is denied',
              worktreesDir,
              const OSError('Access is denied', 5),
            );

            final refreshed = Completer<void>();
            void onRefreshed() {
              final entries = service.workspacesForProject(projectId);
              final wtEntry = entries
                  .where((e) => WorkspaceService.samePath(e.path, wt1Dir))
                  .firstOrNull;
              if (wtEntry != null &&
                  !wtEntry.existsOnDisk &&
                  !refreshed.isCompleted) {
                refreshed.complete();
              }
            }

            service.addListener(onRefreshed);
            harness.emitWorktreesError(
              FileSystemException(
                'Access is denied',
                worktreesDir,
                const OSError('Access is denied', 5),
              ),
            );
            await refreshed.future.timeout(const Duration(seconds: 3));
            service.removeListener(onRefreshed);

            expect(harness.activeCommonWatchers, 1);
            expect(harness.activeWorktreesWatchers, 0);

            // Once worktreesDir is confirmed absent (`missing`) and then
            // recreated, the stream-failure latch clears and worktreesSub
            // re-attaches cleanly.
            harness.worktreesExistsError = null;
            harness.extraExistsErrors.clear();
            porcelainOutput = _porcelainWorktrees(<(String, String)>[
              (repoDir, 'main'),
            ]);
            await Directory(worktreesDir).delete(recursive: true);
            await service.refreshProjectWorktrees(projectId);
            expect(harness.activeCommonWatchers, 1);
            expect(harness.activeWorktreesWatchers, 0);

            await Directory(
              p.join(worktreesDir, 'wt2'),
            ).create(recursive: true);
            await service.refreshProjectWorktrees(projectId);
            expect(harness.activeCommonWatchers, 1);
            expect(harness.activeWorktreesWatchers, 1);
          },
          _FaultIOOverrides(harness),
        );
      },
    );

    test(
      'stops re-attaching worktreesSub after persistent stream errors (no infinite git refresh loop) until worktrees event or directory removal',
      () async {
        final repoDir = p.join(tempRoot.path, 'loop_guard_repo');
        final gitDir = p.join(repoDir, '.git');
        final worktreesDir = p.join(gitDir, 'worktrees');
        await Directory(p.join(worktreesDir, 'wt1')).create(recursive: true);
        await File(p.join(gitDir, 'HEAD')).writeAsString(
          'ref: refs/heads/main\n',
        );

        final porcelainOutput = _porcelainWorktrees(<(String, String)>[
          (repoDir, 'main'),
        ]);
        final runner = _DynamicPorcelainRunner(() => porcelainOutput);
        final harness = _WorktreeWatcherFaultHarness(
          commonDir: gitDir,
          worktreesDir: worktreesDir,
        )..worktreesStreamImmediateError = FileSystemException(
          'Access is denied',
          worktreesDir,
          const OSError('Access is denied', 5),
        );
        addTearDown(harness.dispose);

        await IOOverrides.runWithIOOverrides(
          () async {
            final service = WorkspaceService(
              settingsService: settingsService,
              worktreeInspector: GitWorktreeInspector(processRunner: runner),
              worktreeWatchDebounce: const Duration(milliseconds: 15),
            );
            addTearDown(service.dispose);

            final refreshAfterError = Completer<void>();
            void onNotify() {
              if (runner.runCount >= 2 && !refreshAfterError.isCompleted) {
                refreshAfterError.complete();
              }
            }

            service.addListener(onNotify);
            final added = await service.addProjectFolder(repoDir);
            final projectId = added.folder.id;

            // Wait for the single debounced refresh scheduled by the first
            // worktreesSub stream error.
            await refreshAfterError.future.timeout(const Duration(seconds: 3));
            service.removeListener(onNotify);

            // Advance across multiple debounce intervals (15ms * 10 = 150ms)
            // and verify watch() & git refresh counts stay strictly bounded.
            await Future<void>.delayed(const Duration(milliseconds: 150));

            expect(harness.activeCommonWatchers, 1);
            expect(harness.activeWorktreesWatchers, 0);
            expect(harness.worktreesWatchCalls, 1);
            expect(runner.runCount, 2);

            // Clearing the error alone without a `worktrees` event or confirmed
            // directory removal must NOT bypass the block on an unrelated refresh.
            harness.worktreesStreamImmediateError = null;
            await service.refreshProjectWorktrees(projectId);
            expect(harness.activeWorktreesWatchers, 0);
            expect(harness.worktreesWatchCalls, 1);

            // Removing and recreating `.git/worktrees` clears the failure latch
            // via the surviving commonSub event and re-attaches worktreesSub.
            final reattached = Completer<void>();
            void onReattach() {
              if (harness.activeWorktreesWatchers == 1 &&
                  !reattached.isCompleted) {
                reattached.complete();
              }
            }

            service.addListener(onReattach);
            await Directory(worktreesDir).delete(recursive: true);
            await Directory(
              p.join(worktreesDir, 'wt2'),
            ).create(recursive: true);
            await reattached.future.timeout(const Duration(seconds: 3));
            service.removeListener(onReattach);

            expect(harness.activeCommonWatchers, 1);
            expect(harness.activeWorktreesWatchers, 1);
            expect(harness.worktreesWatchCalls, 2);
          },
          _FaultIOOverrides(harness),
        );
      },
    );

    test(
      'preserves persisted project rootPath when root directory existsSync throws EACCES (OS Error 5) during refreshProjectWorktrees',
      () async {
        final repoDir = p.join(tempRoot.path, 'root_eacces_repo');
        final gitDir = p.join(repoDir, '.git');
        final worktreesDir = p.join(gitDir, 'worktrees');
        final wt1Dir = p.join(tempRoot.path, 'root_eacces_wt1');
        await Directory(p.join(worktreesDir, 'wt1')).create(recursive: true);
        await Directory(wt1Dir).create(recursive: true);
        await File(p.join(gitDir, 'HEAD')).writeAsString(
          'ref: refs/heads/main\n',
        );

        final porcelainOutput = _porcelainWorktrees(<(String, String)>[
          (repoDir, 'main'),
          (wt1Dir, 'feat/surviving-wt'),
        ]);
        final harness = _WorktreeWatcherFaultHarness(
          commonDir: gitDir,
          worktreesDir: worktreesDir,
        );
        addTearDown(harness.dispose);

        await IOOverrides.runWithIOOverrides(
          () async {
            final service = WorkspaceService(
              settingsService: settingsService,
              worktreeInspector: GitWorktreeInspector(
                processRunner: _DynamicPorcelainRunner(() => porcelainOutput),
              ),
              worktreeWatchDebounce: const Duration(milliseconds: 20),
            );
            addTearDown(service.dispose);

            final added = await service.addProjectFolder(
              repoDir,
              selectActive: true,
            );
            final projectId = added.folder.id;
            expect(
              WorkspaceService.samePath(
                service.findProjectById(projectId)!.rootPath,
                repoDir,
              ),
              isTrue,
            );

            // Inject transient OS Error 5 (Access is denied) on the project root
            // directory while a secondary worktree (`wt1Dir`) is healthy.
            harness.extraExistsErrors[p.normalize(repoDir)] =
                FileSystemException(
                  'Access is denied',
                  repoDir,
                  const OSError('Access is denied', 5),
                );

            await service.refreshProjectWorktrees(projectId);

            // Probe failure (EACCES) MUST NOT overwrite the persisted rootPath
            // or activeWorkspacePath with the secondary worktree.
            expect(
              WorkspaceService.samePath(
                service.findProjectById(projectId)!.rootPath,
                repoDir,
              ),
              isTrue,
            );
            expect(
              WorkspaceService.samePath(
                settingsService.settings.projectFolders.single.rootPath,
                repoDir,
              ),
              isTrue,
            );
            expect(
              WorkspaceService.samePath(service.activeWorkspacePath!, repoDir),
              isTrue,
            );
          },
          _FaultIOOverrides(harness),
        );
      },
    );
  });
}

String _porcelainWorktrees(List<(String path, String branch)> entries) {
  final buf = StringBuffer();
  for (var i = 0; i < entries.length; i++) {
    final (wtPath, branch) = entries[i];
    buf
      ..writeln('worktree $wtPath')
      ..writeln('HEAD ${'${i + 1}' * 40}')
      ..writeln('branch refs/heads/$branch')
      ..writeln();
  }
  return buf.toString();
}

final class _DynamicPorcelainRunner extends NoopProcessRunner {
  _DynamicPorcelainRunner(this._stdoutProvider);

  final String Function() _stdoutProvider;
  int runCount = 0;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async {
    runCount++;
    return CommandOutput(exitCode: 0, stdout: _stdoutProvider(), stderr: '');
  }
}

final class _FaultIOOverrides extends IOOverrides {
  _FaultIOOverrides(this._harness);

  final _WorktreeWatcherFaultHarness _harness;

  @override
  Directory createDirectory(String path) =>
      _FaultInjectingDirectory(super.createDirectory(path), _harness);
}

final class _WorktreeWatcherFaultHarness {
  _WorktreeWatcherFaultHarness({
    required String commonDir,
    required String worktreesDir,
  }) : commonDir = p.normalize(commonDir),
       worktreesDir = p.normalize(worktreesDir);

  final String commonDir;
  final String worktreesDir;

  FileSystemException? commonExistsError;
  FileSystemException? worktreesExistsError;
  FileSystemException? worktreesWatchError;
  Object? worktreesStreamImmediateError;
  final Map<String, FileSystemException> extraExistsErrors =
      <String, FileSystemException>{};

  final List<StreamController<FileSystemEvent>> _commonControllers =
      <StreamController<FileSystemEvent>>[];
  final List<StreamController<FileSystemEvent>> _worktreesControllers =
      <StreamController<FileSystemEvent>>[];

  int activeCommonWatchers = 0;
  int activeWorktreesWatchers = 0;
  int worktreesWatchCalls = 0;

  Stream<FileSystemEvent> wrapCommonWatch(
    Directory inner, {
    required int events,
    required bool recursive,
  }) {
    final upstream = inner.watch(events: events, recursive: recursive);
    StreamSubscription<FileSystemEvent>? sub;
    late final StreamController<FileSystemEvent> controller;
    controller = StreamController<FileSystemEvent>(
      onListen: () {
        activeCommonWatchers++;
        sub = upstream.listen(
          controller.add,
          onError: controller.addError,
          onDone: controller.close,
        );
      },
      onCancel: () async {
        activeCommonWatchers--;
        await sub?.cancel();
      },
    );
    _commonControllers.add(controller);
    return controller.stream;
  }

  Stream<FileSystemEvent> wrapWorktreesWatch(
    Directory inner, {
    required int events,
    required bool recursive,
  }) {
    worktreesWatchCalls++;
    final err = worktreesWatchError;
    if (err != null) {
      throw err;
    }
    final immediateStreamErr = worktreesStreamImmediateError;
    if (immediateStreamErr != null) {
      late final StreamController<FileSystemEvent> controller;
      controller = StreamController<FileSystemEvent>(
        onListen: () {
          activeWorktreesWatchers++;
          scheduleMicrotask(() {
            if (!controller.isClosed && controller.hasListener) {
              controller.addError(immediateStreamErr);
            }
          });
        },
        onCancel: () {
          activeWorktreesWatchers--;
        },
      );
      _worktreesControllers.add(controller);
      return controller.stream;
    }
    final upstream = inner.watch(events: events, recursive: recursive);
    StreamSubscription<FileSystemEvent>? sub;
    late final StreamController<FileSystemEvent> controller;
    controller = StreamController<FileSystemEvent>(
      onListen: () {
        activeWorktreesWatchers++;
        sub = upstream.listen(
          controller.add,
          onError: controller.addError,
          onDone: controller.close,
        );
      },
      onCancel: () async {
        activeWorktreesWatchers--;
        await sub?.cancel();
      },
    );
    _worktreesControllers.add(controller);
    return controller.stream;
  }

  void emitWorktreesError(Object error) {
    for (final controller in List<StreamController<FileSystemEvent>>.of(
      _worktreesControllers,
    )) {
      if (!controller.isClosed && controller.hasListener) {
        controller.addError(error);
      }
    }
  }

  FileSystemException? existsErrorFor(String path) {
    final norm = p.normalize(path);
    if (WorkspaceService.samePath(norm, worktreesDir)) {
      return worktreesExistsError;
    }
    if (WorkspaceService.samePath(norm, commonDir)) {
      return commonExistsError;
    }
    for (final entry in extraExistsErrors.entries) {
      if (WorkspaceService.samePath(norm, entry.key)) {
        return entry.value;
      }
    }
    return null;
  }

  void dispose() {
    for (final c in _commonControllers) {
      unawaited(c.close());
    }
    for (final c in _worktreesControllers) {
      unawaited(c.close());
    }
  }
}

final class _FaultInjectingDirectory implements Directory {
  _FaultInjectingDirectory(this._inner, this._harness);

  final Directory _inner;
  final _WorktreeWatcherFaultHarness _harness;

  @override
  String get path => _inner.path;

  @override
  Uri get uri => _inner.uri;

  @override
  Directory get absolute => _FaultInjectingDirectory(_inner.absolute, _harness);

  @override
  bool get isAbsolute => _inner.isAbsolute;

  @override
  Directory get parent => _FaultInjectingDirectory(_inner.parent, _harness);

  @override
  bool existsSync() {
    final err = _harness.existsErrorFor(path);
    if (err != null) throw err;
    return _inner.existsSync();
  }

  @override
  Future<bool> exists() async => existsSync();

  @override
  Stream<FileSystemEvent> watch({
    int events = FileSystemEvent.all,
    bool recursive = false,
  }) {
    if (WorkspaceService.samePath(path, _harness.commonDir)) {
      return _harness.wrapCommonWatch(
        _inner,
        events: events,
        recursive: recursive,
      );
    }
    if (WorkspaceService.samePath(path, _harness.worktreesDir)) {
      return _harness.wrapWorktreesWatch(
        _inner,
        events: events,
        recursive: recursive,
      );
    }
    return _inner.watch(events: events, recursive: recursive);
  }

  @override
  Future<Directory> create({bool recursive = false}) =>
      _inner.create(recursive: recursive);

  @override
  void createSync({bool recursive = false}) =>
      _inner.createSync(recursive: recursive);

  @override
  Future<Directory> createTemp([String? prefix]) => _inner.createTemp(prefix);

  @override
  Directory createTempSync([String? prefix]) => _inner.createTempSync(prefix);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _inner.delete(recursive: recursive);

  @override
  void deleteSync({bool recursive = false}) =>
      _inner.deleteSync(recursive: recursive);

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => _inner.list(recursive: recursive, followLinks: followLinks);

  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => _inner.listSync(recursive: recursive, followLinks: followLinks);

  @override
  Future<Directory> rename(String newPath) => _inner.rename(newPath);

  @override
  Directory renameSync(String newPath) => _inner.renameSync(newPath);

  @override
  Future<String> resolveSymbolicLinks() => _inner.resolveSymbolicLinks();

  @override
  String resolveSymbolicLinksSync() => _inner.resolveSymbolicLinksSync();

  @override
  Future<FileStat> stat() => _inner.stat();

  @override
  FileStat statSync() => _inner.statSync();
}
