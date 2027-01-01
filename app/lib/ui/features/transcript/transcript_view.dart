import 'dart:async';
import 'dart:math' as math;

import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart'
    show
        CollapsedHostTurnPillItem,
        SingleHostTurnItem,
        WorkspacePathCatalog,
        projectHostTurnTimeline;
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart'
    show PolyglotSessionPortalTarget;

import '../../../agents/agent_registry.dart';
import '../../../agents/composer_attachment.dart';
import '../../../infra/desktop_window.dart';
import '../../../infra/file_preview_loader.dart';
import '../../../infra/hub_protocol.dart';
import '../../../services/app_settings.dart';
import '../../../services/composer_history_service.dart';
import '../../../services/shell_assistant_service.dart';
import '../../../services/skills_registry.dart';
import '../../../services/workspace_service.dart';
import '../../../session/goal_format.dart';
import '../../../session/session_controller.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_theme.dart';
import '../composer/broadcast_config_tray.dart';
import '../composer/composer_overlays.dart';
import '../graph/branch_dialogs.dart';
import '../preview/image_lightbox_dialog.dart';
import 'controllers/transcript_scroll_coordinator.dart';
import 'controllers/transcript_search_coordinator.dart';
import 'markdown_view.dart';
import 'thought_row.dart';
import 'tool_call_row.dart';
import 'transcript_search_bar.dart';
import 'transcript_selection.dart';
import 'widgets/assistant_message_card.dart';
import 'widgets/child_completion_capsule.dart';
import 'widgets/compaction_divider.dart';
import 'widgets/error_banner.dart';
import 'widgets/host_turn_capsule.dart';
import 'widgets/local_shell_card.dart';
import 'widgets/merged_branch_group_card.dart';
import 'widgets/remote_catalog_detail_widgets.dart';
import 'widgets/transcript_bottom_dock.dart';
import 'widgets/transcript_entry_primitives.dart';
import 'widgets/transcript_history_pagination_pill.dart';
import 'widgets/transcript_user_turn_block.dart';

/// Document-style streaming transcript paired with approval bar & docked composer.
final class TranscriptView extends StatefulWidget {
  const TranscriptView({
    super.key,
    required this.controller,
    required this.composerController,
    required this.composerFocusNode,
    required this.recentWorkspaces,
    this.workspacePathCatalog = WorkspacePathCatalog.empty,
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
    this.showChainOfThought = true,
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
    this.onOpenSessionPortal,
    this.resolveNodeName,
    this.hostDeviceName,
    this.onReadingPositionChanged,
    this.showTelemetryStatusBar = true,
  });

  final SessionController controller;
  final TextEditingController composerController;
  final FocusNode composerFocusNode;
  final List<WorkspaceEntry> recentWorkspaces;
  final WorkspacePathCatalog workspacePathCatalog;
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
  final bool showChainOfThought;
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
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;

  /// Optional resolver turning a raw `sourceNodeId` (paired peer ID or local
  /// engine ID) into a human-friendly node display name for child-completion
  /// capsules.
  final String? Function(String nodeId)? resolveNodeName;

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
  late final TranscriptScrollCoordinator _scrollCoordinator =
      TranscriptScrollCoordinator(
        isMounted: () => mounted,
        selectionPausesAutoScroll: () => _selectionPausesAutoScroll,
      );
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
  ValueChanged<PolyglotSessionPortalTarget>?
  get _effectiveSessionPortalHandler {
    if (widget.onOpenSessionPortal != null) return widget.onOpenSessionPortal;
    if (widget.onOpenSession == null && widget.onOpenTurnGraph == null) {
      return null;
    }
    return (target) {
      if (target.hasBranch && widget.onOpenTurnGraph != null) {
        widget.onOpenTurnGraph!(target.sessionId, target.branchId);
        return;
      }
      if (target.hasSession && widget.onOpenSession != null) {
        widget.onOpenSession!(target.sessionId!);
      }
    };
  }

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
  final TranscriptSearchCoordinator _searchCoordinator =
      TranscriptSearchCoordinator();
  int _lastEntryCount = 0;
  String? _lastFirstEntryId;
  bool _readingReportScheduled = false;
  String? _lastReportedEntryId;
  bool _lastReportedAtBottom = true;

  void _resetAnchorFor(int entryCount) {
    _scrollCoordinator.resetAnchorFor(
      entryCount: entryCount,
      hasMoreBefore: widget.controller.state.hasMoreBefore,
    );
  }

