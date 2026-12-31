import 'dart:convert';

import 'package:acp/acp.dart';

import '../agents/agent_profile.dart';
import '../infra/hub_protocol.dart' as hub;
import 'agent_state_event.dart';
import 'hub_session_mapper.dart';
import 'remote_catalog_state.dart';
import 'transcript_models.dart';
import 'user_question.dart';

/// Signal emitted when a live catalog delta updates a running entry's
/// `detailTag`, allowing [RelayMirrorStore] to drive on-demand detail pulling
/// strictly for currently-expanded cards (`ADR 0007 §4.5`).
final class CatalogRunningDetailSignal {
  const CatalogRunningDetailSignal({
    required this.entryId,
    required this.detailTag,
    required this.isRunning,
  });

  final String entryId;
  final String detailTag;
  final bool isRunning;
}

/// Result of applying a strict ADR 0007 catalog delta to a mirrored
/// [SessionSnapshot].
final class CatalogDeltaApplyResult {
  const CatalogDeltaApplyResult({
    required this.state,
    required this.runningSignals,
    this.titleUpdated = false,
  });

  final SessionSnapshot state;
  final List<CatalogRunningDetailSignal> runningSignals;
  final bool titleUpdated;
}

/// Strict ADR 0007 client-side mapper translating validated wire catalog,
/// page, delta, detail, diff, and paginated approval payloads into native
/// [SessionSnapshot] + [RemoteSessionCatalogOverlay] state.
///
/// Zero legacy compatibility: wire payloads missing required ADR 0007 fields or
/// carrying forbidden legacy fields fail validation before reaching this mapper.
abstract final class HubCatalogMapper {
  /// Converts a single validated [hub.CatalogEntry] into a native
  /// [TranscriptEntry] and updates [metaOut] with its catalog metadata.
  static TranscriptEntry catalogEntryToNative(
    hub.CatalogEntry entry, {
    required Map<String, RemoteCatalogEntryMeta> metaOut,
    required Map<String, hub.TextSliceReassembler> proseReassemblers,
    String? fallbackAgentId,
    bool forceIncompleteText = false,
  }) {
    final ts = DateTime.tryParse(entry.timestamp)?.toLocal() ?? DateTime.now();

    switch (entry) {
      case hub.UserPromptCatalogEntry():
        final textState = _ingestProseSlice(
          entryId: entry.id,
          text: entry.text,
          slice: entry.textSlice,
          proseReassemblers: proseReassemblers,
          forceIncomplete: forceIncompleteText,
        );
        if (textState.isIncomplete || metaOut.containsKey(entry.id)) {
          metaOut[entry.id] =
              (metaOut[entry.id] ?? const RemoteCatalogEntryMeta()).copyWith(
                isTextIncomplete: textState.isIncomplete,
              );
        }
        return UserPromptEntry(
          id: entry.id,
          timestamp: ts,
          branchId: entry.branchId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          turnMeta: entry.turnMeta,
          text: textState.text,
          attachments: _parseAttachmentSummaries(entry.attachments),
          invokedSkillLabel: entry.invokedSkillLabel,
          compatNotice: entry.compatNotice,
          isSteered: entry.isSteered,
          sourceSessionId: entry.sourceSessionId,
          sourceSessionTitle: entry.sourceSessionTitle,
          delegationDepth: entry.delegationDepth,
        );

      case hub.AssistantMessageCatalogEntry():
        final textState = _ingestProseSlice(
          entryId: entry.id,
          text: entry.text,
          slice: entry.textSlice,
          proseReassemblers: proseReassemblers,
          forceIncomplete: forceIncompleteText,
        );
        if (textState.isIncomplete || metaOut.containsKey(entry.id)) {
          metaOut[entry.id] =
              (metaOut[entry.id] ?? const RemoteCatalogEntryMeta()).copyWith(
                isTextIncomplete: textState.isIncomplete,
              );
        }
        final traceEntries = <TranscriptEntry>[];
        for (final t in entry.landedTrace) {
          final traceNative = _landedTraceToNative(
            parentEntryId: entry.id,
            trace: t,
            metaOut: metaOut,
            fallbackAgentId: entry.agentId ?? fallbackAgentId,
          );
          traceEntries.add(traceNative);
        }
        return AssistantMessageEntry(
          id: entry.id,
          timestamp: ts,
          branchId: entry.branchId,
          subagentId: entry.subagentId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          turnMeta: entry.turnMeta,
          text: textState.text,
          isStreaming: entry.isStreaming,
          messageId: entry.messageId,
          agentId: entry.agentId ?? fallbackAgentId,
          modelId: entry.modelId,
          modelLabel: entry.modelLabel,
          turnUsage: entry.turnUsage != null
              ? TokenUsage.fromJson(entry.turnUsage!)
              : null,
          turnDurationMs: entry.turnDurationMs,
          summaryOfBranchId: entry.summaryOfBranchId,
          landedBy: BranchLandedBy.tryFromWire(entry.landedBy),
          mergeGroupId: entry.mergeGroupId,
          landedTrace: List<TranscriptEntry>.unmodifiable(traceEntries),
        );

      case hub.ToolCallCatalogEntry():
        final prevMeta = metaOut[entry.id] ?? const RemoteCatalogEntryMeta();
        metaOut[entry.id] = prevMeta.copyWith(
          toolName: entry.toolName,
          portal: entry.portal,
          changedFiles: entry.changedFiles,
          detailParts: entry.details,
          detailTag: entry.detailTag,
          durationMs: entry.durationMs,
        );
        return ToolCallEntry(
          id: entry.id,
          timestamp: ts,
          branchId: entry.branchId,
          subagentId: entry.subagentId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          turnMeta: entry.turnMeta,
          toolCallId: entry.toolCallId,
          title: entry.title,
          kind: entry.kind.wireName,
          status: _parseToolStatus(entry.status),
          locations: <ToolCallLocation>[
            for (final f in entry.changedFiles) ToolCallLocation(path: f.path),
          ],
          agentId: entry.agentId ?? fallbackAgentId,
        );

      case hub.ThoughtCatalogEntry():
        final startedAt =
            DateTime.tryParse(entry.startedAt)?.toLocal() ?? ts;
        final completedAt = entry.completedAt != null
            ? DateTime.tryParse(entry.completedAt!)?.toLocal()
            : null;
        final prevMeta = metaOut[entry.id] ?? const RemoteCatalogEntryMeta();
        metaOut[entry.id] = prevMeta.copyWith(
          detailParts: entry.details,
          detailTag: entry.detailTag,
          durationMs: entry.durationMs,
        );
        return ThoughtEntry(
          id: entry.id,
          timestamp: ts,
          branchId: entry.branchId,
          subagentId: entry.subagentId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          turnMeta: entry.turnMeta,
          text: '',
          startedAt: startedAt,
          completedAt: completedAt,
          agentId: entry.agentId ?? fallbackAgentId,
          modelId: entry.modelId,
          modelLabel: entry.modelLabel,
        );

      case hub.LocalShellCatalogEntry():
        final prevMeta = metaOut[entry.id] ?? const RemoteCatalogEntryMeta();
        metaOut[entry.id] = prevMeta.copyWith(
          detailParts: entry.details,
          detailTag: entry.detailTag,
          durationMs: entry.durationMs,
        );
        return LocalShellEntry(
          id: entry.id,
          timestamp: ts,
          branchId: entry.branchId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          command: entry.command,
          workingDirectory: entry.workingDirectory,
          exitCode: entry.exitCode,
          isRunning: entry.isRunning,
          sharedWithAgent: entry.sharedWithAgent,
          contextDelivered: entry.contextDelivered,
          durationMs: entry.durationMs,
        );

      case hub.CompactionCatalogEntry():
        String? summary = entry.summary;
        if (entry.summary != null && entry.summarySlice != null) {
          final textState = _ingestProseSlice(
            entryId: entry.id,
            text: entry.summary!,
            slice: entry.summarySlice!,
            proseReassemblers: proseReassemblers,
            forceIncomplete: forceIncompleteText,
          );
          summary = textState.text;
          if (textState.isIncomplete) {
            metaOut[entry.id] =
                (metaOut[entry.id] ?? const RemoteCatalogEntryMeta()).copyWith(
                  isTextIncomplete: true,
                );
          }
        }
        return CompactionEntry(
          id: entry.id,
          timestamp: ts,
          branchId: entry.branchId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          status: CompactionStatus.fromWire(entry.status),
          trigger: CompactionTrigger.fromWire(entry.trigger),
          summary: summary,
          tokensBefore: entry.tokensBefore,
          tokensAfter: entry.tokensAfter,
          error: entry.error,
        );

      case hub.ProviderHandoffCatalogEntry():
        return ProviderHandoffEntry(
          id: entry.id,
          timestamp: ts,
          branchId: entry.branchId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          fromAgentId: entry.fromAgentId,
          toAgentId: entry.toAgentId,
          toAgentName: entry.toAgentName,
          toModelLabel: entry.toModelLabel,
          summaryNote: entry.summaryNote,
        );

      case hub.ChildCompletionCatalogEntry():
        String? summary = entry.summary;
        if (entry.summary != null && entry.summarySlice != null) {
          final textState = _ingestProseSlice(
            entryId: entry.id,
            text: entry.summary!,
            slice: entry.summarySlice!,
            proseReassemblers: proseReassemblers,
            forceIncomplete: forceIncompleteText,
          );
          summary = textState.text;
          if (textState.isIncomplete) {
            metaOut[entry.id] =
                (metaOut[entry.id] ?? const RemoteCatalogEntryMeta()).copyWith(
                  isTextIncomplete: true,
                );
          }
        }
        return ChildCompletionEntry(
          id: entry.id,
          timestamp: ts,
          branchId: entry.branchId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          childSessionId: entry.childSessionId,
          childTitle: entry.childTitle,
          sourceNodeId: entry.sourceNodeId,
          status: hub.ChildCompletionStatus.fromWire(entry.status),
          summary: summary,
          error: entry.error,
        );
    }
  }

