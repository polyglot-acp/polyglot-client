part of 'hub_catalog_types.dart';

// ---------------------------------------------------------------------------
// Wire Payloads: Snapshot, Entries Page, Detail Get/Result, Delta, Approvals, Diffs
// ---------------------------------------------------------------------------

/// Strict ADR 0007 `session.snapshot` payload (`<= 256 KiB` outer envelope).
@immutable
final class CatalogSessionSnapshot {
  const CatalogSessionSnapshot({
    required this.header,
    required this.seq,
    required this.entries,
    required this.totalEntryCount,
    required this.hasMoreBefore,
    required this.nextBeforeCursor,
    required this.pendingApprovalIds,
    this.acpSessionId,
    this.providerSessions = const <String, Object?>{},
    this.mainlineEpoch = 0,
    this.sideBranches = const <Map<String, Object?>>[],
    this.branchHandles = const <Map<String, Object?>>[],
    this.subagents = const <SubagentRecord>[],
    this.bypassPermissions = false,
    this.configOptions = const <Map<String, Object?>>[],
    this.availableCommands = const <Map<String, Object?>>[],
    this.plan = const <Map<String, Object?>>[],
    this.activeGoal,
    this.usage,
    this.lastStopReason,
    this.error,
    this.recoveryNotice,
    this.deletedFilePaths = const <String>[],
    this.queuedPrompts = const <Map<String, Object?>>[],
    this.isQueuePaused = false,
    this.queuePauseReason,
    this.steerPhase,
    this.steerBuffer = const <Map<String, Object?>>[],
    this.backgroundTasks = const <Map<String, Object?>>[],
    this.touchedFiles = const <ToolFileChangeSummary>[],
  });

  factory CatalogSessionSnapshot.fromJson(Map<String, Object?> json) {
    _forbidKeys(
      json,
      const <String>[
        'consolidatedDiffs',
        'pendingApprovals',
        'pendingPermission',
        'pendingQuestion',
      ],
      'session.snapshot',
    );
    final header = _reqMap(json, 'header');
    final seq = _reqInt(json, 'seq', min: 0);
    final entries = _parseMapList(
      _reqList(json, 'entries'),
      'session.snapshot.entries',
    ).map(CatalogEntry.fromJson).toList(growable: false);
    final totalEntryCount = _reqInt(json, 'totalEntryCount', min: 0);
    final hasMoreBefore = _reqBool(json, 'hasMoreBefore');
    final rawCursor = _reqNullableMap(json, 'nextBeforeCursor');
    final nextBeforeCursor =
        rawCursor == null ? null : CatalogPageCursor.fromJson(rawCursor);
    final pendingApprovalIds = _parseStringList(
      _reqList(json, 'pendingApprovalIds'),
      'session.snapshot.pendingApprovalIds',
    );

    final queuedPrompts = _optList(json, 'queuedPrompts') == null
        ? const <Map<String, Object?>>[]
        : _parseMapList(_optList(json, 'queuedPrompts')!, 'queuedPrompts');
    for (final q in queuedPrompts) {
      final atts = _optList(q, 'attachments');
      if (atts != null) {
        _validateNoInlineAttachmentBytes(_parseMapList(atts, 'queued.attachments'));
      }
    }
    final steerBuffer = _optList(json, 'steerBuffer') == null
        ? const <Map<String, Object?>>[]
        : _parseMapList(_optList(json, 'steerBuffer')!, 'steerBuffer');
    for (final s in steerBuffer) {
      final atts = _optList(s, 'attachments');
      if (atts != null) {
        _validateNoInlineAttachmentBytes(_parseMapList(atts, 'steer.attachments'));
      }
    }
    final rawTouched = _optList(json, 'touchedFiles');
    final touchedFiles = rawTouched == null
        ? const <ToolFileChangeSummary>[]
        : _parseMapList(rawTouched, 'touchedFiles')
              .map(ToolFileChangeSummary.fromJson)
              .toList(growable: false);

    return CatalogSessionSnapshot(
      header: header,
      seq: seq,
      entries: List<CatalogEntry>.unmodifiable(entries),
      totalEntryCount: totalEntryCount,
      hasMoreBefore: hasMoreBefore,
      nextBeforeCursor: nextBeforeCursor,
      pendingApprovalIds: pendingApprovalIds,
      acpSessionId: _optString(json, 'acpSessionId'),
      providerSessions:
          _optMap(json, 'providerSessions') ?? const <String, Object?>{},
      mainlineEpoch: _optInt(json, 'mainlineEpoch', min: 0) ?? 0,
      sideBranches: _optList(json, 'sideBranches') == null
          ? const <Map<String, Object?>>[]
          : _parseMapList(_optList(json, 'sideBranches')!, 'sideBranches'),
      branchHandles: _optList(json, 'branchHandles') == null
          ? const <Map<String, Object?>>[]
          : _parseMapList(_optList(json, 'branchHandles')!, 'branchHandles'),
      subagents: _optList(json, 'subagents') == null
          ? const <SubagentRecord>[]
          : List<SubagentRecord>.unmodifiable(
              _parseMapList(_optList(json, 'subagents')!, 'subagents')
                  .map(SubagentRecord.fromJson),
            ),
      bypassPermissions: _optBool(json, 'bypassPermissions') ?? false,
      configOptions: _optList(json, 'configOptions') == null
          ? const <Map<String, Object?>>[]
          : _parseMapList(_optList(json, 'configOptions')!, 'configOptions'),
      availableCommands: _optList(json, 'availableCommands') == null
          ? const <Map<String, Object?>>[]
          : _parseMapList(
              _optList(json, 'availableCommands')!,
              'availableCommands',
            ),
      plan: _optList(json, 'plan') == null
          ? const <Map<String, Object?>>[]
          : _parseMapList(_optList(json, 'plan')!, 'plan'),
      activeGoal: _optMap(json, 'activeGoal'),
      usage: _optMap(json, 'usage'),
      lastStopReason: _optString(json, 'lastStopReason'),
      error: _optMap(json, 'error'),
      recoveryNotice: _optString(json, 'recoveryNotice'),
      deletedFilePaths: _optList(json, 'deletedFilePaths') == null
          ? const <String>[]
          : _parseStringList(
              _optList(json, 'deletedFilePaths')!,
              'deletedFilePaths',
            ),
      queuedPrompts: queuedPrompts,
      isQueuePaused: _optBool(json, 'isQueuePaused') ?? false,
      queuePauseReason: _optString(json, 'queuePauseReason'),
      steerPhase: _optString(json, 'steerPhase'),
      steerBuffer: steerBuffer,
      backgroundTasks: _optList(json, 'backgroundTasks') == null
          ? const <Map<String, Object?>>[]
          : _parseMapList(_optList(json, 'backgroundTasks')!, 'backgroundTasks'),
      touchedFiles: List<ToolFileChangeSummary>.unmodifiable(touchedFiles),
    );
  }

