part of 'relay_host_handler.dart';

/// Bounds relayed `session.snapshot` entries to [tailLimit] and caps giant
/// tool/shell text fields so a single large session never exceeds WebSocket
/// frame limits or stalls remote clients.
void _applySnapshotWireBudget(
  Map<String, Object?> snapshotPayload, {
  required int tailLimit,
  LocalNodeIdentity? localIdentity,
}) {
  final rawEntries = snapshotPayload['entries'];
  if (rawEntries is! List) return;
  final total = rawEntries.length;
  final safeLimit = tailLimit.clamp(1, RelayHostHandler.maxSnapshotTailLimit);
  final start = total > safeLimit ? total - safeLimit : 0;
  final sliced = <Map<String, Object?>>[];
  for (var i = start; i < total; i++) {
    final item = rawEntries[i];
    if (item is Map) {
      final copy = item.map((k, v) => MapEntry(k.toString(), v));
      copy.putIfAbsent('index', () => i);
      sliced.add(_capWireEntry(copy, localIdentity: localIdentity));
    }
  }
  snapshotPayload['entries'] = sliced;
  snapshotPayload['totalEntryCount'] = total;
  snapshotPayload['hasMoreBefore'] = start > 0;
  if (sliced.isNotEmpty) {
    snapshotPayload['oldestSeq'] = start;
  }
}

/// Rewrites local-engine `sourceNodeId` values (e.g. `'desktop-ffi'`) on
/// outbound `session.delta` `child_completion` entries to this host's paired
/// Hub `nodeId` so remote viewers resolve the true host node and clickable
/// session portal instead of seeing an unroutable internal engine ID.
void _rewriteOutboundDeltaEntries(
  Map<String, Object?> deltaPayload,
  LocalNodeIdentity localIdentity,
) {
  if (!localIdentity.isPaired) return;
  final rawOps = deltaPayload['ops'];
  if (rawOps is! List || rawOps.isEmpty) return;
  List<Object?>? mutatedOps;
  for (var i = 0; i < rawOps.length; i++) {
    final item = rawOps[i];
    if (item is! Map) continue;
    final opKind = item['op'];
    if (opKind != 'entry_append' && opKind != 'entry_update') continue;
    final rawEntry = item['entry'];
    if (rawEntry is! Map || rawEntry['type'] != 'child_completion') continue;
    final source = rawEntry['sourceNodeId'] as String?;
    if (!localIdentity.isLocal(source)) continue;
    mutatedOps ??= List<Object?>.of(rawOps);
    final opCopy = item.map((k, v) => MapEntry(k.toString(), v));
    final entryCopy = rawEntry.map((k, v) => MapEntry(k.toString(), v));
    entryCopy['sourceNodeId'] = localIdentity.pairedDeviceId;
    opCopy['entry'] = entryCopy;
    mutatedOps[i] = opCopy;
  }
  if (mutatedOps != null) {
    deltaPayload['ops'] = mutatedOps;
  }
}

Map<String, Object?> _capWireEntry(
  Map<String, Object?> entry, {
  LocalNodeIdentity? localIdentity,
}) {
  Map<String, Object?>? mutated;
  Map<String, Object?> ensureCopy() =>
      mutated ??= Map<String, Object?>.of(entry);

  if (localIdentity != null &&
      localIdentity.isPaired &&
      entry['type'] == 'child_completion' &&
      localIdentity.isLocal(entry['sourceNodeId'] as String?)) {
    final copy = ensureCopy();
    copy['sourceNodeId'] = localIdentity.pairedDeviceId;
  }

  void capStringField(String key, {String? truncatedFlagKey}) {
    final val = entry[key];
    if (val is String &&
        val.length > RelayHostHandler.maxSnapshotEntryFieldChars) {
      final copy = ensureCopy();
      copy[key] =
          '${val.substring(0, RelayHostHandler.maxSnapshotEntryFieldChars)}\n… [truncated ${val.length - RelayHostHandler.maxSnapshotEntryFieldChars} chars for relay]';
      if (truncatedFlagKey != null) {
        copy[truncatedFlagKey] = true;
      }
    }
  }

  capStringField('output', truncatedFlagKey: 'outputTruncated');
  capStringField('stdout', truncatedFlagKey: 'truncated');
  capStringField('stderr', truncatedFlagKey: 'truncated');

  final rawOutput = entry['rawOutput'];
  if (rawOutput is String &&
      rawOutput.length > RelayHostHandler.maxSnapshotEntryFieldChars) {
    final copy = ensureCopy();
    copy['rawOutput'] =
        '${rawOutput.substring(0, RelayHostHandler.maxSnapshotEntryFieldChars)}\n… [truncated]';
    copy['outputTruncated'] = true;
  }

  return capWireEntryToolRawInput(mutated ?? entry, _capWireEntry);
}

String _detectLocalShellName() {
  if (Platform.isWindows) {
    final comspec = (Platform.environment['COMSPEC'] ?? 'cmd.exe')
        .toLowerCase();
    return comspec.contains('powershell') || comspec.contains('pwsh')
        ? 'powershell'
        : 'cmd';
  }
  final rawShell = (Platform.environment['SHELL'] ?? '/bin/sh').trim();
  if (rawShell.endsWith('zsh')) return 'zsh';
  if (rawShell.endsWith('bash')) return 'bash';
  if (rawShell.endsWith('fish')) return 'fish';
  return 'sh';
}

/// Inventory, session, and agent wire serialization helpers aligned with
/// `polyglot-server/internal/protocol/models.go`.
extension _RelayHostSerialization on RelayHostHandler {
  List<Map<String, Object?>> _serializeLocalProjects() {
    final sessions = getSessionManager().sessions;
    return workspaceService.projects.map((project) {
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
        if (project.gitCommonDir != null) 'gitCommonDir': project.gitCommonDir,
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
    }).toList(growable: false);
  }

  List<SessionController> _orderedSessionsForInventory(SessionManager mgr) {
    final activeId = mgr.activeSessionId;
    final list = List<SessionController>.of(mgr.sessions);
    list.sort((a, b) {
      final sa = a.state;
      final sb = b.state;
      int priority(SessionSnapshot s) {
        if (s.id == activeId) return 0;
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

  List<Map<String, Object?>> _serializeLocalSessions({int? maxCount}) {
    final mgr = getSessionManager();
    final activeId = mgr.activeSessionId;
    final ordered = _orderedSessionsForInventory(mgr);
    final slice = (maxCount != null && ordered.length > maxCount)
        ? ordered.sublist(0, maxCount)
        : ordered;
    return slice
        .map((c) => _serializeSession(c, activeSessionId: activeId))
        .toList(growable: false);
  }

  Map<String, Object?> _serializeSession(
    SessionController controller, {
    required String? activeSessionId,
  }) {
    final localNodeId = getLocalNodeId();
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

  List<Map<String, Object?>> _serializeLocalAgents() {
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