  /// Applies a validated [hub.CatalogSessionSnapshot] onto [current],
  /// preserving already-cached local detail text for entries whose `detailTag`
  /// is unchanged across a reconnect/resync (`ADR 0007 §2.4`).
  static SessionSnapshot applyCatalogSnapshot(
    SessionSnapshot current,
    hub.CatalogSessionSnapshot snap, {
    required AgentProfile profile,
    required Map<String, hub.TextSliceReassembler> proseReassemblers,
    required bool isConnected,
  }) {
    proseReassemblers.clear();
    final prevEntriesById = <String, TranscriptEntry>{
      for (final e in current.entries) e.id: e,
    };
    final prevOverlay =
        current.remoteCatalog ?? const RemoteSessionCatalogOverlay();
    final nextMeta = <String, RemoteCatalogEntryMeta>{};
    final fallbackAgentId =
        (snap.header['agentId'] as String?) ?? profile.id;

    // Seed meta from existing cached details so unchanged detailTags keep
    // their locally cached body across resyncs without re-fetching.
    final nativeEntries = <TranscriptEntry>[];
    for (final catEntry in snap.entries) {
      final prevMeta = prevOverlay.entryMeta(catEntry.id);
      if (prevMeta != null) {
        nextMeta[catEntry.id] = prevMeta;
      }
      var native = catalogEntryToNative(
        catEntry,
        metaOut: nextMeta,
        proseReassemblers: proseReassemblers,
        fallbackAgentId: fallbackAgentId,
      );
      final prevEntry = prevEntriesById[catEntry.id];
      final curMeta = nextMeta[catEntry.id];
      if (prevEntry != null &&
          prevMeta != null &&
          curMeta != null &&
          (prevMeta.isDetailLoaded || _hasCachedDetailBody(prevEntry))) {
        native = _carryCachedDetailBody(native, prevEntry);
        if (prevMeta.detailTag != null &&
            prevMeta.detailTag != curMeta.detailTag) {
          nextMeta[catEntry.id] = curMeta.copyWith(
            isDetailLoaded: false,
            isDetailIncomplete: true,
            isDetailLoading: false,
          );
        }
      }
      nativeEntries.add(native);
    }

    // Reuse HubSessionMapper for non-entry session metadata (header, plan,
    // usage, configOptions, availableCommands, sideBranches, branchHandles,
    // queuedPrompts, activeGoal, backgroundTasks) by feeding an entries-free
    // metadata map.
    final metadataOnly = Map<String, Object?>.of(snap.toJson())
      ..['entries'] = const <Object?>[]
      ..['pendingApprovals'] = const <Object?>[]
      ..['subagents'] = snap.subagents
          .map((s) => s.toJson())
          .toList(growable: false);
    final metaApplied = HubSessionMapper.applySnapshot(
      current,
      metadataOnly,
      profile: profile,
    ).state;

    // Keep any currently active approval details whose IDs are still pending.
    final pendingSet = snap.pendingApprovalIds.toSet();
    final retainedApprovalDetails = <String, RemoteApprovalDetailState>{
      for (final item in prevOverlay.approvalDetailById.entries)
        if (pendingSet.contains(item.key)) item.key: item.value,
    };

    final keepPermission =
        current.pendingPermission != null &&
        current.pendingPermission!.approvalId != null &&
        pendingSet.contains(current.pendingPermission!.approvalId);
    final keepQuestion =
        current.pendingQuestion != null && pendingSet.isNotEmpty;

    final overlay = RemoteSessionCatalogOverlay(
      entryMetaById: Map<String, RemoteCatalogEntryMeta>.unmodifiable(nextMeta),
      approvalDetailById: Map<String, RemoteApprovalDetailState>.unmodifiable(
        retainedApprovalDetails,
      ),
      catalogTouchedFiles: snap.touchedFiles,
      remoteConsolidatedDiffs: prevOverlay.remoteConsolidatedDiffs,
      diffsLoading: prevOverlay.diffsLoading,
      diffsError: prevOverlay.diffsError,
      subscribeError: null,
    );

    return metaApplied.copyWith(
      acpSessionId: isConnected ? current.id : null,
      entries: List<TranscriptEntry>.unmodifiable(nativeEntries),
      hasMoreBefore: snap.hasMoreBefore,
      totalEntryCount: snap.totalEntryCount,
      loadingMoreBefore: false,
      clearLoadMoreError: true,
      pendingPermission: keepPermission ? current.pendingPermission : null,
      clearPendingPermission: !keepPermission,
      pendingQuestion: keepQuestion ? current.pendingQuestion : null,
      clearPendingQuestion: !keepQuestion,
      remoteCatalog: overlay,
    );
  }