  GlobalKey _keyForEntry(String entryId) => _entryKeys.putIfAbsent(
    entryId,
    () => GlobalKey(debugLabel: 'transcript-entry-$entryId'),
  );

  static List<TranscriptDisplayRow> _buildDisplayRows(
    List<TranscriptEntry> entries, {
    bool showChainOfThought = true,
  }) {
    final projected = projectHostTurnTimeline<TranscriptEntry>(
      entries,
      turnMetaOf: (e) => e.turnMeta,
      idOf: (e) => e.id,
    );
    final rows = <TranscriptDisplayRow>[];
    var pIdx = 0;
    while (pIdx < projected.length) {
      final item = projected[pIdx];
      switch (item) {
        case final CollapsedHostTurnPillItem<TranscriptEntry> pill:
          rows.add(
            HostTurnGroupDisplayRow(
              hostTurnId: pill.hostTurnId,
              turnMeta: pill.turnMeta,
              entries: pill.entries,
              firstEntryIndex: pill.firstIndex,
            ),
          );
          pIdx++;
        case final SingleHostTurnItem<TranscriptEntry> single:
          final entry = single.entry;
          if (!showChainOfThought && entry is ThoughtEntry) {
            pIdx++;
            continue;
          }
          final mg = entry is AssistantMessageEntry
              ? entry.mergeGroupId?.trim()
              : null;
          if (mg != null && mg.isNotEmpty) {
            final grouped = <AssistantMessageEntry>[
              entry as AssistantMessageEntry,
            ];
            var j = pIdx + 1;
            while (j < projected.length) {
              final nextItem = projected[j];
              if (nextItem is SingleHostTurnItem<TranscriptEntry> &&
                  nextItem.entry is AssistantMessageEntry &&
                  (nextItem.entry as AssistantMessageEntry)
                          .mergeGroupId
                          ?.trim() ==
                      mg) {
                grouped.add(nextItem.entry as AssistantMessageEntry);
                j++;
              } else {
                break;
              }
            }
            if (grouped.length >= 2) {
              rows.add(
                MergedGroupDisplayRow(
                  mergeGroupId: mg,
                  messages: List<AssistantMessageEntry>.unmodifiable(grouped),
                  firstEntryIndex: single.index,
                ),
              );
              pIdx = j;
              continue;
            }
          }
          rows.add(
            SingleEntryDisplayRow(entry: entry, entryIndex: single.index),
          );
          pIdx++;
      }
    }
    return rows;
  }

  @override
  void initState() {
    super.initState();
    _pendingForkAnchor = widget.externalForkAnchor;
    final entries = widget.controller.state.activeMainlineEntries;
    final rows = _buildDisplayRows(
      entries,
      showChainOfThought: widget.showChainOfThought,
    );
    _lastEntryCount = rows.length;
    _lastFirstEntryId = _firstVisibleRowEntryId(rows);
    _knownUpToIndex = rows.length;
    _resetAnchorFor(rows.length);
    _scrollCoordinator.controller.addListener(_onScrollPositionChanged);
    widget.controller.addListener(_onSessionChanged);
    if (widget.isSearchOpen) {
      _applyIncomingSearchRequest(focusField: true);
    } else if (rows.isNotEmpty) {
      _scrollCoordinator.scheduleJumpToBottom();
    }
  }

  @override
  void didUpdateWidget(covariant TranscriptView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      collapseAllRemoteExpandedEntries(oldWidget.controller, _expandedEntryIds);
      oldWidget.controller.removeListener(_onSessionChanged);
      widget.controller.addListener(_onSessionChanged);
      final entries = widget.controller.state.activeMainlineEntries;
      final rows = _buildDisplayRows(
        entries,
        showChainOfThought: widget.showChainOfThought,
      );
      _lastEntryCount = rows.length;
      _lastFirstEntryId = _firstVisibleRowEntryId(rows);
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
      _scrollCoordinator.pinnedToBottom = !widget.isSearchOpen;
      _scrollCoordinator.jumpToProgrammatic(0.0);
      if (widget.isSearchOpen) {
        _applyIncomingSearchRequest(focusField: true);
      } else if (rows.isNotEmpty) {
        _scrollCoordinator.scheduleJumpToBottom();
      }
      return;
    }

