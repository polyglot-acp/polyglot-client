import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_profile.dart';
import '../../../agents/agent_registry.dart';
import '../../../session/session_controller.dart';
import '../../../session/transcript_models.dart';
import '../../../session/turn_graph_layout.dart';
import '../../design/polyglot_theme.dart';

const double _kRowHeight = 52.0;
const double _kLaneSpacing = 18.0;
const double _kLeftPad = 14.0;
const List<Color> _kLanePalette = <Color>[
  Color(0xFF60A5FA),
  Color(0xFFC084FC),
  Color(0xFF34D399),
  Color(0xFFFBBF24),
  Color(0xFFF472B6),
];

/// Hybrid zero-dependency Turn Graph V1 view (ADR 0007 M2):
/// - Top multi-model **Broadcast** launcher (multi-select available agents and
///   fan out one prompt in parallel).
/// - Left `CustomPainter` Git-rail rendering deterministic Lane-0 `main` spine
///   and Lanes `1..k` cubic Bézier fork and squash-return arcs at 120 fps.
/// - Right native scrollable row cards hosting `Fork`, `Adopt`, `Prune`, and
///   `Reset Mainline` (+ `Undo`) controls.
final class TurnGraphTab extends StatefulWidget {
  const TurnGraphTab({
    super.key,
    required this.session,
    this.agentRegistry,
  });

  final SessionController? session;
  final AgentRegistry? agentRegistry;

  @override
  State<TurnGraphTab> createState() => _TurnGraphTabState();
}

final class _TurnGraphTabState extends State<TurnGraphTab> {
  final TextEditingController _broadcastController = TextEditingController();
  final Set<String> _selectedTargets = <String>{};
  bool _showDetached = false;
  bool _broadcasting = false;
  String? _statusBanner;

  @override
  void initState() {
    super.initState();
    _seedDefaultTargets();
  }

