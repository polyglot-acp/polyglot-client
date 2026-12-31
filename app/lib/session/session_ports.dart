import 'package:acp/acp.dart';

import '../agents/agent_profile.dart';
import 'transcript_models.dart';

export '../infra/storage_models.dart'
    show
        PolyglotStorageStats,
        TranscriptSearchHit,
        kSearchHighlightEnd,
        kSearchHighlightStart;

/// Narrow inline-shell assistant port required by `SessionController` when
/// executing `!` shell commands on POSIX zsh environments.
///
/// Origin: ADR 0010 (Phase 1) — decouples `session/` from `services/shell_assistant_service.dart`.
/// Callers: `session/session_controller.dart`.
/// Callees (implementations): `ShellAssistantService` in `services/shell_assistant_service.dart`.
abstract interface class ShellAssistantPort {
  Future<void> ensureReady();
  bool needsRcForCommand(String command);
  String wrapZshRcCommand(String command);
}

/// Narrow session-runtime port into the embedded Rust `acpd-core` engine bridge.
///
/// Origin: ADR 0010 (Phase 1) — breaks the `session/ <-> services/` cycle around
/// `AcpdEngineBridge` while preserving zero-overhead direct method dispatch.
/// Callers: `session/session_controller.dart`.
/// Callees (implementations): `AcpdEngineBridge` in `services/acpd_engine_bridge.dart`.
abstract interface class AcpdSessionBridgePort {
  bool get isAvailable;

  bool? observedNativeSteerFor(String agentId);

  String? observedNativeAutoCompactEnvVarFor(String agentId);

  String? activeApprovalIdFor(String sessionId);

  void registerSessionListener(
    String sessionId,
    void Function(Map<String, Object?> envelope) listener,
  );

  void unregisterSessionListener(String sessionId);

  Future<void> ensureProviderProfile(
    AgentProfile profile, {
    String? executableOverride,
  });

  Future<Map<String, Object?>> createSession({
    required String sessionId,
    required String agentId,
    required String workspacePath,
    String? title,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete = false,
    List<Map<String, Object?>> mcpServers = const [],
    Object? systemPrompt,
    Map<String, String> envOverrides = const {},
    bool bypassPermissions = false,
    List<ConfigOption> configOptions = const [],
    List<AvailableCommand> availableCommands = const [],
    Map<String, Object?>? compactionPolicy,
    List<Map<String, Object?>> hookSubscriptions = const [],
  });

  Future<Map<String, Object?>> hydrateSession(
    SessionSnapshot snapshot, {
    int initialSeq = 0,
    String? effectiveWorkspacePath,
    String? handoffSummary,
    List<Map<String, Object?>> mcpServers = const [],
    Object? systemPrompt,
    Map<String, String> envOverrides = const {},
    Map<String, Object?>? compactionPolicy,
    List<Map<String, Object?>> hookSubscriptions = const [],
  });

  Future<Map<String, Object?>> sendPrompt({
    required String sessionId,
    required String prompt,
    List<ContentBlock> blocks = const [],
    List<PromptAttachmentSummary> attachments = const [],
    String? invokedSkillLabel,
    String? compatNotice,
    String? workflowModeName,
    String dispatchMode = 'normal',
    String? clientMessageId,
    String? senderDeviceName,
    String? sourceNodeId,
    String? sourceSessionId,
    String? sourceSessionTitle,
    int? delegationDepth,
    List<String> delegationChain = const [],
    bool? notifyParentOnComplete,
    String? dispatchId,
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
    bool? bypassPermissions,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt = false,
    HostTurnMeta? turnMeta,
  });

  void cancelTurn(String sessionId);

  Future<Map<String, Object?>> cancelBackgroundTask({
    required String sessionId,
    required String taskId,
  });

  Future<Map<String, Object?>> controlQueue({
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
    List<ContentBlock>? blocks,
    String? workflowModeName,
    String? pauseReason,
  });

  Future<Map<String, Object?>> setConfigOption({
    required String sessionId,
    required String configId,
    required String value,
  });

  Future<Map<String, Object?>> controlGoal({
    required String sessionId,
    required String action,
    String? objective,
    int? tokenBudget,
  });

