import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_profile.dart';
import '../../../agents/agent_registry.dart';
import '../../../infra/desktop_window.dart';
import '../../../infra/file_preview_loader.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../session/session_controller.dart';
import '../../../session/transcript_models.dart';
import '../../../session/turn_graph_layout.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../../design/provider_icon.dart';
import '../settings/settings_primitives.dart';
import '../transcript/markdown_view.dart';
import '../transcript/thought_row.dart';
import '../transcript/tool_call_row.dart';
import 'branch_dialogs.dart';
import 'turn_graph_palette.dart';

const double _kRowHeight = 56.0;
const double _kLeftPad = 14.0;
const double _kListTopPad = 6.0;

enum _GraphRowMenuAction {
  replaceAdopted,
  pinToggle,
  renameTag,
  peerPeek,
  cancelTurn,
  jumpToLanded,
  prune,
  restore,
}

/// Aerospace virtualized Turn Graph panel (ADR 0007):
/// - Single telemetry header (`TURN GRAPH · EPOCH XX · N ACTIVE`) with
///   collapsible Search & Broadcast drawers and Detached/Undo triggers.
/// - `SettingsSegmentedControl<TurnGraphFilter>` + provider filter strip.
/// - 120 fps virtualized `ListView.builder(itemExtent: _kRowHeight)` paired
///   with a viewport-clipped, rounded-elbow `CustomPainter` Git-rail and
///   hover ancestry highlight.
/// - Multi-select checkboxes + contextual batch landing (`landBranches`),
///   additive Adopt default, explicit Replace Adopted overflow, Fork dialog,
///   and Reset Mainline confirmation + Undo banner.
/// - Expandable & resizable Aerospace Branch Inspector rendering full
///   [PolyglotMarkdownView], [PolyglotThoughtRow], [ToolCallRow], Peer Peek,
///   staleness badge, Worktree badge, and per-branch follow-up input.
final class TurnGraphTab extends StatefulWidget {
  const TurnGraphTab({
    super.key,
    required this.session,
    this.agentRegistry,
    this.settings,
    this.focusedBranchId,
    this.focusRevision = 0,
    this.onSelectEntry,
    this.onOpenFileLink,
    this.onOpenImage,
    this.onOpenDiffInReview,
    this.remoteFileLoader,
  });

  final SessionController? session;
  final AgentRegistry? agentRegistry;
  final AppSettings? settings;
  final String? focusedBranchId;
  final int focusRevision;
  final ValueChanged<String>? onSelectEntry;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final ValueChanged<String>? onOpenImage;
  final ValueChanged<String>? onOpenDiffInReview;
  final RemoteAssetPreviewLoader? remoteFileLoader;

  @override
  State<TurnGraphTab> createState() => _TurnGraphTabState();
}

final class _TurnGraphTabState extends State<TurnGraphTab> {
  final ScrollController _graphScrollController = ScrollController();
  final TextEditingController _broadcastController = TextEditingController();
  final TextEditingController _filterController = TextEditingController();
  final TextEditingController _titleEditController = TextEditingController();
  final TextEditingController _tagsEditController = TextEditingController();
  final Map<String, TextEditingController> _followupControllers =
      <String, TextEditingController>{};

  final Set<String> _selectedTargets = <String>{};
  final Set<String> _selectedBranchIds = <String>{};
  final Set<String> _expandedInspectorThoughtIds = <String>{};
  final Set<String> _expandedInspectorToolIds = <String>{};

  String? _lastSessionId;
  bool _showDetached = false;
  bool _showSearch = false;
  bool _showBroadcast = false;
  bool _broadcasting = false;
  late BranchReturnPolicy _returnPolicy;
  TurnGraphFilter _filter = TurnGraphFilter.all;
  String? _agentFilter;
  String _searchQuery = '';
  String? _checkedOutBranchId;
  String? _editingBranchId;
  String? _hoveredNodeId;
  String? _statusBanner;
  SettingsTone _statusTone = SettingsTone.accent;
  bool _statusOffersUndo = false;
  Timer? _statusTimer;
  double _inspectorHeight = 250.0;
  bool _inspectorExpanded = false;

  String? _peerPeekBranchId;
  BranchPeekResult? _peerPeekResult;
  bool _peekingBranch = false;

  @override
  void initState() {
    super.initState();
    _lastSessionId = widget.session?.state.id;
    _returnPolicy =
        widget.settings?.defaultBranchReturnPolicy ?? BranchReturnPolicy.direct;
    _seedDefaultTargets();
    if (widget.focusedBranchId != null) {
      _checkedOutBranchId = widget.focusedBranchId;
    }
  }

  @override
  void didUpdateWidget(covariant TurnGraphTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextSessionId = widget.session?.state.id;
    final sessionChanged =
        oldWidget.session != widget.session || _lastSessionId != nextSessionId;
    if (sessionChanged) {
      _lastSessionId = nextSessionId;
      _resetSessionScopedState();
      _seedDefaultTargets();
    } else if (oldWidget.agentRegistry != widget.agentRegistry) {
      _seedDefaultTargets();
    }
    if (oldWidget.settings?.defaultBranchReturnPolicy !=
            widget.settings?.defaultBranchReturnPolicy &&
        widget.settings != null &&
        !_showBroadcast) {
      _returnPolicy = widget.settings!.defaultBranchReturnPolicy;
    }
    if (widget.focusedBranchId != null &&
        (oldWidget.focusRevision != widget.focusRevision ||
            (sessionChanged && widget.focusedBranchId != null))) {
      _checkedOutBranchId = widget.focusedBranchId;
    }
  }

