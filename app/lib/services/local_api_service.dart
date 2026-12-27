import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart' show ToolCallStatus;
import 'package:flutter/foundation.dart';

import '../agents/agent_adapter.dart';
import '../agents/agent_profile.dart';
import '../agents/agent_registry.dart';
import '../infra/diagnostics_bundle.dart';
import '../infra/git_worktree_inspector.dart';
import '../infra/host_memory_governance.dart';
import '../infra/polyglot_local_api_server.dart';
import '../session/session_controller.dart';
import '../session/transcript_models.dart';
import 'app_settings.dart';
import 'workspace_service.dart';

/// User decision for a pending cross-session prompt dispatch request.
enum CrossSessionApprovalDecision {
  allowOnce,
  allowSameProject,
  allowAll,
  deny,
}

/// Interactive approval request surfaced in the Polyglot UI whenever an agent
/// (or local REST caller) attempts `polyglot_send_to_session` under a policy
/// requiring confirmation (M4.5 Phase 3).
@immutable
final class PendingCrossSessionDispatch {
  const PendingCrossSessionDispatch({
    required this.id,
    required this.targetSessionTitle,
    required this.prompt,
    required this.delegationChain,
    required this.delegationDepth,
    required this.maxDelegationDepth,
    required this.isSameProject,
    required this.willCreateSession,
    required this.createdAt,
    this.callerSessionId,
    this.callerSessionTitle,
    this.targetSessionId,
    this.targetWorkspacePath,
    this.targetProjectName,
  });

  final String id;
  final String? callerSessionId;
  final String? callerSessionTitle;
  final String? targetSessionId;
  final String targetSessionTitle;
  final String? targetWorkspacePath;
  final String? targetProjectName;
  final String prompt;
  final List<String> delegationChain;
  final int delegationDepth;
  final int maxDelegationDepth;
  final bool isSameProject;
  final bool willCreateSession;
  final DateTime createdAt;
}

/// Optional programmatic approval hook (primarily used in tests).
typedef CrossSessionApprovalHandler =
    Future<CrossSessionApprovalDecision> Function(
      PendingCrossSessionDispatch request,
    );

/// Bridges [PolyglotLocalApiServer] REST & MCP calls onto Polyglot's live
/// [WorkspaceService], [SessionManager], [AgentRegistry], and [SettingsService].
final class PolyglotLocalApiService implements PolyglotLocalApiDelegate {
  PolyglotLocalApiService({
    required this.workspaceService,
    required this.settingsService,
    required this.agentRegistry,
    required this.getSessionManager,
    this.approvalHandler,
    this.onApprovalRequested,
    this.memoryRegistry,
    this.approvalTimeout = const Duration(minutes: 5),
    String? appVersionOverride,
  }) : _appVersion = appVersionOverride ?? DiagnosticsBundleBuilder.appVersion;

  final WorkspaceService workspaceService;
  final SettingsService settingsService;
  final AgentRegistry agentRegistry;
  final SessionManager Function() getSessionManager;
  final CrossSessionApprovalHandler? approvalHandler;
  final ValueChanged<PendingCrossSessionDispatch>? onApprovalRequested;
  final HostMemoryRegistry? memoryRegistry;
  final Duration approvalTimeout;
  final String _appVersion;

  final ValueNotifier<List<PendingCrossSessionDispatch>> _pendingDispatches =
      ValueNotifier<List<PendingCrossSessionDispatch>>(
        const <PendingCrossSessionDispatch>[],
      );
  final Map<String, Completer<CrossSessionApprovalDecision>>
      _dispatchCompleters =
          <String, Completer<CrossSessionApprovalDecision>>{};
  int _dispatchCounter = 0;

  /// Live list of cross-session dispatch requests awaiting user approval.
  ValueListenable<List<PendingCrossSessionDispatch>> get pendingDispatches =>
      _pendingDispatches;

  /// Resolves a pending cross-session approval request by [dispatchId].
  void resolveDispatch(
    String dispatchId,
    CrossSessionApprovalDecision decision,
  ) {
    final completer = _dispatchCompleters.remove(dispatchId);
    _pendingDispatches.value = List<PendingCrossSessionDispatch>.unmodifiable(
      _pendingDispatches.value.where((d) => d.id != dispatchId),
    );
    if (completer != null && !completer.isCompleted) {
      completer.complete(decision);
    }
  }

