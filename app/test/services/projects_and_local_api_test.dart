import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/git_worktree_inspector.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/polyglot_db.dart';
import 'package:polyglot/infra/polyglot_local_api_server.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';

final class _NoopProcessRunner implements ProcessRunner {
  const _NoopProcessRunner();

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => null;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError('start() is unused in Local API tests');
}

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
        processRunner: const _NoopProcessRunner(),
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
        processRunner: const _NoopProcessRunner(),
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
      'writes discovery api.json, enforces Bearer auth, and serves folders & sessions REST CRUD',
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

        // 4. POST /v1/folders creates disk directory & registers folder.
        final folderPath = p.join(tempRoot.path, 'workspace_a');
        final createdFolder = await _sendJson(
          client,
          'POST',
          '$baseUrl/v1/folders',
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

        // 6. GET /v1/folders reflects sessionCount == 1.
        final listedFolders = await _sendJson(
          client,
          'GET',
          '$baseUrl/v1/folders',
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

        // 9. PATCH /v1/folders/<id> renames folder & DELETE removes it cleanly.
        final patchedFolder = await _sendJson(
          client,
          'PATCH',
          '$baseUrl/v1/folders/${Uri.encodeComponent(folderId)}',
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
          '$baseUrl/v1/folders/${Uri.encodeComponent(folderId)}',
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
          ]),
        );
        expect(toolNames.length, 10);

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
  });
}
