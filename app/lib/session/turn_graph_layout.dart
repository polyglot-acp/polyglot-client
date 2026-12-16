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
}

/// Edge connecting two Turn Graph nodes (`mainline`, `fork`, or `land`).
enum TurnGraphEdgeKind { mainline, fork, land }

final class TurnGraphEdge {
  const TurnGraphEdge({
    required this.id,
    required this.fromRow,
    required this.fromLane,
    required this.toRow,
    required this.toLane,
    required this.kind,
  });

  final String id;
  final int fromRow;
  final int fromLane;
  final int toRow;
  final int toLane;
  final TurnGraphEdgeKind kind;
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

String _summarizeEntry(TranscriptEntry entry) {
  final raw = switch (entry) {
    UserPromptEntry() => entry.text,
    AssistantMessageEntry() => entry.text,
    ThoughtEntry() => entry.text,
    ToolCallEntry() => '${entry.title} (${entry.status.name})',
    LocalShellEntry() => '\$ ${entry.command}',
    ProviderHandoffEntry() => 'Switched to ${entry.toAgentName}',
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
      case LocalShellEntry() || ProviderHandoffEntry():
        break;
    }
  }

  final branchesByAnchor = <String, List<SideBranch>>{};
  final matchedBranchIds = <String>{};
  final unanchoredOrder = <String>[];
  final unanchoredSet = <String>{};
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
    branchesByAnchor
        .putIfAbsent(branch.anchorEntryId, () => <SideBranch>[])
        .add(branch);
    if (!visibleMainlineIds.contains(branch.anchorEntryId) &&
        unanchoredSet.add(branch.anchorEntryId)) {
      unanchoredOrder.add(branch.anchorEntryId);
    }
  }

  // Track which branches will have a visible land target later in the graph so
  // their lane remains reserved across intermediate anchors (preventing crossings).
  final visibleLandSummaryIds = <String>{
    for (final e in mainlineEntries)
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

  void appendBranchesForAnchor(int anchorRow, List<SideBranch> attached) {
    final usedAtThisAnchor = <int>{};
    for (final branch in attached) {
      var lane = 1;
      while (reservedLanes.contains(lane) || usedAtThisAnchor.contains(lane)) {
        lane++;
      }
      usedAtThisAnchor.add(lane);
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
        worktreePath: branch.worktreePath,
      );
      nodes.add(bNode);
      branchNodeById[branch.branchId] = bNode;
      if (branch.summaryEntryId != null &&
          visibleLandSummaryIds.contains(branch.summaryEntryId)) {
        reservedLaneByBranchId[branch.branchId] = lane;
        reservedLanes.add(lane);
      }
      edges.add(
        TurnGraphEdge(
          id: 'fork-$anchorRow-$bRow-${branch.branchId}',
          fromRow: anchorRow,
          fromLane: 0,
          toRow: bRow,
          toLane: lane,
          kind: TurnGraphEdgeKind.fork,
        ),
      );
    }
  }

  // Emit synthetic earlier-anchor nodes first for branches anchored outside the
  // currently loaded mainline tail or on non-User/Assistant entries.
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
    appendBranchesForAnchor(row, attached);
  }

  for (final entry in mainlineEntries) {
    final attached = branchesByAnchor[entry.id] ?? const <SideBranch>[];
    final preview = _summarizeEntry(entry);
    final isLanded =
        entry is AssistantMessageEntry && entry.summaryOfBranchId != null;
    final landedSourceMatched =
        isLanded && matchedBranchIds.contains(entry.summaryOfBranchId);

    if (hasBranchStatusFilter && attached.isEmpty && !landedSourceMatched) {
      continue;
    }
    if (hasAgentFilter && attached.isEmpty && !landedSourceMatched) {
      final entryAgent = entry is AssistantMessageEntry ? entry.agentId : null;
      if (entryAgent != cleanAgentFilter) continue;
    }
    if (queryLower.isNotEmpty &&
        attached.isEmpty &&
        !landedSourceMatched &&
        !preview.toLowerCase().contains(queryLower)) {
      continue;
    }

    final row = nodes.length;
    final kind = switch (entry) {
      UserPromptEntry() => TurnGraphNodeKind.mainlineUser,
      AssistantMessageEntry() when isLanded => TurnGraphNodeKind.mainlineLanded,
      _ => TurnGraphNodeKind.mainlineAssistant,
    };
    final label = switch (entry) {
      UserPromptEntry() => 'User',
      AssistantMessageEntry() when isLanded =>
        'Landed · ${entry.agentId ?? 'agent'}',
      AssistantMessageEntry() => entry.agentId ?? 'Assistant',
      _ => 'Turn',
    };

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

    if (isLanded) {
      final srcBranchId = entry.summaryOfBranchId!;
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

    appendBranchesForAnchor(row, attached);
  }

  return TurnGraphLayout(
    nodes: List<TurnGraphNode>.unmodifiable(nodes),
    edges: List<TurnGraphEdge>.unmodifiable(edges),
    laneCount: maxLane + 1,
  );
}
