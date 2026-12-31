import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../../agents/agent_profile.dart';
import '../../agents/agent_registry.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/hub_protocol.dart';
import '../../infra/hub_sync.dart';
import '../../session/agent_state_event.dart';
import '../../session/hub_catalog_mapper.dart';
import '../../session/hub_session_mapper.dart';
import '../../session/remote_catalog_state.dart';
import '../../session/session_controller.dart';
import '../../session/transcript_models.dart';
import 'relay_mirror_detail_manager.dart';
import 'relay_mirror_helpers.dart';
import 'relay_models.dart';

/// Client-side state store for mirrored remote sessions and their native
/// [SessionController] proxies.
///
/// Owns snapshot/delta merging, pending remote approvals, and conversion from
/// wire [HubRemoteTranscriptEntry] records to native [TranscriptEntry] models
/// without knowing about WebSocket transport or host-side RPC handling.
final class RelayMirrorStore {
  RelayMirrorStore({
    required this.agentRegistry,
    required this.isConnected,
    required this.findKnownSessionHeader,
    this.findKnownRemoteAgent,
    required this.onSendPrompt,
    required this.onCancelTurn,
    this.onCancelBackgroundTask,
    required this.onDecideApproval,
    required this.onSetSessionConfig,
    this.onSwitchProvider,
    this.onCompactSession,
    this.onControlQueue,
    required this.onRunShellCommand,
    this.onFetchEntriesPage,
    this.onFetchEntryDetail,
    this.onFetchSessionDiffs,
    this.onFetchEntryAssetBytes,
    required this.onResubscribe,
    required this.onChanged,
    this.onHeaderUpdated,
    this.onLog,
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
  }) {
    _detailManager = RelayMirrorDetailManager(
      isConnected: isConnected,
      getSnapshot: (k) => _mappedSnapshots[k],
      setSnapshot: (k, next) {
        _mappedSnapshots[k] = next;
        _syncMirrorController(k);
        onChanged();
      },
      onFetchEntryDetail: onFetchEntryDetail,
      onFetchSessionDiffs: onFetchSessionDiffs,
      onFetchEntryAssetBytes: onFetchEntryAssetBytes,
    );
  }