  Future<Map<String, Object?>> updateSession({
    required String sessionId,
    String? title,
    bool? pinned,
    String? workspacePath,
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
    bool? bypassPermissions,
    Map<String, Object?>? compactionPolicy,
    List<Map<String, Object?>>? hookSubscriptions,
  });

  Future<Map<String, Object?>> compactSession({
    required String sessionId,
    String? instructions,
    String trigger = 'manual',
  });

  Future<Map<String, Object?>> switchProvider({
    required String sessionId,
    required String targetAgentId,
    String? targetAgentName,
    String? targetModelLabel,
    String? summaryNote,
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
    Map<String, Object?>? compactionPolicy,
  });

  Future<Map<String, Object?>> resetMainline({
    required String sessionId,
    required String anchorEntryId,
    bool includeAnchor = false,
    String? reason,
  });

  Future<Map<String, Object?>> undoMainlineReset({
    required String sessionId,
  });

  Future<Map<String, Object?>> disposeBranch({
    required String sessionId,
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  });

  Future<Map<String, Object?>> broadcastBranches({
    required String sessionId,
    required String prompt,
    required List<BranchTargetSpec> targets,
    String? anchorEntryId,
    bool autoLand = false,
    BranchReturnPolicy? returnPolicy,
    int? maxRounds,
    int fanoutDepth = 0,
    int? directInsertMaxChars,
    List<Map<String, Object?>>? blocks,
    List<Map<String, Object?>>? attachments,
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
  });

  Future<Map<String, Object?>> forkBranch({
    required String sessionId,
    required String anchorEntryId,
    required String agentProfileId,
    String? prompt,
    String? title,
    String? worktreePath,
    bool bypassPermissions = false,
    bool autoLand = false,
    BranchReturnPolicy? returnPolicy,
    Map<String, String>? configOverrides,
    int fanoutDepth = 0,
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
  });

  Future<Map<String, Object?>> landBranch({
    required String sessionId,
    required String branchId,
    String? summaryText,
    int? directInsertMaxChars,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String? replaceSummaryEntryId,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization = false,
  });

  Future<Map<String, Object?>> landBranchesBatch({
    required String sessionId,
    required List<String> branchIds,
    bool switchAdopted = false,
    Map<String, String>? summaryTexts,
    int? directInsertMaxChars,
    bool disposeUpstream = true,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization = false,
  });

  Future<Map<String, Object?>> cancelBranch({
    required String sessionId,
    required String branchId,
  });

  Future<Map<String, Object?>> pruneBranch({
    required String sessionId,
    required String branchId,
    BranchDisposalReason reason = BranchDisposalReason.pruned,
  });

  Future<Map<String, Object?>> peekBranch({
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  });

  Future<Map<String, Object?>> sendBranchPrompt({
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
  });

  Future<Map<String, Object?>> updateBranch({
    required String sessionId,
    required String branchId,
    String? title,
    bool? pinned,
    List<String>? tags,
  });

  Future<Map<String, Object?>> restoreBranch({
    required String sessionId,
    required String branchId,
  });

  Future<Map<String, Object?>> appendHostEntry({
    required String sessionId,
    required TranscriptEntry entry,
    bool upsert = false,
  });

  Future<Map<String, Object?>> decideApproval({
    required String approvalId,
    required String sessionId,
    required Map<String, Object?> outcome,
    String? decidedByDeviceId,
  });

  Future<Map<String, Object?>> respondHostHook({
    required Map<String, Object?> resultPayload,
  });

  Future<Map<String, Object?>> subscribeSession(
    String sessionId, {
    int? fromSeq,
  });

  /// Bounded wait for `session.disconnect` / `session.delete` RPC
  /// acknowledgment so teardown awaits Rust process-tree cleanup (`<= 4s`)
  /// without wedging host shutdown (`shutdown_teardown_join = 6s`).
  static const Duration defaultTeardownRpcTimeout = Duration(seconds: 5);

  Future<void> disconnectSession(
    String sessionId, {
    bool evict = false,
    Duration? timeout,
  });

  Future<void> deleteSession(String sessionId, {Duration? timeout});
}