  @override
  void didUpdateWidget(covariant TurnGraphTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.agentRegistry != widget.agentRegistry ||
        oldWidget.session != widget.session) {
      _seedDefaultTargets();
    }
  }

  void _seedDefaultTargets() {
    if (_selectedTargets.isNotEmpty) return;
    final profiles = _availableProfiles();
    for (final p in profiles.take(2)) {
      _selectedTargets.add(p.id);
    }
  }

  List<AgentProfile> _availableProfiles() {
    final reg = widget.agentRegistry;
    if (reg != null && reg.profiles.isNotEmpty) {
      return reg.profiles;
    }
    final active = widget.session;
    if (active != null) {
      return <AgentProfile>[active.profile];
    }
    return const <AgentProfile>[];
  }

  @override
  void dispose() {
    _broadcastController.dispose();
    super.dispose();
  }

  Future<void> _runBroadcast() async {
    final controller = widget.session;
    final prompt = _broadcastController.text.trim();
    if (controller == null || prompt.isEmpty || _selectedTargets.isEmpty) {
      return;
    }
    setState(() {
      _broadcasting = true;
      _statusBanner = null;
    });
    try {
      final targets = _selectedTargets
          .map((id) => BranchTargetSpec(agentProfileId: id))
          .toList(growable: false);
      final created = await controller.broadcastPrompt(
        prompt: prompt,
        targets: targets,
      );
      if (!mounted) return;
      _broadcastController.clear();
      setState(() {
        _statusBanner =
            'Broadcast launched across ${created.length} branch${created.length == 1 ? '' : 'es'}.';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _statusBanner = 'Broadcast failed: $err';
      });
    } finally {
      if (mounted) {
        setState(() => _broadcasting = false);
      }
    }
  }

  Future<void> _forkFromAnchor(String anchorEntryId) async {
    final controller = widget.session;
    if (controller == null) return;
    final profiles = _availableProfiles();
    if (profiles.isEmpty) return;

    final targetId = profiles
        .map((p) => p.id)
        .firstWhere(
          (id) => id != controller.state.agentProfileId,
          orElse: () => profiles.first.id,
        );
    try {
      await controller.forkBranch(
        anchorEntryId: anchorEntryId,
        agentProfileId: targetId,
      );
      if (!mounted) return;
      setState(() {
        _statusBanner = 'Forked $targetId branch from $anchorEntryId.';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() => _statusBanner = 'Fork failed: $err');
    }
  }

  Future<void> _landBranch(String branchId) async {
    final controller = widget.session;
    if (controller == null) return;
    final res = await controller.landBranch(branchId: branchId);
    if (!mounted) return;
    if (res != null) {
      setState(() {
        _statusBanner = res.directInserted
            ? 'Adopted branch directly onto main.'
            : 'Landed branch summary onto main.';
      });
    }
  }

  Future<void> _pruneBranch(String branchId) async {
    final controller = widget.session;
    if (controller == null) return;
    final ok = await controller.pruneBranch(branchId: branchId);
    if (!mounted) return;
    if (ok) {
      setState(() => _statusBanner = 'Pruned side branch $branchId.');
    }
  }

  Future<void> _resetMainline(String anchorEntryId) async {
    final controller = widget.session;
    if (controller == null) return;
    final res = await controller.resetMainline(anchorEntryId);
    if (!mounted) return;
    if (res != null) {
      setState(() {
        _statusBanner =
            'Reset main to $anchorEntryId (Epoch #${res.mainlineEpoch}, ${res.detachedEntryIds.length} detached).';
      });
    }
  }

  Future<void> _undoReset() async {
    final controller = widget.session;
    if (controller == null) return;
    final ok = await controller.undoLastMainlineReset();
    if (!mounted) return;
    if (ok) {
      setState(() => _statusBanner = 'Undid last mainline reset.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final controller = widget.session;
    if (controller == null) {
      return Center(
        child: Text(
          'Open a session to inspect its Turn Graph.',
          style: PolyglotTypography.uiLabel(colors.textSecondary, size: 12.5),
        ),
      );
    }

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final snap = controller.state;
        final layout = computeTurnGraphLayout(
          snap,
          showDetached: _showDetached,
        );
        final profiles = _availableProfiles();
        final railWidth =
            (_kLeftPad * 2 + layout.laneCount * _kLaneSpacing).clamp(42.0, 140.0);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header bar: Epoch pill + Detached toggle + Undo
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: colors.bgElevated,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: colors.borderSubtle.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Text(
                          'Epoch #${snap.mainlineEpoch}',
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 11,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${snap.sideBranches.where((b) => b.status == SideBranchStatus.active).length} active',
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11,
                        ),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (controller.canUndoMainlineReset)
                        TextButton.icon(
                          onPressed: _undoReset,
                          icon: const Icon(Icons.undo_rounded, size: 14),
                          label: const Text('Undo'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                        ),
                      FilterChip(
                        label: const Text('Detached'),
                        selected: _showDetached,
                        visualDensity: VisualDensity.compact,
                        labelStyle: PolyglotTypography.uiLabel(
                          _showDetached ? colors.textPrimary : colors.textMuted,
                          size: 11,
                        ),
                        onSelected: (val) =>
                            setState(() => _showDetached = val),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Multi-Model Parallel Broadcast launcher
            if (profiles.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colors.bgElevated.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: colors.borderSubtle.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final p in profiles)
                            FilterChip(
                              label: Text(p.name),
                              selected: _selectedTargets.contains(p.id),
                              visualDensity: VisualDensity.compact,
                              labelStyle: PolyglotTypography.uiLabel(
                                _selectedTargets.contains(p.id)
                                    ? colors.textPrimary
                                    : colors.textSecondary,
                                size: 11,
                              ),
                              onSelected: (selected) {
                                setState(() {
                                  if (selected) {
                                    _selectedTargets.add(p.id);
                                  } else if (_selectedTargets.length > 1) {
                                    _selectedTargets.remove(p.id);
                                  }
                                });
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _broadcastController,
                              enabled: !_broadcasting,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 12,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                hintText:
                                    'Broadcast prompt to ${_selectedTargets.length} model(s)…',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                              ),
                              onSubmitted: (_) => unawaited(_runBroadcast()),
                            ),
                          ),
                          const SizedBox(width: 6),
                          FilledButton.tonalIcon(
                            onPressed: _broadcasting ? null : _runBroadcast,
                            icon: const Icon(Icons.call_split_rounded, size: 15),
                            label: const Text('Broadcast'),
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

            if (_statusBanner != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                child: Text(
                  _statusBanner!,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11,
                  ),
                ),
              ),

            Divider(
              height: 1,
              color: colors.borderSubtle.withValues(alpha: 0.35),
            ),

            // Hybrid Git-Rail (CustomPainter) + native rows
            Expanded(
              child: layout.nodes.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No turns recorded yet. Broadcast or send a prompt to build the Turn Graph.',
                          textAlign: TextAlign.center,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 12,
                          ),
                        ),
                      ),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: SizedBox(
                        height: layout.nodes.length * _kRowHeight,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            CustomPaint(
                              size: Size(
                                railWidth,
                                layout.nodes.length * _kRowHeight,
                              ),
                              painter: _TurnGraphRailPainter(
                                layout: layout,
                                surfaceColor: colors.bgCanvas,
                              ),
                            ),
                            Expanded(
                              child: Column(
                                children: [
                                  for (final node in layout.nodes)
                                    _TurnGraphRow(
                                      node: node,
                                      onFork: node.lane == 0 &&
                                              node.entryId != null &&
                                              !node.detached
                                          ? () => _forkFromAnchor(node.entryId!)
                                          : null,
                                      onReset: node.lane == 0 &&
                                              node.entryId != null &&
                                              !node.detached
                                          ? () => _resetMainline(node.entryId!)
                                          : null,
                                      onLand:
                                          node.kind ==
                                                  TurnGraphNodeKind.sideBranch &&
                                              node.branchId != null &&
                                              node.branchStatus ==
                                                  SideBranchStatus.active
                                          ? () => _landBranch(node.branchId!)
                                          : null,
                                      onPrune:
                                          node.kind ==
                                                  TurnGraphNodeKind.sideBranch &&
                                              node.branchId != null &&
                                              node.branchStatus ==
                                                  SideBranchStatus.active
                                          ? () => _pruneBranch(node.branchId!)
                                          : null,
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

final class _TurnGraphRailPainter extends CustomPainter {
  const _TurnGraphRailPainter({
    required this.layout,
    required this.surfaceColor,
  });

  final TurnGraphLayout layout;
  final Color surfaceColor;

  double _laneX(int lane) => _kLeftPad + lane * _kLaneSpacing;
  double _rowY(int row) => row * _kRowHeight + _kRowHeight / 2;

  @override
  void paint(Canvas canvas, Size size) {
    for (final edge in layout.edges) {
      final lane = edge.fromLane > edge.toLane ? edge.fromLane : edge.toLane;
      final color = _kLanePalette[lane % _kLanePalette.length];
      final paint = Paint()
        ..color = edge.kind == TurnGraphEdgeKind.land
            ? color.withValues(alpha: 0.78)
            : color
        ..strokeWidth = edge.kind == TurnGraphEdgeKind.mainline ? 2.0 : 1.7
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;

      final x1 = _laneX(edge.fromLane);
      final y1 = _rowY(edge.fromRow);
      final x2 = _laneX(edge.toLane);
      final y2 = _rowY(edge.toRow);

      final path = Path()..moveTo(x1, y1);
      if (x1 == x2) {
        path.lineTo(x2, y2);
      } else {
        final midY = (y1 + y2) / 2;
        path.cubicTo(x1, midY, x2, midY, x2, y2);
      }

      if (edge.kind == TurnGraphEdgeKind.land) {
        _drawDashedPath(canvas, path, paint, dash: 4.5, gap: 3.5);
      } else {
        canvas.drawPath(path, paint);
      }
    }

    for (final node in layout.nodes) {
      final center = Offset(_laneX(node.lane), _rowY(node.row));
      final color = node.detached
          ? const Color(0xFF64748B)
          : _kLanePalette[node.lane % _kLanePalette.length];
      final radius = node.lane == 0 ? 5.0 : 4.5;

      canvas.drawCircle(
        center,
        radius + 1.5,
        Paint()..color = surfaceColor,
      );
      canvas.drawCircle(
        center,
        radius,
        Paint()..color = color,
      );
    }
  }

  void _drawDashedPath(
    Canvas canvas,
    Path path,
    Paint paint, {
    required double dash,
    required double gap,
  }) {
    for (final ui.PathMetric metric in path.computeMetrics()) {
      var dist = 0.0;
      while (dist < metric.length) {
        final next = (dist + dash).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(dist, next), paint);
        dist += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TurnGraphRailPainter oldDelegate) =>
      oldDelegate.layout != layout || oldDelegate.surfaceColor != surfaceColor;
}

final class _TurnGraphRow extends StatelessWidget {
  const _TurnGraphRow({
    required this.node,
    this.onFork,
    this.onReset,
    this.onLand,
    this.onPrune,
  });

  final TurnGraphNode node;
  final VoidCallback? onFork;
  final VoidCallback? onReset;
  final VoidCallback? onLand;
  final VoidCallback? onPrune;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Opacity(
      opacity: node.detached ? 0.5 : 1.0,
      child: Container(
        height: _kRowHeight,
        padding: const EdgeInsets.only(right: 10),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: colors.borderSubtle.withValues(alpha: 0.2),
            ),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          node.label,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 11.5,
                          ),
                        ),
                      ),
                      if (node.branchStatus != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          node.branchStatus!.name,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 10,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    node.preview.isEmpty ? '…' : node.preview,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      colors.textSecondary,
                      size: 11,
                    ),
                  ),
                ],
              ),
            ),
            if (onFork != null)
              IconButton(
                tooltip: 'Fork side branch',
                icon: const Icon(Icons.call_split_rounded, size: 15),
                visualDensity: VisualDensity.compact,
                onPressed: onFork,
              ),
            if (onReset != null)
              IconButton(
                tooltip: 'Reset mainline here',
                icon: const Icon(Icons.history_rounded, size: 15),
                visualDensity: VisualDensity.compact,
                onPressed: onReset,
              ),
            if (onLand != null)
              IconButton(
                tooltip: 'Adopt / Land onto main',
                icon: const Icon(Icons.call_merge_rounded, size: 15),
                visualDensity: VisualDensity.compact,
                onPressed: onLand,
              ),
            if (onPrune != null)
              IconButton(
                tooltip: 'Prune side branch',
                icon: const Icon(Icons.delete_outline_rounded, size: 15),
                visualDensity: VisualDensity.compact,
                onPressed: onPrune,
              ),
          ],
        ),
      ),
    );
  }
}
