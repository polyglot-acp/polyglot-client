part of 'hub_client_transport.dart';

bool _isRetryableTransferError(Object err) {
  if (err is HubRelayCancelledException) return false;
  if (err is HubRelayException) {
    final code = err.statusCode;
    return code == 408 ||
        code == 429 ||
        code == 502 ||
        code == 503 ||
        code == 504;
  }
  return false;
}

Future<void> _delayWithCancellation(
  Duration duration,
  HubRelayCancellationToken? cancelToken,
) {
  if (cancelToken?.isCancelled == true) {
    return Future<void>.error(const HubRelayCancelledException());
  }
  if (cancelToken == null) {
    return Future<void>.delayed(duration);
  }
  final completer = Completer<void>();
  late final Timer timer;
  void onCancel() {
    timer.cancel();
    cancelToken.removeListener(onCancel);
    if (!completer.isCompleted) {
      completer.completeError(const HubRelayCancelledException());
    }
  }

  timer = Timer(duration, () {
    cancelToken.removeListener(onCancel);
    if (!completer.isCompleted) {
      completer.complete();
    }
  });
  cancelToken.addListener(onCancel);
  return completer.future;
}

String _remoteFileCacheKey(
  String nodeId,
  String path,
  String? workspacePath,
) => '$nodeId|${workspacePath?.trim() ?? ''}|${path.trim()}';

/// Canonical host-free Hub Protocol v1 client RPCs on [HubClientTransport]
/// (ADR 0011).
extension HubClientTransportRpc on HubClientTransport {
  // ---------------------------------------------------------------------------
  // Canonical Host-Free Client RPCs
  // ---------------------------------------------------------------------------

