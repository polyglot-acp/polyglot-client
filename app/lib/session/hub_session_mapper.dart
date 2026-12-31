import 'package:acp/acp.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../agents/agent_adapter.dart';
import '../agents/agent_error.dart';
import '../agents/agent_profile.dart';
import '../agents/composer_attachment.dart';
import 'transcript_models.dart';

/// Result of applying a Hub Protocol v1 `session.snapshot` or `session.delta`
/// batch onto an immutable [SessionSnapshot].
final class HubSessionApplyResult {
  const HubSessionApplyResult(
    this.state, {
    this.agentId,
    this.activityTransition,
    this.errorDetail,
    this.shouldPersistNow = false,
    this.shouldSchedulePersist = false,
    this.configOptionsUpdated = false,
    this.commandsUpdated = false,
    this.touchedFilesMayHaveChanged = false,
  });

  final SessionSnapshot state;
  final String? agentId;
  final AgentActivityState? activityTransition;
  final String? errorDetail;
  final bool shouldPersistNow;
  final bool shouldSchedulePersist;
  final bool configOptionsUpdated;
  final bool commandsUpdated;
  final bool touchedFilesMayHaveChanged;
}

/// Pure, unified mapper between Polyglot Node/Hub Protocol v1 payloads (emitted
/// identically by embedded Rust `acpd-core` over FFI and by remote Nodes over
/// `polyglot-server` WebSockets) and Flutter's [SessionSnapshot] UI state.
abstract final class HubSessionMapper {
  /// Parses a Hub Protocol v1 `TranscriptEntry` JSON object into a typed
  /// [TranscriptEntry].
  static TranscriptEntry entryFromJson(
    Map<String, Object?> json, {
    String? fallbackAgentId,
  }) {
    final id = (json['id'] as String?) ?? '';
    final ts = _parseDateTime(json['timestamp']) ?? DateTime.now();
    final type = (json['type'] as String?) ?? 'assistant_message';
    final branchId = json['branchId'] as String?;
    final detached = json['detached'] == true;
    final detachedAtEpoch = _asInt(json['detachedAtEpoch']);
    final turnMeta = HostTurnMeta.tryFromJson(json['turnMeta']);

    return switch (type) {
      'user_prompt' => UserPromptEntry(
        id: id,
        timestamp: ts,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
        turnMeta: turnMeta,
        text: (json['text'] as String?) ?? '',
        attachments: _parseAttachments(json['attachments']),
        invokedSkillLabel: json['invokedSkillLabel'] as String?,
        compatNotice: json['compatNotice'] as String?,
        isSteered: json['isSteered'] == true,
        sourceSessionId: json['sourceSessionId'] as String?,
        sourceSessionTitle: json['sourceSessionTitle'] as String?,
        delegationDepth: _asInt(json['delegationDepth']),
        senderDeviceName: json['senderDeviceName'] as String?,
      ),
      'local_shell' => LocalShellEntry(
        id: id,
        timestamp: ts,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
        command:
            (json['command'] as String?) ?? (json['text'] as String?) ?? '',
        workingDirectory: (json['workingDirectory'] as String?) ?? '',
        stdout:
            (json['stdout'] as String?) ??
            (((json['stderr'] as String?)?.isNotEmpty == true)
                ? ''
                : ((json['output'] as String?) ?? '')),
        stderr: (json['stderr'] as String?) ?? '',
        exitCode: _asInt(json['exitCode']),
        isRunning: json['isRunning'] == true,
        sharedWithAgent: json['sharedWithAgent'] != false,
        contextDelivered: json['contextDelivered'] == true,
        durationMs: _asInt(json['durationMs']),
      ),
      'provider_handoff' => ProviderHandoffEntry(
        id: id,
        timestamp: ts,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
        fromAgentId: (json['fromAgentId'] as String?) ?? '',
        toAgentId: (json['toAgentId'] as String?) ?? '',
        toAgentName:
            (json['toAgentName'] as String?) ??
            (json['toAgentId'] as String?) ??
            '',
        toModelLabel: json['toModelLabel'] as String?,
        summaryNote: json['summaryNote'] as String?,
      ),
      'compaction' => CompactionEntry(
        id: id,
        timestamp: ts,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
        status: CompactionStatus.fromWire(json['status'] as String?),
        trigger: CompactionTrigger.fromWire(json['trigger'] as String?),
        summary: json['summary'] as String?,
        tokensBefore: _asInt(json['tokensBefore']),
        tokensAfter: _asInt(json['tokensAfter']),
        error: json['error'] as String?,
      ),
      'child_completion' => ChildCompletionEntry(
        id: id,
        timestamp: ts,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
        childSessionId: (json['childSessionId'] as String?) ?? '',
        childTitle: _nonEmptyString(json['childTitle']),
        sourceNodeId: (json['sourceNodeId'] as String?) ?? '',
        status: ChildCompletionStatus.fromWire(json['status'] as String?),
        summary: _nonEmptyString(json['summary']),
        error: _nonEmptyString(json['error']),
      ),
      'thought' => ThoughtEntry(
        id: id,
        timestamp: ts,
        branchId: branchId,
        subagentId: _nonEmptyString(json['subagentId']),
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
        turnMeta: turnMeta,
        text: (json['text'] as String?) ?? '',
        startedAt: _parseDateTime(json['startedAt']) ?? ts,
        completedAt: json.containsKey('completedAt')
            ? _parseDateTime(json['completedAt'])
            : (json['isStreaming'] == true ? null : ts),
        agentId: (json['agentId'] as String?) ?? fallbackAgentId,
        modelId: json['modelId'] as String?,
        modelLabel: json['modelLabel'] as String?,
      ),
      'tool_call' => ToolCallEntry(
        id: id,
        timestamp: ts,
        branchId: branchId,
        subagentId: _nonEmptyString(json['subagentId']),
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
        turnMeta: turnMeta,
        toolCallId: (json['toolCallId'] as String?) ?? id,
        title:
            (json['title'] as String?) ??
            (json['command'] as String?) ??
            'Tool call',
        kind: json['kind'] as String?,
        status: _parseToolCallStatus(json['status'] as String?),
        locations: _parseLocations(json['locations']),
        content: _parseToolContent(json),
        rawInput:
            json['rawInput'] ??
            ((json['command'] as String?)?.isNotEmpty == true
                ? <String, Object?>{'command': json['command']}
                : null),
        rawOutput: json['rawOutput'],
        agentId: (json['agentId'] as String?) ?? fallbackAgentId,
      ),
      _ => AssistantMessageEntry(
        id: id,
        timestamp: ts,
        branchId: branchId,
        subagentId: _nonEmptyString(json['subagentId']),
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
        turnMeta: turnMeta,
        text:
            (json['text'] as String?) ??
            (json['output'] as String?) ??
            (json['title'] as String?) ??
            '',
        isStreaming: json['isStreaming'] == true,
        messageId: json['messageId'] as String?,
        agentId: (json['agentId'] as String?) ?? fallbackAgentId,
        modelId: json['modelId'] as String?,
        modelLabel: json['modelLabel'] as String?,
        turnUsage: json['turnUsage'] is Map<Object?, Object?>
            ? TokenUsage.fromJson(_toStringMap(json['turnUsage']! as Map))
            : null,
        turnDurationMs: _asInt(json['turnDurationMs']),
        summaryOfBranchId: json['summaryOfBranchId'] as String?,
        landedBy: BranchLandedBy.tryFromWire(json['landedBy'] as String?),
        mergeGroupId: _nonEmptyString(json['mergeGroupId']),
        landedTrace: _parseLandedTrace(
          json['landedTrace'],
          fallbackAgentId: (json['agentId'] as String?) ?? fallbackAgentId,
        ),
      ),
    };
  }

  static List<TranscriptEntry> _parseLandedTrace(
    Object? raw, {
    String? fallbackAgentId,
  }) {
    if (raw is! List<Object?> || raw.isEmpty) {
      return const <TranscriptEntry>[];
    }
    final items = <TranscriptEntry>[];
    for (final item in raw) {
      if (item is! Map<Object?, Object?>) continue;
      final parsed = entryFromJson(
        _toStringMap(item),
        fallbackAgentId: fallbackAgentId,
      );
      if (parsed is ThoughtEntry || parsed is ToolCallEntry) {
        items.add(parsed);
      }
    }
    return items.isEmpty
        ? const <TranscriptEntry>[]
        : List<TranscriptEntry>.unmodifiable(items);
  }

