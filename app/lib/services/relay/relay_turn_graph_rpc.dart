import 'package:polyglot_core/polyglot_core.dart' show HubClientTransport;

import '../../agents/composer_attachment.dart';
import '../../infra/hub_protocol.dart';
import '../../session/hub_catalog_mapper.dart';
import '../../session/remote_catalog_state.dart';
import '../../session/runtime/session_mainline_reset.dart'
    show MainlineResetOutcome;
import '../../session/transcript_models.dart';

/// Standalone Turn Graph & Side-Branch Remote RPC collaborator (`ADR 0007`,
/// `ADR 0010`).
///
/// Wraps [HubClientTransport] directly to serialize `session.mainline.*` and
/// `session.branch.*` envelopes and decode wire results without `part`/`part of`
/// coupling or reverse imports on `hub_relay_service.dart`.
final class RelayTurnGraphRpcClient {
  const RelayTurnGraphRpcClient({required this.transport});

  final HubClientTransport transport;

  /// Default correlated RPC timeout for lightweight mainline/branch mutations
  /// (`reset`, `undo_reset`, `dispose`, `prune`, `peek`).
  static const Duration _standardRpcTimeout = Duration(seconds: 20);

  /// Timeout for control/metadata RPCs (`cancel`, `update`, `restore`).
  static const Duration _controlRpcTimeout = Duration(seconds: 15);

  /// Timeout for dispatching a multi-turn branch prompt (`session.branch.send`).
  static const Duration _branchPromptTimeout = Duration(seconds: 25);

  /// Timeout for spawning one or more remote side branches (`fork`, `broadcast`).
  static const Duration _branchSpawnTimeout = Duration(seconds: 30);

  /// Timeout for landing a single branch (may involve host-side summarization).
  static const Duration _branchLandTimeout = Duration(seconds: 45);

  /// Timeout for atomically landing a batch of side branches.
  static const Duration _branchLandBatchTimeout = Duration(seconds: 60);

  // ---------------------------------------------------------------------------
  // Turn Graph & Side-Branch Remote RPCs (ADR 0007)
  // ---------------------------------------------------------------------------

