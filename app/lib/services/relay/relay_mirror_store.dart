import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../../agents/agent_profile.dart';
import '../../agents/agent_registry.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/hub_protocol.dart';
import '../../infra/hub_sync.dart';
import '../../session/agent_state_event.dart';
import '../../session/hub_session_mapper.dart';
import '../../session/session_controller.dart';
import '../../session/transcript_models.dart';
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
    required this.onDecideApproval,
    required this.onSetSessionConfig,
    this.onSwitchProvider,
    this.onCompactSession,
    this.onControlQueue,
    required this.onRunShellCommand,
    this.onFetchEntriesPage,
    required this.onResubscribe,
    required this.onChanged,
    this.onHeaderUpdated,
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
  })
  onSendPrompt;
  final void Function({required String nodeId, required String sessionId})
  onCancelTurn;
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
  final Future<RemoteSessionEntriesPage> Function({
    required String nodeId,
    required String sessionId,
    int? beforeSeq,
    int limit,
  })?
  onFetchEntriesPage;
  final void Function(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
  })
  onResubscribe;
  final VoidCallback onChanged;
  final void Function(String nodeId, HubRemoteSession header)? onHeaderUpdated;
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

  final Map<String, RemoteSessionMirror> _remoteMirrors =
      <String, RemoteSessionMirror>{};
  final Map<String, SessionSnapshot> _mappedSnapshots =
      <String, SessionSnapshot>{};
  final Map<String, SessionSyncTracker> _syncTrackers =
      <String, SessionSyncTracker>{};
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
    final snapshot = _buildRemoteSessionSnapshot(
      mirror: mirror,
      profile: profile,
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
          );
        },
        onCancelTurn: () {
          onCancelTurn(nodeId: nodeId, sessionId: sessionId);
        },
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
                        ? _toNativeConfigOptions(remoteAgent.configOptions)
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
  /// unexpected transport drop so subsequent re-subscriptions stay contiguous.
  void beginReconnectResyncAll() {
    for (final tracker in _syncTrackers.values) {
      tracker.beginReconnectResync();
    }
  }

  void removeMirror(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    _remoteMirrors.remove(key);
    _mappedSnapshots.remove(key);
    _syncTrackers.remove(key);
    _mirrorControllers.remove(key)?.dispose();
    onChanged();
  }

  void clearMirrors() {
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
    final headerRaw = env.payload['header'];
    final headerMap = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final nodeId = env.nodeId ?? (headerMap['nodeId'] as String?) ?? '';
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
    final rawEntries = env.payload['entries'];
    final entries = rawEntries is List
        ? rawEntries
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteTranscriptEntry.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : const <HubRemoteTranscriptEntry>[];
    final providerChanged =
        header != null &&
        existing?.header != null &&
        header.agentId.isNotEmpty &&
        header.agentId != existing!.header!.agentId;
    final rawConfigOptions = env.payload['configOptions'];
    final configOptions = rawConfigOptions is List
        ? rawConfigOptions
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteConfigOption.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : (providerChanged
              ? const <HubRemoteConfigOption>[]
              : (existing?.configOptions ?? const <HubRemoteConfigOption>[]));
    final seq = env.payload['seq'] is num
        ? (env.payload['seq']! as num).toInt()
        : (existing?.lastSeq ?? 0);
    _trackerFor(key).applySnapshot(seq);

    final hasPendingApprovalsKey =
        env.payload.containsKey('pendingApprovals') ||
        env.payload.containsKey('pendingApproval');
    List<HubRemoteApprovalRequest>? parsedPendingApprovals;
    if (hasPendingApprovalsKey) {
      final collected = <HubRemoteApprovalRequest>[];
      final seenIds = <String>{};
      void ingestRawApproval(Object? raw) {
        if (raw is! Map) return;
        final map = raw.map((k, v) => MapEntry(k.toString(), v));
        final parsed = HubRemoteApprovalRequest.fromJson(
          map,
          fallbackNodeId: nodeId,
        );
        if (parsed.approvalId.isEmpty || !seenIds.add(parsed.approvalId)) {
          return;
        }
        collected.add(
          parsed.sessionId.isNotEmpty
              ? parsed
              : HubRemoteApprovalRequest(
                  approvalId: parsed.approvalId,
                  nodeId: parsed.nodeId.isNotEmpty ? parsed.nodeId : nodeId,
                  sessionId: sessionId,
                  kind: parsed.kind,
                  receivedAt: parsed.receivedAt,
                  permission: parsed.permission,
                  question: parsed.question,
                ),
        );
      }

      ingestRawApproval(env.payload['pendingApproval']);
      final rawPendingApprovals = env.payload['pendingApprovals'];
      if (rawPendingApprovals is List) {
        for (final item in rawPendingApprovals) {
          ingestRawApproval(item);
        }
      }
      parsedPendingApprovals = List<HubRemoteApprovalRequest>.unmodifiable(
        collected,
      );
    }

    final hasMoreBefore = env.payload['hasMoreBefore'] == true;
    final oldestSeq = env.payload['oldestSeq'] is num
        ? (env.payload['oldestSeq']! as num).toInt()
        : null;
    final totalEntryCount = env.payload['totalEntryCount'] is num
        ? (env.payload['totalEntryCount']! as num).toInt()
        : entries.length;

    final resolvedHeader = header;
    if (resolvedHeader != null &&
        SessionSnapshot.isPlaceholderTitle(resolvedHeader.title)) {
      for (final entry in entries) {
        if (entry.type == 'user_prompt') {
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
              configOptions: configOptions,
              pendingApprovals: parsedPendingApprovals,
              lastSeq: seq,
              isSubscribed: true,
              hasMoreBefore: hasMoreBefore,
              oldestSeq: oldestSeq,
              clearOldestSeq: oldestSeq == null,
              totalEntryCount: totalEntryCount,
              loadingMoreBefore: false,
              clearLoadMoreError: true,
            );
    final profile = _resolveRemoteProfile(header);
    final baseSnapshot = _mappedSnapshots[key] ??
        _emptySnapshotFor(sessionId: sessionId, header: header, profile: profile);
    _mappedSnapshots[key] = HubSessionMapper.applySnapshot(
      baseSnapshot,
      env.payload,
      profile: profile,
    ).state.copyWith(
      acpSessionId: isConnected() ? sessionId : null,
      hasMoreBefore: hasMoreBefore,
      oldestLoadedSeq: oldestSeq,
      clearOldestLoadedSeq: oldestSeq == null,
      totalEntryCount: totalEntryCount,
      loadingMoreBefore: false,
      clearLoadMoreError: true,
    );
    _syncMirrorController(key);
    onChanged();
  }

  /// Fetches the next older page of transcript entries for `(nodeId, sessionId)`
  /// and prepends deduplicated entries without disrupting scroll position.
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
        beforeSeq: cur.oldestSeq,
        limit: limit,
      );
      final latest = _remoteMirrors[key];
      if (latest == null) return;

      final existingIds = <String>{
        for (final e in latest.entries)
          if (e.id.isNotEmpty) e.id,
      };
      final prependedWire = <HubRemoteTranscriptEntry>[
        for (final e in page.entries)
          if (e.id.isEmpty || !existingIds.contains(e.id)) e,
      ];
      final mergedWire = List<HubRemoteTranscriptEntry>.unmodifiable([
        ...prependedWire,
        ...latest.entries,
      ]);

      final nextTotal = page.totalEntryCount ?? latest.totalEntryCount;
      _remoteMirrors[key] = latest.copyWith(
        entries: mergedWire,
        hasMoreBefore: page.hasMoreBefore,
        oldestSeq: page.oldestSeq,
        clearOldestSeq: page.oldestSeq == null,
        totalEntryCount: nextTotal,
        loadingMoreBefore: false,
        clearLoadMoreError: true,
      );

      final mapped = _mappedSnapshots[key];
      if (mapped != null) {
        final mappedIds = <String>{
          for (final e in mapped.entries)
            if (e.id.isNotEmpty) e.id,
        };
        final fallbackAgent = latest.header?.agentId ?? mapped.agentProfileId;
        final prependedNative = <TranscriptEntry>[
          for (final raw in page.rawEntries)
            if ((raw['id'] as String?)?.isNotEmpty != true ||
                !mappedIds.contains(raw['id']))
              HubSessionMapper.entryFromJson(
                raw,
                fallbackAgentId: fallbackAgent,
              ),
        ];
        _mappedSnapshots[key] = mapped.copyWith(
          entries: List<TranscriptEntry>.unmodifiable([
            ...prependedNative,
            ...mapped.entries,
          ]),
          hasMoreBefore: page.hasMoreBefore,
          oldestLoadedSeq: page.oldestSeq,
          clearOldestLoadedSeq: page.oldestSeq == null,
          totalEntryCount: nextTotal,
          loadingMoreBefore: false,
          clearLoadMoreError: true,
        );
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
    final nodeId = (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
    final sessionId = (env.payload['sessionId'] as String?) ?? '';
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
    final rawSeq = env.payload['seq'];
    final int seq;
    if (rawSeq is num && rawSeq.toInt() > 0) {
      final incomingSeq = rawSeq.toInt();
      final tracker = _trackerFor(key, initialSeq: existing.lastSeq);
      final decision = tracker.ingestDelta(incomingSeq);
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
          seq = incomingSeq;
      }
    } else {
      seq = existing.lastSeq;
    }
    final rawOps = env.payload['ops'];
    if (rawOps is! List) return;

    final entries = List<HubRemoteTranscriptEntry>.of(existing.entries);
    var header = existing.header;

    for (final rawOp in rawOps) {
      if (rawOp is! Map) continue;
      final op = rawOp.map((k, v) => MapEntry(k.toString(), v));
      switch (op['op']) {
        case 'entry_append':
          final entryRaw = op['entry'];
          if (entryRaw is Map) {
            final parsed = HubRemoteTranscriptEntry.fromJson(
              entryRaw.map((k, v) => MapEntry(k.toString(), v)),
            );
            final existingIdx = entries.indexWhere((e) => e.id == parsed.id);
            if (existingIdx >= 0) {
              entries[existingIdx] = parsed;
            } else {
              entries.add(parsed);
            }
            if (parsed.type == 'user_prompt' &&
                header != null &&
                SessionSnapshot.isPlaceholderTitle(header.title)) {
              final fallback = SessionSnapshot.deriveFallbackTitle(parsed.text);
              if (fallback != null) {
                header = header.copyWith(
                  title: fallback,
                  entryCount: entries.length,
                  updatedAt: DateTime.now().toUtc(),
                );
              }
            }
          }
        case 'text_append':
          final entryId = op['entryId'] as String?;
          final delta = (op['delta'] as String?) ?? '';
          final isStreaming = op['isStreaming'] as bool?;
          if (entryId != null) {
            final idx = entries.indexWhere((e) => e.id == entryId);
            if (idx >= 0) {
              entries[idx] = entries[idx].copyWith(
                text: '${entries[idx].text}$delta',
                isStreaming: isStreaming ?? entries[idx].isStreaming,
              );
            }
          }
        case 'entry_update':
          final entryId = op['entryId'] as String?;
          final entryRaw = op['entry'];
          if (entryRaw is Map) {
            final parsed = HubRemoteTranscriptEntry.fromJson(
              entryRaw.map((k, v) => MapEntry(k.toString(), v)),
            );
            final targetId = entryId ?? parsed.id;
            final idx = entries.indexWhere((e) => e.id == targetId);
            if (idx >= 0) {
              entries[idx] = parsed;
            } else {
              entries.add(parsed);
            }
          }
        case 'title_update':
          final nextTitle = (op['title'] as String?)?.trim();
          if (nextTitle != null && nextTitle.isNotEmpty) {
            header =
                (header ??
                        HubRemoteSession(
                          id: sessionId,
                          nodeId: nodeId,
                          title: nextTitle,
                          agentId: '',
                          status: 'idle',
                        ))
                    .copyWith(
                      title: nextTitle,
                      entryCount: entries.length,
                      updatedAt: DateTime.now().toUtc(),
                    );
          }
        case 'status_update':
          final nextStatus = op['status'] as String?;
          final nextTitle = (op['title'] as String?)?.trim();
          if (header != null &&
              ((nextStatus != null && nextStatus.isNotEmpty) ||
                  (nextTitle != null && nextTitle.isNotEmpty))) {
            header = header.copyWith(
              status: (nextStatus != null && nextStatus.isNotEmpty)
                  ? nextStatus
                  : null,
              title: (nextTitle != null && nextTitle.isNotEmpty)
                  ? nextTitle
                  : null,
              entryCount: entries.length,
              updatedAt: DateTime.now().toUtc(),
            );
          }
      }
    }

    if (header != null && header.entryCount != entries.length) {
      header = header.copyWith(entryCount: entries.length);
    }

    final headerTitleChanged =
        header != null && header.title != existing.header?.title;

    _remoteMirrors[key] = existing.copyWith(
      header: header,
      entries: List<HubRemoteTranscriptEntry>.unmodifiable(entries),
      lastSeq: seq > existing.lastSeq ? seq : existing.lastSeq,
    );
    final profile = _resolveRemoteProfile(header);
    final baseSnapshot = _mappedSnapshots[key] ??
        _emptySnapshotFor(sessionId: sessionId, header: header, profile: profile);
    _mappedSnapshots[key] = HubSessionMapper.applyDeltaOps(
      baseSnapshot,
      rawOps,
      profile: profile,
    ).state.copyWith(acpSessionId: isConnected() ? sessionId : null);
    _syncMirrorController(key);
    if (headerTitleChanged) {
      onHeaderUpdated?.call(nodeId, header);
    }
    onChanged();
  }

  void handleApprovalRequested(HubEnvelope env) {
    final req = HubRemoteApprovalRequest.fromJson(
      env.payload,
      fallbackNodeId: env.nodeId ?? '',
    );
    if (req.approvalId.isEmpty || req.nodeId.isEmpty || req.sessionId.isEmpty) {
      return;
    }
    final key = mirrorKey(req.nodeId, req.sessionId);
    final existing =
        _remoteMirrors[key] ??
        RemoteSessionMirror(
          nodeId: req.nodeId,
          sessionId: req.sessionId,
          header: findKnownSessionHeader(req.nodeId, req.sessionId),
          isSubscribed: true,
        );
    final filtered = existing.pendingApprovals
        .where((a) => a.approvalId != req.approvalId)
        .toList();
    filtered.add(req);
    _remoteMirrors[key] = existing.copyWith(
      pendingApprovals: List<HubRemoteApprovalRequest>.unmodifiable(filtered),
    );
    final profile = _resolveRemoteProfile(existing.header);
    final baseSnapshot = _mappedSnapshots[key] ??
        _emptySnapshotFor(
          sessionId: req.sessionId,
          header: existing.header,
          profile: profile,
        );
    _mappedSnapshots[key] = HubSessionMapper.applyApprovalRequested(
      baseSnapshot,
      env.payload,
    ).state;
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
        final mapped = _mappedSnapshots[entry.key];
        if (mapped != null) {
          var nextMapped = HubSessionMapper.applyApprovalResolved(mapped).state;
          for (final remaining in after) {
            nextMapped = HubSessionMapper.applyApprovalRequested(
              nextMapped,
              remaining.toJson(),
            ).state;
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
      _buildRemoteSessionSnapshot(mirror: mirror, profile: profile),
      profile: profile,
    );
  }

  AgentProfile _resolveRemoteProfile(
    HubRemoteSession? header, {
    String? nodeId,
    String? agentIdOverride,
  }) {
    final agentId = (agentIdOverride != null && agentIdOverride.isNotEmpty)
        ? agentIdOverride
        : (header?.agentId ?? '');
    if (agentId.isNotEmpty) {
      for (final p in agentRegistry.profiles) {
        if (p.id == agentId) return p;
      }
      final effectiveNodeId = nodeId ?? header?.nodeId ?? '';
      final remoteAgent = effectiveNodeId.isNotEmpty
          ? findKnownRemoteAgent?.call(effectiveNodeId, agentId)
          : null;
      if (remoteAgent != null) {
        final remoteKind = AgentProviderKind.fromWire(
          remoteAgent.providerKind.isNotEmpty
              ? remoteAgent.providerKind
              : remoteAgent.id,
        );
        return AgentProfile(
          id: remoteAgent.id,
          name: remoteAgent.name.isNotEmpty ? remoteAgent.name : remoteAgent.id,
          command: '',
          isBuiltIn: remoteKind != AgentProviderKind.custom,
          providerKind: remoteKind,
        );
      }
      final kind = AgentProviderKind.fromWire(agentId);
      if (kind != AgentProviderKind.custom) {
        for (final p in agentRegistry.profiles) {
          if (p.providerKind == kind) return p;
        }
      }
      return AgentProfile(
        id: agentId,
        name: agentId,
        command: '',
        isBuiltIn: false,
        providerKind: kind,
      );
    }
    if (agentRegistry.profiles.isNotEmpty) {
      return agentRegistry.profiles.first;
    }
    return AgentPresets.agy();
  }

  SessionSnapshot _emptySnapshotFor({
    required String sessionId,
    required HubRemoteSession? header,
    required AgentProfile profile,
  }) => SessionSnapshot(
    id: sessionId,
    agentProfileId: profile.id,
    workspacePath: header?.workspacePath ?? '',
    title: header?.title,
    acpSessionId: isConnected() ? sessionId : null,
    entriesLoaded: true,
    participatingAgentIds: <String>[profile.id],
    updatedAt: header?.updatedAt,
  );

  SessionSnapshot _buildRemoteSessionSnapshot({
    required RemoteSessionMirror mirror,
    required AgentProfile profile,
  }) {
    final key = mirrorKey(mirror.nodeId, mirror.sessionId);
    final mapped = _mappedSnapshots[key];
    if (mapped != null) {
      final header = mirror.header;
      final agentChanged = mapped.agentProfileId != profile.id;
      return mapped.copyWith(
        agentProfileId: profile.id,
        workspacePath: header?.workspacePath ?? mapped.workspacePath,
        title: (header?.title != null && header!.title.isNotEmpty)
            ? header.title
            : mapped.title,
        acpSessionId: isConnected() ? mirror.sessionId : null,
        clearModels: agentChanged,
        clearModes: agentChanged,
        configOptions: agentChanged ? const <ConfigOption>[] : null,
        clearActiveTierLabel: agentChanged,
        updatedAt: header?.updatedAt ?? mapped.updatedAt,
      );
    }
    return _emptySnapshotFor(
      sessionId: mirror.sessionId,
      header: mirror.header,
      profile: profile,
    );
  }

  static List<ConfigOption> _toNativeConfigOptions(
    List<HubRemoteConfigOption> remoteOpts,
  ) => remoteOpts
      .map(
        (opt) => ConfigOption(
          id: opt.id,
          name: opt.name,
          category: opt.category,
          description: opt.description,
          type: 'select',
          currentValue: opt.currentValue,
          options: opt.options
              .map(
                (c) => ConfigOptionChoice(
                  value: c.value,
                  name: c.name,
                  description: c.description,
                  group: c.group,
                ),
              )
              .toList(growable: false),
        ),
      )
      .toList(growable: false);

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
