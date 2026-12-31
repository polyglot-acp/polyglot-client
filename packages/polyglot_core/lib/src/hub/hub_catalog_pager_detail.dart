part of 'hub_catalog_pager.dart';

/// Detail, approval, delta, and branch-peek projection methods on
/// [CatalogProjectionState].
extension CatalogProjectionStateDetailAndDelta on CatalogProjectionState {
  /// Builds a strict `<= 256 KiB` outer-envelope [SessionEntryDetailResult]
  /// (`ADR 0007 §4.5`).
  SessionEntryDetailResult buildEntryDetailPage({
    required String sessionId,
    required DetailTarget target,
    required CatalogDetailSource source,
    required List<DetailKind>? kindsFilter,
    required DetailPageCursor? cursor,
    required String? ifNoneMatchTag,
    required HubEnvelopeShell shell,
  }) {
    late final String trackerKey;
    late final bool isRunning;
    late final List<_RawDetailPart> parts;

    switch (source) {
      case EntryDetailSource(:final rawEntry, :final entryId, :final traceEntryId):
        trackerKey = traceEntryId == null
            ? '$sessionId/$entryId'
            : '$sessionId/$entryId/$traceEntryId';
        final type = _str(rawEntry['type']);
        if (type == 'tool_call') {
          isRunning =
              traceEntryId == null &&
              _isRunningToolStatus(_str(rawEntry['status'], 'pending'));
          final rawContent = rawEntry['content'] is List
              ? List<Object?>.from(rawEntry['content']! as List)
              : const <Object?>[];
          parts = _extractToolCallParts(
            sessionId: sessionId,
            entryId: entryId,
            traceEntryId: traceEntryId,
            rawInput: rawEntry['rawInput'],
            rawOutput: rawEntry['rawOutput'],
            rawContent: rawContent,
          );
        } else if (type == 'thought') {
          isRunning =
              traceEntryId == null && _optStr(rawEntry['completedAt']) == null;
          parts = _extractThoughtParts(_str(rawEntry['text']));
        } else if (type == 'local_shell') {
          isRunning = rawEntry['isRunning'] == true;
          parts = _extractLocalShellParts(
            _str(rawEntry['stdout']),
            _str(rawEntry['stderr']),
          );
        } else {
          isRunning = false;
          parts = const <_RawDetailPart>[];
        }
      case ApprovalDetailSource(:final rawApproval):
        final approvalId = _str(rawApproval['approvalId']);
        trackerKey = '$sessionId/approval/$approvalId';
        isRunning = false;
        parts = _extractApprovalParts(sessionId, rawApproval);
    }

    final prevGenKinds = Map<String, DetailKind>.of(
      _tracked[trackerKey]?.genKinds ?? const <String, DetailKind>{},
    );
    final resolved = _resolveTags(trackerKey, isRunning, parts);

    final filteredParts = <({_RawDetailPart part, String gen})>[];
    for (var i = 0; i < parts.length; i++) {
      if (kindsFilter == null || kindsFilter.contains(parts[i].kind)) {
        filteredParts.add((part: parts[i], gen: resolved.partGenerations[i]));
      }
    }

    if (cursor == null && ifNoneMatchTag == resolved.detailTag) {
      return SessionEntryDetailResult(
        sessionId: sessionId,
        target: target,
        detailTag: resolved.detailTag,
        notModified: true,
        resetToStart: false,
        items: const <DetailPageItem>[],
        hasMore: false,
        nextCursor: null,
      );
    }

    if (filteredParts.isEmpty) {
      throw const CatalogProtocolException(
        CatalogErrorCode.detailNotAvailable,
        'Target has no detail parts available.',
      );
    }

    var resetToStart = false;
    var curPartIdx = 0;
    var curOffset = 0;
    var firstItemReplaced = false;

    if (cursor != null) {
      final pIdx = cursor.partIndex;
      if (pIdx < 0 || pIdx >= filteredParts.length) {
        resetToStart = true;
      } else {
        final pair = filteredParts[pIdx];
        if (cursor.partGeneration != pair.gen) {
          final prevKind = prevGenKinds[cursor.partGeneration];
          final kindChanged = prevKind != null && prevKind != pair.part.kind;
          var shiftedElsewhere = false;
          for (var j = 0; j < filteredParts.length; j++) {
            if (j != pIdx && filteredParts[j].gen == cursor.partGeneration) {
              shiftedElsewhere = true;
              break;
            }
          }
          if (kindChanged || shiftedElsewhere) {
            resetToStart = true;
          } else {
            curPartIdx = pIdx;
            curOffset = 0;
            firstItemReplaced = true;
          }
        } else {
          if (!pair.part.isValidOffset(cursor.byteOffset)) {
            throw const CatalogProtocolException(
              CatalogErrorCode.invalidCursor,
              'Detail cursor byteOffset is invalid or not on a UTF-8 boundary.',
            );
          }
          curPartIdx = pIdx;
          curOffset = cursor.byteOffset;
        }
      }
    }

    final packed = _packDetailPartsIntoBudget(
      parts: filteredParts,
      startPartIdx: curPartIdx,
      startOffset: curOffset,
      firstItemReplaced: firstItemReplaced,
      failOnEmptyOverflow: true,
      fitsPage: (candItems, candNext) {
        final probe = SessionEntryDetailResult(
          sessionId: sessionId,
          target: target,
          detailTag: resolved.detailTag,
          notModified: false,
          resetToStart: resetToStart,
          items: candItems,
          hasMore: candNext != null,
          nextCursor: candNext,
        );
        return shell.encodedByteLength(probe.toJson()) <= kMaxWirePageBytes;
      },
    );

    return SessionEntryDetailResult(
      sessionId: sessionId,
      target: target,
      detailTag: resolved.detailTag,
      notModified: false,
      resetToStart: resetToStart,
      items: packed.items,
      hasMore: packed.nextCursor != null,
      nextCursor: packed.nextCursor,
    );
  }