  /// Serializes a typed [TranscriptEntry] into the canonical Hub Protocol v1
  /// JSON shape accepted by Rust `acpd-core` (`session.hydrate`,
  /// `session.entry.append`) and `polyglot-server`.
  static Map<String, Object?> entryToJson(TranscriptEntry entry) {
    final ts = entry.timestamp.toUtc().toIso8601String();
    final map = switch (entry) {
      UserPromptEntry() => <String, Object?>{
        'type': 'user_prompt',
        'id': entry.id,
        'timestamp': ts,
        'text': entry.text,
        if (entry.attachments.isNotEmpty)
          'attachments': entry.attachments
              .map((a) => a.toJson())
              .toList(growable: false),
        if (entry.invokedSkillLabel != null)
          'invokedSkillLabel': entry.invokedSkillLabel,
        if (entry.compatNotice != null) 'compatNotice': entry.compatNotice,
        'isSteered': entry.isSteered,
        if (entry.sourceSessionId != null)
          'sourceSessionId': entry.sourceSessionId,
        if (entry.sourceSessionTitle != null)
          'sourceSessionTitle': entry.sourceSessionTitle,
        if (entry.delegationDepth != null)
          'delegationDepth': entry.delegationDepth,
        if (entry.senderDeviceName != null)
          'senderDeviceName': entry.senderDeviceName,
      },
      LocalShellEntry() => <String, Object?>{
        'type': 'local_shell',
        'id': entry.id,
        'timestamp': ts,
        'command': entry.command,
        'workingDirectory': entry.workingDirectory,
        'stdout': entry.stdout,
        'stderr': entry.stderr,
        if (entry.exitCode != null) 'exitCode': entry.exitCode,
        'isRunning': entry.isRunning,
        'sharedWithAgent': entry.sharedWithAgent,
        'contextDelivered': entry.contextDelivered,
        if (entry.durationMs != null) 'durationMs': entry.durationMs,
      },
      ProviderHandoffEntry() => <String, Object?>{
        'type': 'provider_handoff',
        'id': entry.id,
        'timestamp': ts,
        'fromAgentId': entry.fromAgentId,
        'toAgentId': entry.toAgentId,
        'toAgentName': entry.toAgentName,
        if (entry.toModelLabel != null) 'toModelLabel': entry.toModelLabel,
        if (entry.summaryNote != null) 'summaryNote': entry.summaryNote,
      },
      CompactionEntry() => <String, Object?>{
        'type': 'compaction',
        'id': entry.id,
        'timestamp': ts,
        'status': entry.status.wireValue,
        'trigger': entry.trigger.wireValue,
        if (entry.summary != null) 'summary': entry.summary,
        if (entry.tokensBefore != null) 'tokensBefore': entry.tokensBefore,
        if (entry.tokensAfter != null) 'tokensAfter': entry.tokensAfter,
        if (entry.error != null) 'error': entry.error,
      },
      ChildCompletionEntry() => <String, Object?>{
        'type': 'child_completion',
        'id': entry.id,
        'timestamp': ts,
        'childSessionId': entry.childSessionId,
        if (entry.childTitle != null && entry.childTitle!.isNotEmpty)
          'childTitle': entry.childTitle,
        'sourceNodeId': entry.sourceNodeId,
        'status': entry.status.wireValue,
        if (entry.summary != null && entry.summary!.isNotEmpty)
          'summary': entry.summary,
        if (entry.error != null && entry.error!.isNotEmpty)
          'error': entry.error,
      },
      ThoughtEntry() => <String, Object?>{
        'type': 'thought',
        'id': entry.id,
        'timestamp': ts,
        'text': entry.text,
        'startedAt': entry.startedAt.toUtc().toIso8601String(),
        if (entry.completedAt != null)
          'completedAt': entry.completedAt!.toUtc().toIso8601String(),
        if (entry.agentId != null) 'agentId': entry.agentId,
        if (entry.modelId != null) 'modelId': entry.modelId,
        if (entry.modelLabel != null) 'modelLabel': entry.modelLabel,
      },
      AssistantMessageEntry() => <String, Object?>{
        'type': 'assistant_message',
        'id': entry.id,
        'timestamp': ts,
        'text': entry.text,
        'isStreaming': entry.isStreaming,
        if (entry.messageId != null) 'messageId': entry.messageId,
        if (entry.agentId != null) 'agentId': entry.agentId,
        if (entry.modelId != null) 'modelId': entry.modelId,
        if (entry.modelLabel != null) 'modelLabel': entry.modelLabel,
        if (entry.turnUsage != null) 'turnUsage': entry.turnUsage!.toJson(),
        if (entry.turnDurationMs != null)
          'turnDurationMs': entry.turnDurationMs,
        if (entry.summaryOfBranchId != null)
          'summaryOfBranchId': entry.summaryOfBranchId,
        if (entry.landedBy != null) 'landedBy': entry.landedBy!.wireValue,
        if (entry.mergeGroupId != null && entry.mergeGroupId!.isNotEmpty)
          'mergeGroupId': entry.mergeGroupId,
        if (entry.landedTrace.isNotEmpty)
          'landedTrace': entry.landedTrace
              .map(entryToJson)
              .toList(growable: false),
      },
      ToolCallEntry() => <String, Object?>{
        'type': 'tool_call',
        'id': entry.id,
        'timestamp': ts,
        'toolCallId': entry.toolCallId,
        'title': entry.title,
        if (entry.kind != null) 'kind': entry.kind,
        'status': _toolCallStatusWire(entry.status),
        if (entry.locations.isNotEmpty)
          'locations': entry.locations
              .map(
                (l) => <String, Object?>{
                  'path': l.path,
                  if (l.line != null) 'line': l.line,
                },
              )
              .toList(growable: false),
        if (entry.content.isNotEmpty)
          'content': entry.content
              .map(_toolContentToJson)
              .whereType<Map<String, Object?>>()
              .toList(growable: false),
        if (entry.rawInput != null) 'rawInput': entry.rawInput,
        if (entry.rawOutput != null) 'rawOutput': entry.rawOutput,
        if (entry.agentId != null) 'agentId': entry.agentId,
      },
    };
    if (entry.branchId != null) map['branchId'] = entry.branchId;
    if (entry.subagentId != null && entry.subagentId!.isNotEmpty) {
      map['subagentId'] = entry.subagentId;
    }
    if (entry.detached) map['detached'] = true;
    if (entry.detachedAtEpoch != null) {
      map['detachedAtEpoch'] = entry.detachedAtEpoch;
    }
    if (entry.turnMeta != null) {
      map['turnMeta'] = entry.turnMeta!.toJson();
    }
    return map;
  }