  final Map<String, Object?> header;
  final int seq;
  final List<CatalogEntry> entries;
  final int totalEntryCount;
  final bool hasMoreBefore;
  final CatalogPageCursor? nextBeforeCursor;
  final List<String> pendingApprovalIds;
  final String? acpSessionId;
  final Map<String, Object?> providerSessions;
  final int mainlineEpoch;
  final List<Map<String, Object?>> sideBranches;
  final List<Map<String, Object?>> branchHandles;
  final List<SubagentRecord> subagents;
  final bool bypassPermissions;
  final List<Map<String, Object?>> configOptions;
  final List<Map<String, Object?>> availableCommands;
  final List<Map<String, Object?>> plan;
  final Map<String, Object?>? activeGoal;
  final Map<String, Object?>? usage;
  final String? lastStopReason;
  final Map<String, Object?>? error;
  final String? recoveryNotice;
  final List<String> deletedFilePaths;
  final List<Map<String, Object?>> queuedPrompts;
  final bool isQueuePaused;
  final String? queuePauseReason;
  final String? steerPhase;
  final List<Map<String, Object?>> steerBuffer;
  final List<Map<String, Object?>> backgroundTasks;
  final List<ToolFileChangeSummary> touchedFiles;

  CatalogSessionSnapshot copyWith({
    int? seq,
    List<CatalogEntry>? entries,
    bool? hasMoreBefore,
    CatalogPageCursor? nextBeforeCursor,
    bool clearNextBeforeCursor = false,
    List<String>? pendingApprovalIds,
    List<SubagentRecord>? subagents,
  }) => CatalogSessionSnapshot(
    header: header,
    seq: seq ?? this.seq,
    entries: entries ?? this.entries,
    totalEntryCount: totalEntryCount,
    hasMoreBefore: hasMoreBefore ?? this.hasMoreBefore,
    nextBeforeCursor: clearNextBeforeCursor
        ? null
        : (nextBeforeCursor ?? this.nextBeforeCursor),
    pendingApprovalIds: pendingApprovalIds ?? this.pendingApprovalIds,
    acpSessionId: acpSessionId,
    providerSessions: providerSessions,
    mainlineEpoch: mainlineEpoch,
    sideBranches: sideBranches,
    branchHandles: branchHandles,
    subagents: subagents ?? this.subagents,
    bypassPermissions: bypassPermissions,
    configOptions: configOptions,
    availableCommands: availableCommands,
    plan: plan,
    activeGoal: activeGoal,
    usage: usage,
    lastStopReason: lastStopReason,
    error: error,
    recoveryNotice: recoveryNotice,
    deletedFilePaths: deletedFilePaths,
    queuedPrompts: queuedPrompts,
    isQueuePaused: isQueuePaused,
    queuePauseReason: queuePauseReason,
    steerPhase: steerPhase,
    steerBuffer: steerBuffer,
    backgroundTasks: backgroundTasks,
    touchedFiles: touchedFiles,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'header': header,
    'seq': seq,
    'acpSessionId': ?acpSessionId,
    if (providerSessions.isNotEmpty) 'providerSessions': providerSessions,
    if (mainlineEpoch != 0) 'mainlineEpoch': mainlineEpoch,
    if (sideBranches.isNotEmpty) 'sideBranches': sideBranches,
    if (branchHandles.isNotEmpty) 'branchHandles': branchHandles,
    if (subagents.isNotEmpty)
      'subagents': subagents.map((s) => s.toJson()).toList(growable: false),
    'entries': entries.map((e) => e.toJson()).toList(growable: false),
    'totalEntryCount': totalEntryCount,
    'hasMoreBefore': hasMoreBefore,
    'nextBeforeCursor': nextBeforeCursor?.toJson(),
    'pendingApprovalIds': pendingApprovalIds,
    if (bypassPermissions) 'bypassPermissions': true,
    if (configOptions.isNotEmpty) 'configOptions': configOptions,
    if (availableCommands.isNotEmpty) 'availableCommands': availableCommands,
    if (plan.isNotEmpty) 'plan': plan,
    'activeGoal': ?activeGoal,
    'usage': ?usage,
    'lastStopReason': ?lastStopReason,
    'error': ?error,
    'recoveryNotice': ?recoveryNotice,
    if (deletedFilePaths.isNotEmpty) 'deletedFilePaths': deletedFilePaths,
    if (queuedPrompts.isNotEmpty) 'queuedPrompts': queuedPrompts,
    if (isQueuePaused) 'isQueuePaused': true,
    'queuePauseReason': ?queuePauseReason,
    if (steerPhase != null && steerPhase != 'idle') 'steerPhase': steerPhase,
    if (steerBuffer.isNotEmpty) 'steerBuffer': steerBuffer,
    if (backgroundTasks.isNotEmpty) 'backgroundTasks': backgroundTasks,
    if (touchedFiles.isNotEmpty)
      'touchedFiles': touchedFiles.map((f) => f.toJson()).toList(growable: false),
  };
}