  /// Subscribes to live snapshots, deltas, and approvals for a remote session.
  ///
  /// [trigger] is required with no default so callers must explicitly classify
  /// user-initiated subscribes ([HubSubscribeTrigger.manual]) vs automatic
  /// reconnect, resume, node-online, or resync resubscribes
  /// ([HubSubscribeTrigger.auto]).
  void subscribeRemoteSession(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    int? fromSeq,
  }) {
    final conn = requireConnection();
    final envelope = HubEnvelope(
      type: HubMessageType.sessionSubscribe,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'trigger': trigger.wireValue,
        'fromSeq': ?fromSeq,
      },
    );
    _pendingSubscribeTargets[envelope.id] = (
      nodeId: nodeId,
      sessionId: sessionId,
    );
    try {
      _sendOutbound(conn, envelope, throwOnOversize: true);
    } catch (_) {
      _pendingSubscribeTargets.remove(envelope.id);
      rethrow;
    }
  }

  /// Subscribes to live snapshots, deltas, and approvals for a remote session
  /// via the connection-wide single-flight [pageScheduler] (`ADR 0007 §2.4, §4.3`).
  ///
  /// Completes with the correlated `session.snapshot` or `ack` (`up_to_date` /
  /// `replayed`) envelope. Throws [HubPageTimeoutException] after [deadline]
  /// (defaults to `15 s`) with zero automatic retry, or
  /// [HubPageCancelledException] on disconnect/unsubscribe.
  Future<HubEnvelope> subscribeRemoteSessionScheduled(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    int? fromSeq,
    HubPagePriority priority = HubPagePriority.activeSnapshot,
    Duration? deadline,
  }) async {
    final envelope = HubEnvelope(
      type: HubMessageType.sessionSubscribe,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'trigger': trigger.wireValue,
        'fromSeq': ?fromSeq,
      },
    );
    try {
      return await pageScheduler.schedule<HubEnvelope>(
        requestId: envelope.id,
        sessionId: sessionId,
        priority: priority,
        deadline: deadline,
        onDispatch: (_) {
          final conn = requireConnection();
          _pendingSubscribeTargets[envelope.id] = (
            nodeId: nodeId,
            sessionId: sessionId,
          );
          try {
            _sendOutbound(conn, envelope, throwOnOversize: true);
          } catch (_) {
            _pendingSubscribeTargets.remove(envelope.id);
            rethrow;
          }
        },
      );
    } catch (err) {
      _pendingSubscribeTargets.remove(envelope.id);
      if (err is HubPageTimeoutException || err is HubPageCancelledException) {
        _recordExpiredPageRequestId(envelope.id);
      }
      rethrow;
    }
  }

  /// Unsubscribes from a remote session and cancels any queued or in-flight
  /// scheduled page requests belonging to [sessionId].
  void unsubscribeRemoteSession(String nodeId, String sessionId) {
    pageScheduler.cancelSession(
      sessionId,
      reason: 'Unsubscribed from remote session.',
    );
    sendIfOpen(
      HubEnvelope(
        type: HubMessageType.sessionUnsubscribe,
        nodeId: nodeId,
        payload: <String, Object?>{'nodeId': nodeId, 'sessionId': sessionId},
      ),
    );
  }

  /// Sends a prompt to a remote session on [nodeId] with a stable
  /// `clientMessageId` for weak-network retry idempotency.
  void sendRemotePrompt({
    required String nodeId,
    required String sessionId,
    required String prompt,
    String dispatchMode = 'normal',
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String? senderDeviceName,
    String? workflowModeName,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt = false,
    String? clientMessageId,
    HostTurnMeta? turnMeta,
  }) {
    final conn = requireConnection();
    final trimmed = prompt.trim();
    final trimmedWorkflow = workflowModeName?.trim();
    if (trimmed.isEmpty &&
        attachments.isEmpty &&
        (trimmedWorkflow == null || trimmedWorkflow.isEmpty) &&
        !forceInterrupt) {
      return;
    }
    final deviceName = (senderDeviceName != null && senderDeviceName.isNotEmpty)
        ? senderDeviceName
        : (_resolveConfig()?.localDeviceName ?? '');
    final pending = _promptIdempotency.register(
      nodeId: nodeId,
      sessionId: sessionId,
      prompt: trimmed,
      dispatchMode: dispatchMode,
      attachments: attachments,
      senderDeviceName: deviceName.isNotEmpty ? deviceName : null,
      workflowModeName: trimmedWorkflow,
      configOverrides: configOverrides,
      restoreConfigAfterTurn: restoreConfigAfterTurn,
      forceInterrupt: forceInterrupt,
      explicitClientMessageId: clientMessageId,
      turnMeta: turnMeta,
    );
    final env = _buildPromptSendEnvelope(pending);
    _promptEnvelopeToCmid[env.id] = pending.clientMessageId;
    try {
      _sendOutbound(conn, env, throwOnOversize: true);
    } catch (_) {
      _promptEnvelopeToCmid.remove(env.id);
      _promptIdempotency.acknowledge(pending.clientMessageId);
      rethrow;
    }
  }

  /// Cancels the active turn on a remote session.
  void cancelRemoteTurn({required String nodeId, required String sessionId}) {
    sendIfOpen(
      HubEnvelope(
        type: HubMessageType.promptCancel,
        nodeId: nodeId,
        payload: <String, Object?>{'nodeId': nodeId, 'sessionId': sessionId},
      ),
    );
  }

  /// Sends a `prompt.queue.control` RPC (`pause`, `resume`, `clear`, `remove`,
  /// `update`) for a remote session on [nodeId].
  Future<void> controlRemoteQueue({
    required String nodeId,
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.promptQueueControl,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'action': action,
        if (itemId != null && itemId.isNotEmpty) 'itemId': itemId,
        'text': ?text,
        'workflowModeName': ?workflowModeName,
        if (pauseReason != null && pauseReason.isNotEmpty)
          'pauseReason': pauseReason,
      },
    );
    await sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out updating remote prompt queue.',
    );
  }

  /// Sends a `session.background_task.cancel` RPC to cancel a single detached
  /// background task on [nodeId] without disturbing the active foreground turn.
  Future<void> cancelRemoteBackgroundTask({
    required String nodeId,
    required String sessionId,
    required String taskId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBackgroundTaskCancel,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'taskId': taskId,
      },
    );
    await sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out cancelling remote background task.',
    );
  }

  /// Submits a single-winner decision for a remote pending approval.
  void decideRemoteApproval({
    required String approvalId,
    required HubApprovalOutcome outcome,
    String? nodeId,
    String? sessionId,
  }) {
    final conn = requireConnection();
    _sendOutbound(
      conn,
      HubEnvelope(
        type: HubMessageType.approvalDecide,
        nodeId: nodeId,
        payload: <String, Object?>{
          'approvalId': approvalId,
          if (nodeId != null && nodeId.isNotEmpty) 'nodeId': nodeId,
          if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
          'outcome': outcome.toJson(),
        },
      ),
      throwOnOversize: true,
    );
  }

  /// Sends a cross-device `session.create` request to [nodeId] and awaits the
  /// newly created remote [HubRemoteSession] header.
  Future<HubRemoteSession> createRemoteSession({
    required String nodeId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    String? initialPrompt,
    String? reasoningEffort,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete = false,
    bool select = false,
  }) async {
    final result = await createRemoteSessionWithResult(
      nodeId: nodeId,
      projectId: projectId,
      workspacePath: workspacePath,
      agentId: agentId,
      title: title,
      modelId: modelId,
      thoughtLevel: thoughtLevel,
      modeId: modeId,
      initialPrompt: initialPrompt,
      reasoningEffort: reasoningEffort,
      parentSessionId: parentSessionId,
      parentNodeId: parentNodeId,
      notifyParentOnComplete: notifyParentOnComplete,
      select: select,
    );
    return result.session;
  }

  /// Sends a cross-device `session.create` request to [nodeId] and returns
  /// both the created [HubRemoteSession] and whether the host atomically
  /// dispatched an optional [initialPrompt].
  Future<({HubRemoteSession session, bool dispatched})>
  createRemoteSessionWithResult({
    required String nodeId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    String? initialPrompt,
    String? reasoningEffort,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete = false,
    bool select = false,
  }) async {
    final cleanInitialPrompt = initialPrompt?.trim();
    final cleanReasoningEffort = reasoningEffort?.trim();
    final cleanParentSessionId = parentSessionId?.trim();
    final cleanParentNodeId = parentNodeId?.trim();
    final env = HubEnvelope(
      type: HubMessageType.sessionCreate,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
        if (agentId != null && agentId.isNotEmpty) 'agentId': agentId,
        if (title != null && title.isNotEmpty) 'title': title,
        if (modelId != null && modelId.isNotEmpty) 'modelId': modelId,
        if (thoughtLevel != null && thoughtLevel.isNotEmpty)
          'thoughtLevel': thoughtLevel,
        if (modeId != null && modeId.isNotEmpty) 'modeId': modeId,
        if (cleanInitialPrompt != null && cleanInitialPrompt.isNotEmpty)
          'initialPrompt': cleanInitialPrompt,
        if (cleanReasoningEffort != null && cleanReasoningEffort.isNotEmpty)
          'reasoningEffort': cleanReasoningEffort,
        if (cleanParentSessionId != null && cleanParentSessionId.isNotEmpty)
          'parentSessionId': cleanParentSessionId,
        if (cleanParentNodeId != null && cleanParentNodeId.isNotEmpty)
          'parentNodeId': cleanParentNodeId,
        if (notifyParentOnComplete) 'notifyParentOnComplete': true,
        'select': select,
      },
    );
    final ackPayload = await sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out creating remote session.',
    );
    final rawSession = ackPayload['session'];
    if (rawSession is! Map) {
      throw const HubRelayException(
        'Remote node did not return created session metadata.',
      );
    }
    final created = HubRemoteSession.fromJson(
      rawSession.map((k, v) => MapEntry(k.toString(), v)),
      fallbackNodeId: nodeId,
    );
    upsertKnownRemoteSession(nodeId, created);
    return (session: created, dispatched: ackPayload['dispatched'] == true);
  }

  /// Sends a `session.config.set` request (`model`, `thought_level`, `mode`,
  /// or any ACP config option ID) to a remote session on [nodeId].
  Future<void> setRemoteSessionConfig({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionConfigSet,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'configId': configId,
        'value': value,
      },
    );
    await sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out updating remote session config.',
    );
  }

  /// Sends a `session.compact` request to compact a remote session on [nodeId].
  Future<void> compactRemoteSession({
    required String nodeId,
    required String sessionId,
    String? instructions,
    String trigger = 'manual',
  }) async {
    final trimmed = instructions?.trim();
    final env = HubEnvelope(
      type: HubMessageType.sessionCompact,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        if (trimmed != null && trimmed.isNotEmpty) 'instructions': trimmed,
        'trigger': trigger,
      },
    );
    await sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out starting remote session compaction.',
    );
  }

  /// Requests an in-thread ACP provider handoff on a remote session on [nodeId].
  Future<HubRemoteSession?> switchRemoteSessionProvider({
    required String nodeId,
    required String sessionId,
    required String targetAgentId,
    String? targetModelId,
    String? targetThoughtLevel,
    String? targetModeId,
    String? summaryNote,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionSwitchProvider,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'targetAgentId': targetAgentId,
        if (targetModelId != null && targetModelId.trim().isNotEmpty)
          'targetModelId': targetModelId.trim(),
        if (targetThoughtLevel != null && targetThoughtLevel.trim().isNotEmpty)
          'targetThoughtLevel': targetThoughtLevel.trim(),
        if (targetModeId != null && targetModeId.trim().isNotEmpty)
          'targetModeId': targetModeId.trim(),
        if (summaryNote != null && summaryNote.trim().isNotEmpty)
          'summaryNote': summaryNote.trim(),
      },
    );
    final ackPayload = await sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out switching remote session provider.',
    );
    final rawSession = ackPayload['session'];
    if (rawSession is Map) {
      final updated = HubRemoteSession.fromJson(
        rawSession.map((k, v) => MapEntry(k.toString(), v)),
        fallbackNodeId: nodeId,
      );
      upsertKnownRemoteSession(nodeId, updated);
      return updated;
    }
    return null;
  }

  /// Requests an older reverse-chronological catalog page for a remote session
  /// via `session.entries.page` -> `session.entries.page.result`, governed by
  /// the connection-wide single-flight [pageScheduler] (`ADR 0007 §4.3`).
  Future<SessionEntriesPageResult> fetchRemoteSessionEntriesPage({
    required String nodeId,
    required String sessionId,
    CatalogPageCursor? beforeCursor,
    int? maxEntries,
    HubPagePriority priority = HubPagePriority.activeHistoryPage,
    Duration? deadline,
  }) async {
    final request = SessionEntriesPageRequest(
      nodeId: nodeId,
      sessionId: sessionId,
      beforeCursor: beforeCursor,
      maxEntries: maxEntries,
    );
    final env = HubEnvelope(
      type: HubMessageType.sessionEntriesPage,
      nodeId: nodeId,
      payload: request.toJson(),
    );
    try {
      final payload = await pageScheduler.schedule<Map<String, Object?>>(
        requestId: env.id,
        sessionId: sessionId,
        priority: priority,
        deadline: deadline,
        onDispatch: (_) {
          final conn = requireConnection();
          _sendOutbound(conn, env, throwOnOversize: true);
        },
      );
      return SessionEntriesPageResult.fromJson(payload);
    } catch (err) {
      if (err is HubPageTimeoutException || err is HubPageCancelledException) {
        _recordExpiredPageRequestId(env.id);
      }
      rethrow;
    }
  }

  /// Requests an on-demand paginated entry or approval detail slice via
  /// `session.entry.detail.get` -> `session.entry.detail.result`, governed by
  /// the connection-wide single-flight [pageScheduler] (`ADR 0007 §4.5, §4.7`).
  Future<SessionEntryDetailResult> fetchRemoteSessionEntryDetail({
    required String nodeId,
    required String sessionId,
    required DetailTarget target,
    List<DetailKind>? kinds,
    DetailPageCursor? cursor,
    String? ifNoneMatchTag,
    HubPagePriority priority = HubPagePriority.activeEntryDetail,
    Duration? deadline,
    HubRelayCancellationToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      throw const HubPageCancelledException('detail_cancelled');
    }
    final request = SessionEntryDetailGetRequest(
      nodeId: nodeId,
      sessionId: sessionId,
      target: target,
      kinds: kinds,
      cursor: cursor,
      ifNoneMatchTag: ifNoneMatchTag,
    );
    final env = HubEnvelope(
      type: HubMessageType.sessionEntryDetailGet,
      nodeId: nodeId,
      payload: request.toJson(),
    );
    void onCancel() {
      pageScheduler.cancelRequest(env.id, reason: 'detail_cancelled');
    }
    cancelToken?.addListener(onCancel);
    try {
      final payload = await pageScheduler.schedule<Map<String, Object?>>(
        requestId: env.id,
        sessionId: sessionId,
        priority: priority,
        deadline: deadline,
        onDispatch: (_) {
          final conn = requireConnection();
          _sendOutbound(conn, env, throwOnOversize: true);
        },
      );
      return SessionEntryDetailResult.fromJson(payload);
    } catch (err) {
      if (err is HubPageTimeoutException || err is HubPageCancelledException) {
        _recordExpiredPageRequestId(env.id);
      }
      rethrow;
    } finally {
      cancelToken?.removeListener(onCancel);
    }
  }

  /// Reads on-demand aggregated session diffs for Review / Context panels via
  /// `session.diffs.read` -> `session.diffs.result` (`ADR 0007 §3, §4.2`).
  Future<SessionDiffsResult> fetchRemoteSessionDiffs({
    required String nodeId,
    required String sessionId,
    bool includeContent = false,
    int? maxCharsPerDiff,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final request = SessionDiffsReadRequest(
      sessionId: sessionId,
      includeContent: includeContent,
      maxCharsPerDiff: maxCharsPerDiff,
    );
    final env = HubEnvelope(
      type: HubMessageType.sessionDiffsRead,
      nodeId: nodeId,
      payload: request.toJson(),
    );
    final payload = await sendCorrelatedRpc(
      env,
      timeout: timeout,
      timeoutMessage: 'Timed out loading remote session diffs.',
    );
    return SessionDiffsResult.fromJson(payload);
  }

  /// Uploads local file/image bytes to a remote peer node via the canonical
  /// `node.file.transfer.*` chunked relay protocol (`init` -> HTTP `PUT chunks`
  /// with quadratic retry & resume -> `commit`), returning the staged remote
  /// file metadata.
  Future<HubFileTransferResultFile> uploadFileToRemoteNode({
    required String nodeId,
    required String filename,
    required List<int> bytes,
    String? mimeType,
    String? sessionId,
    String? workspacePath,
    String? transferId,
    void Function(int percent)? onProgress,
    HubRelayCancellationToken? cancelToken,
    HubClientConnectionConfig? config,
  }) async {
    if (bytes.length > HubClientTransport.maxUploadFileBytes) {
      final mb = (HubClientTransport.maxUploadFileBytes / (1024 * 1024)).toStringAsFixed(0);
      throw HubRelayException(
        'File "$filename" exceeds the $mb MB upload limit.',
      );
    }
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }
    requireConnection();
    final effectiveConfig = config ?? _resolveConfig();
    if (effectiveConfig == null || !effectiveConfig.hasPairing) {
      throw const HubRelayException('Relay Hub is not paired yet.');
    }
    final baseUri = parseHubBaseUri(effectiveConfig.serverUrl);
    final token = effectiveConfig.token;

    final effectiveTransferId =
        (transferId != null && transferId.trim().isNotEmpty)
        ? transferId.trim()
        : generateHubTransferId();
    onProgress?.call(0);

    final initPayload = await sendCorrelatedRpc(
      HubEnvelope(
        type: HubMessageType.nodeFileTransferInit,
        nodeId: nodeId,
        payload: <String, Object?>{
          'nodeId': nodeId,
          'transferId': effectiveTransferId,
          'filename': filename.trim().isEmpty ? 'attachment.bin' : filename,
          'byteSize': bytes.length,
          if (mimeType != null && mimeType.trim().isNotEmpty)
            'mimeType': mimeType.trim(),
          if (sessionId != null && sessionId.trim().isNotEmpty)
            'sessionId': sessionId.trim(),
          if (workspacePath != null && workspacePath.trim().isNotEmpty)
            'workspacePath': workspacePath.trim(),
          'targetScope': 'staging',
          'preferredTransport': 'relay_chunked',
        },
      ),
      timeoutMessage: 'Timed out initializing remote file transfer.',
    );
    final init = HubFileTransferInitResult.fromJson(initPayload);
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }
    if (init.alreadyCommitted && init.file != null) {
      onProgress?.call(100);
      return init.file!;
    }
    if (bytes.length > init.maxBytes) {
      final mb = (init.maxBytes / (1024 * 1024)).toStringAsFixed(0);
      throw HubRelayException(
        'File "$filename" exceeds remote node limit ($mb MB).',
      );
    }

    final chunkSize =
        (init.chunkSize > 0 ? init.chunkSize : HubClientTransport.defaultUploadChunkBytes).clamp(
          16 * 1024,
          HubClientTransport.maxUploadChunkBytes,
        );
    var offset = init.resumeOffset.clamp(0, bytes.length);
    if (bytes.isNotEmpty && offset > 0) {
      onProgress?.call(((offset * 100) ~/ bytes.length).clamp(0, 99));
    }

    while (offset < bytes.length) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      final end = (offset + chunkSize).clamp(offset, bytes.length);
      final slice = bytes.sublist(offset, end);
      final isLast = end >= bytes.length;

      var attempt = 0;
      late HubFileTransferChunkResult chunkAck;
      while (true) {
        try {
          chunkAck = await _client.uploadFileTransferChunk(
            baseUri: baseUri,
            token: token,
            nodeId: nodeId,
            transferId: effectiveTransferId,
            offset: offset,
            chunkBytes: slice,
            isLast: isLast,
            cancelToken: cancelToken,
          );
          break;
        } catch (err) {
          if (attempt >= HubClientTransport.maxUploadChunkRetries ||
              !_isRetryableTransferError(err)) {
            rethrow;
          }
          attempt += 1;
          final delayMs = 300 * attempt * attempt;
          await _delayWithCancellation(
            Duration(milliseconds: delayMs),
            cancelToken,
          );
          if (cancelToken?.isCancelled == true) {
            throw const HubRelayCancelledException();
          }
        }
      }
      offset = chunkAck.receivedOffset > end ? chunkAck.receivedOffset : end;
      onProgress?.call(((offset * 100) ~/ bytes.length).clamp(0, 99));
    }

    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }

    final commitPayload = await sendCorrelatedRpc(
      HubEnvelope(
        type: HubMessageType.nodeFileTransferCommit,
        nodeId: nodeId,
        payload: <String, Object?>{
          'nodeId': nodeId,
          'transferId': effectiveTransferId,
        },
      ),
      timeoutMessage: 'Timed out committing remote file transfer.',
    );
    final rawFile = commitPayload['file'];
    if (rawFile is! Map) {
      throw const HubRelayException(
        'Remote node did not return staged file metadata on commit.',
      );
    }
    onProgress?.call(100);
    return HubFileTransferResultFile.fromJson(
      rawFile.map((k, v) => MapEntry(k.toString(), v)),
    );
  }

  /// Best-effort cancellation notification for an aborted remote file transfer.
  Future<void> abortRemoteFileTransfer({
    required String nodeId,
    required String transferId,
    String? reason,
  }) async {
    if (!isConnected || transferId.trim().isEmpty) return;
    try {
      await sendCorrelatedRpc(
        HubEnvelope(
          type: HubMessageType.nodeFileTransferAbort,
          nodeId: nodeId,
          payload: <String, Object?>{
            'nodeId': nodeId,
            'transferId': transferId.trim(),
            if (reason != null && reason.trim().isNotEmpty)
              'reason': reason.trim(),
          },
        ),
        timeoutMessage: 'Timed out aborting remote file transfer.',
      );
    } catch (_) {
      // Best-effort cleanup.
    }
  }

  /// Executes an inline `!` / `!!` shell command on remote [nodeId] inside
  /// [sessionId] (L1 remote terminal execution).
  Future<void> runRemoteShellCommand({
    required String nodeId,
    required String sessionId,
    required String command,
    required bool sharedWithAgent,
    String? workspacePath,
  }) async {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return;
    final env = HubEnvelope(
      type: HubMessageType.sessionShell,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'command': trimmed,
        'sharedWithAgent': sharedWithAgent,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
      },
    );
    await sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 70),
      timeoutMessage: 'Timed out waiting for remote shell command.',
    );
  }

  /// Fetches lightweight skill & slash-command summaries on demand from remote
  /// [nodeId] via `node.skills.list`.
  Future<
    ({
      List<HubRemoteSkillSummary> skills,
      List<HubRemoteCommandSummary> commands,
    })
  >
  listRemoteSkillsRaw({
    required String nodeId,
    String? workspacePath,
    String? agentId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.nodeSkillsList,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
        if (agentId != null && agentId.isNotEmpty) 'agentId': agentId,
      },
    );
    final ack = await sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 10),
      timeoutMessage: 'Timed out loading remote skills.',
    );
    final skills = <HubRemoteSkillSummary>[];
    final rawSkills = ack['skills'];
    if (rawSkills is List) {
      for (final raw in rawSkills) {
        if (raw is Map) {
          final parsed = HubRemoteSkillSummary.fromJson(
            raw.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (parsed.slug.isNotEmpty) skills.add(parsed);
        }
      }
    }
    final commands = <HubRemoteCommandSummary>[];
    final rawCommands = ack['commands'];
    if (rawCommands is List) {
      for (final raw in rawCommands) {
        if (raw is Map) {
          final parsed = HubRemoteCommandSummary.fromJson(
            raw.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (parsed.name.isNotEmpty) commands.add(parsed);
        }
      }
    }
    return (
      skills: List<HubRemoteSkillSummary>.unmodifiable(skills),
      commands: List<HubRemoteCommandSummary>.unmodifiable(commands),
    );
  }

  /// Reads UTF-8 text content and metadata from remote [nodeId] via `node.file.read`.
  ///
  /// Binary file payloads are forbidden over WebSocket JSON; call
  /// [fetchRemoteFileBytes] to stream raw binary bytes over HTTP instead.
  Future<HubRemoteFileReadResult> readRemoteFile({
    required String nodeId,
    required String path,
    String? workspacePath,
    int maxBytes = 6 * 1024 * 1024,
    bool forceRefresh = false,
  }) async {
    final cacheKey = _remoteFileCacheKey(nodeId, path, workspacePath);
    if (!forceRefresh) {
      final cached = _remoteFileCache.remove(cacheKey);
      if (cached != null) {
        _remoteFileCache[cacheKey] = cached;
        return cached;
      }
    }
    final env = HubEnvelope(
      type: HubMessageType.nodeFileRead,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'path': path,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
        'maxBytes': maxBytes.clamp(1024, hardMaxRemoteFileReadBytes),
      },
    );
    final ack = await sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 20),
      timeoutMessage: 'Timed out reading remote file: $path',
    );
    final rawFile = ack['file'];
    if (rawFile is! Map) {
      throw const HubRelayException(
        'Remote node returned an invalid file payload.',
      );
    }
    final result = HubRemoteFileReadResult.fromJson(
      rawFile.map((k, v) => MapEntry(k.toString(), v)),
    );
    if (result.exists && result.error == null) {
      _remoteFileCache.remove(cacheKey);
      _remoteFileCache[cacheKey] = result;
      while (_remoteFileCache.length > maxRemoteFileCacheEntries) {
        _remoteFileCache.remove(_remoteFileCache.keys.first);
      }
    }
    return result;
  }

  /// Streams raw binary file bytes from remote [nodeId] via
  /// `GET /v1/nodes/{nodeId}/files/raw`.
  ///
  /// Forwards optional [ifNoneMatch] so the target node can short-circuit with
  /// HTTP 304 Not Modified when the file has not changed, and enforces
  /// [maxBytes] (defaults to [HubRelayClient.defaultMaxRemoteFileStreamBytes]).
  Future<HubRemoteFileBytesResult> fetchRemoteFileBytes({
    required String nodeId,
    required String path,
    String? workspacePath,
    int? maxWidth,
    String? ifNoneMatch,
    int? maxBytes,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
    HubClientConnectionConfig? config,
  }) async {
    final effectiveConfig = config ?? _resolveConfig();
    if (effectiveConfig == null || !effectiveConfig.hasPairing) {
      throw const HubRelayException('Relay Hub is not paired yet.');
    }
    final baseUri = parseHubBaseUri(effectiveConfig.serverUrl);
    return _client.fetchRemoteFileBytes(
      baseUri: baseUri,
      token: effectiveConfig.token,
      nodeId: nodeId,
      path: path,
      workspacePath: workspacePath,
      maxWidth: maxWidth,
      ifNoneMatch: ifNoneMatch,
      maxBytes: maxBytes,
      timeout: timeout,
      cancelToken: cancelToken,
    );
  }

  /// Streams raw binary image bytes for a catalog entry asset from remote
  /// [nodeId] via `GET /v1/nodes/{nodeId}/files/raw` (`ADR 0007 §4.5`).
  Future<HubRemoteFileBytesResult> fetchRemoteEntryAssetBytes({
    required String nodeId,
    required String sessionId,
    required String entryId,
    required String assetId,
    String? traceEntryId,
    int? maxWidth,
    String? ifNoneMatch,
    int? maxBytes,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
    HubClientConnectionConfig? config,
  }) async {
    final effectiveConfig = config ?? _resolveConfig();
    if (effectiveConfig == null || !effectiveConfig.hasPairing) {
      throw const HubRelayException('Relay Hub is not paired yet.');
    }
    final baseUri = parseHubBaseUri(effectiveConfig.serverUrl);
    return _client.fetchRemoteEntryAssetBytes(
      baseUri: baseUri,
      token: effectiveConfig.token,
      nodeId: nodeId,
      sessionId: sessionId,
      entryId: entryId,
      assetId: assetId,
      traceEntryId: traceEntryId,
      maxWidth: maxWidth,
      ifNoneMatch: ifNoneMatch,
      maxBytes: maxBytes,
      timeout: timeout,
      cancelToken: cancelToken,
    );
  }

  /// Uploads raw binary file bytes to the Hub's synchronous pipe endpoint via
  /// `PUT /v1/nodes/{nodeId}/file-streams/{streamId}`.
  Future<void> uploadNodeFileStream({
    required String nodeId,
    required String streamId,
    required Stream<List<int>> body,
    required String contentType,
    int? contentLength,
    String? etag,
    Duration? timeout,
    HubClientConnectionConfig? config,
  }) async {
    final effectiveConfig = config ?? _resolveConfig();
    if (effectiveConfig == null || !effectiveConfig.hasPairing) {
      throw const HubRelayException('Relay Hub is not paired yet.');
    }
    final baseUri = parseHubBaseUri(effectiveConfig.serverUrl);
    await _client.uploadNodeFileStream(
      baseUri: baseUri,
      token: effectiveConfig.token,
      nodeId: nodeId,
      streamId: streamId,
      body: body,
      contentType: contentType,
      contentLength: contentLength,
      etag: etag,
      timeout: timeout,
    );
  }

  /// Writes updated UTF-8 text content to a remote file on [nodeId] via
  /// `node.file.write` and invalidates the local read cache entry.
  Future<void> writeRemoteFile({
    required String nodeId,
    required String path,
    required String text,
    String? workspacePath,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.nodeFileWrite,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'path': path,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
        'text': text,
      },
    );
    await sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 15),
      timeoutMessage: 'Timed out saving remote file: $path',
    );
    _remoteFileCache.remove(_remoteFileCacheKey(nodeId, path, workspacePath));
  }

  /// Sends a cross-device `orchestration.send_to_session` request to
  /// [targetNodeId] and awaits its `orchestration.send_to_session.result`.
  Future<Map<String, Object?>> dispatchToRemoteSession({
    required String targetNodeId,
    required String prompt,
    String? callerNodeId,
    String? callerSessionId,
    String? sessionId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    bool waitForTurn = false,
    int timeoutSec = 30,
    List<String> delegationChain = const <String>[],
    bool notifyParentOnComplete = false,
    String? dispatchId,
  }) async {
    final effectiveCaller = (callerNodeId != null && callerNodeId.isNotEmpty)
        ? callerNodeId
        : (_resolveConfig()?.localNodeId ?? '');
    final cleanCallerSessionId = callerSessionId?.trim();
    final cleanDispatchId = dispatchId?.trim();
    final env = HubEnvelope(
      type: HubMessageType.sendToSession,
      nodeId: targetNodeId,
      payload: <String, Object?>{
        if (effectiveCaller.isNotEmpty) 'callerNodeId': effectiveCaller,
        if (cleanCallerSessionId != null && cleanCallerSessionId.isNotEmpty)
          'callerSessionId': cleanCallerSessionId,
        'targetNodeId': targetNodeId,
        if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
        if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
        if (agentId != null && agentId.isNotEmpty) 'agentId': agentId,
        if (title != null && title.isNotEmpty) 'title': title,
        'prompt': prompt,
        'waitForTurn': waitForTurn,
        'timeoutSec': timeoutSec,
        if (delegationChain.isNotEmpty) 'delegationChain': delegationChain,
        if (notifyParentOnComplete) 'notifyParentOnComplete': true,
        if (cleanDispatchId != null && cleanDispatchId.isNotEmpty)
          'dispatchId': cleanDispatchId,
      },
    );
    return sendDispatchRpc(
      env,
      timeout: Duration(seconds: (timeoutSec + 10).clamp(15, 300)),
      timeoutMessage: 'Timed out waiting for remote dispatch result.',
    );
  }
}
