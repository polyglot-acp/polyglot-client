import 'dart:async';

import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart' show WorkspacePathCatalog;
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart'
    show PolyglotSessionPortalTarget;

import '../../../agents/agent_registry.dart';
import '../../../infra/desktop_window.dart';
import '../../../infra/file_preview_loader.dart';
import '../../../l10n/l10n.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../../design/provider_icon.dart';
import '../settings/settings_primitives.dart';
import 'branch_entries_view.dart';

enum _BranchOverflowAction {
  replaceAdopted,
  reopen,
  peerPeek,
  openInGraph,
  prune,
  restore,
}

/// Aerospace inline Side-Branch switcher, side-by-side comparator, and
/// multi-branch landing strip anchored directly under a mainline
/// [UserPromptEntry] (ADR 0007 v2 `#2`, `#3`, `#4`, `#11`, `#12`, `#13`):
/// - Automatically returns `SizedBox.shrink()` when every visible branch at
///   this anchor is `landed` (0 active branches -> zero double-vision `#4`).
/// - Single horizontally scrollable compact Model Tab strip scaling cleanly
///   from 1..10 branches, showing either 1 active card or up to 2 side-by-side.
/// - Read-only archived landed branches by default (`Reopen branch` in `···`).
/// - Summarizing spinner feedback while landing multi-turn/oversized branches.
/// - Full mainline-parity rendering via [SideBranchEntriesView].
final class AnchorSideBranchesStrip extends StatefulWidget {
  const AnchorSideBranchesStrip({
    super.key,
    required this.anchorEntryId,
    required this.branches,
    required this.allEntries,
    this.workspacePath = '',
    this.workspacePathCatalog = WorkspacePathCatalog.empty,
    this.agentRegistry,
    this.showChainOfThought = true,
    this.onAdopt,
    this.onLandSelected,
    this.onPrune,
    this.onRestore,
    this.onCancel,
    this.onPeerPeek,
    this.onSendFollowup,
    this.onOpenInTurnGraph,
    this.onOpenSessionPortal,
    this.onOpenFileLink,
    this.onOpenImage,
    this.onOpenDiffInReview,
    this.onQuoteBranchEntry,
    this.remoteFileLoader,
    this.resolveNodeName,
  });

  final String anchorEntryId;
  final List<SideBranch> branches;
  final List<TranscriptEntry> allEntries;
  final String workspacePath;
  final WorkspacePathCatalog workspacePathCatalog;
  final AgentRegistry? agentRegistry;
  final bool showChainOfThought;
  final FutureOr<void> Function(String branchId, {required bool switchAdopted})?
  onAdopt;
  final FutureOr<void> Function(List<String> branchIds)? onLandSelected;
  final ValueChanged<String>? onPrune;
  final ValueChanged<String>? onRestore;
  final ValueChanged<String>? onCancel;
  final Future<BranchPeekResult?> Function(String branchId)? onPeerPeek;
  final void Function(String branchId, String prompt)? onSendFollowup;
  final void Function(String? targetSessionId, String? targetBranchId)?
  onOpenInTurnGraph;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final ValueChanged<String>? onOpenImage;
  final ValueChanged<String>? onOpenDiffInReview;
  final void Function(AssistantMessageEntry message, String quotedText)?
  onQuoteBranchEntry;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final String? Function(String nodeId)? resolveNodeName;

  @override
  State<AnchorSideBranchesStrip> createState() =>
      _AnchorSideBranchesStripState();
}

final class _AnchorSideBranchesStripState extends State<AnchorSideBranchesStrip> {
  String? _expandedBranchId;
  bool _compareMode = false;
  String? _compareSecondaryId;
  bool _userCollapsed = false;
  bool _batchLanding = false;
  final Set<String> _selectedForLand = <String>{};
  final Set<String> _landingBranchIds = <String>{};
  final Set<String> _reopenedBranchIds = <String>{};
  final Set<String> _expandedThoughtIds = <String>{};
  final Set<String> _expandedToolIds = <String>{};
  final Map<String, TextEditingController> _followupControllers =
      <String, TextEditingController>{};
  final Map<String, SideBranchStatus> _previousStatuses =
      <String, SideBranchStatus>{};
  final Map<String, BranchPeekResult> _peekResults =
      <String, BranchPeekResult>{};
  final Set<String> _peekingBranchIds = <String>{};
  String? _landError;

  @override
  void initState() {
    super.initState();
    _recordStatuses();
    _syncDefaultSelection();
  }

