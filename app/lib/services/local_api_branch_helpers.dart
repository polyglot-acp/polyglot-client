import 'dart:async';

import 'package:acp/acp.dart' show ToolCallStatus;
import 'package:flutter/foundation.dart' show VoidCallback;

import '../session/session_controller.dart';
import '../session/transcript_models.dart';

/// Stateless projection, serialization, and branch-settlement helpers for
/// `PolyglotLocalApiService` (`ADR 0007` multi-branch fan-out/peek and
/// `ADR 0010` acyclic service decomposition).
abstract final class LocalApiBranchHelpers {
  /// Maximum character length of per-branch inline reply previews returned by
  /// `polyglot_branch_fanout` with `waitForCompletion=true`, keeping MCP tool
  /// payloads compact while preserving enough context to compare branches.
  static const int latestReplyPreviewMaxChars = 500;

  /// Projects side-branch metadata and optional latest reply previews after
  /// `polyglot_branch_fanout`.
  static List<Map<String, Object?>> projectFanoutBranches(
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
              map['latestReplyPreview'] =
                  previewText.length > latestReplyPreviewMaxChars
                  ? '${previewText.substring(0, latestReplyPreviewMaxChars)}…'
                  : previewText;
            }
          }
          return map;
        })
        .toList(growable: false);
  }

  /// Projects a transcript entry for `polyglot_branch_peek` responses.
  static Map<String, Object?> projectBranchPeekEntry(TranscriptEntry e) =>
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

  /// Waits until every branch in [branchIds] has appeared in
  /// [controller.state] and finished streaming/running (or transitioned to
  /// `landed`/`detached`), returning `true` only on timeout.
  static Future<bool> waitForBranchesSettled(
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

  /// Truncates [text] to at most [maxChars] code units, appending a standard
  /// marker and returning whether truncation occurred.
  static (String, bool) truncate(String text, int maxChars) {
    if (text.length <= maxChars) return (text, false);
    return ('${text.substring(0, maxChars)}\n…[truncated]', true);
  }

  /// Serializes a [TranscriptEntry] for Local API `readSession` responses.
  static Map<String, Object?> serializeTranscriptEntry(
    TranscriptEntry entry, {
    required int index,
    required int turnIndex,
    required bool includeToolOutput,
    required int maxChars,
  }) {
    final base = <String, Object?>{
      'index': index,
      'turnIndex': turnIndex,
      'id': entry.id,
      'timestamp': entry.timestamp.toUtc().toIso8601String(),
    };
    switch (entry) {
      case UserPromptEntry():
        final (text, truncated) = truncate(entry.text, maxChars);
        return <String, Object?>{
          ...base,
          'type': 'user_prompt',
          'text': text,
          if (truncated) 'truncated': true,
          if (entry.attachments.isNotEmpty)
            'attachments': entry.attachments
                .map((a) => a.toJson())
                .toList(growable: false),
          if (entry.isSteered) 'isSteered': true,
          if (entry.sourceSessionId != null)
            'sourceSessionId': entry.sourceSessionId,
          if (entry.sourceSessionTitle != null)
            'sourceSessionTitle': entry.sourceSessionTitle,
          if (entry.delegationDepth != null)
            'delegationDepth': entry.delegationDepth,
        };
      case AssistantMessageEntry():
        final (text, truncated) = truncate(entry.text, maxChars);
        return <String, Object?>{
          ...base,
          'type': 'assistant_message',
          'text': text,
          if (truncated) 'truncated': true,
          if (entry.isStreaming) 'isStreaming': true,
          if (entry.agentId != null) 'agentId': entry.agentId,
          if (entry.modelLabel != null) 'modelLabel': entry.modelLabel,
        };
      case ThoughtEntry():
        final (text, truncated) = truncate(entry.text, maxChars);
        return <String, Object?>{
          ...base,
          'type': 'thought',
          'text': text,
          if (truncated) 'truncated': true,
          if (entry.agentId != null) 'agentId': entry.agentId,
        };
      case ProviderHandoffEntry():
        return <String, Object?>{
          ...base,
          'type': 'provider_handoff',
          'fromAgentId': entry.fromAgentId,
          'toAgentId': entry.toAgentId,
          'toAgentName': entry.toAgentName,
          if (entry.toModelLabel != null) 'toModelLabel': entry.toModelLabel,
          if (entry.summaryNote != null) 'summaryNote': entry.summaryNote,
        };
      case CompactionEntry():
        return <String, Object?>{
          ...base,
          'type': 'compaction',
          'status': entry.status.wireValue,
          'trigger': entry.trigger.wireValue,
          if (entry.summary != null) 'summary': entry.summary,
          if (entry.tokensBefore != null) 'tokensBefore': entry.tokensBefore,
          if (entry.tokensAfter != null) 'tokensAfter': entry.tokensAfter,
          if (entry.error != null) 'error': entry.error,
        };
      case ChildCompletionEntry():
        return <String, Object?>{
          ...base,
          'type': 'child_completion',
          'childSessionId': entry.childSessionId,
          if (entry.childTitle != null && entry.childTitle!.isNotEmpty)
            'childTitle': entry.childTitle,
          'sourceNodeId': entry.sourceNodeId,
          'status': entry.status.wireValue,
          if (entry.summary != null && entry.summary!.isNotEmpty)
            'summary': entry.summary,
          if (entry.error != null && entry.error!.isNotEmpty)
            'error': entry.error,
        };
      case LocalShellEntry():
        final map = <String, Object?>{
          ...base,
          'type': 'local_shell',
          'command': entry.command,
          'workingDirectory': entry.workingDirectory,
          'exitCode': entry.exitCode,
          'sharedWithAgent': entry.sharedWithAgent,
        };
        if (includeToolOutput && entry.combinedOutput.isNotEmpty) {
          final (out, truncated) = truncate(entry.combinedOutput, maxChars);
          map['output'] = out;
          if (truncated) map['outputTruncated'] = true;
        }
        return map;
      case ToolCallEntry():
        final map = <String, Object?>{
          ...base,
          'type': 'tool_call',
          'toolCallId': entry.toolCallId,
          'title': entry.title,
          'status': entry.status.name,
          if (entry.kind != null) 'kind': entry.kind,
          if (entry.agentId != null) 'agentId': entry.agentId,
          if (entry.commandPreview != null) 'command': entry.commandPreview,
          if (entry.hasDiff)
            'diffFiles': entry.diffs.map((d) => d.path).toList(growable: false),
        };
        if (includeToolOutput && entry.rawOutput != null) {
          final (out, truncated) = truncate(
            entry.rawOutput.toString(),
            maxChars,
          );
          map['output'] = out;
          if (truncated) map['truncated'] = true;
        }
        return map;
    }
  }
}
