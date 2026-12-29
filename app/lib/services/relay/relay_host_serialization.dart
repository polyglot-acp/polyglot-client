part of 'relay_host_handler.dart';

/// Bounds relayed `session.snapshot` entries to [tailLimit] and enforces the
/// UTF-8 JSON byte budget ([RelayHostHandler.maxSnapshotPayloadBytes]) so a
/// single large session never exceeds WebSocket frame limits or stalls remote
/// clients.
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
  _applyEntryListWireBudget(
    snapshotPayload,
    candidateEntries: sliced,
    totalEntryCount: total,
    hasMoreBeforeCandidates: start > 0,
  );
}

/// Applies the shared UTF-8 JSON byte budget to any chronological entry list
/// payload (`session.snapshot` or `session.entries.page`).
///
/// Entries are packed newest-to-oldest by their exact serialized UTF-8 byte
/// length while reserving headroom for the surrounding payload metadata and
/// outer `HubEnvelope`. If the newest entry alone exceeds the available budget,
/// it is replaced with a compact omission placeholder preserving `id`, `type`,
/// and sequence `index` so sessions remain openable and backward pagination
/// always advances.
void _applyEntryListWireBudget(
  Map<String, Object?> payload, {
  required List<Map<String, Object?>> candidateEntries,
  required int totalEntryCount,
  required bool hasMoreBeforeCandidates,
  int maxPayloadBytes = RelayHostHandler.maxSnapshotPayloadBytes,
  int envelopeHeadroomBytes = RelayHostHandler.snapshotEnvelopeHeadroomBytes,
  bool includeNullOldestSeq = false,
}) {
  final skeleton = Map<String, Object?>.of(payload)
    ..['entries'] = const <Object?>[]
    ..['totalEntryCount'] = totalEntryCount
    ..['hasMoreBefore'] = true
    ..['oldestSeq'] = totalEntryCount;
  final baseBytes = utf8.encode(jsonEncode(skeleton)).length;
  final availableBytes = maxPayloadBytes - envelopeHeadroomBytes - baseBytes;
  final entriesBudget = availableBytes < 4096 ? 4096 : availableBytes;

  final keptReversed = <Map<String, Object?>>[];
  var usedBytes = 0;
  var droppedOlder = false;

  for (var i = candidateEntries.length - 1; i >= 0; i--) {
    final entry = candidateEntries[i];
    final entryBytes = utf8.encode(jsonEncode(entry)).length;
    final sepBytes = keptReversed.isEmpty ? 0 : 1;
    if (usedBytes + sepBytes + entryBytes <= entriesBudget) {
      keptReversed.add(entry);
      usedBytes += sepBytes + entryBytes;
    } else if (keptReversed.isEmpty) {
      final placeholder = _buildOmittedWireEntryPlaceholder(
        entry,
        originalByteSize: entryBytes,
      );
      final placeholderBytes = utf8.encode(jsonEncode(placeholder)).length;
      keptReversed.add(placeholder);
      usedBytes += placeholderBytes;
    } else {
      droppedOlder = true;
      break;
    }
  }

  final kept = keptReversed.reversed.toList(growable: false);
  payload['entries'] = kept;
  payload['totalEntryCount'] = totalEntryCount;
  payload['hasMoreBefore'] = hasMoreBeforeCandidates || droppedOlder;
  if (kept.isNotEmpty) {
    final oldestIndex = kept.first['index'];
    if (oldestIndex is num) {
      payload['oldestSeq'] = oldestIndex.toInt();
    }
  } else if (includeNullOldestSeq) {
    payload['oldestSeq'] = null;
  } else {
    payload.remove('oldestSeq');
  }
}

