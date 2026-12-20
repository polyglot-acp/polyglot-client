import 'package:material_ui/material_ui.dart';

import '../../services/app_settings.dart';
import '../features/composer/broadcast_config_tray.dart';
import '../features/preview/preview_plugin.dart';
import 'context_panel.dart';
import 'sidebar_panel.dart';

/// Identifies which side panel was most recently opened when narrow window
/// widths force single-floating-panel exclusivity.
enum ShellPanelSide { sidebar, context }

/// Computed responsive panel visibility and clamped widths for the three-pane
/// shell at a given viewport width.
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell.build` so width
/// clamping and docked-vs-floating rules are deterministic and unit-testable.
final class ShellPanelLayoutMetrics {
  const ShellPanelLayoutMetrics({
    required this.floatPanels,
    required this.effectiveSidebarOpen,
    required this.effectiveContextOpen,
    required this.sidebarWidth,
    required this.sidebarMax,
    required this.contextPanelWidth,
    required this.contextMax,
  });

  static const double dockSinglePanelMinWidth = 920;
  static const double dockBothPanelsMinWidth = 1080;
  static const double minCenterWidth = 360;

  final bool floatPanels;
  final bool effectiveSidebarOpen;
  final bool effectiveContextOpen;
  final double sidebarWidth;
  final double sidebarMax;
  final double contextPanelWidth;
  final double contextMax;
}

/// Coordinates shell panel visibility, responsive floating/docked layout
/// clamping, panel resize drag state, context tab routing, preview/review/graph
/// focus revisions, in-thread search state, and command palette visibility.
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell` so layout and
/// cross-pane navigation state are cohesive and independently testable.
final class ShellLayoutCoordinator extends ChangeNotifier {
  double _lastShellWidth = 1200;
  bool _sidebarOpen = false;
  bool _contextPanelOpen = false;
  ShellPanelSide _lastOpenedPanel = ShellPanelSide.context;
  double? _draggingSidebarWidth;
  double? _draggingContextPanelWidth;
  ContextPanelTab _contextPanelTab = ContextPanelTab.plan;

  String? _focusedReviewToolCallId;
  int _reviewFocusRevision = 0;
  String? _focusedBranchId;
  int _branchFocusRevision = 0;
  String? _directJumpEntryId;
  int _directJumpRevision = 0;
  ComposerForkAnchor? _pendingForkAnchor;
  int _pendingForkRevision = 0;
  FilePreviewRequest? _activePreviewRequest;
  int _previewRequestRevision = 0;

  bool _paletteOpen = false;
  bool _transcriptSearchOpen = false;
  String? _transcriptSearchQuery;
  String? _transcriptJumpEntryId;
  int _transcriptSearchEpoch = 0;

  double get lastShellWidth => _lastShellWidth;
  bool get sidebarOpen => _sidebarOpen;
  bool get contextPanelOpen => _contextPanelOpen;
  ShellPanelSide get lastOpenedPanel => _lastOpenedPanel;
  double? get draggingSidebarWidth => _draggingSidebarWidth;
  double? get draggingContextPanelWidth => _draggingContextPanelWidth;
  bool get isResizingAnyPanel =>
      _draggingSidebarWidth != null || _draggingContextPanelWidth != null;
  ContextPanelTab get contextPanelTab => _contextPanelTab;

  String? get focusedReviewToolCallId => _focusedReviewToolCallId;
  int get reviewFocusRevision => _reviewFocusRevision;
  String? get focusedBranchId => _focusedBranchId;
  int get branchFocusRevision => _branchFocusRevision;
  String? get directJumpEntryId => _directJumpEntryId;
  int get directJumpRevision => _directJumpRevision;
  ComposerForkAnchor? get pendingForkAnchor => _pendingForkAnchor;
  int get pendingForkRevision => _pendingForkRevision;
  FilePreviewRequest? get activePreviewRequest => _activePreviewRequest;
  int get previewRequestRevision => _previewRequestRevision;

