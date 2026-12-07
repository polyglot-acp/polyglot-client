import 'dart:io';

import '../agents/agent_profile.dart';
import '../agents/agent_registry.dart';
import '../infra/diagnostics_bundle.dart';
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
  Future<LocalApiResponse> listFolders() async {
    final sessions = _sessions.sessions;
    final folders = <Map<String, Object?>>[];
    for (final folder in workspaceService.projectFolders) {
      final existsOnDisk = await workspaceService.exists(folder.path);
      final count = sessions
          .where(
            (s) =>
                s.state.hasWorkspace &&
                WorkspaceService.samePath(s.state.workspacePath, folder.path),
          )
          .length;
      folders.add(
        _serializeFolder(
          folder,
          existsOnDisk: existsOnDisk,
          sessionCount: count,
        ),
      );
    }
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'activeWorkspacePath': workspaceService.activeWorkspacePath,
      'folders': folders,
    });
  }

  @override
  Future<LocalApiResponse> addFolder({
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
      final count = _sessions.sessions
          .where(
            (s) =>
                s.state.hasWorkspace &&
                WorkspaceService.samePath(
                  s.state.workspacePath,
                  result.folder.path,
                ),
          )
          .length;
      final payload = <String, Object?>{
        'ok': true,
        'createdOnDisk': result.createdOnDisk,
        'alreadyRegistered': result.alreadyRegistered,
        'folder': _serializeFolder(
          result.folder,
          existsOnDisk: true,
          sessionCount: count,
        ),
      };
      return result.alreadyRegistered
          ? LocalApiResponse.ok(payload)
          : LocalApiResponse.created(payload);
    } on WorkspaceFolderException catch (err) {
      return LocalApiResponse.error(err.statusCode, err.message);
    }
  }

  @override
  Future<LocalApiResponse> updateFolder({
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
        'Project folder not found: $idOrPath',
      );
    }
    final existsOnDisk = await workspaceService.exists(updated.path);
    final count = _sessions.sessions
        .where(
          (s) =>
              s.state.hasWorkspace &&
              WorkspaceService.samePath(s.state.workspacePath, updated.path),
        )
        .length;
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'folder': _serializeFolder(
        updated,
        existsOnDisk: existsOnDisk,
        sessionCount: count,
      ),
    });
  }

  @override
  Future<LocalApiResponse> removeFolder({required String idOrPath}) async {
    final removed = await workspaceService.removeProjectFolder(idOrPath);
    if (!removed) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Project folder not found: $idOrPath',
      );
    }
    return const LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'removed': true,
    });
  }

  @override
  Future<LocalApiResponse> listSessions({
    String? folderPath,
    bool? pinned,
    int? limit,
  }) async {
    final normalizedFilter = (folderPath != null && folderPath.trim().isNotEmpty)
        ? WorkspaceService.normalizePath(folderPath)
        : null;
    final activeId = _sessions.activeSessionId;
    var list = _sessions.sessions.where((controller) {
      final st = controller.state;
      if (pinned != null && st.pinned != pinned) return false;
      if (normalizedFilter != null) {
        if (!st.hasWorkspace ||
            !WorkspaceService.samePath(st.workspacePath, normalizedFilter)) {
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
    String? folderPath,
    String? agentId,
    String? title,
    bool select = true,
    bool createFolderIfMissing = false,
  }) async {
    var effectiveWorkspace = '';
    if (folderPath != null && folderPath.trim().isNotEmpty) {
      try {
        final added = await workspaceService.addProjectFolder(
          folderPath,
          createIfMissing: createFolderIfMissing,
          selectActive: select,
        );
        effectiveWorkspace = added.folder.path;
      } on WorkspaceFolderException catch (err) {
        return LocalApiResponse.error(err.statusCode, err.message);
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
    String? folderPath,
    bool? select,
  }) async {
    final controller = _sessions.sessionById(sessionId);
    if (controller == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }

    if (folderPath != null) {
      final trimmed = folderPath.trim();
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

  Map<String, Object?> _serializeFolder(
    ProjectFolder folder, {
    required bool existsOnDisk,
    required int sessionCount,
  }) => <String, Object?>{
    'id': folder.id,
    'path': folder.path,
    'name': folder.name,
    'displayName': folder.displayName,
    'pinned': folder.pinned,
    'exists': existsOnDisk,
    'sessionCount': sessionCount,
    'createdAtMs': folder.createdAtMs,
  };

  Map<String, Object?> _serializeSession(
    SessionController controller, {
    required String? activeSessionId,
  }) {
    final st = controller.state;
    return <String, Object?>{
      'id': st.id,
      'title': st.displayTitle,
      'customTitle': st.title,
      'workspacePath': st.workspacePath,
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