  /// Converts an internal raw `approval.requested` map into a strict `<= 256 KiB`
  /// [PaginatedApprovalRequestedEvent] (`ADR 0007 §4.7`).
  PaginatedApprovalRequestedEvent buildPaginatedApprovalRequested({
    required Map<String, Object?> rawApproval,
    required HubEnvelopeShell shell,
  }) {
    final approvalId = _str(rawApproval['approvalId']);
    final nodeId = _optStr(rawApproval['nodeId']);
    final sessionId = _str(rawApproval['sessionId']);
    final branchId = _optStr(rawApproval['branchId']);
    final kind = _str(rawApproval['kind']);
    final receivedAt = _str(
      rawApproval['receivedAt'],
      DateTime.now().toUtc().toIso8601String(),
    );
    final expiresAt = _optStr(rawApproval['expiresAt']);

    if (kind == 'question') {
      final rawQuestion = rawApproval['question'];
      if (rawQuestion is! Map) {
        throw const CatalogProtocolException(
          CatalogErrorCode.invalidPayload,
          'Question approval missing "question" object.',
        );
      }
      final qMap = _asMap(rawQuestion);
      // Accept either already-projected PendingQuestionPayload or raw
      // in-process ElicitationRequest (converting strictly at wire boundary).
      final PendingQuestionPayload wireQuestion;
      if (qMap.containsKey('requestedSchema') ||
          !qMap.containsKey('questions')) {
        wireQuestion = projectElicitationJsonToQuestionPayload(
          qMap,
          fallbackId: approvalId,
        );
      } else {
        wireQuestion = PendingQuestionPayload.fromJson(qMap);
      }
      final out = PaginatedApprovalRequestedEvent(
        approvalId: approvalId,
        nodeId: nodeId,
        sessionId: sessionId,
        branchId: branchId,
        kind: 'question',
        receivedAt: receivedAt,
        expiresAt: expiresAt,
        question: wireQuestion,
      );
      if (shell.encodedByteLength(out.toJson()) > kMaxWirePageBytes) {
        throw const CatalogProtocolException(
          CatalogErrorCode.payloadTooLarge,
          'Question approval exceeds 256 KiB.',
        );
      }
      return out;
    }

    if (kind == 'permission') {
      final rawPerm = rawApproval['permission'];
      if (rawPerm is! Map) {
        throw const CatalogProtocolException(
          CatalogErrorCode.invalidPayload,
          'Permission approval missing "permission" object.',
        );
      }
      final perm = _asMap(rawPerm);
      final parts = _extractPermissionParts(sessionId, approvalId, perm);
      final trackerKey = '$sessionId/approval/$approvalId';
      final resolved = _resolveTags(trackerKey, false, parts);
      final details = _summarizeParts(parts);
      final totalDetailBytes = details.fold<int>(0, (s, d) => s + d.byteSize);
      final rawToolCall = _asMap(perm['toolCall']);
      final rawContent = rawToolCall['content'] is List
          ? List<Object?>.from(rawToolCall['content']! as List)
          : const <Object?>[];
      final changedFiles = extractChangedFilesFromRawContent(rawContent);
      final options = _asMapList(perm['options']);

      PaginatedApprovalRequestedEvent buildEvent(
        List<DetailPageItem> inlineDetail,
        bool hasMore,
        DetailPageCursor? nextCur,
      ) => PaginatedApprovalRequestedEvent(
        approvalId: approvalId,
        nodeId: nodeId,
        sessionId: sessionId,
        branchId: branchId,
        kind: 'permission',
        receivedAt: receivedAt,
        expiresAt: expiresAt,
        permission: PaginatedPendingPermissionPayload(
          toolCallId: _optStr(perm['toolCallId']),
          toolName: _optStr(perm['toolName']),
          title: _optStr(perm['title']),
          kind: _optStr(perm['kind']),
          commandPreview: _optStr(perm['commandPreview']),
          options: options,
          changedFiles: changedFiles,
          details: details,
          inlineDetail: inlineDetail,
          hasMoreDetail: hasMore,
          nextDetailCursor: nextCur,
          totalDetailBytes: totalDetailBytes,
        ),
      );

      final pairs = <({_RawDetailPart part, String gen})>[
        for (var i = 0; i < parts.length; i++)
          (part: parts[i], gen: resolved.partGenerations[i]),
      ];
      final packed = _packDetailPartsIntoBudget(
        parts: pairs,
        startPartIdx: 0,
        startOffset: 0,
        firstItemReplaced: false,
        failOnEmptyOverflow: false,
        fitsPage: (candItems, candNext) =>
            shell.encodedByteLength(
              buildEvent(candItems, candNext != null, candNext).toJson(),
            ) <=
            kMaxWirePageBytes,
      );
      final finalEvent = buildEvent(
        packed.items,
        packed.nextCursor != null,
        packed.nextCursor,
      );
      if (shell.encodedByteLength(finalEvent.toJson()) > kMaxWirePageBytes) {
        throw const CatalogProtocolException(
          CatalogErrorCode.payloadTooLarge,
          'Permission approval metadata alone exceeds 256 KiB.',
        );
      }
      return finalEvent;
    }

    if (kind == 'cross_session_dispatch') {
      final rawDispatch = rawApproval['crossSessionDispatch'];
      if (rawDispatch is! Map) {
        throw const CatalogProtocolException(
          CatalogErrorCode.invalidPayload,
          'Cross-session dispatch approval missing "crossSessionDispatch".',
        );
      }
      final dispatch = _asMap(rawDispatch);
      final fullPrompt = _str(dispatch['prompt']);
      final fullBytes = Uint8List.fromList(utf8.encode(fullPrompt));
      final parts = _extractCrossSessionDispatchParts(dispatch);
      final trackerKey = '$sessionId/approval/$approvalId';
      final resolved = _resolveTags(trackerKey, false, parts);
      final partGen = resolved.partGenerations.isNotEmpty
          ? resolved.partGenerations.first
          : 'empty';
      final delegationChain = dispatch['delegationChain'] is List
          ? (dispatch['delegationChain']! as List)
                .whereType<String>()
                .toList(growable: false)
          : const <String>[];

      PaginatedApprovalRequestedEvent buildEvent(
        String promptChunk,
        TextByteSlice slice,
        DetailPageCursor? nextCur,
      ) => PaginatedApprovalRequestedEvent(
        approvalId: approvalId,
        nodeId: nodeId,
        sessionId: sessionId,
        branchId: branchId,
        kind: 'cross_session_dispatch',
        receivedAt: receivedAt,
        expiresAt: expiresAt,
        crossSessionDispatch: PaginatedPendingCrossSessionDispatch(
          id: _str(dispatch['id'], approvalId),
          callerSessionId: _optStr(dispatch['callerSessionId']),
          callerSessionTitle: _optStr(dispatch['callerSessionTitle']),
          targetSessionId: _optStr(dispatch['targetSessionId']),
          targetSessionTitle: _str(dispatch['targetSessionTitle']),
          targetWorkspacePath: _optStr(dispatch['targetWorkspacePath']),
          targetProjectName: _optStr(dispatch['targetProjectName']),
          prompt: promptChunk,
          promptSlice: slice,
          delegationChain: delegationChain,
          delegationDepth: (_optInt(dispatch['delegationDepth']) ?? 1).clamp(
            1,
            1000,
          ),
          maxDelegationDepth:
              (_optInt(dispatch['maxDelegationDepth']) ?? 1).clamp(1, 1000),
          isSameProject: dispatch['isSameProject'] == true,
          willCreateSession: dispatch['willCreateSession'] == true,
          hasMoreDetail: nextCur != null,
          nextDetailCursor: nextCur,
          totalDetailBytes: fullBytes.length,
        ),
      );

      final fullEvent = buildEvent(
        fullPrompt,
        TextByteSlice.fullByteLength(fullBytes.length),
        null,
      );
      if (shell.encodedByteLength(fullEvent.toJson()) <= kMaxWirePageBytes) {
        return fullEvent;
      }

      final fitted = binarySearchUtf8ForwardEnd(fullBytes, 0, (endByte, done) {
        final chunk = utf8.decode(fullBytes.sublist(0, endByte));
        final slice = TextByteSlice(
          offsetBytes: 0,
          lengthBytes: endByte,
          totalBytes: fullBytes.length,
          isComplete: done,
        );
        final nextCur = done
            ? null
            : DetailPageCursor(
                partIndex: 0,
                partGeneration: partGen,
                byteOffset: endByte,
              );
        return shell.encodedByteLength(
              buildEvent(chunk, slice, nextCur).toJson(),
            ) <=
            kMaxWirePageBytes;
      });
      if (fitted == null) {
        throw const CatalogProtocolException(
          CatalogErrorCode.payloadTooLarge,
          'Cross-session dispatch metadata exceeds 256 KiB.',
        );
      }
      final chunk = utf8.decode(fullBytes.sublist(0, fitted.end));
      final slice = TextByteSlice(
        offsetBytes: 0,
        lengthBytes: fitted.end,
        totalBytes: fullBytes.length,
        isComplete: fitted.isDone,
      );
      final nextCur = fitted.isDone
          ? null
          : DetailPageCursor(
              partIndex: 0,
              partGeneration: partGen,
              byteOffset: fitted.end,
            );
      return buildEvent(chunk, slice, nextCur);
    }

    throw CatalogProtocolException(
      CatalogErrorCode.invalidPayload,
      'Unknown approval kind "$kind".',
    );
  }

