import 'dart:math' as math;

import 'package:acp/acp.dart' show ToolCallStatus;

import 'transcript_models.dart';

/// Filter mode for Turn Graph curation views (ADR 0007 M3).
enum TurnGraphFilter { all, active, landed, pinned }

/// Kind of node rendered inside the Turn Graph Git-rail (ADR 0007).
enum TurnGraphNodeKind {
  mainlineUser,
  mainlineAssistant,
  mainlineLanded,
  sideBranch,
}

/// Deterministic node positioned at `(row, lane)` on the shared Git-rail grid.
final class TurnGraphNode {
  const TurnGraphNode({
    required this.id,
    required this.row,
    required this.lane,
    required this.kind,
    required this.label,
    required this.preview,
    this.agentId,
    this.branchId,
    this.branchStatus,
    this.entryId,
    this.anchorEntryId,
    this.summaryEntryId,
    this.pinned = false,
    this.tags = const <String>[],
    this.turnCount = 0,
    this.detached = false,
    this.isStreaming = false,
    this.returnPolicy,
    this.landedBy,
    this.turnStatus,
    this.hasUnlandedUpdates = false,
    this.suppressedQuestionsCount = 0,
    this.worktreePath,
    this.isSyntheticAnchor = false,
    this.mergeGroupId,
    this.mergedBranchIds = const <String>[],
    this.mergedEntryIds = const <String>[],
    this.mergedAgentIds = const <String>[],
    this.collapsedBranchCount = 0,
    this.crossPageBranchIds = const <String>[],
  });

  final String id;
  final int row;
  final int lane;
  final TurnGraphNodeKind kind;
  final String label;
  final String preview;
  final String? agentId;
  final String? branchId;
  final SideBranchStatus? branchStatus;
  final String? entryId;
  final String? anchorEntryId;
  final String? summaryEntryId;
  final bool pinned;
  final List<String> tags;
  final int turnCount;
  final bool detached;
  final bool isStreaming;
  final BranchReturnPolicy? returnPolicy;
  final BranchLandedBy? landedBy;
  final BranchTurnStatus? turnStatus;
  final bool hasUnlandedUpdates;
  final int suppressedQuestionsCount;
  final String? worktreePath;
  final bool isSyntheticAnchor;

  /// Shared convergence group ID when 2+ sibling branch replies land together
  /// into a single Lane 0 merge node (ADR 0007 v2 #1).
  final String? mergeGroupId;

  /// Ordered source branch IDs converged into this Lane 0 landed node.
  final List<String> mergedBranchIds;

  /// Ordered mainline entry IDs collapsed into this Lane 0 landed node.
  final List<String> mergedEntryIds;

  /// Ordered agent profile IDs participating in this Lane 0 landed node.
  final List<String> mergedAgentIds;

  /// Number of completed, wholly-older branches collapsed into this synthetic
  /// earlier-history node (zero extra lanes consumed).
  final int collapsedBranchCount;

  /// Branch IDs whose fork anchor lies before the loaded page but landed onto
  /// this visible mainline node.
  final List<String> crossPageBranchIds;

  /// Whether this node collapses 2+ sibling branch landings into one converged
  /// Lane 0 merge node.
  bool get isMergedGroup => mergedEntryIds.length > 1;

  /// Whether this landed mainline node carries a cross-page continuation from
  /// an earlier unloaded fork anchor.
  bool get hasCrossPageContinuation => crossPageBranchIds.isNotEmpty;
}

/// Edge connecting two Turn Graph nodes (`mainline`, `mainlineBreak`, `fork`, or `land`).
enum TurnGraphEdgeKind { mainline, mainlineBreak, fork, land }

final class TurnGraphEdge {
  const TurnGraphEdge({
    required this.id,
    required this.fromRow,
    required this.fromLane,
    required this.toRow,
    required this.toLane,
    required this.kind,
    this.skippedTurns = 0,
  });

  final String id;
  final int fromRow;
  final int fromLane;
  final int toRow;
  final int toLane;
  final TurnGraphEdgeKind kind;