/// `session.entries.page` reverse catalog pagination request.
@immutable
final class SessionEntriesPageRequest {
  const SessionEntriesPageRequest({
    required this.nodeId,
    required this.sessionId,
    required this.beforeCursor,
    this.maxEntries,
  });

  factory SessionEntriesPageRequest.fromJson(Map<String, Object?> json) {
    _forbidKeys(
      json,
      const <String>['beforeSeq', 'limit'],
      'session.entries.page (legacy fields forbidden)',
    );
    final rawCursor = _reqNullableMap(json, 'beforeCursor');
    return SessionEntriesPageRequest(
      nodeId: _reqString(json, 'nodeId', nonEmpty: true),
      sessionId: _reqString(json, 'sessionId', nonEmpty: true),
      beforeCursor:
          rawCursor == null ? null : CatalogPageCursor.fromJson(rawCursor),
      maxEntries: _optInt(json, 'maxEntries', min: 1),
    );
  }

  final String nodeId;
  final String sessionId;
  final CatalogPageCursor? beforeCursor;
  final int? maxEntries;

  Map<String, Object?> toJson() => <String, Object?>{
    'nodeId': nodeId,
    'sessionId': sessionId,
    'beforeCursor': beforeCursor?.toJson(),
    'maxEntries': ?maxEntries,
  };
}

/// `session.entries.page.result` reverse catalog pagination response.
@immutable
final class SessionEntriesPageResult {
  const SessionEntriesPageResult({
    required this.sessionId,
    required this.entries,
    required this.totalEntryCount,
    required this.hasMoreBefore,
    required this.nextBeforeCursor,
  });

  factory SessionEntriesPageResult.fromJson(Map<String, Object?> json) {
    final rawCursor = _reqNullableMap(json, 'nextBeforeCursor');
    return SessionEntriesPageResult(
      sessionId: _reqString(json, 'sessionId', nonEmpty: true),
      entries: _parseMapList(
        _reqList(json, 'entries'),
        'session.entries.page.result.entries',
      ).map(CatalogEntry.fromJson).toList(growable: false),
      totalEntryCount: _reqInt(json, 'totalEntryCount', min: 0),
      hasMoreBefore: _reqBool(json, 'hasMoreBefore'),
      nextBeforeCursor:
          rawCursor == null ? null : CatalogPageCursor.fromJson(rawCursor),
    );
  }

  final String sessionId;
  final List<CatalogEntry> entries;
  final int totalEntryCount;
  final bool hasMoreBefore;
  final CatalogPageCursor? nextBeforeCursor;

  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'entries': entries.map((e) => e.toJson()).toList(growable: false),
    'totalEntryCount': totalEntryCount,
    'hasMoreBefore': hasMoreBefore,
    'nextBeforeCursor': nextBeforeCursor?.toJson(),
  };
}

/// `session.entry.detail.get` on-demand detail pull request.
@immutable
final class SessionEntryDetailGetRequest {
  const SessionEntryDetailGetRequest({
    required this.nodeId,
    required this.sessionId,
    required this.target,
    required this.cursor,
    this.kinds,
    this.ifNoneMatchTag,
  });

  factory SessionEntryDetailGetRequest.fromJson(Map<String, Object?> json) {
    final rawKinds = _optList(json, 'kinds');
    final kinds = rawKinds?.map((k) => DetailKind.parseStrict(k, 'kinds[]')).toList(growable: false);
    final rawCursor = _reqNullableMap(json, 'cursor');
    return SessionEntryDetailGetRequest(
      nodeId: _reqString(json, 'nodeId', nonEmpty: true),
      sessionId: _reqString(json, 'sessionId', nonEmpty: true),
      target: DetailTarget.fromJson(_reqMap(json, 'target')),
      kinds: kinds == null ? null : List<DetailKind>.unmodifiable(kinds),
      cursor: rawCursor == null ? null : DetailPageCursor.fromJson(rawCursor),
      ifNoneMatchTag: _optString(json, 'ifNoneMatchTag'),
    );
  }

  final String nodeId;
  final String sessionId;
  final DetailTarget target;
  final List<DetailKind>? kinds;
  final DetailPageCursor? cursor;
  final String? ifNoneMatchTag;

  Map<String, Object?> toJson() => <String, Object?>{
    'nodeId': nodeId,
    'sessionId': sessionId,
    'target': target.toJson(),
    if (kinds != null)
      'kinds': kinds!.map((k) => k.wireName).toList(growable: false),
    'cursor': cursor?.toJson(),
    'ifNoneMatchTag': ?ifNoneMatchTag,
  };
}

/// `session.entry.detail.result` paginated detail response.
@immutable
final class SessionEntryDetailResult {
  const SessionEntryDetailResult({
    required this.sessionId,
    required this.target,
    required this.detailTag,
    required this.notModified,
    required this.resetToStart,
    required this.items,
    required this.hasMore,
    required this.nextCursor,
  });