  @override
  void didUpdateWidget(covariant AnchorSideBranchesStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final currentIds = <String>{for (final b in widget.branches) b.branchId};

    final staleCtrlIds = _followupControllers.keys
        .where((id) => !currentIds.contains(id))
        .toList(growable: false);
    for (final id in staleCtrlIds) {
      _followupControllers.remove(id)?.dispose();
    }
    _peekResults.removeWhere((id, _) => !currentIds.contains(id));
    _peekingBranchIds.removeWhere((id) => !currentIds.contains(id));
    _landingBranchIds.removeWhere((id) => !currentIds.contains(id));
    _reopenedBranchIds.removeWhere((id) => !currentIds.contains(id));

    for (final b in widget.branches) {
      final prev = _previousStatuses[b.branchId];
      if (prev == SideBranchStatus.active &&
          b.status == SideBranchStatus.landed &&
          !b.hasUnlandedUpdates) {
        _reopenedBranchIds.remove(b.branchId);
      }
    }

    _selectedForLand.removeWhere((id) {
      final b = widget.branches.where((x) => x.branchId == id).firstOrNull;
      return b == null || !_isLandable(b);
    });

    if (_expandedBranchId != null) {
      final expanded = widget.branches
          .where((b) => b.branchId == _expandedBranchId)
          .firstOrNull;
      if (expanded == null) {
        _expandedBranchId = null;
      } else {
        final prev = _previousStatuses[expanded.branchId];
        if (prev == SideBranchStatus.active &&
            expanded.status == SideBranchStatus.landed) {
          final nextActive = widget.branches
              .where(
                (b) =>
                    b.status == SideBranchStatus.active &&
                    b.branchId != expanded.branchId,
              )
              .firstOrNull;
          _expandedBranchId = nextActive?.branchId;
          if (nextActive == null) {
            _userCollapsed = true;
          }
        }
      }
    }

    if (_compareSecondaryId != null && !currentIds.contains(_compareSecondaryId)) {
      _compareSecondaryId = null;
    }
    if (widget.branches.length < 2 && _compareMode) {
      _compareMode = false;
    }

    if (!_userCollapsed && _expandedBranchId == null) {
      _syncDefaultSelection();
    }

    _recordStatuses();
  }

  void _recordStatuses() {
    _previousStatuses
      ..clear()
      ..addEntries(
        widget.branches.map((b) => MapEntry(b.branchId, b.status)),
      );
  }

  void _syncDefaultSelection() {
    final firstActive = widget.branches
        .where((b) => b.status == SideBranchStatus.active)
        .firstOrNull;
    if (firstActive != null) {
      _expandedBranchId = firstActive.branchId;
    }
  }

  TextEditingController _controllerForBranch(String branchId) =>
      _followupControllers.putIfAbsent(branchId, TextEditingController.new);

  @override
  void dispose() {
    for (final ctrl in _followupControllers.values) {
      ctrl.dispose();
    }
    _followupControllers.clear();
    super.dispose();
  }

  bool _hasReplyText(SideBranch branch) => widget.allEntries.any(
    (e) =>
        e.branchId == branch.branchId &&
        !e.detached &&
        ((e is AssistantMessageEntry && e.text.trim().isNotEmpty) ||
            e is ThoughtEntry ||
            e is ToolCallEntry),
  );

  bool _isLandable(SideBranch branch) =>
      (branch.status == SideBranchStatus.active ||
          (branch.status == SideBranchStatus.landed &&
              branch.hasUnlandedUpdates)) &&
      _hasReplyText(branch);

  bool _isReadOnlyArchived(SideBranch branch) =>
      branch.status == SideBranchStatus.landed &&
      !branch.hasUnlandedUpdates &&
      !_reopenedBranchIds.contains(branch.branchId);

  String _agentDisplayName(String agentId) {
    final profile = widget.agentRegistry?.profiles
        .where((p) => p.id == agentId)
        .firstOrNull;
    if (profile != null && profile.name.trim().isNotEmpty) {
      return profile.name;
    }
    return switch (agentId) {
      'codex' => 'Codex',
      'grok' => 'Grok',
      'agy' => 'Antigravity',
      _ => agentId,
    };
  }

  String _branchLabel(SideBranch b, List<TranscriptEntry> entries) {
    final explicit = b.title?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    for (var i = entries.length - 1; i >= 0; i--) {
      final e = entries[i];
      if (e is AssistantMessageEntry &&
          e.modelLabel != null &&
          e.modelLabel!.trim().isNotEmpty) {
        return e.modelLabel!.trim();
      }
    }
    return _agentDisplayName(b.agentProfileId);
  }

  List<TranscriptEntry> _entriesFor(String branchId) => widget.allEntries
      .where((e) => e.branchId == branchId && !e.detached)
      .toList(growable: false);

  bool _isBranchStreaming(SideBranch branch, List<TranscriptEntry> entries) =>
      branch.turnStatus == BranchTurnStatus.running ||
      entries.any(
        (e) =>
            (e is AssistantMessageEntry && e.isStreaming) ||
            (e is ThoughtEntry && !e.isCompleted) ||
            (e is ToolCallEntry &&
                (e.status == ToolCallStatus.pending ||
                    e.status == ToolCallStatus.inProgress)),
      );