  /// Number of hidden mainline turns skipped across a [TurnGraphEdgeKind.mainlineBreak]
  /// edge when filters produce a disconnected subgraph (`#8`).
  final int skippedTurns;
}

/// Deterministic `(row, lane, edges)` projection shared between Web D3 and
/// Flutter's hybrid `CustomPainter` rail + native row list (ADR 0007).
final class TurnGraphLayout {
  const TurnGraphLayout({
    required this.nodes,
    required this.edges,
    required this.laneCount,
  });

  final List<TurnGraphNode> nodes;
  final List<TurnGraphEdge> edges;
  final int laneCount;
}

String _displayAgentName(String? agentId) => switch (agentId?.trim()) {
  'agy' => 'Antigravity',
  'codex' => 'Codex',
  'grok' => 'Grok',
  final id? when id.isNotEmpty => id,
  _ => 'agent',
};

final class _MainlineUnit {
  const _MainlineUnit({
    required this.origIndex,
    required this.entries,
    required this.mergeGroupId,
  });

  final int origIndex;
  final List<TranscriptEntry> entries;
  final String? mergeGroupId;

  bool get isMergedGroup => entries.length > 1;
}

String _summarizeEntry(TranscriptEntry entry) {
  final raw = switch (entry) {
    UserPromptEntry() => entry.text,
    AssistantMessageEntry() => entry.text,
    ThoughtEntry() => entry.text,
    ToolCallEntry() => '${entry.title} (${entry.status.name})',
    LocalShellEntry() => '\$ ${entry.command}',
    ProviderHandoffEntry() => 'Switched to ${entry.toAgentName}',
    CompactionEntry() => entry.summary ?? 'Context compacted',
    ChildCompletionEntry() =>
      '${entry.displayTitle} (${entry.status.wireValue})',
  };
  final compact = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  return compact.length <= 96 ? compact : '${compact.substring(0, 96)}…';
}

bool _matchesBranchFilter(
  SideBranch branch,
  String preview,
  TurnGraphFilter filter,
  String queryLower,
  String? agentFilter,
) {
  if (agentFilter != null &&
      agentFilter.isNotEmpty &&
      branch.agentProfileId != agentFilter) {
    return false;
  }
  switch (filter) {
    case TurnGraphFilter.active:
      if (branch.status != SideBranchStatus.active) return false;
    case TurnGraphFilter.landed:
      if (branch.status != SideBranchStatus.landed) return false;
    case TurnGraphFilter.pinned:
      if (!branch.pinned) return false;
    case TurnGraphFilter.all:
      break;
  }
  if (queryLower.isEmpty) return true;
  final hay = <String>[
    branch.title ?? '',
    branch.agentProfileId,
    ...branch.tags,
    preview,
  ].join(' ').toLowerCase();
  return hay.contains(queryLower);
}