  factory SessionEntryDetailResult.fromJson(Map<String, Object?> json) {
    final rawCursor = _reqNullableMap(json, 'nextCursor');
    return SessionEntryDetailResult(
      sessionId: _reqString(json, 'sessionId', nonEmpty: true),
      target: DetailTarget.fromJson(_reqMap(json, 'target')),
      detailTag: _reqString(json, 'detailTag', nonEmpty: true),
      notModified: _reqBool(json, 'notModified'),
      resetToStart: _reqBool(json, 'resetToStart'),
      items: _parseMapList(
        _reqList(json, 'items'),
        'session.entry.detail.result.items',
      ).map(DetailPageItem.fromJson).toList(growable: false),
      hasMore: _reqBool(json, 'hasMore'),
      nextCursor:
          rawCursor == null ? null : DetailPageCursor.fromJson(rawCursor),
    );
  }

  final String sessionId;
  final DetailTarget target;
  final String detailTag;
  final bool notModified;
  final bool resetToStart;
  final List<DetailPageItem> items;
  final bool hasMore;
  final DetailPageCursor? nextCursor;

  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'target': target.toJson(),
    'detailTag': detailTag,
    'notModified': notModified,
    'resetToStart': resetToStart,
    'items': items.map((i) => i.toJson()).toList(growable: false),
    'hasMore': hasMore,
    'nextCursor': nextCursor?.toJson(),
  };
}

/// Strict catalog `session.delta` payload (`ADR 0007 §4.4`).
@immutable
final class CatalogSessionDelta {
  const CatalogSessionDelta({
    required this.sessionId,
    required this.seq,
    required this.ops,
    this.coalesceWindowMs = 16,
  });

  factory CatalogSessionDelta.fromJson(Map<String, Object?> json) {
    final sessionId = _reqString(json, 'sessionId', nonEmpty: true);
    final seq = _reqInt(json, 'seq', min: 1);
    final coalesceWindowMs = _optInt(json, 'coalesceWindowMs', min: 0) ?? 16;
    final rawOps = _parseMapList(_reqList(json, 'ops'), 'session.delta.ops');
    if (rawOps.isEmpty) {
      throw const FormatException('session.delta.ops must be non-empty.');
    }
    for (final op in rawOps) {
      validateCatalogDeltaOp(op);
    }
    return CatalogSessionDelta(
      sessionId: sessionId,
      seq: seq,
      coalesceWindowMs: coalesceWindowMs,
      ops: rawOps,
    );
  }

  final String sessionId;
  final int seq;
  final int coalesceWindowMs;
  final List<Map<String, Object?>> ops;

  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'seq': seq,
    'coalesceWindowMs': coalesceWindowMs,
    'ops': ops,
  };

  /// Strictly validates one catalog `session.delta` operation, rejecting
  /// missing required catalog fields or forbidden legacy heavy fields.
  static void validateCatalogDeltaOp(Map<String, Object?> op) {
    final kind = _reqString(op, 'op', nonEmpty: true);
    switch (kind) {
      case 'entry_append':
        CatalogEntry.fromJson(_reqMap(op, 'entry'));
      case 'entry_update':
        _reqString(op, 'entryId', nonEmpty: true);
        CatalogEntry.fromJson(_reqMap(op, 'entry'));
      case 'text_append':
        _reqString(op, 'entryId', nonEmpty: true);
        final field = _reqString(op, 'field');
        if (field != 'text') {
          throw FormatException(
            'Catalog text_append only allows field="text" (got "$field").',
          );
        }
        _reqString(op, 'delta');
      case 'entry_finalize':
        _reqString(op, 'entryId', nonEmpty: true);
      case 'tool_call_patch':
        _forbidKeys(
          op,
          const <String>[
            'rawInput',
            'rawOutput',
            'content',
            'locations',
            'terminalOutputDelta',
            'terminalExitCode',
          ],
          'CatalogDeltaOp.tool_call_patch',
        );
        _reqString(op, 'entryId', nonEmpty: true);
        _reqString(op, 'toolCallId', nonEmpty: true);
        _reqString(op, 'detailTag', nonEmpty: true);
        if (op['kind'] != null) {
          ToolCallKind.parseStrict(op['kind'], 'tool_call_patch.kind');
        }
        if (op['changedFiles'] != null) {
          for (final f in _parseMapList(
            _reqList(op, 'changedFiles'),
            'tool_call_patch.changedFiles',
          )) {
            ToolFileChangeSummary.fromJson(f);
          }
        }
        if (op['details'] != null) {
          for (final d in _parseMapList(
            _reqList(op, 'details'),
            'tool_call_patch.details',
          )) {
            DetailPartSummary.fromJson(d);
          }
        }
        if (op['portal'] != null) {
          SessionPortalMeta.fromJson(_reqMap(op, 'portal'));
        }
      case 'thought_patch':
        _forbidKeys(op, const <String>['text', 'delta'], 'thought_patch');
        _reqString(op, 'entryId', nonEmpty: true);
        for (final d in _parseMapList(
          _reqList(op, 'details'),
          'thought_patch.details',
        )) {
          DetailPartSummary.fromJson(d);
        }
        _reqString(op, 'detailTag', nonEmpty: true);
      case 'local_shell_patch':
        _forbidKeys(op, const <String>['stdout', 'stderr'], 'local_shell_patch');
        _reqString(op, 'entryId', nonEmpty: true);
        for (final d in _parseMapList(
          _reqList(op, 'details'),
          'local_shell_patch.details',
        )) {
          DetailPartSummary.fromJson(d);
        }
        _reqString(op, 'detailTag', nonEmpty: true);
      case 'queue_replace':
        for (final q in _parseMapList(
          _reqList(op, 'queuedPrompts'),
          'queue_replace.queuedPrompts',
        )) {
          final atts = _optList(q, 'attachments');
          if (atts != null) {
            _validateNoInlineAttachmentBytes(
              _parseMapList(atts, 'queue_replace.attachments'),
            );
          }
        }
        _reqBool(op, 'isPaused');
      case 'steer_state_update':
        _reqString(op, 'phase', nonEmpty: true);
        final buf = _optList(op, 'bufferedPrompts');
        if (buf != null) {
          for (final q in _parseMapList(buf, 'steer_state_update.bufferedPrompts')) {
            final atts = _optList(q, 'attachments');
            if (atts != null) {
              _validateNoInlineAttachmentBytes(
                _parseMapList(atts, 'steer_state_update.attachments'),
              );
            }
          }
        }
      case 'plan_replace':
        _reqList(op, 'entries');
      case 'goal_update':
        if (!op.containsKey('goal')) {
          throw const FormatException('goal_update requires "goal".');
        }
      case 'usage_update':
        _reqMap(op, 'usage');
      case 'config_options_replace':
        _reqList(op, 'configOptions');
      case 'commands_replace':
        _reqList(op, 'commands');
      case 'status_update':
        _reqString(op, 'status', nonEmpty: true);
        _reqString(op, 'activityState', nonEmpty: true);
      case 'session_meta_update':
        break;
      case 'background_tasks_replace':
        _reqList(op, 'tasks');
      case 'mainline_reset':
        _reqString(op, 'anchorEntryId', nonEmpty: true);
        _reqInt(op, 'previousEpoch', min: 0);
        _reqInt(op, 'mainlineEpoch', min: 0);
        _reqList(op, 'detachedEntryIds');
        _reqList(op, 'detachedBranchIds');
      case 'mainline_undo_reset':
        _reqInt(op, 'restoredEpoch', min: 0);
        _reqInt(op, 'mainlineEpoch', min: 0);
        _reqList(op, 'restoredEntryIds');
        _reqList(op, 'restoredBranchIds');
      case 'side_branches_replace':
        _reqList(op, 'sideBranches');
      case 'branch_handles_replace':
        _reqList(op, 'branchHandles');
      case 'subagents_replace':
        for (final s in _parseMapList(
          _reqList(op, 'subagents'),
          'subagents_replace.subagents',
        )) {
          SubagentRecord.fromJson(s);
        }
      case 'affinities_replace':
      case 'title_update':
        throw FormatException(
          'Legacy op "$kind" is forbidden on the ADR 0007 catalog wire.',
        );
      default:
        throw FormatException('Unknown CatalogDeltaOp "$kind".');
    }
  }
}