  void _submitFollowup(String branchId) {
    final ctrl = _controllerForBranch(branchId);
    final text = ctrl.text.trim();
    if (text.isEmpty || widget.onSendFollowup == null) return;
    ctrl.clear();
    widget.onSendFollowup!(branchId, text);
  }

  Future<void> _adoptSingle(
    String branchId, {
    required bool switchAdopted,
  }) async {
    final cb = widget.onAdopt;
    if (cb == null || _landingBranchIds.contains(branchId)) return;
    setState(() {
      _landError = null;
      _landingBranchIds.add(branchId);
    });
    try {
      await cb(branchId, switchAdopted: switchAdopted);
    } catch (err) {
      if (mounted) {
        setState(() => _landError = '$err');
      }
    } finally {
      if (mounted) {
        setState(() => _landingBranchIds.remove(branchId));
      }
    }
  }

  Future<void> _landMultiple(List<String> branchIds) async {
    if (branchIds.isEmpty || _batchLanding) return;
    setState(() {
      _landError = null;
      _batchLanding = true;
      _landingBranchIds.addAll(branchIds);
      _selectedForLand.removeAll(branchIds);
    });
    try {
      if (widget.onLandSelected != null) {
        await widget.onLandSelected!(branchIds);
      } else if (widget.onAdopt != null) {
        for (final id in branchIds) {
          await widget.onAdopt!(id, switchAdopted: false);
        }
      }
    } catch (err) {
      if (mounted) {
        setState(() => _landError = '$err');
      }
    } finally {
      if (mounted) {
        setState(() {
          _batchLanding = false;
          _landingBranchIds.removeAll(branchIds);
        });
      }
    }
  }