/// Computes the deterministic Turn Graph layout for [snapshot]:
/// - Lane 0 is always the canonical linear `main` spine.
/// - Attached side branches occupy recycled Lanes `1..k` with active-lane
///   reservation so open `land` edges never cross later side-branch nodes.
/// - Branches whose anchor entry is outside the loaded tail or not a user/assistant
///   entry are preserved under a synthetic earlier-anchor group rather than dropped.
/// - Fork edges connect `(anchorRow, 0) -> (branchRow, lane)`.
/// - Squash-return edges connect `(branchRow, lane) -> (summaryRow, 0)`.
TurnGraphLayout computeTurnGraphLayout(
  SessionSnapshot snapshot, {
  bool showDetached = false,
  TurnGraphFilter filter = TurnGraphFilter.all,
  String query = '',
  String? agentFilter,
  String? focusedBranchId,
}) {
  final queryLower = query.trim().toLowerCase();
  final cleanAgentFilter = agentFilter?.trim();
  final hasAgentFilter = cleanAgentFilter != null && cleanAgentFilter.isNotEmpty;
  final hasBranchStatusFilter = filter != TurnGraphFilter.all;
  final nodes = <TurnGraphNode>[];
  final edges = <TurnGraphEdge>[];

  final mainlineEntries = snapshot.entries
      .where(
        (e) =>
            e.branchId == null &&
            e.subagentId == null &&
            (showDetached || !e.detached) &&
            (e is UserPromptEntry || e is AssistantMessageEntry),
      )
      .toList(growable: false);
  final visibleMainlineIds = <String>{
    for (final e in mainlineEntries) e.id,
  };
  final entryById = <String, TranscriptEntry>{
    for (final e in snapshot.entries) e.id: e,
  };

  final branchPreviewById = <String, String>{};
  final branchAssistantTurnsById = <String, int>{};
  final branchUserTurnsById = <String, int>{};
  final branchStreamingById = <String, bool>{};
  for (final entry in snapshot.entries) {
    final bid = entry.branchId;
    if (bid == null) continue;
    if (!showDetached && entry.detached) continue;
    switch (entry) {
      case final AssistantMessageEntry msg:
        branchAssistantTurnsById[bid] =
            (branchAssistantTurnsById[bid] ?? 0) + 1;
        if (msg.text.trim().isNotEmpty) {
          branchPreviewById[bid] = _summarizeEntry(msg);
        }
        if (msg.isStreaming) {
          branchStreamingById[bid] = true;
        }
      case final UserPromptEntry _:
        branchUserTurnsById[bid] = (branchUserTurnsById[bid] ?? 0) + 1;
      case final ThoughtEntry thought:
        if (!thought.isCompleted) {
          branchStreamingById[bid] = true;
        }
      case final ToolCallEntry tool:
        if (tool.status == ToolCallStatus.pending ||
            tool.status == ToolCallStatus.inProgress) {
          branchStreamingById[bid] = true;
        }
      case LocalShellEntry() ||
          ProviderHandoffEntry() ||
          CompactionEntry() ||
          ChildCompletionEntry():
        break;
    }
  }

  final branchesByAnchor = <String, List<SideBranch>>{};
  final matchedBranchIds = <String>{};
  final unanchoredOrder = <String>[];
  final unanchoredSet = <String>{};
  final crossPageBranchesBySummaryId = <String, List<SideBranch>>{};
  var collapsedEarlierBranchCount = 0;

  for (final branch in snapshot.sideBranches) {
    if (!showDetached && branch.status == SideBranchStatus.detached) continue;
    final preview = branchPreviewById[branch.branchId] ?? '';
    if (!_matchesBranchFilter(
      branch,
      preview,
      filter,
      queryLower,
      cleanAgentFilter,
    )) {
      continue;
    }
    matchedBranchIds.add(branch.branchId);
    final anchorVisible = visibleMainlineIds.contains(branch.anchorEntryId);
    if (!anchorVisible) {
      final isFocused =
          focusedBranchId != null && branch.branchId == focusedBranchId;
      final hasUnlanded = branch.hasUnlandedUpdates;
      final summaryVisible =
          branch.summaryEntryId != null &&
          visibleMainlineIds.contains(branch.summaryEntryId);
      if (branch.status == SideBranchStatus.landed &&
          summaryVisible &&
          !hasUnlanded &&
          !isFocused) {
        // Always keep cross-page landings attached locally (even during search)
        // so searching common keywords never re-triggers full-height lane explosion.
        crossPageBranchesBySummaryId
            .putIfAbsent(branch.summaryEntryId!, () => <SideBranch>[])
            .add(branch);
        continue;
      }
      if (snapshot.hasMoreBefore &&
          branch.status != SideBranchStatus.active &&
          !hasUnlanded &&
          !isFocused &&
          queryLower.isEmpty) {
        // Collapse completed, wholly-older branches ONLY while older history remains
        // unloaded; once history is exhausted, keep unresolved refs reachable.
        collapsedEarlierBranchCount++;
        continue;
      }
      if (unanchoredSet.add(branch.anchorEntryId)) {
        unanchoredOrder.add(branch.anchorEntryId);
      }
    }
    branchesByAnchor
        .putIfAbsent(branch.anchorEntryId, () => <SideBranch>[])
        .add(branch);
  }

  final branchById = <String, SideBranch>{
    for (final b in snapshot.sideBranches) b.branchId: b,
  };

  // Collapse consecutive mainline landed entries sharing the same non-empty
  // `mergeGroupId` (and matching `detached` flag) into one logical Lane 0
  // mainline unit BEFORE filtering so both `#1` convergence and `#8`
  // skipped-turn tracking operate on canonical mainline turn units.
  final mainlineUnits = <_MainlineUnit>[];
  {
    var i = 0;
    while (i < mainlineEntries.length) {
      final entry = mainlineEntries[i];
      final mg = entry is AssistantMessageEntry &&
              entry.summaryOfBranchId != null
          ? entry.mergeGroupId?.trim()
          : null;
      if (mg != null && mg.isNotEmpty) {
        final grouped = <AssistantMessageEntry>[entry as AssistantMessageEntry];
        var j = i + 1;
        while (j < mainlineEntries.length) {
          final next = mainlineEntries[j];
          if (next is AssistantMessageEntry &&
              next.summaryOfBranchId != null &&
              next.detached == entry.detached &&
              next.mergeGroupId?.trim() == mg) {
            grouped.add(next);
            j++;
          } else {
            break;
          }
        }
        mainlineUnits.add(
          _MainlineUnit(
            origIndex: mainlineUnits.length,
            entries: List<TranscriptEntry>.unmodifiable(grouped),
            mergeGroupId: mg,
          ),
        );
        i = j;
      } else {
        mainlineUnits.add(
          _MainlineUnit(
            origIndex: mainlineUnits.length,
            entries: <TranscriptEntry>[entry],
            mergeGroupId: null,
          ),
        );
        i++;
      }
    }
  }

  String resolveMergedParticipantLabel(AssistantMessageEntry msg) {
    final modelLabel = msg.modelLabel?.trim();
    if (modelLabel != null && modelLabel.isNotEmpty) return modelLabel;
    final bid = msg.summaryOfBranchId;
    final branchTitle = bid != null ? branchById[bid]?.title?.trim() : null;
    if (branchTitle != null && branchTitle.isNotEmpty) return branchTitle;
    return _displayAgentName(msg.agentId);
  }

  bool unitIsVisible(_MainlineUnit unit) {
    final attached = <SideBranch>[
      for (final e in unit.entries) ...?branchesByAnchor[e.id],
    ];
    final landedSourceMatched = unit.entries.any(
      (e) =>
          e is AssistantMessageEntry &&
          e.summaryOfBranchId != null &&
          matchedBranchIds.contains(e.summaryOfBranchId),
    );
    if (hasBranchStatusFilter && attached.isEmpty && !landedSourceMatched) {
      return false;
    }
    if (hasAgentFilter && attached.isEmpty && !landedSourceMatched) {
      final matchesAgent = unit.entries.any(
        (e) => e is AssistantMessageEntry && e.agentId == cleanAgentFilter,
      );
      if (!matchesAgent) return false;
    }
    if (queryLower.isNotEmpty && attached.isEmpty && !landedSourceMatched) {
      final matchesQuery = unit.entries.any((e) {
        if (_summarizeEntry(e).toLowerCase().contains(queryLower)) return true;
        if (e is AssistantMessageEntry &&
            resolveMergedParticipantLabel(e).toLowerCase().contains(queryLower)) {
          return true;
        }
        return false;
      });
      if (!matchesQuery) return false;
    }
    return true;
  }

  // Track which branches will have a visible land target later in the graph so
  // their lane remains reserved across intermediate anchors (preventing crossings).
  final visibleLandSummaryIds = <String>{
    for (final unit in mainlineUnits)
      if (unitIsVisible(unit))
        for (final e in unit.entries)
          if (e is AssistantMessageEntry &&
              e.summaryOfBranchId != null &&
              matchedBranchIds.contains(e.summaryOfBranchId))
            e.id,
  };

  final branchNodeById = <String, TurnGraphNode>{};
  final reservedLaneByBranchId = <String, int>{};
  final reservedLanes = <int>{};
  var maxLane = 0;
  int? prevMainRow;
  int? prevMainOrigIdx;

  void appendBranchesForAnchor(
    int anchorRow,
    List<SideBranch> attached, {
    bool compactSharedRail = false,
  }) {
    final usedAtThisAnchor = <int>{};
    int? lastSharedRow;
    for (final branch in attached) {
      final hasVisibleLandTarget =
          branch.summaryEntryId != null &&
          visibleLandSummaryIds.contains(branch.summaryEntryId);
      // Ordering invariant: compactSharedRail is only enabled for unanchored
      // synthetic rows emitted before mainline nodes, when Lane 1 is unoccupied.
      final useSharedLane = compactSharedRail && !hasVisibleLandTarget;
      var lane = 1;
      if (!useSharedLane) {
        while (reservedLanes.contains(lane) || usedAtThisAnchor.contains(lane)) {
          lane++;
        }
        usedAtThisAnchor.add(lane);
      }
      if (lane > maxLane) maxLane = lane;

      final isStreaming =
          branch.turnStatus == BranchTurnStatus.running ||
          (branchStreamingById[branch.branchId] ?? false);
      final turns = math.max(
        branchUserTurnsById[branch.branchId] ?? 0,
        branchAssistantTurnsById[branch.branchId] ?? 0,
      );
      final bRow = nodes.length;
      final bNode = TurnGraphNode(
        id: 'branch:${branch.branchId}',
        row: bRow,
        lane: lane,
        kind: TurnGraphNodeKind.sideBranch,
        label: (branch.title != null && branch.title!.trim().isNotEmpty)
            ? branch.title!.trim()
            : '${branch.agentProfileId} branch',
        preview:
            branchPreviewById[branch.branchId] ??
            (isStreaming
                ? 'Streaming…'
                : branch.status == SideBranchStatus.active
                ? 'Active'
                : branch.status.name),
        agentId: branch.agentProfileId,
        branchId: branch.branchId,
        branchStatus: branch.status,
        anchorEntryId: branch.anchorEntryId,
        summaryEntryId: branch.summaryEntryId,
        pinned: branch.pinned,
        tags: branch.tags,
        turnCount: turns,
        detached: branch.status == SideBranchStatus.detached,
        isStreaming: isStreaming,
        returnPolicy: branch.returnPolicy,
        landedBy: branch.landedBy,
        turnStatus: branch.turnStatus,
        hasUnlandedUpdates: branch.hasUnlandedUpdates,
        suppressedQuestionsCount: branch.suppressedQuestionsCount,
        mergeGroupId: branch.mergeGroupId,
        worktreePath: branch.worktreePath,
      );
      nodes.add(bNode);
      branchNodeById[branch.branchId] = bNode;
      if (hasVisibleLandTarget) {
        reservedLaneByBranchId[branch.branchId] = lane;
        reservedLanes.add(lane);
      }
      final fromRow = useSharedLane && lastSharedRow != null
          ? lastSharedRow
          : anchorRow;
      final fromLane = useSharedLane && lastSharedRow != null ? lane : 0;
      edges.add(
        TurnGraphEdge(
          id: 'fork-$fromRow-$bRow-${branch.branchId}',
          fromRow: fromRow,
          fromLane: fromLane,
          toRow: bRow,
          toLane: lane,
          kind: TurnGraphEdgeKind.fork,
        ),
      );
      if (useSharedLane) {
        lastSharedRow = bRow;
      }
    }
  }

  // Collapsed summary row for completed, wholly-older branches outside the loaded
  // window (zero extra lanes consumed).
  if (collapsedEarlierBranchCount > 0) {
    final row = nodes.length;
    nodes.add(
      TurnGraphNode(
        id: 'synthetic-anchor:earlier-history',
        row: row,
        lane: 0,
        kind: TurnGraphNodeKind.mainlineUser,
        label: 'Earlier branches ($collapsedEarlierBranchCount)',
        preview: 'Load earlier history to inspect completed branches',
        isSyntheticAnchor: true,
        collapsedBranchCount: collapsedEarlierBranchCount,
      ),
    );
    prevMainRow = row;
  }

  // Emit synthetic earlier-anchor nodes for active/focused branches anchored
  // outside the currently loaded mainline tail or on non-User/Assistant entries.
  for (final anchorId in unanchoredOrder) {
    final attached = branchesByAnchor[anchorId] ?? const <SideBranch>[];
    if (attached.isEmpty) continue;
    final rawEntry = entryById[anchorId];
    final row = nodes.length;
    nodes.add(
      TurnGraphNode(
        id: 'synthetic-anchor:$anchorId',
        row: row,
        lane: 0,
        kind: TurnGraphNodeKind.mainlineUser,
        label: rawEntry != null ? 'Anchor turn' : 'Earlier turn',
        preview: rawEntry != null
            ? _summarizeEntry(rawEntry)
            : 'Anchored in earlier history ($anchorId)',
        entryId: anchorId,
        detached: rawEntry?.detached ?? false,
        isSyntheticAnchor: true,
      ),
    );
    if (prevMainRow != null) {
      edges.add(
        TurnGraphEdge(
          id: 'main-$prevMainRow-$row',
          fromRow: prevMainRow,
          fromLane: 0,
          toRow: row,
          toLane: 0,
          kind: TurnGraphEdgeKind.mainline,
        ),
      );
    }
    prevMainRow = row;
    appendBranchesForAnchor(row, attached, compactSharedRail: true);
  }

  for (final unit in mainlineUnits) {
    if (!unitIsVisible(unit)) continue;

    final attached = <SideBranch>[
      for (final e in unit.entries) ...?branchesByAnchor[e.id],
    ];
    final row = nodes.length;

    if (unit.isMergedGroup) {
      final groupEntries = unit.entries.cast<AssistantMessageEntry>();
      final first = groupEntries.first;
      final mergedBranchIds = <String>[];
      final seenBranchIds = <String>{};
      final mergedEntryIds = <String>[];
      final mergedAgentIds = <String>[];
      final participantLabels = <String>[];
      for (final msg in groupEntries) {
        mergedEntryIds.add(msg.id);
        final bid = msg.summaryOfBranchId;
        if (bid != null && bid.isNotEmpty && seenBranchIds.add(bid)) {
          mergedBranchIds.add(bid);
        }
        final aid = msg.agentId?.trim();
        if (aid != null && aid.isNotEmpty) {
          mergedAgentIds.add(aid);
        }
        participantLabels.add(resolveMergedParticipantLabel(msg));
      }
      final combinedLabel = participantLabels.join(' + ');
      final preview = _summarizeEntry(first);
      final crossPageIds = <String>[
        for (final msg in groupEntries)
          for (final b in crossPageBranchesBySummaryId[msg.id] ?? const <SideBranch>[])
            b.branchId,
      ];
      nodes.add(
        TurnGraphNode(
          id: 'merge:${unit.mergeGroupId}',
          row: row,
          lane: 0,
          kind: TurnGraphNodeKind.mainlineLanded,
          label: combinedLabel,
          preview: preview,
          agentId: first.agentId,
          branchId: first.summaryOfBranchId,
          entryId: first.id,
          detached: first.detached,
          landedBy: first.landedBy,
          mergeGroupId: unit.mergeGroupId,
          mergedBranchIds: List<String>.unmodifiable(mergedBranchIds),
          mergedEntryIds: List<String>.unmodifiable(mergedEntryIds),
          mergedAgentIds: List<String>.unmodifiable(mergedAgentIds),
          crossPageBranchIds: List<String>.unmodifiable(crossPageIds),
        ),
      );
    } else {
      final entry = unit.entries.single;
      final preview = _summarizeEntry(entry);
      final isLanded =
          entry is AssistantMessageEntry && entry.summaryOfBranchId != null;
      final kind = switch (entry) {
        UserPromptEntry() => TurnGraphNodeKind.mainlineUser,
        AssistantMessageEntry() when isLanded =>
          TurnGraphNodeKind.mainlineLanded,
        _ => TurnGraphNodeKind.mainlineAssistant,
      };
      final label = switch (entry) {
        UserPromptEntry() => 'User',
        AssistantMessageEntry() when isLanded =>
          'Landed · ${entry.agentId ?? 'agent'}',
        AssistantMessageEntry() => entry.agentId ?? 'Assistant',
        _ => 'Turn',
      };
      final singleBranchIds = isLanded
          ? <String>[entry.summaryOfBranchId!]
          : const <String>[];
      final singleEntryIds = isLanded ? <String>[entry.id] : const <String>[];
      final singleAgentIds =
          isLanded && entry.agentId != null && entry.agentId!.isNotEmpty
          ? <String>[entry.agentId!]
          : const <String>[];

      final singleCrossPageIds = <String>[
        for (final b in crossPageBranchesBySummaryId[entry.id] ?? const <SideBranch>[])
          b.branchId,
      ];
      nodes.add(
        TurnGraphNode(
          id: entry.id,
          row: row,
          lane: 0,
          kind: kind,
          label: label,
          preview: preview,
          agentId: entry is AssistantMessageEntry ? entry.agentId : null,
          branchId: entry is AssistantMessageEntry
              ? entry.summaryOfBranchId
              : null,
          entryId: entry.id,
          detached: entry.detached,
          landedBy: entry is AssistantMessageEntry ? entry.landedBy : null,
          mergeGroupId: entry is AssistantMessageEntry
              ? entry.mergeGroupId
              : null,
          mergedBranchIds: List<String>.unmodifiable(singleBranchIds),
          mergedEntryIds: List<String>.unmodifiable(singleEntryIds),
          mergedAgentIds: List<String>.unmodifiable(singleAgentIds),
          crossPageBranchIds: List<String>.unmodifiable(singleCrossPageIds),
        ),
      );
    }

    if (prevMainRow != null) {
      final skipped = prevMainOrigIdx != null
          ? unit.origIndex - prevMainOrigIdx - 1
          : unit.origIndex;
      if (skipped > 0) {
        edges.add(
          TurnGraphEdge(
            id: 'break-$prevMainRow-$row',
            fromRow: prevMainRow,
            fromLane: 0,
            toRow: row,
            toLane: 0,
            kind: TurnGraphEdgeKind.mainlineBreak,
            skippedTurns: skipped,
          ),
        );
      } else {
        edges.add(
          TurnGraphEdge(
            id: 'main-$prevMainRow-$row',
            fromRow: prevMainRow,
            fromLane: 0,
            toRow: row,
            toLane: 0,
            kind: TurnGraphEdgeKind.mainline,
          ),
        );
      }
    }
    prevMainRow = row;
    prevMainOrigIdx = unit.origIndex;

    final emittedLandSources = <String>{};
    for (final e in unit.entries) {
      if (e is AssistantMessageEntry && e.summaryOfBranchId != null) {
        final srcBranchId = e.summaryOfBranchId!;
        if (!emittedLandSources.add(srcBranchId)) continue;
        final src = branchNodeById[srcBranchId];
        if (src != null) {
          edges.add(
            TurnGraphEdge(
              id: 'land-$srcBranchId-$row',
              fromRow: src.row,
              fromLane: src.lane,
              toRow: row,
              toLane: 0,
              kind: TurnGraphEdgeKind.land,
            ),
          );
          final freed = reservedLaneByBranchId.remove(srcBranchId);
          if (freed != null) {
            reservedLanes.remove(freed);
          }
        }
      }
    }

    appendBranchesForAnchor(row, attached);
  }

  return TurnGraphLayout(
    nodes: List<TurnGraphNode>.unmodifiable(nodes),
    edges: List<TurnGraphEdge>.unmodifiable(edges),
    laneCount: maxLane + 1,
  );
}