/// Catalog-only `session.branch.peek.result` payload.
@immutable
final class CatalogSessionBranchPeekResult {
  const CatalogSessionBranchPeekResult({
    required this.sessionId,
    required this.mainlineEpoch,
    required this.mainlineDelta,
    required this.siblingSummaries,
    this.peerEntries,
  });

  factory CatalogSessionBranchPeekResult.fromJson(Map<String, Object?> json) {
    final rawPeer = _optList(json, 'peerEntries');
    return CatalogSessionBranchPeekResult(
      sessionId: _reqString(json, 'sessionId', nonEmpty: true),
      mainlineEpoch: _reqInt(json, 'mainlineEpoch', min: 0),
      mainlineDelta: _parseMapList(
        _reqList(json, 'mainlineDelta'),
        'mainlineDelta',
      ).map(CatalogEntry.fromJson).toList(growable: false),
      siblingSummaries: _parseMapList(
        _reqList(json, 'siblingSummaries'),
        'siblingSummaries',
      ),
      peerEntries: rawPeer == null
          ? null
          : _parseMapList(rawPeer, 'peerEntries')
                .map(CatalogEntry.fromJson)
                .toList(growable: false),
    );
  }

  final String sessionId;
  final int mainlineEpoch;
  final List<CatalogEntry> mainlineDelta;
  final List<Map<String, Object?>> siblingSummaries;
  final List<CatalogEntry>? peerEntries;

  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'mainlineEpoch': mainlineEpoch,
    'mainlineDelta': mainlineDelta.map((e) => e.toJson()).toList(growable: false),
    'siblingSummaries': siblingSummaries,
    if (peerEntries != null)
      'peerEntries': peerEntries!.map((e) => e.toJson()).toList(growable: false),
  };
}

// ---------------------------------------------------------------------------
// Paginated Approvals & PendingQuestionPayload (Network Wire Only)
// ---------------------------------------------------------------------------

/// Wire option inside [WireUserQuestionItem].
@immutable
final class WireUserQuestionOption {
  const WireUserQuestionOption({
    required this.value,
    required this.label,
    this.description,
    this.isRecommended = false,
  });

  factory WireUserQuestionOption.fromJson(Map<String, Object?> json) =>
      WireUserQuestionOption(
        value: _reqString(json, 'value', nonEmpty: true),
        label: _reqString(json, 'label', nonEmpty: true),
        description: _optString(json, 'description'),
        isRecommended: _optBool(json, 'isRecommended') ?? false,
      );

  final String value;
  final String label;
  final String? description;
  final bool isRecommended;

  Map<String, Object?> toJson() => <String, Object?>{
    'value': value,
    'label': label,
    'description': ?description,
    'isRecommended': isRecommended,
  };
}

/// Wire question item inside [PendingQuestionPayload].
@immutable
final class WireUserQuestionItem {
  const WireUserQuestionItem({
    required this.id,
    required this.question,
    this.header,
    this.options = const <WireUserQuestionOption>[],
    this.isMultiSelect = false,
    this.allowOther = true,
    this.customPlaceholder,
    this.isSecret = false,
    this.isBoolean = false,
    this.isNumeric = false,
    this.noteFieldId,
    this.otherSentinelValue,
  });