  /// Applies a full Hub Protocol v1 `session.snapshot` payload onto [current].
  static HubSessionApplyResult applySnapshot(
    SessionSnapshot current,
    Map<String, Object?> payload, {
    AgentProfile? profile,
  }) {
    final header = payload['header'] is Map
        ? _toStringMap(payload['header']! as Map)
        : const <String, Object?>{};
    final agentId = (header['agentId'] as String?) ?? current.agentProfileId;
    final providerChanged = agentId != current.agentProfileId;

    final rawEntries = payload['entries'];
    List<TranscriptEntry> entries = current.entries;
    var entriesChanged = false;
    if (rawEntries is List) {
      final prevById = current.entries.isNotEmpty
          ? <String, TranscriptEntry>{for (final e in current.entries) e.id: e}
          : const <String, TranscriptEntry>{};
      final decoded = <TranscriptEntry>[];
      var allReusedInOrder = true;
      var index = 0;
      for (final rawItem in rawEntries) {
        if (rawItem is! Map<Object?, Object?>) continue;
        final parsed = entryFromJson(
          _toStringMap(rawItem),
          fallbackAgentId: agentId,
        );
        final prev = prevById[parsed.id];
        final chosen = (prev != null && _entryStructurallyEqual(prev, parsed))
            ? prev
            : parsed;
        if (!identical(chosen, prev) ||
            index >= current.entries.length ||
            !identical(current.entries[index], chosen)) {
          allReusedInOrder = false;
        }
        decoded.add(chosen);
        index += 1;
      }
      if (allReusedInOrder && decoded.length == current.entries.length) {
        entries = current.entries;
      } else {
        entries = List<TranscriptEntry>.unmodifiable(decoded);
        entriesChanged = true;
      }
    }

    final rawPlan = payload['plan'];
    final plan = rawPlan is List
        ? rawPlan
              .whereType<Map<Object?, Object?>>()
              .map((m) => PlanEntry.fromJson(_toStringMap(m)))
              .toList(growable: false)
        : current.plan;

    final rawConfig = payload['configOptions'];
    var configOptions = rawConfig is List
        ? rawConfig
              .whereType<Map<Object?, Object?>>()
              .map((m) => ConfigOption.fromJson(_toStringMap(m)))
              .toList(growable: false)
        : (providerChanged ? const <ConfigOption>[] : current.configOptions);
    if (profile != null && configOptions.isNotEmpty) {
      configOptions = AgentAdapterFactory.forProfile(profile)
          .normalizeConfigOptions(configOptions);
    }

    final rawCommands = payload['availableCommands'];
    final commands = rawCommands is List
        ? rawCommands
              .whereType<Map<Object?, Object?>>()
              .map((m) => AvailableCommand.fromJson(_toStringMap(m)))
              .toList(growable: false)
        : (providerChanged
              ? const <AvailableCommand>[]
              : current.availableCommands);

    final rawUsage = payload['usage'];
    final usage = rawUsage is Map
        ? _parseUsage(_toStringMap(rawUsage))
        : current.usage;

    final goal = payload.containsKey('goal')
        ? (payload['goal'] is Map
              ? GoalSnapshot.fromJson(_toStringMap(payload['goal']! as Map))
              : null)
        : current.activeGoal;

    final affinities = payload['providerAffinities'] is Map
        ? _parseAffinities(_toStringMap(payload['providerAffinities']! as Map))
        : current.providerSessions;

    final queuedPrompts = payload['queuedPrompts'] is List
        ? _parseQueuedPrompts(payload['queuedPrompts']! as List)
        : current.queuedPrompts;

    final status = header['status'] is String
        ? _parseSessionStatus(header['status']! as String)
        : current.status;
    final activity = header['activityState'] is String
        ? _parseActivityState(header['activityState']! as String)
        : current.activityState;
    final snapStopReason = header['lastStopReason'] is String
        ? StopReason.fromWire(header['lastStopReason']! as String)
        : null;

    PendingPermission? pendingPermission;
    PendingQuestionPrompt? pendingQuestion;
    final rawApprovals = payload['pendingApprovals'];
    if (rawApprovals is List) {
      for (final item in rawApprovals.whereType<Map<Object?, Object?>>()) {
        final map = _toStringMap(item);
        final kind = map['kind'] as String?;
        if (kind == 'permission' && pendingPermission == null) {
          pendingPermission = _parsePendingPermission(map, current.id);
        } else if (kind == 'question' && pendingQuestion == null) {
          pendingQuestion = _parsePendingQuestion(map);
        }
      }
    }

    if ((status == SessionStatus.idle || status == SessionStatus.error) &&
        pendingPermission == null &&
        pendingQuestion == null) {
      final settled = _settleOpenEntries(
        entries,
        DateTime.now(),
        toolTerminalStatus:
            (status == SessionStatus.error ||
                snapStopReason == StopReason.cancelled)
            ? ToolCallStatus.failed
            : ToolCallStatus.completed,
      );
      if (!identical(settled, entries)) {
        entries = settled;
        entriesChanged = true;
      }
    }

    final rawTitle =
        (header['customTitle'] as String?) ?? (header['title'] as String?);
    final acpSessionId =
        (payload['acpSessionId'] as String?) ?? current.acpSessionId;
    final participating = header['participatingAgentIds'] is List
        ? (header['participatingAgentIds']! as List).whereType<String>().toList(
            growable: false,
          )
        : current.participatingAgentIds;

    final nextTitle = rawTitle != null && rawTitle.trim().isNotEmpty
        ? rawTitle
        : current.title;
    final nextWorkspacePath =
        (header['workspacePath'] as String?) ?? current.workspacePath;
    final nextPinned = header['pinned'] is bool
        ? header['pinned']! as bool
        : current.pinned;
    final nextBypass = payload['bypassPermissions'] is bool
        ? payload['bypassPermissions']! as bool
        : current.bypassPermissions;
    final nextIsColdRestored = header['isColdRestored'] is bool
        ? header['isColdRestored']! as bool
        : false;
    final incomingTierLabel = header['activeTierLabel'] as String?;
    final nextTierLabel = providerChanged
        ? incomingTierLabel
        : (incomingTierLabel ?? current.activeTierLabel);
    final nextIsQueuePaused = payload['isQueuePaused'] is bool
        ? payload['isQueuePaused']! as bool
        : current.isQueuePaused;
    final nextQueuePauseReason = payload['queuePauseReason'] is String
        ? _parseQueuePauseReason(payload['queuePauseReason']! as String)
        : current.queuePauseReason;
    final nextSteerPhase = payload.containsKey('steerPhase')
        ? SteerPhase.fromWire(payload['steerPhase'] as String?)
        : SteerPhase.idle;
    final nextSteerBuffer = payload['steerBuffer'] is List
        ? _parseQueuedPrompts(payload['steerBuffer']! as List)
        : const <QueuedPromptItem>[];
    final nextBackgroundTasks = payload['backgroundTasks'] is List
        ? _parseBackgroundTasks(payload['backgroundTasks']! as List)
        : current.backgroundTasks;
    final nextMainlineEpoch =
        _asInt(header['mainlineEpoch']) ?? current.mainlineEpoch;
    final nextSideBranches = payload['sideBranches'] is List
        ? _parseSideBranches(payload['sideBranches']! as List)
        : current.sideBranches;
    final nextBranchHandles = payload['branchHandles'] is List
        ? _parseBranchHandles(payload['branchHandles']! as List)
        : current.branchHandles;
    final nextSubagents = payload['subagents'] is List
        ? _parseSubagents(payload['subagents']! as List)
        : const <SubagentRecord>[];

    final next = current.copyWith(
      agentProfileId: agentId,
      workspacePath: nextWorkspacePath,
      acpSessionId: acpSessionId,
      providerSessions: affinities,
      title: nextTitle,
      status: status,
      activityState: activity,
      entries: entries,
      entriesLoaded: true,
      clearModels: providerChanged,
      clearModes: providerChanged,
      configOptions: List<ConfigOption>.unmodifiable(configOptions),
      availableCommands: List<AvailableCommand>.unmodifiable(commands),
      plan: List<PlanEntry>.unmodifiable(plan),
      activeGoal: goal,
      clearActiveGoal: payload.containsKey('goal') && goal == null,
      usage: usage,
      pendingPermission: pendingPermission,
      clearPendingPermission: rawApprovals is List && pendingPermission == null,
      pendingQuestion: pendingQuestion,
      clearPendingQuestion: rawApprovals is List && pendingQuestion == null,
      bypassPermissions: nextBypass,
      isColdRestored: nextIsColdRestored,
      pinned: nextPinned,
      activeTierLabel: nextTierLabel,
      clearActiveTierLabel: providerChanged && nextTierLabel == null,
      participatingAgentIds: participating.isNotEmpty
          ? List<String>.unmodifiable(participating)
          : current.participatingAgentIds,
      queuedPrompts: List<QueuedPromptItem>.unmodifiable(queuedPrompts),
      isQueuePaused: nextIsQueuePaused,
      queuePauseReason: nextQueuePauseReason,
      steerPhase: nextSteerPhase,
      steerBuffer: List<QueuedPromptItem>.unmodifiable(nextSteerBuffer),
      backgroundTasks: List<BackgroundTaskItem>.unmodifiable(
        nextBackgroundTasks,
      ),
      mainlineEpoch: nextMainlineEpoch,
      sideBranches: List<SideBranch>.unmodifiable(nextSideBranches),
      branchHandles: List<BranchHandle>.unmodifiable(nextBranchHandles),
      subagents: List<SubagentRecord>.unmodifiable(nextSubagents),
      updatedAt: _parseDateTime(header['updatedAt']) ?? current.updatedAt,
    );

    final metadataChanged =
        !current.entriesLoaded ||
        agentId != current.agentProfileId ||
        nextWorkspacePath != current.workspacePath ||
        acpSessionId != current.acpSessionId ||
        nextTitle != current.title ||
        nextPinned != current.pinned ||
        nextBypass != current.bypassPermissions ||
        nextTierLabel != current.activeTierLabel ||
        nextIsQueuePaused != current.isQueuePaused ||
        nextQueuePauseReason != current.queuePauseReason ||
        plan.length != current.plan.length ||
        queuedPrompts.length != current.queuedPrompts.length ||
        affinities.length != current.providerSessions.length ||
        nextMainlineEpoch != current.mainlineEpoch ||
        !_listEqual(nextSideBranches, current.sideBranches) ||
        !_listEqual(nextBranchHandles, current.branchHandles) ||
        !_listEqual(nextSubagents, current.subagents) ||
        (goal?.objective != current.activeGoal?.objective) ||
        (goal?.status != current.activeGoal?.status);

    return HubSessionApplyResult(
      next,
      agentId: next.agentProfileId,
      activityTransition: next.activityState != current.activityState
          ? next.activityState
          : null,
      shouldPersistNow: entriesChanged || metadataChanged,
      configOptionsUpdated: rawConfig is List && configOptions.isNotEmpty,
      commandsUpdated: rawCommands is List && commands.isNotEmpty,
    );
  }

  /// Structural equality check allowing [applySnapshot] to reuse existing
  /// [TranscriptEntry] object references so `PolyglotDatabase.saveSession`'s
  /// `identical(entry, lastEntry)` fast path skips rewriting unchanged SQLite
  /// and FTS5 rows.
  static bool _entryStructurallyEqual(TranscriptEntry a, TranscriptEntry b) {
    if (identical(a, b)) return true;
    if (a.runtimeType != b.runtimeType ||
        a.id != b.id ||
        a.branchId != b.branchId ||
        a.subagentId != b.subagentId ||
        a.detached != b.detached ||
        a.detachedAtEpoch != b.detachedAtEpoch ||
        a.turnMeta != b.turnMeta) {
      return false;
    }
    return switch ((a, b)) {
      (final UserPromptEntry x, final UserPromptEntry y) =>
        x.text == y.text &&
            x.isSteered == y.isSteered &&
            x.invokedSkillLabel == y.invokedSkillLabel &&
            x.compatNotice == y.compatNotice &&
            x.sourceSessionId == y.sourceSessionId &&
            x.sourceSessionTitle == y.sourceSessionTitle &&
            x.delegationDepth == y.delegationDepth &&
            x.senderDeviceName == y.senderDeviceName &&
            _attachmentsEqual(x.attachments, y.attachments),
      (final AssistantMessageEntry x, final AssistantMessageEntry y) =>
        x.text == y.text &&
            x.isStreaming == y.isStreaming &&
            x.messageId == y.messageId &&
            x.agentId == y.agentId &&
            x.modelId == y.modelId &&
            x.modelLabel == y.modelLabel &&
            x.turnDurationMs == y.turnDurationMs &&
            x.summaryOfBranchId == y.summaryOfBranchId &&
            x.landedBy == y.landedBy &&
            x.mergeGroupId == y.mergeGroupId &&
            _tokenUsageEqual(x.turnUsage, y.turnUsage) &&
            _entriesListEqual(x.landedTrace, y.landedTrace),
      (final ThoughtEntry x, final ThoughtEntry y) =>
        x.text == y.text &&
            x.completedAt?.millisecondsSinceEpoch ==
                y.completedAt?.millisecondsSinceEpoch &&
            x.agentId == y.agentId &&
            x.modelId == y.modelId &&
            x.modelLabel == y.modelLabel,
      (final LocalShellEntry x, final LocalShellEntry y) =>
        x.command == y.command &&
            x.workingDirectory == y.workingDirectory &&
            x.stdout == y.stdout &&
            x.stderr == y.stderr &&
            x.exitCode == y.exitCode &&
            x.isRunning == y.isRunning &&
            x.sharedWithAgent == y.sharedWithAgent &&
            x.contextDelivered == y.contextDelivered &&
            x.durationMs == y.durationMs,
      (final ProviderHandoffEntry x, final ProviderHandoffEntry y) =>
        x.fromAgentId == y.fromAgentId &&
            x.toAgentId == y.toAgentId &&
            x.toAgentName == y.toAgentName &&
            x.toModelLabel == y.toModelLabel &&
            x.summaryNote == y.summaryNote,
      (final CompactionEntry x, final CompactionEntry y) =>
        x.status == y.status &&
            x.trigger == y.trigger &&
            x.summary == y.summary &&
            x.tokensBefore == y.tokensBefore &&
            x.tokensAfter == y.tokensAfter &&
            x.error == y.error,
      (final ChildCompletionEntry x, final ChildCompletionEntry y) =>
        x.childSessionId == y.childSessionId &&
            x.childTitle == y.childTitle &&
            x.sourceNodeId == y.sourceNodeId &&
            x.status == y.status &&
            x.summary == y.summary &&
            x.error == y.error,
      (final ToolCallEntry x, final ToolCallEntry y) =>
        x.toolCallId == y.toolCallId &&
            x.title == y.title &&
            x.kind == y.kind &&
            x.status == y.status &&
            x.agentId == y.agentId &&
            _locationsEqual(x.locations, y.locations) &&
            _toolContentsEqual(x.content, y.content) &&
            _jsonDeepEqual(x.rawInput, y.rawInput) &&
            _jsonDeepEqual(x.rawOutput, y.rawOutput),
      _ => false,
    };
  }

