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
) {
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
/// - Attached side branches occupy Lanes `1..k` directly below their anchor.
/// - Fork edges connect `(anchorRow, 0) -> (branchRow, lane)`.
/// - Squash-return edges connect `(branchRow, lane) -> (summaryRow, 0)`.
TurnGraphLayout computeTurnGraphLayout(
  SessionSnapshot snapshot, {
  bool showDetached = false,
  TurnGraphFilter filter = TurnGraphFilter.all,
  String query = '',
}) {
  final queryLower = query.trim().toLowerCase();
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

  final branchPreviewById = <String, String>{};
  final branchTurnCountById = <String, int>{};
  for (final entry in snapshot.entries) {
    final bid = entry.branchId;
    if (bid == null) continue;
    if (!showDetached && entry.detached) continue;
    if (entry is AssistantMessageEntry) {
      branchTurnCountById[bid] = (branchTurnCountById[bid] ?? 0) + 1;
      if (entry.text.trim().isNotEmpty) {
        branchPreviewById[bid] = _summarizeEntry(entry);
      }
    }
  }

  final branchesByAnchor = <String, List<SideBranch>>{};
  for (final branch in snapshot.sideBranches) {
    if (!showDetached && branch.status == SideBranchStatus.detached) continue;
    final preview = branchPreviewById[branch.branchId] ?? '';
    if (!_matchesBranchFilter(branch, preview, filter, queryLower)) continue;
    branchesByAnchor
        .putIfAbsent(branch.anchorEntryId, () => <SideBranch>[])
        .add(branch);
  }

  final branchNodeById = <String, TurnGraphNode>{};
  var maxLane = 0;
  int? prevMainRow;

  for (final entry in mainlineEntries) {
    final attached = branchesByAnchor[entry.id] ?? const <SideBranch>[];
    final preview = _summarizeEntry(entry);
    if (queryLower.isNotEmpty &&
        attached.isEmpty &&
        !preview.toLowerCase().contains(queryLower)) {
      continue;
    }

    final row = nodes.length;
    final isLanded =
        entry is AssistantMessageEntry && entry.summaryOfBranchId != null;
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
      }
    }

    for (var i = 0; i < attached.length; i++) {
      final branch = attached[i];
      final lane = i + 1;
      if (lane > maxLane) maxLane = lane;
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
            (branch.status == SideBranchStatus.active
                ? 'Streaming…'
                : branch.status.name),
        agentId: branch.agentProfileId,
        branchId: branch.branchId,
        branchStatus: branch.status,
        anchorEntryId: branch.anchorEntryId,
        summaryEntryId: branch.summaryEntryId,
        pinned: branch.pinned,
        tags: branch.tags,
        turnCount: branchTurnCountById[branch.branchId] ?? 0,
        detached: branch.status == SideBranchStatus.detached,
      );
      nodes.add(bNode);
      branchNodeById[branch.branchId] = bNode;
      edges.add(
        TurnGraphEdge(
          id: 'fork-$row-$bRow-${branch.branchId}',
          fromRow: row,
          fromLane: 0,
          toRow: bRow,
          toLane: lane,
          kind: TurnGraphEdgeKind.fork,
        ),
      );
    }
  }

  return TurnGraphLayout(
    nodes: List<TurnGraphNode>.unmodifiable(nodes),
    edges: List<TurnGraphEdge>.unmodifiable(edges),
    laneCount: maxLane + 1,
  );
}