  factory WireUserQuestionItem.fromJson(Map<String, Object?> json) {
    final rawOpts = _optList(json, 'options');
    final options = rawOpts == null
        ? const <WireUserQuestionOption>[]
        : _parseMapList(rawOpts, 'question.options')
              .map(WireUserQuestionOption.fromJson)
              .toList(growable: false);
    return WireUserQuestionItem(
      id: _reqString(json, 'id', nonEmpty: true),
      question: _reqString(json, 'question', nonEmpty: true),
      header: _optString(json, 'header'),
      options: List<WireUserQuestionOption>.unmodifiable(options),
      isMultiSelect: _optBool(json, 'isMultiSelect') ?? false,
      allowOther: _optBool(json, 'allowOther') ?? true,
      customPlaceholder: _optString(json, 'customPlaceholder'),
      isSecret: _optBool(json, 'isSecret') ?? false,
      isBoolean: _optBool(json, 'isBoolean') ?? false,
      isNumeric: _optBool(json, 'isNumeric') ?? false,
      noteFieldId: _optString(json, 'noteFieldId'),
      otherSentinelValue: _optString(json, 'otherSentinelValue'),
    );
  }

  final String id;
  final String question;
  final String? header;
  final List<WireUserQuestionOption> options;
  final bool isMultiSelect;
  final bool allowOther;
  final String? customPlaceholder;
  final bool isSecret;
  final bool isBoolean;
  final bool isNumeric;
  final String? noteFieldId;
  final String? otherSentinelValue;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'question': question,
    'header': ?header,
    if (options.isNotEmpty)
      'options': options.map((o) => o.toJson()).toList(growable: false),
    'isMultiSelect': isMultiSelect,
    'allowOther': allowOther,
    'customPlaceholder': ?customPlaceholder,
    'isSecret': isSecret,
    'isBoolean': isBoolean,
    'isNumeric': isNumeric,
    'noteFieldId': ?noteFieldId,
    'otherSentinelValue': ?otherSentinelValue,
  };
}

/// Canonical wire `PendingQuestionPayload` transmitted in network
/// `approval.requested` frames (`ADR 0007 §4.7`).
@immutable
final class PendingQuestionPayload {
  const PendingQuestionPayload({
    required this.id,
    required this.mode,
    required this.questions,
    this.message,
    this.url,
  });

  factory PendingQuestionPayload.fromJson(Map<String, Object?> json) {
    _forbidKeys(
      json,
      const <String>['requestedSchema'],
      'PendingQuestionPayload (raw ElicitationRequest forbidden on wire)',
    );
    return PendingQuestionPayload(
      id: _reqString(json, 'id', nonEmpty: true),
      mode: PendingQuestionMode.parseStrict(
        json['mode'],
        'PendingQuestionPayload.mode',
      ),
      message: _optString(json, 'message'),
      url: _optString(json, 'url'),
      questions: _parseMapList(
        _reqList(json, 'questions'),
        'PendingQuestionPayload.questions',
      ).map(WireUserQuestionItem.fromJson).toList(growable: false),
    );
  }

  final String id;
  final PendingQuestionMode mode;
  final String? message;
  final String? url;
  final List<WireUserQuestionItem> questions;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'mode': mode.wireName,
    'message': ?message,
    'url': ?url,
    'questions': questions.map((q) => q.toJson()).toList(growable: false),
  };
}

/// Paginated wire permission approval payload bounded inside 256 KiB.
@immutable
final class PaginatedPendingPermissionPayload {
  const PaginatedPendingPermissionPayload({
    this.toolCallId,
    this.toolName,
    this.title,
    this.kind,
    this.commandPreview,
    required this.options,
    required this.changedFiles,
    required this.details,
    required this.inlineDetail,
    required this.hasMoreDetail,
    required this.nextDetailCursor,
    required this.totalDetailBytes,
  });

  factory PaginatedPendingPermissionPayload.fromJson(
    Map<String, Object?> json,
  ) {
    _forbidKeys(
      json,
      const <String>['toolCall'],
      'PaginatedPendingPermissionPayload (legacy raw toolCall forbidden)',
    );
    final rawCursor = _reqNullableMap(json, 'nextDetailCursor');
    return PaginatedPendingPermissionPayload(
      toolCallId: _optString(json, 'toolCallId'),
      toolName: _optString(json, 'toolName'),
      title: _optString(json, 'title'),
      kind: _optString(json, 'kind'),
      commandPreview: _optString(json, 'commandPreview'),
      options: _parseMapList(_reqList(json, 'options'), 'permission.options'),
      changedFiles: _parseMapList(
        _reqList(json, 'changedFiles'),
        'permission.changedFiles',
      ).map(ToolFileChangeSummary.fromJson).toList(growable: false),
      details: _parseMapList(
        _reqList(json, 'details'),
        'permission.details',
      ).map(DetailPartSummary.fromJson).toList(growable: false),
      inlineDetail: _parseMapList(
        _reqList(json, 'inlineDetail'),
        'permission.inlineDetail',
      ).map(DetailPageItem.fromJson).toList(growable: false),
      hasMoreDetail: _reqBool(json, 'hasMoreDetail'),
      nextDetailCursor:
          rawCursor == null ? null : DetailPageCursor.fromJson(rawCursor),
      totalDetailBytes: _reqInt(json, 'totalDetailBytes', min: 0),
    );
  }