  /// Denies all pending cross-session approvals and releases listeners.
  void dispose() {
    final pending = Map<String, Completer<CrossSessionApprovalDecision>>.of(
      _dispatchCompleters,
    );
    _dispatchCompleters.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) {
        completer.complete(CrossSessionApprovalDecision.deny);
      }
    }
    _pendingDispatches.value = const <PendingCrossSessionDispatch>[];
    _pendingDispatches.dispose();
  }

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
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    String? initialPrompt,
    String? reasoningEffort,
    String? callerSessionId,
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
    final cleanModelId = modelId?.trim();
    final cleanReasoningEffort = reasoningEffort?.trim();
    final cleanThought =
        (cleanReasoningEffort != null && cleanReasoningEffort.isNotEmpty)
        ? cleanReasoningEffort
        : thoughtLevel?.trim();
    final cleanModeId = modeId?.trim();
    final effectiveCallerId =
        (callerSessionId != null && callerSessionId.trim().isNotEmpty)
        ? callerSessionId.trim()
        : null;

    final controller = _sessions.createSession(
      profile: profile,
      workspacePath: effectiveWorkspace,
      executableOverride: settings.executableOverrideFor(profile.id),
      preferredModelId: (cleanModelId != null && cleanModelId.isNotEmpty)
          ? cleanModelId
          : settings.preferredModelForAgent(profile.id),
      preferredThoughtLevel: (cleanThought != null && cleanThought.isNotEmpty)
          ? cleanThought
          : settings.preferredThoughtLevelForAgent(profile.id),
      preferredModeId: (cleanModeId != null && cleanModeId.isNotEmpty)
          ? cleanModeId
          : settings.preferredModeForAgent(profile.id),
      initialTitle: (title != null && title.trim().isNotEmpty)
          ? title.trim()
          : null,
      parentSessionId: effectiveCallerId,
      select: select,
    );

    if (cleanThought != null && cleanThought.isNotEmpty) {
      final thoughtOpt = controller.state.thoughtLevelConfigOption;
      final resolvedThought = AgentAdapter.resolvePreferredThoughtLevel(
        thoughtOpt,
        cleanThought,
      );
      if (thoughtOpt != null &&
          resolvedThought != null &&
          thoughtOpt.currentValue != resolvedThought) {
        await controller.selectThoughtLevel(resolvedThought);
      }
    }

    final cleanInitialPrompt = initialPrompt?.trim();
    var dispatched = false;
    if (cleanInitialPrompt != null && cleanInitialPrompt.isNotEmpty) {
      final callerController = effectiveCallerId != null
          ? _sessions.sessionById(effectiveCallerId)
          : null;
      final callerChain =
          callerController?.activeDelegationChain ?? const <String>[];
      final nextChain = effectiveCallerId != null
          ? List<String>.unmodifiable(<String>[
              ...callerChain,
              effectiveCallerId,
            ])
          : const <String>[];
      final sourceTitle = effectiveCallerId != null
          ? (callerController?.state.displayTitle ?? effectiveCallerId)
          : null;
      unawaited(
        controller.sendPrompt(
          cleanInitialPrompt,
          sourceSessionId: effectiveCallerId,
          sourceSessionTitle: sourceTitle,
          delegationChain: nextChain,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      dispatched = true;
    }

    return LocalApiResponse.created(<String, Object?>{
      'ok': true,
      'sessionId': controller.state.id,
      'dispatched': dispatched,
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

  SessionSnapshot _readSnapshotForInspection(SessionController controller) {
    final st = controller.state;
    if (st.entriesLoaded && !st.hasMoreBefore) return st;
    final db = controller.database;
    if (db == null) { controller.ensureEntriesLoaded(); return controller.state; }
    final hadTrack = db.hasPersistedTrack(st.id);
    final loaded = db.loadSessionEntries(st.id);
    if (!hadTrack) db.releaseSessionTrack(st.id);
    return st.copyWith(entries: loaded, entriesLoaded: true, persistedEntryCount: loaded.length, totalEntryCount: loaded.length, hasMoreBefore: false, clearOldestLoadedSeq: true);
  }

  @override
  Future<LocalApiResponse> readSession({
    required String sessionId,
    int? tailTurns,
    int? fromEntry,
    int? maxEntries,
    bool includeThoughts = false,
    bool includeToolOutput = false,
    bool includePlan = true,
    bool includeDiffs = false,
    int? maxCharsPerEntry,
    String scope = 'mainline',
    String? branchId,
  }) async {
    final controller = _sessions.sessionById(sessionId);
    if (controller == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    final st = _readSnapshotForInspection(controller);
    final normalizedScope = scope.trim().toLowerCase();
    final cleanBranchId = branchId?.trim();
    final allEntries = st.entries.where((entry) {
      if (entry.detached) return false;
      switch (normalizedScope) {
        case 'all_active':
          return true;
        case 'branch':
          if (cleanBranchId != null && cleanBranchId.isNotEmpty) {
            return entry.branchId == cleanBranchId;
          }
          return entry.branchId != null;
        default:
          return entry.branchId == null;
      }
    }).toList(growable: false);

    final effectiveMaxEntries = (maxEntries ?? 80).clamp(1, 200);
    final effectiveTailTurns = (tailTurns ?? 12).clamp(1, 100);
    final effectiveMaxChars = (maxCharsPerEntry ?? 8000).clamp(256, 32000);

    // Compute 1-based turn index for every entry (incrementing on UserPromptEntry).
    final turnIndices = List<int>.filled(allEntries.length, 0);
    final turnStartOffsets = <int>[];
    var currentTurn = 0;
    for (var i = 0; i < allEntries.length; i++) {
      if (allEntries[i] is UserPromptEntry) {
        currentTurn++;
        turnStartOffsets.add(i);
      }
      turnIndices[i] = currentTurn;
    }

    int startIndex;
    if (fromEntry != null) {
      startIndex = fromEntry.clamp(0, allEntries.length);
    } else if (turnStartOffsets.length > effectiveTailTurns) {
      startIndex = turnStartOffsets[turnStartOffsets.length - effectiveTailTurns];
    } else {
      startIndex = 0;
    }

    final serializedEntries = <Map<String, Object?>>[];
    var nextIndex = startIndex;
    for (var i = startIndex; i < allEntries.length; i++) {
      nextIndex = i + 1;
      final entry = allEntries[i];
      if (!includeThoughts && entry is ThoughtEntry) continue;
      if (entry is LocalShellEntry && !entry.sharedWithAgent) continue;
      serializedEntries.add(
        _serializeTranscriptEntry(
          entry,
          index: i,
          turnIndex: turnIndices[i],
          includeToolOutput: includeToolOutput,
          maxChars: effectiveMaxChars,
        ),
      );
      if (serializedEntries.length >= effectiveMaxEntries) break;
    }

    final payload = <String, Object?>{
      'ok': true,
      'scope': normalizedScope,
      if (cleanBranchId != null && cleanBranchId.isNotEmpty)
        'branchId': cleanBranchId,
      'session': _serializeSession(
        controller,
        activeSessionId: _sessions.activeSessionId,
      ),
      'totalEntries': allEntries.length,
      'totalTurns': currentTurn,
      'returnedFromIndex': startIndex,
      'nextEntryIndex': nextIndex,
      'hasMore': nextIndex < allEntries.length,
      'entries': serializedEntries,
    };

    if (includePlan) {
      payload['plan'] = st.plan
          .map(
            (p) => <String, Object?>{
              'content': p.content,
              'status': p.status,
              if (p.priority != null) 'priority': p.priority,
            },
          )
          .toList(growable: false);
    }
    if (includeDiffs) {
      payload['diffs'] = st.allDiffs
          .map(
            (d) => <String, Object?>{
              'id': d.id,
              'path': d.path,
              'displayPath': d.displayPath,
              'addedLines': d.addedLines,
              'removedLines': d.removedLines,
              'status': d.status.name,
            },
          )
          .toList(growable: false);
    }
    return LocalApiResponse.ok(payload);
  }

  @override
  Future<LocalApiResponse> searchSessions({
    required String query,
    String? projectId,
    int? limit,
    String scope = 'mainline',
    String? branchId,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Search query cannot be empty.',
      );
    }
    final effectiveLimit = (limit ?? 20).clamp(1, 100);
    final projectFilter = (projectId != null && projectId.trim().isNotEmpty)
        ? projectId.trim()
        : null;

    // Over-fetch slightly when filtering by projectId so we still fill limit.
    final rawHits = _sessions.searchSessions(
      trimmed,
      limit: projectFilter != null
          ? (effectiveLimit * 3).clamp(effectiveLimit, 150)
          : effectiveLimit,
      scope: scope,
      branchId: branchId,
    );

    final serializedHits = <Map<String, Object?>>[];
    for (final hit in rawHits) {
      final controller = _sessions.sessionById(hit.sessionId);
      final wsPath = controller?.state.workspacePath ?? '';
      final ownerProject = wsPath.isNotEmpty
          ? workspaceService.resolveProjectForWorkspace(wsPath)
          : null;
      if (projectFilter != null && ownerProject?.id != projectFilter) {
        continue;
      }
      serializedHits.add(<String, Object?>{
        'sessionId': hit.sessionId,
        'sessionTitle': hit.sessionTitle,
        'projectId': ownerProject?.id,
        'projectName': ownerProject?.displayName,
        'workspacePath': wsPath,
        'activeAgentId': hit.activeAgentId,
        'entryId': hit.entryId,
        'snippet': hit.snippet,
        'matchCount': hit.matchCount,
        'updatedAt': controller?.state.updatedAt?.toUtc().toIso8601String(),
      });
      if (serializedHits.length >= effectiveLimit) break;
    }

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'query': trimmed,
      'projectId': ?projectFilter,
      'totalHits': serializedHits.length,
      'hits': serializedHits,
    });
  }

  @override
  Future<LocalApiResponse> readSessionDiffs({
    required String sessionId,
    bool includeContent = false,
    int? maxCharsPerDiff,
  }) async {
    final controller = _sessions.sessionById(sessionId);
    if (controller == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    final st = _readSnapshotForInspection(controller);
    final effectiveMaxChars = (maxCharsPerDiff ?? 6000).clamp(256, 24000);

    final diffs = st.allDiffs.map((d) {
      final map = <String, Object?>{
        'id': d.id,
        'toolCallId': d.toolCallId,
        'path': d.path,
        'displayPath': d.displayPath,
        'addedLines': d.addedLines,
        'removedLines': d.removedLines,
        'status': d.status.name,
      };
      if (includeContent) {
        final (oldText, oldTrunc) = _truncate(d.oldText ?? '', effectiveMaxChars);
        final (newText, newTrunc) = _truncate(d.newText, effectiveMaxChars);
        map['oldText'] = d.oldText == null ? null : oldText;
        map['newText'] = newText;
        if (oldTrunc || newTrunc) {
          map['truncated'] = true;
        }
      }
      return map;
    }).toList(growable: false);

    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'sessionId': st.id,
      'sessionTitle': st.displayTitle,
      'workspacePath': st.workspacePath,
      'diffCount': diffs.length,
      'diffs': diffs,
    });
  }

  @override
  Future<LocalApiResponse> sendToSession({
    String? sessionId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    required String prompt,
    String? callerSessionId,
    bool waitForTurn = false,
    int? timeoutSec,
    bool queueIfBusy = true,
    bool select = false,
  }) async {
    final settings = settingsService.settings;
    if (!settings.crossSessionSendEnabled) {
      return LocalApiResponse(
        statusCode: HttpStatus.forbidden,
        body: const <String, Object?>{
          'ok': false,
          'code': 'disabled',
          'error':
              'Cross-session prompt dispatch is disabled in Settings → Workspace.',
        },
      );
    }

    final trimmedPrompt = prompt.trim();
    if (trimmedPrompt.isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Prompt cannot be empty.',
      );
    }

    final effectiveCallerId =
        (callerSessionId != null && callerSessionId.trim().isNotEmpty)
        ? callerSessionId.trim()
        : null;
    final callerController = effectiveCallerId != null
        ? _sessions.sessionById(effectiveCallerId)
        : null;

    final trimmedTargetId =
        (sessionId != null && sessionId.trim().isNotEmpty)
        ? sessionId.trim()
        : null;
    final willCreateSession = trimmedTargetId == null;

    SessionController? existingTarget;
    String plannedTargetWorkspace = '';
    String plannedTargetTitle = '';
    AgentProfile? plannedAgentProfile;

    if (!willCreateSession) {
      existingTarget = _sessions.sessionById(trimmedTargetId);
      if (existingTarget == null) {
        return LocalApiResponse.error(
          HttpStatus.notFound,
          'Session not found: $trimmedTargetId',
        );
      }
      if (effectiveCallerId != null && effectiveCallerId == trimmedTargetId) {
        return LocalApiResponse(
          statusCode: HttpStatus.badRequest,
          body: const <String, Object?>{
            'ok': false,
            'code': 'self_dispatch',
            'error': 'Cannot send a cross-session message to the same session.',
          },
        );
      }
      plannedTargetWorkspace = existingTarget.state.workspacePath;
      plannedTargetTitle = existingTarget.state.displayTitle;
    } else {
      if (workspacePath != null && workspacePath.trim().isNotEmpty) {
        final normalized = WorkspaceService.normalizePath(workspacePath);
        if (!await workspaceService.exists(normalized)) {
          return LocalApiResponse.error(
            HttpStatus.notFound,
            'Workspace folder does not exist: $normalized',
          );
        }
        plannedTargetWorkspace = normalized;
      } else if (projectId != null && projectId.trim().isNotEmpty) {
        final project = workspaceService.findProjectById(projectId.trim());
        if (project == null) {
          return LocalApiResponse.error(
            HttpStatus.notFound,
            'Project not found: $projectId',
          );
        }
        plannedTargetWorkspace = project.rootPath;
      }
      plannedAgentProfile = _resolveAgentProfile(agentId);
      if (plannedAgentProfile == null) {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Unknown agentId: $agentId',
        );
      }
      plannedTargetTitle = (title != null && title.trim().isNotEmpty)
          ? title.trim()
          : (plannedTargetWorkspace.isNotEmpty
                ? workspaceService
                          .resolveProjectForWorkspace(plannedTargetWorkspace)
                          ?.displayName ??
                      'New session'
                : 'New session');
    }

    // 1. Cycle detection & recursion depth guardrail (always enforced).
    final callerChain =
        callerController?.activeDelegationChain ?? const <String>[];
    final nextChain = List<String>.unmodifiable(<String>[
      ...callerChain,
      ?effectiveCallerId,
    ]);
    final nextDepth = nextChain.isNotEmpty ? nextChain.length : 1;
    final maxDepth = settings.crossSessionMaxDepth;

    if (trimmedTargetId != null && nextChain.contains(trimmedTargetId)) {
      final cyclePath = <String>[...nextChain, trimmedTargetId];
      return LocalApiResponse(
        statusCode: HttpStatus.conflict,
        body: <String, Object?>{
          'ok': false,
          'code': 'cycle_detected',
          'delegationChain': cyclePath,
          'error':
              'Cross-session cycle detected (${cyclePath.join(' -> ')}). Dispatch blocked to prevent runaway loops.',
        },
      );
    }

    if (nextDepth > maxDepth) {
      return LocalApiResponse(
        statusCode: HttpStatus.conflict,
        body: <String, Object?>{
          'ok': false,
          'code': 'max_depth_exceeded',
          'delegationDepth': nextDepth,
          'maxDelegationDepth': maxDepth,
          'delegationChain': nextChain,
          'error':
              'Maximum cross-session delegation depth ($maxDepth) exceeded (depth $nextDepth).',
        },
      );
    }

    // 2. Check busy state before requesting approval if queueIfBusy is false.
    if (existingTarget != null &&
        existingTarget.state.isBusy &&
        !queueIfBusy) {
      return LocalApiResponse(
        statusCode: HttpStatus.conflict,
        body: const <String, Object?>{
          'ok': false,
          'code': 'target_busy',
          'error':
              'Target session is currently busy (pass queueIfBusy=true to enqueue).',
        },
      );
    }

    // 3. Evaluate explicit user approval policy.
    final callerProject =
        (callerController != null && callerController.state.hasWorkspace)
        ? workspaceService.resolveProjectForWorkspace(
            callerController.state.workspacePath,
          )
        : null;
    final targetProject = plannedTargetWorkspace.isNotEmpty
        ? workspaceService.resolveProjectForWorkspace(plannedTargetWorkspace)
        : null;
    final isSameProject =
        effectiveCallerId != null &&
        callerProject != null &&
        targetProject != null &&
        callerProject.id == targetProject.id;

    final policy = settings.crossSessionSendPolicy;
    final autoAllowed =
        policy == CrossSessionSendPolicy.allowAll ||
        (policy == CrossSessionSendPolicy.sameProjectAuto && isSameProject);

    if (!autoAllowed) {
      final request = PendingCrossSessionDispatch(
        id: 'dispatch-${DateTime.now().microsecondsSinceEpoch}-${++_dispatchCounter}',
        callerSessionId: effectiveCallerId,
        callerSessionTitle: callerController?.state.displayTitle,
        targetSessionId: trimmedTargetId,
        targetSessionTitle: plannedTargetTitle,
        targetWorkspacePath: plannedTargetWorkspace.isNotEmpty
            ? plannedTargetWorkspace
            : null,
        targetProjectName: targetProject?.displayName,
        prompt: trimmedPrompt,
        delegationChain: nextChain,
        delegationDepth: nextDepth,
        maxDelegationDepth: maxDepth,
        isSameProject: isSameProject,
        willCreateSession: willCreateSession,
        createdAt: DateTime.now(),
      );

      final decision = await _requestCrossSessionApproval(request);
      if (decision == null) {
        return LocalApiResponse(
          statusCode: HttpStatus.forbidden,
          body: const <String, Object?>{
            'ok': false,
            'code': 'approval_required',
            'error':
                'Cross-session dispatch requires user approval, but no approval UI is active.',
          },
        );
      }
      switch (decision) {
        case CrossSessionApprovalDecision.deny:
          return LocalApiResponse(
            statusCode: HttpStatus.forbidden,
            body: const <String, Object?>{
              'ok': false,
              'denied': true,
              'code': 'denied',
              'error': 'Cross-session dispatch was denied by the user.',
            },
          );
        case CrossSessionApprovalDecision.allowSameProject:
          await settingsService.setCrossSessionSendPolicy(
            CrossSessionSendPolicy.sameProjectAuto,
          );
        case CrossSessionApprovalDecision.allowAll:
          await settingsService.setCrossSessionSendPolicy(
            CrossSessionSendPolicy.allowAll,
          );
        case CrossSessionApprovalDecision.allowOnce:
          break;
      }
    }

    // 4. Resolve or create the target session (only after approval passes).
    late final SessionController targetController;
    if (willCreateSession) {
      final profile = plannedAgentProfile!;
      if (plannedTargetWorkspace.isNotEmpty) {
        try {
          await workspaceService.addProjectFolder(
            plannedTargetWorkspace,
            selectActive: select,
          );
        } on WorkspaceFolderException catch (err) {
          return LocalApiResponse.error(err.statusCode, err.message);
        }
      }
      targetController = _sessions.createSession(
        profile: profile,
        workspacePath: plannedTargetWorkspace,
        executableOverride: settings.executableOverrideFor(profile.id),
        preferredModelId: settings.preferredModelForAgent(profile.id),
        preferredThoughtLevel: settings.preferredThoughtLevelForAgent(
          profile.id,
        ),
        preferredModeId: settings.preferredModeForAgent(profile.id),
        initialTitle: (title != null && title.trim().isNotEmpty)
            ? title.trim()
            : null,
        parentSessionId: effectiveCallerId,
        select: select,
      );
    } else {
      final refreshedTarget = _sessions.sessionById(trimmedTargetId);
      if (refreshedTarget == null) {
        return LocalApiResponse.error(
          HttpStatus.notFound,
          'Target session was closed before dispatch: $trimmedTargetId',
        );
      }
      targetController = refreshedTarget;
      if (select) {
        _sessions.selectSession(targetController.state.id);
      }
    }

    final sourceTitle =
        callerController?.state.displayTitle ??
        (effectiveCallerId ?? 'Local API');
    targetController.ensureEntriesLoaded();
    final entriesBefore = targetController.state.entries.length;
    final clampedTimeoutSec = (timeoutSec ?? 120).clamp(5, 600);

    // 5. Dispatch or enqueue with full provenance & delegation chain.
    if (targetController.state.isBusy) {
      if (!queueIfBusy) {
        return LocalApiResponse(
          statusCode: HttpStatus.conflict,
          body: const <String, Object?>{
            'ok': false,
            'code': 'target_busy',
            'error': 'Target session became busy before dispatch.',
          },
        );
      }
      final queuedItem = targetController.enqueuePrompt(
        trimmedPrompt,
        sourceSessionId: effectiveCallerId,
        sourceSessionTitle: sourceTitle,
        delegationChain: nextChain,
      );
      if (queuedItem == null) {
        return LocalApiResponse.error(
          HttpStatus.internalServerError,
          'Failed to enqueue prompt in target session.',
        );
      }
      if (!waitForTurn) {
        return LocalApiResponse(
          statusCode: HttpStatus.accepted,
          body: <String, Object?>{
            'ok': true,
            'dispatched': true,
            'queued': true,
            'queuedItemId': queuedItem.id,
            'completed': false,
            'timedOut': false,
            'createdSession': willCreateSession,
            'delegationDepth': nextDepth,
            'delegationChain': nextChain,
            'session': _serializeSession(
              targetController,
              activeSessionId: _sessions.activeSessionId,
            ),
          },
        );
      }

      final settled = await _waitForQueuedItemCompletion(
        targetController,
        queuedItem.id,
        timeout: Duration(seconds: clampedTimeoutSec),
      );
      return LocalApiResponse.ok(
        _buildDispatchResultPayload(
          targetController,
          queued: true,
          completed: settled,
          timedOut: !settled,
          createdSession: willCreateSession,
          delegationDepth: nextDepth,
          delegationChain: nextChain,
          entriesBefore: entriesBefore,
        ),
      );
    }

    final turnFuture = targetController.sendPrompt(
      trimmedPrompt,
      sourceSessionId: effectiveCallerId,
      sourceSessionTitle: sourceTitle,
      delegationChain: nextChain,
    );

    if (!waitForTurn) {
      unawaited(turnFuture);
      await Future<void>.delayed(Duration.zero);
      return LocalApiResponse(
        statusCode: HttpStatus.accepted,
        body: <String, Object?>{
          'ok': true,
          'dispatched': true,
          'queued': false,
          'completed': false,
          'timedOut': false,
          'createdSession': willCreateSession,
          'delegationDepth': nextDepth,
          'delegationChain': nextChain,
          'session': _serializeSession(
            targetController,
            activeSessionId: _sessions.activeSessionId,
          ),
        },
      );
    }

    var timedOut = false;
    try {
      await turnFuture.timeout(Duration(seconds: clampedTimeoutSec));
    } on TimeoutException {
      timedOut = true;
    }

    return LocalApiResponse.ok(
      _buildDispatchResultPayload(
        targetController,
        queued: false,
        completed: !timedOut,
        timedOut: timedOut,
        createdSession: willCreateSession,
        delegationDepth: nextDepth,
        delegationChain: nextChain,
        entriesBefore: entriesBefore,
      ),
    );
  }

  Future<CrossSessionApprovalDecision?> _requestCrossSessionApproval(
    PendingCrossSessionDispatch request,
  ) async {
    if (approvalHandler != null) {
      return approvalHandler!(request);
    }
    // ignore: invalid_use_of_protected_member
    if (!_pendingDispatches.hasListeners) {
      return null;
    }
    final completer = Completer<CrossSessionApprovalDecision>();
    _dispatchCompleters[request.id] = completer;
    _pendingDispatches.value = List<PendingCrossSessionDispatch>.unmodifiable(
      <PendingCrossSessionDispatch>[..._pendingDispatches.value, request],
    );
    onApprovalRequested?.call(request);
    try {
      return await completer.future.timeout(approvalTimeout);
    } on TimeoutException {
      resolveDispatch(request.id, CrossSessionApprovalDecision.deny);
      return CrossSessionApprovalDecision.deny;
    }
  }

  Future<bool> _waitForQueuedItemCompletion(
    SessionController controller,
    String queuedItemId, {
    required Duration timeout,
  }) async {
    final completer = Completer<bool>();
    void check() {
      if (completer.isCompleted) return;
      final stillQueued = controller.state.queuedPrompts.any(
        (q) => q.id == queuedItemId,
      );
      if (!stillQueued && !controller.state.isBusy) {
        completer.complete(true);
      }
    }

    controller.addListener(check);
    check();
    try {
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      return false;
    } finally {
      controller.removeListener(check);
    }
  }

  Map<String, Object?> _buildDispatchResultPayload(
    SessionController targetController, {
    required bool queued,
    required bool completed,
    required bool timedOut,
    required bool createdSession,
    required int delegationDepth,
    required List<String> delegationChain,
    required int entriesBefore,
  }) {
    final st = targetController.state;
    String? assistantReply;
    var replyTruncated = false;
    if (completed) {
      for (var i = st.entries.length - 1; i >= entriesBefore; i--) {
        final entry = st.entries[i];
        if (entry is AssistantMessageEntry && entry.text.trim().isNotEmpty) {
          final (text, truncated) = _truncate(entry.text.trim(), 8000);
          assistantReply = text;
          replyTruncated = truncated;
          break;
        }
      }
    }
    return <String, Object?>{
      'ok': true,
      'dispatched': true,
      'queued': queued,
      'completed': completed,
      'timedOut': timedOut,
      'createdSession': createdSession,
      'delegationDepth': delegationDepth,
      'delegationChain': delegationChain,
      'session': _serializeSession(
        targetController,
        activeSessionId: _sessions.activeSessionId,
      ),
      'assistantReply': ?assistantReply,
      if (replyTruncated) 'assistantReplyTruncated': true,
      if (completed && st.error != null) 'sessionError': st.error!.message,
      'diffCount': st.allDiffs.length,
    };
  }

  static (String, bool) _truncate(String text, int maxChars) {
    if (text.length <= maxChars) return (text, false);
    return ('${text.substring(0, maxChars)}\n…[truncated]', true);
  }

  Map<String, Object?> _serializeTranscriptEntry(
    TranscriptEntry entry, {
    required int index,
    required int turnIndex,
    required bool includeToolOutput,
    required int maxChars,
  }) {
    final base = <String, Object?>{
      'index': index,
      'turnIndex': turnIndex,
      'id': entry.id,
      'timestamp': entry.timestamp.toUtc().toIso8601String(),
    };
    switch (entry) {
      case UserPromptEntry():
        final (text, truncated) = _truncate(entry.text, maxChars);
        return <String, Object?>{
          ...base,
          'type': 'user_prompt',
          'text': text,
          if (truncated) 'truncated': true,
          if (entry.attachments.isNotEmpty)
            'attachments': entry.attachments
                .map((a) => a.toJson())
                .toList(growable: false),
          if (entry.isSteered) 'isSteered': true,
          if (entry.sourceSessionId != null)
            'sourceSessionId': entry.sourceSessionId,
          if (entry.sourceSessionTitle != null)
            'sourceSessionTitle': entry.sourceSessionTitle,
          if (entry.delegationDepth != null)
            'delegationDepth': entry.delegationDepth,
        };
      case AssistantMessageEntry():
        final (text, truncated) = _truncate(entry.text, maxChars);
        return <String, Object?>{
          ...base,
          'type': 'assistant_message',
          'text': text,
          if (truncated) 'truncated': true,
          if (entry.isStreaming) 'isStreaming': true,
          if (entry.agentId != null) 'agentId': entry.agentId,
          if (entry.modelLabel != null) 'modelLabel': entry.modelLabel,
        };
      case ThoughtEntry():
        final (text, truncated) = _truncate(entry.text, maxChars);
        return <String, Object?>{
          ...base,
          'type': 'thought',
          'text': text,
          if (truncated) 'truncated': true,
          if (entry.agentId != null) 'agentId': entry.agentId,
        };
      case ProviderHandoffEntry():
        return <String, Object?>{
          ...base,
          'type': 'provider_handoff',
          'fromAgentId': entry.fromAgentId,
          'toAgentId': entry.toAgentId,
          'toAgentName': entry.toAgentName,
          if (entry.toModelLabel != null) 'toModelLabel': entry.toModelLabel,
          if (entry.summaryNote != null) 'summaryNote': entry.summaryNote,
        };
      case CompactionEntry():
        return <String, Object?>{
          ...base,
          'type': 'compaction',
          'status': entry.status.wireValue,
          'trigger': entry.trigger.wireValue,
          if (entry.summary != null) 'summary': entry.summary,
          if (entry.tokensBefore != null) 'tokensBefore': entry.tokensBefore,
          if (entry.tokensAfter != null) 'tokensAfter': entry.tokensAfter,
          if (entry.error != null) 'error': entry.error,
        };
      case LocalShellEntry():
        final map = <String, Object?>{
          ...base,
          'type': 'local_shell',
          'command': entry.command,
          'workingDirectory': entry.workingDirectory,
          'exitCode': entry.exitCode,
          'sharedWithAgent': entry.sharedWithAgent,
        };
        if (includeToolOutput && entry.combinedOutput.isNotEmpty) {
          final (out, truncated) = _truncate(entry.combinedOutput, maxChars);
          map['output'] = out;
          if (truncated) map['outputTruncated'] = true;
        }
        return map;
      case ToolCallEntry():
        final map = <String, Object?>{
          ...base,
          'type': 'tool_call',
          'toolCallId': entry.toolCallId,
          'title': entry.title,
          'status': entry.status.name,
          if (entry.kind != null) 'kind': entry.kind,
          if (entry.agentId != null) 'agentId': entry.agentId,
          if (entry.commandPreview != null) 'command': entry.commandPreview,
          if (entry.hasDiff)
            'diffFiles': entry.diffs.map((d) => d.path).toList(growable: false),
        };
        if (includeToolOutput && entry.rawOutput != null) {
          final (out, truncated) = _truncate(
            entry.rawOutput.toString(),
            maxChars,
          );
          map['output'] = out;
          if (truncated) map['truncated'] = true;
        }
        return map;
    }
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

  @override
  Future<LocalApiResponse> branchFanout({
    required String sessionId,
    required String prompt,
    required List<Map<String, Object?>> targets,
    String? anchorEntryId,
    bool? autoLand,
    String? returnPolicy,
    int fanoutDepth = 0,
    bool waitForCompletion = false,
    int? timeoutSec,
  }) async {
    final settings = settingsService.settings;
    if (!settings.agentAutonomousBranchingEnabled) {
      return LocalApiResponse.error(
        HttpStatus.forbidden,
        'autonomous_branching_disabled: autonomous side-branch fan-out is disabled in Polyglot Settings.',
      );
    }
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Session "$sessionId" not found.',
      );
    }
    final configuredIds = agentRegistry.adapters
        .map((a) => a.profile.id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    final specs = <BranchTargetSpec>[];
    for (final raw in targets) {
      final aid = (raw['agentProfileId'] ?? raw['agentId']) as String?;
      if (aid == null || aid.trim().isEmpty) continue;
      final cleanId = aid.trim();
      if (configuredIds.isNotEmpty && !configuredIds.contains(cleanId)) {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Unknown or unconfigured agentProfileId "$cleanId". Available agents: ${configuredIds.join(', ')}.',
        );
      }
      Map<String, String>? configOverrides;
      if (raw['configOverrides'] is Map) {
        final rawCfg = raw['configOverrides']! as Map;
        final parsed = <String, String>{};
        for (final entry in rawCfg.entries) {
          final k = entry.key?.toString().trim() ?? '';
          final v = entry.value?.toString().trim() ?? '';
          if (k.isNotEmpty && v.isNotEmpty) parsed[k] = v;
        }
        if (parsed.isNotEmpty) configOverrides = parsed;
      }
      specs.add(
        BranchTargetSpec(
          agentProfileId: cleanId,
          title: raw['title'] as String?,
          worktreePath: raw['worktreePath'] as String?,
          bypassPermissions: raw['bypassPermissions'] == true,
          configOverrides: configOverrides,
        ),
      );
    }
    if (specs.isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'targets must contain at least one valid agentProfileId.',
      );
    }
    if (specs.length > kMaxBroadcastTargets) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'max_fanout_targets_exceeded: at most $kMaxBroadcastTargets targets are permitted per polyglot_branch_fanout call.',
      );
    }
    final parsedPolicy = BranchReturnPolicy.tryFromWire(returnPolicy);
    final effectivePolicy = parsedPolicy ??
        (autoLand != null
            ? (autoLand
                  ? BranchReturnPolicy.direct
                  : BranchReturnPolicy.manual)
            : settings.defaultBranchReturnPolicy);
    final effectiveAutoLand =
        autoLand ?? (effectivePolicy == BranchReturnPolicy.direct);

    try {
      final branches = await controller.broadcastPrompt(
        prompt: prompt,
        targets: specs,
        anchorEntryId: anchorEntryId,
        autoLand: effectiveAutoLand,
        returnPolicy: effectivePolicy,
        fanoutDepth: fanoutDepth,
      );
      var timedOut = false;
      if (waitForCompletion && branches.isNotEmpty) {
        final targetIds = branches.map((b) => b.branchId).toSet();
        final effectiveTimeoutSec = (timeoutSec ?? 120).clamp(5, 300);
        timedOut = await waitForBranchesSettled(
          controller,
          targetIds,
          Duration(seconds: effectiveTimeoutSec),
        );
      }
      final latestMap = <String, SideBranch>{
        for (final b in controller.state.sideBranches) b.branchId: b,
      };
      final projectedBranches = branches
          .map((b) {
            final latest = latestMap[b.branchId] ?? b;
            final map = latest.toJson();
            if (waitForCompletion) {
              final replies = controller.state.entries
                  .whereType<AssistantMessageEntry>()
                  .where((e) => !e.detached && e.branchId == latest.branchId)
                  .toList(growable: false);
              String? previewText;
              if (replies.isNotEmpty) {
                previewText = replies.last.text.trim();
              } else if (latest.summaryEntryId != null &&
                  latest.summaryEntryId!.isNotEmpty) {
                final summaryEntry = controller.state.entries
                    .whereType<AssistantMessageEntry>()
                    .where(
                      (e) => !e.detached && e.id == latest.summaryEntryId,
                    )
                    .firstOrNull;
                previewText = summaryEntry?.text.trim();
              }
              if (previewText != null && previewText.isNotEmpty) {
                map['latestReplyPreview'] = previewText.length > 500
                    ? '${previewText.substring(0, 500)}…'
                    : previewText;
              }
            }
            return map;
          })
          .toList(growable: false);
      return LocalApiResponse.ok(<String, Object?>{
        'ok': true,
        'sessionId': sessionId,
        'mainlineEpoch': controller.state.mainlineEpoch,
        'returnPolicy': effectivePolicy.wireValue,
        if (waitForCompletion) 'waitedForCompletion': true,
        if (timedOut) 'timedOut': true,
        'branches': projectedBranches,
      });
    } on StateError catch (err) {
      return LocalApiResponse.error(HttpStatus.conflict, err.message);
    } catch (err) {
      return LocalApiResponse.error(HttpStatus.internalServerError, '$err');
    }
  }

  /// Waits until every branch in [branchIds] has appeared in [controller.state]
  /// and finished streaming/running (or transitioned to `landed`/`detached`),
  /// returning `true` only on timeout.
  @visibleForTesting
  Future<bool> waitForBranchesSettled(
    SessionController controller,
    Set<String> branchIds,
    Duration timeout,
  ) async {
    bool allSettled() {
      final st = controller.state;
      for (final bid in branchIds) {
        final branch = st.sideBranches
            .where((b) => b.branchId == bid)
            .firstOrNull;
        // `broadcastPrompt` may return before the async `session.delta`
        // (`side_branches_replace`) populates `controller.state.sideBranches`.
        // Treat an unseen branch as still in flight rather than settled.
        if (branch == null) return false;
        if (branch.status != SideBranchStatus.active) continue;
        if (branch.turnStatus == BranchTurnStatus.running) return false;
        final branchEntries = st.entries
            .where((e) => !e.detached && e.branchId == bid)
            .toList(growable: false);
        final anyStreaming = branchEntries.any(
          (e) =>
              (e is AssistantMessageEntry && e.isStreaming) ||
              (e is ThoughtEntry && !e.isCompleted) ||
              (e is ToolCallEntry &&
                  (e.status == ToolCallStatus.pending ||
                      e.status == ToolCallStatus.inProgress)),
        );
        if (anyStreaming) return false;
        if (branch.turnStatus == null &&
            !branchEntries.any((e) => e is AssistantMessageEntry)) {
          return false;
        }
      }
      return true;
    }

    if (allSettled()) return false;
    final completer = Completer<bool>();
    late final VoidCallback listener;
    listener = () {
      if (!completer.isCompleted && allSettled()) {
        completer.complete(false);
      }
    };
    controller.addListener(listener);
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.complete(true);
      }
    });
    try {
      return await completer.future;
    } finally {
      timer.cancel();
      controller.removeListener(listener);
    }
  }

  @override
  Future<LocalApiResponse> branchReturn({
    required String sessionId,
    required String branchId,
    String? summary,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String? landedBy,
  }) async {
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Session "$sessionId" not found.',
      );
    }
    final outcome = await controller.landBranch(
      branchId: branchId,
      summaryText: summary,
      disposeUpstream: disposeUpstream,
      switchAdopted: switchAdopted,
      landedBy: BranchLandedBy.tryFromWire(landedBy) ?? BranchLandedBy.agent,
    );
    if (outcome == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Active side branch "$branchId" not found in session "$sessionId".',
      );
    }
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'sessionId': sessionId,
      'branchId': outcome.branchId,
      'summaryEntryId': outcome.summaryEntryId,
      'directInserted': outcome.directInserted,
      'disposedUpstream': outcome.disposedUpstream,
      if (outcome.disposalDeferred) 'disposalDeferred': true,
      'replacedExisting': outcome.replacedExisting,
      if (outcome.mainlineEpoch != null) 'mainlineEpoch': outcome.mainlineEpoch,
      if (outcome.mergeGroupId != null && outcome.mergeGroupId!.isNotEmpty)
        'mergeGroupId': outcome.mergeGroupId,
      if (outcome.summarized) 'summarized': true,
    });
  }

  @override
  Future<LocalApiResponse> branchPeek({
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) async {
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      return LocalApiResponse.error(
        HttpStatus.notFound,
        'Session "$sessionId" not found.',
      );
    }
    final result = await controller.peekBranch(
      branchId: branchId,
      sinceEntryId: sinceEntryId,
      includeSiblingSummaries: includeSiblingSummaries,
      readBranchId: readBranchId,
    );
    Map<String, Object?> projectEntry(TranscriptEntry e) => <String, Object?>{
      'id': e.id,
      'timestamp': e.timestamp.toUtc().toIso8601String(),
      'type': e.runtimeType.toString(),
      if (e.branchId != null) 'branchId': e.branchId,
      if (e is UserPromptEntry) 'text': e.text,
      if (e is AssistantMessageEntry) ...<String, Object?>{
        'text': e.text,
        'isStreaming': e.isStreaming,
        if (e.agentId != null) 'agentId': e.agentId,
        if (e.summaryOfBranchId != null)
          'summaryOfBranchId': e.summaryOfBranchId,
        if (e.landedBy != null) 'landedBy': e.landedBy!.wireValue,
      },
      if (e is ToolCallEntry) ...<String, Object?>{
        'toolCallId': e.toolCallId,
        'title': e.title,
        if (e.kind != null) 'kind': e.kind,
        'status': e.status.name,
        if (e.diffs.isNotEmpty)
          'diffFiles': e.diffs.map((d) => d.path).toList(growable: false),
      },
    };
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'sessionId': sessionId,
      'mainlineEpoch': result.mainlineEpoch,
      'mainlineDelta': result.mainlineDelta
          .map(projectEntry)
          .toList(growable: false),
      'siblingSummaries': result.siblingSummaries
          .map((SideBranchSummaryIndex s) => s.toJson())
          .toList(growable: false),
      if (result.peerEntries.isNotEmpty)
        'peerEntries': result.peerEntries
            .map(projectEntry)
            .toList(growable: false),
    });
  }

  @override
  Future<LocalApiResponse> setChainOfThoughtVisibility({bool? visible}) async {
    final previous = settingsService.settings.showChainOfThought;
    if (visible == null) {
      return LocalApiResponse.ok(<String, Object?>{
        'ok': true,
        'showChainOfThought': previous,
        'previous': previous,
        'changed': false,
      });
    }
    if (visible != previous) {
      await settingsService.setShowChainOfThought(visible);
    }
    final current = settingsService.settings.showChainOfThought;
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'showChainOfThought': current,
      'previous': previous,
      'changed': current != previous,
    });
  }

  @override
  Map<String, Object?> healthMemoryMetrics() {
    final base = _sessions.memoryTelemetrySnapshot();
    final reg = memoryRegistry;
    if (reg == null) return base;
    return <String, Object?>{...base, 'participants': reg.toHealthJson(), 'budgetViolations': reg.findBudgetViolations()};
  }

  @override
  Future<LocalApiResponse> reapIdleSessions({
    bool includeActive = false,
    bool unloadCold = true,
    bool forceEligibleNow = true,
  }) async {
    final report = await _sessions.reapIdleSessions(
      includeActive: includeActive,
      unloadCold: unloadCold,
      forceEligibleNow: forceEligibleNow,
    );
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      ...report.toJson(),
    });
  }
}
