part of 'transcript_models.dart';

/// First-class structured asynchronous child-session completion record
/// persisted in the parent transcript (`TD-002a`, `type: "child_completion"`).
final class ChildCompletionEntry extends TranscriptEntry {
  const ChildCompletionEntry({
    required super.id,
    required super.timestamp,
    required this.childSessionId,
    this.childTitle,
    required this.sourceNodeId,
    required this.status,
    this.summary,
    this.error,
    super.branchId,
    super.detached = false,
    super.detachedAtEpoch,
  });

  final String childSessionId;
  final String? childTitle;
  final String sourceNodeId;
  final ChildCompletionStatus status;
  final String? summary;
  final String? error;

  /// Human-friendly display title preferring non-empty [childTitle] over
  /// [childSessionId].
  String get displayTitle {
    final trimmed = childTitle?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    return childSessionId;
  }

  @override
  ChildCompletionEntry withDetached(bool isDetached, {int? atEpoch}) =>
      ChildCompletionEntry(
        id: id,
        timestamp: timestamp,
        childSessionId: childSessionId,
        childTitle: childTitle,
        sourceNodeId: sourceNodeId,
        status: status,
        summary: summary,
        error: error,
        branchId: branchId,
        detached: isDetached,
        detachedAtEpoch: isDetached ? atEpoch : null,
      );
}
