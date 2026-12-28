part of 'local_api_service.dart';

/// Projects side-branch metadata and optional latest reply previews after
/// `polyglot_branch_fanout`.
List<Map<String, Object?>> _projectFanoutBranches(
  SessionController controller,
  List<SideBranch> branches, {
  required bool waitForCompletion,
}) {
  final latestMap = <String, SideBranch>{
    for (final b in controller.state.sideBranches) b.branchId: b,
  };
  return branches
      .map((b) {
        final latest = latestMap[b.branchId] ?? b;
        final map = latest.toJson();
        if (waitForCompletion) {
          final replies = controller.state.entries
              .whereType<AssistantMessageEntry>()
              .where((e) => !e.detached && e.branchId == latest.branchId)
              .toList(growable: false);
          String? previewText;
          if (replies.isNotEmpty) {
            previewText = replies.last.text.trim();
          } else if (latest.summaryEntryId != null &&
              latest.summaryEntryId!.isNotEmpty) {
            final summaryEntry = controller.state.entries
                .whereType<AssistantMessageEntry>()
                .where((e) => !e.detached && e.id == latest.summaryEntryId)
                .firstOrNull;
            previewText = summaryEntry?.text.trim();
          }
          if (previewText != null && previewText.isNotEmpty) {
            map['latestReplyPreview'] = previewText.length > 500
                ? '${previewText.substring(0, 500)}…'
                : previewText;
          }
        }
        return map;
      })
      .toList(growable: false);
}

/// Projects a transcript entry for `polyglot_branch_peek` responses.
Map<String, Object?> _projectBranchPeekEntry(TranscriptEntry e) =>
    <String, Object?>{
      'id': e.id,
      'timestamp': e.timestamp.toUtc().toIso8601String(),
      'type': e.runtimeType.toString(),
      if (e.branchId != null) 'branchId': e.branchId,
      if (e is UserPromptEntry) 'text': e.text,
      if (e is AssistantMessageEntry) ...<String, Object?>{
        'text': e.text,
        'isStreaming': e.isStreaming,
        if (e.agentId != null) 'agentId': e.agentId,
        if (e.summaryOfBranchId != null)
          'summaryOfBranchId': e.summaryOfBranchId,
        if (e.landedBy != null) 'landedBy': e.landedBy!.wireValue,
      },
      if (e is ToolCallEntry) ...<String, Object?>{
        'toolCallId': e.toolCallId,
        'title': e.title,
        if (e.kind != null) 'kind': e.kind,
        'status': e.status.name,
        if (e.diffs.isNotEmpty)
          'diffFiles': e.diffs.map((d) => d.path).toList(growable: false),
      },
      if (e is ChildCompletionEntry) ...<String, Object?>{
        'childSessionId': e.childSessionId,
        if (e.childTitle != null && e.childTitle!.isNotEmpty)
          'childTitle': e.childTitle,
        'sourceNodeId': e.sourceNodeId,
        'status': e.status.wireValue,
        if (e.summary != null && e.summary!.isNotEmpty) 'summary': e.summary,
        if (e.error != null && e.error!.isNotEmpty) 'error': e.error,
      },
    };

/// Waits until every branch in [branchIds] has appeared in [controller.state]
/// and finished streaming/running (or transitioned to `landed`/`detached`),
/// returning `true` only on timeout.
Future<bool> _waitForBranchesSettledImpl(
  SessionController controller,
  Set<String> branchIds,
  Duration timeout,
) async {
  bool allSettled() {
    final st = controller.state;
    for (final bid in branchIds) {
      final branch = st.sideBranches
          .where((b) => b.branchId == bid)
          .firstOrNull;
      if (branch == null) return false;
      if (branch.status != SideBranchStatus.active) continue;
      if (branch.turnStatus == BranchTurnStatus.running) return false;
      final branchEntries = st.entries
          .where((e) => !e.detached && e.branchId == bid)
          .toList(growable: false);
      final anyStreaming = branchEntries.any(
        (e) =>
            (e is AssistantMessageEntry && e.isStreaming) ||
            (e is ThoughtEntry && !e.isCompleted) ||
            (e is ToolCallEntry &&
                (e.status == ToolCallStatus.pending ||
                    e.status == ToolCallStatus.inProgress)),
      );
      if (anyStreaming) return false;
      if (branch.turnStatus == null &&
          !branchEntries.any((e) => e is AssistantMessageEntry)) {
        return false;
      }
    }
    return true;
  }

  if (allSettled()) return false;
  final completer = Completer<bool>();
  late final VoidCallback listener;
  listener = () {
    if (!completer.isCompleted && allSettled()) {
      completer.complete(false);
    }
  };
  controller.addListener(listener);
  final timer = Timer(timeout, () {
    if (!completer.isCompleted) {
      completer.complete(true);
    }
  });
  try {
    return await completer.future;
  } finally {
    timer.cancel();
    controller.removeListener(listener);
  }
}