  final String? toolCallId;
  final String? toolName;
  final String? title;
  final String? kind;
  final String? commandPreview;
  final List<Map<String, Object?>> options;
  final List<ToolFileChangeSummary> changedFiles;
  final List<DetailPartSummary> details;
  final List<DetailPageItem> inlineDetail;
  final bool hasMoreDetail;
  final DetailPageCursor? nextDetailCursor;
  final int totalDetailBytes;

  Map<String, Object?> toJson() => <String, Object?>{
    'toolCallId': ?toolCallId,
    'toolName': ?toolName,
    'title': ?title,
    'kind': ?kind,
    'commandPreview': ?commandPreview,
    'options': options,
    'changedFiles': changedFiles.map((f) => f.toJson()).toList(growable: false),
    'details': details.map((d) => d.toJson()).toList(growable: false),
    'inlineDetail': inlineDetail.map((i) => i.toJson()).toList(growable: false),
    'hasMoreDetail': hasMoreDetail,
    'nextDetailCursor': nextDetailCursor?.toJson(),
    'totalDetailBytes': totalDetailBytes,
  };
}

/// Paginated wire cross-session dispatch approval payload bounded inside 256 KiB.
@immutable
final class PaginatedPendingCrossSessionDispatch {
  const PaginatedPendingCrossSessionDispatch({
    required this.id,
    this.callerSessionId,
    this.callerSessionTitle,
    this.targetSessionId,
    required this.targetSessionTitle,
    this.targetWorkspacePath,
    this.targetProjectName,
    required this.prompt,
    required this.promptSlice,
    required this.delegationChain,
    required this.delegationDepth,
    required this.maxDelegationDepth,
    required this.isSameProject,
    required this.willCreateSession,
    required this.hasMoreDetail,
    required this.nextDetailCursor,
    required this.totalDetailBytes,
  });

  factory PaginatedPendingCrossSessionDispatch.fromJson(
    Map<String, Object?> json,
  ) {
    final rawCursor = _reqNullableMap(json, 'nextDetailCursor');
    return PaginatedPendingCrossSessionDispatch(
      id: _reqString(json, 'id', nonEmpty: true),
      callerSessionId: _optString(json, 'callerSessionId'),
      callerSessionTitle: _optString(json, 'callerSessionTitle'),
      targetSessionId: _optString(json, 'targetSessionId'),
      targetSessionTitle: _reqString(json, 'targetSessionTitle'),
      targetWorkspacePath: _optString(json, 'targetWorkspacePath'),
      targetProjectName: _optString(json, 'targetProjectName'),
      prompt: _reqString(json, 'prompt'),
      promptSlice: TextByteSlice.fromJson(_reqMap(json, 'promptSlice')),
      delegationChain: _parseStringList(
        _reqList(json, 'delegationChain'),
        'delegationChain',
      ),
      delegationDepth: _reqInt(json, 'delegationDepth', min: 1),
      maxDelegationDepth: _reqInt(json, 'maxDelegationDepth', min: 1),
      isSameProject: _reqBool(json, 'isSameProject'),
      willCreateSession: _reqBool(json, 'willCreateSession'),
      hasMoreDetail: _reqBool(json, 'hasMoreDetail'),
      nextDetailCursor:
          rawCursor == null ? null : DetailPageCursor.fromJson(rawCursor),
      totalDetailBytes: _reqInt(json, 'totalDetailBytes', min: 0),
    );
  }

  final String id;
  final String? callerSessionId;
  final String? callerSessionTitle;
  final String? targetSessionId;
  final String targetSessionTitle;
  final String? targetWorkspacePath;
  final String? targetProjectName;
  final String prompt;
  final TextByteSlice promptSlice;
  final List<String> delegationChain;
  final int delegationDepth;
  final int maxDelegationDepth;
  final bool isSameProject;
  final bool willCreateSession;
  final bool hasMoreDetail;
  final DetailPageCursor? nextDetailCursor;
  final int totalDetailBytes;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'callerSessionId': ?callerSessionId,
    'callerSessionTitle': ?callerSessionTitle,
    'targetSessionId': ?targetSessionId,
    'targetSessionTitle': targetSessionTitle,
    'targetWorkspacePath': ?targetWorkspacePath,
    'targetProjectName': ?targetProjectName,
    'prompt': prompt,
    'promptSlice': promptSlice.toJson(),
    'delegationChain': delegationChain,
    'delegationDepth': delegationDepth,
    'maxDelegationDepth': maxDelegationDepth,
    'isSameProject': isSameProject,
    'willCreateSession': willCreateSession,
    'hasMoreDetail': hasMoreDetail,
    'nextDetailCursor': nextDetailCursor?.toJson(),
    'totalDetailBytes': totalDetailBytes,
  };
}

/// Paginated wire `approval.requested` event payload (`<= 256 KiB`).
@immutable
final class PaginatedApprovalRequestedEvent {
  const PaginatedApprovalRequestedEvent({
    required this.approvalId,
    this.nodeId,
    required this.sessionId,
    this.branchId,
    required this.kind,
    required this.receivedAt,
    this.expiresAt,
    this.permission,
    this.question,
    this.crossSessionDispatch,
  });

