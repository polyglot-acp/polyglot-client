import 'package:material_ui/material_ui.dart';

/// Semantic category for Polyglot-owned built-in MCP tools rendered across
/// Desktop and Mobile transcripts (Wave 0 TD-004a).
enum PolyglotToolCategory {
  /// Cross-session and side-branch orchestration tools that can open a
  /// navigable session/node/branch portal.
  sessionPortal,

  /// Quiet UI and reasoning-effort control tools rendered as semantic cues
  /// rather than raw JSON dumps.
  uiControl,

  /// Phone-use device control tools (`pu_*`).
  deviceControl,
}

/// Subtle visual accent semantics for [PolyglotToolPresentation].
enum PolyglotToolAccent {
  /// Interactive primary accent (used for navigable session portals).
  primary,

  /// Secondary Kapton accent (used for device / phone-use actions).
  secondary,

  /// Quiet muted tone (used for UI & reasoning control cues).
  subtle,
}

/// Semantic icon identifier for Polyglot built-in MCP tools.
enum PolyglotToolIconKind {
  sessionCreate,
  sessionSend,
  sessionRead,
  sessionDiffs,
  branchFanout,
  branchPeek,
  uiMode,
  cotVisibility,
  reasoningEffort,
  phoneScreenshot,
  phoneTap,
  phoneSwipe,
  phoneType,
  phoneApp,
  phoneBatch,
  phoneUiTree,
  phoneKey,
  phoneApps,
  phoneStatus;

  /// Maps this semantic icon kind to its standard Material [IconData].
  IconData get iconData => switch (this) {
    PolyglotToolIconKind.sessionCreate => Icons.add_comment_outlined,
    PolyglotToolIconKind.sessionSend => Icons.send_rounded,
    PolyglotToolIconKind.sessionRead => Icons.forum_outlined,
    PolyglotToolIconKind.sessionDiffs => Icons.difference_outlined,
    PolyglotToolIconKind.branchFanout => Icons.call_split_rounded,
    PolyglotToolIconKind.branchPeek => Icons.visibility_outlined,
    PolyglotToolIconKind.uiMode => Icons.view_quilt_outlined,
    PolyglotToolIconKind.cotVisibility => Icons.psychology_outlined,
    PolyglotToolIconKind.reasoningEffort => Icons.tune_rounded,
    PolyglotToolIconKind.phoneScreenshot => Icons.screenshot_outlined,
    PolyglotToolIconKind.phoneTap => Icons.touch_app_outlined,
    PolyglotToolIconKind.phoneSwipe => Icons.swipe_outlined,
    PolyglotToolIconKind.phoneType => Icons.keyboard_outlined,
    PolyglotToolIconKind.phoneApp => Icons.apps_rounded,
    PolyglotToolIconKind.phoneBatch => Icons.playlist_play_rounded,
    PolyglotToolIconKind.phoneUiTree => Icons.account_tree_outlined,
    PolyglotToolIconKind.phoneKey => Icons.keyboard_command_key_rounded,
    PolyglotToolIconKind.phoneApps => Icons.grid_view_rounded,
    PolyglotToolIconKind.phoneStatus => Icons.smartphone_outlined,
  };
}

/// Formats a Polyglot session or branch identifier compactly for inline display
/// while preserving short IDs verbatim.
String formatPolyglotShortId(String rawId) {
  final clean = rawId.trim();
  if (clean.length <= 14) return clean;
  return '${clean.substring(0, 13)}…';
}

/// Navigable session/node/branch destination extracted from a Polyglot
/// session-portal MCP tool invocation (Wave 0 TD-004a).
///
/// Consumed by Desktop (`ToolCallRow` / `TranscriptView`) and Mobile clients
/// to route directly to the target local session, remote Hub node session, or
/// side branch.
@immutable
final class PolyglotSessionPortalTarget {
  const PolyglotSessionPortalTarget({
    this.sessionId,
    this.nodeId,
    this.branchId,
    this.displayTitle,
  });

  /// Full Polyglot session ID when resolved from arguments or tool output.
  final String? sessionId;

  /// Remote Relay Hub node ID when targeting or originating from a remote peer.
  final String? nodeId;

  /// Target side-branch ID for branch-scoped portals (`polyglot_branch_*` or
  /// branch-scoped `polyglot_read_session`).
  final String? branchId;

