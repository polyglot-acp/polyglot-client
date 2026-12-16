import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_profile.dart';
import '../../../agents/agent_registry.dart';
import '../../../session/session_controller.dart';
import '../../../session/transcript_models.dart';
import '../../../session/turn_graph_layout.dart';
import '../../design/polyglot_theme.dart';

const double _kRowHeight = 56.0;
const double _kLaneSpacing = 18.0;
const double _kLeftPad = 14.0;
const List<Color> _kLanePalette = <Color>[
  Color(0xFF60A5FA),
  Color(0xFFC084FC),
  Color(0xFF34D399),
  Color(0xFFFBBF24),
  Color(0xFFF472B6),
];

/// Hybrid zero-dependency Turn Graph (ADR 0007 M2 + M3 Full CRUD):
/// - Multi-model **Broadcast** launcher.
/// - Search + status/pinned filter bar + `Detached` toggle + Undo reset/restore.
/// - Left `CustomPainter` Git-rail (120 fps Lane-0 `main` + Lanes `1..k` arcs).
/// - Right native rows with `Fork`, `Adopt` / `Switch Adopted`, `Pin`,
///   `Rename & Tag`, `Prune`, `Restore`, and `Reset Mainline`.
/// - Bottom checked-out **Side Branch Inspector** for multi-turn follow-ups!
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
  final TextEditingController _filterController = TextEditingController();
  final TextEditingController _followupController = TextEditingController();
  final TextEditingController _titleEditController = TextEditingController();
  final TextEditingController _tagsEditController = TextEditingController();
  final Set<String> _selectedTargets = <String>{};

  bool _showDetached = false;
  bool _broadcasting = false;
  bool _autoLand = false;
  TurnGraphFilter _filter = TurnGraphFilter.all;
  String _searchQuery = '';
  String? _checkedOutBranchId;
  String? _editingBranchId;
  String? _statusBanner;
  final Set<String> _expandedInspectorThoughtIds = <String>{};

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
    _filterController.dispose();
    _followupController.dispose();
    _titleEditController.dispose();
    _tagsEditController.dispose();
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
        autoLand: _autoLand,
      );
      if (!mounted) return;
      _broadcastController.clear();
      setState(() {
        _statusBanner =
            'Broadcast launched across ${created.length} branch${created.length == 1 ? '' : 'es'}.';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() => _statusBanner = 'Broadcast failed: $err');
    } finally {
      if (mounted) setState(() => _broadcasting = false);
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
      setState(() => _statusBanner = 'Forked $targetId branch.');
    } catch (err) {
      if (!mounted) return;
      setState(() => _statusBanner = 'Fork failed: $err');
    }
  }

  Future<void> _landBranch(
    String branchId, {
    bool switchAdopted = false,
  }) async {
    final controller = widget.session;
    if (controller == null) return;
    final res = await controller.landBranch(
      branchId: branchId,
      switchAdopted: switchAdopted,
    );
    if (!mounted) return;
    if (res != null) {
      setState(() {
        if (res.replacedExisting) {
          _statusBanner = switchAdopted
              ? 'Switched adopted reply on main.'
              : 'Updated landed summary on main.';
        } else {
          _statusBanner = res.directInserted
              ? 'Adopted branch directly onto main.'
              : 'Landed branch summary onto main.';
        }
      });
    }
  }

  Future<void> _pruneBranch(String branchId) async {
    final controller = widget.session;
    if (controller == null) return;
    final ok = await controller.pruneBranch(branchId: branchId);
    if (!mounted) return;
    if (ok) {
      setState(() {
        if (_checkedOutBranchId == branchId) _checkedOutBranchId = null;
        _statusBanner = 'Pruned side branch $branchId.';
      });
    }
  }

  Future<void> _restoreBranch(String branchId) async {
    final controller = widget.session;
    if (controller == null) return;
    final ok = await controller.restoreBranch(branchId: branchId);
    if (!mounted) return;
    if (ok) {
      setState(() => _statusBanner = 'Restored side branch $branchId.');
    }
  }

  Future<void> _togglePin(TurnGraphNode node) async {
    final controller = widget.session;
    final bid = node.branchId;
    if (controller == null || bid == null) return;
    await controller.updateBranch(branchId: bid, pinned: !node.pinned);
  }

  void _beginEditBranch(TurnGraphNode node) {
    if (node.branchId == null) return;
    setState(() {
      _editingBranchId = node.branchId;
      _titleEditController.text = node.label;
      _tagsEditController.text = node.tags.join(', ');
    });
  }

  Future<void> _saveBranchEdit() async {
    final controller = widget.session;
    final bid = _editingBranchId;
    if (controller == null || bid == null) return;
    final parsedTags = _tagsEditController.text
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    await controller.updateBranch(
      branchId: bid,
      title: _titleEditController.text.trim(),
      tags: parsedTags,
    );
    if (!mounted) return;
    setState(() {
      _editingBranchId = null;
      _statusBanner = 'Updated branch metadata.';
    });
  }

  Future<void> _sendBranchFollowup() async {
    final controller = widget.session;
    final bid = _checkedOutBranchId;
    final text = _followupController.text.trim();
    if (controller == null || bid == null || text.isEmpty) return;
    final ok = await controller.sendBranchPrompt(branchId: bid, prompt: text);
    if (!mounted) return;
    if (ok) {
      _followupController.clear();
      setState(() => _statusBanner = 'Sent follow-up inside branch $bid.');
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
            'Reset main to $anchorEntryId (Epoch #${res.mainlineEpoch}).';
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
          filter: _filter,
          query: _searchQuery,
        );
        final profiles = _availableProfiles();
        final railWidth =
            (_kLeftPad * 2 + layout.laneCount * _kLaneSpacing).clamp(42.0, 140.0);

        final landedAnchors = <String>{
          for (final b in snap.sideBranches)
            if (b.status == SideBranchStatus.landed) b.anchorEntryId,
        };
        final checkedOutBranch = _checkedOutBranchId == null
            ? null
            : snap.sideBranches
                  .where((b) => b.branchId == _checkedOutBranchId)
                  .firstOrNull;
        final checkedOutEntries = checkedOutBranch == null
            ? const <TranscriptEntry>[]
            : snap.entries
                  .where(
                    (e) =>
                        e.branchId == checkedOutBranch.branchId &&
                        (_showDetached || !e.detached),
                  )
                  .toList(growable: false);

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
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                child: Container(
                  padding: const EdgeInsets.all(8),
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
                          FilterChip(
                            label: const Text('Auto-land'),
                            tooltip:
                                'Automatically land broadcast replies onto main (Group Chat mode)',
                            selected: _autoLand,
                            visualDensity: VisualDensity.compact,
                            labelStyle: PolyglotTypography.uiLabel(
                              _autoLand
                                  ? colors.accentPrimary
                                  : colors.textMuted,
                              size: 11,
                            ),
                            onSelected: (val) =>
                                setState(() => _autoLand = val),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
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
                                    'Broadcast to ${_selectedTargets.length} model(s)…',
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

            // M3 Search & Filter Bar
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    key: const ValueKey<String>('tg-filter-input'),
                    controller: _filterController,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 11.5,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search_rounded, size: 14),
                      hintText: 'Filter by text, agent, or tag…',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                    ),
                    onChanged: (v) => setState(() => _searchQuery = v),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (final mode in TurnGraphFilter.values)
                        ChoiceChip(
                          label: Text(mode.name),
                          selected: _filter == mode,
                          visualDensity: VisualDensity.compact,
                          labelStyle: PolyglotTypography.uiLabel(
                            _filter == mode
                                ? colors.textPrimary
                                : colors.textMuted,
                            size: 10.5,
                          ),
                          onSelected: (_) => setState(() => _filter = mode),
                        ),
                    ],
                  ),
                ],
              ),
            ),

            // M3 Inline Rename & Tag Editor
            if (_editingBranchId != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                child: Container(
                  key: const ValueKey<String>('tg-branch-editor'),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colors.bgElevated,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: colors.accentPrimary.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        key: const ValueKey<String>('tg-edit-title'),
                        controller: _titleEditController,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 11.5,
                        ),
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Branch title',
                        ),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        key: const ValueKey<String>('tg-edit-tags'),
                        controller: _tagsEditController,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 11.5,
                        ),
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Tags (comma-separated)',
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          TextButton(
                            onPressed: () =>
                                setState(() => _editingBranchId = null),
                            child: const Text('Cancel'),
                          ),
                          FilledButton.tonal(
                            onPressed: _saveBranchEdit,
                            child: const Text('Save'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

            if (_statusBanner != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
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
                          'No matching turns or side branches.',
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
                                      selected:
                                          _checkedOutBranchId != null &&
                                          _checkedOutBranchId == node.branchId,
                                      hasAdoptedSibling:
                                          node.kind ==
                                              TurnGraphNodeKind.sideBranch &&
                                          node.anchorEntryId != null &&
                                          landedAnchors.contains(
                                            node.anchorEntryId,
                                          ) &&
                                          node.branchStatus !=
                                              SideBranchStatus.landed,
                                      onTap:
                                          node.kind ==
                                                  TurnGraphNodeKind
                                                      .sideBranch &&
                                              node.branchId != null
                                          ? () => setState(() {
                                              _checkedOutBranchId =
                                                  _checkedOutBranchId ==
                                                      node.branchId
                                                  ? null
                                                  : node.branchId;
                                            })
                                          : null,
                                      onFork:
                                          node.lane == 0 &&
                                              node.entryId != null &&
                                              !node.detached
                                          ? () => _forkFromAnchor(node.entryId!)
                                          : null,
                                      onReset:
                                          node.lane == 0 &&
                                              node.entryId != null &&
                                              !node.detached
                                          ? () => _resetMainline(node.entryId!)
                                          : null,
                                      onPin:
                                          node.kind ==
                                                  TurnGraphNodeKind
                                                      .sideBranch &&
                                              node.branchId != null &&
                                              !node.detached
                                          ? () => _togglePin(node)
                                          : null,
                                      onEdit:
                                          node.kind ==
                                                  TurnGraphNodeKind
                                                      .sideBranch &&
                                              node.branchId != null &&
                                              !node.detached
                                          ? () => _beginEditBranch(node)
                                          : null,
                                      onLand:
                                          node.kind ==
                                                  TurnGraphNodeKind
                                                      .sideBranch &&
                                              node.branchId != null &&
                                              node.branchStatus ==
                                                  SideBranchStatus.active
                                          ? () => _landBranch(
                                              node.branchId!,
                                              switchAdopted:
                                                  node.anchorEntryId != null &&
                                                  landedAnchors.contains(
                                                    node.anchorEntryId,
                                                  ),
                                            )
                                          : null,
                                      onPrune:
                                          node.kind ==
                                                  TurnGraphNodeKind
                                                      .sideBranch &&
                                              node.branchId != null &&
                                              node.branchStatus ==
                                                  SideBranchStatus.active
                                          ? () => _pruneBranch(node.branchId!)
                                          : null,
                                      onRestore:
                                          node.kind ==
                                                  TurnGraphNodeKind
                                                      .sideBranch &&
                                              node.branchId != null &&
                                              node.branchStatus ==
                                                  SideBranchStatus.detached
                                          ? () =>
                                                _restoreBranch(node.branchId!)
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

            // M3 Checked-Out Side Branch Inspector & Multi-Turn Follow-up
            if (checkedOutBranch != null)
              Container(
                key: const ValueKey<String>('tg-branch-checkout'),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  border: Border(
                    top: BorderSide(
                      color: colors.accentPrimary.withValues(alpha: 0.45),
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Branch: ${checkedOutBranch.title ?? checkedOutBranch.agentProfileId} (${checkedOutEntries.length})',
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 11.5,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close branch inspector',
                          icon: const Icon(Icons.close_rounded, size: 15),
                          visualDensity: VisualDensity.compact,
                          onPressed: () =>
                              setState(() => _checkedOutBranchId = null),
                        ),
                      ],
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 140),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: checkedOutEntries.length,
                        itemBuilder: (ctx, idx) {
                          final e = checkedOutEntries[idx];
                          final agentLabel =
                              widget.agentRegistry?.profiles
                                  .where(
                                    (p) =>
                                        p.id == checkedOutBranch.agentProfileId,
                                  )
                                  .firstOrNull
                                  ?.name ??
                              checkedOutBranch.agentProfileId;
                          if (e is ThoughtEntry) {
                            final expanded = _expandedInspectorThoughtIds
                                .contains(e.id);
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  InkWell(
                                    key: ValueKey<String>(
                                      'tg-inspector-thought-${e.id}',
                                    ),
                                    borderRadius: BorderRadius.circular(5),
                                    onTap: () {
                                      setState(() {
                                        if (expanded) {
                                          _expandedInspectorThoughtIds.remove(
                                            e.id,
                                          );
                                        } else {
                                          _expandedInspectorThoughtIds.add(
                                            e.id,
                                          );
                                        }
                                      });
                                    },
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          expanded
                                              ? Icons.expand_more_rounded
                                              : Icons.chevron_right_rounded,
                                          size: 13,
                                          color: colors.textMuted,
                                        ),
                                        const SizedBox(width: 2),
                                        Text(
                                          e.isCompleted
                                              ? 'Thought'
                                              : 'Thinking…',
                                          style: PolyglotTypography.uiLabel(
                                            colors.textMuted,
                                            size: 10.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (expanded)
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        left: 14,
                                        top: 2,
                                      ),
                                      child: Text(
                                        e.text,
                                        style: PolyglotTypography.uiLabel(
                                          colors.textMuted,
                                          size: 10.5,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            );
                          }
                          final prefix = e is UserPromptEntry
                              ? 'You: '
                              : '$agentLabel: ';
                          final body = switch (e) {
                            UserPromptEntry() => e.text,
                            AssistantMessageEntry() => e.text,
                            ToolCallEntry() => e.title,
                            LocalShellEntry() => e.command,
                            ProviderHandoffEntry() => e.toAgentName,
                            ThoughtEntry() => '',
                          };
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text(
                              '$prefix$body',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                e is UserPromptEntry
                                    ? colors.textPrimary
                                    : colors.textSecondary,
                                size: 11,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    if (checkedOutBranch.status !=
                        SideBranchStatus.detached) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey<String>('tg-followup-input'),
                              controller: _followupController,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 11.5,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: 'Follow up inside this side branch…',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 6,
                                ),
                              ),
                              onSubmitted: (_) =>
                                  unawaited(_sendBranchFollowup()),
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: 'Send branch follow-up',
                            icon: const Icon(Icons.send_rounded, size: 16),
                            visualDensity: VisualDensity.compact,
                            onPressed: _sendBranchFollowup,
                          ),
                        ],
                      ),
                    ],
                  ],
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

      canvas.drawCircle(center, radius + 1.5, Paint()..color = surfaceColor);
      canvas.drawCircle(center, radius, Paint()..color = color);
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
    this.selected = false,
    this.hasAdoptedSibling = false,
    this.onTap,
    this.onFork,
    this.onReset,
    this.onPin,
    this.onEdit,
    this.onLand,
    this.onPrune,
    this.onRestore,
  });

  final TurnGraphNode node;
  final bool selected;
  final bool hasAdoptedSibling;
  final VoidCallback? onTap;
  final VoidCallback? onFork;
  final VoidCallback? onReset;
  final VoidCallback? onPin;
  final VoidCallback? onEdit;
  final VoidCallback? onLand;
  final VoidCallback? onPrune;
  final VoidCallback? onRestore;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return InkWell(
      onTap: onTap,
      child: Opacity(
        opacity: node.detached ? 0.5 : 1.0,
        child: Container(
          height: _kRowHeight,
          padding: const EdgeInsets.only(right: 6),
          decoration: BoxDecoration(
            color: selected
                ? colors.accentPrimary.withValues(alpha: 0.12)
                : null,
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
                        if (node.pinned)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(
                              Icons.push_pin_rounded,
                              size: 11,
                              color: colors.accentPrimary,
                            ),
                          ),
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              children: <InlineSpan>[
                                TextSpan(
                                  text: node.label,
                                  style: PolyglotTypography.uiLabel(
                                    colors.textPrimary,
                                    size: 11.5,
                                  ),
                                ),
                                if (node.branchStatus != null)
                                  TextSpan(
                                    text: '  ${node.branchStatus!.name}',
                                    style: PolyglotTypography.uiLabel(
                                      colors.textMuted,
                                      size: 10,
                                    ),
                                  ),
                                for (final tag in node.tags.take(2))
                                  TextSpan(
                                    text: '  #$tag',
                                    style: PolyglotTypography.uiLabel(
                                      colors.accentPrimary,
                                      size: 10,
                                    ),
                                  ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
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
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 26,
                    height: 26,
                  ),
                  onPressed: onFork,
                ),
              if (onReset != null)
                IconButton(
                  tooltip: 'Reset mainline here',
                  icon: const Icon(Icons.history_rounded, size: 15),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 26,
                    height: 26,
                  ),
                  onPressed: onReset,
                ),
              if (onPin != null)
                IconButton(
                  tooltip: node.pinned ? 'Unpin branch' : 'Pin branch',
                  icon: Icon(
                    Icons.push_pin_outlined,
                    size: 14,
                    color: node.pinned ? colors.accentPrimary : null,
                  ),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 24,
                    height: 24,
                  ),
                  onPressed: onPin,
                ),
              if (onEdit != null)
                IconButton(
                  tooltip: 'Rename & tag branch',
                  icon: const Icon(Icons.label_outline_rounded, size: 14),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 24,
                    height: 24,
                  ),
                  onPressed: onEdit,
                ),
              if (onLand != null)
                IconButton(
                  tooltip: hasAdoptedSibling
                      ? 'Switch adopted reply'
                      : 'Adopt / Land onto main',
                  icon: const Icon(Icons.call_merge_rounded, size: 15),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 26,
                    height: 26,
                  ),
                  onPressed: onLand,
                ),
              if (onPrune != null)
                IconButton(
                  tooltip: 'Prune side branch',
                  icon: const Icon(Icons.delete_outline_rounded, size: 15),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 24,
                    height: 24,
                  ),
                  onPressed: onPrune,
                ),
              if (onRestore != null)
                IconButton(
                  tooltip: 'Restore pruned branch',
                  icon: const Icon(Icons.restore_rounded, size: 15),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 26,
                    height: 26,
                  ),
                  onPressed: onRestore,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