    if (oldWidget.showChainOfThought != widget.showChainOfThought) {
      final entries = widget.controller.state.activeMainlineEntries;
      final rows = _buildDisplayRows(
        entries,
        showChainOfThought: widget.showChainOfThought,
      );
      _lastEntryCount = rows.length;
      _knownUpToIndex = rows.length;
      _scrollCoordinator.clampAnchorTo(rows.length);
      if (widget.isSearchOpen && _searchController.text.trim().isNotEmpty) {
        _recomputeSearchMatches(scrollToActive: false);
      }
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
      _searchCoordinator.clear();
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
    collapseAllRemoteExpandedEntries(widget.controller, _expandedEntryIds);
    _quoteHighlightTimer?.cancel();
    _entryKeys.clear();
    _selectedTextByEntryId.clear();
    _expandedEntryIds.clear();
    _revealedDynamicIds.clear();
    _selectionDelegate.dispose();
    _localAttachmentInbox.dispose();
    widget.controller.removeListener(_onSessionChanged);
    _searchCoordinator.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollCoordinator.controller.removeListener(_onScrollPositionChanged);
    _scrollCoordinator.dispose();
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
    bool resetIndex = false,
  }) {
    final entries = widget.controller.state.activeMainlineEntries;
    final searchableEntries = entries
        .where(
          (e) =>
              e.turnMeta?.effectivePresentation != TurnPresentation.hidden &&
              (widget.showChainOfThought || e is! ThoughtEntry),
        )
        .toList(growable: false);
    final target = _searchCoordinator.recompute(
      entries: searchableEntries,
      query: _searchController.text,
      preferredEntryId: preferredEntryId,
      resetIndex: resetIndex,
    );
    _entryKeys.clear();
    if (scrollToActive && target != null) {
      _scrollCoordinator.pinnedToBottom = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToMatch(target);
      });
    }
  }

  void _onSearchQueryChanged(String value) {
    setState(() {
      _recomputeSearchMatches(scrollToActive: true, resetIndex: true);
    });
  }

  void _jumpToNextMatch() {
    final target = _searchCoordinator.next();
    if (target == null) return;
    setState(() {});
    _scrollToMatch(target);
  }

  void _jumpToPreviousMatch() {
    final target = _searchCoordinator.previous();
    if (target == null) return;
    setState(() {});
    _scrollToMatch(target);
  }

  void _scrollToMatch(InThreadMatch match) {
    _scrollCoordinator.pinnedToBottom = false;
    final entries = widget.controller.state.activeMainlineEntries;
    final rows = _buildDisplayRows(
      entries,
      showChainOfThought: widget.showChainOfThought,
    );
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
      _scrollCoordinator.trackProgrammaticFuture(
        Scrollable.ensureVisible(
          entryContext,
          duration: PolyglotMotion.normal(context),
          curve: PolyglotMotion.easeOut,
          alignment: 0.25,
        ),
      );
      return;
    }
    if (!_scrollCoordinator.controller.hasClients || rows.isEmpty) return;
    if (_scrollCoordinator.bottomAnchored ||
        rows.length > TranscriptScrollCoordinator.bottomAnchorThreshold) {
      // O(1) viewport re-anchor: places the matched entry at the anchor seam
      // without linearly laying out thousands of intermediate entries.
      setState(() {
        _scrollCoordinator.anchorToRow(targetRowIndex, rows.length);
      });
      _scrollCoordinator.jumpToProgrammatic(0.0);
    } else {
      final maxExtent = _scrollCoordinator.controller.position.maxScrollExtent;
      final ratio = rows.length <= 1
          ? 0.0
          : (targetRowIndex / (rows.length - 1)).clamp(0.0, 1.0);
      _scrollCoordinator.jumpToProgrammatic(maxExtent * ratio);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx =
          _entryKeys[targetKeyId]?.currentContext ??
          _entryKeys[match.entryId]?.currentContext;
      if (ctx != null) {
        _scrollCoordinator.trackProgrammaticFuture(
          Scrollable.ensureVisible(
            ctx,
            duration: PolyglotMotion.fast(context),
            curve: PolyglotMotion.easeOut,
            alignment: 0.25,
          ),
        );
      }
    });
  }

  void _onScrollPositionChanged() {
    if (_activeUnifiedSelectedText.isNotEmpty || _isDraggingSelection) {
      _selectionDelegate.layoutDidChange();
    }
    _scrollCoordinator.maybeAutoLoadOlderEntries(
      state: widget.controller.state,
      onLoadOlder: widget.controller.loadOlderEntries,
    );
  }

  void _scheduleReportReadingPosition() {
    if (widget.onReadingPositionChanged == null || _readingReportScheduled) {
      return;
    }
    _readingReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _readingReportScheduled = false;
      if (!mounted || widget.onReadingPositionChanged == null) return;
      final atBottom = _scrollCoordinator.isNearBottom();
      String? resolvedEntryId;
      if (atBottom) {
        final entries = widget.controller.state.entries;
        for (var i = entries.length - 1; i >= 0; i--) {
          final e = entries[i];
          if (e.branchId == null &&
              e.subagentId == null &&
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
                  e.subagentId == null &&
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

  void _onSessionChanged() {
    final entries = widget.controller.state.activeMainlineEntries;
    final rows = _buildDisplayRows(
      entries,
      showChainOfThought: widget.showChainOfThought,
    );
    final count = rows.length;
    final currentFirstId = _firstVisibleRowEntryId(rows);
    if (_lastEntryCount == 0 && count > 2) {
      // Bulk history hydration (e.g. restored session loaded asynchronously)
      // opens directly at the latest turn without replaying reveal animations.
      _knownUpToIndex = count;
      _revealedDynamicIds.clear();
      _resetAnchorFor(count);
      _lastEntryCount = count;
      _lastFirstEntryId = currentFirstId;
      _scrollCoordinator.pinnedToBottom = true;
      _scrollCoordinator.scheduleJumpToBottom();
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
        _scrollCoordinator.shiftAnchorOnPrepend(prependedCount, count);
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
    _scrollCoordinator.clampAnchorTo(count);

    final hasNewEntry = count > _lastEntryCount;
    final appendedUserPrompt =
        hasNewEntry &&
        entries.isNotEmpty &&
        entries.last is UserPromptEntry &&
        entries.last.turnMeta?.isHost != true;
    _lastEntryCount = count;
    _lastFirstEntryId = currentFirstId;

    if (widget.isSearchOpen && _searchController.text.trim().isNotEmpty) {
      _recomputeSearchMatches(scrollToActive: false);
    }

    if (appendedUserPrompt) {
      _activeUnifiedSelectedText = '';
      _isDraggingSelection = false;
      _scrollCoordinator.pinnedToBottom = true;
    }

    if (!_scrollCoordinator.pinnedToBottom || _selectionPausesAutoScroll) {
      return;
    }
    if (!hasNewEntry && !widget.controller.state.isBusy) return;

    final smooth =
        appendedUserPrompt || (hasNewEntry && !widget.controller.state.isBusy);
    _scrollCoordinator.scheduleScrollToBottom(
      smooth: smooth,
      resolveSmoothDuration: () => PolyglotMotion.fast(context),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final state = widget.controller.state;
        final entries = state.activeMainlineEntries;
        final displayRows = _buildDisplayRows(
          entries,
          showChainOfThought: widget.showChainOfThought,
        );
        final error = state.error;
        final pending = state.pendingPermission;

        final activeMatchedEntryId = widget.isSearchOpen
            ? _searchCoordinator.activeMatchedEntryId
            : null;
        final matchedEntryIds = widget.isSearchOpen
            ? _searchCoordinator.matchedEntryIds
            : const <String>{};

        final bottomAnchored = _scrollCoordinator.bottomAnchored;
        final effectiveAnchor = bottomAnchored
            ? _scrollCoordinator.anchorIndex.clamp(0, displayRows.length)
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
              case final SingleEntryDisplayRow single:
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
              case final MergedGroupDisplayRow group:
                item = MergedBranchGroupCard(
                  state: state,
                  entries: entries,
                  group: group,
                  workspacePath: state.workspacePath,
                  agentRegistry: widget.agentRegistry,
                  expandedEntryIds: _expandedEntryIds,
                  selectedTextByEntryId: _selectedTextByEntryId,
                  showChainOfThought: widget.showChainOfThought,
                  sideBySide:
                      _mergedGroupSideBySide[group.mergeGroupId] ?? true,
                  onSideBySideChanged: (next) => setState(
                    () => _mergedGroupSideBySide[group.mergeGroupId] = next,
                  ),
                  onEnqueueTurnQuote: _enqueueTurnQuote,
                  onOpenDiffInReview: widget.onOpenDiffInReview,
                  onOpenTurnGraph: widget.onOpenTurnGraph,
                  onOpenSessionPortal: _effectiveSessionPortalHandler,
                  onOpenFileLink: widget.onOpenFileLink,
                  onOpenImageLightbox: widget.onOpenImageLightbox,
                  remoteFileLoader: widget.remoteFileLoader,
                );
              case final HostTurnGroupDisplayRow hostGroup:
                item = HostTurnCapsule(
                  key: ValueKey<String>(hostGroup.primaryId),
                  group: hostGroup,
                  initialExpanded: _expandedEntryIds.contains(
                    hostGroup.primaryId,
                  ),
                  onExpandedChanged: (expanded) => expanded
                      ? _expandedEntryIds.add(hostGroup.primaryId)
                      : _expandedEntryIds.remove(hostGroup.primaryId),
                  buildEntry: (entry, entryIdx) => _buildEntry(
                    state,
                    entries,
                    entryIdx,
                    entry,
                    state.workspacePath,
                    isSessionBusy: state.isBusy,
                    activeGoal: state.activeGoal,
                  ),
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
            item = StreamingIndicator(
              isConnecting: state.status == SessionStatus.connecting,
              isGoalRun:
                  _isActiveTurnGoalRun(entries) ||
                  state.activeGoal?.status == GoalStatus.active,
              activeGoal: state.activeGoal,
              recoveryNotice: state.recoveryNotice,
            );
            revealKey = const ValueKey<String>('__streaming__');
          } else {
            item = ErrorBanner(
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
              ? EntryReveal(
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
                                  showChainOfThought: widget.showChainOfThought,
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
                    onPointerSignal: _scrollCoordinator.onPointerSignal,
                    onPointerPanZoomUpdate:
                        _scrollCoordinator.onPointerPanZoomUpdate,
                    child: NotificationListener<ScrollMetricsNotification>(
                      onNotification:
                          _scrollCoordinator.onScrollMetricsNotification,
                      child: NotificationListener<ScrollNotification>(
                        onNotification: (n) =>
                            _scrollCoordinator.onScrollNotification(
                              n,
                              onPositionActivity:
                                  _scheduleReportReadingPosition,
                            ),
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
                                controller: _scrollCoordinator.controller,
                                center: bottomAnchored ? _centerKey : null,
                                anchor: bottomAnchored ? 1.0 : 0.0,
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
                                          child: TranscriptHistoryPaginationPill(
                                            state: state,
                                            onLoadOlder: () => unawaited(
                                              widget.controller
                                                  .loadOlderEntries(),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (bottomAnchored && effectiveAnchor > 0)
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
                                    key: bottomAnchored ? _centerKey : null,
                                    padding: EdgeInsets.fromLTRB(
                                      32,
                                      (bottomAnchored && effectiveAnchor > 0)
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
                        matchCount: _searchCoordinator.matchCount,
                        activeMatchIndex: _searchCoordinator.activeMatchIndex,
                        onQueryChanged: _onSearchQueryChanged,
                        onNext: _jumpToNextMatch,
                        onPrevious: _jumpToPreviousMatch,
                        onClose: () => widget.onCloseSearch?.call(),
                      ),
                    ),
                ],
              ),
            ),
            TranscriptBottomDock(
              controller: widget.controller,
              composerController: widget.composerController,
              composerFocusNode: widget.composerFocusNode,
              state: state,
              recentWorkspaces: widget.recentWorkspaces,
              onOpenDiffInReview: widget.onOpenDiffInReview,
              effectiveAttachmentInbox: _effectiveAttachmentInbox,
              pendingForkAnchor: _pendingForkAnchor,
              onCancelFork: () => setState(() => _pendingForkAnchor = null),
              onExecuteInlineFork: _executeInlineFork,
              agentRegistry: widget.agentRegistry,
              onSelectModel: widget.onSelectModel,
              onSwitchProviderModel: widget.onSwitchProviderModel,
              onAddCustomAgent: widget.onAddCustomAgent,
              onSelectThoughtLevel: widget.onSelectThoughtLevel,
              onToggleFastMode: widget.onToggleFastMode,
              onSelectMode: widget.onSelectMode,
              onToggleCollaborationPlan: widget.onToggleCollaborationPlan,
              onOpenUsage: widget.onOpenUsage,
              busySubmitBehavior: widget.busySubmitBehavior,
              defaultBroadcastSingleRound: widget.defaultBroadcastSingleRound,
              defaultBranchReturnPolicy: widget.defaultBranchReturnPolicy,
              savedBroadcastTargets: widget.savedBroadcastTargets,
              onSavedBroadcastTargetsChanged:
                  widget.onSavedBroadcastTargetsChanged,
              requireBranchBypassConsent: widget.requireBranchBypassConsent,
              onDismissBranchBypassConsent: widget.onDismissBranchBypassConsent,
              skillsRegistry: widget.skillsRegistry,
              onUniversalCommand: widget.onUniversalCommand,
              droppedFilesStream: widget.droppedFilesStream,
              availableSessions: widget.availableSessions,
              existingSessionIds: widget.existingSessionIds,
              shellAssistant: widget.shellAssistant,
              remoteShellTargetLabel: widget.remoteShellTargetLabel,
              remoteAgents: widget.remoteAgents,
              remoteSkills: widget.remoteSkills,
              remoteCommands: widget.remoteCommands,
              onUploadRemoteFile: widget.onUploadRemoteFile,
              onAbortRemoteFileTransfer: widget.onAbortRemoteFileTransfer,
              inputHistory: widget.inputHistory,
              showTelemetryStatusBar: widget.showTelemetryStatusBar,
            ),
          ],
        );

        return wrapTranscriptPermissionShortcuts(
          pending: pending,
          controller: widget.controller,
          composerController: widget.composerController,
          child: body,
        );
      },
    );
  }

  void _setExp(String id, bool exp, {String? trace}) =>
      toggleRemoteTranscriptEntryExpanded(
        widget.controller, _expandedEntryIds, id, exp, traceEntryId: trace,
      );

  RemoteCatalogEntryBinding? _rcBind(SessionSnapshot s, String id, {String? trace}) =>
      buildRemoteCatalogBinding(
        widget.controller, s, id,
        traceEntryId: trace, onOpenImageLightbox: widget.onOpenImageLightbox,
      );

  Widget _buildEntry(
    SessionSnapshot state,
    List<TranscriptEntry> entries,
    int index,
    TranscriptEntry entry,
    String workspacePath, {
    required bool isSessionBusy,
    GoalSnapshot? activeGoal,
  }) => switch (entry) {
    final UserPromptEntry prompt => TranscriptUserTurnBlock(
      controller: widget.controller,
      state: state,
      entries: entries,
      prompt: prompt,
      workspacePath: workspacePath,
      workspacePathCatalog: widget.workspacePathCatalog,
      hostDeviceName: widget.hostDeviceName,
      showImageThumbnails: widget.showImageThumbnails,
      showChainOfThought: widget.showChainOfThought,
      agentRegistry: widget.agentRegistry,
      onOpenFileLink: widget.onOpenFileLink,
      onOpenImageLightbox: widget.onOpenImageLightbox,
      remoteFileLoader: widget.remoteFileLoader,
      onJumpToEntry: _jumpToQuotedEntry,
      onOpenSession: widget.onOpenSession,
      existingSessionIds: widget.existingSessionIds,
      onForkFromPrompt: () => _startInlineForkFromPrompt(entries, prompt),
      onResetMainlineHere: () => unawaited(_resetMainlineFromPromptCard(prompt)),
      onOpenTurnGraph: widget.onOpenTurnGraph,
      onOpenSessionPortal: _effectiveSessionPortalHandler,
      resolveNodeName: widget.resolveNodeName,
      onEnqueueTurnQuote: _enqueueTurnQuote,
      onOpenDiffInReview: widget.onOpenDiffInReview,
    ),
    final ProviderHandoffEntry handoff => ProviderHandoffDivider(
      entry: handoff,
    ),
    final CompactionEntry compaction => CompactionBoundaryDivider(
      key: ValueKey<String>(compaction.id),
      entry: compaction,
    ),
    final ChildCompletionEntry childCompletion => ChildCompletionCapsule(
      key: ValueKey<String>(childCompletion.id),
      entry: childCompletion,
      resolvedNodeName:
          widget.resolveNodeName?.call(childCompletion.sourceNodeId),
      onOpenSessionPortal: _effectiveSessionPortalHandler,
      initialExpanded: _expandedEntryIds.contains(childCompletion.id),
      onExpandedChanged: (e) => e
          ? _expandedEntryIds.add(childCompletion.id)
          : _expandedEntryIds.remove(childCompletion.id),
    ),
    final LocalShellEntry shell => LocalShellCard(
      key: ValueKey<String>(shell.id),
      entry: shell,
      initialExpanded: widget.controller.isRemoteMirror ? _expandedEntryIds.contains(shell.id) : null,
      onExpandedChanged: (e) => _setExp(shell.id, e),
      remoteCatalog: _rcBind(state, shell.id),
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
      onOpenImage: (urlOrPath) => openTranscriptImageTarget(
        urlOrPath,
        workspacePath: workspacePath,
        onOpenFileLink: widget.onOpenFileLink,
        onOpenImageLightbox: widget.onOpenImageLightbox,
      ),
      remoteFileLoader: widget.remoteFileLoader,
      remoteCatalog: _rcBind(state, thought.id),
      initialExpanded: _expandedEntryIds.contains(thought.id),
      onExpandedChanged: (e) => _setExp(thought.id, e),
    ),
    final AssistantMessageEntry message => AssistantMessageCard(
      state: state,
      entries: entries,
      index: index,
      message: message,
      workspacePath: workspacePath,
      workspacePathCatalog: widget.workspacePathCatalog,
      isSessionBusy: isSessionBusy,
      activeGoal: activeGoal,
      isActiveTurnGoalRun:
          activeGoal?.status == GoalStatus.complete &&
          _isActiveTurnGoalRun(entries),
      agentRegistry: widget.agentRegistry,
      expandedEntryIds: _expandedEntryIds,
      selectedTextByEntryId: _selectedTextByEntryId,
      showChainOfThought: widget.showChainOfThought,
      buildCopyText: () => _collectTurnAssistantText(
        widget.controller.state.activeMainlineEntries,
        index,
      ),
      onEnqueueTurnQuote: _enqueueTurnQuote,
      onOpenDiffInReview: widget.onOpenDiffInReview,
      onOpenTurnGraph: widget.onOpenTurnGraph,
      onOpenSessionPortal: _effectiveSessionPortalHandler,
      onOpenFileLink: widget.onOpenFileLink,
      onOpenImageLightbox: widget.onOpenImageLightbox,
      remoteFileLoader: widget.remoteFileLoader,
      onTraceExpandedChanged: (t, e) => _setExp(message.id, e, trace: t),
      remoteCatalogForTrace: (t) => _rcBind(state, message.id, trace: t),
    ),
    final ToolCallEntry tool => ToolCallRow(
      key: ValueKey<String>(tool.id),
      entry: tool,
      workspacePath: workspacePath,
      workspacePathCatalog: widget.workspacePathCatalog,
      initialExpanded: _expandedEntryIds.contains(tool.id),
      onExpandedChanged: (e) => _setExp(tool.id, e),
      remoteCatalog: _rcBind(state, tool.id),
      onOpenDiffInReview: widget.onOpenDiffInReview,
      onOpenTurnGraph: widget.onOpenTurnGraph,
      onOpenSessionPortal: _effectiveSessionPortalHandler,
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

  static String? _firstVisibleRowEntryId(List<TranscriptDisplayRow> rows) =>
      rows.isNotEmpty && rows.first.entryIds.isNotEmpty
      ? rows.first.entryIds.first
      : null;

  String _collectTurnAssistantText(
    List<TranscriptEntry> entries,
    int endIndex,
  ) {
    final anchorMeta = entries[endIndex].turnMeta;
    final anchorIsHost = anchorMeta?.isHost ?? false;
    final anchorHostTurnId = anchorMeta?.hostTurnId;
    var start = endIndex;
    for (var i = endIndex - 1; i >= 0; i--) {
      final e = entries[i];
      if ((e.turnMeta?.isHost ?? false) != anchorIsHost ||
          e.turnMeta?.hostTurnId != anchorHostTurnId) {
        break;
      }
      if (e is UserPromptEntry ||
          e is ProviderHandoffEntry ||
          e is CompactionEntry ||
          e is ChildCompletionEntry) {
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
      if (entry is UserPromptEntry && entry.turnMeta?.isHost != true) {
        return GoalPromptFormat.parseGoalTask(entry.text) != null;
      }
    }
    return false;
  }
}