  /// Projects a single live running entry into its catalog patch delta op.
  Map<String, Object?>? projectSingleRunningPatch({
    required String sessionId,
    required Map<String, Object?> rawEntry,
    required int seq,
  }) {
    final projected = projectEntry(
      sessionId: sessionId,
      rawEntry: rawEntry,
      seq: seq,
    );
    return switch (projected) {
      ToolCallCatalogEntry() => <String, Object?>{
        'op': 'tool_call_patch',
        'entryId': projected.id,
        'toolCallId': projected.toolCallId,
        'title': projected.title,
        'kind': projected.kind.wireName,
        'status': projected.status,
        'durationMs': ?projected.durationMs,
        'changedFiles': projected.changedFiles
            .map((f) => f.toJson())
            .toList(growable: false),
        'details': projected.details
            .map((d) => d.toJson())
            .toList(growable: false),
        'detailTag': projected.detailTag,
        'toolName': ?projected.toolName,
        if (projected.portal != null) 'portal': projected.portal!.toJson(),
      },
      ThoughtCatalogEntry() => <String, Object?>{
        'op': 'thought_patch',
        'entryId': projected.id,
        'completedAt': ?projected.completedAt,
        'durationMs': ?projected.durationMs,
        'details': projected.details
            .map((d) => d.toJson())
            .toList(growable: false),
        'detailTag': projected.detailTag,
      },
      LocalShellCatalogEntry() => <String, Object?>{
        'op': 'local_shell_patch',
        'entryId': projected.id,
        'exitCode': ?projected.exitCode,
        'isRunning': projected.isRunning,
        'durationMs': ?projected.durationMs,
        'details': projected.details
            .map((d) => d.toJson())
            .toList(growable: false),
        'detailTag': projected.detailTag,
      },
      _ => null,
    };
  }