  /// Merges a reverse-chronological [hub.SessionEntriesPageResult] onto
  /// [current], reassembling sliced prose entries via [proseReassemblers] and
  /// flagging any byte-range gap or missing continuation cursor as incomplete
  /// (`ADR 0007 §4.3`).
  static SessionSnapshot applyEntriesPage(
    SessionSnapshot current,
    hub.SessionEntriesPageResult page, {
    required Map<String, hub.TextSliceReassembler> proseReassemblers,
    required String fallbackAgentId,
  }) {
    final prevOverlay =
        current.remoteCatalog ?? const RemoteSessionCatalogOverlay();
    final nextMeta = Map<String, RemoteCatalogEntryMeta>.of(
      prevOverlay.entryMetaById,
    );
    final entries = List<TranscriptEntry>.of(current.entries);
    final indexById = <String, int>{
      for (var i = 0; i < entries.length; i++) entries[i].id: i,
    };

    final missingCursorFault =
        page.hasMoreBefore && page.nextBeforeCursor == null;

    final prepended = <TranscriptEntry>[];
    for (final catEntry in page.entries) {
      final existingIdx = indexById[catEntry.id];
      if (existingIdx != null &&
          (catEntry is hub.UserPromptCatalogEntry ||
              catEntry is hub.AssistantMessageCatalogEntry ||
              catEntry is hub.CompactionCatalogEntry ||
              catEntry is hub.ChildCompletionCatalogEntry)) {
        // Continuation slice of an already-present oversized prose entry.
        final native = catalogEntryToNative(
          catEntry,
          metaOut: nextMeta,
          proseReassemblers: proseReassemblers,
          fallbackAgentId: fallbackAgentId,
          forceIncompleteText: missingCursorFault,
        );
        entries[existingIdx] = native;
        continue;
      }
      if (existingIdx != null) continue;
      final native = catalogEntryToNative(
        catEntry,
        metaOut: nextMeta,
        proseReassemblers: proseReassemblers,
        fallbackAgentId: fallbackAgentId,
        forceIncompleteText: missingCursorFault,
      );
      prepended.add(native);
    }

    // If pagination terminated with `hasMoreBefore == false` (or faulted with a
    // missing cursor), verify every prose reassembler reached contiguous
    // `[0, totalBytes)` and mark any incomplete entry explicitly.
    if (!page.hasMoreBefore || missingCursorFault) {
      for (final reasmEntry in proseReassemblers.entries) {
        if (!reasmEntry.value.isComplete || missingCursorFault) {
          nextMeta[reasmEntry.key] =
              (nextMeta[reasmEntry.key] ?? const RemoteCatalogEntryMeta())
                  .copyWith(isTextIncomplete: true);
        }
      }
    }

    final mergedEntries = List<TranscriptEntry>.unmodifiable([
      ...prepended,
      ...entries,
    ]);

    return current.copyWith(
      entries: mergedEntries,
      hasMoreBefore: page.hasMoreBefore,
      totalEntryCount: page.totalEntryCount,
      loadingMoreBefore: false,
      loadMoreError: missingCursorFault
          ? 'Incomplete history page: missing continuation cursor.'
          : null,
      clearLoadMoreError: !missingCursorFault,
      remoteCatalog: prevOverlay.copyWith(
        entryMetaById: Map<String, RemoteCatalogEntryMeta>.unmodifiable(
          nextMeta,
        ),
      ),
    );
  }

