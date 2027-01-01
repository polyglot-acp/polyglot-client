import 'dart:io';

import 'package:acp/acp.dart';

import '../../agents/agent_registry.dart';
import '../../session/session_controller.dart';
import '../../session/transcript_models.dart';
import '../workspace_service.dart';

/// Stateless Desktop Host inventory, session, project, and agent wire
/// serialization helpers aligned with `polyglot-server/internal/protocol/models.go`
/// (`ADR 0010` acyclic decomposition of `RelayHostHandler`).
///
/// All methods accept explicit inputs and never reference `RelayHostHandler`
/// so the `relay_host_handler.dart -> relay_host_serialization.dart` edge stays
/// strictly one-way and acyclic.
abstract final class RelayHostSerialization {
  /// Detects the canonical short shell name advertised in `shell.highlight`
  /// responses (`powershell`/`cmd` on Windows, `zsh`/`bash`/`fish`/`sh` on
  /// POSIX). Optional [isWindows] and [environment] overrides exist for
  /// deterministic cross-platform unit tests.
  static String detectLocalShellName({
    bool? isWindows,
    Map<String, String>? environment,
  }) {
    final env = environment ?? Platform.environment;
    if (isWindows ?? Platform.isWindows) {
      final comspec = (env['COMSPEC'] ?? 'cmd.exe').toLowerCase();
      return comspec.contains('powershell') || comspec.contains('pwsh')
          ? 'powershell'
          : 'cmd';
    }
    final rawShell = (env['SHELL'] ?? '/bin/sh').trim();
    if (rawShell.endsWith('zsh')) return 'zsh';
    if (rawShell.endsWith('bash')) return 'bash';
    if (rawShell.endsWith('fish')) return 'fish';
    return 'sh';
  }