  bool get paletteOpen => _paletteOpen;
  bool get transcriptSearchOpen => _transcriptSearchOpen;
  String? get transcriptSearchQuery => _transcriptSearchQuery;
  String? get transcriptJumpEntryId => _transcriptJumpEntryId;
  int get transcriptSearchEpoch => _transcriptSearchEpoch;

  /// Records the latest viewport width during `LayoutBuilder` without
  /// triggering a synchronous rebuild notification.
  void recordShellWidth(double width) {
    _lastShellWidth = width;
  }

  bool isFloatingAt(double width) =>
      width < ShellPanelLayoutMetrics.dockSinglePanelMinWidth ||
      (_sidebarOpen &&
          _contextPanelOpen &&
          width < ShellPanelLayoutMetrics.dockBothPanelsMinWidth);

  bool effectiveSidebarOpenAt(double width) {
    final floatPanels = isFloatingAt(width);
    return _sidebarOpen &&
        (!floatPanels ||
            !(_sidebarOpen && _contextPanelOpen) ||
            _lastOpenedPanel == ShellPanelSide.sidebar);
  }

  bool effectiveContextOpenAt(double width) {
    final floatPanels = isFloatingAt(width);
    return _contextPanelOpen &&
        (!floatPanels ||
            !(_sidebarOpen && _contextPanelOpen) ||
            _lastOpenedPanel == ShellPanelSide.context);
  }

  /// Computes docked-vs-floating panel visibility and clamped panel widths for
  /// [availableWidth] and current [settings].
  ShellPanelLayoutMetrics computeMetrics(
    double availableWidth,
    AppSettings settings,
  ) {
    final floatPanels = isFloatingAt(availableWidth);
    final effectiveSidebarOpen = effectiveSidebarOpenAt(availableWidth);
    final effectiveContextOpen = effectiveContextOpenAt(availableWidth);
    final desiredSidebar = _draggingSidebarWidth ?? settings.sidebarWidth;
    final desiredContext =
        _draggingContextPanelWidth ?? settings.contextPanelWidth;

    final double sidebarMax = floatPanels
        ? (availableWidth - 48).clamp(
            SidebarPanel.minWidth,
            SidebarPanel.maxWidth,
          )
        : (availableWidth -
                  ShellPanelLayoutMetrics.minCenterWidth -
                  (effectiveContextOpen ? ContextPanel.minWidth : 0))
              .clamp(SidebarPanel.minWidth, SidebarPanel.maxWidth);
    final sidebarWidth = desiredSidebar.clamp(
      SidebarPanel.minWidth,
      sidebarMax,
    );

    final double contextMax = floatPanels
        ? (availableWidth - 48).clamp(
            ContextPanel.minWidth,
            ContextPanel.maxWidth,
          )
        : (availableWidth -
                  ShellPanelLayoutMetrics.minCenterWidth -
                  (effectiveSidebarOpen ? sidebarWidth : 0))
              .clamp(ContextPanel.minWidth, ContextPanel.maxWidth);
    final contextPanelWidth = desiredContext.clamp(
      ContextPanel.minWidth,
      contextMax,
    );

    return ShellPanelLayoutMetrics(
      floatPanels: floatPanels,
      effectiveSidebarOpen: effectiveSidebarOpen,
      effectiveContextOpen: effectiveContextOpen,
      sidebarWidth: sidebarWidth,
      sidebarMax: sidebarMax,
      contextPanelWidth: contextPanelWidth,
      contextMax: contextMax,
    );
  }

  void toggleSidebar() {
    final currentlyVisible = effectiveSidebarOpenAt(_lastShellWidth);
    _sidebarOpen = !currentlyVisible;
    if (_sidebarOpen) {
      _lastOpenedPanel = ShellPanelSide.sidebar;
      if (_lastShellWidth < ShellPanelLayoutMetrics.dockBothPanelsMinWidth) {
        _contextPanelOpen = false;
      }
    } else if (_lastShellWidth <
        ShellPanelLayoutMetrics.dockBothPanelsMinWidth) {
      _contextPanelOpen = false;
    }
    notifyListeners();
  }