Map<String, Object?> _buildOmittedWireEntryPlaceholder(
  Map<String, Object?> entry, {
  required int originalByteSize,
}) {
  String? capShort(Object? raw, {int maxChars = 160}) {
    if (raw is! String || raw.isEmpty) return null;
    if (raw.length <= maxChars) return raw;
    return '${raw.substring(0, maxChars)}…';
  }

  final type = (entry['type'] as String?) ?? 'assistant_message';
  final notice =
      '[Entry omitted: $originalByteSize UTF-8 bytes exceeds relay wire budget]';
  final placeholder = <String, Object?>{
    if (entry['id'] != null) 'id': entry['id'],
    'type': type,
    if (entry['index'] != null) 'index': entry['index'],
    if (entry['timestamp'] != null) 'timestamp': entry['timestamp'],
    if (entry['branchId'] is String) 'branchId': entry['branchId'],
    if (entry['detached'] == true) 'detached': true,
    if (entry['detachedAtEpoch'] is num)
      'detachedAtEpoch': entry['detachedAtEpoch'],
    if (entry['agentId'] is String) 'agentId': entry['agentId'],
    if (entry['modelLabel'] is String) 'modelLabel': entry['modelLabel'],
    'omitted': true,
    'omittedReason': 'payload_too_large',
    'originalByteSize': originalByteSize,
  };

  switch (type) {
    case 'tool_call':
      final toolCallId = capShort(entry['toolCallId']);
      final title = capShort(entry['title']);
      final kind = capShort(entry['kind'], maxChars: 64);
      final status = capShort(entry['status'], maxChars: 64);
      if (toolCallId != null) placeholder['toolCallId'] = toolCallId;
      if (title != null) placeholder['title'] = title;
      if (kind != null) placeholder['kind'] = kind;
      if (status != null) placeholder['status'] = status;
      placeholder['output'] = notice;
      placeholder['outputTruncated'] = true;
    case 'local_shell':
      final command = capShort(entry['command']);
      if (command != null) placeholder['command'] = command;
      if (entry['exitCode'] is num) placeholder['exitCode'] = entry['exitCode'];
      placeholder['stdout'] = notice;
      placeholder['truncated'] = true;
    case 'compaction':
      if (entry['status'] is String) placeholder['status'] = entry['status'];
      if (entry['trigger'] is String) placeholder['trigger'] = entry['trigger'];
      placeholder['summary'] = notice;
    default:
      placeholder['text'] = notice;
  }

  return placeholder;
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
  Map<String, Object?> _buildBudgetedLocalSnapshotPayload(
    SessionController controller, {
    required int tailLimit,
  }) {
    final st = controller.state;
    final db = controller.database;
    final identity = localIdentity;
    final safeLimit = tailLimit.clamp(1, RelayHostHandler.maxSnapshotTailLimit);
    final List<Map<String, Object?>> serializedEntries;
    final int totalEntryCount;
    final bool hasMoreBefore;

    if (!st.entriesLoaded && db != null) {
      final page = db.loadSessionEntriesPage(st.id, limit: safeLimit);
      serializedEntries = <Map<String, Object?>>[
        for (var i = 0; i < page.entries.length; i++)
          _capWireEntry(
            <String, Object?>{
              ...HubSessionMapper.entryToJson(page.entries[i]),
              'index': page.seqs[i],
            },
            localIdentity: identity,
          ),
      ];
      totalEntryCount = page.totalEntryCount;
      hasMoreBefore = page.hasMoreBefore;
    } else {
      final all = st.entries;
      totalEntryCount = all.length;
      final start = totalEntryCount > safeLimit
          ? totalEntryCount - safeLimit
          : 0;
      serializedEntries = <Map<String, Object?>>[
        for (var i = start; i < totalEntryCount; i++)
          _capWireEntry(
            <String, Object?>{
              ...HubSessionMapper.entryToJson(all[i]),
              'index': i,
            },
            localIdentity: identity,
          ),
      ];
      hasMoreBefore = start > 0;
    }

    final activeId = getSessionManager().activeSessionId;
    final payload = <String, Object?>{
      'header': _serializeSession(controller, activeSessionId: activeId),
      'seq': controller.lastRustSeq,
      'plan': st.plan.map((p) => p.toJson()).toList(growable: false),
      'usage': <String, Object?>{
        'contextUsed': st.usage.contextUsed,
        'contextSize': st.usage.contextSize,
      },
      'configOptions': st.configOptions
          .map((c) => c.toJson())
          .toList(growable: false),
      'availableCommands': st.availableCommands
          .map((c) => c.toJson())
          .toList(growable: false),
      'sideBranches': st.sideBranches
          .map((b) => b.toJson())
          .toList(growable: false),
      'branchHandles': st.branchHandles
          .map((h) => h.toJson())
          .toList(growable: false),
      'pendingApprovals': const <Object?>[],
    };
    _applyEntryListWireBudget(
      payload,
      candidateEntries: serializedEntries,
      totalEntryCount: totalEntryCount,
      hasMoreBeforeCandidates: hasMoreBefore,
    );
    return payload;
  }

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
