import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_registry.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_theme.dart';

/// Compact inline Side-Branch switcher & inspector anchored directly under a
/// mainline [UserPromptEntry] (ADR 0007).
///
/// Keeps un-landed side branches strictly isolated from the linear mainline
/// stream while still letting users inspect, compare, follow up, and adopt any
/// parallel branch right inside the main conversation view.
final class AnchorSideBranchesStrip extends StatefulWidget {
  const AnchorSideBranchesStrip({
    super.key,
    required this.anchorEntryId,
    required this.branches,
    required this.allEntries,
    this.agentRegistry,
    this.onAdopt,
    this.onPrune,
    this.onSendFollowup,
  });

  final String anchorEntryId;
  final List<SideBranch> branches;
  final List<TranscriptEntry> allEntries;
  final AgentRegistry? agentRegistry;
  final void Function(String branchId, {required bool switchAdopted})? onAdopt;
  final ValueChanged<String>? onPrune;
  final void Function(String branchId, String prompt)? onSendFollowup;

  @override
  State<AnchorSideBranchesStrip> createState() =>
      _AnchorSideBranchesStripState();
}

final class _AnchorSideBranchesStripState extends State<AnchorSideBranchesStrip> {
  String? _expandedBranchId;
  final Set<String> _expandedThoughtIds = <String>{};
  final TextEditingController _followupController = TextEditingController();
  bool _userCollapsed = false;

  @override
  void initState() {
    super.initState();
    _syncDefaultSelection();
  }