  Future<void> _triggerPeerPeek(String branchId) async {
    final cb = widget.onPeerPeek;
    if (cb == null || _peekingBranchIds.contains(branchId)) return;
    setState(() => _peekingBranchIds.add(branchId));
    try {
      final result = await cb(branchId);
      if (!mounted) return;
      setState(() {
        _peekingBranchIds.remove(branchId);
        if (result != null) {
          _peekResults[branchId] = result;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() => _peekingBranchIds.remove(branchId));
      }
    }
  }

  List<SideBranch> _resolveComparePair() {
    if (widget.branches.length < 2) return widget.branches;
    final primary =
        widget.branches
            .where((b) => b.branchId == _expandedBranchId)
            .firstOrNull ??
        widget.branches
            .where((b) => b.status == SideBranchStatus.active)
            .firstOrNull ??
        widget.branches.first;
    final secondary =
        widget.branches
            .where(
              (b) =>
                  b.branchId == _compareSecondaryId &&
                  b.branchId != primary.branchId,
            )
            .firstOrNull ??
        widget.branches
            .where(
              (b) =>
                  b.branchId != primary.branchId &&
                  b.status == SideBranchStatus.active,
            )
            .firstOrNull ??
        widget.branches.firstWhere((b) => b.branchId != primary.branchId);
    return <SideBranch>[primary, secondary];
  }

  void _handlePillTap(SideBranch branch, {required bool inCompare}) {
    setState(() {
      if (inCompare) {
        final pair = _resolveComparePair();
        if (pair.any((b) => b.branchId == branch.branchId)) {
          _expandedBranchId = branch.branchId;
        } else {
          _compareSecondaryId = _expandedBranchId ?? pair.first.branchId;
          _expandedBranchId = branch.branchId;
        }
        _userCollapsed = false;
        return;
      }
      if (_expandedBranchId == branch.branchId) {
        _expandedBranchId = null;
        _userCollapsed = true;
      } else {
        _expandedBranchId = branch.branchId;
        _userCollapsed = false;
      }
    });
  }

  void _toggleSelectForLand(String branchId) {
    setState(() {
      if (_selectedForLand.contains(branchId)) {
        _selectedForLand.remove(branchId);
      } else {
        _selectedForLand.add(branchId);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.branches.isEmpty) return const SizedBox.shrink();

    // Auto-hide completely once EVERY visible branch at this anchor has landed
    // (0 active branches and 0 unlanded updates -> zero double-vision #4).
    final allLanded = widget.branches.every(
      (b) => b.status == SideBranchStatus.landed && !b.hasUnlandedUpdates,
    );
    if (allLanded) return const SizedBox.shrink();

    final colors = context.colors;
    final l10n = context.l10n;
    final hasLandedSibling = widget.branches.any(
      (b) => b.status == SideBranchStatus.landed,
    );
    final landableBranches = widget.branches
        .where(_isLandable)
        .toList(growable: false);
    final canBatchLand =
        (widget.onLandSelected != null || widget.onAdopt != null) &&
        landableBranches.length >= 2;
    final showCheckboxes = canBatchLand || _selectedForLand.isNotEmpty;

    final selectedBranch = _expandedBranchId == null
        ? null
        : widget.branches
              .where((b) => b.branchId == _expandedBranchId)
              .firstOrNull;

    return LayoutBuilder(
      builder: (context, constraints) {
        final canCompare =
            constraints.maxWidth >= 560 && widget.branches.length >= 2;
        final isComparing = canCompare && _compareMode;
        final comparePair = isComparing
            ? _resolveComparePair()
            : const <SideBranch>[];

        final selectedOrderedIds = widget.branches
            .where((b) => _selectedForLand.contains(b.branchId) && _isLandable(b))
            .map((b) => b.branchId)
            .toList(growable: false);

        return Padding(
          key: ValueKey<String>('anchor-branches-${widget.anchorEntryId}'),
          padding: const EdgeInsets.only(top: 9, bottom: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Scalable single-row horizontally scrollable tab strip (1..10 models #3)
              SelectionContainer.disabled(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        key: ValueKey<String>(
                          'anchor-branch-tab-strip-${widget.anchorEntryId}',
                        ),
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ForkBranchGlyph(
                                  color: colors.textMuted,
                                  size: 12.5,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  l10n.branchStripHeaderCount(
                                    widget.branches.length,
                                  ),
                                  style: PolyglotTypography.monoBadge(
                                    colors.textMuted,
                                    size: 10,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(width: 8),
                            for (var i = 0; i < widget.branches.length; i++) ...[
                              if (i > 0) const SizedBox(width: 6),
                              Builder(
                                builder: (_) {
                                  final b = widget.branches[i];
                                  final bEntries = _entriesFor(b.branchId);
                                  return _BranchPill(
                                    key: ValueKey<String>(
                                      'anchor-branch-pill-${b.branchId}',
                                    ),
                                    branch: b,
                                    label: _branchLabel(b, bEntries),
                                    isSelected: isComparing
                                        ? comparePair.any(
                                            (p) => p.branchId == b.branchId,
                                          )
                                        : selectedBranch?.branchId ==
                                              b.branchId,
                                    isStreaming: _isBranchStreaming(
                                      b,
                                      bEntries,
                                    ),
                                    showCheckbox:
                                        showCheckboxes && _isLandable(b),
                                    isChecked: _selectedForLand.contains(
                                      b.branchId,
                                    ),
                                    onToggleCheck: () =>
                                        _toggleSelectForLand(b.branchId),
                                    onTap: () => _handlePillTap(
                                      b,
                                      inCompare: isComparing,
                                    ),
                                  );
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (selectedOrderedIds.isNotEmpty &&
                            (widget.onLandSelected != null ||
                                widget.onAdopt != null)) ...[
                          SettingsButton(
                            key: const ValueKey<String>(
                              'anchor-branches-land-selected',
                            ),
                            label: _batchLanding
                                ? l10n.branchLandSummarizing
                                : l10n.branchStripLandSelected(
                                    selectedOrderedIds.length,
                                  ),
                            icon: Icons.call_merge_rounded,
                            variant: SettingsButtonVariant.primary,
                            compact: true,
                            loading: _batchLanding,
                            onTap: _batchLanding
                                ? null
                                : () => unawaited(
                                    _landMultiple(selectedOrderedIds),
                                  ),
                          ),
                          if (canCompare) const SizedBox(width: 6),
                        ] else if (landableBranches.length >= 2 &&
                            (widget.onLandSelected != null ||
                                widget.onAdopt != null)) ...[
                          SettingsButton(
                            key: const ValueKey<String>(
                              'anchor-branches-land-all',
                            ),
                            label: _batchLanding
                                ? l10n.branchLandSummarizing
                                : l10n.branchStripLandAll(
                                    landableBranches.length,
                                  ),
                            icon: Icons.call_merge_rounded,
                            variant: SettingsButtonVariant.secondary,
                            compact: true,
                            loading: _batchLanding,
                            onTap: _batchLanding
                                ? null
                                : () => unawaited(
                                    _landMultiple(
                                      landableBranches
                                          .map((b) => b.branchId)
                                          .toList(growable: false),
                                    ),
                                  ),
                          ),
                          if (canCompare) const SizedBox(width: 6),
                        ],
                        if (canCompare)
                          SettingsFilterChip(
                            key: const ValueKey<String>(
                              'anchor-branch-compare-toggle',
                            ),
                            label: isComparing
                                ? l10n.branchStripSingleView
                                : l10n.branchStripCompare,
                            leading: Icon(
                              isComparing
                                  ? Icons.view_agenda_outlined
                                  : Icons.view_column_outlined,
                              size: 12.5,
                              color: isComparing
                                  ? colors.accentPrimary
                                  : colors.textMuted,
                            ),
                            selected: isComparing,
                            onTap: () => setState(() {
                              _compareMode = !_compareMode;
                              if (_compareMode) {
                                _userCollapsed = false;
                                _expandedBranchId ??=
                                    widget.branches.first.branchId;
                              }
                            }),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (_landError != null) ...[
                const SizedBox(height: 6),
                Container(
                  key: ValueKey<String>(
                    'anchor-branches-error-${widget.anchorEntryId}',
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: colors.statusDanger.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: colors.statusDanger.withValues(alpha: 0.32),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 13.5,
                        color: colors.statusDanger,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _landError!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.statusDanger,
                            size: 11.5,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      PolyglotIconButton(
                        icon: PolyglotIcons.close,
                        size: 12.5,
                        padding: const EdgeInsets.all(2),
                        onPressed: () => setState(() => _landError = null),
                      ),
                    ],
                  ),
                ),
              ],
              AnimatedSize(
                duration: PolyglotMotion.normal(context),
                curve: PolyglotMotion.easeOut,
                alignment: Alignment.topCenter,
                child: isComparing
                    ? Padding(
                        key: const ValueKey<String>(
                          'anchor-branch-compare-grid',
                        ),
                        padding: const EdgeInsets.only(top: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: _buildBranchCard(
                                context,
                                comparePair[0],
                                hasLandedSibling: hasLandedSibling,
                                inCompareGrid: true,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: _buildBranchCard(
                                context,
                                comparePair[1],
                                hasLandedSibling: hasLandedSibling,
                                inCompareGrid: true,
                              ),
                            ),
                          ],
                        ),
                      )
                    : (selectedBranch != null
                          ? Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: _buildBranchCard(
                                context,
                                selectedBranch,
                                hasLandedSibling: hasLandedSibling,
                                inCompareGrid: false,
                              ),
                            )
                          : const SizedBox.shrink()),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildBranchCard(
    BuildContext context,
    SideBranch branch, {
    required bool hasLandedSibling,
    required bool inCompareGrid,
  }) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final entries = _entriesFor(branch.branchId);
    final isStreaming = _isBranchStreaming(branch, entries);
    final isLanded = branch.status == SideBranchStatus.landed;
    final isActive = branch.status == SideBranchStatus.active;
    final isDetached = branch.status == SideBranchStatus.detached;
    final isReadOnly = _isReadOnlyArchived(branch);
    final isLanding = _landingBranchIds.contains(branch.branchId);
    final hasUpdates = branch.hasUnlandedUpdates;
    final peekResult = _peekResults[branch.branchId];
    final isPeeking = _peekingBranchIds.contains(branch.branchId);

    final statusBadge = _buildStatusBadge(
      l10n,
      branch: branch,
      isStreaming: isStreaming,
      isReadOnly: isReadOnly,
    );
    final overflowItems = _buildOverflowItems(
      l10n,
      branch: branch,
      hasLandedSibling: hasLandedSibling,
      isReadOnly: isReadOnly,
    );
    final borderColor = isLanded
        ? colors.statusOk.withValues(alpha: isDark ? 0.36 : 0.30)
        : colors.borderSubtle.withValues(alpha: 0.65);

    return Container(
      key: ValueKey<String>('anchor-branch-card-${branch.branchId}'),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          if (isLanded)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 2.5,
              child: ColoredBox(color: colors.statusOk),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(isLanded ? 13 : 12, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header chrome
                SelectionContainer.disabled(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          ProviderIcon.forAgentId(
                            branch.agentProfileId,
                            size: 13,
                            branded: true,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _branchLabel(branch, entries),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 12,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isStreaming && widget.onCancel != null) ...[
                                SettingsIconButton(
                                  key: ValueKey<String>(
                                    'anchor-branch-cancel-${branch.branchId}',
                                  ),
                                  icon: PolyglotIcons.stop,
                                  tooltip: l10n.branchStripCancelTooltip,
                                  danger: true,
                                  compact: true,
                                  onTap: () =>
                                      widget.onCancel!(branch.branchId),
                                ),
                                const SizedBox(width: 4),
                              ],
                              if (isActive && widget.onAdopt != null)
                                SettingsButton(
                                  key: ValueKey<String>(
                                    'anchor-branch-adopt-${branch.branchId}',
                                  ),
                                  label: isLanding
                                      ? l10n.branchLandSummarizing
                                      : (hasLandedSibling
                                            ? l10n.branchStripAlsoLand
                                            : l10n.branchStripAdopt),
                                  icon: Icons.call_merge_rounded,
                                  variant: SettingsButtonVariant.primary,
                                  compact: true,
                                  loading: isLanding,
                                  onTap:
                                      (isLanding || !_hasReplyText(branch))
                                      ? null
                                      : () => unawaited(
                                          _adoptSingle(
                                            branch.branchId,
                                            switchAdopted: false,
                                          ),
                                        ),
                                )
                              else if (isLanded &&
                                  hasUpdates &&
                                  widget.onAdopt != null)
                                SettingsButton(
                                  key: ValueKey<String>(
                                    'anchor-branch-reland-${branch.branchId}',
                                  ),
                                  label: isLanding
                                      ? l10n.branchLandSummarizing
                                      : l10n.branchStripRelandUpdated,
                                  icon: Icons.sync_rounded,
                                  variant: SettingsButtonVariant.secondary,
                                  compact: true,
                                  loading: isLanding,
                                  onTap: isLanding
                                      ? null
                                      : () => unawaited(
                                          _adoptSingle(
                                            branch.branchId,
                                            switchAdopted: false,
                                          ),
                                        ),
                                )
                              else if (isDetached && widget.onRestore != null)
                                SettingsButton(
                                  key: ValueKey<String>(
                                    'anchor-branch-restore-${branch.branchId}',
                                  ),
                                  label: l10n.branchStripRestoreTooltip,
                                  icon: Icons.restore_rounded,
                                  variant: SettingsButtonVariant.secondary,
                                  compact: true,
                                  onTap: () =>
                                      widget.onRestore!(branch.branchId),
                                ),
                              if (overflowItems.isNotEmpty) ...[
                                const SizedBox(width: 2),
                                _BranchOverflowMenu(
                                  key: ValueKey<String>(
                                    'anchor-branch-more-${branch.branchId}',
                                  ),
                                  tooltip: l10n.turnGraphActionMore,
                                  items: overflowItems,
                                  loading: isPeeking,
                                  onSelected: (action) =>
                                      _handleOverflowAction(action, branch),
                                ),
                              ],
                              if (!inCompareGrid) ...[
                                const SizedBox(width: 2),
                                SettingsIconButton(
                                  icon: PolyglotIcons.close,
                                  tooltip: l10n.branchStripCollapseTooltip,
                                  compact: true,
                                  onTap: () => setState(() {
                                    _expandedBranchId = null;
                                    _userCollapsed = true;
                                  }),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          statusBadge,
                          if (isReadOnly)
                            SettingsStatusBadge(
                              key: ValueKey<String>(
                                'anchor-branch-readonly-${branch.branchId}',
                              ),
                              label: l10n.branchArchivedReadOnlyBadge,
                              tone: SettingsTone.neutral,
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

                // Optional inline Peer Peek summary card
                if (peekResult != null) ...[
                  const SizedBox(height: 8),
                  _PeerPeekBanner(
                    result: peekResult,
                    agentNameResolver: _agentDisplayName,
                    onDismiss: () =>
                        setState(() => _peekResults.remove(branch.branchId)),
                  ),
                ],

                const SizedBox(height: 8),
                Divider(
                  height: 1,
                  thickness: 1,
                  color: colors.borderSubtle.withValues(alpha: 0.4),
                ),
                const SizedBox(height: 8),

                // Mainline-parity branch transcript body (#13)
                if (entries.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        StatusDot(
                          color: isStreaming
                              ? colors.accentPrimary
                              : colors.textMuted,
                          size: 6,
                          pulsing: isStreaming,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          l10n.branchStripEmptyWaiting,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 12,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  SideBranchEntriesView(
                    branch: branch,
                    entries: entries,
                    workspacePath: widget.workspacePath,
                    workspacePathCatalog: widget.workspacePathCatalog,
                    agentNameResolver: _agentDisplayName,
                    expandedThoughtIds: _expandedThoughtIds,
                    expandedToolIds: _expandedToolIds,
                    keyPrefix: 'branch',
                    showChainOfThought: widget.showChainOfThought,
                    onOpenInTurnGraph: widget.onOpenInTurnGraph,
                    onOpenSessionPortal: widget.onOpenSessionPortal,
                    onOpenFileLink: widget.onOpenFileLink,
                    onOpenImage: widget.onOpenImage,
                    onOpenDiffInReview: widget.onOpenDiffInReview,
                    onQuoteText: widget.onQuoteBranchEntry,
                    remoteFileLoader: widget.remoteFileLoader,
                    resolveNodeName: widget.resolveNodeName,
                  ),

                // Per-branch follow-up input (hidden on read-only landed branches #2)
                if (widget.onSendFollowup != null &&
                    !isDetached &&
                    !isReadOnly) ...[
                  const SizedBox(height: 8),
                  SelectionContainer.disabled(
                    child: Row(
                      children: [
                        Expanded(
                          child: SettingsTextField(
                            key: ValueKey<String>(
                              'anchor-branch-followup-${branch.branchId}',
                            ),
                            controller: _controllerForBranch(branch.branchId),
                            hintText: l10n.branchStripFollowUpHint,
                            onSubmitted: (_) => _submitFollowup(branch.branchId),
                          ),
                        ),
                        const SizedBox(width: 6),
                        SettingsIconButton(
                          key: ValueKey<String>(
                            'anchor-branch-send-${branch.branchId}',
                          ),
                          icon: PolyglotIcons.send,
                          tooltip: l10n.branchStripSendFollowUpTooltip,
                          onTap: () => _submitFollowup(branch.branchId),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBadge(
    AppLocalizations l10n, {
    required SideBranch branch,
    required bool isStreaming,
    required bool isReadOnly,
  }) {
    if (isStreaming) {
      return SettingsStatusBadge(
        label: l10n.branchStripStreaming,
        tone: SettingsTone.accent,
        showDot: true,
      );
    }
    if (branch.status == SideBranchStatus.detached) {
      return SettingsStatusBadge(
        label: l10n.branchStripPruned,
        tone: SettingsTone.neutral,
      );
    }
    if (branch.status == SideBranchStatus.landed) {
      if (branch.hasUnlandedUpdates) {
        return SettingsStatusBadge(
          label: l10n.branchStripUpdated,
          tone: SettingsTone.warning,
          showDot: true,
        );
      }
      final label = switch (branch.landedBy) {
        BranchLandedBy.agent => l10n.branchStripReturnedByAgent,
        BranchLandedBy.auto => l10n.branchStripAutoLanded,
        BranchLandedBy.user || null => l10n.branchStripAdopted,
      };
      return SettingsStatusBadge(
        label: label,
        tone: SettingsTone.success,
        icon: PolyglotIcons.check,
      );
    }
    return SettingsStatusBadge(
      label: l10n.branchStripSideBranch,
      tone: SettingsTone.neutral,
    );
  }

  List<(_BranchOverflowAction, String, IconData, bool)> _buildOverflowItems(
    AppLocalizations l10n, {
    required SideBranch branch,
    required bool hasLandedSibling,
    required bool isReadOnly,
  }) {
    final items = <(_BranchOverflowAction, String, IconData, bool)>[];
    if (isReadOnly && widget.onSendFollowup != null) {
      items.add((
        _BranchOverflowAction.reopen,
        l10n.branchActionReopen,
        Icons.lock_open_rounded,
        false,
      ));
    }
    if (branch.status == SideBranchStatus.active &&
        hasLandedSibling &&
        widget.onAdopt != null) {
      items.add((
        _BranchOverflowAction.replaceAdopted,
        l10n.branchStripReplaceAdopted,
        Icons.swap_horiz_rounded,
        false,
      ));
    }
    if (widget.onPeerPeek != null &&
        branch.status != SideBranchStatus.detached) {
      items.add((
        _BranchOverflowAction.peerPeek,
        l10n.turnGraphActionPeerPeek,
        Icons.visibility_outlined,
        false,
      ));
    }
    if (widget.onOpenInTurnGraph != null) {
      items.add((
        _BranchOverflowAction.openInGraph,
        l10n.branchStripOpenGraphTooltip,
        Icons.open_in_new_rounded,
        false,
      ));
    }
    if (branch.status == SideBranchStatus.active && widget.onPrune != null) {
      items.add((
        _BranchOverflowAction.prune,
        l10n.branchStripPruneTooltip,
        Icons.delete_outline_rounded,
        true,
      ));
    }
    if (branch.status == SideBranchStatus.detached &&
        widget.onRestore != null) {
      items.add((
        _BranchOverflowAction.restore,
        l10n.branchStripRestoreTooltip,
        Icons.restore_rounded,
        false,
      ));
    }
    return items;
  }

  void _handleOverflowAction(_BranchOverflowAction action, SideBranch branch) {
    switch (action) {
      case _BranchOverflowAction.replaceAdopted:
        unawaited(_adoptSingle(branch.branchId, switchAdopted: true));
      case _BranchOverflowAction.reopen:
        setState(() => _reopenedBranchIds.add(branch.branchId));
      case _BranchOverflowAction.peerPeek:
        unawaited(_triggerPeerPeek(branch.branchId));
      case _BranchOverflowAction.openInGraph:
        widget.onOpenInTurnGraph?.call(null, branch.branchId);
      case _BranchOverflowAction.prune:
        widget.onPrune?.call(branch.branchId);
      case _BranchOverflowAction.restore:
        widget.onRestore?.call(branch.branchId);
    }
  }
}

final class _BranchPill extends StatefulWidget {
  const _BranchPill({
    super.key,
    required this.branch,
    required this.label,
    required this.isSelected,
    required this.isStreaming,
    required this.showCheckbox,
    required this.isChecked,
    required this.onToggleCheck,
    required this.onTap,
  });

  final SideBranch branch;
  final String label;
  final bool isSelected;
  final bool isStreaming;
  final bool showCheckbox;
  final bool isChecked;
  final VoidCallback onToggleCheck;
  final VoidCallback onTap;

  @override
  State<_BranchPill> createState() => _BranchPillState();
}

final class _BranchPillState extends State<_BranchPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final b = widget.branch;
    final isLanded = b.status == SideBranchStatus.landed;
    final isDetached = b.status == SideBranchStatus.detached;

    final bg = widget.isSelected
        ? colors.bgAccentSubtle
        : (_hovered ? colors.bgHover : colors.bgElevated);
    final border = widget.isSelected
        ? colors.accentPrimary.withValues(alpha: 0.52)
        : (isLanded
              ? colors.statusOk.withValues(alpha: 0.42)
              : (_hovered
                    ? colors.borderStrong
                    : colors.borderSubtle.withValues(alpha: 0.65)));

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          curve: PolyglotMotion.easeOut,
          height: 26,
          padding: EdgeInsets.only(
            left: widget.showCheckbox ? 5 : 8,
            right: 8,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.showCheckbox) ...[
                Tooltip(
                  message: l10n.branchStripSelectForLandTooltip,
                  child: GestureDetector(
                    key: ValueKey<String>(
                      'anchor-branch-check-${b.branchId}',
                    ),
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onToggleCheck,
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: AnimatedContainer(
                        duration: PolyglotMotion.fast(context),
                        width: 13.5,
                        height: 13.5,
                        decoration: BoxDecoration(
                          color: widget.isChecked
                              ? colors.accentPrimary
                              : colors.accentPrimary.withValues(alpha: 0.0),
                          borderRadius: BorderRadius.circular(3.5),
                          border: Border.all(
                            color: widget.isChecked
                                ? colors.accentPrimary
                                : colors.borderStrong,
                            width: 1.25,
                          ),
                        ),
                        child: widget.isChecked
                            ? Icon(
                                PolyglotIcons.check,
                                size: 10,
                                color: colors.accentOnPrimary,
                              )
                            : null,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              ProviderIcon.forAgentId(
                b.agentProfileId,
                size: 12,
                branded: true,
              ),
              const SizedBox(width: 5.5),
              if (isLanded && !b.hasUnlandedUpdates)
                Icon(
                  PolyglotIcons.check,
                  size: 11.5,
                  color: colors.statusOk,
                )
              else
                StatusDot(
                  color: widget.isStreaming
                      ? colors.accentPrimary
                      : (b.hasUnlandedUpdates
                            ? colors.accentSecondary
                            : (isDetached
                                  ? colors.textMuted
                                  : colors.textSecondary)),
                  size: 5.5,
                  pulsing: widget.isStreaming,
                  glow: widget.isStreaming,
                ),
              const SizedBox(width: 5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    widget.isSelected
                        ? colors.textPrimary
                        : (isDetached
                              ? colors.textMuted
                              : colors.textSecondary),
                    size: 11.5,
                    weight: widget.isSelected
                        ? FontWeight.w600
                        : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _BranchOverflowMenu extends StatelessWidget {
  const _BranchOverflowMenu({
    super.key,
    required this.tooltip,
    required this.items,
    required this.onSelected,
    this.loading = false,
  });

  final String tooltip;
  final List<(_BranchOverflowAction, String, IconData, bool)> items;
  final ValueChanged<_BranchOverflowAction> onSelected;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return PopupMenuButton<_BranchOverflowAction>(
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      color: colors.bgElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
        side: BorderSide(color: colors.borderSubtle.withValues(alpha: 0.7)),
      ),
      onSelected: onSelected,
      itemBuilder: (context) => [
        for (final (action, label, icon, isDanger) in items)
          PopupMenuItem<_BranchOverflowAction>(
            value: action,
            height: 32,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 13.5,
                  color: isDanger ? colors.statusDanger : colors.textSecondary,
                ),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: PolyglotTypography.uiLabel(
                    isDanger ? colors.statusDanger : colors.textPrimary,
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
          child: loading
              ? SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.5,
                    color: colors.accentPrimary,
                  ),
                )
              : Icon(
                  Icons.more_horiz_rounded,
                  size: 15,
                  color: colors.textMuted,
                ),
        ),
      ),
    );
  }
}

final class _PeerPeekBanner extends StatelessWidget {
  const _PeerPeekBanner({
    required this.result,
    required this.agentNameResolver,
    required this.onDismiss,
  });

  final BranchPeekResult result;
  final String Function(String agentId) agentNameResolver;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return Container(
      key: const ValueKey<String>('anchor-branch-peer-peek'),
      padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: colors.accentPrimary.withValues(alpha: 0.28),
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
                size: 12.5,
                color: colors.accentPrimary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.turnGraphInspectorPeerSummary(
                    result.mainlineDelta.length,
                    result.siblingSummaries.length,
                  ),
                  style: PolyglotTypography.monoBadge(
                    colors.accentPrimary,
                    size: 10,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              SettingsIconButton(
                icon: PolyglotIcons.close,
                compact: true,
                iconSize: 12,
                onTap: onDismiss,
              ),
            ],
          ),
          if (result.siblingSummaries.isNotEmpty) ...[
            const SizedBox(height: 5),
            for (final sib in result.siblingSummaries.take(3))
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Row(
                  children: [
                    ProviderIcon.forAgentId(
                      sib.agentProfileId,
                      size: 11,
                      branded: true,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      agentNameResolver(sib.agentProfileId),
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 11,
                        weight: FontWeight.w600,
                      ),
                    ),
                    if (sib.summaryPreview != null &&
                        sib.summaryPreview!.trim().isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          sib.summaryPreview!.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