  /// Projects a raw `session.delta` payload into one or more `<= 256 KiB`
  /// [CatalogSessionDelta] batches.
  List<CatalogSessionDelta> projectCatalogDelta({
    required String sessionId,
    required int sizingSeq,
    required int coalesceWindowMs,
    required List<Map<String, Object?>> rawOps,
    required HubEnvelopeShell shell,
    required ({Map<String, Object?> entry, int seq})? Function(String entryId)
    lookupEntry,
  }) {
    final projectedOps = <Map<String, Object?>>[];

    for (final op in rawOps) {
      final kind = _str(op['op']);
      switch (kind) {
        case 'entry_append':
          final rawEntry = _asMap(op['entry']);
          final eid = _str(rawEntry['id']);
          final seq = lookupEntry(eid)?.seq ?? (_optInt(rawEntry['seq']) ?? 0);
          final cat = projectEntry(
            sessionId: sessionId,
            rawEntry: rawEntry,
            seq: seq,
          );
          projectedOps.add(<String, Object?>{
            'op': 'entry_append',
            'entry': cat.toJson(),
          });
        case 'entry_update':
          final eid = _str(op['entryId']);
          final rawEntry = _asMap(op['entry']);
          final seq = lookupEntry(eid)?.seq ?? (_optInt(rawEntry['seq']) ?? 0);
          final cat = projectEntry(
            sessionId: sessionId,
            rawEntry: rawEntry,
            seq: seq,
          );
          projectedOps.add(<String, Object?>{
            'op': 'entry_update',
            'entryId': eid,
            'entry': cat.toJson(),
          });
        case 'text_append':
          final eid = _str(op['entryId']);
          final field = _str(op['field'], 'text');
          final found = lookupEntry(eid);
          if (found != null &&
              (found.entry['type'] == 'thought' ||
                  found.entry['type'] == 'local_shell')) {
            final patch = projectSingleRunningPatch(
              sessionId: sessionId,
              rawEntry: found.entry,
              seq: found.seq,
            );
            if (patch != null) projectedOps.add(patch);
          } else if (field == 'text') {
            projectedOps.add(<String, Object?>{
              'op': 'text_append',
              'entryId': eid,
              'field': 'text',
              'delta': _str(op['delta']),
              if (op['isStreaming'] is bool) 'isStreaming': op['isStreaming'],
            });
          }
        case 'entry_finalize':
          final eid = _str(op['entryId']);
          final found = lookupEntry(eid);
          if (found != null &&
              (found.entry['type'] == 'thought' ||
                  found.entry['type'] == 'local_shell')) {
            final patch = projectSingleRunningPatch(
              sessionId: sessionId,
              rawEntry: found.entry,
              seq: found.seq,
            );
            if (patch != null) {
              if (found.entry['type'] == 'thought' &&
                  patch['completedAt'] == null &&
                  op['completedAt'] is String) {
                patch['completedAt'] = op['completedAt'];
              }
              if (found.entry['type'] == 'local_shell' &&
                  patch['exitCode'] == null &&
                  op['exitCode'] is int) {
                patch['exitCode'] = op['exitCode'];
              }
              if (patch['durationMs'] == null && op['durationMs'] is int) {
                patch['durationMs'] = op['durationMs'];
              }
              projectedOps.add(patch);
              continue;
            }
          }
          projectedOps.add(<String, Object?>{
            'op': 'entry_finalize',
            'entryId': eid,
            if (op['completedAt'] != null) 'completedAt': op['completedAt'],
            if (op['isStreaming'] is bool) 'isStreaming': op['isStreaming'],
            if (op['exitCode'] != null) 'exitCode': op['exitCode'],
            if (op['durationMs'] != null) 'durationMs': op['durationMs'],
            if (op['turnUsage'] != null) 'turnUsage': op['turnUsage'],
            if (op['turnDurationMs'] != null)
              'turnDurationMs': op['turnDurationMs'],
          });
        case 'tool_call_patch':
          final eid = _str(op['entryId']);
          final found = lookupEntry(eid);
          if (found != null && found.entry['type'] == 'tool_call') {
            final patch = projectSingleRunningPatch(
              sessionId: sessionId,
              rawEntry: found.entry,
              seq: found.seq,
            );
            if (patch != null) {
              projectedOps.add(patch);
              continue;
            }
          }
          projectedOps.add(<String, Object?>{
            'op': 'tool_call_patch',
            'entryId': eid,
            'toolCallId': _str(op['toolCallId'], eid),
            if (op['title'] is String) 'title': op['title'],
            if (op['kind'] is String)
              'kind': ToolCallKind.fromRaw(op['kind'] as String).wireName,
            if (op['status'] is String) 'status': op['status'],
            'detailTag': nextLiveToken(),
          });
        case 'title_update':
          projectedOps.add(<String, Object?>{
            'op': 'session_meta_update',
            'title': _str(op['title']),
          });
        case 'queue_replace':
          projectedOps.add(<String, Object?>{
            'op': 'queue_replace',
            'queuedPrompts': _asMapList(op['queuedPrompts'])
                .map(projectWireQueuedPrompt)
                .toList(growable: false),
            'isPaused': op['isPaused'] == true,
            if (op['pauseReason'] is String) 'pauseReason': op['pauseReason'],
          });
        case 'steer_state_update':
          projectedOps.add(<String, Object?>{
            'op': 'steer_state_update',
            'phase': _str(op['phase'], 'idle'),
            'bufferedPrompts': _asMapList(op['bufferedPrompts'])
                .map(projectWireQueuedPrompt)
                .toList(growable: false),
          });
        case 'affinities_replace':
          // Host-persistence-only affinity maps are not emitted on wire.
          continue;
        case 'plan_replace':
        case 'goal_update':
        case 'usage_update':
        case 'config_options_replace':
        case 'commands_replace':
        case 'status_update':
        case 'session_meta_update':
        case 'background_tasks_replace':
        case 'mainline_reset':
        case 'mainline_undo_reset':
        case 'side_branches_replace':
        case 'branch_handles_replace':
          projectedOps.add(Map<String, Object?>.of(op));
        case 'subagents_replace':
          final bounded = boundCatalogSubagents(
            _asMapList(op['subagents'])
                .map(SubagentRecord.fromJson)
                .toList(growable: false),
          );
          projectedOps.add(<String, Object?>{
            'op': 'subagents_replace',
            'subagents': bounded
                .map((s) => s.toJson())
                .toList(growable: false),
          });
        default:
          continue;
      }
    }

    if (projectedOps.isEmpty) return const <CatalogSessionDelta>[];

    final expandedOps = <Map<String, Object?>>[];
    for (final op in projectedOps) {
      _expandOversizedDeltaOp(
        sessionId: sessionId,
        sizingSeq: sizingSeq,
        coalesceWindowMs: coalesceWindowMs,
        shell: shell,
        op: op,
        out: expandedOps,
      );
    }

    final batches = <CatalogSessionDelta>[];
    var current = <Map<String, Object?>>[];
    for (final op in expandedOps) {
      final trial = <Map<String, Object?>>[...current, op];
      final probe = CatalogSessionDelta(
        sessionId: sessionId,
        seq: sizingSeq,
        coalesceWindowMs: coalesceWindowMs,
        ops: trial,
      );
      if (shell.encodedByteLength(probe.toJson()) <= kMaxWirePageBytes ||
          current.isEmpty) {
        current.add(op);
      } else {
        batches.add(
          CatalogSessionDelta(
            sessionId: sessionId,
            seq: sizingSeq,
            coalesceWindowMs: coalesceWindowMs,
            ops: List<Map<String, Object?>>.unmodifiable(current),
          ),
        );
        current = <Map<String, Object?>>[op];
      }
    }
    if (current.isNotEmpty) {
      batches.add(
        CatalogSessionDelta(
          sessionId: sessionId,
          seq: sizingSeq,
          coalesceWindowMs: coalesceWindowMs,
          ops: List<Map<String, Object?>>.unmodifiable(current),
        ),
      );
    }
    return batches;
  }

  /// Projects a raw `session.branch.peek.result` into strict catalog form.
  CatalogSessionBranchPeekResult projectBranchPeekResult({
    required String sessionId,
    required int mainlineEpoch,
    required List<Map<String, Object?>> mainlineDelta,
    required List<Map<String, Object?>> siblingSummaries,
    List<Map<String, Object?>>? peerEntries,
  }) {
    final catalogMainline = <CatalogEntry>[
      for (var i = 0; i < mainlineDelta.length; i++)
        projectEntry(sessionId: sessionId, rawEntry: mainlineDelta[i], seq: i),
    ];
    final catalogPeer = peerEntries == null
        ? null
        : <CatalogEntry>[
            for (var i = 0; i < peerEntries.length; i++)
              projectEntry(
                sessionId: sessionId,
                rawEntry: peerEntries[i],
                seq: i,
              ),
          ];
    return CatalogSessionBranchPeekResult(
      sessionId: sessionId,
      mainlineEpoch: mainlineEpoch,
      mainlineDelta: List<CatalogEntry>.unmodifiable(catalogMainline),
      siblingSummaries: siblingSummaries,
      peerEntries: catalogPeer == null
          ? null
          : List<CatalogEntry>.unmodifiable(catalogPeer),
    );
  }
}
