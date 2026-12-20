import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:acp/acp.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_error.dart';
import '../../../agents/agent_registry.dart';
import '../../../agents/composer_attachment.dart';
import '../../../infra/desktop_window.dart';
import '../../../infra/file_preview_loader.dart';
import '../../../infra/hub_protocol.dart';
import '../../../infra/process_runner.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/command_registry.dart';
import '../../../services/composer_history_service.dart';
import '../../../services/shell_assistant_service.dart';
import '../../../services/skills_registry.dart';
import '../../../services/workspace_service.dart';
import '../../../session/goal_format.dart';
import '../../../session/session_controller.dart';
import '../../../session/transcript_models.dart';
import '../../design/file_icon_theme.dart';
import '../../design/glow_layer.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../../design/provider_icon.dart';
import '../../design/web_chip_presets.dart';
import '../approval/approval_bar.dart';
import '../composer/broadcast_config_tray.dart';
import '../composer/composer_bar.dart';
import '../composer/composer_overlays.dart';
import '../graph/branch_dialogs.dart';
import '../markdown/markdown_perf_cache.dart';
import '../preview/image_lightbox_dialog.dart';
import '../question/question_prompt_card.dart';
import '../settings/settings_primitives.dart';
import '../usage/usage_widgets.dart';
import 'anchor_side_branches_strip.dart';
import 'ansi_text.dart';
import 'branch_entries_view.dart';
import 'markdown_view.dart';
import 'thought_row.dart';
import 'tool_call_row.dart';
import 'transcript_search_bar.dart';
import 'transcript_selection.dart';
import 'turn_stats_footer.dart';

/// Document-style streaming transcript paired with approval bar & docked composer.
final class TranscriptView extends StatefulWidget {
  const TranscriptView({
    super.key,
    required this.controller,
    required this.composerController,
    required this.composerFocusNode,
    required this.recentWorkspaces,
    required this.onOpenLog,
    required this.onOpenDiffInReview,
    required this.onRetryConnect,
    this.agentRegistry,
    this.showLogButton = false,
    this.onSelectModel,
    this.onSwitchProviderModel,
    this.onAddCustomAgent,
    this.onSelectThoughtLevel,
    this.onToggleFastMode,
    this.onSelectMode,
    this.onToggleCollaborationPlan,
    this.onAuthenticateAgent,
    this.onOpenNetworkSettings,
    this.onOpenUsage,
    this.onOpenFileLink,
    this.onOpenImageLightbox,
    this.showImageThumbnails = true,
    this.busySubmitBehavior = BusySubmitBehavior.enterQueuesCtrlEnterSteers,
    this.defaultBroadcastSingleRound = true,
    this.defaultBranchReturnPolicy = BranchReturnPolicy.direct,
    this.savedBroadcastTargets = const <BroadcastTargetSlot>[],
    this.onSavedBroadcastTargetsChanged,
    this.requireBranchBypassConsent = false,
    this.onDismissBranchBypassConsent,
    this.externalForkAnchor,
    this.externalForkRevision = 0,
    this.onOpenTurnGraph,
    this.directJumpEntryId,
    this.directJumpRevision = 0,
    this.skillsRegistry,
    this.onUniversalCommand,
    this.isSearchOpen = false,
    this.initialSearchQuery,
    this.jumpToEntryId,
    this.searchRequestEpoch = 0,
    this.onCloseSearch,
    this.onCopyDiagnostics,
    this.droppedFilesStream,
    this.availableSessions = const <SessionReferenceOption>[],
    this.existingSessionIds,
    this.attachmentInbox,
    this.shellAssistant,
    this.remoteShellTargetLabel,
    this.remoteAgents,
    this.remoteSkills,
    this.remoteCommands,
    this.remoteFileLoader,
    this.onUploadRemoteFile,
    this.onAbortRemoteFileTransfer,
    this.inputHistory,
    this.onOpenSession,
    this.hostDeviceName,
    this.onReadingPositionChanged,
    this.showTelemetryStatusBar = true,
  });

  final SessionController controller;
  final TextEditingController composerController;
  final FocusNode composerFocusNode;
  final List<WorkspaceEntry> recentWorkspaces;
  final AgentRegistry? agentRegistry;
  final bool showLogButton;
  final VoidCallback onOpenLog;
  final ValueChanged<String> onOpenDiffInReview;
  final VoidCallback onRetryConnect;
  final ValueChanged<String>? onSelectModel;
  final void Function(String agentId, String? modelId)? onSwitchProviderModel;
  final VoidCallback? onAddCustomAgent;
  final ValueChanged<String>? onSelectThoughtLevel;
  final ValueChanged<bool>? onToggleFastMode;
  final ValueChanged<String>? onSelectMode;
  final ValueChanged<bool>? onToggleCollaborationPlan;
  final VoidCallback? onAuthenticateAgent;
  final VoidCallback? onOpenNetworkSettings;
  final VoidCallback? onOpenUsage;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final void Function(List<LightboxImageItem> items, {int initialIndex})?
  onOpenImageLightbox;
  final bool showImageThumbnails;
  final BusySubmitBehavior busySubmitBehavior;
  final bool defaultBroadcastSingleRound;
  final BranchReturnPolicy defaultBranchReturnPolicy;
  final List<BroadcastTargetSlot> savedBroadcastTargets;
  final ValueChanged<List<BroadcastTargetSlot>>? onSavedBroadcastTargetsChanged;
  final bool requireBranchBypassConsent;
  final VoidCallback? onDismissBranchBypassConsent;
  final ComposerForkAnchor? externalForkAnchor;
  final int externalForkRevision;
  final void Function(String? targetSessionId, String? targetBranchId)?
  onOpenTurnGraph;
  final String? directJumpEntryId;
  final int directJumpRevision;
  final SkillsRegistry? skillsRegistry;
  final void Function(String actionId, String args)? onUniversalCommand;
  final bool isSearchOpen;
  final String? initialSearchQuery;
  final String? jumpToEntryId;
  final int searchRequestEpoch;
  final VoidCallback? onCloseSearch;
  final Future<void> Function()? onCopyDiagnostics;
  final Stream<List<String>>? droppedFilesStream;
  final List<SessionReferenceOption> availableSessions;
  final Set<String>? existingSessionIds;
  final ComposerAttachmentInbox? attachmentInbox;
  final ShellAssistantProvider? shellAssistant;
  final String? remoteShellTargetLabel;
  final List<HubRemoteAgent>? remoteAgents;
  final List<PolyglotSkill>? remoteSkills;
  final List<AvailableCommand>? remoteCommands;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final RemoteFileUploader? onUploadRemoteFile;
  final RemoteFileTransferAborter? onAbortRemoteFileTransfer;
  final ComposerHistoryService? inputHistory;
  final ValueChanged<String>? onOpenSession;

  /// Friendly name of the host device owning this session (local desktop name
  /// or remote peer Node name), used to label per-prompt device origins only
  /// when multiple devices have participated in the thread.
  final String? hostDeviceName;
  final void Function(String? activeEntryId, bool atBottom)?
  onReadingPositionChanged;
  final bool showTelemetryStatusBar;

  @override
  State<TranscriptView> createState() => _TranscriptViewState();
}

final class _TranscriptViewState extends State<TranscriptView> {
  /// Threads longer than this threshold mount with a bottom-anchored
  /// `CustomScrollView(center: _centerKey, anchor: 1.0)` so opening a 10,000-
  /// message session builds only the ~15 visible tail entries in O(1) instead
  /// of linearly laying out all 10,000 variable-height entries to reach the
  /// bottom. Shorter threads remain top-aligned (`anchor: 0.0`).
  static const int _bottomAnchorThreshold = 40;