  @override
  void didUpdateWidget(covariant AnchorSideBranchesStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_expandedBranchId != null &&
        !widget.branches.any((b) => b.branchId == _expandedBranchId)) {
      _expandedBranchId = null;
    }
    if (!_userCollapsed && _expandedBranchId == null) {
      _syncDefaultSelection();
    }
  }

  void _syncDefaultSelection() {
    // Auto-expand the first active (un-landed) branch so parallel replies are
    // immediately visible in their isolated card without polluting `main`.
    final firstActive = widget.branches
        .where((b) => b.status == SideBranchStatus.active)
        .firstOrNull;
    if (firstActive != null) {
      _expandedBranchId = firstActive.branchId;
    }
  }

  @override
  void dispose() {
    _followupController.dispose();
    super.dispose();
  }

  String _agentDisplayName(String agentId) {
    final profile = widget.agentRegistry?.profiles
        .where((p) => p.id == agentId)
        .firstOrNull;
    if (profile != null && profile.name.trim().isNotEmpty) {
      return profile.name;
    }
    return agentId;
  }

  List<TranscriptEntry> _entriesFor(String branchId) => widget.allEntries
      .where((e) => e.branchId == branchId && !e.detached)
      .toList(growable: false);

  bool _isBranchStreaming(List<TranscriptEntry> entries) => entries.any(
    (e) =>
        (e is AssistantMessageEntry && e.isStreaming) ||
        (e is ThoughtEntry && !e.isCompleted),
  );

  void _submitFollowup(String branchId) {
    final text = _followupController.text.trim();
    if (text.isEmpty || widget.onSendFollowup == null) return;
    _followupController.clear();
    widget.onSendFollowup!(branchId, text);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.branches.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    final hasLandedSibling = widget.branches.any(
      (b) => b.status == SideBranchStatus.landed,
    );
    final selectedBranch = _expandedBranchId == null
        ? null
        : widget.branches
              .where((b) => b.branchId == _expandedBranchId)
              .firstOrNull;
    final selectedEntries = selectedBranch == null
        ? const <TranscriptEntry>[]
        : _entriesFor(selectedBranch.branchId);

    return Padding(
      key: ValueKey<String>('anchor-branches-${widget.anchorEntryId}'),
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.account_tree_rounded,
                    size: 13,
                    color: colors.textMuted,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '${widget.branches.length} ${widget.branches.length == 1 ? 'branch' : 'branches'}',
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 11,
                    ),
                  ),
                ],
              ),
              for (final b in widget.branches)
                _BranchPill(
                  key: ValueKey<String>('anchor-branch-pill-${b.branchId}'),
                  label: (b.title != null && b.title!.trim().isNotEmpty)
                      ? b.title!.trim()
                      : _agentDisplayName(b.agentProfileId),
                  isSelected: selectedBranch?.branchId == b.branchId,
                  isLanded: b.status == SideBranchStatus.landed,
                  isStreaming: _isBranchStreaming(_entriesFor(b.branchId)),
                  onTap: () {
                    setState(() {
                      if (_expandedBranchId == b.branchId) {
                        _expandedBranchId = null;
                        _userCollapsed = true;
                      } else {
                        _expandedBranchId = b.branchId;
                        _userCollapsed = false;
                      }
                    });
                  },
                ),
            ],
          ),
          if (selectedBranch != null)
            Container(
              key: ValueKey<String>(
                'anchor-branch-card-${selectedBranch.branchId}',
              ),
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: colors.bgElevated.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: selectedBranch.status == SideBranchStatus.landed
                      ? colors.accentPrimary.withValues(alpha: 0.45)
                      : colors.borderSubtle.withValues(alpha: 0.55),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _agentDisplayName(selectedBranch.agentProfileId),
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 12,
                              weight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            selectedBranch.status == SideBranchStatus.landed
                                ? 'landed'
                                : _isBranchStreaming(selectedEntries)
                                ? 'streaming…'
                                : 'side branch',
                            style: PolyglotTypography.uiLabel(
                              selectedBranch.status == SideBranchStatus.landed
                                  ? colors.accentPrimary
                                  : colors.textMuted,
                              size: 11,
                            ),
                          ),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (selectedBranch.status ==
                                  SideBranchStatus.active &&
                              widget.onAdopt != null)
                            TextButton.icon(
                              key: ValueKey<String>(
                                'anchor-branch-adopt-${selectedBranch.branchId}',
                              ),
                              onPressed: () => widget.onAdopt!(
                                selectedBranch.branchId,
                                switchAdopted: hasLandedSibling,
                              ),
                              icon: const Icon(
                                Icons.call_merge_rounded,
                                size: 13.5,
                              ),
                              label: Text(
                                hasLandedSibling ? 'Switch adopted' : 'Adopt',
                              ),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                textStyle: PolyglotTypography.uiLabel(
                                  colors.accentPrimary,
                                  size: 11,
                                ),
                              ),
                            ),
                          if (widget.onPrune != null)
                            IconButton(
                              tooltip: 'Prune side branch',
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                size: 14,
                                color: colors.textMuted,
                              ),
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(
                                width: 24,
                                height: 24,
                              ),
                              onPressed: () =>
                                  widget.onPrune!(selectedBranch.branchId),
                            ),
                          IconButton(
                            tooltip: 'Collapse branch card',
                            icon: Icon(
                              Icons.close_rounded,
                              size: 14,
                              color: colors.textMuted,
                            ),
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(
                              width: 24,
                              height: 24,
                            ),
                            onPressed: () => setState(() {
                              _expandedBranchId = null;
                              _userCollapsed = true;
                            }),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (selectedEntries.isEmpty)
                    Text(
                      'Waiting for ${_agentDisplayName(selectedBranch.agentProfileId)}…',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 12,
                      ),
                    )
                  else
                    for (final entry in selectedEntries)
                      _buildBranchEntry(
                        colors,
                        entry,
                        agentName: _agentDisplayName(
                          selectedBranch.agentProfileId,
                        ),
                      ),
                  if (widget.onSendFollowup != null) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _followupController,
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 11.5,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText:
                                  'Follow up with ${_agentDisplayName(selectedBranch.agentProfileId)} inside this branch…',
                              hintStyle: PolyglotTypography.uiLabel(
                                colors.textMuted,
                                size: 11,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide(
                                  color: colors.borderSubtle.withValues(
                                    alpha: 0.5,
                                  ),
                                ),
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 7,
                              ),
                            ),
                            onSubmitted: (_) =>
                                _submitFollowup(selectedBranch.branchId),
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton(
                          tooltip: 'Send branch follow-up',
                          icon: const Icon(Icons.send_rounded, size: 15),
                          visualDensity: VisualDensity.compact,
                          onPressed: () =>
                              _submitFollowup(selectedBranch.branchId),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBranchEntry(
    PolyglotColors colors,
    TranscriptEntry entry, {
    required String agentName,
  }) {
    if (entry is ThoughtEntry) {
      final expanded = _expandedThoughtIds.contains(entry.id);
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              key: ValueKey<String>('branch-thought-toggle-${entry.id}'),
              borderRadius: BorderRadius.circular(6),
              onTap: () {
                setState(() {
                  if (expanded) {
                    _expandedThoughtIds.remove(entry.id);
                  } else {
                    _expandedThoughtIds.add(entry.id);
                  }
                });
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      expanded
                          ? Icons.expand_more_rounded
                          : Icons.chevron_right_rounded,
                      size: 14,
                      color: colors.textMuted,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      entry.isCompleted ? 'Thought' : 'Thinking…',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (expanded)
              Padding(
                padding: const EdgeInsets.only(left: 16, top: 2, bottom: 2),
                child: SelectableText(
                  entry.text,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                  ),
                ),
              ),
          ],
        ),
      );
    }

    if (entry is UserPromptEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: colors.bgCanvas.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(7),
          ),
          child: SelectableText(
            'You: ${entry.text}',
            style: PolyglotTypography.uiLabel(colors.textPrimary, size: 12),
          ),
        ),
      );
    }

    if (entry is AssistantMessageEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: SelectableText(
          entry.text.isEmpty && entry.isStreaming ? '…' : entry.text,
          style: PolyglotTypography.uiLabel(
            colors.textPrimary,
            size: 12.5,
          ).copyWith(height: 1.5),
        ),
      );
    }

    final label = switch (entry) {
      ToolCallEntry() => 'Tool: ${entry.title}',
      LocalShellEntry() => 'Shell: ${entry.command}',
      ProviderHandoffEntry() => 'Handoff → ${entry.toAgentName}',
      _ => agentName,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        label,
        style: PolyglotTypography.uiLabel(colors.textMuted, size: 11),
      ),
    );
  }
}

final class _BranchPill extends StatelessWidget {
  const _BranchPill({
    super.key,
    required this.label,
    required this.isSelected,
    required this.isLanded,
    required this.isStreaming,
    required this.onTap,
  });

  final String label;
  final bool isSelected;
  final bool isLanded;
  final bool isStreaming;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: isSelected
              ? colors.accentPrimary.withValues(alpha: 0.16)
              : colors.bgElevated.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: isSelected
                ? colors.accentPrimary.withValues(alpha: 0.6)
                : colors.borderSubtle.withValues(alpha: 0.45),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isLanded)
              Icon(
                Icons.check_circle_rounded,
                size: 12,
                color: colors.accentPrimary,
              )
            else
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isStreaming
                      ? colors.accentPrimary
                      : colors.textSecondary.withValues(alpha: 0.7),
                ),
              ),
            const SizedBox(width: 5),
            Text(
              label,
              style: PolyglotTypography.uiLabel(
                isSelected ? colors.textPrimary : colors.textSecondary,
                size: 11,
                weight: isSelected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
