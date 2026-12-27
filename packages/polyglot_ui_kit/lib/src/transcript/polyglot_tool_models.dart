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

/// Formats a Polyglot session or branch identifier compactly for inline display
/// while preserving short IDs verbatim. Long identifiers keep their distinct
/// tail suffix (`…579-23`) so concurrent timestamp-prefixed sessions never
/// collide in narrow headers.
String formatPolyglotShortId(String rawId) {
  final clean = rawId.trim();
  if (clean.length <= 14) return clean;
  return '…${clean.substring(clean.length - 6)}';
}

/// Navigable session/node/branch destination extracted from a Polyglot
/// session-portal MCP tool invocation (Wave 0 TD-004a).
@immutable
final class PolyglotSessionPortalTarget {
  const PolyglotSessionPortalTarget({
    this.sessionId,
    this.nodeId,
    this.nodeLabel,
    this.branchId,
    this.displayTitle,
  });

  final String? sessionId;
  final String? nodeId;
  final String? nodeLabel;
  final String? branchId;
  final String? displayTitle;

  bool get hasSession => sessionId != null && sessionId!.trim().isNotEmpty;
  bool get hasNode => nodeId != null && nodeId!.trim().isNotEmpty;
  bool get hasBranch => branchId != null && branchId!.trim().isNotEmpty;
  bool get isNavigable => hasSession || hasBranch;

  /// Friendly node label preferring [nodeLabel] over a shortened [nodeId].
  String? get effectiveNodeLabel {
    final cleanLabel = nodeLabel?.trim();
    if (cleanLabel != null && cleanLabel.isNotEmpty) return cleanLabel;
    final cleanId = nodeId?.trim();
    return (cleanId != null && cleanId.isNotEmpty)
        ? formatPolyglotShortId(cleanId)
        : null;
  }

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
      other.nodeLabel == nodeLabel &&
      other.branchId == branchId &&
      other.displayTitle == displayTitle;

  @override
  int get hashCode =>
      Object.hash(sessionId, nodeId, nodeLabel, branchId, displayTitle);

  @override
  String toString() =>
      'PolyglotSessionPortalTarget(sessionId: $sessionId, nodeId: $nodeId, '
      'nodeLabel: $nodeLabel, branchId: $branchId, displayTitle: $displayTitle)';
}

/// Structured presentation model for a classified Polyglot built-in MCP tool
/// call (Wave 0 TD-004a), shared verbatim between Desktop and Mobile.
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
    required this.icon,
    this.isError = false,
    this.metadataChips = const <String>[],
  });

  final String canonicalToolName;
  final PolyglotToolCategory category;
  final String badgeLabel;
  final String title;
  final String? summary;
  final PolyglotSessionPortalTarget? portalTarget;
  final PolyglotToolAccent accent;
  final IconData icon;

  /// Whether the tool's semantic result reported a rejection or error
  /// (`ok: false`, MCP `isError: true`, `lower_bound_rejected`, `unsupported`),
  /// even when the ACP transport status was `completed`.
  final bool isError;

  final List<String> metadataChips;

  /// Single-line headline combining [title] and [summary] when both are set.
  String get headerLine {
    final cleanSummary = summary?.trim();
    return (cleanSummary == null || cleanSummary.isEmpty)
        ? title
        : '$title · $cleanSummary';
  }

  /// Short action verb used on narrow (`360dp`) mobile rows.
  String get compactActionLabel => switch (canonicalToolName) {
    'polyglot_create_session' => 'Created',
    'polyglot_send_to_session' => 'Sent',
    'polyglot_read_session' => 'Read',
    'polyglot_read_session_diffs' => 'Diffs',
    'polyglot_branch_fanout' => 'Fan-out',
    'polyglot_branch_peek' => 'Peek',
    _ => title,
  };

  /// Slim single-line headline for narrow rows (`Read · <session title>`).
  String get compactHeaderLine {
    if (category == PolyglotToolCategory.sessionPortal &&
        !isError &&
        portalTarget != null &&
        portalTarget!.isNavigable) {
      return '$compactActionLabel · ${portalTarget!.shortLabel}';
    }
    return headerLine;
  }

  /// Whether this presentation exposes a navigable session/branch portal.
  bool get hasNavigablePortal =>
      category == PolyglotToolCategory.sessionPortal &&
      !isError &&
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
        icon != other.icon ||
        isError != other.isError ||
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
    icon,
    isError,
    Object.hashAll(metadataChips),
  );
}