  void toggleContextPanel() {
    final currentlyVisible = effectiveContextOpenAt(_lastShellWidth);
    _contextPanelOpen = !currentlyVisible;
    if (_contextPanelOpen) {
      _lastOpenedPanel = ShellPanelSide.context;
      if (_lastShellWidth < ShellPanelLayoutMetrics.dockBothPanelsMinWidth) {
        _sidebarOpen = false;
      }
    } else if (_lastShellWidth <
        ShellPanelLayoutMetrics.dockBothPanelsMinWidth) {
      _sidebarOpen = false;
    }
    notifyListeners();
  }

  void closeSidebar() {
    if (!_sidebarOpen) return;
    _sidebarOpen = false;
    notifyListeners();
  }

  void dismissFloatingOverlays() {
    if (!_sidebarOpen && !_contextPanelOpen) return;
    _sidebarOpen = false;
    _contextPanelOpen = false;
    notifyListeners();
  }

  void selectContextTab(ContextPanelTab tab) {
    if (_contextPanelTab == tab) return;
    _contextPanelTab = tab;
    notifyListeners();
  }

  void openContextTab(
    ContextPanelTab tab, {
    required bool developerDiagnosticsEnabled,
    String? focusReviewToolCallId,
  }) {
    if (tab == ContextPanelTab.log && !developerDiagnosticsEnabled) {
      return;
    }
    _contextPanelTab = tab;
    _contextPanelOpen = true;
    _lastOpenedPanel = ShellPanelSide.context;
    if (focusReviewToolCallId != null) {
      _focusedReviewToolCallId = focusReviewToolCallId;
      _reviewFocusRevision++;
    }
    if (_lastShellWidth < ShellPanelLayoutMetrics.dockBothPanelsMinWidth) {
      _sidebarOpen = false;
    }
    notifyListeners();
  }

  void openTurnGraphTab({String? cleanSessionId, String? cleanBranchId}) {
    _contextPanelTab = ContextPanelTab.graph;
    _contextPanelOpen = true;
    if (cleanBranchId != null && cleanBranchId.isNotEmpty) {
      _focusedBranchId = cleanBranchId;
      _branchFocusRevision++;
    } else if (cleanSessionId != null && cleanSessionId.isNotEmpty) {
      _focusedBranchId = null;
      _branchFocusRevision++;
    }
    notifyListeners();
  }

  void openInReviewPreview(FilePreviewRequest request) {
    _activePreviewRequest = request;
    _previewRequestRevision++;
    _contextPanelTab = ContextPanelTab.review;
    _contextPanelOpen = true;
    _lastOpenedPanel = ShellPanelSide.context;
    if (_lastShellWidth < ShellPanelLayoutMetrics.dockBothPanelsMinWidth) {
      _sidebarOpen = false;
    }
    notifyListeners();
  }

  void requestInlineFork(ComposerForkAnchor anchor) {
    _pendingForkAnchor = anchor;
    _pendingForkRevision++;
    notifyListeners();
  }

  void jumpToTranscriptEntry(String entryId) {
    if (entryId.isEmpty) return;
    _directJumpEntryId = entryId;
    _directJumpRevision++;
    notifyListeners();
  }

  void setPaletteOpen(bool open, {bool notify = true}) {
    if (_paletteOpen == open) return;
    _paletteOpen = open;
    if (notify) notifyListeners();
  }

  void openInThreadSearch({String? query, String? jumpToEntryId}) {
    _transcriptSearchOpen = true;
    if (query != null) {
      _transcriptSearchQuery = query;
    }
    _transcriptJumpEntryId = jumpToEntryId;
    _transcriptSearchEpoch++;
    notifyListeners();
  }

  void closeInThreadSearch({bool notify = true}) {
    if (!_transcriptSearchOpen && _transcriptJumpEntryId == null) return;
    _transcriptSearchOpen = false;
    _transcriptJumpEntryId = null;
    if (notify) notifyListeners();
  }