  /// Applies a validated [hub.CatalogSessionDelta] onto [current], updating
  /// catalog metadata for `tool_call_patch`, `thought_patch`,
  /// `local_shell_patch`, and `entry_append`, and emitting running-entry
  /// `detailTag` signals for expanded cards.
  static CatalogDeltaApplyResult applyCatalogDelta(
    SessionSnapshot current,
    hub.CatalogSessionDelta delta, {
    required AgentProfile profile,
    required Map<String, hub.TextSliceReassembler> proseReassemblers,
    required bool isConnected,
  }) {
    final prevOverlay =
        current.remoteCatalog ?? const RemoteSessionCatalogOverlay();
    Map<String, RemoteCatalogEntryMeta>? nextMeta;
    var metaChanged = false;
    RemoteCatalogEntryMeta? readMeta(String id) =>
        (nextMeta ?? prevOverlay.entryMetaById)[id];
    Map<String, RemoteCatalogEntryMeta> mutableMeta() =>
        nextMeta ??= Map<String, RemoteCatalogEntryMeta>.of(
          prevOverlay.entryMetaById,
        );

    List<TranscriptEntry>? entries;
    var entriesChanged = false;
    List<TranscriptEntry> readEntries() => entries ?? current.entries;
    List<TranscriptEntry> mutableEntries() {
      entriesChanged = true;
      return entries ??= List<TranscriptEntry>.of(current.entries);
    }

    Map<String, hub.ToolFileChangeSummary>? touchedMap;
    var touchedChanged = false;
    void recordTouchedFiles(List<hub.ToolFileChangeSummary> files) {
      if (files.isEmpty) return;
      touchedMap ??= <String, hub.ToolFileChangeSummary>{
        for (final f in prevOverlay.catalogTouchedFiles) f.path: f,
      };
      for (final f in files) {
        touchedMap![f.path] = f;
      }
      touchedChanged = true;
    }

    final runningSignals = <CatalogRunningDetailSignal>[];
    final passthroughOps = <Map<String, Object?>>[];
    var titleUpdated = false;

    for (final op in delta.ops) {
      final kind = op['op'] as String? ?? '';
      switch (kind) {
        case 'entry_append':
        case 'entry_update':
          final rawEntry = op['entry'];
          if (rawEntry is Map) {
            final cat = hub.CatalogEntry.fromJson(
              rawEntry.map((k, v) => MapEntry(k.toString(), v)),
            );
            final prevMeta = readMeta(cat.id);
            final entryMetaScratch = <String, RemoteCatalogEntryMeta>{
              cat.id: ?prevMeta,
            };
            if (cat is hub.AssistantMessageCatalogEntry &&
                cat.landedTrace.isNotEmpty) {
              for (final t in cat.landedTrace) {
                final tKey = RemoteSessionCatalogOverlay.metaKey(
                  cat.id,
                  traceEntryId: t.id,
                );
                final prevTraceMeta = readMeta(tKey);
                if (prevTraceMeta != null) {
                  entryMetaScratch[tKey] = prevTraceMeta;
                }
              }
            }
            final prevScratchSnapshot =
                Map<String, RemoteCatalogEntryMeta>.of(entryMetaScratch);
            var native = catalogEntryToNative(
              cat,
              metaOut: entryMetaScratch,
              proseReassemblers: proseReassemblers,
              fallbackAgentId: current.agentProfileId,
            );
            final list = mutableEntries();
            final idx = list.indexWhere((e) => e.id == native.id);
            if (idx >= 0) {
              final nextEntryMeta = entryMetaScratch[cat.id];
              if (prevMeta != null &&
                  (prevMeta.isDetailLoaded ||
                      _hasCachedDetailBody(list[idx]))) {
                native = _carryCachedDetailBody(native, list[idx]);
                if (nextEntryMeta != null &&
                    prevMeta.detailTag != null &&
                    prevMeta.detailTag != nextEntryMeta.detailTag) {
                  entryMetaScratch[cat.id] = nextEntryMeta.copyWith(
                    isDetailLoaded: false,
                  );
                }
              }
              list[idx] = native;
            } else {
              list.add(native);
            }
            for (final kv in entryMetaScratch.entries) {
              if (!identical(prevScratchSnapshot[kv.key], kv.value)) {
                mutableMeta()[kv.key] = kv.value;
                metaChanged = true;
              }
            }
            if (cat is hub.ToolCallCatalogEntry) {
              recordTouchedFiles(cat.changedFiles);
              runningSignals.add(
                CatalogRunningDetailSignal(
                  entryId: cat.id,
                  detailTag: cat.detailTag,
                  isRunning: _isRunningToolStatus(cat.status),
                ),
              );
            } else if (cat is hub.ThoughtCatalogEntry) {
              runningSignals.add(
                CatalogRunningDetailSignal(
                  entryId: cat.id,
                  detailTag: cat.detailTag,
                  isRunning: cat.completedAt == null,
                ),
              );
            } else if (cat is hub.LocalShellCatalogEntry) {
              runningSignals.add(
                CatalogRunningDetailSignal(
                  entryId: cat.id,
                  detailTag: cat.detailTag,
                  isRunning: cat.isRunning,
                ),
              );
            }
          }

        case 'tool_call_patch':
          final entryId = op['entryId'] as String? ?? '';
          if (entryId.isEmpty) continue;
          final curEntries = readEntries();
          final idx = curEntries.indexWhere((e) => e.id == entryId);
          final prevMeta =
              readMeta(entryId) ?? const RemoteCatalogEntryMeta();
          final nextDetails = op['details'] is List
              ? (op['details']! as List)
                    .whereType<Map<Object?, Object?>>()
                    .map(
                      (m) => hub.DetailPartSummary.fromJson(
                        m.map((k, v) => MapEntry(k.toString(), v)),
                      ),
                    )
                    .toList(growable: false)
              : prevMeta.detailParts;
          final nextChangedFiles = op['changedFiles'] is List
              ? (op['changedFiles']! as List)
                    .whereType<Map<Object?, Object?>>()
                    .map(
                      (m) => hub.ToolFileChangeSummary.fromJson(
                        m.map((k, v) => MapEntry(k.toString(), v)),
                      ),
                    )
                    .toList(growable: false)
              : prevMeta.changedFiles;
          recordTouchedFiles(nextChangedFiles);
          final nextPortal = op['portal'] is Map
              ? hub.SessionPortalMeta.fromJson(
                  (op['portal']! as Map).map((k, v) => MapEntry(k.toString(), v)),
                )
              : prevMeta.portal;
          final nextTag = (op['detailTag'] as String?) ?? prevMeta.detailTag;
          final nextStatusStr = op['status'] as String?;
          final nextTitle = op['title'] as String?;
          final nextKind = op['kind'] as String?;
          final nextToolName = op['toolName'] as String?;
          final nextDurationMs = op['durationMs'] is num
              ? (op['durationMs']! as num).toInt()
              : prevMeta.durationMs;

          final tagChanged =
              nextTag != null &&
              prevMeta.detailTag != null &&
              prevMeta.detailTag != nextTag;
          final hadLoadedBody =
              prevMeta.isDetailLoaded ||
              (idx >= 0 && _hasCachedDetailBody(curEntries[idx]));
          mutableMeta()[entryId] = prevMeta.copyWith(
            toolName: nextToolName ?? prevMeta.toolName,
            portal: nextPortal,
            changedFiles: nextChangedFiles,
            detailParts: nextDetails,
            detailTag: nextTag,
            durationMs: nextDurationMs,
            isDetailLoaded: tagChanged && hadLoadedBody ? false : null,
          );
          metaChanged = true;
          if (idx >= 0 && curEntries[idx] is ToolCallEntry) {
            final cur = curEntries[idx] as ToolCallEntry;
            mutableEntries()[idx] = ToolCallEntry(
              id: cur.id,
              timestamp: cur.timestamp,
              branchId: cur.branchId,
              subagentId: cur.subagentId,
              detached: cur.detached,
              detachedAtEpoch: cur.detachedAtEpoch,
              toolCallId: cur.toolCallId,
              title: nextTitle ?? cur.title,
              kind: nextKind ?? cur.kind,
              status: nextStatusStr != null
                  ? _parseToolStatus(nextStatusStr)
                  : cur.status,
              locations: nextChangedFiles.isNotEmpty
                  ? <ToolCallLocation>[
                      for (final f in nextChangedFiles)
                        ToolCallLocation(path: f.path),
                    ]
                  : cur.locations,
              content: cur.content,
              rawInput: cur.rawInput,
              rawOutput: cur.rawOutput,
              agentId: cur.agentId,
              turnMeta: cur.turnMeta,
            );
          }
          if (nextTag != null && nextTag.isNotEmpty) {
            final latestEntries = readEntries();
            final isRunning = nextStatusStr != null
                ? _isRunningToolStatus(nextStatusStr)
                : (idx >= 0 &&
                      latestEntries[idx] is ToolCallEntry &&
                      ((latestEntries[idx] as ToolCallEntry).status ==
                              ToolCallStatus.pending ||
                          (latestEntries[idx] as ToolCallEntry).status ==
                              ToolCallStatus.inProgress));
            runningSignals.add(
              CatalogRunningDetailSignal(
                entryId: entryId,
                detailTag: nextTag,
                isRunning: isRunning,
              ),
            );
          }

        case 'thought_patch':
          final entryId = op['entryId'] as String? ?? '';
          if (entryId.isEmpty) continue;
          final curEntries = readEntries();
          final idx = curEntries.indexWhere((e) => e.id == entryId);
          final prevMeta =
              readMeta(entryId) ?? const RemoteCatalogEntryMeta();
          final nextDetails = op['details'] is List
              ? (op['details']! as List)
                    .whereType<Map<Object?, Object?>>()
                    .map(
                      (m) => hub.DetailPartSummary.fromJson(
                        m.map((k, v) => MapEntry(k.toString(), v)),
                      ),
                    )
                    .toList(growable: false)
              : prevMeta.detailParts;
          final nextTag = (op['detailTag'] as String?) ?? prevMeta.detailTag;
          final nextDurationMs = op['durationMs'] is num
              ? (op['durationMs']! as num).toInt()
              : prevMeta.durationMs;
          final completedAtRaw = op['completedAt'] as String?;
          final completedAt = completedAtRaw != null
              ? DateTime.tryParse(completedAtRaw)?.toLocal()
              : null;

          final tagChanged =
              nextTag != null &&
              prevMeta.detailTag != null &&
              prevMeta.detailTag != nextTag;
          final hadLoadedBody =
              prevMeta.isDetailLoaded ||
              (idx >= 0 && _hasCachedDetailBody(curEntries[idx]));
          mutableMeta()[entryId] = prevMeta.copyWith(
            detailParts: nextDetails,
            detailTag: nextTag,
            durationMs: nextDurationMs,
            isDetailLoaded: tagChanged && hadLoadedBody ? false : null,
          );
          metaChanged = true;
          if (idx >= 0 && curEntries[idx] is ThoughtEntry) {
            final cur = curEntries[idx] as ThoughtEntry;
            mutableEntries()[idx] = cur.copyWith(completedAt: completedAt);
          }
          if (nextTag != null && nextTag.isNotEmpty) {
            runningSignals.add(
              CatalogRunningDetailSignal(
                entryId: entryId,
                detailTag: nextTag,
                isRunning: completedAt == null,
              ),
            );
          }

        case 'local_shell_patch':
          final entryId = op['entryId'] as String? ?? '';
          if (entryId.isEmpty) continue;
          final curEntries = readEntries();
          final idx = curEntries.indexWhere((e) => e.id == entryId);
          final prevMeta =
              readMeta(entryId) ?? const RemoteCatalogEntryMeta();
          final nextDetails = op['details'] is List
              ? (op['details']! as List)
                    .whereType<Map<Object?, Object?>>()
                    .map(
                      (m) => hub.DetailPartSummary.fromJson(
                        m.map((k, v) => MapEntry(k.toString(), v)),
                      ),
                    )
                    .toList(growable: false)
              : prevMeta.detailParts;
          final nextTag = (op['detailTag'] as String?) ?? prevMeta.detailTag;
          final nextDurationMs = op['durationMs'] is num
              ? (op['durationMs']! as num).toInt()
              : prevMeta.durationMs;
          final nextExitCode = op['exitCode'] is num
              ? (op['exitCode']! as num).toInt()
              : null;
          final nextIsRunning = op['isRunning'] as bool?;

          final tagChanged =
              nextTag != null &&
              prevMeta.detailTag != null &&
              prevMeta.detailTag != nextTag;
          final hadLoadedBody =
              prevMeta.isDetailLoaded ||
              (idx >= 0 && _hasCachedDetailBody(curEntries[idx]));
          mutableMeta()[entryId] = prevMeta.copyWith(
            detailParts: nextDetails,
            detailTag: nextTag,
            durationMs: nextDurationMs,
            isDetailLoaded: tagChanged && hadLoadedBody ? false : null,
          );
          metaChanged = true;
          if (idx >= 0 && curEntries[idx] is LocalShellEntry) {
            final cur = curEntries[idx] as LocalShellEntry;
            mutableEntries()[idx] = cur.copyWith(
              exitCode: nextExitCode,
              isRunning: nextIsRunning,
              durationMs: nextDurationMs,
            );
          }
          if (nextTag != null && nextTag.isNotEmpty) {
            runningSignals.add(
              CatalogRunningDetailSignal(
                entryId: entryId,
                detailTag: nextTag,
                isRunning: nextIsRunning ?? (nextExitCode == null),
              ),
            );
          }

        default:
          if (kind == 'session_meta_update' &&
              (op['title'] as String?)?.trim().isNotEmpty == true) {
            titleUpdated = true;
          } else if (kind == 'status_update' &&
              (op['title'] as String?)?.trim().isNotEmpty == true) {
            titleUpdated = true;
          }
          passthroughOps.add(op);
      }
    }

    final overlayChanged =
        metaChanged || touchedChanged || current.remoteCatalog == null;
    final nextOverlay = overlayChanged
        ? prevOverlay.copyWith(
            entryMetaById: metaChanged && nextMeta != null
                ? Map<String, RemoteCatalogEntryMeta>.unmodifiable(nextMeta!)
                : null,
            catalogTouchedFiles: touchedChanged && touchedMap != null
                ? List<hub.ToolFileChangeSummary>.unmodifiable(
                    touchedMap!.values,
                  )
                : null,
          )
        : current.remoteCatalog;

    var nextState = (entriesChanged || overlayChanged)
        ? current.copyWith(
            entries: entriesChanged && entries != null
                ? List<TranscriptEntry>.unmodifiable(entries!)
                : null,
            remoteCatalog: nextOverlay,
          )
        : current;

    if (passthroughOps.isNotEmpty) {
      nextState = HubSessionMapper.applyDeltaOps(
        nextState,
        passthroughOps,
        profile: profile,
      ).state;
    }

    return CatalogDeltaApplyResult(
      state: nextState.copyWith(acpSessionId: isConnected ? current.id : null),
      runningSignals: List<CatalogRunningDetailSignal>.unmodifiable(
        runningSignals,
      ),
      titleUpdated: titleUpdated,
    );
  }