  /// Human-readable session or branch title when available.
  final String? displayTitle;

  bool get hasSession => sessionId != null && sessionId!.trim().isNotEmpty;
  bool get hasNode => nodeId != null && nodeId!.trim().isNotEmpty;
  bool get hasBranch => branchId != null && branchId!.trim().isNotEmpty;

  /// Whether tapping this portal has enough identity to navigate cleanly.
  bool get isNavigable => hasSession || hasBranch;

  /// Compact display label preferring [displayTitle], falling back to a
  /// shortened [sessionId] or [branchId].
  String get shortLabel {
    final cleanTitle = displayTitle?.trim();
    if (cleanTitle != null && cleanTitle.isNotEmpty) return cleanTitle;
    if (hasSession) return formatPolyglotShortId(sessionId!);
    if (hasBranch) return formatPolyglotShortId(branchId!);
    return 'Session';
  }

  @override
  bool operator ==(Object other) =>
      other is PolyglotSessionPortalTarget &&
      other.sessionId == sessionId &&
      other.nodeId == nodeId &&
      other.branchId == branchId &&
      other.displayTitle == displayTitle;

  @override
  int get hashCode => Object.hash(sessionId, nodeId, branchId, displayTitle);

  @override
  String toString() =>
      'PolyglotSessionPortalTarget(sessionId: $sessionId, nodeId: $nodeId, '
      'branchId: $branchId, displayTitle: $displayTitle)';
}

/// Structured presentation model for a classified Polyglot built-in MCP tool
/// call (Wave 0 TD-004a).
///
/// Produced by `PolyglotToolPresenter.present` and shared verbatim between
/// Desktop and Mobile transcript renderers.
@immutable
final class PolyglotToolPresentation {
  const PolyglotToolPresentation({
    required this.canonicalToolName,
    required this.category,
    required this.badgeLabel,
    required this.title,
    this.summary,
    this.portalTarget,
    required this.accent,
    required this.iconKind,
    this.metadataChips = const <String>[],
  });

  /// Canonical Polyglot MCP tool name (e.g. `polyglot_create_session`,
  /// `polyglot_set_cot_visibility`, `pu_click`).
  final String canonicalToolName;

  /// High-level semantic family.
  final PolyglotToolCategory category;

  /// Short uppercase pill label (e.g. `SESSION`, `BRANCH`, `CTRL`, `PHONE`).
  final String badgeLabel;

  /// Concise human-readable primary title or semantic cue.
  final String title;

  /// Optional secondary detail (e.g. session title + node, tap coordinates,
  /// target app name).
  final String? summary;

  /// Optional navigable destination for [PolyglotToolCategory.sessionPortal].
  final PolyglotSessionPortalTarget? portalTarget;

  /// Subtle visual accent token selection.
  final PolyglotToolAccent accent;

  /// Semantic icon identifier.
  final PolyglotToolIconKind iconKind;

  /// Optional concise detail pills rendered in expanded views.
  final List<String> metadataChips;

  /// Material [IconData] for [iconKind].
  IconData get icon => iconKind.iconData;

  /// Single-line headline combining [title] and [summary] when both are set.
  String get headerLine {
    final cleanSummary = summary?.trim();
    if (cleanSummary == null || cleanSummary.isEmpty) return title;
    return '$title · $cleanSummary';
  }

  /// Whether this presentation exposes a navigable session/branch portal.
  bool get hasNavigablePortal =>
      category == PolyglotToolCategory.sessionPortal &&
      (portalTarget?.isNavigable ?? false);

  @override
  bool operator ==(Object other) {
    if (other is! PolyglotToolPresentation) return false;
    if (canonicalToolName != other.canonicalToolName ||
        category != other.category ||
        badgeLabel != other.badgeLabel ||
        title != other.title ||
        summary != other.summary ||
        portalTarget != other.portalTarget ||
        accent != other.accent ||
        iconKind != other.iconKind ||
        metadataChips.length != other.metadataChips.length) {
      return false;
    }
    for (var i = 0; i < metadataChips.length; i++) {
      if (metadataChips[i] != other.metadataChips[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    canonicalToolName,
    category,
    badgeLabel,
    title,
    summary,
    portalTarget,
    accent,
    iconKind,
    Object.hashAll(metadataChips),
  );
}