  final AgentRegistry agentRegistry;
  final bool Function() isConnected;
  final HubRemoteSession? Function(String nodeId, String sessionId)
  findKnownSessionHeader;
  final HubRemoteAgent? Function(String nodeId, String agentId)?
  findKnownRemoteAgent;
  final void Function({
    required String nodeId,
    required String sessionId,
    required String prompt,
    String dispatchMode,
    List<ComposerAttachment> attachments,
    String? workflowModeName,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt,
    HostTurnMeta? turnMeta,
  })
  onSendPrompt;
  final void Function({required String nodeId, required String sessionId})
  onCancelTurn;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String taskId,
  })?
  onCancelBackgroundTask;
  final void Function({
    required String approvalId,
    required HubApprovalOutcome outcome,
    String? nodeId,
    String? sessionId,
  })
  onDecideApproval;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  })
  onSetSessionConfig;
  final Future<HubRemoteSession?> Function({
    required String nodeId,
    required String sessionId,
    required String targetAgentId,
    String? targetModelId,
    String? targetThoughtLevel,
    String? targetModeId,
    String? summaryNote,
  })?
  onSwitchProvider;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    String? instructions,
  })?
  onCompactSession;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  })?
  onControlQueue;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String command,
    required bool sharedWithAgent,
    String? workspacePath,
  })
  onRunShellCommand;
  final Future<SessionEntriesPageResult> Function({
    required String nodeId,
    required String sessionId,
    CatalogPageCursor? beforeCursor,
    int? maxEntries,
  })?
  onFetchEntriesPage;
  final EntryDetailFetcher? onFetchEntryDetail;
  final SessionDiffsFetcher? onFetchSessionDiffs;
  final EntryAssetBytesFetcher? onFetchEntryAssetBytes;
  final void Function(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
  })
  onResubscribe;
  final VoidCallback onChanged;
  final void Function(String nodeId, HubRemoteSession header)? onHeaderUpdated;
  final void Function(String message)? onLog;
  final String? Function()? getLocalNodeId;
  final String? Function()? getLocalDeviceName;
  final Future<MainlineResetOutcome?> Function({
    required String nodeId,
    required String sessionId,
    required String anchorEntryId,
    bool includeAnchor,
    String? reason,
  })?
  onResetMainline;
  final Future<bool> Function({
    required String nodeId,
    required String sessionId,
  })?
  onUndoMainlineReset;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  })?
  onDisposeBranch;
  final Future<List<SideBranch>> Function({
    required String nodeId,
    required String sessionId,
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
    required String nodeId,
    required String sessionId,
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
    required String nodeId,
    required String sessionId,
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
    required String nodeId,
    required String sessionId,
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
    required String nodeId,
    required String sessionId,
    required String branchId,
    BranchDisposalReason reason,
  })?
  onPruneBranch;
  final Future<BranchPeekResult> Function({
    required String nodeId,
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries,
    String? readBranchId,
  })?
  onPeekBranch;
  final Future<bool> Function({
    required String nodeId,
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions,
  })?
  onSendBranchPrompt;
  final Future<bool> Function({
    required String nodeId,
    required String sessionId,
    required String branchId,
  })?
  onCancelBranch;
  final Future<bool> Function({
    required String nodeId,
    required String sessionId,
    required String branchId,
    String? title,
    bool? pinned,
    List<String>? tags,
  })?
  onUpdateBranch;
  final Future<bool> Function({
    required String nodeId,
    required String sessionId,
    required String branchId,
  })?
  onRestoreBranch;

  late final RelayMirrorDetailManager _detailManager;
  final Map<String, RemoteSessionMirror> _remoteMirrors =
      <String, RemoteSessionMirror>{};
  final Map<String, SessionSnapshot> _mappedSnapshots =
      <String, SessionSnapshot>{};
  final Map<String, SessionSyncTracker> _syncTrackers =
      <String, SessionSyncTracker>{};
  final Map<String, Map<String, TextSliceReassembler>> _proseReassemblers =
      <String, Map<String, TextSliceReassembler>>{};
  final Map<String, Map<String, PaginatedApprovalRequestedEvent>>
  _pendingApprovalEvents =
      <String, Map<String, PaginatedApprovalRequestedEvent>>{};
  final Map<String, SessionController> _mirrorControllers =
      <String, SessionController>{};
  final AgentStateEventBus _remoteEventBus = AgentStateEventBus();

  SessionSyncTracker _trackerFor(String key, {int initialSeq = 0}) =>
      _syncTrackers.putIfAbsent(
        key,
        () => SessionSyncTracker(initialSeq: initialSeq),
      );

  static String mirrorKey(String nodeId, String sessionId) =>
      '$nodeId::$sessionId';

  Map<String, RemoteSessionMirror> get remoteMirrors =>
      Map<String, RemoteSessionMirror>.unmodifiable(_remoteMirrors);

  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _remoteMirrors[mirrorKey(nodeId, sessionId)];

  /// Returns a cached native [SessionController] mirroring the remote session
  /// `(nodeId, sessionId)` so `TranscriptView`, `ApprovalBar`, and
  /// `ComposerBar` render remote sessions with full native UI parity.
  SessionController controllerFor(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    final existing = _mirrorControllers[key];
    if (existing != null) return existing;

    final mirror =
        _remoteMirrors[key] ??
        RemoteSessionMirror(
          nodeId: nodeId,
          sessionId: sessionId,
          header: findKnownSessionHeader(nodeId, sessionId),
        );
    final profile = _resolveRemoteProfile(mirror.header);
    final snapshot = buildSyncedMirrorSnapshot(
      mirror: mirror,
      profile: profile,
      mapped: _mappedSnapshots[key],
      isConnected: isConnected(),
    );
    final controller = SessionController.remote(
      snapshot: snapshot,
      profile: profile,
      eventBus: _remoteEventBus,
      remoteDelegate: RemoteSessionDelegate(
        nodeId: nodeId,
        remoteSessionId: sessionId,
        onSendPrompt: (
          text, {
          String dispatchMode = 'normal',
          List<ComposerAttachment> attachments = const <ComposerAttachment>[],
          String? workflowModeName,
          Map<String, String>? configOverrides,
          Map<String, String>? restoreConfigAfterTurn,
          bool forceInterrupt = false,
          HostTurnMeta? turnMeta,
        }) async {
          onSendPrompt(
            nodeId: nodeId,
            sessionId: sessionId,
            prompt: text,
            dispatchMode: dispatchMode,
            attachments: attachments,
            workflowModeName: workflowModeName,
            configOverrides: configOverrides,
            restoreConfigAfterTurn: restoreConfigAfterTurn,
            forceInterrupt: forceInterrupt,
            turnMeta: turnMeta,
          );
        },
        onCancelTurn: () {
          onCancelTurn(nodeId: nodeId, sessionId: sessionId);
        },
        onCancelBackgroundTask: onCancelBackgroundTask == null
            ? null
            : (taskId) => onCancelBackgroundTask!(
                nodeId: nodeId,
                sessionId: sessionId,
                taskId: taskId,
              ),
        onRespondToPermission: (outcome) {
          final current = _remoteMirrors[key];
          if (current == null || current.pendingApprovals.isEmpty) return;
          final approval = current.pendingApprovals.firstWhere(
            (a) => a.kind == 'permission',
            orElse: () => current.pendingApprovals.first,
          );
          final hubOutcome = switch (outcome) {
            PermissionSelected(:final optionId) =>
              HubApprovalOutcome.permissionSelected(optionId),
            PermissionCancelled() => HubApprovalOutcome.permissionCancelled(),
          };
          onDecideApproval(
            approvalId: approval.approvalId,
            nodeId: approval.nodeId,
            sessionId: approval.sessionId,
            outcome: hubOutcome,
          );
        },
        onRespondToQuestion: (outcome) {
          final current = _remoteMirrors[key];
          if (current == null || current.pendingApprovals.isEmpty) return;
          final approval = current.pendingApprovals.firstWhere(
            (a) => a.kind == 'question',
            orElse: () => current.pendingApprovals.first,
          );
          onDecideApproval(
            approvalId: approval.approvalId,
            nodeId: approval.nodeId,
            sessionId: approval.sessionId,
            outcome: outcome,
          );
        },
        onSetConfigOption: ({configId, value, modelId, modeId}) async {
          final resolvedConfigId =
              configId ??
              (modelId != null
                  ? 'model'
                  : modeId != null
                  ? 'mode'
                  : '');
          final resolvedValue = value ?? modelId ?? modeId ?? '';
          if (resolvedConfigId.isEmpty || resolvedValue.isEmpty) return false;
          await onSetSessionConfig(
            nodeId: nodeId,
            sessionId: sessionId,
            configId: resolvedConfigId,
            value: resolvedValue,
          );
          return true;
        },
        onSwitchProvider: onSwitchProvider == null
            ? null
            : ({
                required targetAgentId,
                targetModelId,
                targetThoughtLevel,
                targetModeId,
              }) async {
                final updated = await onSwitchProvider!(
                  nodeId: nodeId,
                  sessionId: sessionId,
                  targetAgentId: targetAgentId,
                  targetModelId: targetModelId,
                  targetThoughtLevel: targetThoughtLevel,
                  targetModeId: targetModeId,
                );
                if (updated != null) {
                  final remoteAgent = findKnownRemoteAgent?.call(
                    nodeId,
                    updated.agentId,
                  );
                  final existingMirror =
                      _remoteMirrors[key] ??
                      RemoteSessionMirror(
                        nodeId: nodeId,
                        sessionId: sessionId,
                        header: updated,
                      );
                  _remoteMirrors[key] = existingMirror.copyWith(
                    header: updated,
                    configOptions:
                        remoteAgent?.configOptions ??
                        const <HubRemoteConfigOption>[],
                  );
                  final mapped = _mappedSnapshots[key];
                  if (mapped != null) {
                    // Clear prior provider's models/modes/configOptions when
                    // switching remote providers (#7).
                    final nextOpts = remoteAgent != null &&
                            remoteAgent.configOptions.isNotEmpty
                        ? toNativeRemoteConfigOptions(remoteAgent.configOptions)
                        : const <ConfigOption>[];
                    _mappedSnapshots[key] = mapped.copyWith(
                      agentProfileId: updated.agentId,
                      clearModels: true,
                      clearModes: true,
                      configOptions: List<ConfigOption>.unmodifiable(nextOpts),
                      availableCommands: const <AvailableCommand>[],
                      activeTierLabel: remoteAgent?.tierLabel,
                      clearActiveTierLabel: remoteAgent?.tierLabel == null,
                    );
                  }
                  _syncMirrorController(key);
                  onChanged();
                }
              },
        onCompactSession: onCompactSession == null
            ? null
            : ({instructions}) => onCompactSession!(
                nodeId: nodeId,
                sessionId: sessionId,
                instructions: instructions,
              ),
        onControlQueue: onControlQueue == null
            ? null
            : ({
                required action,
                itemId,
                text,
                workflowModeName,
                pauseReason,
              }) => onControlQueue!(
                nodeId: nodeId,
                sessionId: sessionId,
                action: action,
                itemId: itemId,
                text: text,
                workflowModeName: workflowModeName,
                pauseReason: pauseReason,
              ),
        onRunShellCommand: (command, {required sharedWithAgent}) async {
          await onRunShellCommand(
            nodeId: nodeId,
            sessionId: sessionId,
            command: command,
            sharedWithAgent: sharedWithAgent,
            workspacePath: _remoteMirrors[key]?.header?.workspacePath,
          );
        },
        onLoadOlderEntries: onFetchEntriesPage == null
            ? null
            : () => loadOlderEntries(nodeId, sessionId),
        onRequestEntryDetail: onFetchEntryDetail == null
            ? null
            : (entryId, {traceEntryId, forceRetry = false}) =>
                _detailManager.requestEntryDetail(
                  sessionKey: key,
                  nodeId: nodeId,
                  sessionId: sessionId,
                  entryId: entryId,
                  traceEntryId: traceEntryId,
                  forceRetry: forceRetry,
                ),
        onCollapseEntryDetail: (entryId, {traceEntryId}) =>
            _detailManager.collapseEntryDetail(
              sessionKey: key,
              entryId: entryId,
              traceEntryId: traceEntryId,
            ),
        onLoadMoreApprovalDetail: onFetchEntryDetail == null
            ? null
            : (approvalId) => _detailManager.loadMoreApprovalDetail(
                sessionKey: key,
                nodeId: nodeId,
                sessionId: sessionId,
                approvalId: approvalId,
              ),
        onLoadSessionDiffs: onFetchSessionDiffs == null
            ? null
            : ({includeContent = true}) => _detailManager.loadSessionDiffs(
                sessionKey: key,
                nodeId: nodeId,
                sessionId: sessionId,
                includeContent: includeContent,
              ),
        onFetchEntryAssetBytes: onFetchEntryAssetBytes == null
            ? null
            : ({
                required entryId,
                required assetId,
                traceEntryId,
                maxWidth,
              }) => _detailManager.fetchEntryAssetBytes(
                nodeId: nodeId,
                sessionId: sessionId,
                entryId: entryId,
                assetId: assetId,
                traceEntryId: traceEntryId,
                maxWidth: maxWidth,
              ),
        onReconnect: ({bool manualRetry = false}) {
          if (isConnected()) {
            onResubscribe(
              nodeId,
              sessionId,
              trigger: manualRetry
                  ? HubSubscribeTrigger.manual
                  : HubSubscribeTrigger.auto,
            );
          }
        },
        getLocalNodeId: getLocalNodeId,
        getLocalDeviceName: getLocalDeviceName,
        onResetMainline: onResetMainline == null
            ? null
            : (anchorEntryId, {includeAnchor = false, reason}) =>
                onResetMainline!(
                  nodeId: nodeId,
                  sessionId: sessionId,
                  anchorEntryId: anchorEntryId,
                  includeAnchor: includeAnchor,
                  reason: reason,
                ),
        onUndoMainlineReset: onUndoMainlineReset == null
            ? null
            : () => onUndoMainlineReset!(
                nodeId: nodeId,
                sessionId: sessionId,
              ),
        onDisposeBranch: onDisposeBranch == null
            ? null
            : ({
                required branchId,
                agentProfileId,
                required reason,
              }) => onDisposeBranch!(
                nodeId: nodeId,
                sessionId: sessionId,
                branchId: branchId,
                agentProfileId: agentProfileId,
                reason: reason,
              ),
        onBroadcastPrompt: onBroadcastPrompt == null
            ? null
            : ({
                required prompt,
                required targets,
                anchorEntryId,
                autoLand = false,
                returnPolicy,
                maxRounds,
                fanoutDepth = 0,
                directInsertMaxChars,
                attachments = const <ComposerAttachment>[],
              }) => onBroadcastPrompt!(
                nodeId: nodeId,
                sessionId: sessionId,
                prompt: prompt,
                targets: targets,
                anchorEntryId: anchorEntryId,
                autoLand: autoLand,
                returnPolicy: returnPolicy,
                maxRounds: maxRounds,
                fanoutDepth: fanoutDepth,
                directInsertMaxChars: directInsertMaxChars,
                attachments: attachments,
              ),
        onForkBranch: onForkBranch == null
            ? null
            : ({
                required anchorEntryId,
                required agentProfileId,
                prompt,
                title,
                worktreePath,
                bypassPermissions = false,
                autoLand = false,
                returnPolicy,
                configOverrides,
                fanoutDepth = 0,
              }) => onForkBranch!(
                nodeId: nodeId,
                sessionId: sessionId,
                anchorEntryId: anchorEntryId,
                agentProfileId: agentProfileId,
                prompt: prompt,
                title: title,
                worktreePath: worktreePath,
                bypassPermissions: bypassPermissions,
                autoLand: autoLand,
                returnPolicy: returnPolicy,
                configOverrides: configOverrides,
                fanoutDepth: fanoutDepth,
              ),
        onLandBranch: onLandBranch == null
            ? null
            : ({
                required branchId,
                summaryText,
                directInsertMaxChars,
                disposeUpstream = true,
                switchAdopted = false,
                replaceSummaryEntryId,
                landedBy,
                mergeGroupId,
                skipSummarization = false,
              }) => onLandBranch!(
                nodeId: nodeId,
                sessionId: sessionId,
                branchId: branchId,
                summaryText: summaryText,
                directInsertMaxChars: directInsertMaxChars,
                disposeUpstream: disposeUpstream,
                switchAdopted: switchAdopted,
                replaceSummaryEntryId: replaceSummaryEntryId,
                landedBy: landedBy,
                mergeGroupId: mergeGroupId,
                skipSummarization: skipSummarization,
              ),
        onLandBranches: onLandBranches == null
            ? null
            : ({
                required branchIds,
                switchAdopted = false,
                summaryTexts,
                directInsertMaxChars,
                disposeUpstream = true,
                landedBy,
                mergeGroupId,
                skipSummarization = false,
              }) => onLandBranches!(
                nodeId: nodeId,
                sessionId: sessionId,
                branchIds: branchIds,
                switchAdopted: switchAdopted,
                summaryTexts: summaryTexts,
                directInsertMaxChars: directInsertMaxChars,
                disposeUpstream: disposeUpstream,
                landedBy: landedBy,
                mergeGroupId: mergeGroupId,
                skipSummarization: skipSummarization,
              ),
        onPruneBranch: onPruneBranch == null
            ? null
            : ({
                required branchId,
                reason = BranchDisposalReason.pruned,
              }) => onPruneBranch!(
                nodeId: nodeId,
                sessionId: sessionId,
                branchId: branchId,
                reason: reason,
              ),
        onPeekBranch: onPeekBranch == null
            ? null
            : ({
                branchId,
                sinceEntryId,
                includeSiblingSummaries = true,
                readBranchId,
              }) => onPeekBranch!(
                nodeId: nodeId,
                sessionId: sessionId,
                branchId: branchId,
                sinceEntryId: sinceEntryId,
                includeSiblingSummaries: includeSiblingSummaries,
                readBranchId: readBranchId,
              ),
        onSendBranchPrompt: onSendBranchPrompt == null
            ? null
            : ({
                required branchId,
                required prompt,
                bypassPermissions = false,
              }) => onSendBranchPrompt!(
                nodeId: nodeId,
                sessionId: sessionId,
                branchId: branchId,
                prompt: prompt,
                bypassPermissions: bypassPermissions,
              ),
        onCancelBranch: onCancelBranch == null
            ? null
            : ({required branchId}) => onCancelBranch!(
                nodeId: nodeId,
                sessionId: sessionId,
                branchId: branchId,
              ),
        onUpdateBranch: onUpdateBranch == null
            ? null
            : ({
                required branchId,
                title,
                pinned,
                tags,
              }) => onUpdateBranch!(
                nodeId: nodeId,
                sessionId: sessionId,
                branchId: branchId,
                title: title,
                pinned: pinned,
                tags: tags,
              ),
        onRestoreBranch: onRestoreBranch == null
            ? null
            : ({required branchId}) => onRestoreBranch!(
                nodeId: nodeId,
                sessionId: sessionId,
                branchId: branchId,
              ),
      ),
    );
    _mirrorControllers[key] = controller;
    return controller;
  }

  /// Marks `(nodeId, sessionId)` subscribed locally and returns the existing
  /// `fromSeq` cursor when resuming an active mirror, or `null` for a fresh
  /// snapshot.
  int? markSubscribed(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    final existing = _remoteMirrors[key];
    final knownHeader = findKnownSessionHeader(nodeId, sessionId);
    final tracker = _trackerFor(key, initialSeq: existing?.lastSeq ?? 0);
    _remoteMirrors[key] =
        (existing ?? RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
            .copyWith(
              header: existing?.header ?? knownHeader,
              isSubscribed: true,
            );
    _syncMirrorController(key);
    onChanged();
    return (existing != null && tracker.lastSeq > 0) ? tracker.lastSeq : null;
  }

  /// Clears in-flight resync state when a Hub/Node acknowledges `up_to_date`
  /// for a `session.subscribe(fromSeq)` request.
  void handleSubscribeUpToDate(String nodeId, String sessionId) {
    if (nodeId.isEmpty || sessionId.isEmpty) return;
    _syncTrackers[mirrorKey(nodeId, sessionId)]?.markUpToDate();
  }

  /// Marks every currently tracked mirror for `fromSeq` catch-up after an
  /// unexpected transport drop so subsequent re-subscriptions stay contiguous,
  /// and stops all running detail pulls (`ADR 0007 §4.5`: reconnect never
  /// auto-resumes detail pulls).
  void beginReconnectResyncAll() {
    _detailManager.stopAllOnDisconnect();
    for (final tracker in _syncTrackers.values) {
      tracker.beginReconnectResync();
    }
  }

  /// Records a single-flight `session.subscribe` deadline/error without
  /// triggering automatic retries (`ADR 0007 §4.3`).
  void handleSubscribeFailure(String nodeId, String sessionId, String error) {
    final key = mirrorKey(nodeId, sessionId);
    final existing = _remoteMirrors[key];
    if (existing != null) {
      _remoteMirrors[key] = existing.copyWith(subscribeError: error);
    }
    final mapped = _mappedSnapshots[key];
    if (mapped != null) {
      final overlay =
          mapped.remoteCatalog ?? const RemoteSessionCatalogOverlay();
      _mappedSnapshots[key] = mapped.copyWith(
        remoteCatalog: overlay.copyWith(subscribeError: error),
      );
    }
    _syncMirrorController(key);
    onChanged();
  }

  void removeMirror(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    _detailManager.clearSession(key);
    _proseReassemblers.remove(key);
    _pendingApprovalEvents.remove(key);
    _remoteMirrors.remove(key);
    _mappedSnapshots.remove(key);
    _syncTrackers.remove(key);
    _mirrorControllers.remove(key)?.dispose();
    onChanged();
  }

  void clearMirrors() {
    _detailManager.clearAll();
    _proseReassemblers.clear();
    _pendingApprovalEvents.clear();
    _remoteMirrors.clear();
    _mappedSnapshots.clear();
    _syncTrackers.clear();
  }

  /// Keeps subscribed mirror headers (such as auto-generated session titles or
  /// status transitions) aligned with fresh `node.inventory` broadcasts.
  void syncHeadersFromInventory(
    String nodeId,
    List<HubRemoteSession> sessions,
  ) {
    final byId = <String, HubRemoteSession>{
      for (final s in sessions) s.id: s,
    };
    for (final entry in _remoteMirrors.entries.toList()) {
      final mirror = entry.value;
      if (mirror.nodeId != nodeId) continue;
      final incoming = byId[mirror.sessionId];
      if (incoming == null) continue;
      final prev = mirror.header;
      if (prev != null &&
          prev.title == incoming.title &&
          prev.status == incoming.status &&
          prev.workspacePath == incoming.workspacePath &&
          prev.agentId == incoming.agentId) {
        continue;
      }
      _remoteMirrors[entry.key] = mirror.copyWith(header: incoming);
      final mapped = _mappedSnapshots[entry.key];
      if (mapped != null &&
          mirror.pendingApprovals.isEmpty &&
          (incoming.status == 'idle' || incoming.status == 'error')) {
        _mappedSnapshots[entry.key] = HubSessionMapper.settleEntriesForStatus(
          mapped,
          wireStatus: incoming.status,
        );
      }
      _syncMirrorController(entry.key);
    }
  }

  void handleSessionSnapshot(HubEnvelope env) {
    late final CatalogSessionSnapshot snap;
    try {
      snap = CatalogSessionSnapshot.fromJson(env.payload);
    } on FormatException catch (err) {
      onLog?.call('Rejected invalid session.snapshot payload: ${err.message}');
      return;
    }

    final headerMap = snap.header;
    final nodeId =
        (env.nodeId != null && env.nodeId!.isNotEmpty)
            ? env.nodeId!
            : ((headerMap['nodeId'] as String?) ?? '');
    final sessionId =
        (headerMap['id'] as String?) ??
        (env.payload['sessionId'] as String?) ??
        '';
    if (nodeId.isEmpty || sessionId.isEmpty) return;

    final key = mirrorKey(nodeId, sessionId);
    final existing = _remoteMirrors[key];
    var header = headerMap.isNotEmpty
        ? HubRemoteSession.fromJson(headerMap, fallbackNodeId: nodeId)
        : existing?.header;
    final entries = snap.entries
        .map(catalogEntryToMirrorSummary)
        .toList(growable: false);
    final providerChanged =
        header != null &&
        existing?.header != null &&
        header.agentId.isNotEmpty &&
        header.agentId != existing!.header!.agentId;
    final configOptions = snap.configOptions
        .map(HubRemoteConfigOption.fromJson)
        .toList(growable: false);
    final effectiveConfigOptions = configOptions.isNotEmpty
        ? configOptions
        : (providerChanged
              ? const <HubRemoteConfigOption>[]
              : (existing?.configOptions ?? const <HubRemoteConfigOption>[]));
    _trackerFor(key).applySnapshot(snap.seq);

    final pendingIdSet = snap.pendingApprovalIds.toSet();
    final retainedApprovals = (existing?.pendingApprovals ??
            const <HubRemoteApprovalRequest>[])
        .where((a) => pendingIdSet.contains(a.approvalId))
        .toList(growable: false);
    final pendingEvents = _pendingApprovalEvents[key];
    if (pendingEvents != null) {
      pendingEvents.removeWhere((id, _) => !pendingIdSet.contains(id));
    }

    final resolvedHeader = header;
    if (resolvedHeader != null &&
        SessionSnapshot.isPlaceholderTitle(resolvedHeader.title)) {
      for (final entry in snap.entries) {
        if (entry is UserPromptCatalogEntry && entry.turnMeta?.isHost != true) {
          final fallback = SessionSnapshot.deriveFallbackTitle(entry.text);
          if (fallback != null) {
            header = resolvedHeader.copyWith(title: fallback);
          }
          break;
        }
      }
    }

    _remoteMirrors[key] =
        (existing ?? RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
            .copyWith(
              header: header,
              entries: entries,
              subagents: snap.subagents,
              configOptions: effectiveConfigOptions,
              pendingApprovals: List<HubRemoteApprovalRequest>.unmodifiable(
                retainedApprovals,
              ),
              lastSeq: snap.seq,
              isSubscribed: true,
              hasMoreBefore: snap.hasMoreBefore,
              nextBeforeCursor: snap.nextBeforeCursor,
              clearNextBeforeCursor: snap.nextBeforeCursor == null,
              totalEntryCount: snap.totalEntryCount,
              loadingMoreBefore: false,
              clearLoadMoreError: true,
              clearSubscribeError: true,
            );

    final profile = _resolveRemoteProfile(header);
    final baseSnapshot =
        _mappedSnapshots[key] ??
        _emptySnapshotFor(
          sessionId: sessionId,
          header: header,
          profile: profile,
        );
    final reassemblers = _proseReassemblers.putIfAbsent(
      key,
      () => <String, TextSliceReassembler>{},
    );
    final nextMapped = HubCatalogMapper.applyCatalogSnapshot(
      baseSnapshot,
      snap,
      profile: profile,
      proseReassemblers: reassemblers,
      isConnected: isConnected(),
    );
    _mappedSnapshots[key] = nextMapped;
    _syncMirrorController(key);
    onChanged();
    _detailManager.onSnapshotSynced(
      sessionKey: key,
      nodeId: nodeId,
      sessionId: sessionId,
      snapshot: nextMapped,
    );
  }

  /// Fetches the next older catalog page for `(nodeId, sessionId)` via the
  /// connection-wide single-flight scheduler (`ADR 0007 §4.3`), reassembling
  /// sliced prose entries and flagging gaps/missing cursors cleanly.
  Future<void> loadOlderEntries(
    String nodeId,
    String sessionId, {
    int limit = 60,
  }) async {
    final fetcher = onFetchEntriesPage;
    if (fetcher == null || !isConnected()) return;
    final key = mirrorKey(nodeId, sessionId);
    final cur = _remoteMirrors[key];
    if (cur == null || !cur.hasMoreBefore || cur.loadingMoreBefore) return;
    if (cur.nextBeforeCursor == null) {
      const msg = 'Missing pagination cursor while more entries remain.';
      _remoteMirrors[key] = cur.copyWith(
        hasMoreBefore: false,
        loadMoreError: msg,
      );
      final curMapped = _mappedSnapshots[key];
      if (curMapped != null) {
        _mappedSnapshots[key] = curMapped.copyWith(
          hasMoreBefore: false,
          loadMoreError: msg,
        );
      }
      _syncMirrorController(key);
      onChanged();
      return;
    }

    _remoteMirrors[key] = cur.copyWith(
      loadingMoreBefore: true,
      clearLoadMoreError: true,
    );
    final curMapped = _mappedSnapshots[key];
    if (curMapped != null) {
      _mappedSnapshots[key] = curMapped.copyWith(
        loadingMoreBefore: true,
        clearLoadMoreError: true,
      );
    }
    _syncMirrorController(key);
    onChanged();

    try {
      final page = await fetcher(
        nodeId: nodeId,
        sessionId: sessionId,
        beforeCursor: cur.nextBeforeCursor,
        maxEntries: limit,
      );
      final latest = _remoteMirrors[key];
      if (latest == null) return;

      final existingIds = <String>{
        for (final e in latest.entries)
          if (e.id.isNotEmpty) e.id,
      };
      final prependedWire = <HubRemoteTranscriptEntry>[
        for (final e in page.entries)
          if (e.id.isEmpty || !existingIds.contains(e.id))
            catalogEntryToMirrorSummary(e),
      ];
      final mergedWire = List<HubRemoteTranscriptEntry>.unmodifiable([
        ...prependedWire,
        ...latest.entries,
      ]);

      final missingCursorFault =
          page.hasMoreBefore && page.nextBeforeCursor == null;
      _remoteMirrors[key] = latest.copyWith(
        entries: mergedWire,
        hasMoreBefore: missingCursorFault ? false : page.hasMoreBefore,
        nextBeforeCursor: page.nextBeforeCursor,
        clearNextBeforeCursor: page.nextBeforeCursor == null,
        totalEntryCount: page.totalEntryCount,
        loadingMoreBefore: false,
        loadMoreError: missingCursorFault
            ? 'Pagination terminated early: missing nextBeforeCursor.'
            : null,
        clearLoadMoreError: !missingCursorFault,
      );

      final mapped = _mappedSnapshots[key];
      if (mapped != null) {
        final fallbackAgent = latest.header?.agentId ?? mapped.agentProfileId;
        final reassemblers = _proseReassemblers.putIfAbsent(
          key,
          () => <String, TextSliceReassembler>{},
        );
        var nextMapped = HubCatalogMapper.applyEntriesPage(
          mapped,
          page,
          proseReassemblers: reassemblers,
          fallbackAgentId: fallbackAgent,
        );
        if (missingCursorFault) {
          nextMapped = nextMapped.copyWith(
            hasMoreBefore: false,
            loadMoreError:
                'Pagination terminated early: missing nextBeforeCursor.',
          );
        }
        _mappedSnapshots[key] = nextMapped;
      }
      _syncMirrorController(key);
      onChanged();
    } catch (err) {
      final latest = _remoteMirrors[key];
      if (latest == null) return;
      final message = err.toString();
      _remoteMirrors[key] = latest.copyWith(
        loadingMoreBefore: false,
        loadMoreError: message,
      );
      final mapped = _mappedSnapshots[key];
      if (mapped != null) {
        _mappedSnapshots[key] = mapped.copyWith(
          loadingMoreBefore: false,
          loadMoreError: message,
        );
      }
      _syncMirrorController(key);
      onChanged();
    }
  }

  void handleSessionDelta(HubEnvelope env) {
    late final CatalogSessionDelta delta;
    try {
      delta = CatalogSessionDelta.fromJson(env.payload);
    } on FormatException catch (err) {
      onLog?.call('Rejected invalid session.delta payload: ${err.message}');
      return;
    }

    final nodeId = (env.nodeId ?? '').trim();
    final sessionId = delta.sessionId;
    if (nodeId.isEmpty || sessionId.isEmpty) return;

    final key = mirrorKey(nodeId, sessionId);
    final existing =
        _remoteMirrors[key] ??
        RemoteSessionMirror(
          nodeId: nodeId,
          sessionId: sessionId,
          header: findKnownSessionHeader(nodeId, sessionId),
          isSubscribed: true,
        );

    final tracker = _trackerFor(key, initialSeq: existing.lastSeq);
    final decision = tracker.ingestDelta(delta.seq);
    switch (decision.kind) {
      case DeltaIngestKind.ignoreDuplicate:
      case DeltaIngestKind.awaitingResync:
        return;
      case DeltaIngestKind.requestResync:
        if (isConnected()) {
          onResubscribe(
            nodeId,
            sessionId,
            trigger: HubSubscribeTrigger.auto,
          );
        }
        return;
      case DeltaIngestKind.apply:
        break;
    }

    final profile = _resolveRemoteProfile(existing.header);
    final baseSnapshot =
        _mappedSnapshots[key] ??
        _emptySnapshotFor(
          sessionId: sessionId,
          header: existing.header,
          profile: profile,
        );
    final reassemblers = _proseReassemblers.putIfAbsent(
      key,
      () => <String, TextSliceReassembler>{},
    );
    late final CatalogDeltaApplyResult applied;
    try {
      applied = HubCatalogMapper.applyCatalogDelta(
        baseSnapshot,
        delta,
        profile: profile,
        proseReassemblers: reassemblers,
        isConnected: isConnected(),
      );
    } on FormatException catch (err) {
      onLog?.call('Rejected invalid delta op payload: ${err.message}');
      return;
    }

    _mappedSnapshots[key] = applied.state;

    final header = applyMirrorDeltaHeaderUpdate(
      existingHeader: existing.header,
      nodeId: nodeId,
      sessionId: sessionId,
      ops: delta.ops,
      appliedState: applied.state,
    );
    final headerTitleChanged =
        header != null && header.title != existing.header?.title;

    final updatedSummaries = applied.state.entries
        .map(nativeEntryToMirrorSummary)
        .toList(growable: false);
    _remoteMirrors[key] = existing.copyWith(
      header: header,
      entries: List<HubRemoteTranscriptEntry>.unmodifiable(updatedSummaries),
      subagents: applied.state.subagents,
      lastSeq: delta.seq > existing.lastSeq ? delta.seq : existing.lastSeq,
    );

    _syncMirrorController(key);
    if (headerTitleChanged) {
      onHeaderUpdated?.call(nodeId, header);
    }
    onChanged();

    // Forward running-entry detailTag signals strictly for currently-expanded
    // cards (0 wire requests when collapsed).
    for (final signal in applied.runningSignals) {
      _detailManager.onRunningDetailSignal(sessionKey: key, signal: signal);
    }
  }

  void handleApprovalRequested(HubEnvelope env) {
    late final PaginatedApprovalRequestedEvent event;
    try {
      event = PaginatedApprovalRequestedEvent.fromJson(env.payload);
    } on FormatException catch (err) {
      onLog?.call('Rejected invalid approval.requested payload: ${err.message}');
      return;
    }

    final eventNodeId = event.nodeId?.trim();
    final nodeId = (eventNodeId != null && eventNodeId.isNotEmpty)
        ? eventNodeId
        : (env.nodeId ?? '').trim();
    if (event.approvalId.isEmpty || nodeId.isEmpty || event.sessionId.isEmpty) {
      return;
    }
    final key = mirrorKey(nodeId, event.sessionId);
    final existing =
        _remoteMirrors[key] ??
        RemoteSessionMirror(
          nodeId: nodeId,
          sessionId: event.sessionId,
          header: findKnownSessionHeader(nodeId, event.sessionId),
          isSubscribed: true,
        );

    final permPayload = event.permission;
    final summaryPerm = permPayload == null
        ? null
        : HubRemotePendingPermission(
            toolCallId: permPayload.toolCallId,
            toolName: permPayload.toolName,
            title: permPayload.title,
            kind: permPayload.kind,
            commandPreview: permPayload.commandPreview,
            options: permPayload.options
                .map(HubRemotePermissionOption.fromJson)
                .toList(growable: false),
          );
    final summaryReq = HubRemoteApprovalRequest(
      approvalId: event.approvalId,
      nodeId: nodeId,
      sessionId: event.sessionId,
      kind: event.kind,
      branchId: event.branchId,
      receivedAt: DateTime.tryParse(event.receivedAt) ?? DateTime.now().toUtc(),
      permission: summaryPerm,
      question: event.question?.toJson(),
    );
    final filtered = existing.pendingApprovals
        .where((a) => a.approvalId != event.approvalId)
        .toList();
    filtered.add(summaryReq);
    _remoteMirrors[key] = existing.copyWith(
      pendingApprovals: List<HubRemoteApprovalRequest>.unmodifiable(filtered),
    );
    _pendingApprovalEvents
        .putIfAbsent(
          key,
          () => <String, PaginatedApprovalRequestedEvent>{},
        )[event.approvalId] = event;

    final profile = _resolveRemoteProfile(existing.header);
    final baseSnapshot =
        _mappedSnapshots[key] ??
        _emptySnapshotFor(
          sessionId: event.sessionId,
          header: existing.header,
          profile: profile,
        );
    _mappedSnapshots[key] = HubCatalogMapper.applyPaginatedApproval(
      baseSnapshot,
      event,
    );
    _syncMirrorController(key);
    onChanged();
  }

  void handleApprovalResolved(HubEnvelope env) {
    final approvalId = (env.payload['approvalId'] as String?) ?? '';
    if (approvalId.isEmpty) return;
    var changed = false;
    for (final entry in _remoteMirrors.entries.toList()) {
      final before = entry.value.pendingApprovals;
      final after = before
          .where((a) => a.approvalId != approvalId)
          .toList(growable: false);
      if (after.length != before.length) {
        _remoteMirrors[entry.key] = entry.value.copyWith(
          pendingApprovals: after,
        );
        final eventsMap = _pendingApprovalEvents[entry.key];
        eventsMap?.remove(approvalId);

        final mapped = _mappedSnapshots[entry.key];
        if (mapped != null) {
          var nextMapped = HubSessionMapper.applyApprovalResolved(mapped).state;
          final prevOverlay = nextMapped.remoteCatalog;
          if (prevOverlay != null) {
            nextMapped = nextMapped.copyWith(
              remoteCatalog: prevOverlay.withoutApprovalDetail(approvalId),
            );
          }
          if (eventsMap != null) {
            for (final remaining in eventsMap.values) {
              nextMapped = HubCatalogMapper.applyPaginatedApproval(
                nextMapped,
                remaining,
              );
            }
          }
          _mappedSnapshots[entry.key] = nextMapped;
        }
        _syncMirrorController(entry.key);
        changed = true;
      }
    }
    if (changed) {
      onChanged();
    }
  }

  void _syncMirrorController(String key) {
    final controller = _mirrorControllers[key];
    if (controller == null) return;
    final mirror = _remoteMirrors[key];
    if (mirror == null) return;
    final mapped = _mappedSnapshots[key];
    final effectiveAgentId =
        (mirror.header?.agentId.isNotEmpty == true)
            ? mirror.header!.agentId
            : (mapped?.agentProfileId ?? '');
    final profile = _resolveRemoteProfile(
      mirror.header,
      nodeId: mirror.nodeId,
      agentIdOverride: effectiveAgentId,
    );
    controller.applyRemoteState(
      buildSyncedMirrorSnapshot(
        mirror: mirror,
        profile: profile,
        mapped: mapped,
        isConnected: isConnected(),
      ),
      profile: profile,
    );
  }

  AgentProfile _resolveRemoteProfile(
    HubRemoteSession? header, {
    String? nodeId,
    String? agentIdOverride,
  }) => resolveRemoteMirrorProfile(
    agentRegistry: agentRegistry,
    findKnownRemoteAgent: findKnownRemoteAgent,
    header: header,
    nodeId: nodeId,
    agentIdOverride: agentIdOverride,
  );

  SessionSnapshot _emptySnapshotFor({
    required String sessionId,
    required HubRemoteSession? header,
    required AgentProfile profile,
  }) => buildEmptyMirrorSnapshot(
    sessionId: sessionId,
    header: header,
    profile: profile,
    isConnected: isConnected(),
  );

  /// Applies an unsolicited or correlated `session.branch.disposed` event to
  /// mark matching [BranchHandle] records as [BranchHandleStatus.disposed].
  void handleBranchDisposed(HubEnvelope env) {
    final nodeId = (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
    final sessionId = (env.payload['sessionId'] as String?) ?? '';
    final branchId = (env.payload['branchId'] as String?) ?? '';
    final agentProfileId = env.payload['agentProfileId'] as String?;
    if (nodeId.isEmpty || sessionId.isEmpty || branchId.isEmpty) return;
    final key = mirrorKey(nodeId, sessionId);
    final mapped = _mappedSnapshots[key];
    if (mapped == null) return;
    var changed = false;
    final updatedHandles = mapped.branchHandles
        .map((h) {
          final matches =
              h.branchId == branchId &&
              (agentProfileId == null ||
                  agentProfileId.isEmpty ||
                  h.agentProfileId == agentProfileId);
          if (matches && h.status != BranchHandleStatus.disposed) {
            changed = true;
            return h.copyWith(status: BranchHandleStatus.disposed);
          }
          return h;
        })
        .toList(growable: false);
    if (!changed) return;
    _mappedSnapshots[key] = mapped.copyWith(
      branchHandles: List<BranchHandle>.unmodifiable(updatedHandles),
    );
    _syncMirrorController(key);
    onChanged();
  }

  void dispose() {
    _detailManager.clearAll();
    _proseReassemblers.clear();
    _pendingApprovalEvents.clear();
    for (final c in _mirrorControllers.values) {
      c.dispose();
    }
    _mirrorControllers.clear();
    _remoteMirrors.clear();
    _mappedSnapshots.clear();
    _syncTrackers.clear();
    unawaited(_remoteEventBus.dispose());
  }
}