  /// Serializes registered local projects and nested workspace session counts
  /// for `node.register` and `node.inventory` frames.
  static List<Map<String, Object?>> serializeLocalProjects({
    required WorkspaceService workspaceService,
    required List<SessionController> sessions,
  }) {
    return workspaceService.projects
        .map((project) {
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
            if (project.name != null) 'name': project.name,
            'displayName': project.displayName,
            if (project.gitCommonDir != null)
              'gitCommonDir': project.gitCommonDir,
            'isGitRepo': project.isGitRepo,
            'pinned': project.pinned,
            'exists': true,
            'sessionCount': totalSessions,
            'workspaces': workspaces
                .map(
                  (ws) => ws.toJson(
                    sessionCount: sessions
                        .where(
                          (s) =>
                              s.state.hasWorkspace &&
                              WorkspaceService.samePath(
                                s.state.workspacePath,
                                ws.path,
                              ),
                        )
                        .length,
                  ),
                )
                .toList(growable: false),
            'createdAtMs': project.createdAtMs,
          };
        })
        .toList(growable: false);
  }

  /// Returns a freshly sorted inventory list ordered by urgency:
  /// active session (0) > pending permission/question (1) >
  /// running/connecting (2) > pinned (3) > idle (4), breaking ties by
  /// descending `updatedAt ?? createdAt`.
  static List<SessionController> orderedSessionsForInventory({
    required Iterable<SessionController> sessions,
    required String? activeSessionId,
  }) {
    final list = List<SessionController>.of(sessions);
    list.sort((a, b) {
      final sa = a.state;
      final sb = b.state;
      int priority(SessionSnapshot s) {
        if (s.id == activeSessionId) return 0;
        if (s.pendingPermission != null || s.pendingQuestion != null) return 1;
        if (s.status == SessionStatus.running ||
            s.status == SessionStatus.connecting) {
          return 2;
        }
        if (s.pinned) return 3;
        return 4;
      }

      final pa = priority(sa);
      final pb = priority(sb);
      if (pa != pb) return pa.compareTo(pb);
      final ta =
          sa.updatedAt?.millisecondsSinceEpoch ??
          sa.createdAt?.millisecondsSinceEpoch ??
          0;
      final tb =
          sb.updatedAt?.millisecondsSinceEpoch ??
          sb.createdAt?.millisecondsSinceEpoch ??
          0;
      return tb.compareTo(ta);
    });
    return list;
  }

  /// Serializes up to [maxCount] prioritized local session headers for
  /// `node.register` and `node.inventory` frames.
  static List<Map<String, Object?>> serializeLocalSessions({
    required Iterable<SessionController> sessions,
    required String? activeSessionId,
    required String localNodeId,
    required WorkspaceService workspaceService,
    int? maxCount,
  }) {
    final ordered = orderedSessionsForInventory(
      sessions: sessions,
      activeSessionId: activeSessionId,
    );
    final slice = (maxCount != null && ordered.length > maxCount)
        ? ordered.sublist(0, maxCount)
        : ordered;
    return slice
        .map(
          (c) => serializeSession(
            c,
            activeSessionId: activeSessionId,
            localNodeId: localNodeId,
            workspaceService: workspaceService,
          ),
        )
        .toList(growable: false);
  }

  /// Serializes a single [SessionController] header into the canonical Hub
  /// Protocol v1 remote session JSON map.
  static Map<String, Object?> serializeSession(
    SessionController controller, {
    required String? activeSessionId,
    required String localNodeId,
    required WorkspaceService workspaceService,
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
      if (localNodeId.isNotEmpty) 'nodeId': localNodeId,
      'title': st.displayTitle,
      if (st.title != null && st.isTitleCustom) 'customTitle': st.title,
      if (ownerProject != null) 'projectId': ownerProject.id,
      'workspacePath': st.workspacePath,
      if (wsInfo?.branch != null) 'worktreeBranch': wsInfo!.branch,
      'hasWorkspace': st.hasWorkspace,
      'agentId': st.agentProfileId,
      'pinned': st.pinned,
      'status': st.status.name,
      'activityState': st.activityState.name,
      'isActive': st.id == activeSessionId,
      'entryCount': st.entriesLoaded
          ? st.entries.length
          : st.persistedEntryCount,
      'queuedPromptCount': st.queuedPrompts.length,
      'hasPendingPermission': st.pendingPermission != null,
      'hasPendingQuestion': st.pendingQuestion != null,
      if (st.currentModelId != null) 'currentModelId': st.currentModelId,
      if (st.currentModelLabel != null)
        'currentModelLabel': st.currentModelLabel,
      if (st.currentModeId != null) 'currentModeId': st.currentModeId,
      if (st.currentThoughtLevelLabel != null)
        'currentThoughtLevelLabel': st.currentThoughtLevelLabel,
      'mainlineEpoch': st.mainlineEpoch,
      'activeBranchCount': st.sideBranches
          .where((b) => b.status == SideBranchStatus.active)
          .length,
      if (st.createdAt != null)
        'createdAt': st.createdAt!.toUtc().toIso8601String(),
      if (st.updatedAt != null)
        'updatedAt': st.updatedAt!.toUtc().toIso8601String(),
    };
  }

  /// Serializes registered local agent profiles, probe status, subscription
  /// tier labels, and cached ACP capabilities for `node.register` and
  /// `node.inventory` frames.
  static List<Map<String, Object?>> serializeLocalAgents({
    required AgentRegistry agentRegistry,
  }) {
    return agentRegistry.adapters
        .map((adapter) {
          final detection = agentRegistry.detectionFor(adapter.profile.id);
          final cached = agentRegistry.capabilitiesFor(adapter.profile.id);
          final tierLabel = agentRegistry.tierLabelFor(adapter.profile.id);
          final configOptions = cached?.configOptions ?? const <ConfigOption>[];
          final commands = cached?.commands ?? const <AvailableCommand>[];
          final thoughtByModel =
              cached?.thoughtLevelByModel ?? const <String, ConfigOption?>{};
          final modelConfigOptions = <String, List<Map<String, Object?>>>{
            for (final entry in thoughtByModel.entries)
              entry.key: entry.value != null
                  ? <Map<String, Object?>>[entry.value!.toJson()]
                  : const <Map<String, Object?>>[],
          };
          return <String, Object?>{
            'id': adapter.profile.id,
            'name': adapter.profile.name,
            'providerKind': adapter.profile.providerKind.wireValue,
            'isBuiltIn': adapter.profile.isBuiltIn,
            'installed': detection?.installed ?? false,
            if (detection?.version != null) 'version': detection!.version,
            'authStatus': detection?.authStatus.name ?? 'unknown',
            if (tierLabel != null && tierLabel.isNotEmpty)
              'tierLabel': tierLabel,
            if (configOptions.isNotEmpty)
              'configOptions': [
                for (final opt in configOptions) opt.toJson(),
              ],
            if (commands.isNotEmpty)
              'availableCommands': [
                for (final cmd in commands) cmd.toJson(),
              ],
            if (modelConfigOptions.isNotEmpty)
              'modelConfigOptions': modelConfigOptions,
          };
        })
        .toList(growable: false);
  }
}