  /// Resets the remote session's linear mainline to [anchorEntryId] via
  /// `session.mainline.reset`.
  Future<MainlineResetOutcome?> resetRemoteMainline({
    required String nodeId,
    required String sessionId,
    required String anchorEntryId,
    bool includeAnchor = false,
    String? reason,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionMainlineReset,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'anchorEntryId': anchorEntryId,
        if (includeAnchor) 'includeAnchor': true,
        if (reason != null && reason.isNotEmpty) 'reason': reason,
      },
    );
    final res = await transport.sendCorrelatedRpc(
      env,
      timeout: _standardRpcTimeout,
      timeoutMessage: 'Timed out resetting remote mainline.',
    );
    return MainlineResetOutcome(
      anchorEntryId: (res['anchorEntryId'] as String?) ?? anchorEntryId,
      previousEpoch: (res['previousEpoch'] as num?)?.toInt() ?? 0,
      mainlineEpoch: (res['mainlineEpoch'] as num?)?.toInt() ?? 0,
      detachedEntryIds: res['detachedEntryIds'] is List
          ? List<String>.unmodifiable(
              (res['detachedEntryIds']! as List).whereType<String>(),
            )
          : const <String>[],
      detachedBranchIds: res['detachedBranchIds'] is List
          ? List<String>.unmodifiable(
              (res['detachedBranchIds']! as List).whereType<String>(),
            )
          : const <String>[],
      unlandedBranchIds: res['unlandedBranchIds'] is List
          ? List<String>.unmodifiable(
              (res['unlandedBranchIds']! as List).whereType<String>(),
            )
          : const <String>[],
      noOp: res['noOp'] == true,
    );
  }

  /// Reverts the most recent remote mainline reset via `session.mainline.undo_reset`.
  Future<bool> undoRemoteMainlineReset({
    required String nodeId,
    required String sessionId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionMainlineUndoReset,
      nodeId: nodeId,
      payload: <String, Object?>{'nodeId': nodeId, 'sessionId': sessionId},
    );
    await transport.sendCorrelatedRpc(
      env,
      timeout: _standardRpcTimeout,
      timeoutMessage: 'Timed out undoing remote mainline reset.',
    );
    return true;
  }

  /// Disposes a remote side branch's upstream ACP session via `session.branch.dispose`.
  Future<void> disposeRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchDispose,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        if (agentProfileId != null && agentProfileId.isNotEmpty)
          'agentProfileId': agentProfileId,
        'reason': reason.wireValue,
      },
    );
    await transport.sendCorrelatedRpc(
      env,
      timeout: _standardRpcTimeout,
      timeoutMessage: 'Timed out disposing remote branch.',
    );
  }

  /// Fans out a prompt across 1–10 target models on a remote node via
  /// `session.branch.broadcast`.
  Future<List<SideBranch>> broadcastRemoteBranches({
    required String nodeId,
    required String sessionId,
    required String prompt,
    required List<BranchTargetSpec> targets,
    String? anchorEntryId,
    bool autoLand = false,
    BranchReturnPolicy? returnPolicy,
    int? maxRounds,
    int fanoutDepth = 0,
    int? directInsertMaxChars,
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
  }) async {
    final attSummaries = attachments
        .map((a) => PromptAttachmentSummary.fromAttachment(a).toJson())
        .toList(growable: false);
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchBroadcast,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'prompt': prompt,
        'targets': targets.map((t) => t.toJson()).toList(growable: false),
        if (anchorEntryId != null && anchorEntryId.isNotEmpty)
          'anchorEntryId': anchorEntryId,
        if (autoLand) 'autoLand': true,
        if (returnPolicy != null) 'returnPolicy': returnPolicy.wireValue,
        'maxRounds': ?maxRounds,
        if (fanoutDepth > 0) 'fanoutDepth': fanoutDepth,
        'directInsertMaxChars': ?directInsertMaxChars,
        if (attSummaries.isNotEmpty) 'attachments': attSummaries,
      },
    );
    final res = await transport.sendCorrelatedRpc(
      env,
      timeout: _branchSpawnTimeout,
      timeoutMessage: 'Timed out broadcasting remote branches.',
    );
    final rawBranches = res['branches'];
    if (rawBranches is List) {
      return rawBranches
          .whereType<Map<Object?, Object?>>()
          .map(SideBranch.fromJson)
          .toList(growable: false);
    }
    return const <SideBranch>[];
  }

  /// Forks a single side branch on a remote node via `session.branch.fork`.
  Future<SideBranch?> forkRemoteBranch({
    required String nodeId,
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
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchFork,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'anchorEntryId': anchorEntryId,
        'agentProfileId': agentProfileId,
        if (prompt != null && prompt.isNotEmpty) 'prompt': prompt,
        if (title != null && title.isNotEmpty) 'title': title,
        if (worktreePath != null && worktreePath.isNotEmpty)
          'worktreePath': worktreePath,
        if (bypassPermissions) 'bypassPermissions': true,
        if (autoLand) 'autoLand': true,
        if (returnPolicy != null) 'returnPolicy': returnPolicy.wireValue,
        if (configOverrides != null && configOverrides.isNotEmpty)
          'configOverrides': configOverrides,
        if (fanoutDepth > 0) 'fanoutDepth': fanoutDepth,
      },
    );
    final res = await transport.sendCorrelatedRpc(
      env,
      timeout: _branchSpawnTimeout,
      timeoutMessage: 'Timed out forking remote branch.',
    );
    final rawBranch = res['branch'];
    if (rawBranch is Map<Object?, Object?>) {
      return SideBranch.fromJson(rawBranch);
    }
    final rawBranches = res['branches'];
    if (rawBranches is List && rawBranches.isNotEmpty) {
      final first = rawBranches.first;
      if (first is Map<Object?, Object?>) return SideBranch.fromJson(first);
    }
    return null;
  }

  /// Lands a remote side branch onto `main` via `session.branch.land`.
  Future<BranchLandOutcome?> landRemoteBranch({
    required String nodeId,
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
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchLand,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'summaryText': ?summaryText,
        'directInsertMaxChars': ?directInsertMaxChars,
        'disposeUpstream': disposeUpstream,
        if (switchAdopted) 'switchAdopted': true,
        if (replaceSummaryEntryId != null && replaceSummaryEntryId.isNotEmpty)
          'replaceSummaryEntryId': replaceSummaryEntryId,
        if (landedBy != null) 'landedBy': landedBy.wireValue,
        if (mergeGroupId != null && mergeGroupId.isNotEmpty)
          'mergeGroupId': mergeGroupId,
        if (skipSummarization) 'skipSummarization': true,
      },
    );
    final res = await transport.sendCorrelatedRpc(
      env,
      timeout: _branchLandTimeout,
      timeoutMessage: 'Timed out landing remote branch.',
    );
    final rawMg = (res['mergeGroupId'] as String?)?.trim();
    return BranchLandOutcome(
      branchId: (res['branchId'] as String?) ?? branchId,
      summaryEntryId: (res['summaryEntryId'] as String?) ?? '',
      directInserted: res['directInserted'] == true,
      disposedUpstream: res['disposedUpstream'] == true,
      disposalDeferred: res['disposalDeferred'] == true,
      replacedExisting: res['replacedExisting'] == true,
      mainlineEpoch: (res['mainlineEpoch'] as num?)?.toInt(),
      mergeGroupId: rawMg != null && rawMg.isNotEmpty ? rawMg : null,
      summarized: res['summarized'] == true,
    );
  }

  /// Atomically lands multiple remote side branches in caller order via
  /// `session.branch.land_batch`.
  Future<BranchLandBatchOutcome?> landRemoteBranchesBatch({
    required String nodeId,
    required String sessionId,
    required List<String> branchIds,
    bool switchAdopted = false,
    Map<String, String>? summaryTexts,
    int? directInsertMaxChars,
    bool disposeUpstream = true,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization = false,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchLandBatch,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchIds': branchIds,
        if (switchAdopted) 'switchAdopted': true,
        if (summaryTexts != null && summaryTexts.isNotEmpty)
          'summaryTexts': summaryTexts,
        'directInsertMaxChars': ?directInsertMaxChars,
        'disposeUpstream': disposeUpstream,
        if (landedBy != null) 'landedBy': landedBy.wireValue,
        if (mergeGroupId != null && mergeGroupId.isNotEmpty)
          'mergeGroupId': mergeGroupId,
        if (skipSummarization) 'skipSummarization': true,
      },
    );
    final res = await transport.sendCorrelatedRpc(
      env,
      timeout: _branchLandBatchTimeout,
      timeoutMessage: 'Timed out batch-landing remote branches.',
    );
    final rawBatchMg = (res['mergeGroupId'] as String?)?.trim();
    final batchMg =
        rawBatchMg != null && rawBatchMg.isNotEmpty ? rawBatchMg : null;
    final rawItems = res['items'];
    final items = rawItems is List
        ? rawItems
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) {
                  final itemMg = (m['mergeGroupId'] as String?)?.trim();
                  return BranchLandOutcome(
                    branchId: (m['branchId'] as String?) ?? '',
                    summaryEntryId: (m['summaryEntryId'] as String?) ?? '',
                    directInserted: m['directInserted'] == true,
                    disposedUpstream: m['disposedUpstream'] == true,
                    disposalDeferred: m['disposalDeferred'] == true,
                    replacedExisting: m['replacedExisting'] == true,
                    mainlineEpoch: (res['mainlineEpoch'] as num?)?.toInt(),
                    mergeGroupId: itemMg != null && itemMg.isNotEmpty
                        ? itemMg
                        : batchMg,
                    summarized: m['summarized'] == true,
                  );
                },
              )
              .toList(growable: false)
        : const <BranchLandOutcome>[];
    return BranchLandBatchOutcome(
      mainlineEpoch: (res['mainlineEpoch'] as num?)?.toInt() ?? 0,
      items: List<BranchLandOutcome>.unmodifiable(items),
      mergeGroupId: batchMg,
    );
  }

  /// Soft-prunes a remote side branch via `session.branch.prune`.
  Future<bool> pruneRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    BranchDisposalReason reason = BranchDisposalReason.pruned,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchPrune,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'reason': reason.wireValue,
      },
    );
    await transport.sendCorrelatedRpc(
      env,
      timeout: _standardRpcTimeout,
      timeoutMessage: 'Timed out pruning remote branch.',
    );
    return true;
  }

  /// Pulls mainline delta, sibling summaries, and optional peer transcript from
  /// a remote node via `session.branch.peek`.
  Future<BranchPeekResult> peekRemoteBranch({
    required String nodeId,
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchPeek,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        if (branchId != null && branchId.isNotEmpty) 'branchId': branchId,
        if (sinceEntryId != null && sinceEntryId.isNotEmpty)
          'sinceEntryId': sinceEntryId,
        'includeSiblingSummaries': includeSiblingSummaries,
        if (readBranchId != null && readBranchId.isNotEmpty)
          'readBranchId': readBranchId,
      },
    );
    final res = await transport.sendCorrelatedRpc(
      env,
      timeout: _standardRpcTimeout,
      timeoutMessage: 'Timed out peeking remote branch.',
    );
    final parsed = CatalogSessionBranchPeekResult.fromJson(res);
    final metaOut = <String, RemoteCatalogEntryMeta>{};
    final proseReassemblers = <String, TextSliceReassembler>{};
    return BranchPeekResult(
      mainlineEpoch: parsed.mainlineEpoch,
      mainlineDelta: parsed.mainlineDelta
          .map(
            (e) => HubCatalogMapper.catalogEntryToNative(
              e,
              metaOut: metaOut,
              proseReassemblers: proseReassemblers,
            ),
          )
          .toList(growable: false),
      siblingSummaries: parsed.siblingSummaries
          .map(SideBranchSummaryIndex.fromJson)
          .toList(growable: false),
      peerEntries:
          parsed.peerEntries
              ?.map(
                (e) => HubCatalogMapper.catalogEntryToNative(
                  e,
                  metaOut: metaOut,
                  proseReassemblers: proseReassemblers,
                ),
              )
              .toList(growable: false) ??
          const <TranscriptEntry>[],
    );
  }

  /// Sends a multi-turn follow-up prompt inside a remote side branch via
  /// `session.branch.send`.
  Future<bool> sendRemoteBranchPrompt({
    required String nodeId,
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchSend,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'prompt': prompt,
        if (bypassPermissions) 'bypassPermissions': true,
      },
    );
    await transport.sendCorrelatedRpc(
      env,
      timeout: _branchPromptTimeout,
      timeoutMessage: 'Timed out sending remote branch follow-up.',
    );
    return true;
  }

  /// Cancels an in-flight turn on a single remote side branch via
  /// `session.branch.cancel`.
  Future<bool> cancelRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchCancel,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
      },
    );
    await transport.sendCorrelatedRpc(
      env,
      timeout: _controlRpcTimeout,
      timeoutMessage: 'Timed out cancelling remote branch.',
    );
    return true;
  }

  /// Updates Turn Graph metadata on a remote side branch via `session.branch.update`.
  Future<bool> updateRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    String? title,
    bool? pinned,
    List<String>? tags,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchUpdate,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'title': ?title,
        'pinned': ?pinned,
        'tags': ?tags,
      },
    );
    await transport.sendCorrelatedRpc(
      env,
      timeout: _controlRpcTimeout,
      timeoutMessage: 'Timed out updating remote branch.',
    );
    return true;
  }

  /// Restores a pruned remote side branch via `session.branch.restore`.
  Future<bool> restoreRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchRestore,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
      },
    );
    await transport.sendCorrelatedRpc(
      env,
      timeout: _controlRpcTimeout,
      timeoutMessage: 'Timed out restoring remote branch.',
    );
    return true;
  }
}