  void openSearchHit({
    required String query,
    required String? entryId,
    required bool closeFloatingSidebar,
  }) {
    _transcriptSearchOpen = true;
    _transcriptSearchQuery = query;
    _transcriptJumpEntryId = entryId;
    _transcriptSearchEpoch++;
    if (closeFloatingSidebar) {
      _sidebarOpen = false;
    }
    notifyListeners();
  }

  void startSidebarDrag(double initialWidth) {
    _draggingSidebarWidth = initialWidth;
    notifyListeners();
  }

  void updateSidebarDrag(
    double deltaDx, {
    required double fallbackWidth,
    required double maxWidth,
  }) {
    final base = _draggingSidebarWidth ?? fallbackWidth;
    _draggingSidebarWidth = (base + deltaDx).clamp(
      SidebarPanel.minWidth,
      maxWidth,
    );
    notifyListeners();
  }

  double? endSidebarDrag() {
    final finalWidth = _draggingSidebarWidth;
    _draggingSidebarWidth = null;
    notifyListeners();
    return finalWidth;
  }

  void resetSidebarDrag() {
    _draggingSidebarWidth = null;
    notifyListeners();
  }

  void startContextDrag(double initialWidth) {
    _draggingContextPanelWidth = initialWidth;
    notifyListeners();
  }

  void updateContextDrag(
    double deltaDx, {
    required double fallbackWidth,
    required double maxWidth,
  }) {
    final base = _draggingContextPanelWidth ?? fallbackWidth;
    _draggingContextPanelWidth = (base - deltaDx).clamp(
      ContextPanel.minWidth,
      maxWidth,
    );
    notifyListeners();
  }

  double? endContextDrag() {
    final finalWidth = _draggingContextPanelWidth;
    _draggingContextPanelWidth = null;
    notifyListeners();
    return finalWidth;
  }

  void resetContextDrag() {
    _draggingContextPanelWidth = null;
    notifyListeners();
  }
}

/// Manages per-session composer [FocusNode] instances plus the empty-state
/// composer focus node, deferring disposal of detached nodes until their
/// widget context clears so animated transitions never touch disposed nodes.
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell`.
final class ShellComposerFocusPool {
  final FocusNode emptyFocusNode = FocusNode(debugLabel: 'composer-empty');
  final Map<String, FocusNode> _sessionNodes = <String, FocusNode>{};
  final List<FocusNode> _retiredNodes = <FocusNode>[];

  FocusNode focusNodeForSession(String sessionId) => _sessionNodes.putIfAbsent(
    sessionId,
    () => FocusNode(debugLabel: 'composer-$sessionId'),
  );

  FocusNode activeFocusNode(String? activeSessionId) {
    if (activeSessionId == null) return emptyFocusNode;
    return focusNodeForSession(activeSessionId);
  }

  /// Disposes retired nodes whose context has cleared and retires any nodes
  /// whose session ID is no longer in [activeSessionIds].
  void syncActiveSessions(Set<String> activeSessionIds) {
    _retiredNodes.removeWhere((node) {
      if (node.context == null) {
        node.dispose();
        return true;
      }
      return false;
    });
    final removedIds = _sessionNodes.keys
        .where((id) => !activeSessionIds.contains(id))
        .toList(growable: false);
    for (final id in removedIds) {
      final node = _sessionNodes.remove(id);
      if (node == null) continue;
      if (node.context == null) {
        node.dispose();
      } else {
        _retiredNodes.add(node);
      }
    }
  }

  int get activeSessionNodeCount => _sessionNodes.length;
  int get retiredNodeCount => _retiredNodes.length;

  void dispose() {
    emptyFocusNode.dispose();
    for (final node in _sessionNodes.values) {
      node.dispose();
    }
    _sessionNodes.clear();
    for (final node in _retiredNodes) {
      node.dispose();
    }
    _retiredNodes.clear();
  }
}