  final ScrollController _scrollController = ScrollController();
  final GlobalKey _centerKey = GlobalKey(debugLabel: 'transcript-center');
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'transcript-search');
  final Map<String, GlobalKey> _entryKeys = <String, GlobalKey>{};
  final Map<String, String> _selectedTextByEntryId = <String, String>{};
  final Set<String> _expandedEntryIds = <String>{};
  final TranscriptSelectionDelegate _selectionDelegate =
      TranscriptSelectionDelegate();
  final ComposerAttachmentInbox _localAttachmentInbox =
      ComposerAttachmentInbox();
  String _activeUnifiedSelectedText = '';
  bool _isDraggingSelection = false;
  String? _quoteHighlightEntryId;
  Timer? _quoteHighlightTimer;
  int _quoteAttachmentCounter = 0;
  int _knownUpToIndex = 0;

  bool get _selectionPausesAutoScroll =>
      _isDraggingSelection || _activeUnifiedSelectedText.isNotEmpty;

  ComposerAttachmentInbox get _effectiveAttachmentInbox =>
      widget.attachmentInbox ?? _localAttachmentInbox;
  final Set<String> _revealedDynamicIds = <String>{};
  final Map<String, bool> _mergedGroupSideBySide = <String, bool>{};
  ComposerForkAnchor? _pendingForkAnchor;
  List<InThreadMatch> _searchMatches = const [];
  int _activeMatchIndex = 0;
  int _lastEntryCount = 0;
  String? _lastFirstEntryId;
  bool _bottomAnchored = false;
  int _anchorIndex = 0;
  bool _pinnedToBottom = true;
  bool _readingReportScheduled = false;
  String? _lastReportedEntryId;
  bool _lastReportedAtBottom = true;
  bool _scrollScheduled = false;
  bool _clampScheduled = false;
  int _programmaticScrollCount = 0;
  double? _lastMaxScrollExtent;

  static const double _autoLoadTopThresholdPx = 400.0;

  void _resetAnchorFor(int entryCount) {
    _lastMaxScrollExtent = null;
    if (entryCount > _bottomAnchorThreshold ||
        widget.controller.state.hasMoreBefore) {
      _bottomAnchored = true;
      _anchorIndex = entryCount;
    } else {
      _bottomAnchored = false;
      _anchorIndex = 0;
    }
  }

  GlobalKey _keyForEntry(String entryId) => _entryKeys.putIfAbsent(
    entryId,
    () => GlobalKey(debugLabel: 'transcript-entry-$entryId'),
  );

  static List<_TranscriptDisplayRow> _buildDisplayRows(
    List<TranscriptEntry> entries,
  ) {
    final rows = <_TranscriptDisplayRow>[];
    var i = 0;
    while (i < entries.length) {
      final entry = entries[i];
      final mg = entry is AssistantMessageEntry
          ? entry.mergeGroupId?.trim()
          : null;
      if (mg != null && mg.isNotEmpty) {
        final grouped = <AssistantMessageEntry>[entry as AssistantMessageEntry];
        var j = i + 1;
        while (j < entries.length) {
          final next = entries[j];
          if (next is AssistantMessageEntry &&
              next.mergeGroupId?.trim() == mg) {
            grouped.add(next);
            j++;
          } else {
            break;
          }
        }
        if (grouped.length >= 2) {
          rows.add(
            _MergedGroupDisplayRow(
              mergeGroupId: mg,
              messages: List<AssistantMessageEntry>.unmodifiable(grouped),
              firstEntryIndex: i,
            ),
          );
          i = j;
          continue;
        }
      }
      rows.add(_SingleEntryDisplayRow(entry: entry, entryIndex: i));
      i++;
    }
    return rows;
  }

  @override
  void initState() {
    super.initState();
    _pendingForkAnchor = widget.externalForkAnchor;
    final entries = widget.controller.state.activeMainlineEntries;
    final rows = _buildDisplayRows(entries);
    _lastEntryCount = rows.length;
    _lastFirstEntryId = entries.isNotEmpty ? entries.first.id : null;
    _knownUpToIndex = rows.length;
    _resetAnchorFor(rows.length);
    _scrollController.addListener(_onScrollPositionChanged);
    widget.controller.addListener(_onSessionChanged);
    if (widget.isSearchOpen) {
      _applyIncomingSearchRequest(focusField: true);
    } else if (rows.isNotEmpty) {
      _scheduleJumpToBottom();
    }
  }

  @override
  void didUpdateWidget(covariant TranscriptView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onSessionChanged);
      widget.controller.addListener(_onSessionChanged);
      final entries = widget.controller.state.activeMainlineEntries;
      final rows = _buildDisplayRows(entries);
      _lastEntryCount = rows.length;
      _lastFirstEntryId = entries.isNotEmpty ? entries.first.id : null;
      _entryKeys.clear();
      _lastReportedEntryId = null;
      _lastReportedAtBottom = true;
      widget.onReadingPositionChanged?.call(null, true);
      _selectedTextByEntryId.clear();
      _expandedEntryIds.clear();
      _mergedGroupSideBySide.clear();
      _pendingForkAnchor = widget.externalForkAnchor;
      _activeUnifiedSelectedText = '';
      _isDraggingSelection = false;
      _knownUpToIndex = rows.length;
      _revealedDynamicIds.clear();
      _resetAnchorFor(rows.length);
      _pinnedToBottom = !widget.isSearchOpen;
      if (_scrollController.hasClients) {
        _programmaticScrollCount++;
        try {
          _scrollController.jumpTo(0.0);
        } finally {
          _programmaticScrollCount = math.max(0, _programmaticScrollCount - 1);
        }
      }
      if (widget.isSearchOpen) {
        _applyIncomingSearchRequest(focusField: true);
      } else if (rows.isNotEmpty) {
        _scheduleJumpToBottom();
      }
      return;
    }

    if (oldWidget.externalForkRevision != widget.externalForkRevision &&
        widget.externalForkAnchor != null) {
      setState(() => _pendingForkAnchor = widget.externalForkAnchor);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.composerFocusNode.requestFocus();
      });
    }

    final openedSearch = !oldWidget.isSearchOpen && widget.isSearchOpen;
    final closedSearch = oldWidget.isSearchOpen && !widget.isSearchOpen;
    final epochChanged =
        widget.isSearchOpen &&
        oldWidget.searchRequestEpoch != widget.searchRequestEpoch;
    final targetChanged =
        widget.isSearchOpen &&
        (oldWidget.initialSearchQuery != widget.initialSearchQuery ||
            oldWidget.jumpToEntryId != widget.jumpToEntryId);

    if (openedSearch || epochChanged || targetChanged) {
      if (!widget.controller.isRemoteMirror) {
        widget.controller.ensureAllEntriesLoaded();
      }
      _applyIncomingSearchRequest(focusField: true);
    } else if (closedSearch) {
      _searchMatches = const [];
      _activeMatchIndex = 0;
      _entryKeys.clear();
      _lastReportedEntryId = null;
      _lastReportedAtBottom = true;
      widget.onReadingPositionChanged?.call(null, true);
    }

    if (oldWidget.directJumpRevision != widget.directJumpRevision &&
        widget.directJumpEntryId != null &&
        widget.directJumpEntryId!.isNotEmpty) {
      if (!widget.controller.isRemoteMirror) {
        widget.controller.ensureAllEntriesLoaded();
      }
      final targetId = widget.directJumpEntryId!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _jumpToQuotedEntry(targetId);
      });
    }
  }

  @override
  void dispose() {
    _quoteHighlightTimer?.cancel();
    _entryKeys.clear();
    _selectedTextByEntryId.clear();
    _expandedEntryIds.clear();
    _revealedDynamicIds.clear();
    _selectionDelegate.dispose();
    _localAttachmentInbox.dispose();
    widget.controller.removeListener(_onSessionChanged);
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollController.removeListener(_onScrollPositionChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _handleUnifiedQuoteSelection(
    SessionSnapshot state,
    List<TranscriptEntry> entries,
    String quotedText,
  ) {
    final trimmed = quotedText.trim();
    if (trimmed.isEmpty) return;
    final metas = _selectionDelegate.selectedEntryMetas;
    if (metas.isNotEmpty) {
      final entryIds = <String>[];
      final agentIds = <String>[];
      int? startTurn;
      int? endTurn;
      for (final m in metas) {
        if (!entryIds.contains(m.entryId)) {
          entryIds.add(m.entryId);
        }
        if (m.turnIndex > 0) {
          startTurn = startTurn == null
              ? m.turnIndex
              : math.min(startTurn, m.turnIndex);
          endTurn = endTurn == null
              ? m.turnIndex
              : math.max(endTurn, m.turnIndex);
        }
        final aid = m.agentId?.trim();
        if (aid != null && aid.isNotEmpty && !agentIds.contains(aid)) {
          agentIds.add(aid);
        }
      }
      final primary =
          _selectionDelegate.primarySelectedEntryMeta ?? metas.first;
      final sourceEntryId = metas.first.entryId;
      final effectiveEndTurn =
          (startTurn != null && endTurn != null && endTurn > startTurn)
          ? endTurn
          : null;
      final agentAttr = agentIds.isNotEmpty
          ? agentIds.join(',')
          : (primary.agentId ?? widget.controller.profile.id);
      _effectiveAttachmentInbox.enqueue(
        ComposerAttachment.quote(
          id: 'quote-${DateTime.now().microsecondsSinceEpoch}-${++_quoteAttachmentCounter}',
          sourceSessionId: state.id,
          sourceEntryId: sourceEntryId,
          sourceEntryIds: entryIds,
          quotedText: trimmed,
          turnIndex: startTurn,
          endTurnIndex: effectiveEndTurn,
          agentId: agentAttr,
        ),
      );
      return;
    }
    _effectiveAttachmentInbox.enqueue(
      ComposerAttachment.quote(
        id: 'quote-${DateTime.now().microsecondsSinceEpoch}-${++_quoteAttachmentCounter}',
        sourceSessionId: state.id,
        sourceEntryId: entries.isNotEmpty ? entries.last.id : state.id,
        quotedText: trimmed,
        agentId: widget.controller.profile.id,
      ),
    );
  }

  void _enqueueTurnQuote({
    required AssistantMessageEntry message,
    required String quotedText,
    required int turnIndex,
  }) {
    final trimmed = quotedText.trim();
    if (trimmed.isEmpty) return;
    _effectiveAttachmentInbox.enqueue(
      ComposerAttachment.quote(
        id: 'quote-${DateTime.now().microsecondsSinceEpoch}-${++_quoteAttachmentCounter}',
        sourceSessionId: widget.controller.state.id,
        sourceEntryId: message.id,
        quotedText: trimmed,
        turnIndex: turnIndex > 0 ? turnIndex : null,
        agentId: message.agentId ?? widget.controller.profile.id,
      ),
    );
  }

  void _jumpToQuotedEntry(String entryId) {
    final entries = widget.controller.state.activeMainlineEntries;
    final idx = entries.indexWhere((e) => e.id == entryId);
    if (idx < 0) return;
    _quoteHighlightTimer?.cancel();
    setState(() => _quoteHighlightEntryId = entryId);
    _scrollToMatch(
      InThreadMatch(
        entryId: entryId,
        entryIndex: idx,
        occurrenceIndexInEntry: 0,
      ),
    );
    _quoteHighlightTimer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted && _quoteHighlightEntryId == entryId) {
        setState(() => _quoteHighlightEntryId = null);
      }
    });
  }

  void _applyIncomingSearchRequest({required bool focusField}) {
    final incoming = widget.initialSearchQuery;
    if (incoming != null && incoming.trim().isNotEmpty) {
      _searchController.value = TextEditingValue(
        text: incoming,
        selection: TextSelection(baseOffset: 0, extentOffset: incoming.length),
      );
    }
    _recomputeSearchMatches(
      preferredEntryId: widget.jumpToEntryId,
      scrollToActive: true,
    );
    if (focusField) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.isSearchOpen) return;
        _searchFocusNode.requestFocus();
      });
    }
  }

  void _recomputeSearchMatches({
    String? preferredEntryId,
    bool scrollToActive = false,
  }) {
    final entries = widget.controller.state.activeMainlineEntries;
    final matches = computeInThreadMatches(entries, _searchController.text);
    var nextIndex = 0;
    if (matches.isNotEmpty) {
      if (preferredEntryId != null) {
        final idx = matches.indexWhere((m) => m.entryId == preferredEntryId);
        nextIndex = idx >= 0 ? idx : 0;
      } else {
        nextIndex = _activeMatchIndex.clamp(0, matches.length - 1);
      }
    }
    _searchMatches = matches;
    _activeMatchIndex = nextIndex;
    _entryKeys.clear();
    if (scrollToActive && matches.isNotEmpty) {
      _pinnedToBottom = false;
      final target = matches[nextIndex];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToMatch(target);
      });
    }
  }

  void _onSearchQueryChanged(String value) {
    setState(() {
      _activeMatchIndex = 0;
      _recomputeSearchMatches(scrollToActive: true);
    });
  }

  void _jumpToNextMatch() {
    if (_searchMatches.isEmpty) return;
    setState(() {
      _activeMatchIndex = (_activeMatchIndex + 1) % _searchMatches.length;
    });
    _scrollToMatch(_searchMatches[_activeMatchIndex]);
  }

  void _jumpToPreviousMatch() {
    if (_searchMatches.isEmpty) return;
    setState(() {
      _activeMatchIndex =
          (_activeMatchIndex - 1 + _searchMatches.length) %
          _searchMatches.length;
    });
    _scrollToMatch(_searchMatches[_activeMatchIndex]);
  }

  void _scrollToMatch(InThreadMatch match) {
    _pinnedToBottom = false;
    final entries = widget.controller.state.activeMainlineEntries;
    final rows = _buildDisplayRows(entries);
    var targetRowIndex = rows.indexWhere(
      (r) => r.containsEntryId(match.entryId),
    );
    if (targetRowIndex < 0) {
      targetRowIndex = match.entryIndex.clamp(0, math.max(0, rows.length - 1));
    }
    final targetKeyId = (targetRowIndex >= 0 && targetRowIndex < rows.length)
        ? rows[targetRowIndex].primaryId
        : match.entryId;
    final entryContext =
        _entryKeys[targetKeyId]?.currentContext ??
        _entryKeys[match.entryId]?.currentContext;
    if (entryContext != null) {
      _programmaticScrollCount++;
      unawaited(
        Scrollable.ensureVisible(
          entryContext,
          duration: PolyglotMotion.normal(context),
          curve: PolyglotMotion.easeOut,
          alignment: 0.25,
        ).whenComplete(() {
          _programmaticScrollCount = math.max(0, _programmaticScrollCount - 1);
        }),
      );
      return;
    }
    if (!_scrollController.hasClients) return;
    if (rows.isEmpty) return;
    if (_bottomAnchored || rows.length > _bottomAnchorThreshold) {
      // O(1) viewport re-anchor: places the matched entry at the anchor seam
      // without linearly laying out thousands of intermediate entries.
      setState(() {
        _bottomAnchored = true;
        _anchorIndex = (targetRowIndex + 1).clamp(1, rows.length);
      });
      _programmaticScrollCount++;
      try {
        _scrollController.jumpTo(0.0);
      } finally {
        _programmaticScrollCount = math.max(0, _programmaticScrollCount - 1);
      }
    } else {
      final maxExtent = _scrollController.position.maxScrollExtent;
      final ratio = rows.length <= 1
          ? 0.0
          : (targetRowIndex / (rows.length - 1)).clamp(0.0, 1.0);
      _programmaticScrollCount++;
      try {
        _scrollController.jumpTo(maxExtent * ratio);
      } finally {
        _programmaticScrollCount = math.max(0, _programmaticScrollCount - 1);
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx =
          _entryKeys[targetKeyId]?.currentContext ??
          _entryKeys[match.entryId]?.currentContext;
      if (ctx != null) {
        _programmaticScrollCount++;
        unawaited(
          Scrollable.ensureVisible(
            ctx,
            duration: PolyglotMotion.fast(context),
            curve: PolyglotMotion.easeOut,
            alignment: 0.25,
          ).whenComplete(() {
            _programmaticScrollCount = math.max(
              0,
              _programmaticScrollCount - 1,
            );
          }),
        );
      }
    });
  }

  void _onScrollPositionChanged() {
    if (_activeUnifiedSelectedText.isNotEmpty || _isDraggingSelection) {
      _selectionDelegate.layoutDidChange();
    }
    _maybeAutoLoadOlderEntries();
  }

  void _maybeAutoLoadOlderEntries() {
    if (!mounted || !_scrollController.hasClients) return;
    final state = widget.controller.state;
    if (!state.hasMoreBefore ||
        state.loadingMoreBefore ||
        state.loadMoreError != null) {
      return;
    }
    if (_pinnedToBottom && _scrollController.position.maxScrollExtent > 0) {
      return;
    }
    final pos = _scrollController.position;
    final distanceFromTop = pos.pixels - pos.minScrollExtent;
    if (distanceFromTop <= _autoLoadTopThresholdPx) {
      unawaited(widget.controller.loadOlderEntries());
    }
  }

  Widget _buildHistoryPaginationPill(
    BuildContext context,
    SessionSnapshot state,
  ) {
    final colors = context.colors;
    final remaining =
        (state.totalEntryCount != null &&
            state.totalEntryCount! > state.entries.length)
        ? state.totalEntryCount! - state.entries.length
        : null;
    final isLoading = state.loadingMoreBefore;
    final hasError = state.loadMoreError != null;
    final label = isLoading
        ? 'Loading earlier messages…'
        : hasError
        ? 'Failed to load earlier messages · Tap to retry'
        : remaining != null
        ? 'Load earlier messages ($remaining more)'
        : 'Load earlier messages';

    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: isLoading
          ? null
          : () => unawaited(widget.controller.loadOlderEntries()),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: colors.bgElevated.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: hasError
                ? colors.statusDanger.withValues(alpha: 0.45)
                : colors.borderSubtle.withValues(alpha: 0.7),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isLoading)
              SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  color: colors.textMuted,
                ),
              )
            else
              Icon(
                hasError ? Icons.refresh_rounded : Icons.history_rounded,
                size: 13,
                color: hasError ? colors.statusDanger : colors.textMuted,
              ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: hasError ? colors.statusDanger : colors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent && event.scrollDelta.dy < -0.5) {
      _pinnedToBottom = false;
    }
  }

  void _onPointerPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    // On macOS trackpads, dragging content downward (panDelta.dy > 0) scrolls
    // upward toward older messages; unpin immediately even during animations.
    if (event.panDelta.dy > 0.5) {
      _pinnedToBottom = false;
    }
  }

  void _scheduleReportReadingPosition() {
    if (widget.onReadingPositionChanged == null || _readingReportScheduled) {
      return;
    }
    _readingReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _readingReportScheduled = false;
      if (!mounted || widget.onReadingPositionChanged == null) return;
      final atBottom =
          _pinnedToBottom ||
          (_scrollController.hasClients &&
              (_scrollController.position.maxScrollExtent -
                      _scrollController.offset) <=
                  48);
      String? resolvedEntryId;
      if (atBottom) {
        final entries = widget.controller.state.entries;
        for (var i = entries.length - 1; i >= 0; i--) {
          final e = entries[i];
          if (e.branchId == null &&
              !e.detached &&
              (e is UserPromptEntry || e is AssistantMessageEntry)) {
            resolvedEntryId = e.id;
            break;
          }
        }
      } else {
        final hostBox = context.findRenderObject() as RenderBox?;
        if (hostBox != null && hostBox.hasSize) {
          final mainlineIds = <String>{
            for (final e in widget.controller.state.entries)
              if (e.branchId == null &&
                  !e.detached &&
                  (e is UserPromptEntry || e is AssistantMessageEntry))
                e.id,
          };
          final hostOrigin = hostBox.localToGlobal(Offset.zero);
          final viewTop = hostOrigin.dy;
          final viewBottom = viewTop + hostBox.size.height;
          final anchorY = viewTop + hostBox.size.height * 0.35;
          var bestDist = double.infinity;
          for (final entry in _entryKeys.entries) {
            if (!mainlineIds.contains(entry.key)) continue;
            final ctx = entry.value.currentContext;
            if (ctx == null) continue;
            final box = ctx.findRenderObject() as RenderBox?;
            if (box == null || !box.hasSize || !box.attached) continue;
            final top = box.localToGlobal(Offset.zero).dy;
            final bottom = top + box.size.height;
            if (bottom < viewTop - 4 || top > viewBottom + 4) continue;
            final dist = (anchorY >= top && anchorY <= bottom)
                ? 0.0
                : math.min((top - anchorY).abs(), (bottom - anchorY).abs());
            if (dist < bestDist) {
              bestDist = dist;
              resolvedEntryId = entry.key;
              if (dist == 0.0) break;
            }
          }
        }
      }
      if (resolvedEntryId != _lastReportedEntryId ||
          atBottom != _lastReportedAtBottom) {
        _lastReportedEntryId = resolvedEntryId;
        _lastReportedAtBottom = atBottom;
        widget.onReadingPositionChanged?.call(resolvedEntryId, atBottom);
      }
    });
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification) {
      // ScrollDirection.forward moves toward smaller offsets (upward toward
      // older messages); unpin immediately so auto-scroll never snaps back.
      if (notification.direction == ScrollDirection.forward) {
        _pinnedToBottom = false;
      }
      return false;
    }
    final isUserDrag = switch (notification) {
      final ScrollUpdateNotification u => u.dragDetails != null,
      final OverscrollNotification o => o.dragDetails != null,
      _ => false,
    };
    if (_programmaticScrollCount > 0 && !isUserDrag) {
      return false;
    }
    final metrics = notification.metrics;
    final distanceFromBottom = metrics.maxScrollExtent - metrics.pixels;
    if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta ?? 0.0;
      if (delta < -0.5) {
        // Any upward scroll (trackpad, mouse wheel, drag, or scrollbar) unpins
        // immediately instead of keeping small upward steps trapped inside a
        // bottom snap band.
        _pinnedToBottom = false;
      } else if (delta > 0.5) {
        _pinnedToBottom = distanceFromBottom <= 24;
      }
    } else if (notification is OverscrollNotification) {
      if (notification.overscroll < 0) {
        _pinnedToBottom = false;
      } else if (notification.overscroll > 0) {
        _pinnedToBottom = true;
      }
    }
    _scheduleReportReadingPosition();
    return false;
  }

  bool _onScrollMetricsNotification(ScrollMetricsNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    final prevMax = _lastMaxScrollExtent;
    _lastMaxScrollExtent = metrics.maxScrollExtent;

    // When a variable-height SliverList lays out its tail row after jumping to
    // an estimated maxScrollExtent, maxScrollExtent can shrink dramatically
    // while `pixels` stays stranded past the real bottom. That phantom
    // overshoot eats upward wheel/trackpad deltas and traps the user at the
    // bottom; clamp immediately whenever we are past maxScrollExtent and not
    // in an active drag.
    if (metrics.pixels > metrics.maxScrollExtent + 1.0 &&
        (_pinnedToBottom ||
            (_scrollController.hasClients &&
                _scrollController.position.userScrollDirection ==
                    ScrollDirection.idle))) {
      _scheduleClampOvershoot();
      return false;
    }

    if (!_pinnedToBottom || _selectionPausesAutoScroll) return false;
    // Follow only genuine bottom growth (or initial layout), not upward lazy
    // layout shifts of older off-screen messages.
    final bottomGrew =
        prevMax == null || metrics.maxScrollExtent > prevMax + 0.5;
    if (!bottomGrew) return false;
    final distanceFromBottom = metrics.maxScrollExtent - metrics.pixels;
    if (distanceFromBottom > 1.0) {
      _scheduleJumpToBottom();
    }
    return false;
  }

  void _clampOvershootNow() {
    if (!mounted || !_scrollController.hasClients) return;
    final max = _scrollController.position.maxScrollExtent;
    if (_scrollController.offset <= max + 1.0) return;
    _programmaticScrollCount++;
    try {
      _scrollController.jumpTo(max);
    } finally {
      _programmaticScrollCount = math.max(0, _programmaticScrollCount - 1);
    }
  }

  void _scheduleClampOvershoot() {
    if (_clampScheduled) return;
    _clampScheduled = true;
    // ScrollMetricsNotification is dispatched during postFrameCallbacks, where
    // addPostFrameCallback would wait for a future frame that may never be
    // scheduled once generation settles. Run in a microtask right after the
    // notification returns so `pixels` is clamped immediately.
    scheduleMicrotask(() {
      _clampScheduled = false;
      _clampOvershootNow();
    });
  }

  void _jumpToBottomNow() {
    if (!mounted ||
        !_scrollController.hasClients ||
        !_pinnedToBottom ||
        _selectionPausesAutoScroll) {
      return;
    }
    final max = _scrollController.position.maxScrollExtent;
    if ((max - _scrollController.offset).abs() < 1) return;
    _programmaticScrollCount++;
    try {
      _scrollController.jumpTo(max);
    } finally {
      _programmaticScrollCount = math.max(0, _programmaticScrollCount - 1);
    }
  }

  void _scheduleJumpToBottom() {
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      _jumpToBottomNow();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _scrollToBottom({required bool smooth}) {
    if (!mounted ||
        !_scrollController.hasClients ||
        !_pinnedToBottom ||
        _selectionPausesAutoScroll) {
      return;
    }
    final max = _scrollController.position.maxScrollExtent;
    final delta = (max - _scrollController.offset).abs();
    if (delta < 1) return;
    if (smooth && delta > 36) {
      _programmaticScrollCount++;
      unawaited(
        _scrollController
            .animateTo(
              max,
              duration: PolyglotMotion.fast(context),
              curve: PolyglotMotion.easeOut,
            )
            .whenComplete(() {
              _programmaticScrollCount = math.max(
                0,
                _programmaticScrollCount - 1,
              );
            }),
      );
    } else {
      // High-frequency streaming chunks stay rock-steady without stacking
      // overlapping animateTo curves.
      _jumpToBottomNow();
    }
  }

  void _onSessionChanged() {
    final entries = widget.controller.state.activeMainlineEntries;
    final rows = _buildDisplayRows(entries);
    final count = rows.length;
    final currentFirstId = entries.isNotEmpty ? entries.first.id : null;
    if (_lastEntryCount == 0 && count > 2) {
      // Bulk history hydration (e.g. restored session loaded asynchronously)
      // opens directly at the latest turn without replaying reveal animations.
      _knownUpToIndex = count;
      _revealedDynamicIds.clear();
      _resetAnchorFor(count);
      _lastEntryCount = count;
      _lastFirstEntryId = currentFirstId;
      _pinnedToBottom = true;
      _scheduleJumpToBottom();
      return;
    }

    // Detect prepended older history pages and shift the center anchor by the
    // exact prepended delta so the visible viewport remains sub-pixel steady.
    if (count > _lastEntryCount &&
        _lastFirstEntryId != null &&
        currentFirstId != null &&
        currentFirstId != _lastFirstEntryId) {
      final prependedCount = rows.indexWhere(
        (r) => r.containsEntryId(_lastFirstEntryId!),
      );
      if (prependedCount > 0) {
        _knownUpToIndex = (_knownUpToIndex + prependedCount).clamp(0, count);
        if (_bottomAnchored) {
          _anchorIndex = (_anchorIndex + prependedCount).clamp(0, count);
        }
        _lastEntryCount = count;
        _lastFirstEntryId = currentFirstId;
        if (widget.isSearchOpen && _searchController.text.trim().isNotEmpty) {
          _recomputeSearchMatches(scrollToActive: false);
        }
        return;
      }
    }

    if (count < _knownUpToIndex) {
      _knownUpToIndex = count;
    }
    if (_anchorIndex > count) {
      _anchorIndex = count;
    }

    final hasNewEntry = count > _lastEntryCount;
    final appendedUserPrompt =
        hasNewEntry && entries.isNotEmpty && entries.last is UserPromptEntry;
    _lastEntryCount = count;
    _lastFirstEntryId = currentFirstId;

    if (widget.isSearchOpen && _searchController.text.trim().isNotEmpty) {
      _recomputeSearchMatches(scrollToActive: false);
    }

    if (appendedUserPrompt) {
      _activeUnifiedSelectedText = '';
      _isDraggingSelection = false;
      _pinnedToBottom = true;
    }

    if (!_pinnedToBottom || _selectionPausesAutoScroll) return;
    if (!hasNewEntry && !widget.controller.state.isBusy) return;
    if (_scrollScheduled) return;

    _scrollScheduled = true;
    final smooth =
        appendedUserPrompt || (hasNewEntry && !widget.controller.state.isBusy);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      _scrollToBottom(smooth: smooth);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final state = widget.controller.state;
        final entries = state.activeMainlineEntries;
        final displayRows = _buildDisplayRows(entries);
        final error = state.error;
        final pending = state.pendingPermission;
        final isMac = Platform.isMacOS;

        final activeMatchedEntryId =
            widget.isSearchOpen && _searchMatches.isNotEmpty
            ? _searchMatches[_activeMatchIndex].entryId
            : null;
        final matchedEntryIds = widget.isSearchOpen && _searchMatches.isNotEmpty
            ? _searchMatches.map((m) => m.entryId).toSet()
            : const <String>{};

        final effectiveAnchor = _bottomAnchored
            ? _anchorIndex.clamp(0, displayRows.length)
            : 0;
        final totalItemCount =
            displayRows.length +
            (error != null ? 1 : 0) +
            (state.isBusy ? 1 : 0);
        final bottomItemCount = totalItemCount - effectiveAnchor;
        final topPadding = widget.isSearchOpen ? 62.0 : 26.0;

        Widget buildRow(BuildContext context, int index) {
          Widget item;
          Key revealKey;
          var shouldReveal = true;
          String? revealEntryId;
          var isUserPrompt = false;
          if (index < displayRows.length) {
            final row = displayRows[index];
            switch (row) {
              case final _SingleEntryDisplayRow single:
                final entry = single.entry;
                isUserPrompt = entry is UserPromptEntry;
                item = _buildEntry(
                  state,
                  entries,
                  single.entryIndex,
                  entry,
                  state.workspacePath,
                  isSessionBusy: state.isBusy,
                  activeGoal: state.activeGoal,
                );
              case final _MergedGroupDisplayRow group:
                item = _buildMergedBranchGroupCard(
                  context,
                  state,
                  entries,
                  group,
                  state.workspacePath,
                );
            }
            final isActiveMatch =
                (activeMatchedEntryId != null &&
                    row.containsEntryId(activeMatchedEntryId)) ||
                (_quoteHighlightEntryId != null &&
                    row.containsEntryId(_quoteHighlightEntryId!));
            final isMatched =
                row.entryIds.any(matchedEntryIds.contains) ||
                (_quoteHighlightEntryId != null &&
                    row.containsEntryId(_quoteHighlightEntryId!));
            if (isMatched) {
              item = AnimatedContainer(
                duration: PolyglotMotion.fast(context),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: colors.accentPrimary.withValues(
                    alpha: isActiveMatch ? 0.08 : 0.03,
                  ),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: colors.accentPrimary.withValues(
                      alpha: isActiveMatch ? 0.65 : 0.25,
                    ),
                  ),
                ),
                child: item,
              );
              item = KeyedSubtree(
                key: _keyForEntry(row.primaryId),
                child: item,
              );
            }
            revealKey = ValueKey<String>('entry-${row.primaryId}');
            shouldReveal =
                index >= _knownUpToIndex &&
                !_revealedDynamicIds.contains(row.primaryId);
            revealEntryId = row.primaryId;
          } else if (state.isBusy && index == displayRows.length) {
            item = _StreamingIndicator(
              isConnecting: state.status == SessionStatus.connecting,
              isGoalRun:
                  _isActiveTurnGoalRun(entries) ||
                  state.activeGoal?.status == GoalStatus.active,
              activeGoal: state.activeGoal,
              recoveryNotice: state.recoveryNotice,
            );
            revealKey = const ValueKey<String>('__streaming__');
          } else {
            item = _ErrorBanner(
              error: error!,
              loginCommand:
                  widget.controller.profile.loginCommandHint ??
                  widget.controller.profile.command,
              showLogButton: widget.showLogButton,
              onSignIn: widget.onAuthenticateAgent,
              onOpenNetworkSettings: widget.onOpenNetworkSettings,
              onRetry: widget.onRetryConnect,
              onOpenLog: widget.onOpenLog,
              onCopyDiagnostics: widget.onCopyDiagnostics,
            );
            revealKey = const ValueKey<String>('__error__');
          }
          final activeController = widget.controller;
          final entryIdToMark = revealEntryId;
          final Widget rowChild = shouldReveal
              ? _EntryReveal(
                  key: revealKey,
                  onDisposed: entryIdToMark != null
                      ? () {
                          if (widget.controller == activeController) {
                            _revealedDynamicIds.add(entryIdToMark);
                            if (_revealedDynamicIds.length > 128) {
                              _knownUpToIndex = math.max(
                                _knownUpToIndex,
                                _buildDisplayRows(
                                  widget.controller.state.activeMainlineEntries,
                                ).length,
                              );
                              _revealedDynamicIds.clear();
                            }
                          }
                        }
                      : null,
                  child: item,
                )
              : item;
          final Widget selectionScopedRow;
          if (index < displayRows.length) {
            final row = displayRows[index];
            final firstEntryIdx = row.firstEntryIndex;
            final firstEntry = entries[firstEntryIdx];
            var turnIndex = 0;
            for (var i = 0; i <= firstEntryIdx; i++) {
              if (entries[i] is UserPromptEntry) turnIndex++;
            }
            selectionScopedRow = TranscriptEntrySelectionScope(
              key: ValueKey<String>('sel-${row.primaryId}'),
              rootDelegate: _selectionDelegate,
              meta: TranscriptEntrySelectionMeta(
                entryIndex: firstEntryIdx,
                entryId: firstEntry.id,
                turnIndex: turnIndex,
                agentId: switch (firstEntry) {
                  final AssistantMessageEntry m => m.agentId,
                  final ThoughtEntry t => t.agentId,
                  final ToolCallEntry tc => tc.agentId,
                  _ => null,
                },
                isAssistantMessage: firstEntry is AssistantMessageEntry,
              ),
              child: rowChild,
            );
          } else {
            selectionScopedRow = SelectionContainer.disabled(child: rowChild);
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 740),
              child: SizedBox(
                width: double.infinity,
                child: Padding(
                  padding: EdgeInsets.only(
                    top: (index > 0 && isUserPrompt) ? 10 : 0,
                    bottom: isUserPrompt ? 18 : 16,
                  ),
                  child: selectionScopedRow,
                ),
              ),
            ),
          );
        }

        final body = Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Listener(
                    onPointerSignal: _onPointerSignal,
                    onPointerPanZoomUpdate: _onPointerPanZoomUpdate,
                    child: NotificationListener<ScrollMetricsNotification>(
                      onNotification: _onScrollMetricsNotification,
                      child: NotificationListener<ScrollNotification>(
                        onNotification: _onScrollNotification,
                        child: TranscriptSelectionScope(
                          isUnified: true,
                          child: QuotableSelectionArea(
                            selectionContainerDelegate: _selectionDelegate,
                            suppressFloatingPill: state.isBusy,
                            onPointerDraggingChanged: (dragging) {
                              _isDraggingSelection = dragging;
                            },
                            onSelectionTextChanged: (selected) {
                              _activeUnifiedSelectedText = selected;
                              if (selected.isNotEmpty) {
                                final primary =
                                    _selectionDelegate.primarySelectedEntryMeta;
                                if (primary != null) {
                                  _selectedTextByEntryId[primary.entryId] =
                                      selected;
                                }
                              } else {
                                _selectedTextByEntryId.clear();
                              }
                            },
                            onQuoteSelection: (quoted) =>
                                _handleUnifiedQuoteSelection(
                                  state,
                                  entries,
                                  quoted,
                                ),
                            // Suppress Scrollable's internal
                            // `_ScrollableSelectionHandler` (which sorts sliver
                            // children via `_compareScreenOrder` and triggers
                            // flutter/flutter#143678). Each entry row registers
                            // explicitly into `_selectionDelegate` in logical
                            // `entryIndex` order via `TranscriptEntrySelectionScope`.
                            child: SelectionContainer.disabled(
                              child: CustomScrollView(
                                controller: _scrollController,
                                center: _bottomAnchored ? _centerKey : null,
                                anchor: _bottomAnchored ? 1.0 : 0.0,
                                scrollCacheExtent:
                                    const ScrollCacheExtent.pixels(600),
                                slivers: [
                                  if (state.hasMoreBefore ||
                                      state.loadingMoreBefore ||
                                      state.loadMoreError != null)
                                    SliverToBoxAdapter(
                                      child: Padding(
                                        padding: EdgeInsets.fromLTRB(
                                          32,
                                          topPadding,
                                          32,
                                          8,
                                        ),
                                        child: Center(
                                          child: _buildHistoryPaginationPill(
                                            context,
                                            state,
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (_bottomAnchored && effectiveAnchor > 0)
                                    SliverPadding(
                                      padding: EdgeInsets.fromLTRB(
                                        32,
                                        (state.hasMoreBefore ||
                                                state.loadingMoreBefore ||
                                                state.loadMoreError != null)
                                            ? 4
                                            : topPadding,
                                        32,
                                        0,
                                      ),
                                      sliver: SliverList.builder(
                                        itemCount: effectiveAnchor,
                                        itemBuilder: (context, revIdx) =>
                                            buildRow(
                                              context,
                                              effectiveAnchor - 1 - revIdx,
                                            ),
                                      ),
                                    ),
                                  SliverPadding(
                                    key: _bottomAnchored ? _centerKey : null,
                                    padding: EdgeInsets.fromLTRB(
                                      32,
                                      (_bottomAnchored && effectiveAnchor > 0)
                                          ? 0
                                          : topPadding,
                                      32,
                                      24,
                                    ),
                                    sliver: SliverList.builder(
                                      itemCount: bottomItemCount,
                                      itemBuilder: (context, offsetIdx) =>
                                          buildRow(
                                            context,
                                            effectiveAnchor + offsetIdx,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (widget.isSearchOpen)
                    Positioned(
                      top: 12,
                      right: 20,
                      child: TranscriptSearchBar(
                        controller: _searchController,
                        focusNode: _searchFocusNode,
                        query: _searchController.text,
                        matchCount: _searchMatches.length,
                        activeMatchIndex: _activeMatchIndex,
                        onQueryChanged: _onSearchQueryChanged,
                        onNext: _jumpToNextMatch,
                        onPrevious: _jumpToPreviousMatch,
                        onClose: () => widget.onCloseSearch?.call(),
                      ),
                    ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(32, 8, 32, 18),
              color: colors.bgCanvas,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 740),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AnimatedSize(
                        duration: PolyglotMotion.normal(context),
                        curve: PolyglotMotion.easeOut,
                        alignment: Alignment.bottomCenter,
                        child: state.pendingPermission != null
                            ? ApprovalBar(
                                pending: state.pendingPermission!,
                                workspacePath: state.workspacePath,
                                onSelectOption: (optionId) =>
                                    widget.controller.respondToPermission(
                                      PermissionSelected(optionId),
                                    ),
                                onCancel: () =>
                                    widget.controller.respondToPermission(
                                      const PermissionCancelled(),
                                    ),
                                onViewFullDiff: widget.onOpenDiffInReview,
                              )
                            : (state.pendingQuestion != null
                                  ? QuestionPromptCard(
                                      prompt: state.pendingQuestion!,
                                      onSubmit: (answers) => unawaited(
                                        widget.controller.submitQuestionAnswers(
                                          answers,
                                        ),
                                      ),
                                      onDismiss: () => widget.controller
                                          .dismissPendingQuestion(
                                            decline: false,
                                          ),
                                      onDecline: () => widget.controller
                                          .dismissPendingQuestion(
                                            decline: true,
                                          ),
                                    )
                                  : const SizedBox.shrink()),
                      ),
                      ComposerBar(
                        controller: widget.composerController,
                        focusNode: widget.composerFocusNode,
                        heroMode: false,
                        agentId: widget.controller.profile.id,
                        agentName: widget.controller.profile.name,
                        providerKind: widget.controller.profile.providerKind,
                        agentRegistry: widget.agentRegistry,
                        remoteAgents:
                            widget.remoteAgents ?? const <HubRemoteAgent>[],
                        isAgentReady: state.isConnected || state.error == null,
                        isBusy: state.isBusy,
                        workspacePath: state.workspacePath,
                        recentWorkspaces: widget.recentWorkspaces,
                        onSubmit: (text, attachments) => unawaited(
                          widget.controller.sendPrompt(
                            text,
                            attachments: attachments,
                            skillsRegistry: widget.skillsRegistry,
                          ),
                        ),
                        onStop: widget.controller.cancelTurn,
                        defaultBroadcastSingleRound:
                            widget.defaultBroadcastSingleRound,
                        defaultBranchReturnPolicy:
                            widget.defaultBranchReturnPolicy,
                        savedBroadcastTargets: widget.savedBroadcastTargets,
                        onSavedBroadcastTargetsChanged:
                            widget.onSavedBroadcastTargetsChanged,
                        requireBranchBypassConsent:
                            widget.requireBranchBypassConsent,
                        onDismissBranchBypassConsent:
                            widget.onDismissBranchBypassConsent,
                        pendingForkAnchor: _pendingForkAnchor,
                        onCancelFork: () =>
                            setState(() => _pendingForkAnchor = null),
                        onForkSubmit:
                            (
                              anchor,
                              prompt,
                              slots, {
                              required autoLand,
                              required returnPolicy,
                              attachments = const <ComposerAttachment>[],
                            }) => unawaited(
                              _executeInlineFork(
                                anchor: anchor,
                                prompt: prompt,
                                slots: slots,
                                autoLand: autoLand,
                                returnPolicy: returnPolicy,
                                attachments: attachments,
                              ),
                            ),
                        onBroadcast:
                            (
                              text,
                              slots, {
                              required autoLand,
                              required returnPolicy,
                              required singleRound,
                              attachments = const <ComposerAttachment>[],
                            }) => unawaited(
                              widget.controller.broadcastPrompt(
                                prompt: text,
                                targets: slots
                                    .take(kMaxBroadcastTargets)
                                    .map((s) => s.toBranchTargetSpec())
                                    .toList(growable: false),
                                autoLand: autoLand,
                                returnPolicy: returnPolicy,
                                maxRounds: returnPolicy.isDirectMode ? 1 : null,
                                attachments: attachments,
                              ),
                            ),
                        modelLabel: state.currentModelLabel,
                        modelConfigOption: state.modelConfigOption,
                        legacyModels: state.models,
                        onSelectModel: (id) =>
                            (widget.onSelectModel ??
                                    (v) => unawaited(
                                      widget.controller.selectModel(v),
                                    ))
                                .call(id),
                        onSwitchProviderModel: widget.onSwitchProviderModel,
                        onAddCustomAgent: widget.onAddCustomAgent,
                        thoughtLevelConfigOption:
                            state.thoughtLevelConfigOption,
                        onSelectThoughtLevel: (level) =>
                            (widget.onSelectThoughtLevel ??
                                    (v) => unawaited(
                                      widget.controller.selectThoughtLevel(v),
                                    ))
                                .call(level),
                        speedConfigOption: state.speedConfigOption,
                        isFastModeEnabled: state.isFastModeEnabled,
                        onToggleFastMode: (enabled) =>
                            (widget.onToggleFastMode ??
                                    (v) => unawaited(
                                      widget.controller.setFastMode(v),
                                    ))
                                .call(enabled),
                        modeLabel: state.currentModeLabel,
                        currentModeId: state.currentModeId,
                        availableModes: state.availableModes,
                        onSelectMode: (modeId) =>
                            (widget.onSelectMode ??
                                    (v) => unawaited(
                                      widget.controller.selectMode(v),
                                    ))
                                .call(modeId),
                        collaborationModeConfigOption:
                            state.collaborationModeConfigOption,
                        isCollaborationPlanEnabled:
                            state.isCollaborationPlanEnabled,
                        onToggleCollaborationPlan: (enabled) =>
                            (widget.onToggleCollaborationPlan ??
                                    (v) => unawaited(
                                      widget.controller
                                          .setCollaborationPlanMode(v),
                                    ))
                                .call(enabled),
                        availableCommands: widget.controller.isRemoteMirror
                            ? (widget.remoteCommands ??
                                  const <AvailableCommand>[])
                            : state.availableCommands,
                        hubSkills: widget.controller.isRemoteMirror
                            ? (widget.remoteSkills ?? const <PolyglotSkill>[])
                            : (widget.skillsRegistry?.skills ?? const []),
                        availableSessions: widget.availableSessions,
                        existingSessionIds: widget.existingSessionIds,
                        attachmentInbox: _effectiveAttachmentInbox,
                        shellAssistant: widget.shellAssistant,
                        remoteShellTargetLabel: widget.controller.isRemoteMirror
                            ? widget.remoteShellTargetLabel
                            : null,
                        inputHistory: widget.inputHistory,
                        onRunShellCommand: (cmd, {required sharedWithAgent}) =>
                            unawaited(
                              widget.controller.runLocalShellCommand(
                                cmd,
                                sharedWithAgent: sharedWithAgent,
                              ),
                            ),
                        onUniversalCommand: widget.onUniversalCommand,
                        droppedFilesStream: widget.droppedFilesStream,
                        onUploadRemoteFile: widget.controller.isRemoteMirror
                            ? widget.onUploadRemoteFile
                            : null,
                        onAbortRemoteFileTransfer:
                            widget.controller.isRemoteMirror
                            ? widget.onAbortRemoteFileTransfer
                            : null,
                        activeGoal: state.activeGoal,
                        onControlGoal: (action) =>
                            unawaited(widget.controller.controlGoal(action)),
                        contextUsed: state.usage.contextUsed,
                        contextSize: state.usage.contextSize,
                        contextEffectiveLimit:
                            state.usage.effectiveCompactLimit,
                        contextUsagePendingRefresh:
                            state.usage.contextUsagePendingRefresh,
                        showContextMeter: !widget.showTelemetryStatusBar,
                        onOpenUsage: widget.onOpenUsage,
                        hasPendingPermission: pending != null,
                        hasPendingQuestion: state.pendingQuestion != null,
                        queuedPrompts: state.queuedPrompts,
                        isQueuePaused: state.isQueuePaused,
                        queuePauseReason: state.queuePauseReason,
                        steerPhase: state.steerPhase,
                        steerBuffer: state.steerBuffer,
                        backgroundTasks: state.activeBackgroundTasks,
                        busySubmitBehavior: widget.busySubmitBehavior,
                        supportsNativeSteer:
                            widget.controller.supportsNativeSteer,
                        onQueuePrompt: (text, attachments, wfMode) =>
                            widget.controller.enqueuePrompt(
                              text,
                              attachments: attachments,
                              workflowModeName: wfMode,
                              skillsRegistry: widget.skillsRegistry,
                            ),
                        onInstantSend: (text, attachments) => unawaited(
                          widget.controller.instantSendPrompt(
                            text,
                            attachments: attachments,
                            skillsRegistry: widget.skillsRegistry,
                          ),
                        ),
                        onForceInterruptSteer: () =>
                            unawaited(widget.controller.forceInterruptSteer()),
                        onRemoveQueuedPrompt:
                            widget.controller.removeQueuedPrompt,
                        onClearQueuedPrompts:
                            widget.controller.clearQueuedPrompts,
                        onPauseQueue: widget.controller.pauseQueue,
                        onResumeQueue: () => unawaited(
                          widget.controller.resumeQueue(
                            skillsRegistry: widget.skillsRegistry,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );

        if (pending == null) return body;

        void allowOnce() {
          if (widget.composerController.text.trim().isNotEmpty) return;
          final allow = pending.request.primaryAllowOption;
          if (allow != null) {
            widget.controller.respondToPermission(
              PermissionSelected(allow.optionId),
            );
          }
        }

        void allowAlways() {
          final allow =
              pending.request.primaryAllowAlwaysOption ??
              pending.request.primaryAllowOption;
          if (allow != null) {
            widget.controller.respondToPermission(
              PermissionSelected(allow.optionId),
            );
          }
        }

        return CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.enter): allowOnce,
            const SingleActivator(LogicalKeyboardKey.numpadEnter): allowOnce,
            SingleActivator(
              LogicalKeyboardKey.enter,
              meta: isMac,
              control: !isMac,
            ): allowAlways,
            SingleActivator(
              LogicalKeyboardKey.numpadEnter,
              meta: isMac,
              control: !isMac,
            ): allowAlways,
            const SingleActivator(LogicalKeyboardKey.escape): () {
              final reject = pending.request.primaryRejectOption;
              if (reject != null) {
                widget.controller.respondToPermission(
                  PermissionSelected(reject.optionId),
                );
              } else {
                widget.controller.respondToPermission(
                  const PermissionCancelled(),
                );
              }
            },
          },
          child: body,
        );
      },
    );
  }

  String? _resolvePromptDeviceOrigin(
    List<TranscriptEntry> entries,
    UserPromptEntry prompt,
  ) {
    final hostName = widget.hostDeviceName?.trim() ?? '';
    final distinct = <String>{};
    var hasExplicitForeignSender = false;
    for (final entry in entries) {
      if (entry is! UserPromptEntry) continue;
      final raw = entry.senderDeviceName?.trim() ?? '';
      final effective = raw.isNotEmpty ? raw : hostName;
      if (effective.isNotEmpty) {
        distinct.add(effective);
      }
      if (raw.isNotEmpty && hostName.isNotEmpty && raw != hostName) {
        hasExplicitForeignSender = true;
      }
    }
    if (distinct.length <= 1 && !hasExplicitForeignSender) {
      return null;
    }
    final promptDevice = prompt.senderDeviceName?.trim() ?? '';
    if (promptDevice.isNotEmpty) return promptDevice;
    return hostName.isNotEmpty ? hostName : null;
  }

  Widget _buildEntry(
    SessionSnapshot state,
    List<TranscriptEntry> entries,
    int index,
    TranscriptEntry entry,
    String workspacePath, {
    required bool isSessionBusy,
    GoalSnapshot? activeGoal,
  }) => switch (entry) {
    final UserPromptEntry prompt => _buildUserPromptWithBranches(
      state,
      entries,
      prompt,
      workspacePath,
    ),
    final ProviderHandoffEntry handoff => _ProviderHandoffDivider(
      entry: handoff,
    ),
    final CompactionEntry compaction => _CompactionBoundaryDivider(
      key: ValueKey<String>(compaction.id),
      entry: compaction,
    ),
    final LocalShellEntry shell => _LocalShellCard(
      key: ValueKey<String>(shell.id),
      entry: shell,
      onCancel: shell.isRunning
          ? () => widget.controller.cancelLocalShellCommand(shell.id)
          : null,
      onQuoteOutput: (quoted) {
        final trimmed = quoted.trim();
        if (trimmed.isEmpty) return;
        _effectiveAttachmentInbox.enqueue(
          ComposerAttachment.quote(
            id: 'quote-${DateTime.now().microsecondsSinceEpoch}-${++_quoteAttachmentCounter}',
            sourceSessionId: state.id,
            sourceEntryId: shell.id,
            quotedText: trimmed,
          ),
        );
      },
    ),
    final ThoughtEntry thought => PolyglotThoughtRow(
      key: ValueKey<String>(thought.id),
      entry: thought,
      workspacePath: workspacePath,
      onOpenFileLink: widget.onOpenFileLink,
      onOpenImage: (urlOrPath) => _openImageTarget(
        urlOrPath,
        workspacePath: workspacePath,
        onOpenFileLink: widget.onOpenFileLink,
        onOpenImageLightbox: widget.onOpenImageLightbox,
      ),
      remoteFileLoader: widget.remoteFileLoader,
      initialExpanded: _expandedEntryIds.contains(thought.id),
      onExpandedChanged: (expanded) {
        if (expanded) {
          _expandedEntryIds.add(thought.id);
        } else {
          _expandedEntryIds.remove(thought.id);
        }
      },
    ),
    final AssistantMessageEntry message => _buildAssistantMessage(
      state,
      entries,
      index,
      message,
      workspacePath,
      isSessionBusy: isSessionBusy,
      activeGoal: activeGoal,
    ),
    final ToolCallEntry tool => ToolCallRow(
      key: ValueKey<String>(tool.id),
      entry: tool,
      workspacePath: workspacePath,
      initialExpanded: _expandedEntryIds.contains(tool.id),
      onExpandedChanged: (expanded) {
        if (expanded) {
          _expandedEntryIds.add(tool.id);
        } else {
          _expandedEntryIds.remove(tool.id);
        }
      },
      onOpenDiffInReview: widget.onOpenDiffInReview,
      onOpenTurnGraph: widget.onOpenTurnGraph,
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
  };

  void _startInlineForkFromPrompt(
    List<TranscriptEntry> entries,
    UserPromptEntry prompt,
  ) {
    var turnNumber = 0;
    for (final e in entries) {
      if (e is UserPromptEntry) {
        turnNumber++;
        if (e.id == prompt.id) break;
      }
    }
    final flat = prompt.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    final preview = flat.length <= 72 ? flat : '${flat.substring(0, 72)}…';
    setState(() {
      _pendingForkAnchor = ComposerForkAnchor(
        entryId: prompt.id,
        turnNumber: math.max(1, turnNumber),
        preview: preview,
      );
    });
    widget.composerFocusNode.requestFocus();
  }

  Future<void> _executeInlineFork({
    required ComposerForkAnchor anchor,
    required String? prompt,
    required List<BroadcastTargetSlot> slots,
    required bool autoLand,
    required BranchReturnPolicy returnPolicy,
    required List<ComposerAttachment> attachments,
  }) async {
    final specs = slots
        .take(kMaxBroadcastTargets)
        .map((s) => s.toBranchTargetSpec())
        .toList(growable: false);
    if (specs.isEmpty) return;

    final trimmedPrompt = prompt?.trim() ?? '';
    if (trimmedPrompt.isEmpty && attachments.isEmpty) {
      for (final spec in specs) {
        await widget.controller.forkBranch(
          anchorEntryId: anchor.entryId,
          agentProfileId: spec.agentProfileId,
          title: spec.title,
          configOverrides: spec.configOverrides,
          autoLand: autoLand,
          returnPolicy: returnPolicy,
        );
      }
      return;
    }

    if (specs.length == 1 && attachments.isEmpty) {
      final only = specs.single;
      await widget.controller.forkBranch(
        anchorEntryId: anchor.entryId,
        agentProfileId: only.agentProfileId,
        prompt: trimmedPrompt,
        title: only.title,
        configOverrides: only.configOverrides,
        autoLand: autoLand,
        returnPolicy: returnPolicy,
      );
      return;
    }

    await widget.controller.broadcastPrompt(
      prompt: trimmedPrompt,
      targets: specs,
      anchorEntryId: anchor.entryId,
      autoLand: autoLand,
      returnPolicy: returnPolicy,
      attachments: attachments,
    );
  }

  Future<void> _resetMainlineFromPromptCard(UserPromptEntry prompt) async {
    final confirmed = await ResetMainlineConfirmDialog.show(
      context,
      isUserPromptRewind: true,
    );
    if (!confirmed || !mounted) return;
    final outcome = await widget.controller.resetMainline(
      prompt.id,
      includeAnchor: true,
    );
    if (!mounted || outcome == null || outcome.noOp) return;
    if (_pendingForkAnchor?.entryId == prompt.id) {
      setState(() => _pendingForkAnchor = null);
    }
    widget.composerController.value = TextEditingValue(
      text: prompt.text,
      selection: TextSelection.collapsed(offset: prompt.text.length),
    );
    widget.composerFocusNode.requestFocus();
  }

  Widget _buildUserPromptWithBranches(
    SessionSnapshot state,
    List<TranscriptEntry> entries,
    UserPromptEntry prompt,
    String workspacePath,
  ) {
    final promptIdx = entries.indexWhere((e) => e.id == prompt.id);
    // Hide Reset button completely on Turn 1 (first active UserPromptEntry #16).
    final canResetFromPrompt =
        promptIdx > 0 &&
        entries.take(promptIdx).any((e) => e is UserPromptEntry);
    var turnIndex = 0;
    for (
      var i = 0;
      i <= (promptIdx >= 0 ? promptIdx : entries.length - 1);
      i++
    ) {
      if (entries[i] is UserPromptEntry) turnIndex++;
    }

    final card = _UserPromptCard(
      entry: prompt,
      workspacePath: workspacePath,
      currentSessionId: state.id,
      deviceOriginLabel: _resolvePromptDeviceOrigin(entries, prompt),
      showImageThumbnails: widget.showImageThumbnails,
      onOpenFileLink: widget.onOpenFileLink,
      onOpenImageLightbox: widget.onOpenImageLightbox,
      remoteFileLoader: widget.remoteFileLoader,
      onJumpToEntry: _jumpToQuotedEntry,
      onOpenSession: widget.onOpenSession,
      existingSessionIds: widget.existingSessionIds,
      onForkFromPrompt: () => _startInlineForkFromPrompt(entries, prompt),
      onResetMainlineHere: canResetFromPrompt
          ? () => unawaited(_resetMainlineFromPromptCard(prompt))
          : null,
    );
    final attachedBranches = state.sideBranches
        .where(
          (b) =>
              b.anchorEntryId == prompt.id &&
              b.status != SideBranchStatus.detached,
        )
        .toList(growable: false);
    if (attachedBranches.isEmpty) return card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        card,
        AnchorSideBranchesStrip(
          anchorEntryId: prompt.id,
          branches: attachedBranches,
          allEntries: state.entries,
          workspacePath: workspacePath,
          agentRegistry: widget.agentRegistry,
          onAdopt: (branchId, {required switchAdopted}) async {
            await widget.controller.landBranch(
              branchId: branchId,
              switchAdopted: switchAdopted,
            );
          },
          onLandSelected: (branchIds) async {
            await widget.controller.landBranches(
              branchIds: branchIds,
              switchAdopted: false,
            );
          },
          onPrune: (branchId) =>
              unawaited(widget.controller.pruneBranch(branchId: branchId)),
          onRestore: (branchId) =>
              unawaited(widget.controller.restoreBranch(branchId: branchId)),
          onCancel: (branchId) =>
              unawaited(widget.controller.cancelBranch(branchId: branchId)),
          onPeerPeek: (branchId) =>
              widget.controller.peekBranch(branchId: branchId),
          onSendFollowup: (branchId, text) => unawaited(
            widget.controller.sendBranchPrompt(
              branchId: branchId,
              prompt: text,
            ),
          ),
          onOpenInTurnGraph: widget.onOpenTurnGraph,
          onQuoteBranchEntry: (msg, text) => _enqueueTurnQuote(
            message: msg,
            quotedText: text,
            turnIndex: turnIndex,
          ),
          onOpenFileLink: widget.onOpenFileLink,
          onOpenImage: (urlOrPath) => _openImageTarget(
            urlOrPath,
            workspacePath: workspacePath,
            onOpenFileLink: widget.onOpenFileLink,
            onOpenImageLightbox: widget.onOpenImageLightbox,
          ),
          onOpenDiffInReview: widget.onOpenDiffInReview,
          remoteFileLoader: widget.remoteFileLoader,
        ),
      ],
    );
  }

  String _resolveAgentName(String? agentId) {
    if (agentId == null || agentId.isEmpty) return 'agent';
    return widget.agentRegistry?.adapterById(agentId)?.name ??
        widget.agentRegistry?.profiles
            .where((p) => p.id == agentId)
            .firstOrNull
            ?.name ??
        switch (agentId) {
          'codex' => 'Codex',
          'grok' => 'Grok',
          'agy' => 'Antigravity',
          _ => agentId,
        };
  }

  String _resolveMergedParticipantName(
    SessionSnapshot state,
    AssistantMessageEntry msg,
  ) {
    final modelLabel = msg.modelLabel?.trim();
    if (modelLabel != null && modelLabel.isNotEmpty) return modelLabel;
    final bid = msg.summaryOfBranchId;
    final branchTitle = bid != null
        ? state.sideBranches
              .where((b) => b.branchId == bid)
              .firstOrNull
              ?.title
              ?.trim()
        : null;
    if (branchTitle != null && branchTitle.isNotEmpty) return branchTitle;
    return _resolveAgentName(msg.agentId);
  }

  /// Aerospace converged mainline merge group container for 2+ consecutive
  /// active mainline replies sharing one `mergeGroupId` (ADR 0007 v2 `#1`, `#4`).
  Widget _buildMergedBranchGroupCard(
    BuildContext context,
    SessionSnapshot state,
    List<TranscriptEntry> entries,
    _MergedGroupDisplayRow group,
    String workspacePath,
  ) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final messages = group.messages;

    var turnIndex = 0;
    for (var i = 0; i <= group.firstEntryIndex; i++) {
      if (entries[i] is UserPromptEntry) turnIndex++;
    }

    final names = messages
        .map((m) => _resolveMergedParticipantName(state, m))
        .join(' + ');
    final firstLandedBy = messages.first.landedBy;
    final uniformLandedBy =
        firstLandedBy != null &&
            messages.every((m) => m.landedBy == firstLandedBy)
        ? firstLandedBy
        : null;

    Widget buildModelPanel(AssistantMessageEntry msg) {
      final participantName = _resolveMergedParticipantName(state, msg);
      final agentName = _resolveAgentName(msg.agentId);
      final cleanText = GoalPromptFormat.stripHtmlComments(msg.text).trim();
      final sourceBranchId = msg.summaryOfBranchId;

      return Container(
        key: ValueKey<String>('merged-group-panel-${msg.id}'),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: colors.bgElevated,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: colors.borderSubtle.withValues(alpha: 0.65),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SelectionContainer.disabled(
              child: Row(
                children: [
                  if (msg.agentId != null && msg.agentId!.isNotEmpty) ...[
                    ProviderIcon.forAgentId(
                      msg.agentId!,
                      size: 12.5,
                      branded: true,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      participantName == agentName
                          ? participantName
                          : '$agentName · $participantName',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 11.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (sourceBranchId != null &&
                      sourceBranchId.isNotEmpty &&
                      widget.onOpenTurnGraph != null) ...[
                    const SizedBox(width: 6),
                    PolyglotChip(
                      key: ValueKey<String>(
                        'merged-group-inspect-$sourceBranchId',
                      ),
                      onTap: () =>
                          widget.onOpenTurnGraph!(state.id, sourceBranchId),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6.5,
                        vertical: 2,
                      ),
                      borderRadius: 5,
                      backgroundColor: colors.bgSubtle,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            l10n.branchMergedInspectSource,
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 10,
                              weight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(width: 3),
                          Icon(
                            Icons.north_east_rounded,
                            size: 10,
                            color: colors.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (msg.landedTrace.isNotEmpty) ...[
              LandedTraceView(
                key: ValueKey<String>('landed-trace-${msg.id}'),
                entries: msg.landedTrace,
                workspacePath: workspacePath,
                expandedThoughtIds: _expandedEntryIds,
                expandedToolIds: _expandedEntryIds,
                keyPrefix: 'merged-landed-trace-${msg.id}',
                sourceBranchId: sourceBranchId,
                initialExpanded: cleanText.isEmpty,
                onOpenInTurnGraph: widget.onOpenTurnGraph,
                onOpenFileLink: widget.onOpenFileLink,
                onOpenImage: (urlOrPath) => _openImageTarget(
                  urlOrPath,
                  workspacePath: workspacePath,
                  onOpenFileLink: widget.onOpenFileLink,
                  onOpenImageLightbox: widget.onOpenImageLightbox,
                ),
                onOpenDiffInReview: widget.onOpenDiffInReview,
                remoteFileLoader: widget.remoteFileLoader,
              ),
              if (cleanText.isNotEmpty) const SizedBox(height: 4),
            ],
            if (cleanText.isNotEmpty || msg.landedTrace.isEmpty)
              _MemoizedMarkdownBody(
                key: ValueKey<String>('merged-md-${msg.id}'),
                data: msg.text,
                isStreaming: msg.isStreaming,
                workspacePath: workspacePath,
                onOpenFileLink: widget.onOpenFileLink,
                remoteFileLoader: widget.remoteFileLoader,
                onOpenImage: (urlOrPath) => _openImageTarget(
                  urlOrPath,
                  workspacePath: workspacePath,
                  onOpenFileLink: widget.onOpenFileLink,
                  onOpenImageLightbox: widget.onOpenImageLightbox,
                ),
                onQuoteSelection: (quoted) => _enqueueTurnQuote(
                  message: msg,
                  quotedText: quoted,
                  turnIndex: turnIndex,
                ),
                onSelectionTextChanged: (selected) {
                  if (selected.isEmpty) {
                    _selectedTextByEntryId.remove(msg.id);
                  } else {
                    _selectedTextByEntryId[msg.id] = selected;
                  }
                },
              ),
            TurnStatsFooter(
              key: ValueKey<String>('merged-stats-${msg.id}'),
              usage: msg.turnUsage,
              durationMs: msg.turnDurationMs,
              modelLabel: msg.modelLabel,
              compact: true,
              hasCopyableText: cleanText.isNotEmpty,
              buildCopyText: () => cleanText,
              onQuoteTurn: cleanText.isNotEmpty
                  ? () {
                      final activeSel = _selectedTextByEntryId[msg.id]?.trim();
                      final text = (activeSel != null && activeSel.isNotEmpty)
                          ? activeSel
                          : cleanText;
                      _enqueueTurnQuote(
                        message: msg,
                        quotedText: text,
                        turnIndex: turnIndex,
                      );
                    }
                  : null,
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final canSideBySide = constraints.maxWidth >= 540;
        final sideBySide =
            canSideBySide &&
            (_mergedGroupSideBySide[group.mergeGroupId] ?? true);

        final panelWidgets = <Widget>[
          if (sideBySide)
            for (var i = 0; i < messages.length; i += 2) ...[
              if (i > 0) const SizedBox(height: 8),
              if (i + 1 < messages.length)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: buildModelPanel(messages[i])),
                    const SizedBox(width: 8),
                    Expanded(child: buildModelPanel(messages[i + 1])),
                  ],
                )
              else
                buildModelPanel(messages[i]),
            ]
          else
            for (var i = 0; i < messages.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              buildModelPanel(messages[i]),
            ],
        ];

        return Container(
          key: ValueKey<String>('merged-group-${group.mergeGroupId}'),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: colors.statusOk.withValues(alpha: isDark ? 0.34 : 0.28),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 2.5,
                child: ColoredBox(color: colors.statusOk),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(13, 10, 11, 11),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SelectionContainer.disabled(
                      child: Row(
                        children: [
                          ForkBranchGlyph(color: colors.statusOk, size: 13),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              l10n.branchMergedGroupTitle(names),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 12,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (uniformLandedBy == BranchLandedBy.auto) ...[
                            const SizedBox(width: 6),
                            SettingsStatusBadge(
                              label: l10n.branchStripAutoLanded,
                              tone: SettingsTone.accent,
                            ),
                          ] else if (uniformLandedBy ==
                              BranchLandedBy.agent) ...[
                            const SizedBox(width: 6),
                            SettingsStatusBadge(
                              label: l10n.branchStripReturnedByAgent,
                              tone: SettingsTone.success,
                              icon: PolyglotIcons.check,
                            ),
                          ],
                          if (canSideBySide) ...[
                            const SizedBox(width: 8),
                            SettingsSegmentedControl<bool>(
                              key: ValueKey<String>(
                                'merged-group-view-toggle-${group.mergeGroupId}',
                              ),
                              value: sideBySide,
                              onElevatedSurface: false,
                              items: [
                                (true, l10n.branchMergedViewSideBySide),
                                (false, l10n.branchMergedViewStacked),
                              ],
                              onChanged: (next) => setState(
                                () =>
                                    _mergedGroupSideBySide[group.mergeGroupId] =
                                        next,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 9),
                    ...panelWidgets,
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Shows a quiet provider + model tag ONLY when this turn's model/provider
  /// differs from the previous assistant turn (zero noise on single-model threads).
  Widget _buildAssistantMessage(
    SessionSnapshot state,
    List<TranscriptEntry> entries,
    int index,
    AssistantMessageEntry message,
    String workspacePath, {
    required bool isSessionBusy,
    GoalSnapshot? activeGoal,
  }) {
    String? prevAgentId;
    String? prevModelId;
    for (var i = index - 1; i >= 0; i--) {
      final prior = entries[i];
      if (prior is AssistantMessageEntry) {
        prevAgentId = prior.agentId;
        prevModelId = prior.modelId;
        break;
      }
    }

    final changedFromPrev =
        prevAgentId != null &&
        (prevAgentId != message.agentId ||
            (prevModelId != null &&
                message.modelId != null &&
                prevModelId != message.modelId));

    // In a multi-provider / multi-model relay thread, also label the initial
    // assistant turn so every participating provider's contribution is clear
    // (single-model threads remain completely headerless). Uses snapshot-level
    // Expando memoization so index 0/1 never rescans 10k entries on scroll.
    final isFirstInMultiModelThread =
        prevAgentId == null && state.isMultiModelThread;

    var hasLaterAssistantInTurn = false;
    var hasNextTurn = false;
    for (var i = index + 1; i < entries.length; i++) {
      final next = entries[i];
      if (next is UserPromptEntry ||
          next is ProviderHandoffEntry ||
          next is CompactionEntry) {
        hasNextTurn = true;
        break;
      }
      if (next is AssistantMessageEntry) {
        hasLaterAssistantInTurn = true;
        break;
      }
    }
    final isLastAssistantInTurn =
        !hasLaterAssistantInTurn && (hasNextTurn || !isSessionBusy);
    final hasTurnMetrics =
        message.turnUsage != null ||
        (message.turnDurationMs != null && message.turnDurationMs! > 0);
    final showTurnFooter =
        !message.isStreaming && (isLastAssistantInTurn || hasTurnMetrics);

    final showProviderHeader =
        (changedFromPrev || isFirstInMultiModelThread) &&
        message.agentId != null;

    final detectedOutcome = message.isStreaming
        ? null
        : GoalPromptFormat.detectOutcome(message.text);
    final goalOutcome =
        detectedOutcome ??
        (!message.isStreaming &&
                isLastAssistantInTurn &&
                !hasNextTurn &&
                !isSessionBusy &&
                activeGoal?.status == GoalStatus.complete &&
                _isActiveTurnGoalRun(entries)
            ? GoalOutcome.completed
            : null);
    var turnIndex = 0;
    for (var i = 0; i <= index; i++) {
      if (entries[i] is UserPromptEntry) turnIndex++;
    }
    final md = _MemoizedMarkdownBody(
      key: ValueKey<String>(message.id),
      data: message.text,
      isStreaming: message.isStreaming,
      workspacePath: workspacePath,
      onOpenFileLink: widget.onOpenFileLink,
      remoteFileLoader: widget.remoteFileLoader,
      onOpenImage: (urlOrPath) => _openImageTarget(
        urlOrPath,
        workspacePath: workspacePath,
        onOpenFileLink: widget.onOpenFileLink,
        onOpenImageLightbox: widget.onOpenImageLightbox,
      ),
      onQuoteSelection: (quoted) => _enqueueTurnQuote(
        message: message,
        quotedText: quoted,
        turnIndex: turnIndex,
      ),
      onSelectionTextChanged: (selected) {
        if (selected.isEmpty) {
          _selectedTextByEntryId.remove(message.id);
        } else {
          _selectedTextByEntryId[message.id] = selected;
        }
      },
    );
    final footer = showTurnFooter
        ? TurnStatsFooter(
            usage: message.turnUsage,
            durationMs: message.turnDurationMs,
            modelLabel: showProviderHeader ? null : message.modelLabel,
            hasCopyableText: message.text.trim().isNotEmpty,
            buildCopyText: () => _collectTurnAssistantText(
              widget.controller.state.activeMainlineEntries,
              index,
            ),
            onQuoteTurn: message.text.trim().isNotEmpty
                ? () {
                    final activeSel = _selectedTextByEntryId[message.id]
                        ?.trim();
                    final text = (activeSel != null && activeSel.isNotEmpty)
                        ? activeSel
                        : _collectTurnAssistantText(
                            widget.controller.state.activeMainlineEntries,
                            index,
                          );
                    _enqueueTurnQuote(
                      message: message,
                      quotedText: text,
                      turnIndex: turnIndex,
                    );
                  }
                : null,
          )
        : null;
    final landedBranchId = message.summaryOfBranchId;
    final provenanceChip = landedBranchId != null
        ? _buildLandedBranchProvenance(
            context,
            state,
            message,
            branchId: landedBranchId,
          )
        : null;
    final hasLandedTrace = message.landedTrace.isNotEmpty;
    final hasMarkdownBody = message.text.trim().isNotEmpty || !hasLandedTrace;
    final landedTraceWidget = hasLandedTrace
        ? LandedTraceView(
            key: ValueKey<String>('landed-trace-${message.id}'),
            entries: message.landedTrace,
            workspacePath: workspacePath,
            expandedThoughtIds: _expandedEntryIds,
            expandedToolIds: _expandedEntryIds,
            keyPrefix: 'landed-trace-${message.id}',
            sourceBranchId: landedBranchId,
            initialExpanded: message.text.trim().isEmpty,
            onOpenInTurnGraph: widget.onOpenTurnGraph,
            onOpenFileLink: widget.onOpenFileLink,
            onOpenImage: (urlOrPath) => _openImageTarget(
              urlOrPath,
              workspacePath: workspacePath,
              onOpenFileLink: widget.onOpenFileLink,
              onOpenImageLightbox: widget.onOpenImageLightbox,
            ),
            onOpenDiffInReview: widget.onOpenDiffInReview,
            remoteFileLoader: widget.remoteFileLoader,
          )
        : null;

    final body =
        (provenanceChip == null &&
            landedTraceWidget == null &&
            goalOutcome == null &&
            footer == null)
        ? md
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (provenanceChip != null) ...[
                SelectionContainer.disabled(child: provenanceChip),
                const SizedBox(height: 6),
              ],
              if (landedTraceWidget != null) ...[
                landedTraceWidget,
                if (hasMarkdownBody) const SizedBox(height: 4),
              ],
              if (hasMarkdownBody) md,
              if (goalOutcome != null) ...[
                const SizedBox(height: 10),
                SelectionContainer.disabled(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _GoalOutcomePill(outcome: goalOutcome),
                  ),
                ),
              ],
              ?footer,
            ],
          );
    if (!showProviderHeader) {
      return body;
    }

    final colors = context.colors;
    final providerName =
        widget.agentRegistry?.adapterById(message.agentId!)?.name ??
        switch (message.agentId) {
          'codex' => 'Codex',
          'grok' => 'Grok',
          'agy' => 'Antigravity',
          _ => message.agentId!,
        };
    final modelText = message.modelLabel;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SelectionContainer.disabled(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 7),
            child: Row(
              children: [
                ProviderIcon.forAgentId(
                  message.agentId!,
                  size: 12.5,
                  branded: true,
                ),
                const SizedBox(width: 6),
                Flexible(
                  flex: 1,
                  child: Text(
                    providerName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      colors.textSecondary,
                      size: 11.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                if (modelText != null && modelText.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    flex: 2,
                    child: Text(
                      '· $modelText',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.mono(
                        colors.textMuted,
                        size: 10.5,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        body,
      ],
    );
  }

  Widget _buildLandedBranchProvenance(
    BuildContext context,
    SessionSnapshot state,
    AssistantMessageEntry message, {
    required String branchId,
  }) {
    final colors = context.colors;
    final l10n = context.l10n;
    final branch = state.sideBranches
        .where((b) => b.branchId == branchId)
        .firstOrNull;
    final agentId = branch?.agentProfileId ?? message.agentId;
    final agentName = agentId != null
        ? (widget.agentRegistry?.adapterById(agentId)?.name ??
              widget.agentRegistry?.profiles
                  .where((p) => p.id == agentId)
                  .firstOrNull
                  ?.name ??
              switch (agentId) {
                'codex' => 'Codex',
                'grok' => 'Grok',
                'agy' => 'Antigravity',
                _ => agentId,
              })
        : null;
    final rawTitle = branch?.title?.trim();
    final branchLabel = (rawTitle != null && rawTitle.isNotEmpty)
        ? (agentName != null && rawTitle != agentName
              ? '$agentName · $rawTitle'
              : rawTitle)
        : (agentName ?? branchId);
    final landedBy = message.landedBy ?? branch?.landedBy;

    return Wrap(
      key: ValueKey<String>('mainline-provenance-$branchId'),
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.65),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ForkBranchGlyph(color: colors.accentPrimary, size: 11.5),
              if (agentId != null) ...[
                const SizedBox(width: 5),
                ProviderIcon.forAgentId(agentId, size: 11.5, branded: true),
              ],
              const SizedBox(width: 5),
              Text(
                l10n.branchProvenanceLandedFrom(branchLabel),
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 11,
                  weight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
        if (landedBy == BranchLandedBy.agent)
          SettingsStatusBadge(
            label: l10n.branchStripReturnedByAgent,
            tone: SettingsTone.success,
            icon: PolyglotIcons.check,
          )
        else if (landedBy == BranchLandedBy.auto)
          SettingsStatusBadge(
            label: l10n.branchStripAutoLanded,
            tone: SettingsTone.accent,
          ),
        if (widget.onOpenTurnGraph != null)
          PolyglotChip(
            key: ValueKey<String>('mainline-provenance-inspect-$branchId'),
            onTap: () => widget.onOpenTurnGraph!(state.id, branchId),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
            borderRadius: 6,
            backgroundColor: colors.bgAccentSubtle,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.branchMergedInspectSource,
                  style: PolyglotTypography.uiLabel(
                    colors.accentPrimary,
                    size: 10.5,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 3),
                Icon(
                  Icons.north_east_rounded,
                  size: 10.5,
                  color: colors.accentPrimary,
                ),
              ],
            ),
          ),
      ],
    );
  }

  String _collectTurnAssistantText(
    List<TranscriptEntry> entries,
    int endIndex,
  ) {
    var start = endIndex;
    for (var i = endIndex - 1; i >= 0; i--) {
      final e = entries[i];
      if (e is UserPromptEntry ||
          e is ProviderHandoffEntry ||
          e is CompactionEntry) {
        break;
      }
      if (e is AssistantMessageEntry &&
          (e.turnUsage != null ||
              (e.turnDurationMs != null && e.turnDurationMs! > 0))) {
        break;
      }
      start = i;
    }
    final parts = <String>[];
    for (var i = start; i <= endIndex; i++) {
      final e = entries[i];
      if (e is AssistantMessageEntry) {
        final cleaned = GoalPromptFormat.stripHtmlComments(e.text).trim();
        if (cleaned.isNotEmpty) {
          parts.add(cleaned);
        }
      }
    }
    return parts.join('\n\n');
  }

  bool _isActiveTurnGoalRun(List<TranscriptEntry> entries) {
    for (var i = entries.length - 1; i >= 0; i--) {
      final entry = entries[i];
      if (entry is UserPromptEntry) {
        return GoalPromptFormat.parseGoalTask(entry.text) != null;
      }
    }
    return false;
  }
}

sealed class _TranscriptDisplayRow {
  const _TranscriptDisplayRow();

  String get primaryId;
  int get firstEntryIndex;
  Iterable<String> get entryIds;
  bool containsEntryId(String id);
}

final class _SingleEntryDisplayRow extends _TranscriptDisplayRow {
  const _SingleEntryDisplayRow({required this.entry, required this.entryIndex});

  final TranscriptEntry entry;
  final int entryIndex;

  @override
  String get primaryId => entry.id;

  @override
  int get firstEntryIndex => entryIndex;

  @override
  Iterable<String> get entryIds => <String>[entry.id];

  @override
  bool containsEntryId(String id) => entry.id == id;
}

final class _MergedGroupDisplayRow extends _TranscriptDisplayRow {
  const _MergedGroupDisplayRow({
    required this.mergeGroupId,
    required this.messages,
    required this.firstEntryIndex,
  });

  final String mergeGroupId;
  final List<AssistantMessageEntry> messages;
  @override
  final int firstEntryIndex;

  @override
  String get primaryId => 'merge:$mergeGroupId';

  @override
  Iterable<String> get entryIds => messages.map((m) => m.id);

  @override
  bool containsEntryId(String id) => messages.any((m) => m.id == id);
}

/// Subtle one-shot entrance fade + 4px glide for newly appended transcript rows.
final class _EntryReveal extends StatefulWidget {
  const _EntryReveal({super.key, required this.child, this.onDisposed});
  final Widget child;
  final VoidCallback? onDisposed;

  @override
  State<_EntryReveal> createState() => _EntryRevealState();
}

final class _EntryRevealState extends State<_EntryReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 140),
    );
    final curved = CurvedAnimation(
      parent: _controller,
      curve: PolyglotMotion.easeOut,
    );
    _opacity = curved;
    _slide = Tween<Offset>(
      begin: const Offset(0, 4),
      end: Offset.zero,
    ).animate(curved);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      if (MediaQuery.disableAnimationsOf(context)) {
        _controller.value = 1.0;
      } else {
        unawaited(_controller.forward());
      }
    }
  }

  @override
  void dispose() {
    widget.onDisposed?.call();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, child) => Opacity(
      opacity: _opacity.value,
      child: Transform.translate(offset: _slide.value, child: child),
    ),
    child: widget.child,
  );
}

String _resolveImageTargetPath(String urlOrPath, String workspacePath) {
  final trimmed = urlOrPath.trim();
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('data:')) {
    return trimmed;
  }
  return DesktopWindow.resolveLocalPath(trimmed, workspacePath: workspacePath);
}

void _openImageTarget(
  String urlOrPath, {
  required String workspacePath,
  required ValueChanged<FileLinkTarget>? onOpenFileLink,
  required void Function(List<LightboxImageItem> items, {int initialIndex})?
  onOpenImageLightbox,
}) {
  final targetPath = _resolveImageTargetPath(urlOrPath, workspacePath);
  if (onOpenFileLink != null) {
    onOpenFileLink(FileLinkTarget(path: targetPath));
    return;
  }
  final lower = targetPath.toLowerCase();
  final isRemoteOrData =
      lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('data:');
  onOpenImageLightbox?.call([
    LightboxImageItem(
      displayName: lower.startsWith('data:')
          ? 'image'
          : targetPath.split(RegExp(r'[/\\]')).last,
      path: isRemoteOrData ? null : targetPath,
      url: isRemoteOrData ? targetPath : null,
    ),
  ], initialIndex: 0);
}

String _formatClockTime(DateTime timestamp) {
  final local = timestamp.toLocal();
  final h = local.hour.toString().padLeft(2, '0');
  final m = local.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

final class _MemoizedMarkdownBody extends StatefulWidget {
  const _MemoizedMarkdownBody({
    super.key,
    required this.data,
    required this.isStreaming,
    required this.workspacePath,
    this.onOpenFileLink,
    this.onOpenImage,
    this.remoteFileLoader,
    this.onQuoteSelection,
    this.onSelectionTextChanged,
  });

  final String data;
  final bool isStreaming;
  final String workspacePath;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final ValueChanged<String>? onOpenImage;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final ValueChanged<String>? onQuoteSelection;
  final ValueChanged<String>? onSelectionTextChanged;

  @override
  State<_MemoizedMarkdownBody> createState() => _MemoizedMarkdownBodyState();
}

final class _MemoizedMarkdownBodyState extends State<_MemoizedMarkdownBody> {
  static const int _backgroundPrewarmThresholdChars = 4096;

  Widget? _cachedChild;
  String? _cachedData;
  String? _cachedWorkspacePath;
  bool? _cachedIsDark;
  int? _cachedAccentArgb;
  int? _cachedTextPrimaryArgb;
  TextScaler? _cachedTextScaler;
  bool? _cachedWindowFocused;
  bool? _cachedGlowEnabled;
  String? _cachedFileIconThemeId;
  int? _cachedWebChipRevision;
  late bool _everStreamed;

  @override
  void initState() {
    super.initState();
    _everStreamed = widget.isStreaming;
  }

  @override
  void didUpdateWidget(covariant _MemoizedMarkdownBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isStreaming) {
      _everStreamed = true;
      return;
    }
    // Keep the already-mounted segment-cached GptMarkdown tree alive on turn
    // completion (zero teardown/relayout of settled blocks!) while silently
    // prewarming the finalized AST in a background isolate for future
    // scroll-back recycling.
    if (oldWidget.isStreaming &&
        !widget.isStreaming &&
        widget.data.length >= _backgroundPrewarmThresholdChars &&
        MarkdownDocumentCache.shared.peek(widget.data) == null) {
      unawaited(
        MarkdownDocumentCache.shared
            .prewarmAsync(widget.data)
            .catchError(
              (_, _) => const CachedMarkdownDocument(
                sanitized: '',
                segments: <CachedMarkdownSegment>[],
              ),
            ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isStreaming) {
      _cachedChild = null;
      return PolyglotMarkdownView(
        data: widget.data,
        isStreaming: true,
        preferIncrementalView: true,
        selectable: true,
        suppressSelectionPill: true,
        workspacePath: widget.workspacePath,
        onOpenFileLink: widget.onOpenFileLink,
        onOpenImage: widget.onOpenImage,
        remoteFileLoader: widget.remoteFileLoader,
        onQuoteSelection: widget.onQuoteSelection,
        onSelectionTextChanged: widget.onSelectionTextChanged,
      );
    }

    final colors = context.colors;
    final isDark = context.isDark;
    final accentArgb = colors.accentPrimary.toARGB32();
    final textPrimaryArgb = colors.textPrimary.toARGB32();
    final textScaler = MediaQuery.textScalerOf(context);
    final windowScope = PolyglotWindowScope.maybeOf(context);
    final windowFocused = windowScope?.isWindowFocused ?? true;
    final glowEnabled = windowScope?.glowEnabled ?? true;
    final fileIconThemeId = windowScope?.fileIconThemeId ?? 'catppuccin';
    final webChipRevision = WebChipRegistryScope.of(context).revision;

    final existing = _cachedChild;
    if (existing != null &&
        _cachedData == widget.data &&
        _cachedWorkspacePath == widget.workspacePath &&
        _cachedIsDark == isDark &&
        _cachedAccentArgb == accentArgb &&
        _cachedTextPrimaryArgb == textPrimaryArgb &&
        _cachedTextScaler == textScaler &&
        _cachedWindowFocused == windowFocused &&
        _cachedGlowEnabled == glowEnabled &&
        _cachedFileIconThemeId == fileIconThemeId &&
        _cachedWebChipRevision == webChipRevision) {
      return existing;
    }

    _cachedData = widget.data;
    _cachedWorkspacePath = widget.workspacePath;
    _cachedIsDark = isDark;
    _cachedAccentArgb = accentArgb;
    _cachedTextPrimaryArgb = textPrimaryArgb;
    _cachedTextScaler = textScaler;
    _cachedWindowFocused = windowFocused;
    _cachedGlowEnabled = glowEnabled;
    _cachedFileIconThemeId = fileIconThemeId;
    _cachedWebChipRevision = webChipRevision;

    return _cachedChild = PolyglotMarkdownView(
      data: widget.data,
      isStreaming: false,
      preferIncrementalView: _everStreamed,
      selectable: true,
      workspacePath: widget.workspacePath,
      onOpenFileLink: widget.onOpenFileLink,
      onOpenImage: widget.onOpenImage,
      remoteFileLoader: widget.remoteFileLoader,
      onQuoteSelection: widget.onQuoteSelection,
      onSelectionTextChanged: widget.onSelectionTextChanged,
    );
  }
}

final class _UserPromptCard extends StatefulWidget {
  const _UserPromptCard({
    required this.entry,
    required this.workspacePath,
    this.currentSessionId,
    this.deviceOriginLabel,
    this.showImageThumbnails = true,
    this.onOpenFileLink,
    this.onOpenImageLightbox,
    this.remoteFileLoader,
    this.onJumpToEntry,
    this.onOpenSession,
    this.existingSessionIds,
    this.onForkFromPrompt,
    this.onResetMainlineHere,
  });

  final UserPromptEntry entry;
  final String workspacePath;
  final String? currentSessionId;
  final String? deviceOriginLabel;
  final bool showImageThumbnails;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final void Function(List<LightboxImageItem> items, {int initialIndex})?
  onOpenImageLightbox;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final ValueChanged<String>? onJumpToEntry;
  final ValueChanged<String>? onOpenSession;
  final Set<String>? existingSessionIds;
  final VoidCallback? onForkFromPrompt;
  final VoidCallback? onResetMainlineHere;

  @override
  State<_UserPromptCard> createState() => _UserPromptCardState();
}

final class _UserPromptCardState extends State<_UserPromptCard> {
  bool _hovered = false;
  bool _copied = false;
  Timer? _copiedResetTimer;

  @override
  void dispose() {
    _copiedResetTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyPrompt() async {
    final buf = StringBuffer();
    for (final att in widget.entry.attachments) {
      if (att.kind != ComposerAttachmentKind.quote) continue;
      final q = att.quotedText?.trim() ?? '';
      if (q.isNotEmpty) {
        if (buf.isNotEmpty) buf.write('\n\n');
        buf.write('> ${q.replaceAll('\n', '\n> ')}');
        final c = att.comment?.trim() ?? '';
        if (c.isNotEmpty) {
          buf.write('\n$c');
        }
      }
    }
    final mainText = widget.entry.text.trim();
    if (mainText.isNotEmpty) {
      if (buf.isNotEmpty) buf.write('\n\n');
      buf.write(mainText);
    }
    await Clipboard.setData(
      ClipboardData(text: buf.isNotEmpty ? buf.toString() : widget.entry.text),
    );
    if (!mounted) return;
    _copiedResetTimer?.cancel();
    setState(() => _copied = true);
    _copiedResetTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  void _openImageGallery(PromptAttachmentSummary tapped) {
    final images = widget.entry.attachments
        .where((a) => a.kind == ComposerAttachmentKind.image && a.path != null)
        .toList(growable: false);
    if (images.isEmpty) return;
    final initial = images.indexWhere(
      (a) => a.path == tapped.path && a.displayName == tapped.displayName,
    );
    widget.onOpenImageLightbox?.call([
      for (final img in images)
        LightboxImageItem(
          displayName: img.displayName,
          path: DesktopWindow.resolveLocalPath(
            img.path!,
            workspacePath: widget.workspacePath,
          ),
        ),
    ], initialIndex: initial < 0 ? 0 : initial);
  }

  void _handleOpenAttachmentImage(PromptAttachmentSummary tapped) {
    final path = tapped.path;
    if (path == null) return;
    if (widget.onOpenFileLink != null) {
      widget.onOpenFileLink!(
        FileLinkTarget(
          path: _resolveImageTargetPath(path, widget.workspacePath),
        ),
      );
      return;
    }
    _openImageGallery(tapped);
  }

  void _handleOpenMarkdownImage(String urlOrPath) {
    _openImageTarget(
      urlOrPath,
      workspacePath: widget.workspacePath,
      onOpenFileLink: widget.onOpenFileLink,
      onOpenImageLightbox: widget.onOpenImageLightbox,
    );
  }

  Widget _buildFromSessionBadge(
    BuildContext context,
    PolyglotColors colors,
    AppLocalizations l10n,
  ) {
    final sourceId = widget.entry.sourceSessionId;
    final hasSourceId = sourceId != null && sourceId.isNotEmpty;
    final isDeleted =
        hasSourceId &&
        widget.existingSessionIds != null &&
        !widget.existingSessionIds!.contains(sourceId);
    final canOpen = hasSourceId && !isDeleted && widget.onOpenSession != null;
    final labelTitle =
        widget.entry.sourceSessionTitle ?? sourceId ?? 'Local API';
    final depth = widget.entry.delegationDepth ?? 1;
    final tooltip = isDeleted
        ? l10n.transcriptFromSessionDeletedTooltip
        : l10n.transcriptFromSessionTooltip(depth);
    final fg = isDeleted ? colors.textMuted : colors.accentSecondary;

    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
      decoration: BoxDecoration(
        color: isDeleted
            ? colors.bgSubtle
            : colors.accentSecondary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.subdirectory_arrow_right_rounded, size: 11, color: fg),
          const SizedBox(width: 3.5),
          Flexible(
            child: Text(
              l10n.transcriptFromSessionBadge(labelTitle),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(
                fg,
                size: 10.5,
                weight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );

    if (!canOpen) {
      return Tooltip(message: tooltip, child: badge);
    }
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: () => widget.onOpenSession!(sourceId),
        borderRadius: BorderRadius.circular(5),
        child: badge,
      ),
    );
  }

  Widget _buildInlineQuoteCommentBlock(
    BuildContext context,
    PolyglotColors colors,
    bool isDark,
    PromptAttachmentSummary att,
  ) {
    final l10n = context.l10n;
    final hasSourceSession =
        att.sourceSessionId != null && att.sourceSessionId!.isNotEmpty;
    final isCrossSession =
        hasSourceSession && att.sourceSessionId != widget.currentSessionId;
    final isDeleted =
        isCrossSession &&
        widget.existingSessionIds != null &&
        !widget.existingSessionIds!.contains(att.sourceSessionId);
    final canJump =
        ((!hasSourceSession ||
                att.sourceSessionId == widget.currentSessionId) &&
            att.sourceEntryId != null &&
            widget.onJumpToEntry != null) ||
        (isCrossSession && !isDeleted && widget.onOpenSession != null);
    final quoteBody = (att.quotedText?.trim().isNotEmpty ?? false)
        ? att.quotedText!.trim()
        : att.displayName;
    final turnLabel = att.turnSpanLabel;
    final comment = att.comment?.trim();

    VoidCallback? onJump;
    if (canJump) {
      onJump = () {
        if (isCrossSession) {
          widget.onOpenSession?.call(att.sourceSessionId!);
        } else if (att.sourceEntryId != null) {
          widget.onJumpToEntry?.call(att.sourceEntryId!);
        }
      };
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          decoration: BoxDecoration(
            color: (isDark ? colors.bgCanvas : colors.bgCanvas).withValues(
              alpha: isDark ? 0.45 : 0.72,
            ),
            borderRadius: BorderRadius.circular(7),
          ),
          clipBehavior: Clip.antiAlias,
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  width: 3,
                  color: isDeleted
                      ? colors.borderStrong
                      : colors.accentSecondary.withValues(alpha: 0.75),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SelectionContainer.disabled(
                          child: Row(
                            children: [
                              Icon(
                                Icons.format_quote_rounded,
                                size: 12.5,
                                color: isDeleted
                                    ? colors.textMuted
                                    : colors.accentSecondary,
                              ),
                              const SizedBox(width: 4),
                              MouseRegion(
                                cursor: onJump != null
                                    ? SystemMouseCursors.click
                                    : SystemMouseCursors.basic,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: onJump,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        turnLabel ?? 'Quote',
                                        style: PolyglotTypography.monoBadge(
                                          isDeleted
                                              ? colors.textMuted
                                              : colors.accentSecondary,
                                          size: 10.5,
                                          weight: FontWeight.w600,
                                        ),
                                      ),
                                      if (isDeleted) ...[
                                        const SizedBox(width: 5),
                                        Text(
                                          l10n.transcriptSourceSessionDeleted,
                                          style: PolyglotTypography.uiLabel(
                                            colors.textMuted,
                                            size: 10.5,
                                          ),
                                        ),
                                      ] else if (onJump != null) ...[
                                        const SizedBox(width: 3),
                                        Icon(
                                          Icons.north_east_rounded,
                                          size: 10.5,
                                          color: colors.accentSecondary
                                              .withValues(alpha: 0.8),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 3),
                        Tooltip(
                          message: quoteBody.length > 320
                              ? '${quoteBody.substring(0, 320)}…'
                              : quoteBody,
                          waitDuration: const Duration(milliseconds: 450),
                          child: Text(
                            quoteBody,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.body(
                              colors.textSecondary,
                              size: 12.5,
                            ).copyWith(height: 1.5),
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
        if (comment != null && comment.isNotEmpty) ...[
          const SizedBox(height: 6),
          PolyglotMarkdownView(
            data: comment,
            selectable: true,
            workspacePath: widget.workspacePath,
            onOpenFileLink: widget.onOpenFileLink,
            onOpenImage: _handleOpenMarkdownImage,
            remoteFileLoader: widget.remoteFileLoader,
          ),
        ],
      ],
    );
  }

  Widget _buildAttachmentChip(
    BuildContext context,
    PolyglotColors colors,
    bool isDark,
    PromptAttachmentSummary att,
  ) {
    final l10n = context.l10n;
    final isImage = att.kind == ComposerAttachmentKind.image;
    final isSession = att.kind == ComposerAttachmentKind.session;
    final isQuote = att.kind == ComposerAttachmentKind.quote;
    final hasSourceSession =
        att.sourceSessionId != null && att.sourceSessionId!.isNotEmpty;
    final isCrossSession =
        hasSourceSession && att.sourceSessionId != widget.currentSessionId;
    final isReferencedSessionDeleted =
        (isSession || (isQuote && isCrossSession)) &&
        hasSourceSession &&
        widget.existingSessionIds != null &&
        !widget.existingSessionIds!.contains(att.sourceSessionId);
    final canOpenFile =
        att.kind == ComposerAttachmentKind.file &&
        att.path != null &&
        widget.onOpenFileLink != null;
    final canOpenImage =
        isImage &&
        att.path != null &&
        (widget.onOpenFileLink != null || widget.onOpenImageLightbox != null);
    final canOpenSession =
        isSession &&
        hasSourceSession &&
        !isReferencedSessionDeleted &&
        widget.onOpenSession != null;
    final canJumpQuote =
        isQuote &&
        (((!hasSourceSession ||
                    att.sourceSessionId == widget.currentSessionId) &&
                att.sourceEntryId != null &&
                widget.onJumpToEntry != null) ||
            (isCrossSession &&
                !isReferencedSessionDeleted &&
                widget.onOpenSession != null));
    final clickable =
        canOpenFile || canOpenImage || canOpenSession || canJumpQuote;

    Widget? thumb;
    if (isImage && widget.showImageThumbnails && att.path != null) {
      final resolved = DesktopWindow.resolveLocalPath(
        att.path!,
        workspacePath: widget.workspacePath,
      );
      if (File(resolved).existsSync()) {
        thumb = Image.file(
          File(resolved),
          width: 24,
          height: 24,
          fit: BoxFit.cover,
        );
      }
    }

    final remoteAccent = isDark
        ? const Color(0xFF38BDF8)
        : const Color(0xFF0284C7);
    final tooltipMessage = switch (att.kind) {
      ComposerAttachmentKind.quote => [
        att.quotedText != null && att.quotedText!.isNotEmpty
            ? (att.quotedText!.length > 260
                  ? '${att.quotedText!.substring(0, 260)}…'
                  : att.quotedText!)
            : att.displayName,
        if (isReferencedSessionDeleted) l10n.transcriptSourceSessionDeleted,
      ].join(' '),
      ComposerAttachmentKind.session =>
        isReferencedSessionDeleted
            ? l10n.transcriptRefSessionDeleted(att.displayName)
            : [
                l10n.transcriptOpenRefSession(att.displayName),
                if (att.isRemoteSession)
                  att.sourceNodeName ?? att.sourceNodeId!,
                if (att.projectName != null && att.projectName!.isNotEmpty)
                  att.projectName!,
              ].join(' · '),
      _ => att.path ?? att.displayName,
    };

    VoidCallback? onTap;
    if (canOpenImage) {
      onTap = () => _handleOpenAttachmentImage(att);
    } else if (canOpenFile) {
      onTap = () => widget.onOpenFileLink!(
        FileLinkTarget(
          path: DesktopWindow.resolveLocalPath(
            att.path!,
            workspacePath: widget.workspacePath,
          ),
        ),
      );
    } else if (canOpenSession) {
      onTap = () => widget.onOpenSession!(att.sourceSessionId!);
    } else if (canJumpQuote) {
      onTap = () {
        if (att.sourceSessionId != null &&
            att.sourceSessionId != widget.currentSessionId) {
          widget.onOpenSession?.call(att.sourceSessionId!);
        } else if (att.sourceEntryId != null) {
          widget.onJumpToEntry?.call(att.sourceEntryId!);
        }
      };
    }

    return Tooltip(
      message: tooltipMessage,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: clickable ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            height: thumb != null ? 30 : 24,
            padding: EdgeInsets.only(left: thumb != null ? 4 : 7, right: 8),
            decoration: BoxDecoration(
              color: isDark ? colors.bgSubtle : colors.bgCanvas,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: isReferencedSessionDeleted
                    ? colors.borderSubtle.withValues(alpha: 0.45)
                    : (isSession
                          ? (att.isRemoteSession
                                ? remoteAccent.withValues(alpha: 0.42)
                                : colors.accentPrimary.withValues(alpha: 0.35))
                          : (isQuote
                                ? colors.accentSecondary.withValues(alpha: 0.38)
                                : colors.borderSubtle.withValues(alpha: 0.65))),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (thumb != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: thumb,
                  )
                else if (att.kind == ComposerAttachmentKind.session)
                  Icon(
                    Icons.forum_outlined,
                    size: 12.5,
                    color: isReferencedSessionDeleted
                        ? colors.textMuted
                        : (att.isRemoteSession
                              ? remoteAccent
                              : colors.accentPrimary),
                  )
                else if (att.kind == ComposerAttachmentKind.quote)
                  Icon(
                    Icons.format_quote_rounded,
                    size: 13,
                    color: isReferencedSessionDeleted
                        ? colors.textMuted
                        : colors.accentSecondary,
                  )
                else if (att.kind == ComposerAttachmentKind.folder)
                  const PolyglotFolderIcon(size: 12.5)
                else if (att.kind == ComposerAttachmentKind.file)
                  PolyglotFileIcon(
                    filePath: att.path ?? att.displayName,
                    size: 12.5,
                  )
                else
                  Icon(
                    Icons.image_outlined,
                    size: 12.5,
                    color: colors.textMuted,
                  ),
                const SizedBox(width: 6),
                Flexible(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: isQuote ? 240 : 180),
                    child: Text(
                      att.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        isReferencedSessionDeleted
                            ? colors.textMuted
                            : colors.textSecondary,
                        size: 11,
                      ),
                    ),
                  ),
                ),
                if (att.isRemoteSession) ...[
                  const SizedBox(width: 5),
                  Container(
                    constraints: const BoxConstraints(maxWidth: 96),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4.5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: remoteAccent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      att.sourceNodeName ?? att.sourceNodeId!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.mono(
                        remoteAccent,
                        size: 9.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
                if (isReferencedSessionDeleted) ...[
                  const SizedBox(width: 5),
                  Text(
                    l10n.changesDeletedBadge,
                    style: PolyglotTypography.mono(colors.textMuted, size: 9.5),
                  ),
                ],
                if (canOpenImage && thumb != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    widget.onOpenFileLink != null
                        ? l10n.commonPreview
                        : l10n.transcriptImageLightbox,
                    style: PolyglotTypography.mono(colors.textMuted, size: 9.5),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final entry = widget.entry;
    final goalTask = GoalPromptFormat.parseGoalTask(entry.text);
    final borderColor = isDark
        ? Color.alphaBlend(
            colors.accentPrimary.withValues(alpha: 0.24),
            colors.borderStrong.withValues(alpha: 0.65),
          )
        : colors.borderStrong.withValues(alpha: 0.72);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        decoration: BoxDecoration(
          color: colors.bgElevated,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: borderColor),
          boxShadow: isDark
              ? null
              : [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.045),
                    blurRadius: 10,
                    offset: const Offset(0, 2),
                  ),
                ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 3,
                child: ColoredBox(color: colors.accentPrimary),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(15, 11, 13, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SelectionContainer.disabled(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6.5,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.bgAccentSubtle,
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 5,
                                        height: 5,
                                        decoration: BoxDecoration(
                                          color: colors.accentPrimary,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 4.5),
                                      Text(
                                        l10n.transcriptSenderYou,
                                        style: PolyglotTypography.uiLabel(
                                          colors.accentPrimary,
                                          size: 10.5,
                                          weight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (widget.deviceOriginLabel != null &&
                                    widget.deviceOriginLabel!.isNotEmpty)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.bgSubtle,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.devices_outlined,
                                          size: 10.5,
                                          color: colors.textMuted,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          widget.deviceOriginLabel!,
                                          style: PolyglotTypography.monoBadge(
                                            colors.textSecondary,
                                            size: 10,
                                            weight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (entry.isCrossSessionDispatched)
                                  _buildFromSessionBadge(context, colors, l10n),
                                if (entry.isSteered)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.bgSubtle,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.keyboard_return_rounded,
                                          color: colors.accentPrimary,
                                          size: 11.5,
                                        ),
                                        const SizedBox(width: 3.5),
                                        Text(
                                          l10n.transcriptSteeredBadge,
                                          style: PolyglotTypography.monoBadge(
                                            colors.accentPrimary,
                                            size: 9.5,
                                            weight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (entry.invokedSkillLabel != null)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6.5,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.bgSubtle,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          PolyglotIcons.spark,
                                          size: 11,
                                          color: colors.accentSecondary,
                                        ),
                                        const SizedBox(width: 4),
                                        Flexible(
                                          child: Text(
                                            l10n.transcriptSkillBadge(
                                              entry.invokedSkillLabel!,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: PolyglotTypography.monoBadge(
                                              colors.accentSecondary,
                                              size: 9.5,
                                              weight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        if (entry.compatNotice != null) ...[
                                          const SizedBox(width: 5),
                                          Tooltip(
                                            message: entry.compatNotice!,
                                            child: Text(
                                              l10n.transcriptCompatBadge,
                                              style:
                                                  PolyglotTypography.monoBadge(
                                                    colors.textMuted,
                                                    size: 9.5,
                                                    weight: FontWeight.w400,
                                                  ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                if (goalTask != null)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6.5,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.bgAccentSubtle,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.flag_outlined,
                                          size: 11,
                                          color: colors.accentPrimary,
                                        ),
                                        const SizedBox(width: 3.5),
                                        Text(
                                          l10n.transcriptGoalBadge,
                                          style: PolyglotTypography.monoBadge(
                                            colors.accentPrimary,
                                            size: 9.5,
                                            weight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _formatClockTime(entry.timestamp),
                                style: PolyglotTypography.monoBadge(
                                  colors.textMuted,
                                  size: 10,
                                  weight: FontWeight.w400,
                                ),
                              ),
                              if (widget.onForkFromPrompt != null) ...[
                                const SizedBox(width: 2),
                                AnimatedOpacity(
                                  opacity: _hovered ? 1.0 : 0.0,
                                  duration: PolyglotMotion.fast(context),
                                  curve: PolyglotMotion.easeOut,
                                  child: IgnorePointer(
                                    ignoring: !_hovered,
                                    child: PolyglotIconButton(
                                      key: ValueKey<String>(
                                        'prompt-fork-${entry.id}',
                                      ),
                                      icon: Icons.call_split_rounded,
                                      size: 13,
                                      padding: const EdgeInsets.all(4),
                                      tooltip: l10n.turnGraphActionFork,
                                      color: colors.textMuted,
                                      onPressed: widget.onForkFromPrompt,
                                    ),
                                  ),
                                ),
                              ],
                              if (widget.onResetMainlineHere != null) ...[
                                const SizedBox(width: 2),
                                AnimatedOpacity(
                                  opacity: _hovered ? 1.0 : 0.0,
                                  duration: PolyglotMotion.fast(context),
                                  curve: PolyglotMotion.easeOut,
                                  child: IgnorePointer(
                                    ignoring: !_hovered,
                                    child: PolyglotIconButton(
                                      key: ValueKey<String>(
                                        'prompt-reset-${entry.id}',
                                      ),
                                      icon: Icons.history_rounded,
                                      size: 13,
                                      padding: const EdgeInsets.all(4),
                                      tooltip:
                                          l10n.turnGraphActionResetMainline,
                                      color: colors.textMuted,
                                      onPressed: widget.onResetMainlineHere,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(width: 4),
                              AnimatedOpacity(
                                opacity: (_hovered || _copied) ? 1.0 : 0.42,
                                duration: PolyglotMotion.fast(context),
                                curve: PolyglotMotion.easeOut,
                                child: PolyglotIconButton(
                                  icon: _copied
                                      ? PolyglotIcons.check
                                      : PolyglotIcons.copy,
                                  size: 13,
                                  padding: const EdgeInsets.all(4),
                                  tooltip: _copied
                                      ? l10n.transcriptCopiedPromptTooltip
                                      : l10n.transcriptCopyPromptTooltip,
                                  color: _copied
                                      ? colors.statusOk
                                      : colors.textMuted,
                                  onPressed: _copyPrompt,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 7),
                    if (entry.attachments.any(
                      (a) => a.kind != ComposerAttachmentKind.quote,
                    )) ...[
                      SelectionContainer.disabled(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final att in entry.attachments)
                              if (att.kind != ComposerAttachmentKind.quote)
                                _buildAttachmentChip(
                                  context,
                                  colors,
                                  isDark,
                                  att,
                                ),
                          ],
                        ),
                      ),
                      if (goalTask != null ||
                          entry.text.trim().isNotEmpty ||
                          entry.attachments.any(
                            (a) => a.kind == ComposerAttachmentKind.quote,
                          ))
                        const SizedBox(height: 8),
                    ],
                    for (final att in entry.attachments)
                      if (att.kind == ComposerAttachmentKind.quote) ...[
                        _buildInlineQuoteCommentBlock(
                          context,
                          colors,
                          isDark,
                          att,
                        ),
                        const SizedBox(height: 10),
                      ],
                    if (goalTask != null)
                      PolyglotMarkdownView(
                        data: goalTask.isNotEmpty ? goalTask : '/goal',
                        selectable: true,
                        workspacePath: widget.workspacePath,
                        onOpenFileLink: widget.onOpenFileLink,
                        onOpenImage: _handleOpenMarkdownImage,
                        remoteFileLoader: widget.remoteFileLoader,
                      )
                    else if (entry.text.trim().isNotEmpty ||
                        !entry.attachments.any(
                          (a) => a.kind == ComposerAttachmentKind.quote,
                        ))
                      PolyglotMarkdownView(
                        data: entry.text,
                        selectable: true,
                        workspacePath: widget.workspacePath,
                        onOpenFileLink: widget.onOpenFileLink,
                        onOpenImage: _handleOpenMarkdownImage,
                        remoteFileLoader: widget.remoteFileLoader,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _LocalShellCard extends StatefulWidget {
  const _LocalShellCard({
    super.key,
    required this.entry,
    this.onCancel,
    this.onQuoteOutput,
  });

  final LocalShellEntry entry;
  final VoidCallback? onCancel;
  final ValueChanged<String>? onQuoteOutput;

  @override
  State<_LocalShellCard> createState() => _LocalShellCardState();
}

final class _LocalShellCardState extends State<_LocalShellCard> {
  bool _expanded = true;
  bool _copied = false;
  Timer? _copiedTimer;

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyOutput() async {
    final text = widget.entry.combinedOutput.isNotEmpty
        ? AnsiText.stripAllAnsi(widget.entry.combinedOutput)
        : widget.entry.command;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final e = widget.entry;
    final isShared = e.sharedWithAgent;
    final accent = isShared ? colors.accentPrimary : colors.accentSecondary;
    final output = e.combinedOutput;
    final hasOutput = output.isNotEmpty;

    final statusLabel = e.isRunning
        ? l10n.transcriptShellRunning
        : l10n.transcriptShellExitCode('${e.exitCode ?? '?'}');
    final statusColor = e.isRunning
        ? accent
        : (e.exitCode == 0 ? colors.statusOk : colors.statusDanger);

    final visibilityLabel = !isShared
        ? l10n.transcriptShellLocalOnly
        : (e.contextDelivered
              ? l10n.transcriptShellShared
              : l10n.transcriptShellQueued);

    return Container(
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          accent.withValues(alpha: isDark ? 0.06 : 0.035),
          colors.bgElevated,
        ),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: accent.withValues(alpha: isDark ? 0.30 : 0.28),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(11, 8, 9, 8),
            child: Row(
              children: [
                Icon(
                  isShared
                      ? Icons.terminal_rounded
                      : Icons.visibility_off_outlined,
                  size: 14,
                  color: accent,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    '\$ ${e.command}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: isDark ? 0.16 : 0.11),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    visibilityLabel,
                    style: PolyglotTypography.mono(
                      accent,
                      size: 10,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: isDark ? 0.16 : 0.11),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    e.durationMs != null && !e.isRunning
                        ? '$statusLabel · ${e.durationMs}ms'
                        : statusLabel,
                    style: PolyglotTypography.mono(
                      statusColor,
                      size: 10,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
                if (e.isRunning && widget.onCancel != null) ...[
                  const SizedBox(width: 6),
                  Tooltip(
                    message: l10n.transcriptShellStopTooltip,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        key: const ValueKey<String>('local-shell-stop-button'),
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onCancel,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: colors.statusDanger.withValues(
                              alpha: isDark ? 0.18 : 0.12,
                            ),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                PolyglotIcons.stop,
                                size: 10.5,
                                color: colors.statusDanger,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                l10n.commonStop,
                                style: PolyglotTypography.mono(
                                  colors.statusDanger,
                                  size: 10,
                                  weight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                if (hasOutput && widget.onQuoteOutput != null) ...[
                  const SizedBox(width: 4),
                  Tooltip(
                    message: l10n.transcriptShellQuoteTooltip,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => widget.onQuoteOutput!(
                          '\$ ${e.command}\n${AnsiText.stripAllAnsi(output)}',
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.format_quote_rounded,
                            size: 14,
                            color: colors.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 2),
                Tooltip(
                  message: _copied
                      ? l10n.commonCopied
                      : l10n.toolCopyOutputTooltip,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => unawaited(_copyOutput()),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          _copied ? PolyglotIcons.check : PolyglotIcons.copy,
                          size: 13,
                          color: _copied ? colors.statusOk : colors.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
                if (hasOutput) ...[
                  const SizedBox(width: 2),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _expanded = !_expanded),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          _expanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 15,
                          color: colors.textMuted,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (hasOutput && _expanded)
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 280),
              decoration: BoxDecoration(
                color: isDark
                    ? colors.bgCanvas.withValues(alpha: 0.72)
                    : colors.bgSubtle.withValues(alpha: 0.75),
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(9),
                ),
                border: Border(
                  top: BorderSide(
                    color: colors.borderSubtle.withValues(alpha: 0.45),
                  ),
                ),
              ),
              child: TranscriptSelectionScope.isInsideUnifiedArea(context)
                  ? SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
                      child: AnsiText(
                        data: output,
                        fontSize: 11.5,
                        selectable: false,
                      ),
                    )
                  : SelectionArea(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
                        child: AnsiText(
                          data: output,
                          fontSize: 11.5,
                          selectable: false,
                        ),
                      ),
                    ),
            ),
        ],
      ),
    );
  }
}

final class _CompactionBoundaryDivider extends StatefulWidget {
  const _CompactionBoundaryDivider({super.key, required this.entry});

  final CompactionEntry entry;

  @override
  State<_CompactionBoundaryDivider> createState() =>
      _CompactionBoundaryDividerState();
}

final class _CompactionBoundaryDividerState
    extends State<_CompactionBoundaryDivider> {
  bool _expanded = false;
  bool _summaryHovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final entry = widget.entry;
    final isRunning = entry.status == CompactionStatus.inProgress;
    final isFailed = entry.status == CompactionStatus.failed;
    final isCancelled = entry.status == CompactionStatus.cancelled;
    final accent = isFailed
        ? colors.statusDanger
        : (isRunning
              ? colors.accentPrimary
              : (isCancelled ? colors.textMuted : colors.accentSecondary));
    final bg = isFailed
        ? colors.statusDanger.withValues(alpha: 0.08)
        : colors.bgSubtle.withValues(alpha: 0.72);
    final hasSummary =
        entry.summary != null && entry.summary!.trim().isNotEmpty;

    final triggerLabel = switch (entry.trigger) {
      CompactionTrigger.auto => l10n.compactionTriggerAuto,
      CompactionTrigger.manual => l10n.compactionTriggerManual,
      CompactionTrigger.idle => l10n.compactionTriggerIdle,
      CompactionTrigger.unknown => '',
    };
    final statusLabel = switch (entry.status) {
      CompactionStatus.inProgress => l10n.compactionStatusRunning,
      CompactionStatus.completed => l10n.compactionStatusCompleted,
      CompactionStatus.failed => l10n.compactionStatusFailed,
      CompactionStatus.cancelled => l10n.compactionStatusCancelled,
    };
    final deltaLabel = (entry.tokensBefore != null && entry.tokensAfter != null)
        ? '${formatCompactTokens(entry.tokensBefore!)} → ${formatCompactTokens(entry.tokensAfter!)}'
        : (entry.tokensBefore != null && isRunning
              ? '${formatCompactTokens(entry.tokensBefore!)} → …'
              : null);

    return SelectionContainer.disabled(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                if (isRunning)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: StatusDot(color: accent, size: 6.5, pulsing: true),
                  )
                else
                  Icon(
                    isFailed ? PolyglotIcons.alert : PolyglotIcons.compact,
                    size: 13.5,
                    color: accent,
                  ),
                const SizedBox(width: 7),
                Text(
                  statusLabel,
                  style: PolyglotTypography.uiLabel(
                    isFailed ? colors.statusDanger : colors.textPrimary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
                if (triggerLabel.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(
                    '· $triggerLabel',
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 11,
                      weight: FontWeight.w400,
                    ),
                  ),
                ],
                if (deltaLabel != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    deltaLabel,
                    style: PolyglotTypography.mono(
                      colors.textSecondary,
                      size: 10.5,
                    ),
                  ),
                ],
                const Spacer(),
                if (hasSummary)
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    onEnter: (_) => setState(() => _summaryHovered = true),
                    onExit: (_) => setState(() => _summaryHovered = false),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _expanded = !_expanded),
                      child: Stack(
                        fit: StackFit.passthrough,
                        children: [
                          Positioned.fill(
                            child: AnimatedOpacity(
                              opacity: _summaryHovered ? 1.0 : 0.0,
                              duration: PolyglotMotion.fast(context),
                              curve: PolyglotMotion.easeOut,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.bgHover,
                                  borderRadius: BorderRadius.circular(5),
                                ),
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _expanded
                                      ? l10n.compactionHideSummary
                                      : l10n.compactionShowSummary,
                                  style: PolyglotTypography.uiLabel(
                                    _summaryHovered
                                        ? colors.textPrimary
                                        : colors.textMuted,
                                    size: 10.5,
                                    weight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(width: 2),
                                Icon(
                                  _expanded
                                      ? PolyglotIcons.chevronUp
                                      : PolyglotIcons.chevronDown,
                                  size: 13.5,
                                  color: _summaryHovered
                                      ? colors.textPrimary
                                      : colors.textMuted,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            if (isFailed && entry.error != null && entry.error!.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                entry.error!,
                style: PolyglotTypography.body(colors.statusDanger, size: 11.5),
              ),
            ],
            AnimatedSize(
              duration: PolyglotMotion.normal(context),
              curve: PolyglotMotion.easeOut,
              alignment: Alignment.topCenter,
              child: (_expanded && hasSummary)
                  ? Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: colors.bgElevated.withValues(alpha: 0.8),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: SelectableText(
                          entry.summary!,
                          style: PolyglotTypography.body(
                            colors.textSecondary,
                            size: 11.5,
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }
}

final class _ProviderHandoffDivider extends StatelessWidget {
  const _ProviderHandoffDivider({required this.entry});

  final ProviderHandoffEntry entry;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SelectionContainer.disabled(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: colors.statusOkSubtle.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(
              Icons.subdirectory_arrow_right_rounded,
              size: 13.5,
              color: colors.statusOk,
            ),
            const SizedBox(width: 5),
            Text(
              context.l10n.transcriptSwitchedProvider,
              style: PolyglotTypography.mono(
                colors.statusOk,
                size: 11,
                weight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 8),
            ProviderIcon.forAgentId(entry.toAgentId, size: 12.5, branded: true),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                [
                  entry.toAgentName,
                  if (entry.toModelLabel != null &&
                      entry.toModelLabel!.isNotEmpty)
                    entry.toModelLabel!,
                  if (entry.summaryNote != null &&
                      entry.summaryNote!.isNotEmpty)
                    entry.summaryNote!,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.mono(colors.textSecondary, size: 11),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _GoalOutcomePill extends StatelessWidget {
  const _GoalOutcomePill({required this.outcome});

  final GoalOutcome outcome;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final completed = outcome == GoalOutcome.completed;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: completed
            ? colors.statusOkSubtle.withValues(alpha: 0.78)
            : colors.bgSubtle,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            completed ? PolyglotIcons.check : Icons.flag_outlined,
            size: 12.5,
            color: completed ? colors.statusOk : colors.textSecondary,
          ),
          const SizedBox(width: 5),
          Text(
            completed
                ? context.l10n.transcriptGoalCompleted
                : context.l10n.transcriptGoalCancelled,
            style: PolyglotTypography.mono(
              completed ? colors.statusOk : colors.textSecondary,
              size: 10.5,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

final class _StreamingIndicator extends StatelessWidget {
  const _StreamingIndicator({
    required this.isConnecting,
    this.isGoalRun = false,
    this.activeGoal,
    this.recoveryNotice,
  });

  final bool isConnecting;
  final bool isGoalRun;
  final GoalSnapshot? activeGoal;
  final String? recoveryNotice;

  String _label(AppLocalizations l10n) {
    final notice = recoveryNotice?.trim();
    if (notice != null && notice.isNotEmpty) return notice;
    if (isConnecting) return l10n.transcriptConnectingAgent;
    final stop = DefaultShortcuts.stopAgent.platformLabel;
    if (isGoalRun) {
      final goal = activeGoal;
      final phase = goal?.phase?.trim().toLowerCase() ?? '';
      final sub = goal?.activeSubagent?.trim();
      final subSuffix = (sub != null && sub.isNotEmpty) ? ' ($sub)' : '';
      if (phase.contains('plan')) {
        return l10n.transcriptPlanningGoal(subSuffix, stop);
      }
      if (phase.contains('verif')) {
        return l10n.transcriptVerifyingGoal(subSuffix, stop);
      }
      if (sub != null && sub.isNotEmpty) {
        return l10n.transcriptRunningGoalStep(sub, stop);
      }
      return l10n.transcriptRunningGoalAuto(stop);
    }
    return l10n.transcriptStreamingResponse(stop);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return SelectionContainer.disabled(
      child: Row(
        children: [
          SizedBox(
            width: 12,
            child: Center(
              child: StatusDot(
                color: colors.accentPrimary,
                size: 6.5,
                pulsing: true,
              ),
            ),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              _label(l10n),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.mono(colors.textMuted, size: 11),
            ),
          ),
        ],
      ),
    );
  }
}

final class _ErrorBanner extends StatefulWidget {
  const _ErrorBanner({
    required this.error,
    required this.loginCommand,
    required this.onRetry,
    required this.onOpenLog,
    this.showLogButton = false,
    this.onSignIn,
    this.onOpenNetworkSettings,
    this.onCopyDiagnostics,
  });

  final AgentError error;
  final String loginCommand;
  final bool showLogButton;
  final VoidCallback? onSignIn;
  final VoidCallback? onOpenNetworkSettings;
  final VoidCallback onRetry;
  final VoidCallback onOpenLog;
  final Future<void> Function()? onCopyDiagnostics;

  @override
  State<_ErrorBanner> createState() => _ErrorBannerState();
}

final class _ErrorBannerState extends State<_ErrorBanner> {
  bool _copied = false;
  bool _copiedDiagnostics = false;
  ProxyProbeResult? _proxyProbe;

  @override
  void initState() {
    super.initState();
    _checkCustomProxy();
  }

  @override
  void didUpdateWidget(covariant _ErrorBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.error != widget.error) {
      _proxyProbe = null;
      _checkCustomProxy();
    }
  }

  void _checkCustomProxy() {
    final activeProxy = DesktopShellEnvironment.activeProxyOverrideUrl;
    if (activeProxy == null || activeProxy.isEmpty) return;
    unawaited(
      DesktopShellEnvironment.probeProxyReachability(activeProxy).then((res) {
        if (!mounted) return;
        setState(() => _proxyProbe = res);
      }),
    );
  }

  Future<void> _copyLoginCommand() async {
    await Clipboard.setData(ClipboardData(text: widget.loginCommand));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    if (mounted) setState(() => _copied = false);
  }

  Future<void> _copyDiagnostics() async {
    final fn = widget.onCopyDiagnostics;
    if (fn == null) return;
    await fn();
    if (!mounted) return;
    setState(() => _copiedDiagnostics = true);
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    if (mounted) setState(() => _copiedDiagnostics = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final heading = widget.error.isAuthError
        ? l10n.transcriptErrAuthRequired
        : widget.error.isUnexpectedExit
        ? l10n.transcriptErrAgentExited
        : l10n.transcriptErrConnection;
    final retryLabel = widget.error.isUnexpectedExit
        ? l10n.commonReconnect
        : l10n.commonRetry;
    final activeProxy = DesktopShellEnvironment.activeProxyOverrideUrl;
    final shellProxy = DesktopShellEnvironment.shellDetectedProxyUrl;
    final proxyProbeFailed = _proxyProbe != null && !_proxyProbe!.ok;
    final proxyDiffersFromShell =
        activeProxy != null &&
        shellProxy != null &&
        shellProxy.trim() != activeProxy.trim();
    String? proxyDiagnostic;
    var proxyDiagnosticIsWarning = false;
    if (activeProxy != null) {
      if (proxyProbeFailed) {
        proxyDiagnostic = l10n.transcriptErrProxyUnreachable(
          activeProxy,
          _proxyProbe!.reason ?? 'unreachable',
        );
        proxyDiagnosticIsWarning = true;
      } else if (proxyDiffersFromShell) {
        proxyDiagnostic = l10n.transcriptErrProxyMismatch(
          activeProxy,
          shellProxy,
        );
        proxyDiagnosticIsWarning = true;
      } else if (widget.error.isAuthError) {
        proxyDiagnostic = l10n.transcriptErrProxyActiveNote(activeProxy);
      }
    }
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.statusDanger.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(PolyglotIcons.alert, size: 16, color: colors.statusDanger),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  heading,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 13,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            widget.error.message,
            style: PolyglotTypography.body(colors.textSecondary, size: 12.5),
          ),
          if (widget.error.fixHint != null) ...[
            const SizedBox(height: 4),
            Text(
              widget.error.fixHint!,
              style: PolyglotTypography.body(colors.textMuted, size: 12),
            ),
          ],
          if (proxyDiagnostic != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color:
                    (proxyDiagnosticIsWarning
                            ? colors.statusDanger
                            : colors.accentPrimary)
                        .withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color:
                      (proxyDiagnosticIsWarning
                              ? colors.statusDanger
                              : colors.borderSubtle)
                          .withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.lan_outlined,
                      size: 14,
                      color: proxyDiagnosticIsWarning
                          ? colors.statusDanger
                          : colors.textMuted,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SelectableText(
                      proxyDiagnostic,
                      style: PolyglotTypography.body(
                        proxyDiagnosticIsWarning
                            ? colors.textPrimary
                            : colors.textSecondary,
                        size: 11.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          SelectionContainer.disabled(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.error.isAuthError && widget.onSignIn != null)
                  SizedBox(
                    height: 28,
                    child: PolyglotChip(
                      onTap: widget.onSignIn,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      borderRadius: 7,
                      backgroundColor: colors.accentPrimary,
                      child: Center(
                        child: Text(
                          l10n.transcriptErrSignIn,
                          style: PolyglotTypography.uiLabel(
                            colors.accentOnPrimary,
                            size: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (widget.error.isAuthError)
                  SizedBox(
                    height: 28,
                    child: PolyglotChip(
                      onTap: _copyLoginCommand,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      borderRadius: 7,
                      backgroundColor: colors.bgCanvas,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              '\$ ${widget.loginCommand}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.monoBadge(
                                colors.textPrimary,
                                size: 11.5,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          if (_copied) ...[
                            Icon(
                              PolyglotIcons.check,
                              size: 12,
                              color: colors.statusOk,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            _copied ? l10n.commonCopied : l10n.commonCopy,
                            style: PolyglotTypography.uiLabel(
                              _copied ? colors.statusOk : colors.accentPrimary,
                              size: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                SizedBox(
                  height: 28,
                  child: PolyglotChip(
                    onTap: widget.onRetry,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    borderRadius: 7,
                    backgroundColor:
                        widget.error.isAuthError && widget.onSignIn != null
                        ? colors.bgHover
                        : colors.accentPrimary,
                    child: Center(
                      child: Text(
                        retryLabel,
                        style: PolyglotTypography.uiLabel(
                          widget.error.isAuthError && widget.onSignIn != null
                              ? colors.textPrimary
                              : colors.accentOnPrimary,
                          size: 12,
                        ),
                      ),
                    ),
                  ),
                ),
                if (widget.onOpenNetworkSettings != null &&
                    (proxyDiagnostic != null || widget.error.isAuthError))
                  SizedBox(
                    height: 28,
                    child: PolyglotChip(
                      onTap: widget.onOpenNetworkSettings,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      borderRadius: 7,
                      backgroundColor: proxyDiagnosticIsWarning
                          ? colors.statusDanger.withValues(alpha: 0.14)
                          : colors.bgHover,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.lan_outlined,
                            size: 13,
                            color: proxyDiagnosticIsWarning
                                ? colors.statusDanger
                                : colors.textSecondary,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            l10n.transcriptErrNetworkSettings,
                            style: PolyglotTypography.uiLabel(
                              proxyDiagnosticIsWarning
                                  ? colors.statusDanger
                                  : colors.textSecondary,
                              size: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (widget.onCopyDiagnostics != null)
                  SizedBox(
                    height: 28,
                    child: PolyglotChip(
                      onTap: _copyDiagnostics,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      borderRadius: 7,
                      backgroundColor: colors.bgHover,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_copiedDiagnostics) ...[
                            Icon(
                              PolyglotIcons.check,
                              size: 12,
                              color: colors.statusOk,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            _copiedDiagnostics
                                ? l10n.settingsDiagnosticsCopied
                                : l10n.settingsDiagnosticsCopy,
                            style: PolyglotTypography.uiLabel(
                              _copiedDiagnostics
                                  ? colors.statusOk
                                  : colors.textSecondary,
                              size: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (widget.showLogButton)
                  SizedBox(
                    height: 28,
                    child: PolyglotChip(
                      onTap: widget.onOpenLog,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      borderRadius: 7,
                      backgroundColor: colors.bgHover,
                      child: Center(
                        child: Text(
                          l10n.transcriptErrOpenLog,
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