  /// Projects reassembled detail parts from [reassembler] onto the target
  /// transcript entry (or nested `landedTrace` item) inside [current].
  static SessionSnapshot applyReassembledEntryDetail(
    SessionSnapshot current, {
    required String entryId,
    String? traceEntryId,
    required hub.EntryDetailReassembler reassembler,
    required bool isLoading,
    String? error,
    bool timedOut = false,
  }) {
    final prevOverlay =
        current.remoteCatalog ?? const RemoteSessionCatalogOverlay();
    final metaKey = RemoteSessionCatalogOverlay.metaKey(
      entryId,
      traceEntryId: traceEntryId,
    );
    final prevMeta =
        prevOverlay.entryMetaById[metaKey] ?? const RemoteCatalogEntryMeta();

    final parts = reassembler.parts;
    final hasFreshParts = parts.isNotEmpty;
    final imageRefs = <RemoteImageAssetRef>[];
    for (final p in parts) {
      if (p.kind == hub.DetailKind.image &&
          p.imageAssetId != null &&
          p.imageSource != null) {
        imageRefs.add(
          RemoteImageAssetRef(
            assetId: p.imageAssetId!,
            mimeType: p.imageMimeType ?? 'image/png',
            byteSize: p.imageByteSize ?? 0,
            source: p.imageSource!,
            width: p.imageWidth,
            height: p.imageHeight,
            sha256: p.imageSha256,
          ),
        );
      }
    }

    final catalogTag = prevMeta.detailTag;
    final bodyTag = reassembler.detailTag;
    final hasCatalogTag = catalogTag != null && catalogTag.isNotEmpty;
    final tagMatchesCatalog =
        !hasCatalogTag || (bodyTag != null && bodyTag == catalogTag);
    final completedCleanly =
        !isLoading &&
        error == null &&
        !reassembler.hasMore &&
        !reassembler.isIncomplete &&
        tagMatchesCatalog;
    // `meta.detailTag` is strictly owned by catalog snapshots/deltas so
    // collapsing or leaving mid-refresh cannot overwrite a newer catalog tag
    // with an older cached reassembler tag.
    final nextMeta = prevMeta.copyWith(
      isDetailLoading: isLoading,
      isDetailLoaded: tagMatchesCatalog
          ? (prevMeta.isDetailLoaded || completedCleanly)
          : false,
      isDetailIncomplete:
          reassembler.isIncomplete ||
          reassembler.hasCrossPageTagMismatch ||
          (error != null && reassembler.hasMore) ||
          (!hasFreshParts && error != null && prevMeta.isDetailIncomplete),
      hasMoreDetail: reassembler.hasMore,
      detailError: error,
      clearDetailError: error == null,
      detailTimedOut: timedOut,
      imageRefs: hasFreshParts
          ? List<RemoteImageAssetRef>.unmodifiable(imageRefs)
          : prevMeta.imageRefs,
    );

    final nextOverlay = prevOverlay.withEntryMeta(
      entryId,
      nextMeta,
      traceEntryId: traceEntryId,
    );
    if (!hasFreshParts) {
      // Preserve previously rendered body if a reload/retry has not produced
      // fresh parts yet or errored out.
      return current.copyWith(remoteCatalog: nextOverlay);
    }

    final updatedEntries = List<TranscriptEntry>.of(current.entries);
    final idx = updatedEntries.indexWhere((e) => e.id == entryId);
    if (idx >= 0) {
      final target = updatedEntries[idx];
      if (traceEntryId != null &&
          traceEntryId.isNotEmpty &&
          target is AssistantMessageEntry) {
        final nextTrace = List<TranscriptEntry>.of(target.landedTrace);
        final tIdx = nextTrace.indexWhere((t) => t.id == traceEntryId);
        if (tIdx >= 0) {
          nextTrace[tIdx] = _applyDetailPartsToEntry(nextTrace[tIdx], parts);
          updatedEntries[idx] = target.copyWith(
            landedTrace: List<TranscriptEntry>.unmodifiable(nextTrace),
          );
        }
      } else {
        updatedEntries[idx] = _applyDetailPartsToEntry(target, parts);
      }
    }

    return current.copyWith(
      entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
      remoteCatalog: nextOverlay,
    );
  }