  factory PaginatedApprovalRequestedEvent.fromJson(Map<String, Object?> json) {
    final kind = _reqString(json, 'kind', nonEmpty: true);
    PaginatedPendingPermissionPayload? permission;
    PendingQuestionPayload? question;
    PaginatedPendingCrossSessionDispatch? crossSessionDispatch;
    switch (kind) {
      case 'permission':
        permission = PaginatedPendingPermissionPayload.fromJson(
          _reqMap(json, 'permission'),
        );
      case 'question':
        question = PendingQuestionPayload.fromJson(_reqMap(json, 'question'));
      case 'cross_session_dispatch':
        crossSessionDispatch = PaginatedPendingCrossSessionDispatch.fromJson(
          _reqMap(json, 'crossSessionDispatch'),
        );
      default:
        throw FormatException('Unknown approval.requested kind: "$kind".');
    }
    return PaginatedApprovalRequestedEvent(
      approvalId: _reqString(json, 'approvalId', nonEmpty: true),
      nodeId: _optString(json, 'nodeId'),
      sessionId: _reqString(json, 'sessionId', nonEmpty: true),
      branchId: _optString(json, 'branchId'),
      kind: kind,
      receivedAt: _reqString(json, 'receivedAt', nonEmpty: true),
      expiresAt: _optString(json, 'expiresAt'),
      permission: permission,
      question: question,
      crossSessionDispatch: crossSessionDispatch,
    );
  }

  final String approvalId;
  final String? nodeId;
  final String sessionId;
  final String? branchId;
  final String kind;
  final String receivedAt;
  final String? expiresAt;
  final PaginatedPendingPermissionPayload? permission;
  final PendingQuestionPayload? question;
  final PaginatedPendingCrossSessionDispatch? crossSessionDispatch;

  Map<String, Object?> toJson() => <String, Object?>{
    'approvalId': approvalId,
    'nodeId': ?nodeId,
    'sessionId': sessionId,
    'branchId': ?branchId,
    'kind': kind,
    'receivedAt': receivedAt,
    'expiresAt': ?expiresAt,
    if (permission != null) 'permission': permission!.toJson(),
    if (question != null) 'question': question!.toJson(),
    if (crossSessionDispatch != null)
      'crossSessionDispatch': crossSessionDispatch!.toJson(),
  };
}

// ---------------------------------------------------------------------------
// On-Demand Session Diffs RPC (`session.diffs.read` / `session.diffs.result`)
// ---------------------------------------------------------------------------

/// `session.diffs.read` request payload.
@immutable
final class SessionDiffsReadRequest {
  const SessionDiffsReadRequest({
    required this.sessionId,
    this.includeContent = false,
    this.maxCharsPerDiff,
  });

  factory SessionDiffsReadRequest.fromJson(Map<String, Object?> json) =>
      SessionDiffsReadRequest(
        sessionId: _reqString(json, 'sessionId', nonEmpty: true),
        includeContent: _optBool(json, 'includeContent') ?? false,
        maxCharsPerDiff: _optInt(json, 'maxCharsPerDiff', min: 256),
      );

  final String sessionId;
  final bool includeContent;
  final int? maxCharsPerDiff;

  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'includeContent': includeContent,
    'maxCharsPerDiff': ?maxCharsPerDiff,
  };
}

/// One consolidated diff item returned inside [SessionDiffsResult].
@immutable
final class SessionDiffEntry {
  const SessionDiffEntry({
    required this.id,
    required this.toolCallId,
    required this.path,
    required this.displayPath,
    this.oldText,
    required this.newText,
    required this.status,
    required this.addedLines,
    required this.removedLines,
    this.timestamp,
    this.truncated = false,
    this.totalChars,
  });

  factory SessionDiffEntry.fromJson(Map<String, Object?> json) =>
      SessionDiffEntry(
        id: _reqString(json, 'id', nonEmpty: true),
        toolCallId: _reqString(json, 'toolCallId'),
        path: _reqString(json, 'path', nonEmpty: true),
        displayPath: _reqString(json, 'displayPath', nonEmpty: true),
        oldText: _optString(json, 'oldText'),
        newText: _reqString(json, 'newText'),
        status: _reqString(json, 'status', nonEmpty: true),
        addedLines: _reqInt(json, 'addedLines', min: 0),
        removedLines: _reqInt(json, 'removedLines', min: 0),
        timestamp: _optString(json, 'timestamp'),
        truncated: _optBool(json, 'truncated') ?? false,
        totalChars: _optInt(json, 'totalChars', min: 0),
      );

  final String id;
  final String toolCallId;
  final String path;
  final String displayPath;
  final String? oldText;
  final String newText;
  final String status;
  final int addedLines;
  final int removedLines;
  final String? timestamp;
  final bool truncated;
  final int? totalChars;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'toolCallId': toolCallId,
    'path': path,
    'displayPath': displayPath,
    'oldText': ?oldText,
    'newText': newText,
    'status': status,
    'addedLines': addedLines,
    'removedLines': removedLines,
    'timestamp': ?timestamp,
    if (truncated) 'truncated': true,
    'totalChars': ?totalChars,
  };
}

/// `session.diffs.result` response payload.
@immutable
final class SessionDiffsResult {
  const SessionDiffsResult({
    required this.sessionId,
    required this.sessionTitle,
    required this.workspacePath,
    required this.diffCount,
    required this.diffs,
  });

  factory SessionDiffsResult.fromJson(Map<String, Object?> json) =>
      SessionDiffsResult(
        sessionId: _reqString(json, 'sessionId'),
        sessionTitle: _reqString(json, 'sessionTitle'),
        workspacePath: _reqString(json, 'workspacePath'),
        diffCount: _reqInt(json, 'diffCount', min: 0),
        diffs: _parseMapList(
          _reqList(json, 'diffs'),
          'session.diffs.result.diffs',
        ).map(SessionDiffEntry.fromJson).toList(growable: false),
      );

  final String sessionId;
  final String sessionTitle;
  final String workspacePath;
  final int diffCount;
  final List<SessionDiffEntry> diffs;

  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'sessionTitle': sessionTitle,
    'workspacePath': workspacePath,
    'diffCount': diffCount,
    'diffs': diffs.map((d) => d.toJson()).toList(growable: false),
  };
}
