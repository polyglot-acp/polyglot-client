import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../../agents/composer_attachment.dart';
import '../../infra/hub_protocol.dart';
import '../transcript_models.dart';
import 'session_mainline_reset.dart';

/// Callback notified whenever a session receives fresh live ACP capabilities,
/// `configOptions`, tier metadata, or slash commands (for SQLite caching).
///
/// Origin: ADR 0010 (Phase 2b) — extracted from `session_controller.dart`.
typedef LiveCapabilitiesCallback =
    void Function({
      required String agentId,
      InitializeResult? initResult,
      SessionNewResult? sessionResult,
      List<ConfigOption>? configOptions,
      List<AvailableCommand>? commands,
    });

/// Remote RPC callbacks attached to a mirrored `SessionController` backed by
/// `HubRelayService` so remote sessions reuse the exact native `TranscriptView`,
/// `ApprovalBar`, and `ComposerBar`.
///
/// Origin: Hub Protocol v1 / ADR 0010 (Phase 2b).
final class RemoteSessionDelegate {
  const RemoteSessionDelegate({
    required this.nodeId,
    required this.remoteSessionId,
    required this.onSendPrompt,
    required this.onCancelTurn,
    this.onCancelBackgroundTask,
    required this.onRespondToPermission,
    this.onRespondToQuestion,
    required this.onSetConfigOption,
    this.onSwitchProvider,
    this.onCompactSession,
    this.onControlQueue,
    this.onRunShellCommand,
    this.onLoadOlderEntries,
    this.onRequestEntryDetail,
    this.onCollapseEntryDetail,
    this.onLoadMoreApprovalDetail,
    this.onLoadSessionDiffs,
    this.onFetchEntryAssetBytes,
    this.onReconnect,
    this.getLocalNodeId,
    this.getLocalDeviceName,
    this.onResetMainline,
    this.onUndoMainlineReset,
    this.onDisposeBranch,
    this.onBroadcastPrompt,
    this.onForkBranch,
    this.onLandBranch,
    this.onLandBranches,
    this.onPruneBranch,
    this.onPeekBranch,
    this.onSendBranchPrompt,
    this.onCancelBranch,
    this.onUpdateBranch,
    this.onRestoreBranch,
  });

  final String nodeId;
  final String remoteSessionId;
  final Future<void> Function(
    String text, {
    String dispatchMode,
    List<ComposerAttachment> attachments,
    String? workflowModeName,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt,
    HostTurnMeta? turnMeta,
  })
  onSendPrompt;
  final VoidCallback onCancelTurn;
  final Future<void> Function(String taskId)? onCancelBackgroundTask;
  final void Function(PermissionOutcome outcome) onRespondToPermission;
  final void Function(HubApprovalOutcome outcome)? onRespondToQuestion;
  final Future<bool> Function({
    String? configId,
    String? value,
    String? modelId,
    String? modeId,
  })
  onSetConfigOption;
  final Future<void> Function({
    required String targetAgentId,
    String? targetModelId,
    String? targetThoughtLevel,
    String? targetModeId,
  })?
  onSwitchProvider;
  final Future<void> Function({String? instructions})? onCompactSession;
  final Future<void> Function({
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  })?
  onControlQueue;
  final Future<void> Function(String command, {required bool sharedWithAgent})?
  onRunShellCommand;
  final Future<void> Function()? onLoadOlderEntries;
  final Future<void> Function(
    String entryId, {
    String? traceEntryId,
    bool forceRetry,
  })?
  onRequestEntryDetail;
  final void Function(String entryId, {String? traceEntryId})?
  onCollapseEntryDetail;
  final Future<void> Function(String approvalId)? onLoadMoreApprovalDetail;
  final Future<void> Function({bool includeContent})? onLoadSessionDiffs;
  final Future<HubRemoteFileBytesResult> Function({
    required String entryId,
    required String assetId,
    String? traceEntryId,
    int? maxWidth,
  })?
  onFetchEntryAssetBytes;
  final void Function({bool manualRetry})? onReconnect;
  final String? Function()? getLocalNodeId;
  final String? Function()? getLocalDeviceName;
  final Future<MainlineResetOutcome?> Function(
    String anchorEntryId, {
    bool includeAnchor,
    String? reason,
  })?
  onResetMainline;
  final Future<bool> Function()? onUndoMainlineReset;
  final Future<void> Function({
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  })?
  onDisposeBranch;
  final Future<List<SideBranch>> Function({
    required String prompt,
    required List<BranchTargetSpec> targets,
    String? anchorEntryId,
    bool autoLand,
    BranchReturnPolicy? returnPolicy,
    int? maxRounds,
    int fanoutDepth,
    int? directInsertMaxChars,
    List<ComposerAttachment> attachments,
  })?
  onBroadcastPrompt;
  final Future<SideBranch?> Function({
    required String anchorEntryId,
    required String agentProfileId,
    String? prompt,
    String? title,
    String? worktreePath,
    bool bypassPermissions,
    bool autoLand,
    BranchReturnPolicy? returnPolicy,
    Map<String, String>? configOverrides,
    int fanoutDepth,
  })?
  onForkBranch;
  final Future<BranchLandOutcome?> Function({
    required String branchId,
    String? summaryText,
    int? directInsertMaxChars,
    bool disposeUpstream,
    bool switchAdopted,
    String? replaceSummaryEntryId,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization,
  })?
  onLandBranch;
  final Future<BranchLandBatchOutcome?> Function({
    required List<String> branchIds,
    bool switchAdopted,
    Map<String, String>? summaryTexts,
    int? directInsertMaxChars,
    bool disposeUpstream,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization,
  })?
  onLandBranches;
  final Future<bool> Function({
    required String branchId,
    BranchDisposalReason reason,
  })?
  onPruneBranch;
  final Future<BranchPeekResult> Function({
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries,
    String? readBranchId,
  })?
  onPeekBranch;
  final Future<bool> Function({
    required String branchId,
    required String prompt,
    bool bypassPermissions,
  })?
  onSendBranchPrompt;
  final Future<bool> Function({required String branchId})? onCancelBranch;
  final Future<bool> Function({
    required String branchId,
    String? title,
    bool? pinned,
    List<String>? tags,
  })?
  onUpdateBranch;
  final Future<bool> Function({required String branchId})? onRestoreBranch;
}
