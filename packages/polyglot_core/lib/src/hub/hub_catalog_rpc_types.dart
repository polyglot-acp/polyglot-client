import 'package:meta/meta.dart';

import 'hub_catalog_entry_types.dart';
import 'hub_catalog_json_codec.dart' as wire;
import 'hub_catalog_primitives.dart';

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
    wire.forbidKeys(
      json,
      const <String>[
        'consolidatedDiffs',
        'pendingApprovals',
        'pendingPermission',
        'pendingQuestion',
      ],
      'session.snapshot',
    );
    final header = wire.reqMap(json, 'header');
    final seq = wire.reqInt(json, 'seq', min: 0);
    final entries = wire.parseMapList(
      wire.reqList(json, 'entries'),
      'session.snapshot.entries',
    ).map(CatalogEntry.fromJson).toList(growable: false);
    final totalEntryCount = wire.reqInt(json, 'totalEntryCount', min: 0);
    final hasMoreBefore = wire.reqBool(json, 'hasMoreBefore');
    final rawCursor = wire.reqNullableMap(json, 'nextBeforeCursor');
    final nextBeforeCursor =
        rawCursor == null ? null : CatalogPageCursor.fromJson(rawCursor);
    final pendingApprovalIds = wire.parseStringList(
      wire.reqList(json, 'pendingApprovalIds'),
      'session.snapshot.pendingApprovalIds',
    );

    final queuedPrompts = wire.optList(json, 'queuedPrompts') == null
        ? const <Map<String, Object?>>[]
        : wire.parseMapList(wire.optList(json, 'queuedPrompts')!, 'queuedPrompts');
    for (final q in queuedPrompts) {
      final atts = wire.optList(q, 'attachments');
      if (atts != null) {
        wire.validateNoInlineAttachmentBytes(wire.parseMapList(atts, 'queued.attachments'));
      }
    }
    final steerBuffer = wire.optList(json, 'steerBuffer') == null
        ? const <Map<String, Object?>>[]
        : wire.parseMapList(wire.optList(json, 'steerBuffer')!, 'steerBuffer');
    for (final s in steerBuffer) {
      final atts = wire.optList(s, 'attachments');
      if (atts != null) {
        wire.validateNoInlineAttachmentBytes(wire.parseMapList(atts, 'steer.attachments'));
      }
    }
    final rawTouched = wire.optList(json, 'touchedFiles');
    final touchedFiles = rawTouched == null
        ? const <ToolFileChangeSummary>[]
        : wire.parseMapList(rawTouched, 'touchedFiles')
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
      acpSessionId: wire.optString(json, 'acpSessionId'),
      providerSessions:
          wire.optMap(json, 'providerSessions') ?? const <String, Object?>{},
      mainlineEpoch: wire.optInt(json, 'mainlineEpoch', min: 0) ?? 0,
      sideBranches: wire.optList(json, 'sideBranches') == null
          ? const <Map<String, Object?>>[]
          : wire.parseMapList(wire.optList(json, 'sideBranches')!, 'sideBranches'),
      branchHandles: wire.optList(json, 'branchHandles') == null
          ? const <Map<String, Object?>>[]
          : wire.parseMapList(wire.optList(json, 'branchHandles')!, 'branchHandles'),
      subagents: wire.optList(json, 'subagents') == null
          ? const <SubagentRecord>[]
          : List<SubagentRecord>.unmodifiable(
              wire.parseMapList(wire.optList(json, 'subagents')!, 'subagents')
                  .map(SubagentRecord.fromJson),
            ),
      bypassPermissions: wire.optBool(json, 'bypassPermissions') ?? false,
      configOptions: wire.optList(json, 'configOptions') == null
          ? const <Map<String, Object?>>[]
          : wire.parseMapList(wire.optList(json, 'configOptions')!, 'configOptions'),
      availableCommands: wire.optList(json, 'availableCommands') == null
          ? const <Map<String, Object?>>[]
          : wire.parseMapList(
              wire.optList(json, 'availableCommands')!,
              'availableCommands',
            ),
      plan: wire.optList(json, 'plan') == null
          ? const <Map<String, Object?>>[]
          : wire.parseMapList(wire.optList(json, 'plan')!, 'plan'),
      activeGoal: wire.optMap(json, 'activeGoal'),
      usage: wire.optMap(json, 'usage'),
      lastStopReason: wire.optString(json, 'lastStopReason'),
      error: wire.optMap(json, 'error'),
      recoveryNotice: wire.optString(json, 'recoveryNotice'),
      deletedFilePaths: wire.optList(json, 'deletedFilePaths') == null
          ? const <String>[]
          : wire.parseStringList(
              wire.optList(json, 'deletedFilePaths')!,
              'deletedFilePaths',
            ),
      queuedPrompts: queuedPrompts,
      isQueuePaused: wire.optBool(json, 'isQueuePaused') ?? false,
      queuePauseReason: wire.optString(json, 'queuePauseReason'),
      steerPhase: wire.optString(json, 'steerPhase'),
      steerBuffer: steerBuffer,
      backgroundTasks: wire.optList(json, 'backgroundTasks') == null
          ? const <Map<String, Object?>>[]
          : wire.parseMapList(wire.optList(json, 'backgroundTasks')!, 'backgroundTasks'),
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
    wire.forbidKeys(
      json,
      const <String>['beforeSeq', 'limit'],
      'session.entries.page (legacy fields forbidden)',
    );
    final rawCursor = wire.reqNullableMap(json, 'beforeCursor');
    return SessionEntriesPageRequest(
      nodeId: wire.reqString(json, 'nodeId', nonEmpty: true),
      sessionId: wire.reqString(json, 'sessionId', nonEmpty: true),
      beforeCursor:
          rawCursor == null ? null : CatalogPageCursor.fromJson(rawCursor),
      maxEntries: wire.optInt(json, 'maxEntries', min: 1),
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
    final rawCursor = wire.reqNullableMap(json, 'nextBeforeCursor');
    return SessionEntriesPageResult(
      sessionId: wire.reqString(json, 'sessionId', nonEmpty: true),
      entries: wire.parseMapList(
        wire.reqList(json, 'entries'),
        'session.entries.page.result.entries',
      ).map(CatalogEntry.fromJson).toList(growable: false),
      totalEntryCount: wire.reqInt(json, 'totalEntryCount', min: 0),
      hasMoreBefore: wire.reqBool(json, 'hasMoreBefore'),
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
    final rawKinds = wire.optList(json, 'kinds');
    final kinds = rawKinds?.map((k) => DetailKind.parseStrict(k, 'kinds[]')).toList(growable: false);
    final rawCursor = wire.reqNullableMap(json, 'cursor');
    return SessionEntryDetailGetRequest(
      nodeId: wire.reqString(json, 'nodeId', nonEmpty: true),
      sessionId: wire.reqString(json, 'sessionId', nonEmpty: true),
      target: DetailTarget.fromJson(wire.reqMap(json, 'target')),
      kinds: kinds == null ? null : List<DetailKind>.unmodifiable(kinds),
      cursor: rawCursor == null ? null : DetailPageCursor.fromJson(rawCursor),
      ifNoneMatchTag: wire.optString(json, 'ifNoneMatchTag'),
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
    final rawCursor = wire.reqNullableMap(json, 'nextCursor');
    return SessionEntryDetailResult(
      sessionId: wire.reqString(json, 'sessionId', nonEmpty: true),
      target: DetailTarget.fromJson(wire.reqMap(json, 'target')),
      detailTag: wire.reqString(json, 'detailTag', nonEmpty: true),
      notModified: wire.reqBool(json, 'notModified'),
      resetToStart: wire.reqBool(json, 'resetToStart'),
      items: wire.parseMapList(
        wire.reqList(json, 'items'),
        'session.entry.detail.result.items',
      ).map(DetailPageItem.fromJson).toList(growable: false),
      hasMore: wire.reqBool(json, 'hasMore'),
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
    final sessionId = wire.reqString(json, 'sessionId', nonEmpty: true);
    final seq = wire.reqInt(json, 'seq', min: 1);
    final coalesceWindowMs = wire.optInt(json, 'coalesceWindowMs', min: 0) ?? 16;
    final rawOps = wire.parseMapList(wire.reqList(json, 'ops'), 'session.delta.ops');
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
    final kind = wire.reqString(op, 'op', nonEmpty: true);
    switch (kind) {
      case 'entry_append':
        CatalogEntry.fromJson(wire.reqMap(op, 'entry'));
      case 'entry_update':
        wire.reqString(op, 'entryId', nonEmpty: true);
        CatalogEntry.fromJson(wire.reqMap(op, 'entry'));
      case 'text_append':
        wire.reqString(op, 'entryId', nonEmpty: true);
        final field = wire.reqString(op, 'field');
        if (field != 'text') {
          throw FormatException(
            'Catalog text_append only allows field="text" (got "$field").',
          );
        }
        wire.reqString(op, 'delta');
      case 'entry_finalize':
        wire.reqString(op, 'entryId', nonEmpty: true);
      case 'tool_call_patch':
        wire.forbidKeys(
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
        wire.reqString(op, 'entryId', nonEmpty: true);
        wire.reqString(op, 'toolCallId', nonEmpty: true);
        wire.reqString(op, 'detailTag', nonEmpty: true);
        if (op['kind'] != null) {
          ToolCallKind.parseStrict(op['kind'], 'tool_call_patch.kind');
        }
        if (op['changedFiles'] != null) {
          for (final f in wire.parseMapList(
            wire.reqList(op, 'changedFiles'),
            'tool_call_patch.changedFiles',
          )) {
            ToolFileChangeSummary.fromJson(f);
          }
        }
        if (op['details'] != null) {
          for (final d in wire.parseMapList(
            wire.reqList(op, 'details'),
            'tool_call_patch.details',
          )) {
            DetailPartSummary.fromJson(d);
          }
        }
        if (op['portal'] != null) {
          SessionPortalMeta.fromJson(wire.reqMap(op, 'portal'));
        }
      case 'thought_patch':
        wire.forbidKeys(op, const <String>['text', 'delta'], 'thought_patch');
        wire.reqString(op, 'entryId', nonEmpty: true);
        for (final d in wire.parseMapList(
          wire.reqList(op, 'details'),
          'thought_patch.details',
        )) {
          DetailPartSummary.fromJson(d);
        }
        wire.reqString(op, 'detailTag', nonEmpty: true);
      case 'local_shell_patch':
        wire.forbidKeys(op, const <String>['stdout', 'stderr'], 'local_shell_patch');
        wire.reqString(op, 'entryId', nonEmpty: true);
        for (final d in wire.parseMapList(
          wire.reqList(op, 'details'),
          'local_shell_patch.details',
        )) {
          DetailPartSummary.fromJson(d);
        }
        wire.reqString(op, 'detailTag', nonEmpty: true);
      case 'queue_replace':
        for (final q in wire.parseMapList(
          wire.reqList(op, 'queuedPrompts'),
          'queue_replace.queuedPrompts',
        )) {
          final atts = wire.optList(q, 'attachments');
          if (atts != null) {
            wire.validateNoInlineAttachmentBytes(
              wire.parseMapList(atts, 'queue_replace.attachments'),
            );
          }
        }
        wire.reqBool(op, 'isPaused');
      case 'steer_state_update':
        wire.reqString(op, 'phase', nonEmpty: true);
        final buf = wire.optList(op, 'bufferedPrompts');
        if (buf != null) {
          for (final q in wire.parseMapList(buf, 'steer_state_update.bufferedPrompts')) {
            final atts = wire.optList(q, 'attachments');
            if (atts != null) {
              wire.validateNoInlineAttachmentBytes(
                wire.parseMapList(atts, 'steer_state_update.attachments'),
              );
            }
          }
        }
      case 'plan_replace':
        wire.reqList(op, 'entries');
      case 'goal_update':
        if (!op.containsKey('goal')) {
          throw const FormatException('goal_update requires "goal".');
        }
      case 'usage_update':
        wire.reqMap(op, 'usage');
      case 'config_options_replace':
        wire.reqList(op, 'configOptions');
      case 'commands_replace':
        wire.reqList(op, 'commands');
      case 'status_update':
        wire.reqString(op, 'status', nonEmpty: true);
        wire.reqString(op, 'activityState', nonEmpty: true);
      case 'session_meta_update':
        break;
      case 'background_tasks_replace':
        wire.reqList(op, 'tasks');
      case 'mainline_reset':
        wire.reqString(op, 'anchorEntryId', nonEmpty: true);
        wire.reqInt(op, 'previousEpoch', min: 0);
        wire.reqInt(op, 'mainlineEpoch', min: 0);
        wire.reqList(op, 'detachedEntryIds');
        wire.reqList(op, 'detachedBranchIds');
      case 'mainline_undo_reset':
        wire.reqInt(op, 'restoredEpoch', min: 0);
        wire.reqInt(op, 'mainlineEpoch', min: 0);
        wire.reqList(op, 'restoredEntryIds');
        wire.reqList(op, 'restoredBranchIds');
      case 'side_branches_replace':
        wire.reqList(op, 'sideBranches');
      case 'branch_handles_replace':
        wire.reqList(op, 'branchHandles');
      case 'subagents_replace':
        for (final s in wire.parseMapList(
          wire.reqList(op, 'subagents'),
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
    final rawPeer = wire.optList(json, 'peerEntries');
    return CatalogSessionBranchPeekResult(
      sessionId: wire.reqString(json, 'sessionId', nonEmpty: true),
      mainlineEpoch: wire.reqInt(json, 'mainlineEpoch', min: 0),
      mainlineDelta: wire.parseMapList(
        wire.reqList(json, 'mainlineDelta'),
        'mainlineDelta',
      ).map(CatalogEntry.fromJson).toList(growable: false),
      siblingSummaries: wire.parseMapList(
        wire.reqList(json, 'siblingSummaries'),
        'siblingSummaries',
      ),
      peerEntries: rawPeer == null
          ? null
          : wire.parseMapList(rawPeer, 'peerEntries')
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
        value: wire.reqString(json, 'value', nonEmpty: true),
        label: wire.reqString(json, 'label', nonEmpty: true),
        description: wire.optString(json, 'description'),
        isRecommended: wire.optBool(json, 'isRecommended') ?? false,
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
    final rawOpts = wire.optList(json, 'options');
    final options = rawOpts == null
        ? const <WireUserQuestionOption>[]
        : wire.parseMapList(rawOpts, 'question.options')
              .map(WireUserQuestionOption.fromJson)
              .toList(growable: false);
    return WireUserQuestionItem(
      id: wire.reqString(json, 'id', nonEmpty: true),
      question: wire.reqString(json, 'question', nonEmpty: true),
      header: wire.optString(json, 'header'),
      options: List<WireUserQuestionOption>.unmodifiable(options),
      isMultiSelect: wire.optBool(json, 'isMultiSelect') ?? false,
      allowOther: wire.optBool(json, 'allowOther') ?? true,
      customPlaceholder: wire.optString(json, 'customPlaceholder'),
      isSecret: wire.optBool(json, 'isSecret') ?? false,
      isBoolean: wire.optBool(json, 'isBoolean') ?? false,
      isNumeric: wire.optBool(json, 'isNumeric') ?? false,
      noteFieldId: wire.optString(json, 'noteFieldId'),
      otherSentinelValue: wire.optString(json, 'otherSentinelValue'),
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
    wire.forbidKeys(
      json,
      const <String>['requestedSchema'],
      'PendingQuestionPayload (raw ElicitationRequest forbidden on wire)',
    );
    return PendingQuestionPayload(
      id: wire.reqString(json, 'id', nonEmpty: true),
      mode: PendingQuestionMode.parseStrict(
        json['mode'],
        'PendingQuestionPayload.mode',
      ),
      message: wire.optString(json, 'message'),
      url: wire.optString(json, 'url'),
      questions: wire.parseMapList(
        wire.reqList(json, 'questions'),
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
    wire.forbidKeys(
      json,
      const <String>['toolCall'],
      'PaginatedPendingPermissionPayload (legacy raw toolCall forbidden)',
    );
    final rawCursor = wire.reqNullableMap(json, 'nextDetailCursor');
    return PaginatedPendingPermissionPayload(
      toolCallId: wire.optString(json, 'toolCallId'),
      toolName: wire.optString(json, 'toolName'),
      title: wire.optString(json, 'title'),
      kind: wire.optString(json, 'kind'),
      commandPreview: wire.optString(json, 'commandPreview'),
      options: wire.parseMapList(wire.reqList(json, 'options'), 'permission.options'),
      changedFiles: wire.parseMapList(
        wire.reqList(json, 'changedFiles'),
        'permission.changedFiles',
      ).map(ToolFileChangeSummary.fromJson).toList(growable: false),
      details: wire.parseMapList(
        wire.reqList(json, 'details'),
        'permission.details',
      ).map(DetailPartSummary.fromJson).toList(growable: false),
      inlineDetail: wire.parseMapList(
        wire.reqList(json, 'inlineDetail'),
        'permission.inlineDetail',
      ).map(DetailPageItem.fromJson).toList(growable: false),
      hasMoreDetail: wire.reqBool(json, 'hasMoreDetail'),
      nextDetailCursor:
          rawCursor == null ? null : DetailPageCursor.fromJson(rawCursor),
      totalDetailBytes: wire.reqInt(json, 'totalDetailBytes', min: 0),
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
    final rawCursor = wire.reqNullableMap(json, 'nextDetailCursor');
    return PaginatedPendingCrossSessionDispatch(
      id: wire.reqString(json, 'id', nonEmpty: true),
      callerSessionId: wire.optString(json, 'callerSessionId'),
      callerSessionTitle: wire.optString(json, 'callerSessionTitle'),
      targetSessionId: wire.optString(json, 'targetSessionId'),
      targetSessionTitle: wire.reqString(json, 'targetSessionTitle'),
      targetWorkspacePath: wire.optString(json, 'targetWorkspacePath'),
      targetProjectName: wire.optString(json, 'targetProjectName'),
      prompt: wire.reqString(json, 'prompt'),
      promptSlice: TextByteSlice.fromJson(wire.reqMap(json, 'promptSlice')),
      delegationChain: wire.parseStringList(
        wire.reqList(json, 'delegationChain'),
        'delegationChain',
      ),
      delegationDepth: wire.reqInt(json, 'delegationDepth', min: 1),
      maxDelegationDepth: wire.reqInt(json, 'maxDelegationDepth', min: 1),
      isSameProject: wire.reqBool(json, 'isSameProject'),
      willCreateSession: wire.reqBool(json, 'willCreateSession'),
      hasMoreDetail: wire.reqBool(json, 'hasMoreDetail'),
      nextDetailCursor:
          rawCursor == null ? null : DetailPageCursor.fromJson(rawCursor),
      totalDetailBytes: wire.reqInt(json, 'totalDetailBytes', min: 0),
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
    final kind = wire.reqString(json, 'kind', nonEmpty: true);
    PaginatedPendingPermissionPayload? permission;
    PendingQuestionPayload? question;
    PaginatedPendingCrossSessionDispatch? crossSessionDispatch;
    switch (kind) {
      case 'permission':
        permission = PaginatedPendingPermissionPayload.fromJson(
          wire.reqMap(json, 'permission'),
        );
      case 'question':
        question = PendingQuestionPayload.fromJson(wire.reqMap(json, 'question'));
      case 'cross_session_dispatch':
        crossSessionDispatch = PaginatedPendingCrossSessionDispatch.fromJson(
          wire.reqMap(json, 'crossSessionDispatch'),
        );
      default:
        throw FormatException('Unknown approval.requested kind: "$kind".');
    }
    return PaginatedApprovalRequestedEvent(
      approvalId: wire.reqString(json, 'approvalId', nonEmpty: true),
      nodeId: wire.optString(json, 'nodeId'),
      sessionId: wire.reqString(json, 'sessionId', nonEmpty: true),
      branchId: wire.optString(json, 'branchId'),
      kind: kind,
      receivedAt: wire.reqString(json, 'receivedAt', nonEmpty: true),
      expiresAt: wire.optString(json, 'expiresAt'),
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
        sessionId: wire.reqString(json, 'sessionId', nonEmpty: true),
        includeContent: wire.optBool(json, 'includeContent') ?? false,
        maxCharsPerDiff: wire.optInt(json, 'maxCharsPerDiff', min: 256),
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
        id: wire.reqString(json, 'id', nonEmpty: true),
        toolCallId: wire.reqString(json, 'toolCallId'),
        path: wire.reqString(json, 'path', nonEmpty: true),
        displayPath: wire.reqString(json, 'displayPath', nonEmpty: true),
        oldText: wire.optString(json, 'oldText'),
        newText: wire.reqString(json, 'newText'),
        status: wire.reqString(json, 'status', nonEmpty: true),
        addedLines: wire.reqInt(json, 'addedLines', min: 0),
        removedLines: wire.reqInt(json, 'removedLines', min: 0),
        timestamp: wire.optString(json, 'timestamp'),
        truncated: wire.optBool(json, 'truncated') ?? false,
        totalChars: wire.optInt(json, 'totalChars', min: 0),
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
        sessionId: wire.reqString(json, 'sessionId'),
        sessionTitle: wire.reqString(json, 'sessionTitle'),
        workspacePath: wire.reqString(json, 'workspacePath'),
        diffCount: wire.reqInt(json, 'diffCount', min: 0),
        diffs: wire.parseMapList(
          wire.reqList(json, 'diffs'),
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