  /// Applies a strict validated [hub.PaginatedApprovalRequestedEvent] onto
  /// [current] (`ADR 0007 §4.7`).
  static SessionSnapshot applyPaginatedApproval(
    SessionSnapshot current,
    hub.PaginatedApprovalRequestedEvent event,
  ) {
    final prevOverlay =
        current.remoteCatalog ?? const RemoteSessionCatalogOverlay();
    final receivedAt =
        DateTime.tryParse(event.receivedAt)?.toLocal() ?? DateTime.now();

    if (event.kind == 'question' && event.question != null) {
      final prompt = PendingQuestionPrompt.fromWirePayload(
        event.question!,
        now: receivedAt,
      );
      return current.copyWith(
        status: SessionStatus.needsPermission,
        activityState: AgentActivityState.needsPermission,
        pendingQuestion: prompt,
        remoteCatalog: prevOverlay,
      );
    }

    if (event.kind == 'permission' && event.permission != null) {
      final perm = event.permission!;
      final missingCursorFault =
          perm.hasMoreDetail && perm.nextDetailCursor == null;
      final reassembler = hub.EntryDetailReassembler()
        ..applyInlineApprovalItems(
          items: perm.inlineDetail,
          hasMoreDetail: perm.hasMoreDetail,
          nextDetailCursor: perm.nextDetailCursor,
        );
      final detailState = RemoteApprovalDetailState(
        approvalId: event.approvalId,
        hasMoreDetail: perm.hasMoreDetail,
        nextCursor: perm.nextDetailCursor,
        totalDetailBytes: perm.totalDetailBytes,
        inlineDetailItems: perm.inlineDetail,
        isIncomplete: missingCursorFault ||
            (!perm.hasMoreDetail && reassembler.isIncomplete),
      );
      final req = _permissionRequestFromCatalog(
        sessionId: event.sessionId,
        perm: perm,
        parts: reassembler.parts,
      );
      return current.copyWith(
        status: SessionStatus.needsPermission,
        activityState: AgentActivityState.needsPermission,
        pendingPermission: PendingPermission(
          request: req,
          receivedAt: receivedAt,
          branchId: event.branchId,
          approvalId: event.approvalId,
        ),
        remoteCatalog: prevOverlay.withApprovalDetail(detailState),
      );
    }

    if (event.kind == 'cross_session_dispatch' &&
        event.crossSessionDispatch != null) {
      final dispatch = event.crossSessionDispatch!;
      final missingCursorFault =
          dispatch.hasMoreDetail && dispatch.nextDetailCursor == null;
      final detailState = RemoteApprovalDetailState(
        approvalId: event.approvalId,
        hasMoreDetail: dispatch.hasMoreDetail,
        nextCursor: dispatch.nextDetailCursor,
        totalDetailBytes: dispatch.totalDetailBytes,
        isIncomplete: missingCursorFault || !dispatch.promptSlice.isComplete,
      );
      return current.copyWith(
        remoteCatalog: prevOverlay.withApprovalDetail(detailState),
      );
    }

    return current;
  }

  /// Appends a loaded `session.entry.detail.result` page onto an active
  /// remote permission approval's [RemoteApprovalDetailState] and refreshes
  /// `PendingPermission.request` content using [hub.EntryDetailReassembler] so
  /// any byte-range gap or missing cursor is surfaced as incomplete.
  static SessionSnapshot applyApprovalDetailPage(
    SessionSnapshot current, {
    required String approvalId,
    required hub.SessionEntryDetailResult page,
  }) {
    final prevOverlay =
        current.remoteCatalog ?? const RemoteSessionCatalogOverlay();
    final existing = prevOverlay.approvalDetail(approvalId);
    if (existing == null) return current;

    final mergedItems = page.resetToStart
        ? List<hub.DetailPageItem>.unmodifiable(page.items)
        : List<hub.DetailPageItem>.unmodifiable([
            ...existing.inlineDetailItems,
            ...page.items,
          ]);

    final reassembler = hub.EntryDetailReassembler()
      ..applyInlineApprovalItems(
        items: mergedItems,
        hasMoreDetail: page.hasMore,
        nextDetailCursor: page.nextCursor,
      );

    final missingCursorFault = page.hasMore && page.nextCursor == null;
    final incomplete =
        missingCursorFault || (!page.hasMore && reassembler.isIncomplete);

    final nextDetail = existing.copyWith(
      hasMoreDetail: missingCursorFault ? false : page.hasMore,
      nextCursor: page.nextCursor,
      clearNextCursor: page.nextCursor == null,
      inlineDetailItems: mergedItems,
      isLoadingMore: false,
      clearLoadMoreError: true,
      isIncomplete: incomplete,
    );

    var nextPermission = current.pendingPermission;
    if (nextPermission != null && nextPermission.approvalId == approvalId) {
      final extracted = _extractPermissionContentFromParts(reassembler.parts);
      final updatedToolCall = Map<String, Object?>.of(
        nextPermission.request.toolCall,
      );
      if (extracted.content.isNotEmpty) {
        updatedToolCall['content'] = extracted.content
            .map((c) => c.toJson())
            .toList(growable: false);
      }
      if (extracted.rawInput != null) {
        updatedToolCall['rawInput'] = extracted.rawInput;
      }
      nextPermission = PendingPermission(
        approvalId: approvalId,
        receivedAt: nextPermission.receivedAt,
        branchId: nextPermission.branchId,
        request: PermissionRequest(
          sessionId: nextPermission.request.sessionId,
          toolCall: Map<String, Object?>.unmodifiable(updatedToolCall),
          options: nextPermission.request.options,
        ),
      );
    }

    return current.copyWith(
      pendingPermission: nextPermission,
      remoteCatalog: prevOverlay.withApprovalDetail(nextDetail),
    );
  }