  void _resetSessionScopedState() {
    _statusTimer?.cancel();
    _statusTimer = null;
    for (final ctrl in _followupControllers.values) {
      ctrl.dispose();
    }
    _followupControllers.clear();
    _broadcastController.clear();
    _filterController.clear();
    _titleEditController.clear();
    _tagsEditController.clear();
    _selectedTargets.clear();
    _selectedBranchIds.clear();
    _expandedInspectorThoughtIds.clear();
    _expandedInspectorToolIds.clear();
    _showDetached = false;
    _showSearch = false;
    _showBroadcast = false;
    _broadcasting = false;
    _returnPolicy =
        widget.settings?.defaultBranchReturnPolicy ?? BranchReturnPolicy.direct;
    _filter = TurnGraphFilter.all;
    _agentFilter = null;
    _searchQuery = '';
    _checkedOutBranchId = widget.focusedBranchId;
    _editingBranchId = null;
    _hoveredNodeId = null;
    _statusBanner = null;
    _statusOffersUndo = false;
    _inspectorExpanded = false;
    _peerPeekBranchId = null;
    _peerPeekResult = null;
    _peekingBranch = false;
    if (_graphScrollController.hasClients) {
      _graphScrollController.jumpTo(0.0);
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

  String _agentDisplayName(String agentId) {
    for (final p in _availableProfiles()) {
      if (p.id == agentId && p.name.trim().isNotEmpty) return p.name;
    }
    return switch (agentId) {
      'codex' => 'Codex',
      'grok' => 'Grok',
      'agy' => 'Antigravity',
      'claude' => 'Claude',
      'gemini' => 'Gemini',
      _ => agentId,
    };
  }

  TextEditingController _followupControllerFor(String branchId) =>
      _followupControllers.putIfAbsent(branchId, TextEditingController.new);

  void _showStatus(
    String message, {
    SettingsTone tone = SettingsTone.accent,
    bool offersUndo = false,
  }) {
    _statusTimer?.cancel();
    setState(() {
      _statusBanner = message;
      _statusTone = tone;
      _statusOffersUndo = offersUndo;
    });
    _statusTimer = Timer(const Duration(seconds: 6), () {
      if (mounted) {
        setState(() {
          _statusBanner = null;
          _statusOffersUndo = false;
        });
      }
    });
  }

  @override
  void dispose() {
    _statusTimer?.cancel();
    _graphScrollController.dispose();
    _broadcastController.dispose();
    _filterController.dispose();
    _titleEditController.dispose();
    _tagsEditController.dispose();
    for (final ctrl in _followupControllers.values) {
      ctrl.dispose();
    }
    _followupControllers.clear();
    super.dispose();
  }

  Future<void> _runBroadcast() async {
    final controller = widget.session;
    final prompt = _broadcastController.text.trim();
    if (controller == null || prompt.isEmpty || _selectedTargets.isEmpty) {
      return;
    }
    final l10n = context.l10n;
    setState(() {
      _broadcasting = true;
      _statusBanner = null;
    });
    try {
      final targets = _selectedTargets
          .take(4)
          .map((id) => BranchTargetSpec(agentProfileId: id))
          .toList(growable: false);
      final singleRound =
          widget.settings?.broadcastSingleRoundDefault ?? true;
      final created = await controller.broadcastPrompt(
        prompt: prompt,
        targets: targets,
        autoLand: _returnPolicy == BranchReturnPolicy.direct,
        returnPolicy: _returnPolicy,
        maxRounds: singleRound ? 1 : null,
      );
      if (!mounted) return;
      _broadcastController.clear();
      if (singleRound) {
        _showBroadcast = false;
      }
      _showStatus(
        l10n.turnGraphNoticeBroadcastLaunched(created.length),
        tone: SettingsTone.success,
      );
    } catch (err) {
      if (!mounted) return;
      _showStatus('$err', tone: SettingsTone.danger);
    } finally {
      if (mounted) setState(() => _broadcasting = false);
    }
  }

  Future<void> _forkFromAnchor(String anchorEntryId) async {
    final controller = widget.session;
    if (controller == null) return;
    final profiles = _availableProfiles();
    if (profiles.isEmpty) return;
    final defaultTarget = profiles
        .map((p) => p.id)
        .firstWhere(
          (id) => id != controller.state.agentProfileId,
          orElse: () => profiles.first.id,
        );
    final req = await BranchForkDialog.show(
      context,
      profiles: profiles,
      initialAgentId: defaultTarget,
      initialReturnPolicy:
          widget.settings?.defaultBranchReturnPolicy ??
          BranchReturnPolicy.manual,
    );
    if (req == null || !mounted) return;
    final l10n = context.l10n;
    try {
      final created = await controller.forkBranch(
        anchorEntryId: anchorEntryId,
        agentProfileId: req.agentProfileId,
        prompt: req.prompt,
        autoLand: req.returnPolicy == BranchReturnPolicy.direct,
        returnPolicy: req.returnPolicy,
      );
      if (!mounted) return;
      if (created != null) {
        setState(() => _checkedOutBranchId = created.branchId);
      }
      _showStatus(
        l10n.turnGraphNoticeForked(_agentDisplayName(req.agentProfileId)),
        tone: SettingsTone.success,
      );
    } catch (err) {
      if (!mounted) return;
      _showStatus('$err', tone: SettingsTone.danger);
    }
  }

  Future<void> _landBranch(
    String branchId, {
    bool switchAdopted = false,
  }) async {
    final controller = widget.session;
    if (controller == null) return;
    final l10n = context.l10n;
    final res = await controller.landBranch(
      branchId: branchId,
      switchAdopted: switchAdopted,
    );
    if (!mounted) return;
    _selectedBranchIds.remove(branchId);
    if (res != null) {
      final msg = res.replacedExisting
          ? (switchAdopted
                ? l10n.turnGraphNoticeSwitchedAdopted
                : l10n.turnGraphNoticeUpdatedMainline)
          : l10n.turnGraphNoticeLandedSingle;
      _showStatus(msg, tone: SettingsTone.success);
    }
  }

  Future<void> _landSelectedBranches(List<String> branchIds) async {
    final controller = widget.session;
    if (controller == null || branchIds.isEmpty) return;
    final l10n = context.l10n;
    final res = await controller.landBranches(
      branchIds: branchIds,
      switchAdopted: false,
    );
    if (!mounted) return;
    setState(() => _selectedBranchIds.removeAll(branchIds));
    if (res != null && res.items.isNotEmpty) {
      _showStatus(
        res.items.length == 1
            ? l10n.turnGraphNoticeLandedSingle
            : l10n.turnGraphNoticeLandedBatch(res.items.length),
        tone: SettingsTone.success,
      );
    }
  }

  Future<void> _pruneSelectedBranches(List<String> branchIds) async {
    final controller = widget.session;
    if (controller == null || branchIds.isEmpty) return;
    final l10n = context.l10n;
    var prunedAny = false;
    for (final id in branchIds) {
      if (await controller.pruneBranch(branchId: id)) {
        prunedAny = true;
      }
    }
    if (!mounted) return;
    setState(() {
      if (branchIds.contains(_checkedOutBranchId)) {
        _checkedOutBranchId = null;
      }
      _selectedBranchIds.removeAll(branchIds);
    });
    if (prunedAny) {
      _showStatus(l10n.turnGraphNoticePruned, tone: SettingsTone.neutral);
    }
  }

  Future<void> _pruneBranch(String branchId) async {
    final controller = widget.session;
    if (controller == null) return;
    final l10n = context.l10n;
    final ok = await controller.pruneBranch(branchId: branchId);
    if (!mounted) return;
    if (ok) {
      setState(() {
        if (_checkedOutBranchId == branchId) _checkedOutBranchId = null;
        _selectedBranchIds.remove(branchId);
      });
      _showStatus(l10n.turnGraphNoticePruned, tone: SettingsTone.neutral);
    }
  }

  Future<void> _restoreBranch(String branchId) async {
    final controller = widget.session;
    if (controller == null) return;
    final l10n = context.l10n;
    final ok = await controller.restoreBranch(branchId: branchId);
    if (!mounted) return;
    if (ok) {
      _showStatus(l10n.turnGraphNoticeRestored, tone: SettingsTone.success);
    }
  }

  Future<void> _cancelBranch(String branchId) async {
    final controller = widget.session;
    if (controller == null) return;
    await controller.cancelBranch(branchId: branchId);
  }

  Future<void> _peekBranch(String branchId) async {
    final controller = widget.session;
    if (controller == null || _peekingBranch) return;
    setState(() {
      _checkedOutBranchId = branchId;
      _peerPeekBranchId = branchId;
      _peekingBranch = true;
    });
    try {
      final res = await controller.peekBranch(branchId: branchId);
      if (!mounted) return;
      setState(() {
        _peerPeekBranchId = branchId;
        _peerPeekResult = res;
        _peekingBranch = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() => _peekingBranch = false);
      _showStatus('$err', tone: SettingsTone.danger);
    }
  }

  Future<void> _togglePin(TurnGraphNode node) async {
    final controller = widget.session;
    final bid = node.branchId;
    if (controller == null || bid == null) return;
    await controller.updateBranch(branchId: bid, pinned: !node.pinned);
  }

  void _beginEditBranch(SideBranch branch) {
    setState(() {
      _editingBranchId = branch.branchId;
      _titleEditController.text =
          (branch.title != null && branch.title!.trim().isNotEmpty)
          ? branch.title!.trim()
          : _agentDisplayName(branch.agentProfileId);
      _tagsEditController.text = branch.tags.join(', ');
    });
  }

  Future<void> _saveBranchEdit() async {
    final controller = widget.session;
    final bid = _editingBranchId;
    if (controller == null || bid == null) return;
    final l10n = context.l10n;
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
    setState(() => _editingBranchId = null);
    _showStatus(l10n.turnGraphNoticeUpdatedMeta, tone: SettingsTone.success);
  }

  Future<void> _sendBranchFollowup(String branchId) async {
    final controller = widget.session;
    final ctrl = _followupControllerFor(branchId);
    final text = ctrl.text.trim();
    if (controller == null || text.isEmpty) return;
    final ok = await controller.sendBranchPrompt(
      branchId: branchId,
      prompt: text,
    );
    if (!mounted) return;
    if (ok) {
      ctrl.clear();
    }
  }

  Future<void> _confirmAndResetMainline(String anchorEntryId) async {
    final controller = widget.session;
    if (controller == null) return;
    final confirmed = await ResetMainlineConfirmDialog.show(context);
    if (!confirmed || !mounted) return;
    final l10n = context.l10n;
    final res = await controller.resetMainline(anchorEntryId);
    if (!mounted) return;
    if (res != null) {
      _showStatus(
        l10n.turnGraphNoticeResetMainline(res.mainlineEpoch),
        tone: SettingsTone.warning,
        offersUndo: true,
      );
    }
  }

  Future<void> _undoReset() async {
    final controller = widget.session;
    if (controller == null) return;
    final l10n = context.l10n;
    final ok = await controller.undoLastMainlineReset();
    if (!mounted) return;
    if (ok) {
      _showStatus(l10n.turnGraphNoticeUndidReset, tone: SettingsTone.success);
    }
  }

  int _mainlineTurnsSinceAnchor(SessionSnapshot snap, String anchorEntryId) {
    final mainline = snap.activeMainlineEntries;
    final anchorIdx = mainline.indexWhere((e) => e.id == anchorEntryId);
    if (anchorIdx < 0) return 0;
    var count = 0;
    for (var i = anchorIdx + 1; i < mainline.length; i++) {
      if (mainline[i] is UserPromptEntry) {
        count++;
      }
    }
    return count;
  }

  ({Set<String> nodes, Set<String> edges}) _computeHoverAncestry(
    TurnGraphLayout layout,
    String? hoveredNodeId,
  ) {
    if (hoveredNodeId == null) {
      return (nodes: const <String>{}, edges: const <String>{});
    }
    final hovered = layout.nodes
        .where((n) => n.id == hoveredNodeId)
        .firstOrNull;
    if (hovered == null) {
      return (nodes: const <String>{}, edges: const <String>{});
    }
    final hiNodes = <String>{hovered.id};
    final hiEdges = <String>{};
    final rowToNodeId = <int, String>{
      for (final n in layout.nodes) n.row: n.id,
    };
    if (hovered.kind == TurnGraphNodeKind.sideBranch) {
      for (final e in layout.edges) {
        if (e.kind == TurnGraphEdgeKind.fork && e.toRow == hovered.row) {
          hiEdges.add(e.id);
          final src = rowToNodeId[e.fromRow];
          if (src != null) hiNodes.add(src);
        } else if (e.kind == TurnGraphEdgeKind.land &&
            e.fromRow == hovered.row) {
          hiEdges.add(e.id);
          final dst = rowToNodeId[e.toRow];
          if (dst != null) hiNodes.add(dst);
        }
      }
    } else {
      for (final e in layout.edges) {
        if (e.fromRow == hovered.row || e.toRow == hovered.row) {
          hiEdges.add(e.id);
          final a = rowToNodeId[e.fromRow];
          final b = rowToNodeId[e.toRow];
          if (a != null) hiNodes.add(a);
          if (b != null) hiNodes.add(b);
        }
      }
    }
    return (nodes: hiNodes, edges: hiEdges);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final controller = widget.session;
    if (controller == null) {
      return _EmptyGraphPlaceholder(
        title: l10n.turnGraphEmptyTitle,
        subtitle: l10n.turnGraphNoticeNoSession,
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
          agentFilter: _agentFilter,
        );
        final profiles = _availableProfiles();
        final activeBranchCount = snap.sideBranches
            .where((b) => b.status == SideBranchStatus.active)
            .length;
        final laneCount = math.max(1, layout.laneCount);
        final laneSpacing = laneCount > 8
            ? 12.0
            : (laneCount > 5 ? 15.0 : 18.0);
        final railWidth = _kLeftPad + (laneCount - 1) * laneSpacing + _kLeftPad;

        final landedAnchors = <String>{
          for (final b in snap.sideBranches)
            if (b.status == SideBranchStatus.landed) b.anchorEntryId,
        };
        final branchById = <String, SideBranch>{
          for (final b in snap.sideBranches) b.branchId: b,
        };
        final checkedOutBranch = _checkedOutBranchId == null
            ? null
            : branchById[_checkedOutBranchId];
        final checkedOutEntries = checkedOutBranch == null
            ? const <TranscriptEntry>[]
            : snap.entries
                  .where(
                    (e) =>
                        e.branchId == checkedOutBranch.branchId &&
                        (_showDetached || !e.detached),
                  )
                  .toList(growable: false);

        // Distinct agents participating in branches (for optional provider filter).
        final participatingAgentIds = <String>{
          for (final b in snap.sideBranches) b.agentProfileId,
        }.toList(growable: false);

        final validSelectedIds = _selectedBranchIds
            .where((id) {
              final b = branchById[id];
              return b != null && b.status != SideBranchStatus.detached;
            })
            .toList(growable: false);
        final selectedLandableIds = validSelectedIds
            .where((id) {
              final b = branchById[id]!;
              return b.status == SideBranchStatus.active ||
                  b.hasUnlandedUpdates;
            })
            .toList(growable: false);
        final selectedPrunableIds = validSelectedIds
            .where((id) => branchById[id]!.status == SideBranchStatus.active)
            .toList(growable: false);

        final ancestry = _computeHoverAncestry(layout, _hoveredNodeId);
        final hasActiveFilters =
            _filter != TurnGraphFilter.all ||
            _searchQuery.trim().isNotEmpty ||
            (_agentFilter != null && _agentFilter!.isNotEmpty);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. Aerospace Telemetry Header
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 8),
              child: Row(
                children: [
                  ForkBranchGlyph(color: colors.accentPrimary, size: 13),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${l10n.turnGraphHeading} · '
                      '${l10n.turnGraphEpochLabel(snap.mainlineEpoch)} · '
                      '${l10n.turnGraphActiveCount(activeBranchCount)}',
                      key: const ValueKey<String>('tg-telemetry-header'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        colors.textSecondary,
                        size: 9.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (controller.canUndoMainlineReset) ...[
                    SettingsButton(
                      key: const ValueKey<String>('tg-undo-reset'),
                      label: l10n.turnGraphUndoReset,
                      icon: Icons.undo_rounded,
                      variant: SettingsButtonVariant.quiet,
                      compact: true,
                      onTap: _undoReset,
                    ),
                    const SizedBox(width: 2),
                  ],
                  PolyglotIconButton(
                    key: const ValueKey<String>('tg-toggle-search'),
                    icon: PolyglotIcons.search,
                    size: 14,
                    padding: const EdgeInsets.all(5),
                    active: _showSearch || _searchQuery.isNotEmpty,
                    tooltip: l10n.turnGraphSearchHint,
                    onPressed: () => setState(() {
                      _showSearch = !_showSearch;
                      if (!_showSearch && _searchQuery.isNotEmpty) {
                        _filterController.clear();
                        _searchQuery = '';
                      }
                    }),
                  ),
                  if (profiles.isNotEmpty)
                    PolyglotIconButton(
                      key: const ValueKey<String>('tg-toggle-broadcast'),
                      icon: Icons.podcasts_rounded,
                      size: 14,
                      padding: const EdgeInsets.all(5),
                      active: _showBroadcast,
                      tooltip: l10n.turnGraphBroadcastToggleTooltip,
                      onPressed: () =>
                          setState(() => _showBroadcast = !_showBroadcast),
                    ),
                  PolyglotIconButton(
                    key: const ValueKey<String>('tg-toggle-detached'),
                    icon: _showDetached
                        ? Icons.visibility_rounded
                        : Icons.visibility_off_outlined,
                    size: 14,
                    padding: const EdgeInsets.all(5),
                    active: _showDetached,
                    tooltip: _showDetached
                        ? l10n.turnGraphHideDetachedTooltip
                        : l10n.turnGraphShowDetachedTooltip,
                    onPressed: () =>
                        setState(() => _showDetached = !_showDetached),
                  ),
                ],
              ),
            ),

            // 2. Segmented filter bar + optional provider filter strip
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: SettingsSegmentedControl<TurnGraphFilter>(
                key: const ValueKey<String>('tg-filter-segmented'),
                value: _filter,
                expand: true,
                onElevatedSurface: false,
                items: [
                  (TurnGraphFilter.all, l10n.turnGraphFilterAll),
                  (TurnGraphFilter.active, l10n.turnGraphFilterActive),
                  (TurnGraphFilter.landed, l10n.turnGraphFilterLanded),
                  (TurnGraphFilter.pinned, l10n.turnGraphFilterPinned),
                ],
                onChanged: (next) => setState(() => _filter = next),
              ),
            ),

            if (participatingAgentIds.length >= 2)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      SettingsFilterChip(
                        key: const ValueKey<String>('tg-agent-filter-all'),
                        label: l10n.turnGraphFilterAllAgents,
                        selected: _agentFilter == null,
                        onTap: () => setState(() => _agentFilter = null),
                      ),
                      for (final id in participatingAgentIds) ...[
                        const SizedBox(width: 5),
                        SettingsFilterChip(
                          key: ValueKey<String>('tg-agent-filter-$id'),
                          label: _agentDisplayName(id),
                          selected: _agentFilter == id,
                          leading: ProviderIcon.forAgentId(
                            id,
                            size: 11.5,
                            branded: true,
                          ),
                          onTap: () => setState(
                            () => _agentFilter = _agentFilter == id ? null : id,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

            // 3. Collapsible Search Input
            AnimatedSize(
              duration: PolyglotMotion.normal(context),
              curve: PolyglotMotion.easeOut,
              alignment: Alignment.topCenter,
              child: (_showSearch || _searchQuery.isNotEmpty)
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                      child: SettingsTextField(
                        key: const ValueKey<String>('tg-filter-input'),
                        controller: _filterController,
                        leadingIcon: PolyglotIcons.search,
                        hintText: l10n.turnGraphSearchHint,
                        showClear: true,
                        onChanged: (v) => setState(() => _searchQuery = v),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),

            // 4. Collapsible Broadcast Drawer (collapsed by default)
            AnimatedSize(
              duration: PolyglotMotion.normal(context),
              curve: PolyglotMotion.easeOut,
              alignment: Alignment.topCenter,
              child: (_showBroadcast && profiles.isNotEmpty)
                  ? _buildBroadcastDrawer(colors, l10n, profiles)
                  : const SizedBox.shrink(),
            ),

            // 5. Contextual Multi-Select Batch Toolbar
            AnimatedSize(
              duration: PolyglotMotion.normal(context),
              curve: PolyglotMotion.easeOut,
              alignment: Alignment.topCenter,
              child: validSelectedIds.isNotEmpty
                  ? _buildBatchToolbar(
                      colors,
                      l10n,
                      totalSelected: validSelectedIds.length,
                      landableIds: selectedLandableIds,
                      prunableIds: selectedPrunableIds,
                    )
                  : const SizedBox.shrink(),
            ),

            // 6. Inline Rename & Tag Editor
            AnimatedSize(
              duration: PolyglotMotion.normal(context),
              curve: PolyglotMotion.easeOut,
              alignment: Alignment.topCenter,
              child: _editingBranchId != null
                  ? _buildBranchEditor(colors, l10n)
                  : const SizedBox.shrink(),
            ),

            // 7. Aerospace Notice Banner
            AnimatedSize(
              duration: PolyglotMotion.fast(context),
              curve: PolyglotMotion.easeOut,
              alignment: Alignment.topCenter,
              child: _statusBanner != null
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: SettingsNoticeBanner(
                              message: _statusBanner!,
                              tone: _statusTone,
                              onDismiss: () => setState(() {
                                _statusBanner = null;
                                _statusOffersUndo = false;
                              }),
                            ),
                          ),
                          if (_statusOffersUndo &&
                              controller.canUndoMainlineReset) ...[
                            const SizedBox(width: 6),
                            SettingsButton(
                              label: l10n.turnGraphUndoReset,
                              icon: Icons.undo_rounded,
                              variant: SettingsButtonVariant.secondary,
                              compact: true,
                              onTap: _undoReset,
                            ),
                          ],
                        ],
                      ),
                    )
                  : const SizedBox.shrink(),
            ),

            Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.4),
            ),

            // 8 & 9. Virtualized 120fps Graph Canvas + Expandable/Resizable Branch Inspector
            Expanded(
              child: LayoutBuilder(
                builder: (context, bodyConstraints) {
                  final maxInspectorHeight = (bodyConstraints.maxHeight * 0.58)
                      .clamp(140.0, 520.0);
                  final effectiveInspectorHeight =
                      _inspectorHeight.clamp(140.0, maxInspectorHeight);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!_inspectorExpanded || checkedOutBranch == null)
                        Expanded(
                          child: layout.nodes.isEmpty
                              ? _EmptyGraphPlaceholder(
                                  title: hasActiveFilters
                                      ? l10n.turnGraphNoMatchesTitle
                                      : l10n.turnGraphEmptyTitle,
                                  subtitle: hasActiveFilters
                                      ? l10n.turnGraphNoMatchesSubtitle
                                      : l10n.turnGraphEmptySubtitle,
                                )
                              : Stack(
                                  children: [
                                    Positioned(
                                      left: 0,
                                      top: 0,
                                      bottom: 0,
                                      width: railWidth,
                                      child: IgnorePointer(
                                        child: RepaintBoundary(
                                          child: CustomPaint(
                                            painter:
                                                _VirtualizedTurnGraphRailPainter(
                                                  layout: layout,
                                                  scrollController:
                                                      _graphScrollController,
                                                  colors: colors,
                                                  isDark: context.isDark,
                                                  laneSpacing: laneSpacing,
                                                  highlightedNodeIds:
                                                      ancestry.nodes,
                                                  highlightedEdgeIds:
                                                      ancestry.edges,
                                                  checkedOutBranchId:
                                                      _checkedOutBranchId,
                                                ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    ListView.builder(
                                      controller: _graphScrollController,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: _kListTopPad,
                                      ),
                                      itemExtent: _kRowHeight,
                                      itemCount: layout.nodes.length,
                                      itemBuilder: (context, idx) {
                                        final node = layout.nodes[idx];
                                        final branch = node.branchId != null
                                            ? branchById[node.branchId]
                                            : null;
                                        final isSide =
                                            node.kind ==
                                            TurnGraphNodeKind.sideBranch;
                                        final isCheckedOut =
                                            isSide &&
                                            _checkedOutBranchId != null &&
                                            _checkedOutBranchId ==
                                                node.branchId;
                                        final isBatchSelected =
                                            isSide &&
                                            node.branchId != null &&
                                            _selectedBranchIds.contains(
                                              node.branchId,
                                            );
                                        final hasLandedSibling =
                                            isSide &&
                                            node.anchorEntryId != null &&
                                            landedAnchors.contains(
                                              node.anchorEntryId,
                                            ) &&
                                            node.branchStatus !=
                                                SideBranchStatus.landed;
                                        final isLandable =
                                            isSide &&
                                            node.branchId != null &&
                                            (node.branchStatus ==
                                                    SideBranchStatus.active ||
                                                (node.branchStatus ==
                                                        SideBranchStatus
                                                            .landed &&
                                                    node.hasUnlandedUpdates));

                                        return _TurnGraphRow(
                                          key: ValueKey<String>(
                                            'tg-row-${node.id}',
                                          ),
                                          node: node,
                                          branchTitle: branch?.title?.trim(),
                                          railWidth: railWidth,
                                          agentNameResolver: _agentDisplayName,
                                          selected: isCheckedOut,
                                          dimmed:
                                              ancestry.nodes.isNotEmpty &&
                                              !ancestry.nodes.contains(node.id),
                                          batchSelected: isBatchSelected,
                                          showCheckboxAlways:
                                              validSelectedIds.isNotEmpty &&
                                              isLandable,
                                          canCheckSelect: isLandable,
                                          hasAdoptedSibling: hasLandedSibling,
                                          canLoadEarlier:
                                              node.isSyntheticAnchor &&
                                              snap.hasMoreBefore,
                                          onHoverChanged: (hovering) {
                                            if (hovering &&
                                                _hoveredNodeId != node.id) {
                                              setState(
                                                () => _hoveredNodeId = node.id,
                                              );
                                            } else if (!hovering &&
                                                _hoveredNodeId == node.id) {
                                              setState(
                                                () => _hoveredNodeId = null,
                                              );
                                            }
                                          },
                                          onToggleBatchSelect: isLandable
                                              ? () => setState(() {
                                                  final bid = node.branchId!;
                                                  if (_selectedBranchIds
                                                      .contains(bid)) {
                                                    _selectedBranchIds.remove(
                                                      bid,
                                                    );
                                                  } else {
                                                    _selectedBranchIds.add(bid);
                                                  }
                                                })
                                              : null,
                                          onTap: () {
                                            if (isSide &&
                                                node.branchId != null) {
                                              setState(() {
                                                _checkedOutBranchId =
                                                    _checkedOutBranchId ==
                                                        node.branchId
                                                    ? null
                                                    : node.branchId;
                                                if (_checkedOutBranchId ==
                                                    null) {
                                                  _inspectorExpanded = false;
                                                }
                                              });
                                            } else if (node.entryId != null &&
                                                !node.isSyntheticAnchor) {
                                              widget.onSelectEntry?.call(
                                                node.entryId!,
                                              );
                                            }
                                          },
                                          onLoadEarlier:
                                              node.isSyntheticAnchor &&
                                                  snap.hasMoreBefore
                                              ? () => unawaited(
                                                  controller.loadOlderEntries(),
                                                )
                                              : null,
                                          onFork:
                                              node.lane == 0 &&
                                                  node.entryId != null &&
                                                  !node.detached &&
                                                  !node.isSyntheticAnchor
                                              ? () => unawaited(
                                                  _forkFromAnchor(
                                                    node.entryId!,
                                                  ),
                                                )
                                              : null,
                                          onReset:
                                              node.lane == 0 &&
                                                  node.entryId != null &&
                                                  !node.detached &&
                                                  !node.isSyntheticAnchor
                                              ? () => unawaited(
                                                  _confirmAndResetMainline(
                                                    node.entryId!,
                                                  ),
                                                )
                                              : null,
                                          onLand:
                                              isSide &&
                                                  node.branchId != null &&
                                                  (node.branchStatus ==
                                                          SideBranchStatus
                                                              .active ||
                                                      (node.branchStatus ==
                                                              SideBranchStatus
                                                                  .landed &&
                                                          node
                                                              .hasUnlandedUpdates))
                                              ? () => unawaited(
                                                  _landBranch(
                                                    node.branchId!,
                                                    switchAdopted: false,
                                                  ),
                                                )
                                              : null,
                                          onRestore:
                                              isSide &&
                                                  node.branchId != null &&
                                                  node.branchStatus ==
                                                      SideBranchStatus.detached
                                              ? () => unawaited(
                                                  _restoreBranch(
                                                    node.branchId!,
                                                  ),
                                                )
                                              : null,
                                          onMenuAction:
                                              isSide && node.branchId != null
                                              ? (action) =>
                                                    _handleRowMenuAction(
                                                      action,
                                                      node: node,
                                                      branch: branch,
                                                    )
                                              : null,
                                        );
                                      },
                                    ),
                                  ],
                                ),
                        ),
                      if (checkedOutBranch != null)
                        _buildBranchInspector(
                          context,
                          colors,
                          l10n,
                          snap: snap,
                          branch: checkedOutBranch,
                          entries: checkedOutEntries,
                          hasLandedSibling:
                              landedAnchors.contains(
                                checkedOutBranch.anchorEntryId,
                              ) &&
                              checkedOutBranch.status !=
                                  SideBranchStatus.landed,
                          inspectorHeight: effectiveInspectorHeight,
                          maxInspectorHeight: maxInspectorHeight,
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  void _handleRowMenuAction(
    _GraphRowMenuAction action, {
    required TurnGraphNode node,
    required SideBranch? branch,
  }) {
    final bid = node.branchId;
    if (bid == null) return;
    switch (action) {
      case _GraphRowMenuAction.replaceAdopted:
        unawaited(_landBranch(bid, switchAdopted: true));
      case _GraphRowMenuAction.pinToggle:
        unawaited(_togglePin(node));
      case _GraphRowMenuAction.renameTag:
        if (branch != null) _beginEditBranch(branch);
      case _GraphRowMenuAction.peerPeek:
        unawaited(_peekBranch(bid));
      case _GraphRowMenuAction.cancelTurn:
        unawaited(_cancelBranch(bid));
      case _GraphRowMenuAction.jumpToLanded:
        if (node.summaryEntryId != null) {
          widget.onSelectEntry?.call(node.summaryEntryId!);
        }
      case _GraphRowMenuAction.prune:
        unawaited(_pruneBranch(bid));
      case _GraphRowMenuAction.restore:
        unawaited(_restoreBranch(bid));
    }
  }

  Widget _buildBroadcastDrawer(
    PolyglotColors colors,
    AppLocalizations l10n,
    List<AgentProfile> profiles,
  ) => Padding(
    key: const ValueKey<String>('tg-broadcast-drawer'),
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
    child: Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: colors.accentPrimary.withValues(alpha: 0.34),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              for (final p in profiles)
                SettingsFilterChip(
                  key: ValueKey<String>('tg-broadcast-target-${p.id}'),
                  label: p.name,
                  selected: _selectedTargets.contains(p.id),
                  leading: ProviderIcon.forAgentId(
                    p.id,
                    size: 11.5,
                    branded: true,
                  ),
                  onTap: () => setState(() {
                    if (_selectedTargets.contains(p.id)) {
                      if (_selectedTargets.length > 1) {
                        _selectedTargets.remove(p.id);
                      }
                    } else if (_selectedTargets.length < 4) {
                      _selectedTargets.add(p.id);
                    }
                  }),
                ),
            ],
          ),
          const SizedBox(height: 8),
          SettingsSegmentedControl<BranchReturnPolicy>(
            value: _returnPolicy,
            expand: true,
            items: [
              (BranchReturnPolicy.direct, l10n.branchPolicyDirect),
              (BranchReturnPolicy.manual, l10n.branchPolicyManual),
              (BranchReturnPolicy.agentDecided, l10n.branchPolicyAgentDecided),
            ],
            onChanged: (next) => setState(() => _returnPolicy = next),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: SettingsTextField(
                  key: const ValueKey<String>('tg-broadcast-input'),
                  controller: _broadcastController,
                  hintText: l10n.turnGraphBroadcastPromptHint,
                  onSubmitted: (_) => unawaited(_runBroadcast()),
                ),
              ),
              const SizedBox(width: 6),
              SettingsButton(
                key: const ValueKey<String>('tg-broadcast-submit'),
                label: l10n.turnGraphBroadcastButton,
                icon: Icons.call_split_rounded,
                variant: SettingsButtonVariant.primary,
                compact: true,
                loading: _broadcasting,
                onTap: _broadcasting ? null : () => unawaited(_runBroadcast()),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _buildBatchToolbar(
    PolyglotColors colors,
    AppLocalizations l10n, {
    required int totalSelected,
    required List<String> landableIds,
    required List<String> prunableIds,
  }) => Padding(
    key: const ValueKey<String>('tg-batch-toolbar'),
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.bgAccentSubtle.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: colors.accentPrimary.withValues(alpha: 0.36),
        ),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            l10n.turnGraphSelectedCount(totalSelected),
            style: PolyglotTypography.monoBadge(
              colors.accentPrimary,
              size: 10.5,
              weight: FontWeight.w600,
            ),
          ),
          if (landableIds.isNotEmpty)
            SettingsButton(
              key: const ValueKey<String>('tg-batch-land'),
              label: l10n.turnGraphBatchLand,
              icon: Icons.call_merge_rounded,
              variant: SettingsButtonVariant.primary,
              compact: true,
              onTap: () => unawaited(_landSelectedBranches(landableIds)),
            ),
          if (prunableIds.isNotEmpty)
            SettingsButton(
              key: const ValueKey<String>('tg-batch-prune'),
              label: l10n.turnGraphBatchPrune,
              variant: SettingsButtonVariant.quiet,
              compact: true,
              onTap: () => unawaited(_pruneSelectedBranches(prunableIds)),
            ),
          SettingsButton(
            key: const ValueKey<String>('tg-batch-clear'),
            label: l10n.turnGraphClearSelection,
            variant: SettingsButtonVariant.quiet,
            compact: true,
            onTap: () => setState(_selectedBranchIds.clear),
          ),
        ],
      ),
    ),
  );

  Widget _buildBranchEditor(PolyglotColors colors, AppLocalizations l10n) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        child: Container(
          key: const ValueKey<String>('tg-branch-editor'),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: colors.accentPrimary.withValues(alpha: 0.4),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsTextField(
                key: const ValueKey<String>('tg-edit-title'),
                controller: _titleEditController,
                hintText: l10n.turnGraphEditTitleHint,
                onSubmitted: (_) => unawaited(_saveBranchEdit()),
              ),
              const SizedBox(height: 6),
              SettingsTextField(
                key: const ValueKey<String>('tg-edit-tags'),
                controller: _tagsEditController,
                hintText: l10n.turnGraphEditTagsHint,
                onSubmitted: (_) => unawaited(_saveBranchEdit()),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  SettingsButton(
                    label: l10n.turnGraphEditCancel,
                    variant: SettingsButtonVariant.quiet,
                    compact: true,
                    onTap: () => setState(() => _editingBranchId = null),
                  ),
                  const SizedBox(width: 6),
                  SettingsButton(
                    key: const ValueKey<String>('tg-edit-save'),
                    label: l10n.turnGraphEditSave,
                    variant: SettingsButtonVariant.primary,
                    compact: true,
                    onTap: () => unawaited(_saveBranchEdit()),
                  ),
                ],
              ),
            ],
          ),
        ),
      );

  Widget _buildBranchInspector(
    BuildContext context,
    PolyglotColors colors,
    AppLocalizations l10n, {
    required SessionSnapshot snap,
    required SideBranch branch,
    required List<TranscriptEntry> entries,
    required bool hasLandedSibling,
    required double inspectorHeight,
    required double maxInspectorHeight,
  }) {
    final isStreaming =
        branch.turnStatus == BranchTurnStatus.running ||
        entries.any(
          (e) =>
              (e is AssistantMessageEntry && e.isStreaming) ||
              (e is ThoughtEntry && !e.isCompleted) ||
              (e is ToolCallEntry &&
                  (e.status == ToolCallStatus.pending ||
                      e.status == ToolCallStatus.inProgress)),
        );
    final staleTurns = _mainlineTurnsSinceAnchor(snap, branch.anchorEntryId);
    final turnCount = math.max(
      entries.whereType<UserPromptEntry>().length,
      entries.whereType<AssistantMessageEntry>().length,
    );
    final branchTitle =
        (branch.title != null && branch.title!.trim().isNotEmpty)
        ? branch.title!.trim()
        : _agentDisplayName(branch.agentProfileId);
    final showPeek =
        _peerPeekBranchId == branch.branchId && _peerPeekResult != null;
    final followupCtrl = _followupControllerFor(branch.branchId);
    final workspacePath = snap.workspacePath;

    final inspectorContent = Container(
      key: const ValueKey<String>('tg-branch-checkout'),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        border: Border(
          top: BorderSide(
            color: colors.accentPrimary.withValues(alpha: 0.42),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Drag handle for resizing when not maximized
          if (!_inspectorExpanded)
            MouseRegion(
              cursor: SystemMouseCursors.resizeRow,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragUpdate: (details) {
                  setState(() {
                    _inspectorHeight =
                        (_inspectorHeight - details.delta.dy).clamp(
                          140.0,
                          maxInspectorHeight,
                        );
                  });
                },
                child: SizedBox(
                  height: 10,
                  child: Center(
                    child: Container(
                      width: 30,
                      height: 3,
                      decoration: BoxDecoration(
                        color: colors.borderStrong.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // Inspector Header
          Padding(
            padding: EdgeInsets.fromLTRB(
              12,
              _inspectorExpanded ? 10 : 2,
              8,
              6,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ProviderIcon.forAgentId(
                      branch.agentProfileId,
                      size: 13,
                      branded: true,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        branchTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (isStreaming) ...[
                      SettingsIconButton(
                        icon: PolyglotIcons.stop,
                        tooltip: l10n.branchStripCancelTooltip,
                        danger: true,
                        compact: true,
                        onTap: () => unawaited(_cancelBranch(branch.branchId)),
                      ),
                      const SizedBox(width: 2),
                    ],
                    if (branch.status == SideBranchStatus.active) ...[
                      SettingsButton(
                        key: const ValueKey<String>('tg-inspector-adopt'),
                        label: hasLandedSibling
                            ? l10n.branchStripAlsoLand
                            : l10n.branchStripAdopt,
                        icon: Icons.call_merge_rounded,
                        variant: SettingsButtonVariant.primary,
                        compact: true,
                        onTap: () => unawaited(
                          _landBranch(branch.branchId, switchAdopted: false),
                        ),
                      ),
                      const SizedBox(width: 2),
                    ] else if (branch.status == SideBranchStatus.landed &&
                        branch.hasUnlandedUpdates) ...[
                      SettingsButton(
                        key: const ValueKey<String>('tg-inspector-reland'),
                        label: l10n.branchStripRelandUpdated,
                        icon: Icons.sync_rounded,
                        variant: SettingsButtonVariant.secondary,
                        compact: true,
                        onTap: () => unawaited(
                          _landBranch(branch.branchId, switchAdopted: false),
                        ),
                      ),
                      const SizedBox(width: 2),
                    ],
                    SettingsIconButton(
                      key: const ValueKey<String>('tg-inspector-peek'),
                      icon: Icons.visibility_outlined,
                      tooltip: l10n.turnGraphActionPeerPeek,
                      compact: true,
                      onTap: () => unawaited(_peekBranch(branch.branchId)),
                    ),
                    SettingsIconButton(
                      icon: _inspectorExpanded
                          ? Icons.close_fullscreen_rounded
                          : Icons.open_in_full_rounded,
                      tooltip: _inspectorExpanded
                          ? l10n.turnGraphCollapseInspectorTooltip
                          : l10n.turnGraphExpandInspectorTooltip,
                      compact: true,
                      onTap: () => setState(
                        () => _inspectorExpanded = !_inspectorExpanded,
                      ),
                    ),
                    SettingsIconButton(
                      icon: PolyglotIcons.close,
                      tooltip: l10n.turnGraphInspectorCloseTooltip,
                      compact: true,
                      onTap: () => setState(() {
                        _checkedOutBranchId = null;
                        _inspectorExpanded = false;
                      }),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  children: [
                    if (turnCount > 0)
                      SettingsStatusBadge(
                        label: l10n.turnGraphBranchTurnsCount(turnCount),
                        tone: SettingsTone.neutral,
                      ),
                    if (branch.status == SideBranchStatus.landed)
                      SettingsStatusBadge(
                        label: switch (branch.landedBy) {
                          BranchLandedBy.agent =>
                            l10n.branchStripReturnedByAgent,
                          BranchLandedBy.auto => l10n.branchStripAutoLanded,
                          BranchLandedBy.user || null =>
                            l10n.branchStripAdopted,
                        },
                        tone: SettingsTone.success,
                        icon: PolyglotIcons.check,
                      ),
                    if (branch.returnPolicy ==
                            BranchReturnPolicy.agentDecided &&
                        branch.status == SideBranchStatus.active)
                      SettingsStatusBadge(
                        label: isStreaming
                            ? l10n.branchStripAgentManaged
                            : l10n.branchStripAwaitingAgentReturn,
                        tone: SettingsTone.accent,
                      ),
                    if (staleTurns > 0 &&
                        branch.status == SideBranchStatus.active)
                      SettingsStatusBadge(
                        label: l10n.turnGraphInspectorStalePill(staleTurns),
                        tone: SettingsTone.warning,
                      ),
                    if (branch.worktreePath != null &&
                        branch.worktreePath!.trim().isNotEmpty)
                      SettingsStatusBadge(
                        label: l10n.turnGraphInspectorWorktreeBadge,
                        tone: SettingsTone.accent,
                        icon: Icons.account_tree_outlined,
                      ),
                    if (branch.suppressedQuestionsCount > 0)
                      SettingsStatusBadge(
                        label: l10n.turnGraphInspectorSuppressedQuestions(
                          branch.suppressedQuestionsCount,
                        ),
                        tone: SettingsTone.warning,
                      ),
                  ],
                ),
              ],
            ),
          ),

          // Optional Peer Peek Result Card
          if (showPeek)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Container(
                key: const ValueKey<String>('tg-inspector-peer-peek-card'),
                padding: const EdgeInsets.fromLTRB(9, 6, 6, 6),
                decoration: BoxDecoration(
                  color: colors.bgCanvas,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: colors.accentPrimary.withValues(alpha: 0.3),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.visibility_outlined,
                          size: 12,
                          color: colors.accentPrimary,
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            l10n.turnGraphInspectorPeerSummary(
                              _peerPeekResult!.mainlineDelta.length,
                              _peerPeekResult!.siblingSummaries.length,
                            ),
                            style: PolyglotTypography.monoBadge(
                              colors.accentPrimary,
                              size: 9.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                        SettingsIconButton(
                          icon: PolyglotIcons.close,
                          compact: true,
                          iconSize: 12,
                          onTap: () => setState(() {
                            _peerPeekResult = null;
                            _peerPeekBranchId = null;
                          }),
                        ),
                      ],
                    ),
                    for (final sib in _peerPeekResult!.siblingSummaries.take(3))
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => setState(
                              () => _checkedOutBranchId = sib.branchId,
                            ),
                            child: Row(
                              children: [
                                ProviderIcon.forAgentId(
                                  sib.agentProfileId,
                                  size: 11,
                                  branded: true,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  _agentDisplayName(sib.agentProfileId),
                                  style: PolyglotTypography.uiLabel(
                                    colors.textSecondary,
                                    size: 10.5,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                                if (sib.summaryPreview != null &&
                                    sib.summaryPreview!.trim().isNotEmpty) ...[
                                  const SizedBox(width: 5),
                                  Expanded(
                                    child: Text(
                                      sib.summaryPreview!.trim(),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: PolyglotTypography.uiLabel(
                                        colors.textMuted,
                                        size: 10.5,
                                        weight: FontWeight.w400,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),

          Divider(
            height: 1,
            thickness: 1,
            color: colors.borderSubtle.withValues(alpha: 0.4),
          ),

          // Rich Branch Transcript Entries
          Expanded(
            child: entries.isEmpty
                ? Center(
                    child: Text(
                      l10n.branchStripEmptyWaiting,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                    itemCount: entries.length,
                    itemBuilder: (ctx, idx) => _buildInspectorEntry(
                      ctx,
                      colors,
                      entries[idx],
                      workspacePath: workspacePath,
                    ),
                  ),
          ),

          // Per-Branch Follow-Up Input
          if (branch.status != SideBranchStatus.detached)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: SettingsTextField(
                      key: const ValueKey<String>('tg-followup-input'),
                      controller: followupCtrl,
                      hintText: l10n.branchStripFollowUpHint,
                      onSubmitted: (_) =>
                          unawaited(_sendBranchFollowup(branch.branchId)),
                    ),
                  ),
                  const SizedBox(width: 6),
                  SettingsIconButton(
                    key: const ValueKey<String>('tg-followup-send'),
                    icon: PolyglotIcons.send,
                    tooltip: l10n.branchStripSendFollowUpTooltip,
                    onTap: () =>
                        unawaited(_sendBranchFollowup(branch.branchId)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );

    if (_inspectorExpanded) {
      return Expanded(child: inspectorContent);
    }
    return SizedBox(height: inspectorHeight, child: inspectorContent);
  }

  Widget _buildInspectorEntry(
    BuildContext context,
    PolyglotColors colors,
    TranscriptEntry e, {
    required String workspacePath,
  }) {
    if (e is ThoughtEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: PolyglotThoughtRow(
          key: ValueKey<String>('tg-inspector-thought-row-${e.id}'),
          toggleKey: ValueKey<String>('tg-inspector-thought-${e.id}'),
          entry: e,
          compact: true,
          initialExpanded: _expandedInspectorThoughtIds.contains(e.id),
          onExpandedChanged: (expanded) {
            if (expanded) {
              _expandedInspectorThoughtIds.add(e.id);
            } else {
              _expandedInspectorThoughtIds.remove(e.id);
            }
          },
        ),
      );
    }
    if (e is UserPromptEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          decoration: BoxDecoration(
            color: colors.bgUserCard,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.55),
            ),
          ),
          child: PolyglotMarkdownView(
            data: e.text,
            workspacePath: workspacePath,
            onOpenFileLink: widget.onOpenFileLink,
            onOpenImage: widget.onOpenImage,
            remoteFileLoader: widget.remoteFileLoader,
            baseTextStyle: PolyglotTypography.body(
              colors.textPrimary,
              size: 12,
            ),
          ),
        ),
      );
    }
    if (e is AssistantMessageEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 7),
        child: PolyglotMarkdownView(
          key: ValueKey<String>('tg-inspector-md-${e.id}'),
          data: e.text.isEmpty && e.isStreaming ? '…' : e.text,
          isStreaming: e.isStreaming,
          workspacePath: workspacePath,
          onOpenFileLink: widget.onOpenFileLink,
          onOpenImage: widget.onOpenImage,
          remoteFileLoader: widget.remoteFileLoader,
          baseTextStyle: PolyglotTypography.body(
            colors.textPrimary,
            size: 12.5,
          ),
        ),
      );
    }
    if (e is ToolCallEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: ToolCallRow(
          key: ValueKey<String>('tg-inspector-tool-${e.id}'),
          entry: e,
          workspacePath: workspacePath,
          initialExpanded: _expandedInspectorToolIds.contains(e.id),
          onExpandedChanged: (expanded) {
            if (expanded) {
              _expandedInspectorToolIds.add(e.id);
            } else {
              _expandedInspectorToolIds.remove(e.id);
            }
          },
          onOpenDiffInReview: widget.onOpenDiffInReview,
          onPreviewFile: widget.onOpenFileLink != null
              ? (path) => widget.onOpenFileLink!(
                  FileLinkTarget(
                    path: DesktopWindow.resolveLocalPath(
                      path,
                      workspacePath: workspacePath,
                    ),
                  ),
                )
              : null,
        ),
      );
    }
    if (e is LocalShellEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Text(
          '\$ ${e.command}',
          style: PolyglotTypography.mono(colors.textSecondary, size: 11),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        e is ProviderHandoffEntry ? '→ ${e.toAgentName}' : '',
        style: PolyglotTypography.monoBadge(colors.textMuted, size: 10),
      ),
    );
  }
}

/// Viewport-clipped 120fps Aerospace Git-rail painter synchronized with the
/// virtualized [ListView.builder]'s [ScrollController].
final class _VirtualizedTurnGraphRailPainter extends CustomPainter {
  _VirtualizedTurnGraphRailPainter({
    required this.layout,
    required this.scrollController,
    required this.colors,
    required this.isDark,
    required this.laneSpacing,
    required this.highlightedNodeIds,
    required this.highlightedEdgeIds,
    this.checkedOutBranchId,
  }) : super(repaint: scrollController);

  final TurnGraphLayout layout;
  final ScrollController scrollController;
  final PolyglotColors colors;
  final bool isDark;
  final double laneSpacing;
  final Set<String> highlightedNodeIds;
  final Set<String> highlightedEdgeIds;
  final String? checkedOutBranchId;

  double _laneX(int lane) => _kLeftPad + lane * laneSpacing;
  double _rowY(int row) => row * _kRowHeight + _kRowHeight / 2;

  @override
  void paint(Canvas canvas, Size size) {
    if (layout.nodes.isEmpty) return;
    final scrollOffset = scrollController.hasClients
        ? scrollController.offset
        : 0.0;
    final firstVisible = math.max(
      0,
      ((scrollOffset - _kListTopPad) / _kRowHeight).floor() - 1,
    );
    final lastVisible = math.min(
      layout.nodes.length - 1,
      ((scrollOffset + size.height - _kListTopPad) / _kRowHeight).ceil() + 1,
    );
    if (firstVisible > lastVisible) return;

    final hasHighlight =
        highlightedNodeIds.isNotEmpty || highlightedEdgeIds.isNotEmpty;

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(0, _kListTopPad - scrollOffset);

    // 1. Draw visible edges with crisp rounded-elbow Git-rail geometry
    for (final edge in layout.edges) {
      final minRow = math.min(edge.fromRow, edge.toRow);
      final maxRow = math.max(edge.fromRow, edge.toRow);
      if (maxRow < firstVisible || minRow > lastVisible) continue;

      final isEdgeHighlighted = highlightedEdgeIds.contains(edge.id);
      final lane = math.max(edge.fromLane, edge.toLane);
      final baseColor = edge.kind == TurnGraphEdgeKind.mainline
          ? TurnGraphPalette.mainlineTrack(colors, isDark: isDark)
          : TurnGraphPalette.laneColor(lane, colors, isDark: isDark);
      final alphaFactor = hasHighlight
          ? (isEdgeHighlighted ? 1.0 : 0.30)
          : (edge.kind == TurnGraphEdgeKind.land ? 0.80 : 0.92);
      final strokeWidth =
          (edge.kind == TurnGraphEdgeKind.mainline ? 1.8 : 1.6) +
          (isEdgeHighlighted ? 0.85 : 0.0);

      final paint = Paint()
        ..color = baseColor.withValues(alpha: baseColor.a * alphaFactor)
        ..strokeWidth = strokeWidth
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      final x1 = _laneX(edge.fromLane);
      final y1 = _rowY(edge.fromRow);
      final x2 = _laneX(edge.toLane);
      final y2 = _rowY(edge.toRow);

      final path = _buildRoundedElbowPath(
        x1,
        y1,
        x2,
        y2,
        isLand: edge.kind == TurnGraphEdgeKind.land,
      );

      if (edge.kind == TurnGraphEdgeKind.land) {
        _drawDashedPath(canvas, path, paint, dash: 4.5, gap: 3.5);
      } else {
        canvas.drawPath(path, paint);
      }
    }

    // 2. Draw visible nodes (border-diet orbital waypoints, zero fake bgCanvas halos)
    for (var i = firstVisible; i <= lastVisible; i++) {
      final node = layout.nodes[i];
      final center = Offset(_laneX(node.lane), _rowY(node.row));
      final isNodeHighlighted = highlightedNodeIds.contains(node.id);
      final isCheckedOut =
          checkedOutBranchId != null && node.branchId == checkedOutBranchId;
      final dimFactor = hasHighlight && !isNodeHighlighted ? 0.36 : 1.0;

      final Color color;
      if (node.detached) {
        color = TurnGraphPalette.laneColor(
          node.lane,
          colors,
          isDark: isDark,
          detached: true,
        );
      } else if (node.kind == TurnGraphNodeKind.mainlineLanded ||
          node.branchStatus == SideBranchStatus.landed) {
        color = colors.statusOk;
      } else {
        color = TurnGraphPalette.laneColor(node.lane, colors, isDark: isDark);
      }

      final effectiveColor = color.withValues(alpha: color.a * dimFactor);
      final radius = node.lane == 0 ? 4.4 : 4.0;

      // Subtle outer orbital ring on hover, checkout, or streaming
      if (isNodeHighlighted || isCheckedOut || node.isStreaming) {
        canvas.drawCircle(
          center,
          radius + 3.0,
          Paint()
            ..color = effectiveColor.withValues(alpha: isDark ? 0.24 : 0.18)
            ..style = PaintingStyle.fill,
        );
      }

      if (node.detached || node.isSyntheticAnchor) {
        canvas.drawCircle(
          center,
          radius,
          Paint()
            ..color = colors.bgSubtle
            ..style = PaintingStyle.fill,
        );
        canvas.drawCircle(
          center,
          radius,
          Paint()
            ..color = effectiveColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4,
        );
      } else if (node.kind == TurnGraphNodeKind.mainlineAssistant) {
        canvas.drawCircle(
          center,
          radius,
          Paint()
            ..color = colors.bgElevated
            ..style = PaintingStyle.fill,
        );
        canvas.drawCircle(
          center,
          radius,
          Paint()
            ..color = effectiveColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.65,
        );
      } else {
        canvas.drawCircle(
          center,
          radius,
          Paint()
            ..color = effectiveColor
            ..style = PaintingStyle.fill,
        );
        if (node.kind == TurnGraphNodeKind.mainlineLanded ||
            node.branchStatus == SideBranchStatus.landed) {
          canvas.drawCircle(
            center,
            radius + 1.8,
            Paint()
              ..color = effectiveColor.withValues(alpha: 0.45)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.15,
          );
        }
      }
    }

    canvas.restore();
  }

  Path _buildRoundedElbowPath(
    double x1,
    double y1,
    double x2,
    double y2, {
    required bool isLand,
  }) {
    final path = Path()..moveTo(x1, y1);
    if ((x1 - x2).abs() < 0.5) {
      path.lineTo(x2, y2);
      return path;
    }
    final dx = x2 - x1;
    final dy = y2 - y1;
    final r = math.min(dx.abs() * 0.65, math.min(11.0, dy.abs() * 0.45));
    final signX = dx >= 0 ? 1.0 : -1.0;
    final signY = dy >= 0 ? 1.0 : -1.0;

    if (!isLand) {
      // Fork elbow: leave anchor horizontally, round into target vertical lane.
      final cornerX = x2;
      final cornerY = y1;
      path
        ..lineTo(cornerX - signX * r, cornerY)
        ..quadraticBezierTo(cornerX, cornerY, cornerX, cornerY + signY * r)
        ..lineTo(x2, y2);
    } else {
      // Land elbow: travel vertically down side lane, round cleanly into mainline.
      final cornerX = x1;
      final cornerY = y2;
      path
        ..lineTo(cornerX, cornerY - signY * r)
        ..quadraticBezierTo(cornerX, cornerY, cornerX + signX * r, cornerY)
        ..lineTo(x2, y2);
    }
    return path;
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
  bool shouldRepaint(covariant _VirtualizedTurnGraphRailPainter oldDelegate) =>
      oldDelegate.layout != layout ||
      oldDelegate.colors != colors ||
      oldDelegate.isDark != isDark ||
      oldDelegate.laneSpacing != laneSpacing ||
      oldDelegate.checkedOutBranchId != checkedOutBranchId ||
      oldDelegate.highlightedNodeIds != highlightedNodeIds ||
      oldDelegate.highlightedEdgeIds != highlightedEdgeIds;
}

final class _TurnGraphRow extends StatefulWidget {
  const _TurnGraphRow({
    super.key,
    required this.node,
    this.branchTitle,
    required this.railWidth,
    required this.agentNameResolver,
    this.selected = false,
    this.dimmed = false,
    this.batchSelected = false,
    this.showCheckboxAlways = false,
    this.canCheckSelect = false,
    this.hasAdoptedSibling = false,
    this.canLoadEarlier = false,
    this.onHoverChanged,
    this.onToggleBatchSelect,
    this.onTap,
    this.onLoadEarlier,
    this.onFork,
    this.onReset,
    this.onLand,
    this.onRestore,
    this.onMenuAction,
  });

  final TurnGraphNode node;
  final String? branchTitle;
  final double railWidth;
  final String Function(String agentId) agentNameResolver;
  final bool selected;
  final bool dimmed;
  final bool batchSelected;
  final bool showCheckboxAlways;
  final bool canCheckSelect;
  final bool hasAdoptedSibling;
  final bool canLoadEarlier;
  final ValueChanged<bool>? onHoverChanged;
  final VoidCallback? onToggleBatchSelect;
  final VoidCallback? onTap;
  final VoidCallback? onLoadEarlier;
  final VoidCallback? onFork;
  final VoidCallback? onReset;
  final VoidCallback? onLand;
  final VoidCallback? onRestore;
  final ValueChanged<_GraphRowMenuAction>? onMenuAction;

  @override
  State<_TurnGraphRow> createState() => _TurnGraphRowState();
}

final class _TurnGraphRowState extends State<_TurnGraphRow> {
  bool _hovered = false;

  static String _cleanPreview(String raw) {
    final stripped = raw
        .replaceAll(RegExp(r'^[#>\-*+]+\s*'), '')
        .replaceAll(RegExp(r'[*`]+'), '')
        .replaceAll(RegExp(r'(^|\s)_+|_+(\s|$)'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return stripped.isEmpty ? '…' : stripped;
  }

  String _localizedPreview(AppLocalizations l10n) {
    final node = widget.node;
    if (node.kind == TurnGraphNodeKind.sideBranch) {
      if (node.preview == 'Streaming…' && node.isStreaming) {
        return l10n.branchStripStreaming;
      }
      if (node.turnCount == 0) {
        if (node.preview == 'Active') return l10n.turnGraphFilterActive;
        if (node.preview == 'landed') return l10n.branchStripAdopted;
        if (node.preview == 'detached') return l10n.branchStripPruned;
      }
    }
    return _cleanPreview(node.preview);
  }

  String _localizedLabel(AppLocalizations l10n) {
    final node = widget.node;
    if (node.isSyntheticAnchor) return l10n.turnGraphEarlierTurnLabel;
    return switch (node.kind) {
      TurnGraphNodeKind.mainlineUser => l10n.transcriptSenderYou,
      TurnGraphNodeKind.mainlineLanded => l10n.turnGraphNodeLandedPrefix(
        node.agentId != null
            ? widget.agentNameResolver(node.agentId!)
            : node.label,
      ),
      TurnGraphNodeKind.mainlineAssistant =>
        node.agentId != null
            ? widget.agentNameResolver(node.agentId!)
            : node.label,
      TurnGraphNodeKind.sideBranch => () {
        final explicitTitle = widget.branchTitle;
        if (explicitTitle != null && explicitTitle.isNotEmpty) {
          return explicitTitle;
        }
        final agentId = node.agentId;
        if (agentId != null &&
            agentId.isNotEmpty &&
            node.label == '$agentId branch') {
          return '${widget.agentNameResolver(agentId)} · '
              '${l10n.branchStripSideBranch}';
        }
        return node.label;
      }(),
    };
  }

  ({String label, Color fg, Color bg})? _statusPillData(
    PolyglotColors colors,
    AppLocalizations l10n,
    bool isDark,
  ) {
    final node = widget.node;
    if (node.kind == TurnGraphNodeKind.mainlineLanded &&
        node.landedBy != null) {
      if (node.landedBy == BranchLandedBy.agent) {
        return (
          label: l10n.branchStripReturnedByAgent,
          fg: colors.statusOk,
          bg: colors.statusOk.withValues(alpha: isDark ? 0.14 : 0.10),
        );
      }
      if (node.landedBy == BranchLandedBy.auto) {
        return (
          label: l10n.branchStripAutoLanded,
          fg: colors.statusOk,
          bg: colors.statusOk.withValues(alpha: isDark ? 0.14 : 0.10),
        );
      }
      return null;
    }
    if (node.kind != TurnGraphNodeKind.sideBranch) return null;
    if (node.isStreaming) {
      return (
        label: l10n.branchStripStreaming,
        fg: colors.accentPrimary,
        bg: colors.bgAccentSubtle,
      );
    }
    if (node.branchStatus == SideBranchStatus.detached) {
      return (
        label: l10n.branchStripPruned,
        fg: colors.textMuted,
        bg: colors.bgSubtle,
      );
    }
    if (node.branchStatus == SideBranchStatus.landed) {
      if (node.hasUnlandedUpdates) {
        final warn = TurnGraphPalette.attentionTint(isDark: isDark);
        return (
          label: l10n.branchStripUpdated,
          fg: warn,
          bg: warn.withValues(alpha: isDark ? 0.15 : 0.10),
        );
      }
      final label = switch (node.landedBy) {
        BranchLandedBy.agent => l10n.branchStripReturnedByAgent,
        BranchLandedBy.auto => l10n.branchStripAutoLanded,
        BranchLandedBy.user || null => l10n.branchStripAdopted,
      };
      return (
        label: label,
        fg: colors.statusOk,
        bg: colors.statusOk.withValues(alpha: isDark ? 0.14 : 0.10),
      );
    }
    if (node.returnPolicy == BranchReturnPolicy.agentDecided) {
      return (
        label: l10n.branchStripAgentManaged,
        fg: colors.accentPrimary,
        bg: colors.bgAccentSubtle,
      );
    }
    return null;
  }

  List<(_GraphRowMenuAction, String, IconData, bool)> _buildMenuItems(
    AppLocalizations l10n,
  ) {
    final node = widget.node;
    final items = <(_GraphRowMenuAction, String, IconData, bool)>[];
    if (node.branchStatus == SideBranchStatus.active &&
        widget.hasAdoptedSibling) {
      items.add((
        _GraphRowMenuAction.replaceAdopted,
        l10n.branchStripReplaceAdopted,
        Icons.swap_horiz_rounded,
        false,
      ));
    }
    if (node.isStreaming) {
      items.add((
        _GraphRowMenuAction.cancelTurn,
        l10n.branchStripCancelTooltip,
        PolyglotIcons.stop,
        true,
      ));
    }
    if (!node.detached) {
      items.add((
        _GraphRowMenuAction.pinToggle,
        node.pinned ? l10n.turnGraphActionUnpin : l10n.turnGraphActionPin,
        Icons.push_pin_outlined,
        false,
      ));
      items.add((
        _GraphRowMenuAction.renameTag,
        l10n.turnGraphActionRenameTag,
        Icons.label_outline_rounded,
        false,
      ));
      items.add((
        _GraphRowMenuAction.peerPeek,
        l10n.turnGraphActionPeerPeek,
        Icons.visibility_outlined,
        false,
      ));
    }
    if (node.summaryEntryId != null && !node.detached) {
      items.add((
        _GraphRowMenuAction.jumpToLanded,
        l10n.turnGraphActionJumpToTurn,
        Icons.north_east_rounded,
        false,
      ));
    }
    if (node.branchStatus == SideBranchStatus.active) {
      items.add((
        _GraphRowMenuAction.prune,
        l10n.branchStripPruneTooltip,
        Icons.delete_outline_rounded,
        true,
      ));
    }
    if (node.branchStatus == SideBranchStatus.detached) {
      items.add((
        _GraphRowMenuAction.restore,
        l10n.branchStripRestoreTooltip,
        Icons.restore_rounded,
        false,
      ));
    }
    return items;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final node = widget.node;
    final showCheckbox =
        widget.canCheckSelect &&
        (widget.showCheckboxAlways || _hovered || widget.batchSelected);
    final showActions = _hovered || widget.selected;
    final statusPill = _statusPillData(colors, l10n, isDark);
    final menuItems = widget.onMenuAction != null
        ? _buildMenuItems(l10n)
        : const <(_GraphRowMenuAction, String, IconData, bool)>[];

    final rowBg = widget.selected
        ? colors.bgAccentSubtle.withValues(alpha: isDark ? 0.55 : 0.70)
        : (_hovered
              ? colors.bgHover.withValues(alpha: 0.65)
              : colors.bgHover.withValues(alpha: 0.0));

    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) {
        setState(() => _hovered = true);
        widget.onHoverChanged?.call(true);
      },
      onExit: (_) {
        setState(() => _hovered = false);
        widget.onHoverChanged?.call(false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedOpacity(
          duration: PolyglotMotion.fast(context),
          opacity: node.detached ? 0.50 : (widget.dimmed ? 0.55 : 1.0),
          child: AnimatedContainer(
            duration: PolyglotMotion.fast(context),
            curve: PolyglotMotion.easeOut,
            height: _kRowHeight,
            padding: EdgeInsets.only(left: widget.railWidth, right: 8),
            decoration: BoxDecoration(
              color: rowBg,
              border: Border(
                bottom: BorderSide(
                  color: colors.borderSubtle.withValues(alpha: 0.24),
                ),
              ),
            ),
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                // Primary resting text content (full width on 280px narrow panes!)
                Padding(
                  padding: EdgeInsets.only(
                    right: (showActions || widget.canLoadEarlier) ? 62 : 0,
                  ),
                  child: Row(
                    children: [
                    if (showCheckbox) ...[
                      GestureDetector(
                        key: ValueKey<String>('tg-check-${node.branchId}'),
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onToggleBatchSelect,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: AnimatedContainer(
                            duration: PolyglotMotion.fast(context),
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: widget.batchSelected
                                  ? colors.accentPrimary
                                  : colors.bgCanvas,
                              borderRadius: BorderRadius.circular(3.5),
                              border: Border.all(
                                color: widget.batchSelected
                                    ? colors.accentPrimary
                                    : colors.borderStrong,
                                width: 1.25,
                              ),
                            ),
                            child: widget.batchSelected
                                ? Icon(
                                    PolyglotIcons.check,
                                    size: 10,
                                    color: colors.accentOnPrimary,
                                  )
                                : null,
                          ),
                        ),
                      ),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          LayoutBuilder(
                            builder: (context, rowConstraints) {
                              final maxPillWidth = math.min(
                                168.0,
                                math.max(0.0, rowConstraints.maxWidth - 84.0),
                              );
                              return Row(
                                children: [
                                  if (node.pinned) ...[
                                    Icon(
                                      Icons.push_pin_rounded,
                                      size: 11,
                                      color: colors.accentPrimary,
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                  if (node.agentId != null &&
                                      node.agentId!.isNotEmpty) ...[
                                    ProviderIcon.forAgentId(
                                      node.agentId!,
                                      size: 11.5,
                                      branded: true,
                                    ),
                                    const SizedBox(width: 5),
                                  ] else if (node.kind ==
                                      TurnGraphNodeKind.mainlineLanded) ...[
                                    ForkBranchGlyph(
                                      color: colors.statusOk,
                                      size: 11.5,
                                    ),
                                    const SizedBox(width: 5),
                                  ],
                                  Expanded(
                                    child: Text.rich(
                                      TextSpan(
                                        children: <InlineSpan>[
                                          TextSpan(
                                            text: _localizedLabel(l10n),
                                            style: PolyglotTypography.uiLabel(
                                              colors.textPrimary,
                                              size: 11.5,
                                              weight: FontWeight.w600,
                                            ),
                                          ),
                                          for (final tag in node.tags.take(2))
                                            TextSpan(
                                              text: '  #$tag',
                                              style:
                                                  PolyglotTypography.monoBadge(
                                                    colors.accentPrimary,
                                                    size: 9.5,
                                                  ),
                                            ),
                                        ],
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (statusPill != null &&
                                      maxPillWidth >= 36.0) ...[
                                    const SizedBox(width: 5),
                                    ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth: maxPillWidth,
                                      ),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: statusPill.bg,
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                        child: Text(
                                          statusPill.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: PolyglotTypography.monoBadge(
                                            statusPill.fg,
                                            size: 9,
                                            weight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 2.5),
                          Text(
                            _localizedPreview(l10n),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 11,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                ),

                // Hover-revealed / selected floating action cluster (zero narrow-pane clutter)
                if (showActions || widget.canLoadEarlier)
                  Positioned(
                    right: 0,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: widget.selected
                            ? colors.bgElevated
                            : colors.bgSubtle,
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                          color: colors.borderSubtle.withValues(alpha: 0.7),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.canLoadEarlier &&
                              widget.onLoadEarlier != null)
                            SettingsButton(
                              label: l10n.turnGraphLoadEarlierAction,
                              variant: SettingsButtonVariant.quiet,
                              compact: true,
                              onTap: widget.onLoadEarlier,
                            ),
                          if (showActions && widget.onFork != null)
                            SettingsIconButton(
                              key: ValueKey<String>(
                                'tg-row-fork-${node.entryId}',
                              ),
                              icon: Icons.call_split_rounded,
                              tooltip: l10n.turnGraphActionFork,
                              compact: true,
                              onTap: widget.onFork,
                            ),
                          if (showActions && widget.onReset != null)
                            SettingsIconButton(
                              key: ValueKey<String>(
                                'tg-row-reset-${node.entryId}',
                              ),
                              icon: Icons.history_rounded,
                              tooltip: l10n.turnGraphActionResetMainline,
                              danger: true,
                              compact: true,
                              onTap: widget.onReset,
                            ),
                          if (showActions && widget.onLand != null)
                            SettingsIconButton(
                              key: ValueKey<String>(
                                'tg-row-adopt-${node.branchId}',
                              ),
                              icon: node.hasUnlandedUpdates
                                  ? Icons.sync_rounded
                                  : Icons.call_merge_rounded,
                              tooltip: node.hasUnlandedUpdates
                                  ? l10n.branchStripRelandUpdated
                                  : (widget.hasAdoptedSibling
                                        ? l10n.branchStripAlsoLand
                                        : l10n.branchStripAdopt),
                              compact: true,
                              onTap: widget.onLand,
                            ),
                          if (showActions && widget.onRestore != null)
                            SettingsIconButton(
                              key: ValueKey<String>(
                                'tg-row-restore-${node.branchId}',
                              ),
                              icon: Icons.restore_rounded,
                              tooltip: l10n.branchStripRestoreTooltip,
                              compact: true,
                              onTap: widget.onRestore,
                            ),
                          if (showActions &&
                              menuItems.isNotEmpty &&
                              widget.onMenuAction != null)
                            PopupMenuButton<_GraphRowMenuAction>(
                              key: ValueKey<String>(
                                'tg-row-more-${node.branchId}',
                              ),
                              tooltip: l10n.turnGraphActionMore,
                              padding: EdgeInsets.zero,
                              color: colors.bgElevated,
                              surfaceTintColor: Colors.transparent,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(9),
                                side: BorderSide(
                                  color: colors.borderSubtle.withValues(
                                    alpha: 0.7,
                                  ),
                                ),
                              ),
                              onSelected: widget.onMenuAction,
                              itemBuilder: (_) => [
                                for (final (action, label, icon, danger)
                                    in menuItems)
                                  PopupMenuItem<_GraphRowMenuAction>(
                                    value: action,
                                    height: 32,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          icon,
                                          size: 13.5,
                                          color: danger
                                              ? colors.statusDanger
                                              : colors.textSecondary,
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          label,
                                          style: PolyglotTypography.uiLabel(
                                            danger
                                                ? colors.statusDanger
                                                : colors.textPrimary,
                                            size: 12,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                              child: SizedBox(
                                width: 24,
                                height: 24,
                                child: Center(
                                  child: Icon(
                                    Icons.more_horiz_rounded,
                                    size: 14.5,
                                    color: colors.textMuted,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _EmptyGraphPlaceholder extends StatelessWidget {
  const _EmptyGraphPlaceholder({
    required this.title,
    required this.subtitle,
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ForkBranchGlyph(color: colors.textMuted, size: 22),
            const SizedBox(height: 10),
            Text(
              title,
              style: PolyglotTypography.uiLabel(
                colors.textSecondary,
                size: 12.5,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