  static bool _entriesListEqual(
    List<TranscriptEntry> a,
    List<TranscriptEntry> b,
  ) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_entryStructurallyEqual(a[i], b[i])) return false;
    }
    return true;
  }

  static bool _attachmentsEqual(
    List<PromptAttachmentSummary> a,
    List<PromptAttachmentSummary> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x.kind != y.kind ||
          x.displayName != y.displayName ||
          x.path != y.path ||
          x.sizeLabel != y.sizeLabel ||
          x.sourceSessionId != y.sourceSessionId ||
          x.sourceEntryId != y.sourceEntryId ||
          x.sourceEntryIds.length != y.sourceEntryIds.length ||
          x.sourceNodeId != y.sourceNodeId ||
          x.turnIndex != y.turnIndex ||
          x.endTurnIndex != y.endTurnIndex ||
          x.quotedText != y.quotedText ||
          x.comment != y.comment) {
        return false;
      }
      for (var j = 0; j < x.sourceEntryIds.length; j++) {
        if (x.sourceEntryIds[j] != y.sourceEntryIds[j]) return false;
      }
    }
    return true;
  }

  static bool _tokenUsageEqual(TokenUsage? a, TokenUsage? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    return a.inputTokens == b.inputTokens &&
        a.outputTokens == b.outputTokens &&
        a.cachedReadTokens == b.cachedReadTokens &&
        a.cachedWriteTokens == b.cachedWriteTokens &&
        a.thoughtTokens == b.thoughtTokens &&
        a.totalTokens == b.totalTokens;
  }

  static bool _locationsEqual(
    List<ToolCallLocation> a,
    List<ToolCallLocation> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].path != b[i].path || a[i].line != b[i].line) return false;
    }
    return true;
  }

  static bool _toolContentsEqual(
    List<ToolCallContent> a,
    List<ToolCallContent> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (identical(x, y)) continue;
      if (x.runtimeType != y.runtimeType) return false;
      final equal = switch ((x, y)) {
        (final ToolCallDiffContent dx, final ToolCallDiffContent dy) =>
          dx.path == dy.path &&
              dx.oldText == dy.oldText &&
              dx.newText == dy.newText,
        (final ToolCallTerminalContent tx, final ToolCallTerminalContent ty) =>
          tx.terminalId == ty.terminalId &&
              tx.command == ty.command &&
              tx.output == ty.output &&
              tx.exitCode == ty.exitCode,
        (final ToolCallBlockContent bx, final ToolCallBlockContent by) =>
          _jsonDeepEqual(bx.block.toJson(), by.block.toJson()),
        (final ToolCallUnknownContent ux, final ToolCallUnknownContent uy) =>
          ux.type == uy.type && _jsonDeepEqual(ux.raw, uy.raw),
        _ => false,
      };
      if (!equal) return false;
    }
    return true;
  }

  static bool _jsonDeepEqual(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final entry in a.entries) {
        if (!b.containsKey(entry.key)) return false;
        if (!_jsonDeepEqual(entry.value, b[entry.key])) return false;
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_jsonDeepEqual(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  /// Applies a batch of Hub Protocol v1 `session.delta` ops onto [current].
  static HubSessionApplyResult applyDeltaOps(
    SessionSnapshot current,
    List<Object?> rawOps, {
    AgentProfile? profile,
    DateTime? now,
  }) {
    final clockNow = now ?? DateTime.now();
    var state = current;
    List<TranscriptEntry>? entries;
    List<TranscriptEntry> ensureEntries() =>
        entries ??= List<TranscriptEntry>.of(current.entries);
    var entriesMutated = false;
    var diffRelevantMutation = false;
    AgentActivityState? activityTransition;
    String? errorDetail;
    var persistNow = false;
    var schedulePersist = false;
    var configUpdated = false;
    var commandsUpdated = false;
    var touchedFilesChanged = false;
    var shouldTouchUpdatedAt = false;

    bool touchesActivity(TranscriptEntry entry) =>
        entry.turnMeta?.shouldTouchActivityTimestamp ?? true;

    bool affectsDiffOrTitleCaches(TranscriptEntry entry) =>
        entry is ToolCallEntry ||
        entry is UserPromptEntry ||
        entry is ProviderHandoffEntry;

    for (final raw in rawOps) {
      if (raw is! Map) continue;
      final op = _toStringMap(raw);
      switch (op['op']) {
        case 'entry_append':
          final rawEntry = op['entry'];
          if (rawEntry is Map) {
            final parsed = entryFromJson(
              _toStringMap(rawEntry),
              fallbackAgentId: state.agentProfileId,
            );
            final list = ensureEntries();
            final idx = list.lastIndexWhere((e) => e.id == parsed.id);
            if (idx >= 0) {
              if (affectsDiffOrTitleCaches(list[idx])) {
                diffRelevantMutation = true;
              }
              list[idx] = parsed;
            } else {
              list.add(parsed);
            }
            entriesMutated = true;
            if (touchesActivity(parsed)) {
              shouldTouchUpdatedAt = true;
            }
            schedulePersist = true;
            if (affectsDiffOrTitleCaches(parsed)) {
              diffRelevantMutation = true;
            }
            if (parsed is ToolCallEntry &&
                (parsed.isEditKind || parsed.isExecuteKind)) {
              touchedFilesChanged = true;
            }
          }
        case 'entry_update':
          final rawEntry = op['entry'];
          if (rawEntry is Map) {
            final parsed = entryFromJson(
              _toStringMap(rawEntry),
              fallbackAgentId: state.agentProfileId,
            );
            final targetId = (op['entryId'] as String?) ?? parsed.id;
            final list = ensureEntries();
            final idx = list.lastIndexWhere((e) => e.id == targetId);
            if (idx >= 0) {
              if (affectsDiffOrTitleCaches(list[idx])) {
                diffRelevantMutation = true;
              }
              list[idx] = parsed;
            } else {
              list.add(parsed);
            }
            entriesMutated = true;
            if (touchesActivity(parsed)) {
              shouldTouchUpdatedAt = true;
            }
            schedulePersist = true;
            if (affectsDiffOrTitleCaches(parsed)) {
              diffRelevantMutation = true;
            }
            if (parsed is ToolCallEntry &&
                (parsed.isEditKind || parsed.isExecuteKind)) {
              touchedFilesChanged = true;
            }
          }
        case 'text_append':
          final entryId = op['entryId'] as String?;
          final delta = (op['delta'] as String?) ?? '';
          final isStreaming = op['isStreaming'] as bool?;
          if (entryId != null) {
            final src = entries ?? current.entries;
            final idx = src.lastIndexWhere((e) => e.id == entryId);
            if (idx >= 0) {
              final existing = src[idx];
              if (existing is AssistantMessageEntry) {
                ensureEntries()[idx] = existing.copyWith(
                  text: '${existing.text}$delta',
                  isStreaming: isStreaming ?? existing.isStreaming,
                );
                entriesMutated = true;
                if (touchesActivity(existing)) {
                  shouldTouchUpdatedAt = true;
                }
              } else if (existing is ThoughtEntry) {
                ensureEntries()[idx] = existing.copyWith(
                  text: '${existing.text}$delta',
                  completedAt: isStreaming == false ? clockNow : null,
                );
                entriesMutated = true;
                if (touchesActivity(existing)) {
                  shouldTouchUpdatedAt = true;
                }
              }
            }
          }
        case 'entry_finalize':
          final entryId = op['entryId'] as String?;
          if (entryId != null) {
            final src = entries ?? current.entries;
            final idx = src.lastIndexWhere((e) => e.id == entryId);
            if (idx >= 0) {
              final existing = src[idx];
              if (existing is AssistantMessageEntry) {
                ensureEntries()[idx] = existing.copyWith(
                  isStreaming: false,
                  turnUsage: op['turnUsage'] is Map
                      ? TokenUsage.fromJson(
                          _toStringMap(op['turnUsage']! as Map),
                        )
                      : null,
                  turnDurationMs: _asInt(op['turnDurationMs']),
                );
                entriesMutated = true;
                if (touchesActivity(existing)) {
                  shouldTouchUpdatedAt = true;
                }
                persistNow = true;
              } else if (existing is ThoughtEntry) {
                ensureEntries()[idx] = existing.copyWith(
                  completedAt: _parseDateTime(op['completedAt']) ?? clockNow,
                );
                entriesMutated = true;
                if (touchesActivity(existing)) {
                  shouldTouchUpdatedAt = true;
                }
                schedulePersist = true;
              } else if (existing is LocalShellEntry) {
                ensureEntries()[idx] = existing.copyWith(
                  isRunning: false,
                  exitCode: _asInt(op['exitCode']),
                  durationMs: _asInt(op['durationMs']),
                );
                entriesMutated = true;
                shouldTouchUpdatedAt = true;
                persistNow = true;
              }
            }
          }
        case 'tool_call_patch':
          final entryId = op['entryId'] as String?;
          final toolCallId = op['toolCallId'] as String?;
          final src = entries ?? current.entries;
          final idx = src.lastIndexWhere(
            (e) =>
                (entryId != null && e.id == entryId) ||
                (toolCallId != null &&
                    e is ToolCallEntry &&
                    e.toolCallId == toolCallId),
          );
          if (idx >= 0 && src[idx] is ToolCallEntry) {
            final cur = src[idx] as ToolCallEntry;
            var content = List<ToolCallContent>.of(cur.content);
            if (op['content'] is List) {
              content = _parseToolContentList(op['content']! as List);
            }
            final termDelta = op['terminalOutputDelta'] as String?;
            final termExit = _asInt(op['terminalExitCode']);
            if (termDelta != null || termExit != null) {
              final termId =
                  (op['terminalMetaId'] as String?) ?? cur.toolCallId;
              content = _applyTerminalPatch(
                content,
                terminalId: termId,
                delta: termDelta,
                exitCode: termExit,
              );
            }
            final nextStatus = op['status'] is String
                ? _parseToolCallStatus(op['status']! as String)
                : cur.status;
            final updated = cur.copyWith(
              title: op['title'] as String?,
              kind: op['kind'] as String?,
              status: nextStatus,
              locations: op['locations'] is List
                  ? _parseLocations(op['locations'])
                  : null,
              content: content,
              rawInput: op['rawInput'],
              updateRawInput: op.containsKey('rawInput'),
              rawOutput: op['rawOutput'],
              updateRawOutput: op.containsKey('rawOutput'),
            );
            ensureEntries()[idx] = updated;
            entriesMutated = true;
            if (touchesActivity(updated)) {
              shouldTouchUpdatedAt = true;
            }
            diffRelevantMutation = true;
            schedulePersist = true;
            if (nextStatus == ToolCallStatus.completed &&
                (updated.isEditKind || updated.isExecuteKind)) {
              touchedFilesChanged = true;
            }
          }
        case 'plan_replace' || 'plan_update':
          final parsedSteps = StreamingDeltaCoalescer.parsePlanSteps(
            op['entries'] ?? op['steps'] ?? op['plan'],
          );
          if (parsedSteps != null) {
            final plan = parsedSteps
                .map(PlanEntry.fromJson)
                .toList(growable: false);
            state = state.copyWith(plan: List<PlanEntry>.unmodifiable(plan));
            schedulePersist = true;
          }
        case 'goal_update':
          final rawGoal = op['goal'];
          if (rawGoal is Map) {
            state = state.copyWith(
              activeGoal: GoalSnapshot.fromJson(_toStringMap(rawGoal)),
            );
          } else {
            state = state.copyWith(clearActiveGoal: true);
          }
          schedulePersist = true;
        case 'usage_update':
          if (op['usage'] is Map) {
            state = state.copyWith(
              usage: _parseUsage(_toStringMap(op['usage']! as Map)),
            );
            schedulePersist = true;
          }
        case 'config_options_replace':
          if (op['configOptions'] is List) {
            var opts = (op['configOptions']! as List)
                .whereType<Map<Object?, Object?>>()
                .map((m) => ConfigOption.fromJson(_toStringMap(m)))
                .toList(growable: false);
            if (profile != null && opts.isNotEmpty) {
              opts = AgentAdapterFactory.forProfile(profile)
                  .normalizeConfigOptions(opts);
            }
            state = state.copyWith(
              configOptions: List<ConfigOption>.unmodifiable(opts),
            );
            configUpdated = true;
            schedulePersist = true;
          }
        case 'commands_replace':
          if (op['commands'] is List) {
            final cmds = (op['commands']! as List)
                .whereType<Map<Object?, Object?>>()
                .map((m) => AvailableCommand.fromJson(_toStringMap(m)))
                .toList(growable: false);
            state = state.copyWith(
              availableCommands: List<AvailableCommand>.unmodifiable(cmds),
            );
            commandsUpdated = true;
          }
        case 'title_update':
          final nextTitle = (op['title'] as String?)?.trim();
          if (nextTitle != null && nextTitle.isNotEmpty) {
            state = state.copyWith(title: nextTitle);
            schedulePersist = true;
          }
        case 'status_update':
          final nextStatus = op['status'] is String
              ? _parseSessionStatus(op['status']! as String)
              : state.status;
          final nextActivity = op['activityState'] is String
              ? _parseActivityState(op['activityState']! as String)
              : state.activityState;
          final detail = op['detail'] as String?;
          final nextTitle = (op['title'] as String?)?.trim();
          final stopReason = op['lastStopReason'] is String
              ? StopReason.fromWire(op['lastStopReason']! as String)
              : null;
          if (nextActivity != state.activityState) {
            activityTransition = nextActivity;
          }
          if (nextStatus == SessionStatus.error && detail != null) {
            errorDetail = detail;
          }
          final settledSubagents = nextStatus == SessionStatus.error
              ? _settleRunningSubagents(state.subagents, SubagentStatus.failed)
              : state.subagents;
          state = state.copyWith(
            status: nextStatus,
            activityState: nextActivity,
            title: nextTitle != null && nextTitle.isNotEmpty ? nextTitle : null,
            lastStopReason: stopReason,
            subagents: settledSubagents,
            error: nextStatus == SessionStatus.error && detail != null
                ? AgentError(message: detail)
                : null,
            clearError:
                nextStatus == SessionStatus.running ||
                nextStatus == SessionStatus.idle,
            isColdRestored: nextStatus == SessionStatus.running ? false : null,
          );
          if (nextStatus == SessionStatus.idle ||
              nextStatus == SessionStatus.error) {
            final srcEntries = entries ?? current.entries;
            final toolTerminal =
                (nextStatus == SessionStatus.error ||
                    stopReason == StopReason.cancelled)
                ? ToolCallStatus.failed
                : ToolCallStatus.completed;
            final settled = _settleOpenEntries(
              srcEntries,
              clockNow,
              toolTerminalStatus: toolTerminal,
              excludedToolCallIds: _runningBackgroundToolIds(
                state.backgroundTasks,
              ),
              excludedSubagentIds: nextStatus == SessionStatus.idle
                  ? _runningSubagentIds(state.subagents)
                  : const <String>{},
            );
            if (!identical(settled, srcEntries)) {
              entries = List<TranscriptEntry>.of(settled);
              entriesMutated = true;
            }
            persistNow = true;
          }
        case 'queue_replace':
          if (op['queuedPrompts'] is List) {
            final queued = _parseQueuedPrompts(op['queuedPrompts']! as List);
            state = state.copyWith(
              queuedPrompts: List<QueuedPromptItem>.unmodifiable(queued),
              isQueuePaused: op['isPaused'] == true,
              queuePauseReason: op['pauseReason'] is String
                  ? _parseQueuePauseReason(op['pauseReason']! as String)
                  : PromptQueuePauseReason.none,
            );
            schedulePersist = true;
          }
        case 'affinities_replace':
          if (op['providerAffinities'] is Map) {
            final affinities = _parseAffinities(
              _toStringMap(op['providerAffinities']! as Map),
            );
            final acpSid = op['acpSessionId'] as String?;
            state = state.copyWith(
              providerSessions: affinities,
              acpSessionId: acpSid ?? state.acpSessionId,
              isColdRestored: acpSid != null ? false : null,
            );
            persistNow = true;
          }
        case 'steer_state_update':
          final nextPhase = SteerPhase.fromWire(op['phase'] as String?);
          final nextBuf = op['bufferedPrompts'] is List
              ? _parseQueuedPrompts(op['bufferedPrompts']! as List)
              : const <QueuedPromptItem>[];
          state = state.copyWith(
            steerPhase: nextPhase,
            steerBuffer: List<QueuedPromptItem>.unmodifiable(nextBuf),
          );
        case 'background_tasks_replace':
          if (op['tasks'] is List) {
            final tasks = _parseBackgroundTasks(op['tasks']! as List);
            state = state.copyWith(
              backgroundTasks: List<BackgroundTaskItem>.unmodifiable(tasks),
            );
          }
        case 'mainline_reset':
          final nextEpoch = _asInt(op['mainlineEpoch']) ?? state.mainlineEpoch;
          final detachedEntryIds = op['detachedEntryIds'] is List
              ? (op['detachedEntryIds']! as List).whereType<String>().toSet()
              : const <String>{};
          final detachedBranchIds = op['detachedBranchIds'] is List
              ? (op['detachedBranchIds']! as List).whereType<String>().toSet()
              : const <String>{};
          final unlandedBranchIds = op['unlandedBranchIds'] is List
              ? (op['unlandedBranchIds']! as List).whereType<String>().toSet()
              : const <String>{};
          final isNoOp =
              op['noOp'] == true ||
              (detachedEntryIds.isEmpty &&
                  detachedBranchIds.isEmpty &&
                  unlandedBranchIds.isEmpty &&
                  nextEpoch == state.mainlineEpoch);
          if (isNoOp) {
            break;
          }
          if (detachedEntryIds.isNotEmpty) {
            final list = ensureEntries();
            for (var i = 0; i < list.length; i++) {
              final e = list[i];
              if (detachedEntryIds.contains(e.id) && !e.detached) {
                list[i] = e.withDetached(true, atEpoch: nextEpoch);
                entriesMutated = true;
                shouldTouchUpdatedAt = true;
                diffRelevantMutation = true;
              }
            }
          }
          final updatedBranches = state.sideBranches
              .map((b) {
                if (detachedBranchIds.contains(b.branchId)) {
                  return b.copyWith(
                    status: SideBranchStatus.detached,
                    detachedAtEpoch: nextEpoch,
                  );
                }
                final summaryDetached =
                    b.status == SideBranchStatus.landed &&
                    b.summaryEntryId != null &&
                    detachedEntryIds.contains(b.summaryEntryId);
                if (unlandedBranchIds.contains(b.branchId) || summaryDetached) {
                  return b.copyWith(
                    status: SideBranchStatus.active,
                    clearSummaryEntryId: true,
                    clearLandedAt: true,
                    clearLandedBy: true,
                    clearMergeGroupId: true,
                  );
                }
                return b;
              })
              .toList(growable: false);
          final updatedAffinities = <String, ProviderSessionAffinity>{
            for (final kv in state.providerSessions.entries)
              kv.key: kv.value.mainlineEpoch < nextEpoch
                  ? kv.value.copyWith(invalidated: true)
                  : kv.value,
          };
          final updatedHandles = state.branchHandles
              .map(
                (h) =>
                    h.mainlineEpoch < nextEpoch &&
                        h.status == BranchHandleStatus.active
                    ? h.copyWith(status: BranchHandleStatus.invalidated)
                    : h,
              )
              .toList(growable: false);
          state = state.copyWith(
            mainlineEpoch: nextEpoch,
            sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
            branchHandles: List<BranchHandle>.unmodifiable(updatedHandles),
            providerSessions: Map<String, ProviderSessionAffinity>.unmodifiable(
              updatedAffinities,
            ),
            clearAcpSessionId: true,
          );
          persistNow = true;
        case 'mainline_undo_reset':
          final nextEpoch = _asInt(op['mainlineEpoch']) ?? state.mainlineEpoch;
          final restoredEntryIds = op['restoredEntryIds'] is List
              ? (op['restoredEntryIds']! as List).whereType<String>().toSet()
              : const <String>{};
          final restoredBranchIds = op['restoredBranchIds'] is List
              ? (op['restoredBranchIds']! as List).whereType<String>().toSet()
              : const <String>{};
          final restoredSummaryByBranchId = <String, AssistantMessageEntry>{};
          if (restoredEntryIds.isNotEmpty) {
            final list = ensureEntries();
            for (var i = 0; i < list.length; i++) {
              final e = list[i];
              if (restoredEntryIds.contains(e.id) && e.detached) {
                final restored = e.withDetached(false);
                list[i] = restored;
                entriesMutated = true;
                shouldTouchUpdatedAt = true;
                diffRelevantMutation = true;
                if (restored is AssistantMessageEntry &&
                    restored.branchId == null &&
                    restored.summaryOfBranchId != null &&
                    restored.summaryOfBranchId!.isNotEmpty) {
                  restoredSummaryByBranchId[restored.summaryOfBranchId!] =
                      restored;
                }
              }
            }
          }
          final updatedBranches = state.sideBranches
              .map((b) {
                if (restoredBranchIds.contains(b.branchId)) {
                  return b.copyWith(
                    status:
                        b.summaryEntryId != null && b.summaryEntryId!.isNotEmpty
                        ? SideBranchStatus.landed
                        : SideBranchStatus.active,
                    clearDetachedAtEpoch: true,
                  );
                }
                final restoredSummary = restoredSummaryByBranchId[b.branchId];
                if (restoredSummary != null &&
                    b.status == SideBranchStatus.active &&
                    (b.summaryEntryId == null || b.summaryEntryId!.isEmpty)) {
                  return b.copyWith(
                    status: SideBranchStatus.landed,
                    summaryEntryId: restoredSummary.id,
                    landedAt: restoredSummary.timestamp,
                    landedBy: restoredSummary.landedBy,
                    mergeGroupId: restoredSummary.mergeGroupId,
                  );
                }
                return b;
              })
              .toList(growable: false);
          state = state.copyWith(
            mainlineEpoch: nextEpoch,
            sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
          );
          persistNow = true;
        case 'side_branches_replace':
          if (op['sideBranches'] is List) {
            final branches = _parseSideBranches(op['sideBranches']! as List);
            state = state.copyWith(
              sideBranches: List<SideBranch>.unmodifiable(branches),
            );
            persistNow = true;
          }
        case 'branch_handles_replace':
          if (op['branchHandles'] is List) {
            final handles = _parseBranchHandles(op['branchHandles']! as List);
            state = state.copyWith(
              branchHandles: List<BranchHandle>.unmodifiable(handles),
            );
            persistNow = true;
          }
        case 'subagents_replace':
          if (op['subagents'] is List) {
            final subagents = _parseSubagents(op['subagents']! as List);
            state = state.copyWith(
              subagents: List<SubagentRecord>.unmodifiable(subagents),
            );
            persistNow = true;
          }
      }
    }

    final nextEntries = entries;
    if (entriesMutated && nextEntries != null) {
      state = state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(nextEntries),
        entriesLoaded: true,
        updatedAt: shouldTouchUpdatedAt ? clockNow : null,
        preserveDiffCaches: !diffRelevantMutation,
      );
    }

    return HubSessionApplyResult(
      state,
      agentId: state.agentProfileId,
      activityTransition: activityTransition,
      errorDetail: errorDetail,
      shouldPersistNow: persistNow,
      shouldSchedulePersist: schedulePersist,
      configOptionsUpdated: configUpdated,
      commandsUpdated: commandsUpdated,
      touchedFilesMayHaveChanged: touchedFilesChanged,
    );
  }

  /// Applies an incoming Hub Protocol v1 `approval.requested` payload onto
  /// [current] (supporting both tool permissions and interactive questions).
  static HubSessionApplyResult applyApprovalRequested(
    SessionSnapshot current,
    Map<String, Object?> payload,
  ) {
    final kind = payload['kind'] as String?;
    if (kind == 'question') {
      final q = _parsePendingQuestion(payload);
      if (q == null) return HubSessionApplyResult(current);
      return HubSessionApplyResult(
        current.copyWith(
          status: SessionStatus.needsPermission,
          activityState: AgentActivityState.needsPermission,
          pendingQuestion: q,
        ),
        activityTransition: AgentActivityState.needsPermission,
      );
    }
    final perm = _parsePendingPermission(payload, current.id);
    if (perm == null) return HubSessionApplyResult(current);
    return HubSessionApplyResult(
      current.copyWith(
        status: SessionStatus.needsPermission,
        activityState: AgentActivityState.needsPermission,
        pendingPermission: perm,
      ),
      activityTransition: AgentActivityState.needsPermission,
    );
  }

  /// Clears pending permission/question state after `approval.resolved`.
  static HubSessionApplyResult applyApprovalResolved(SessionSnapshot current) {
    final nextStatus = current.status == SessionStatus.needsPermission
        ? SessionStatus.running
        : current.status;
    final nextActivity =
        current.activityState == AgentActivityState.needsPermission
        ? AgentActivityState.working
        : current.activityState;
    return HubSessionApplyResult(
      current.copyWith(
        status: nextStatus,
        activityState: nextActivity,
        clearPendingPermission: true,
        clearPendingQuestion: true,
      ),
      activityTransition: nextActivity != current.activityState
          ? nextActivity
          : null,
    );
  }

  /// Marks the session as errored after a failed engine or transport call.
  static HubSessionApplyResult applyError(
    SessionSnapshot current, {
    required AgentError error,
    required DateTime now,
  }) {
    final finalized = _settleOpenEntries(
      current.entries,
      now,
      toolTerminalStatus: ToolCallStatus.failed,
    );
    final settledSubagents = _settleRunningSubagents(
      current.subagents,
      SubagentStatus.failed,
    );
    final shouldPauseQueue = current.queuedPrompts.isNotEmpty;
    return HubSessionApplyResult(
      current.copyWith(
        status: SessionStatus.error,
        activityState: AgentActivityState.error,
        entries: finalized,
        subagents: settledSubagents,
        error: error,
        clearPendingPermission: true,
        clearPendingQuestion: true,
        isQueuePaused: shouldPauseQueue ? true : current.isQueuePaused,
        queuePauseReason: shouldPauseQueue
            ? PromptQueuePauseReason.error
            : current.queuePauseReason,
        updatedAt: now,
      ),
      activityTransition: AgentActivityState.error,
      errorDetail: error.message,
      shouldPersistNow: true,
    );
  }

  /// Updates the set of canonical file paths confirmed deleted on disk,
  /// returning [state] unchanged when the set contents have not changed.
  static SessionSnapshot setDeletedFilePaths(
    SessionSnapshot state,
    Set<String> deletedKeys,
  ) {
    final normalized = <String>{
      for (final raw in deletedKeys)
        if (raw.trim().isNotEmpty) canonicalFileKey(raw),
    };
    if (state.deletedFilePaths.length == normalized.length &&
        state.deletedFilePaths.containsAll(normalized)) {
      return state;
    }
    return state.copyWith(
      deletedFilePaths: Set<String>.unmodifiable(normalized),
    );
  }

  /// Refreshes the target model label displayed on a trailing
  /// [ProviderHandoffEntry] when the user picks another model on the newly
  /// selected provider before sending the next prompt.
  static SessionSnapshot updatePendingHandoffModel(
    SessionSnapshot state, {
    required String? modelLabel,
  }) {
    if (state.entries.isEmpty || state.entries.last is! ProviderHandoffEntry) {
      return state;
    }
    final tail = state.entries.last as ProviderHandoffEntry;
    if (tail.toAgentId != state.agentProfileId ||
        tail.toModelLabel == modelLabel) {
      return state;
    }
    final updatedEntries = List<TranscriptEntry>.of(state.entries);
    updatedEntries[updatedEntries.length - 1] = ProviderHandoffEntry(
      id: tail.id,
      timestamp: tail.timestamp,
      fromAgentId: tail.fromAgentId,
      toAgentId: tail.toAgentId,
      toAgentName: tail.toAgentName,
      toModelLabel: modelLabel,
      summaryNote: tail.summaryNote,
    );
    return state.copyWith(
      entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
    );
  }

  /// Defensively settles open streaming / tool entries when a `node.inventory`
  /// broadcast reports that a remote session has already settled to `idle` or
  /// `error` (aligns with the `polyglot-acpd` Turn & Tool Settlement SoT).
  static SessionSnapshot settleEntriesForStatus(
    SessionSnapshot current, {
    required String? wireStatus,
    DateTime? now,
  }) {
    if (wireStatus == null || wireStatus.isEmpty) return current;
    final parsed = _parseSessionStatus(wireStatus);
    if (parsed != SessionStatus.idle && parsed != SessionStatus.error) {
      return current;
    }
    final settledSubagents = parsed == SessionStatus.error
        ? _settleRunningSubagents(current.subagents, SubagentStatus.failed)
        : current.subagents;
    final settled = _settleOpenEntries(
      current.entries,
      now ?? DateTime.now(),
      toolTerminalStatus: parsed == SessionStatus.error
          ? ToolCallStatus.failed
          : ToolCallStatus.completed,
      excludedToolCallIds: _runningBackgroundToolIds(current.backgroundTasks),
      excludedSubagentIds: parsed == SessionStatus.idle
          ? _runningSubagentIds(settledSubagents)
          : const <String>{},
    );
    final nextActivity = switch (parsed) {
      SessionStatus.error => AgentActivityState.error,
      SessionStatus.idle => switch (current.activityState) {
        AgentActivityState.thinking ||
        AgentActivityState.talking ||
        AgentActivityState.working ||
        AgentActivityState.needsPermission => AgentActivityState.done,
        _ => current.activityState,
      },
      _ => current.activityState,
    };
    if (identical(settled, current.entries) &&
        identical(settledSubagents, current.subagents) &&
        current.status == parsed &&
        current.activityState == nextActivity) {
      return current;
    }
    return current.copyWith(
      status: parsed,
      activityState: nextActivity,
      entries: settled,
      subagents: settledSubagents,
      clearError: parsed == SessionStatus.idle,
    );
  }

  static Set<String> _runningSubagentIds(List<SubagentRecord> subagents) {
    if (subagents.isEmpty) return const <String>{};
    final out = <String>{};
    for (final s in subagents) {
      if (s.status.isRunning) out.add(s.id);
    }
    return out;
  }

  static List<SubagentRecord> _settleRunningSubagents(
    List<SubagentRecord> subagents,
    SubagentStatus terminalStatus,
  ) {
    if (subagents.isEmpty || !subagents.any((s) => s.status.isRunning)) {
      return subagents;
    }
    return List<SubagentRecord>.unmodifiable(<SubagentRecord>[
      for (final s in subagents)
        s.status.isRunning ? s.copyWith(status: terminalStatus) : s,
    ]);
  }

  static Set<String> _runningBackgroundToolIds(List<BackgroundTaskItem> tasks) {
    if (tasks.isEmpty) return const <String>{};
    final out = <String>{};
    for (final t in tasks) {
      if (t.isRunning && t.toolCallId != null && t.toolCallId!.isNotEmpty) {
        out.add(t.toolCallId!);
      }
    }
    return out;
  }

  static bool _listEqual<T>(List<T> a, List<T> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static List<TranscriptEntry> _settleOpenEntries(
    List<TranscriptEntry> entries,
    DateTime now, {
    required ToolCallStatus toolTerminalStatus,
    Set<String> excludedToolCallIds = const <String>{},
    Set<String> excludedSubagentIds = const <String>{},
  }) {
    var changed = false;
    final out = <TranscriptEntry>[];
    for (final entry in entries) {
      // Side-branch entries stream independently of canonical mainline status
      // updates and must never be forcibly settled when `main` transitions to
      // `idle` or `error` (ADR 0007).
      if (entry.branchId != null) {
        out.add(entry);
        continue;
      }
      // Still-running explicit ACP subagents may outlive the parent turn.
      if (entry.subagentId != null &&
          excludedSubagentIds.contains(entry.subagentId)) {
        out.add(entry);
        continue;
      }
      if (entry is AssistantMessageEntry && entry.isStreaming) {
        out.add(entry.copyWith(isStreaming: false));
        changed = true;
      } else if (entry is ThoughtEntry && !entry.isCompleted) {
        out.add(entry.copyWith(completedAt: now));
        changed = true;
      } else if (entry is ToolCallEntry &&
          (entry.status == ToolCallStatus.pending ||
              entry.status == ToolCallStatus.inProgress) &&
          !excludedToolCallIds.contains(entry.toolCallId)) {
        out.add(entry.copyWith(status: toolTerminalStatus));
        changed = true;
      } else {
        out.add(entry);
      }
    }
    return changed ? List<TranscriptEntry>.unmodifiable(out) : entries;
  }

  // ---------------------------------------------------------------------------
  // Private parsing helpers
  // ---------------------------------------------------------------------------

  static Map<String, Object?> _toStringMap(Map<Object?, Object?> raw) =>
      raw.map((k, v) => MapEntry(k.toString(), v));

  static DateTime? _parseDateTime(Object? raw) {
    if (raw is String && raw.isNotEmpty) {
      return DateTime.tryParse(raw);
    }
    if (raw is num) {
      return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
    }
    return null;
  }

  static int? _asInt(Object? raw) => raw is num ? raw.toInt() : null;

  static String? _nonEmptyString(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static List<PromptAttachmentSummary> _parseAttachments(Object? raw) {
    if (raw is! List) return const [];
    return List<PromptAttachmentSummary>.unmodifiable(
      raw.whereType<Map<Object?, Object?>>().map(
        (m) => PromptAttachmentSummary.fromJson(_toStringMap(m)),
      ),
    );
  }

  static ToolCallStatus _parseToolCallStatus(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'pending' || 'queued' || 'waiting' => ToolCallStatus.pending,
        'in_progress' ||
        'inprogress' ||
        'running' ||
        'active' ||
        'executing' ||
        'started' => ToolCallStatus.inProgress,
        'failed' ||
        'fail' ||
        'error' ||
        'errored' ||
        'cancelled' ||
        'canceled' ||
        'aborted' ||
        'denied' ||
        'rejected' => ToolCallStatus.failed,
        _ => ToolCallStatus.completed,
      };

  static String _toolCallStatusWire(ToolCallStatus status) => switch (status) {
    ToolCallStatus.pending => 'pending',
    ToolCallStatus.inProgress => 'in_progress',
    ToolCallStatus.completed => 'completed',
    ToolCallStatus.failed => 'failed',
  };

  static List<ToolCallLocation> _parseLocations(Object? raw) {
    if (raw is! List) return const [];
    final out = <ToolCallLocation>[];
    for (final item in raw.whereType<Map<Object?, Object?>>()) {
      final m = _toStringMap(item);
      final path = m['path'] as String?;
      if (path == null || path.isEmpty) continue;
      out.add(ToolCallLocation(path: path, line: _asInt(m['line'])));
    }
    return List<ToolCallLocation>.unmodifiable(out);
  }

  static List<ToolCallContent> _parseToolContent(Map<String, Object?> json) {
    final rawContent = json['content'];
    if (rawContent is List && rawContent.isNotEmpty) {
      return _parseToolContentList(rawContent);
    }
    final items = <ToolCallContent>[];
    final rawDiffs = json['diffs'];
    if (rawDiffs is List) {
      for (final d in rawDiffs.whereType<Map<Object?, Object?>>()) {
        final m = _toStringMap(d);
        final path = m['path'] as String?;
        if (path == null || path.isEmpty) continue;
        items.add(
          ToolCallDiffContent(
            path: path,
            oldText: m['oldText'] as String?,
            newText: (m['newText'] as String?) ?? '',
          ),
        );
      }
    }
    final output = json['output'] as String?;
    if (output != null && output.isNotEmpty) {
      items.add(ToolCallBlockContent(TextContent(output)));
    }
    return List<ToolCallContent>.unmodifiable(items);
  }

  static List<ToolCallContent> _parseToolContentList(List<Object?> rawList) {
    final out = <ToolCallContent>[];
    for (final item in rawList.whereType<Map<Object?, Object?>>()) {
      final m = _toStringMap(item);
      switch (m['type']) {
        case 'diff':
          final path = m['path'] as String?;
          if (path != null && path.isNotEmpty) {
            out.add(
              ToolCallDiffContent(
                path: path,
                oldText: m['oldText'] as String?,
                newText: (m['newText'] as String?) ?? '',
              ),
            );
          }
        case 'terminal':
          out.add(
            ToolCallTerminalContent(
              terminalId: (m['terminalId'] as String?) ?? '',
              command: m['command'] as String?,
              output: m['output'] as String?,
              exitCode: _asInt(m['exitCode']),
            ),
          );
        case 'content':
          final inner = m['content'];
          if (inner is Map) {
            out.add(
              ToolCallBlockContent(ContentBlock.fromJson(_toStringMap(inner))),
            );
          }
      }
    }
    return List<ToolCallContent>.unmodifiable(out);
  }

  static Map<String, Object?>? _toolContentToJson(ToolCallContent item) =>
      switch (item) {
        ToolCallDiffContent(:final path, :final oldText, :final newText) =>
          <String, Object?>{
            'type': 'diff',
            'path': path,
            'oldText': ?oldText,
            'newText': newText,
          },
        ToolCallTerminalContent(
          :final terminalId,
          :final command,
          :final output,
          :final exitCode,
        ) =>
          <String, Object?>{
            'type': 'terminal',
            'terminalId': terminalId,
            'command': ?command,
            'output': ?output,
            'exitCode': ?exitCode,
          },
        ToolCallBlockContent(:final block) => <String, Object?>{
          'type': 'content',
          'content': block.toJson(),
        },
        ToolCallUnknownContent() => null,
      };

  static List<ToolCallContent> _applyTerminalPatch(
    List<ToolCallContent> content, {
    required String terminalId,
    String? delta,
    int? exitCode,
  }) {
    final copy = List<ToolCallContent>.of(content);
    for (var i = 0; i < copy.length; i++) {
      final item = copy[i];
      if (item is ToolCallTerminalContent && item.terminalId == terminalId) {
        copy[i] = ToolCallTerminalContent(
          terminalId: terminalId,
          command: item.command,
          output: delta != null ? '${item.output ?? ''}$delta' : item.output,
          exitCode: exitCode ?? item.exitCode,
        );
        return copy;
      }
    }
    copy.add(
      ToolCallTerminalContent(
        terminalId: terminalId,
        output: delta,
        exitCode: exitCode,
      ),
    );
    return copy;
  }

  static SessionUsage _parseUsage(Map<String, Object?> json) =>
      SessionUsage.fromJson(json);

  static Map<String, ProviderSessionAffinity> _parseAffinities(
    Map<String, Object?> raw,
  ) {
    final out = <String, ProviderSessionAffinity>{};
    for (final entry in raw.entries) {
      if (entry.value is! Map) continue;
      final m = _toStringMap(entry.value! as Map);
      final acpSid = m['acpSessionId'] as String?;
      if (acpSid == null || acpSid.isEmpty) continue;
      out[entry.key] = ProviderSessionAffinity(
        acpSessionId: acpSid,
        syncedEntryCount: _asInt(m['syncedEntryCount']) ?? 0,
        branchId: m['branchId'] as String?,
        mainlineEpoch: _asInt(m['mainlineEpoch']) ?? 0,
        syncedUpToEntryId: m['syncedUpToEntryId'] as String?,
        invalidated: m['invalidated'] == true,
      );
    }
    return Map<String, ProviderSessionAffinity>.unmodifiable(out);
  }

  static List<SideBranch> _parseSideBranches(List<Object?> raw) {
    final out = <SideBranch>[];
    for (final item in raw.whereType<Map<Object?, Object?>>()) {
      out.add(SideBranch.fromJson(_toStringMap(item)));
    }
    return out;
  }

  static List<BranchHandle> _parseBranchHandles(List<Object?> raw) {
    final out = <BranchHandle>[];
    for (final item in raw.whereType<Map<Object?, Object?>>()) {
      out.add(BranchHandle.fromJson(_toStringMap(item)));
    }
    return out;
  }

  static List<QueuedPromptItem> _parseQueuedPrompts(List<Object?> raw) {
    final out = <QueuedPromptItem>[];
    for (final item in raw.whereType<Map<Object?, Object?>>()) {
      final m = _toStringMap(item);
      final rawChain = m['delegationChain'];
      final chain = rawChain is List
          ? rawChain.whereType<String>().toList(growable: false)
          : const <String>[];
      final rawAtts = m['attachments'];
      final attachments = <ComposerAttachment>[];
      if (rawAtts is List) {
        for (var i = 0; i < rawAtts.length; i++) {
          final rawAtt = rawAtts[i];
          if (rawAtt is! Map<Object?, Object?>) continue;
          final am = _toStringMap(rawAtt);
          attachments.add(_parseQueuedAttachment(am, i));
        }
      }
      final configOverrides = <String, String>{};
      final rawCfg = m['configOverrides'];
      if (rawCfg is Map) {
        for (final entry in rawCfg.entries) {
          final k = entry.key?.toString().trim() ?? '';
          final v = entry.value?.toString() ?? '';
          if (k.isNotEmpty && v.isNotEmpty) configOverrides[k] = v;
        }
      }
      final restoreConfig = <String, String>{};
      final rawRestore = m['restoreConfigAfterTurn'];
      if (rawRestore is Map) {
        for (final entry in rawRestore.entries) {
          final k = entry.key?.toString().trim() ?? '';
          final v = entry.value?.toString() ?? '';
          if (k.isNotEmpty && v.isNotEmpty) restoreConfig[k] = v;
        }
      }
      final createdMs = _asInt(m['createdAtMs']);
      final createdAt =
          _parseDateTime(m['createdAt']) ??
          (createdMs != null
              ? DateTime.fromMillisecondsSinceEpoch(createdMs)
              : DateTime.now());
      out.add(
        QueuedPromptItem(
          id: (m['id'] as String?) ?? '',
          text: (m['text'] as String?) ?? '',
          attachments: List<ComposerAttachment>.unmodifiable(attachments),
          workflowModeName: m['workflowModeName'] as String?,
          createdAt: createdAt,
          sourceSessionId: _nonEmptyString(m['sourceSessionId']),
          sourceSessionTitle: _nonEmptyString(m['sourceSessionTitle']),
          delegationChain: chain,
          isChildCompletionNotification:
              m['isChildCompletionNotification'] == true,
          configOverrides: Map<String, String>.unmodifiable(configOverrides),
          restoreConfigAfterTurn: Map<String, String>.unmodifiable(
            restoreConfig,
          ),
          turnMeta: HostTurnMeta.tryFromJson(m['turnMeta']),
        ),
      );
    }
    return out;
  }

  static ComposerAttachment _parseQueuedAttachment(
    Map<String, Object?> am,
    int index,
  ) {
    final kindWire = (am['kind'] as String?)?.trim().toLowerCase() ?? 'file';
    final kind = switch (kindWire) {
      'folder' => ComposerAttachmentKind.folder,
      'image' => ComposerAttachmentKind.image,
      'session' => ComposerAttachmentKind.session,
      'quote' => ComposerAttachmentKind.quote,
      _ => ComposerAttachmentKind.file,
    };
    final rawEntryIds = am['sourceEntryIds'];
    final entryIds = rawEntryIds is List
        ? rawEntryIds
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(growable: false)
        : const <String>[];
    return ComposerAttachment(
      id: (am['id'] as String?) ?? 'att-$index-${am['displayName'] ?? ''}',
      kind: kind,
      displayName: (am['displayName'] as String?) ?? 'Attachment',
      path: am['path'] as String?,
      relativePath: am['relativePath'] as String?,
      mimeType: am['mimeType'] as String?,
      byteSize: (am['byteSize'] as num?)?.toInt(),
      sourceSessionId: am['sourceSessionId'] as String?,
      sourceEntryId: am['sourceEntryId'] as String?,
      sourceEntryIds: entryIds,
      turnIndex: (am['turnIndex'] as num?)?.toInt(),
      endTurnIndex: (am['endTurnIndex'] as num?)?.toInt(),
      quotedText: am['quotedText'] as String?,
      comment: am['comment'] as String?,
      projectName: am['projectName'] as String?,
      workspacePath: am['workspacePath'] as String?,
    );
  }

  static List<SubagentRecord> _parseSubagents(List<Object?> raw) {
    final out = <SubagentRecord>[];
    for (final item in raw.whereType<Map<Object?, Object?>>()) {
      final m = _toStringMap(item);
      final id = (m['id'] as String?)?.trim() ?? '';
      if (id.isEmpty) continue;
      out.add(
        SubagentRecord(
          id: id,
          title: _nonEmptyString(m['title']),
          description: _nonEmptyString(m['description']),
          status: SubagentStatus.fromWire(m['status'] as String?),
          parentToolCallId: _nonEmptyString(m['parentToolCallId']),
          cwd: _nonEmptyString(m['cwd']),
          startedAt: _nonEmptyString(m['startedAt']),
          completedAt: _nonEmptyString(m['completedAt']),
          entryCount: (_asInt(m['entryCount']) ?? 0).clamp(0, 1 << 30),
        ),
      );
    }
    return out;
  }

  static List<BackgroundTaskItem> _parseBackgroundTasks(List<Object?> raw) {
    final out = <BackgroundTaskItem>[];
    for (final item in raw.whereType<Map<Object?, Object?>>()) {
      final m = _toStringMap(item);
      final id = (m['id'] as String?)?.trim() ?? '';
      if (id.isEmpty) continue;
      out.add(
        BackgroundTaskItem(
          id: id,
          toolCallId: m['toolCallId'] as String?,
          title: (m['title'] as String?) ?? id,
          kind: BackgroundTaskKind.fromWire(m['kind'] as String?),
          status: (m['status'] as String?) ?? 'running',
          startedAt: _parseDateTime(m['startedAt']),
          detail: m['detail'] as String?,
        ),
      );
    }
    return out;
  }

  static SessionStatus _parseSessionStatus(String raw) => switch (raw) {
    'running' => SessionStatus.running,
    'connecting' => SessionStatus.connecting,
    'needsPermission' ||
    'needs_permission' ||
    'awaitingApproval' => SessionStatus.needsPermission,
    'error' => SessionStatus.error,
    _ => SessionStatus.idle,
  };

  static AgentActivityState _parseActivityState(String raw) => switch (raw) {
    'thinking' => AgentActivityState.thinking,
    'talking' => AgentActivityState.talking,
    'working' => AgentActivityState.working,
    'needsPermission' ||
    'needs_permission' => AgentActivityState.needsPermission,
    'done' => AgentActivityState.done,
    'error' => AgentActivityState.error,
    _ => AgentActivityState.idle,
  };

  static PromptQueuePauseReason _parseQueuePauseReason(String raw) =>
      switch (raw) {
        'cancelled' => PromptQueuePauseReason.cancelled,
        'error' => PromptQueuePauseReason.error,
        'pendingPermission' ||
        'pending_permission' => PromptQueuePauseReason.pendingPermission,
        'pendingQuestion' ||
        'pending_question' => PromptQueuePauseReason.pendingQuestion,
        'restored' => PromptQueuePauseReason.restored,
        'manual' => PromptQueuePauseReason.manual,
        _ => PromptQueuePauseReason.none,
      };

  static PendingPermission? _parsePendingPermission(
    Map<String, Object?> payload,
    String sessionId,
  ) {
    final rawPerm = payload['permission'];
    if (rawPerm is! Map) return null;
    final perm = _toStringMap(rawPerm);
    final toolCall = perm['toolCall'] is Map
        ? Map<String, Object?>.of(_toStringMap(perm['toolCall']! as Map))
        : <String, Object?>{};
    if (perm['toolCallId'] is String && !toolCall.containsKey('toolCallId')) {
      toolCall['toolCallId'] = perm['toolCallId'];
    }
    if (perm['toolName'] is String && !toolCall.containsKey('toolName')) {
      toolCall['toolName'] = perm['toolName'];
    }
    if (perm['title'] is String && !toolCall.containsKey('title')) {
      toolCall['title'] = perm['title'];
    }
    if (perm['kind'] is String && !toolCall.containsKey('kind')) {
      toolCall['kind'] = perm['kind'];
    }
    if (perm['commandPreview'] is String && !toolCall.containsKey('rawInput')) {
      toolCall['rawInput'] = <String, Object?>{
        'command': perm['commandPreview'],
      };
    }
    final options = <PermissionOption>[];
    if (perm['options'] is List) {
      for (final o
          in (perm['options']! as List).whereType<Map<Object?, Object?>>()) {
        final om = _toStringMap(o);
        options.add(
          PermissionOption(
            optionId: (om['optionId'] as String?) ?? '',
            name: (om['name'] as String?) ?? '',
            kind: (om['kind'] as String?) ?? 'allow_once',
          ),
        );
      }
    }
    return PendingPermission(
      request: PermissionRequest(
        sessionId: sessionId,
        toolCall: toolCall,
        options: options,
      ),
      receivedAt: _parseDateTime(payload['receivedAt']) ?? DateTime.now(),
      branchId: payload['branchId'] as String?,
    );
  }

  static PendingQuestionPrompt? _parsePendingQuestion(
    Map<String, Object?> payload,
  ) {
    final rawQ = payload['question'];
    if (rawQ is! Map) return null;
    try {
      final elicit = ElicitationRequest.fromJson(_toStringMap(rawQ));
      return PendingQuestionPrompt.fromElicitationRequest(
        elicit,
        now: _parseDateTime(payload['receivedAt']) ?? DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }
}