  /// Applies an on-demand [hub.SessionDiffsResult] (`session.diffs.read`) onto
  /// [RemoteSessionCatalogOverlay.remoteConsolidatedDiffs].
  static SessionSnapshot applySessionDiffsResult(
    SessionSnapshot current,
    hub.SessionDiffsResult result,
  ) {
    final prevOverlay =
        current.remoteCatalog ?? const RemoteSessionCatalogOverlay();
    final nativeDiffs = <SessionDiffEntry>[
      for (final d in result.diffs)
        SessionDiffEntry(
          id: d.id,
          toolCallId: d.toolCallId,
          path: d.path,
          displayPath: d.displayPath,
          oldText: d.oldText,
          newText: d.newText,
          status: _parseToolStatus(d.status),
          addedLines: d.addedLines,
          removedLines: d.removedLines,
          isDeleted: d.status == 'deleted',
        ),
    ];
    return current.copyWith(
      remoteCatalog: prevOverlay.copyWith(
        remoteConsolidatedDiffs: List<SessionDiffEntry>.unmodifiable(
          nativeDiffs,
        ),
        diffsLoading: false,
        clearDiffsError: true,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Private helpers
  // ---------------------------------------------------------------------------

  static ({String text, bool isIncomplete}) _ingestProseSlice({
    required String entryId,
    required String text,
    required hub.TextByteSlice slice,
    required Map<String, hub.TextSliceReassembler> proseReassemblers,
    required bool forceIncomplete,
  }) {
    if (slice.offsetBytes == 0 &&
        slice.endBytes == slice.totalBytes &&
        slice.isComplete &&
        !proseReassemblers.containsKey(entryId)) {
      return (text: text, isIncomplete: forceIncomplete);
    }
    final reasm = proseReassemblers.putIfAbsent(
      entryId,
      () =>
          hub.TextSliceReassembler(initialExpectedTotalBytes: slice.totalBytes),
    );
    reasm.addSlice(text, slice);
    return (
      text: reasm.buildText(),
      isIncomplete:
          forceIncomplete || reasm.hasIntegrityError || reasm.isIncomplete,
    );
  }

  static TranscriptEntry _landedTraceToNative({
    required String parentEntryId,
    required hub.LandedTraceCatalogEntry trace,
    required Map<String, RemoteCatalogEntryMeta> metaOut,
    String? fallbackAgentId,
  }) {
    final ts = DateTime.tryParse(trace.timestamp)?.toLocal() ?? DateTime.now();
    final key = RemoteSessionCatalogOverlay.metaKey(
      parentEntryId,
      traceEntryId: trace.id,
    );
    switch (trace) {
      case hub.ThoughtLandedTraceCatalogEntry():
        metaOut[key] = (metaOut[key] ?? const RemoteCatalogEntryMeta())
            .copyWith(
              detailParts: trace.details,
              detailTag: trace.detailTag,
              durationMs: trace.durationMs,
            );
        return ThoughtEntry(
          id: trace.id,
          timestamp: ts,
          text: '',
          startedAt: DateTime.tryParse(trace.startedAt)?.toLocal() ?? ts,
          completedAt: trace.completedAt != null
              ? DateTime.tryParse(trace.completedAt!)?.toLocal()
              : null,
          agentId: trace.agentId ?? fallbackAgentId,
          modelId: trace.modelId,
          modelLabel: trace.modelLabel,
        );
      case hub.ToolCallLandedTraceCatalogEntry():
        metaOut[key] = (metaOut[key] ?? const RemoteCatalogEntryMeta())
            .copyWith(
              toolName: trace.toolName,
              portal: trace.portal,
              changedFiles: trace.changedFiles,
              detailParts: trace.details,
              detailTag: trace.detailTag,
              durationMs: trace.durationMs,
            );
        return ToolCallEntry(
          id: trace.id,
          timestamp: ts,
          toolCallId: trace.toolCallId,
          title: trace.title,
          kind: trace.kind.wireName,
          status: _parseToolStatus(trace.status),
          locations: <ToolCallLocation>[
            for (final f in trace.changedFiles) ToolCallLocation(path: f.path),
          ],
          agentId: trace.agentId ?? fallbackAgentId,
        );
    }
  }

  static bool _hasCachedDetailBody(TranscriptEntry entry) => switch (entry) {
    ToolCallEntry() =>
      entry.content.isNotEmpty ||
          entry.rawInput != null ||
          entry.rawOutput != null,
    ThoughtEntry() => entry.text.isNotEmpty,
    LocalShellEntry() => entry.stdout.isNotEmpty || entry.stderr.isNotEmpty,
    _ => false,
  };

  static TranscriptEntry _carryCachedDetailBody(
    TranscriptEntry fresh,
    TranscriptEntry cached,
  ) {
    if (fresh is ToolCallEntry && cached is ToolCallEntry) {
      return ToolCallEntry(
        id: fresh.id,
        timestamp: fresh.timestamp,
        branchId: fresh.branchId,
        subagentId: fresh.subagentId,
        detached: fresh.detached,
        detachedAtEpoch: fresh.detachedAtEpoch,
        toolCallId: fresh.toolCallId,
        title: fresh.title,
        kind: fresh.kind,
        status: fresh.status,
        locations: fresh.locations.isNotEmpty ? fresh.locations : cached.locations,
        content: cached.content,
        rawInput: cached.rawInput,
        rawOutput: cached.rawOutput,
        agentId: fresh.agentId,
        turnMeta: fresh.turnMeta,
      );
    }
    if (fresh is ThoughtEntry && cached is ThoughtEntry) {
      return fresh.copyWith(text: cached.text);
    }
    if (fresh is LocalShellEntry && cached is LocalShellEntry) {
      return fresh.copyWith(stdout: cached.stdout, stderr: cached.stderr);
    }
    return fresh;
  }

  static TranscriptEntry _applyDetailPartsToEntry(
    TranscriptEntry entry,
    List<hub.ReassembledDetailPart> parts,
  ) {
    if (entry is ThoughtEntry) {
      final buf = StringBuffer();
      for (final p in parts) {
        if (p.kind == hub.DetailKind.thought && p.text != null) {
          buf.write(p.text);
        }
      }
      return entry.copyWith(text: buf.toString());
    }

    if (entry is LocalShellEntry) {
      final stdoutBuf = StringBuffer();
      final stderrBuf = StringBuffer();
      for (final p in parts) {
        if (p.kind == hub.DetailKind.shellStdout && p.text != null) {
          stdoutBuf.write(p.text);
        } else if (p.kind == hub.DetailKind.shellStderr && p.text != null) {
          stderrBuf.write(p.text);
        }
      }
      return entry.copyWith(
        stdout: stdoutBuf.toString(),
        stderr: stderrBuf.toString(),
      );
    }

    if (entry is ToolCallEntry) {
      Object? rawInput = entry.rawInput;
      Object? rawOutput;
      final content = <ToolCallContent>[];

      for (final p in parts) {
        switch (p.kind) {
          case hub.DetailKind.toolInput:
            if (p.text != null) {
              rawInput = _tryDecodeJson(p.text!);
            }
          case hub.DetailKind.toolOutput:
            if (p.text != null) {
              if (p.toolOutputOrigin == hub.ToolOutputOrigin.contentText) {
                content.add(ToolCallBlockContent(TextContent(p.text!)));
              } else {
                rawOutput = _tryDecodeJson(p.text!);
              }
            }
          case hub.DetailKind.diff:
            if (p.diffPath != null && p.diffPath!.isNotEmpty) {
              content.add(
                ToolCallDiffContent(
                  path: p.diffPath!,
                  oldText: p.diffOldText,
                  newText: p.diffNewText ?? '',
                ),
              );
            }
          case hub.DetailKind.terminal:
            content.add(
              ToolCallTerminalContent(
                terminalId: p.terminalId ?? 'term',
                command: p.terminalCommand,
                output: p.text ?? '',
                exitCode: p.terminalExitCode,
              ),
            );
          case hub.DetailKind.image:
          case hub.DetailKind.thought:
          case hub.DetailKind.shellStdout:
          case hub.DetailKind.shellStderr:
            break;
        }
      }

      return ToolCallEntry(
        id: entry.id,
        timestamp: entry.timestamp,
        branchId: entry.branchId,
        subagentId: entry.subagentId,
        detached: entry.detached,
        detachedAtEpoch: entry.detachedAtEpoch,
        toolCallId: entry.toolCallId,
        title: entry.title,
        kind: entry.kind,
        status: entry.status,
        locations: entry.locations,
        content: List<ToolCallContent>.unmodifiable(content),
        rawInput: rawInput,
        rawOutput: rawOutput,
        agentId: entry.agentId,
        turnMeta: entry.turnMeta,
      );
    }

    return entry;
  }

  static PermissionRequest _permissionRequestFromCatalog({
    required String sessionId,
    required hub.PaginatedPendingPermissionPayload perm,
    required List<hub.ReassembledDetailPart> parts,
  }) {
    final extracted = _extractPermissionContentFromParts(parts);
    final options = <PermissionOption>[
      for (final raw in perm.options)
        PermissionOption(
          optionId: (raw['optionId'] as String?) ?? '',
          name: (raw['name'] as String?) ?? '',
          kind: (raw['kind'] as String?) ?? 'allow_once',
        ),
    ];
    final locationsJson = <Map<String, Object?>>[
      for (final f in perm.changedFiles) <String, Object?>{'path': f.path},
    ];
    final effectiveRawInput =
        extracted.rawInput ??
        (perm.commandPreview != null && perm.commandPreview!.trim().isNotEmpty
            ? <String, Object?>{'command': perm.commandPreview!.trim()}
            : null);
    final toolCallMap = <String, Object?>{
      if (perm.toolCallId != null) 'toolCallId': perm.toolCallId,
      if (perm.toolName != null) 'name': perm.toolName,
      if (perm.title != null) 'title': perm.title,
      if (perm.kind != null) 'kind': perm.kind,
      if (locationsJson.isNotEmpty) 'locations': locationsJson,
      if (extracted.content.isNotEmpty)
        'content': extracted.content
            .map((c) => c.toJson())
            .toList(growable: false),
      'rawInput': ?effectiveRawInput,
    };
    return PermissionRequest(
      sessionId: sessionId,
      toolCall: Map<String, Object?>.unmodifiable(toolCallMap),
      options: List<PermissionOption>.unmodifiable(options),
    );
  }

  static ({List<ToolCallContent> content, Object? rawInput})
  _extractPermissionContentFromParts(List<hub.ReassembledDetailPart> parts) {
    final content = <ToolCallContent>[];
    Object? rawInput;

    for (final p in parts) {
      switch (p.kind) {
        case hub.DetailKind.toolInput:
          if (p.text != null && p.text!.isNotEmpty) {
            rawInput = _tryDecodeJson(p.text!);
          }
        case hub.DetailKind.toolOutput:
          if (p.text != null && p.text!.isNotEmpty) {
            content.add(ToolCallBlockContent(TextContent(p.text!)));
          }
        case hub.DetailKind.diff:
          if (p.diffPath != null && p.diffPath!.isNotEmpty) {
            content.add(
              ToolCallDiffContent(
                path: p.diffPath!,
                oldText: p.diffOldText,
                newText: p.diffNewText ?? '',
              ),
            );
          }
        case hub.DetailKind.terminal:
          content.add(
            ToolCallTerminalContent(
              terminalId: p.terminalId ?? 'term',
              command: p.terminalCommand,
              output: p.text ?? '',
              exitCode: p.terminalExitCode,
            ),
          );
        case hub.DetailKind.image:
        case hub.DetailKind.thought:
        case hub.DetailKind.shellStdout:
        case hub.DetailKind.shellStderr:
          break;
      }
    }

    return (
      content: List<ToolCallContent>.unmodifiable(content),
      rawInput: rawInput,
    );
  }

  static Object _tryDecodeJson(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        final Object? decoded = jsonDecode(trimmed);
        if (decoded != null) return decoded;
      } catch (_) {
        // Keep raw string when partial/truncated JSON is still loading.
      }
    }
    return raw;
  }

  static List<PromptAttachmentSummary> _parseAttachmentSummaries(
    List<Map<String, Object?>> rawList,
  ) => <PromptAttachmentSummary>[
    for (final m in rawList) PromptAttachmentSummary.fromJson(m),
  ];

  static ToolCallStatus _parseToolStatus(String raw) =>
      switch (raw.trim().toLowerCase()) {
        'pending' => ToolCallStatus.pending,
        'in_progress' || 'inprogress' || 'running' => ToolCallStatus.inProgress,
        'failed' || 'error' || 'cancelled' || 'denied' => ToolCallStatus.failed,
        _ => ToolCallStatus.completed,
      };

  static bool _isRunningToolStatus(String raw) {
    final s = raw.trim().toLowerCase();
    return s == 'pending' || s == 'in_progress' || s == 'running';
  }
}
