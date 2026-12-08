import 'dart:io';

import '../agents/agent_profile.dart';
import '../agents/agent_registry.dart';
import '../infra/diagnostics_bundle.dart';
import '../infra/git_worktree_inspector.dart';
import '../infra/polyglot_local_api_server.dart';
import '../session/session_controller.dart';
import 'app_settings.dart';
import 'workspace_service.dart';

/// Bridges [PolyglotLocalApiServer] REST & MCP calls onto Polyglot's live
/// [WorkspaceService], [SessionManager], [AgentRegistry], and [SettingsService].
final class PolyglotLocalApiService implements PolyglotLocalApiDelegate {
  PolyglotLocalApiService({
    required this.workspaceService,
    required this.settingsService,
    required this.agentRegistry,
    required this.getSessionManager,
    String? appVersionOverride,
  }) : _appVersion = appVersionOverride ?? DiagnosticsBundleBuilder.appVersion;

  final WorkspaceService workspaceService;
  final SettingsService settingsService;
  final AgentRegistry agentRegistry;
  final SessionManager Function() getSessionManager;
  final String _appVersion;

  @override
  String get appVersion => _appVersion;

  SessionManager get _sessions => getSessionManager();

  @override
  Future<LocalApiResponse> listProjects({bool refreshWorktrees = false}) async {
    if (refreshWorktrees) {
      await workspaceService.refreshAllProjectWorktrees();
    }
    final sessions = _sessions.sessions;
    final projects = <Map<String, Object?>>[];
    for (final project in workspaceService.projects) {
      final existsOnDisk = await workspaceService.exists(project.rootPath);
      projects.add(
        _serializeProject(
          project,
          existsOnDisk: existsOnDisk,
          sessions: sessions,
        ),
      );
    }
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'activeWorkspacePath': workspaceService.activeWorkspacePath,
      'projects': projects,
      'folders': projects,
    });
  }

  @override
  Future<LocalApiResponse> addProject({
    required String path,
    String? name,
    bool createIfMissing = false,
    bool selectActive = false,
    bool pinned = false,
  }) async {
    try {
      final result = await workspaceService.addProjectFolder(
        path,
        name: name,
        createIfMissing: createIfMissing,
        selectActive: selectActive,
        pinned: pinned,
      );
      final serialized = _serializeProject(
        result.folder,
        existsOnDisk: true,
        sessions: _sessions.sessions,
      );
      final payload = <String, Object?>{
        'ok': true,
        'createdOnDisk': result.createdOnDisk,
        'alreadyRegistered': result.alreadyRegistered,
        'linkedToExistingProject': result.linkedToExistingProject,
        'project': serialized,
        'folder': serialized,
      };
      return result.alreadyRegistered
          ? LocalApiResponse.ok(payload)
          : LocalApiResponse.created(payload);
    } on WorkspaceFolderException catch (err) {
      return LocalApiResponse.error(err.statusCode, err.message);
    }
  }

  @override
  Future<LocalApiResponse> updateProject({
    required String idOrPath,
    String? name,
    bool clearName = false,
    bool? pinned,
  }) async {
    final updated = await workspaceService.updateProjectFolder(
      idOrPath,
      name: name,
      clearName: clearName,
      pinned: pinned,
    );
    if (updated == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Project not found: $idOrPath',
      );
    }
    final existsOnDisk = await workspaceService.exists(updated.rootPath);
    final serialized = _serializeProject(
      updated,
      existsOnDisk: existsOnDisk,
      sessions: _sessions.sessions,
    );
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'project': serialized,
      'folder': serialized,
    });
  }

  @override
  Future<LocalApiResponse> removeProject({required String idOrPath}) async {
    final removed = await workspaceService.removeProjectFolder(idOrPath);
    if (!removed) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Project not found: $idOrPath',
      );
    }
    return const LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'removed': true,
    });
  }

  @override
  Future<LocalApiResponse> listWorktrees({
    required String projectIdOrPath,
    bool refresh = true,
  }) async {
    final project =
        workspaceService.findProjectById(projectIdOrPath) ??
        workspaceService.resolveProjectForWorkspace(projectIdOrPath);
    if (project == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Project not found: $projectIdOrPath',
      );
    }
    final workspaces = refresh
        ? await workspaceService.refreshProjectWorktrees(project.id)
        : workspaceService.workspacesForProject(project.id);
    final sessions = _sessions.sessions;
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'projectId': project.id,
      'projectName': project.displayName,
      'rootPath': project.rootPath,
      'worktrees': workspaces
          .map((ws) => _serializeWorkspace(ws, sessions))
          .toList(growable: false),
    });
  }

  @override
  Future<LocalApiResponse> createWorktree({
    required String projectIdOrPath,
    String? branch,
    String? worktreePath,
    String? baseRef,
    bool createBranch = true,
    bool selectActive = false,
    String? kind,
    bool createIfMissing = false,
  }) async {
    try {
      if (kind == WorkspaceKind.linkedFolder.wireValue ||
          kind == 'linkedFolder') {
        if (worktreePath == null || worktreePath.trim().isEmpty) {
          return LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string field "path" for linked_folder.',
          );
        }
        final updated = await workspaceService.attachWorkspaceFolder(
          projectIdOrPath,
          worktreePath,
          createIfMissing: createIfMissing,
        );
        if (updated == null) {
          return LocalApiResponse.error(
            HttpStatus.notFound,
            'Project not found: $projectIdOrPath',
          );
        }
        final normalized = WorkspaceService.normalizePath(worktreePath);
        if (selectActive) {
          await workspaceService.selectWorkspace(normalized);
        }
        return LocalApiResponse.created(<String, Object?>{
          'ok': true,
          'projectId': updated.id,
          'worktree': GitWorktreeEntry(
            path: normalized,
            kind: WorkspaceKind.linkedFolder,
            existsOnDisk: Directory(normalized).existsSync(),
          ).toJson(sessionCount: 0),
        });
      }

      if (branch == null || branch.trim().isEmpty) {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Missing required string field "branch".',
        );
      }

      final created = await workspaceService.createProjectWorktree(
        projectIdOrPath: projectIdOrPath,
        branch: branch,
        worktreePath: worktreePath,
        baseRef: baseRef,
        createBranch: createBranch,
        selectActive: selectActive,
      );
      final project =
          workspaceService.findProjectById(projectIdOrPath) ??
          workspaceService.resolveProjectForWorkspace(projectIdOrPath);
      return LocalApiResponse.created(<String, Object?>{
        'ok': true,
        'projectId': project?.id,
        'worktree': _serializeWorkspace(created, _sessions.sessions),
      });
    } on WorkspaceFolderException catch (err) {
      return LocalApiResponse.error(err.statusCode, err.message);
    }
  }

  @override
  Future<LocalApiResponse> listSessions({
    String? projectId,
    String? workspacePath,
    bool? pinned,
    int? limit,
  }) async {
    final projectFilter = (projectId != null && projectId.trim().isNotEmpty)
        ? projectId.trim()
        : null;
    final normalizedWsFilter =
        (workspacePath != null && workspacePath.trim().isNotEmpty)
        ? WorkspaceService.normalizePath(workspacePath)
        : null;
    final activeId = _sessions.activeSessionId;

    var list = _sessions.sessions.where((controller) {
      final st = controller.state;
      if (pinned != null && st.pinned != pinned) return false;
      if (projectFilter != null) {
        if (!st.hasWorkspace) return false;
        final owner = workspaceService.resolveProjectForWorkspace(
          st.workspacePath,
        );
        if (owner == null || owner.id != projectFilter) return false;
      }
      if (normalizedWsFilter != null) {
        if (!st.hasWorkspace ||
            !WorkspaceService.samePath(st.workspacePath, normalizedWsFilter)) {
          return false;
        }
      }
      return true;
    });
    if (limit != null && limit > 0) {
      list = list.take(limit);
    }
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'activeSessionId': activeId,
      'sessions': list
          .map((c) => _serializeSession(c, activeSessionId: activeId))
          .toList(growable: false),
    });
  }

  @override
  Future<LocalApiResponse> getSession({required String sessionId}) async {
    final controller = _sessions.sessionById(sessionId);
    if (controller == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'session': _serializeSession(
        controller,
        activeSessionId: _sessions.activeSessionId,
      ),
    });
  }

  @override
  Future<LocalApiResponse> createSession({
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    bool select = true,
    bool createFolderIfMissing = false,
  }) async {
    var effectiveWorkspace = '';
    if (workspacePath != null && workspacePath.trim().isNotEmpty) {
      try {
        final added = await workspaceService.addProjectFolder(
          workspacePath,
          createIfMissing: createFolderIfMissing,
          selectActive: select,
        );
        effectiveWorkspace = WorkspaceService.normalizePath(workspacePath);
        if (added.folder.rootPath.isNotEmpty &&
            WorkspaceService.samePath(
              added.folder.rootPath,
              effectiveWorkspace,
            )) {
          effectiveWorkspace = added.folder.rootPath;
        }
      } on WorkspaceFolderException catch (err) {
        return LocalApiResponse.error(err.statusCode, err.message);
      }
    } else if (projectId != null && projectId.trim().isNotEmpty) {
      final project = workspaceService.findProjectById(projectId.trim());
      if (project == null) {
        return LocalApiResponse.error(
          HttpStatus.notFound,
          'Project not found: $projectId',
        );
      }
      effectiveWorkspace = project.rootPath;
      if (select) {
        await workspaceService.selectWorkspace(effectiveWorkspace);
      }
    }

    final profile = _resolveAgentProfile(agentId);
    if (profile == null) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Unknown agentId: $agentId',
      );
    }

    final settings = settingsService.settings;
    final controller = _sessions.createSession(
      profile: profile,
      workspacePath: effectiveWorkspace,
      executableOverride: settings.executableOverrideFor(profile.id),
      preferredModelId: settings.preferredModelId,
      preferredThoughtLevel: settings.preferredThoughtLevel,
      preferredModeId: settings.preferredModeId,
      initialTitle: (title != null && title.trim().isNotEmpty)
          ? title.trim()
          : null,
      select: select,
    );
    return LocalApiResponse.created(<String, Object?>{
      'ok': true,
      'session': _serializeSession(
        controller,
        activeSessionId: _sessions.activeSessionId,
      ),
    });
  }

  @override
  Future<LocalApiResponse> updateSession({
    required String sessionId,
    String? title,
    bool? pinned,
    String? workspacePath,
    bool? select,
  }) async {
    final controller = _sessions.sessionById(sessionId);
    if (controller == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }

    if (workspacePath != null) {
      final trimmed = workspacePath.trim();
      if (trimmed.isEmpty) {
        _sessions.moveSessionToWorkspace(sessionId, '');
      } else {
        final normalized = WorkspaceService.normalizePath(trimmed);
        final exists = await workspaceService.exists(normalized);
        if (!exists) {
          return LocalApiResponse.error(
            HttpStatus.notFound,
            'Workspace folder does not exist: $normalized',
          );
        }
        _sessions.moveSessionToWorkspace(sessionId, normalized);
      }
    }

    if (title != null) {
      _sessions.renameSession(sessionId, title);
    }
    if (pinned != null) {
      _sessions.setSessionPinned(sessionId, pinned);
    }
    if (select == true) {
      _sessions.selectSession(sessionId);
    }

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'session': _serializeSession(
        controller,
        activeSessionId: _sessions.activeSessionId,
      ),
    });
  }

  @override
  Future<LocalApiResponse> deleteSession({required String sessionId}) async {
    final controller = _sessions.sessionById(sessionId);
    if (controller == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    await _sessions.closeSession(sessionId, deleteFromHistory: true);
    return const LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'deleted': true,
    });
  }

  AgentProfile? _resolveAgentProfile(String? requestedAgentId) {
    final trimmed = requestedAgentId?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      return agentRegistry.adapterById(trimmed)?.profile;
    }
    final defaultId = settingsService.settings.defaultAgentId;
    return agentRegistry.adapterById(defaultId)?.profile ??
        (agentRegistry.adapters.isNotEmpty
            ? agentRegistry.adapters.first.profile
            : AgentPresets.agy());
  }

  Map<String, Object?> _serializeWorkspace(
    GitWorktreeEntry ws,
    List<SessionController> sessions,
  ) {
    final count = sessions
        .where(
          (s) =>
              s.state.hasWorkspace &&
              WorkspaceService.samePath(s.state.workspacePath, ws.path),
        )
        .length;
    return ws.toJson(sessionCount: count);
  }

  Map<String, Object?> _serializeProject(
    ProjectRecord project, {
    required bool existsOnDisk,
    required List<SessionController> sessions,
  }) {
    final workspaces = workspaceService.workspacesForProject(project.id);
    final totalSessions = sessions.where((s) {
      if (!s.state.hasWorkspace) return false;
      final owner = workspaceService.resolveProjectForWorkspace(
        s.state.workspacePath,
      );
      return owner?.id == project.id;
    }).length;
    return <String, Object?>{
      'id': project.id,
      'rootPath': project.rootPath,
      'path': project.rootPath,
      'name': project.name,
      'displayName': project.displayName,
      'gitCommonDir': project.gitCommonDir,
      'isGitRepo': project.isGitRepo,
      'pinned': project.pinned,
      'exists': existsOnDisk,
      'sessionCount': totalSessions,
      'workspaces': workspaces
          .map((ws) => _serializeWorkspace(ws, sessions))
          .toList(growable: false),
      'createdAtMs': project.createdAtMs,
    };
  }

  Map<String, Object?> _serializeSession(
    SessionController controller, {
    required String? activeSessionId,
  }) {
    final st = controller.state;
    final ownerProject = st.hasWorkspace
        ? workspaceService.resolveProjectForWorkspace(st.workspacePath)
        : null;
    final wsInfo = st.hasWorkspace
        ? workspaceService.resolveWorkspaceInfo(st.workspacePath)
        : null;
    return <String, Object?>{
      'id': st.id,
      'title': st.displayTitle,
      'customTitle': st.title,
      'projectId': ownerProject?.id,
      'workspacePath': st.workspacePath,
      'worktreeBranch': wsInfo?.branch,
      'hasWorkspace': st.hasWorkspace,
      'agentId': st.agentProfileId,
      'pinned': st.pinned,
      'status': st.status.name,
      'isActive': st.id == activeSessionId,
      'entryCount': st.entriesLoaded ? st.entries.length : st.persistedEntryCount,
      'createdAt': st.createdAt?.toUtc().toIso8601String(),
      'updatedAt': st.updatedAt?.toUtc().toIso8601String(),
    };
  }
}
