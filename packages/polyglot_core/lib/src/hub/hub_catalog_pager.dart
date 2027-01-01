import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../hooks/hook_hmac.dart';
import 'host_turn_meta.dart';
import 'hub_catalog_pager_parts.dart';
import 'hub_catalog_projection_helpers.dart';
import 'hub_catalog_types.dart';

const int _kMaxTrackedEntries = 4096;

/// Source object passed to [CatalogProjectionState.buildEntryDetailPage].
sealed class CatalogDetailSource {
  const CatalogDetailSource();
}

/// Targets a top-level or nested `landedTrace` transcript entry.
final class EntryDetailSource extends CatalogDetailSource {
  const EntryDetailSource({
    required this.rawEntry,
    required this.entryId,
    this.traceEntryId,
  });

  final Map<String, Object?> rawEntry;
  final String entryId;
  final String? traceEntryId;
}

/// Targets an active pending approval (`permission` or `cross_session_dispatch`).
final class ApprovalDetailSource extends CatalogDetailSource {
  const ApprovalDetailSource({required this.rawApproval});

  final Map<String, Object?> rawApproval;
}

final class _TrackedPart {
  const _TrackedPart({
    required this.kind,
    required this.partGeneration,
    required this.lastLen,
    required this.lastSha256,
  });

  final DetailKind kind;
  final String partGeneration;
  final int lastLen;
  final String lastSha256;
}

final class _TrackedEntry {
  const _TrackedEntry({
    required this.detailTag,
    required this.lastContentSha256,
    required this.parts,
    required this.genKinds,
  });

  final String detailTag;
  final String lastContentSha256;
  final List<_TrackedPart> parts;
  final Map<String, DetailKind> genKinds;
}

/// Canonical pure-Dart 256 KiB envelope-inclusive Catalog/Detail projector and
/// paginator (`ADR 0007`), shared identically by Desktop and Mobile hosts.
final class CatalogProjectionState {
  CatalogProjectionState({String? bootId})
    : _bootId = bootId ?? _generateBootId();

  final String _bootId;
  int _liveSeq = 0;
  final Map<String, _TrackedEntry> _tracked = <String, _TrackedEntry>{};

  static String _generateBootId() {
    final rng = Random.secure();
    final buf = StringBuffer();
    for (var i = 0; i < 8; i++) {
      buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  /// Removes cached tracking state for all entries belonging to [sessionId].
  void evictSession(String sessionId) {
    final prefix = '$sessionId/';
    _tracked.removeWhere((k, _) => k.startsWith(prefix));
  }

  String nextLiveToken() {
    _liveSeq++;
    return 'live:$_bootId:$_liveSeq';
  }

  void _enforceTrackerCap() {
    if (_tracked.length >= _kMaxTrackedEntries) {
      final dropCount = _tracked.length ~/ 4;
      final keys = _tracked.keys.take(dropCount).toList(growable: false);
      for (final k in keys) {
        _tracked.remove(k);
      }
    }
  }

  /// Projects a single raw transcript entry JSON map at index [seq] into its
  /// strict [CatalogEntry].
  CatalogEntry projectEntry({
    required String sessionId,
    required Map<String, Object?> rawEntry,
    required int seq,
  }) {
    final type = catalogStr(rawEntry['type']);
    final id = catalogStr(rawEntry['id'], 'entry-$seq');
    final timestamp = catalogStr(
      rawEntry['timestamp'],
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true).toIso8601String(),
    );
    final branchId = catalogOptStr(rawEntry['branchId']);
    final detached = rawEntry['detached'] == true;
    final detachedAtEpoch = catalogOptInt(rawEntry['detachedAtEpoch']);
    final turnMeta = HostTurnMeta.tryFromJson(rawEntry['turnMeta']);

    switch (type) {
      case 'user_prompt':
        final text = catalogStr(rawEntry['text']);
        return UserPromptCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          text: text,
          textSlice: TextByteSlice.fullByteLength(utf8.encode(text).length),
          attachments: sanitizeWireAttachments(rawEntry['attachments']),
          invokedSkillLabel: catalogOptStr(rawEntry['invokedSkillLabel']),
          compatNotice: catalogOptStr(rawEntry['compatNotice']),
          isSteered: rawEntry['isSteered'] == true,
          sourceSessionId: catalogOptStr(rawEntry['sourceSessionId']),
          sourceSessionTitle: catalogOptStr(rawEntry['sourceSessionTitle']),
          delegationDepth: catalogOptInt(rawEntry['delegationDepth']),
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      case 'assistant_message':
        final text = catalogStr(rawEntry['text']);
        final rawTrace = catalogAsMapList(rawEntry['landedTrace']);
        final catalogTrace = <LandedTraceCatalogEntry>[];
        for (var i = 0; i < rawTrace.length; i++) {
          final projected = _projectLandedTraceEntry(
            sessionId: sessionId,
            parentEntryId: id,
            rawTraceEntry: rawTrace[i],
            seq: i,
          );
          if (projected != null) catalogTrace.add(projected);
        }
        return AssistantMessageCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          text: text,
          textSlice: TextByteSlice.fullByteLength(utf8.encode(text).length),
          isStreaming: rawEntry['isStreaming'] == true,
          messageId: catalogOptStr(rawEntry['messageId']),
          agentId: catalogOptStr(rawEntry['agentId']),
          modelId: catalogOptStr(rawEntry['modelId']),
          modelLabel: catalogOptStr(rawEntry['modelLabel']),
          turnUsage: rawEntry['turnUsage'] is Map
              ? catalogAsMap(rawEntry['turnUsage'])
              : null,
          turnDurationMs: catalogOptInt(rawEntry['turnDurationMs']),
          summaryOfBranchId: catalogOptStr(rawEntry['summaryOfBranchId']),
          landedBy: catalogOptStr(rawEntry['landedBy']),
          mergeGroupId: catalogOptStr(rawEntry['mergeGroupId']),
          landedTrace: List<LandedTraceCatalogEntry>.unmodifiable(catalogTrace),
          branchId: branchId,
          subagentId: catalogOptStr(rawEntry['subagentId']),
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      case 'tool_call':
        final key = '$sessionId/$id';
        final status = catalogStr(rawEntry['status'], 'pending');
        final isRunning = isRunningToolStatus(status);
        final rawContent = rawEntry['content'] is List
            ? List<Object?>.from(rawEntry['content']! as List)
            : const <Object?>[];
        final extracted = extractToolCallParts(
          sessionId: sessionId,
          entryId: id,
          traceEntryId: null,
          rawInput: rawEntry['rawInput'],
          rawOutput: rawEntry['rawOutput'],
          rawContent: rawContent,
        );
        final resolved = _resolveTags(key, isRunning, extracted);
        final details = summarizeDetailParts(extracted);
        final changedFiles = extractChangedFilesFromRawContent(rawContent);
        final title = catalogStr(rawEntry['title']);
        final explicitToolName = catalogOptStr(rawEntry['toolName']);
        final toolName =
            (explicitToolName != null && explicitToolName.trim().isNotEmpty)
            ? explicitToolName.trim()
            : extractCanonicalToolName(rawEntry['rawInput'], title);
        final portal = projectSessionPortal(
          toolName: toolName,
          status: status,
          rawInput: rawEntry['rawInput'],
          rawOutput: rawEntry['rawOutput'],
        );
        return ToolCallCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          toolCallId: catalogStr(rawEntry['toolCallId'], id),
          title: title,
          kind: ToolCallKind.fromRaw(catalogOptStr(rawEntry['kind'])),
          status: status,
          durationMs: catalogOptInt(rawEntry['durationMs']),
          changedFiles: changedFiles,
          details: details,
          detailTag: resolved.detailTag,
          agentId: catalogOptStr(rawEntry['agentId']),
          toolName: toolName,
          portal: portal,
          branchId: branchId,
          subagentId: catalogOptStr(rawEntry['subagentId']),
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      case 'thought':
        final key = '$sessionId/$id';
        final startedAt = catalogStr(rawEntry['startedAt'], timestamp);
        final completedAt = catalogOptStr(rawEntry['completedAt']);
        final isRunning = completedAt == null;
        final extracted = extractThoughtParts(catalogStr(rawEntry['text']));
        final resolved = _resolveTags(key, isRunning, extracted);
        return ThoughtCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          startedAt: startedAt,
          completedAt: completedAt,
          durationMs:
              catalogOptInt(rawEntry['durationMs']) ??
              computeDurationMs(startedAt, completedAt),
          details: summarizeDetailParts(extracted),
          detailTag: resolved.detailTag,
          agentId: catalogOptStr(rawEntry['agentId']),
          modelId: catalogOptStr(rawEntry['modelId']),
          modelLabel: catalogOptStr(rawEntry['modelLabel']),
          branchId: branchId,
          subagentId: catalogOptStr(rawEntry['subagentId']),
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      case 'local_shell':
        final key = '$sessionId/$id';
        final isRunning = rawEntry['isRunning'] == true;
        final extracted = extractLocalShellParts(
          catalogStr(rawEntry['stdout']),
          catalogStr(rawEntry['stderr']),
        );
        final resolved = _resolveTags(key, isRunning, extracted);
        return LocalShellCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          command: catalogStr(rawEntry['command']),
          workingDirectory: catalogStr(rawEntry['workingDirectory']),
          exitCode: catalogOptInt(rawEntry['exitCode']),
          isRunning: isRunning,
          durationMs: catalogOptInt(rawEntry['durationMs']),
          sharedWithAgent: rawEntry['sharedWithAgent'] == true,
          contextDelivered: rawEntry['contextDelivered'] == true,
          details: summarizeDetailParts(extracted),
          detailTag: resolved.detailTag,
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
        );
      case 'provider_handoff':
        return ProviderHandoffCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          fromAgentId: catalogStr(rawEntry['fromAgentId']),
          toAgentId: catalogStr(rawEntry['toAgentId']),
          toAgentName: catalogStr(rawEntry['toAgentName']),
          toModelLabel: catalogOptStr(rawEntry['toModelLabel']),
          summaryNote: catalogOptStr(rawEntry['summaryNote']),
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
        );
      case 'compaction':
        final summary = catalogOptStr(rawEntry['summary']);
        return CompactionCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          status: catalogStr(rawEntry['status'], 'completed'),
          trigger: catalogStr(rawEntry['trigger'], 'manual'),
          summary: summary,
          summarySlice: summary == null
              ? null
              : TextByteSlice.fullByteLength(utf8.encode(summary).length),
          tokensBefore: catalogOptInt(rawEntry['tokensBefore']),
          tokensAfter: catalogOptInt(rawEntry['tokensAfter']),
          error: catalogOptStr(rawEntry['error']),
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
        );
      case 'child_completion':
        final summary = catalogOptStr(rawEntry['summary']);
        return ChildCompletionCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          childSessionId: catalogStr(rawEntry['childSessionId']),
          childTitle: catalogOptStr(rawEntry['childTitle']),
          sourceNodeId: catalogStr(rawEntry['sourceNodeId']),
          status: catalogStr(rawEntry['status'], 'completed'),
          summary: summary,
          summarySlice: summary == null
              ? null
              : TextByteSlice.fullByteLength(utf8.encode(summary).length),
          error: catalogOptStr(rawEntry['error']),
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
        );
      default:
        throw CatalogProtocolException(
          CatalogErrorCode.invalidPayload,
          'Unsupported transcript entry type "$type".',
        );
    }
  }

  LandedTraceCatalogEntry? _projectLandedTraceEntry({
    required String sessionId,
    required String parentEntryId,
    required Map<String, Object?> rawTraceEntry,
    required int seq,
  }) {
    final type = catalogStr(rawTraceEntry['type']);
    final id = catalogStr(rawTraceEntry['id'], 'trace-$seq');
    final timestamp = catalogStr(
      rawTraceEntry['timestamp'],
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true).toIso8601String(),
    );
    final branchId = catalogOptStr(rawTraceEntry['branchId']);
    final detached = rawTraceEntry['detached'] == true;
    final detachedAtEpoch = catalogOptInt(rawTraceEntry['detachedAtEpoch']);

    if (type == 'thought') {
      final key = '$sessionId/$parentEntryId/$id';
      final startedAt = catalogStr(rawTraceEntry['startedAt'], timestamp);
      final completedAt = catalogOptStr(rawTraceEntry['completedAt']);
      final extracted = extractThoughtParts(catalogStr(rawTraceEntry['text']));
      final resolved = _resolveTags(key, false, extracted);
      return ThoughtLandedTraceCatalogEntry(
        id: id,
        seq: seq,
        timestamp: timestamp,
        startedAt: startedAt,
        completedAt: completedAt,
        durationMs:
            catalogOptInt(rawTraceEntry['durationMs']) ??
            computeDurationMs(startedAt, completedAt),
        details: summarizeDetailParts(extracted),
        detailTag: resolved.detailTag,
        agentId: catalogOptStr(rawTraceEntry['agentId']),
        modelId: catalogOptStr(rawTraceEntry['modelId']),
        modelLabel: catalogOptStr(rawTraceEntry['modelLabel']),
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      );
    }
    if (type == 'tool_call') {
      final key = '$sessionId/$parentEntryId/$id';
      final status = catalogStr(rawTraceEntry['status'], 'completed');
      final rawContent = rawTraceEntry['content'] is List
          ? List<Object?>.from(rawTraceEntry['content']! as List)
          : const <Object?>[];
      final extracted = extractToolCallParts(
        sessionId: sessionId,
        entryId: parentEntryId,
        traceEntryId: id,
        rawInput: rawTraceEntry['rawInput'],
        rawOutput: rawTraceEntry['rawOutput'],
        rawContent: rawContent,
      );
      final resolved = _resolveTags(key, false, extracted);
      final title = catalogStr(rawTraceEntry['title']);
      final explicitToolName = catalogOptStr(rawTraceEntry['toolName']);
      final toolName =
          (explicitToolName != null && explicitToolName.trim().isNotEmpty)
          ? explicitToolName.trim()
          : extractCanonicalToolName(rawTraceEntry['rawInput'], title);
      final portal = projectSessionPortal(
        toolName: toolName,
        status: status,
        rawInput: rawTraceEntry['rawInput'],
        rawOutput: rawTraceEntry['rawOutput'],
      );
      return ToolCallLandedTraceCatalogEntry(
        id: id,
        seq: seq,
        timestamp: timestamp,
        toolCallId: catalogStr(rawTraceEntry['toolCallId'], id),
        title: title,
        kind: ToolCallKind.fromRaw(catalogOptStr(rawTraceEntry['kind'])),
        status: status,
        durationMs: catalogOptInt(rawTraceEntry['durationMs']),
        changedFiles: extractChangedFilesFromRawContent(rawContent),
        details: summarizeDetailParts(extracted),
        detailTag: resolved.detailTag,
        agentId: catalogOptStr(rawTraceEntry['agentId']),
        toolName: toolName,
        portal: portal,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      );
    }
    return null;
  }

  ({String detailTag, List<String> partGenerations}) _resolveTags(
    String key,
    bool isRunning,
    List<RawDetailPart> parts,
  ) {
    if (parts.isEmpty) {
      if (!isRunning) {
        _tracked.remove(key);
        return (detailTag: 'empty', partGenerations: const <String>[]);
      }
      final prev = _tracked[key];
      if (prev != null &&
          prev.lastContentSha256 == 'empty' &&
          prev.parts.isEmpty) {
        return (detailTag: prev.detailTag, partGenerations: const <String>[]);
      }
      final tag = nextLiveToken();
      _enforceTrackerCap();
      _tracked[key] = _TrackedEntry(
        detailTag: tag,
        lastContentSha256: 'empty',
        parts: const <_TrackedPart>[],
        genKinds: const <String, DetailKind>{},
      );
      return (detailTag: tag, partGenerations: const <String>[]);
    }

    final wholeHasher = StreamingSha256();
    final partHashes = <String>[];
    for (final p in parts) {
      final h = p.contentSha256();
      wholeHasher.updateUtf8(p.kind.wireName);
      wholeHasher.update(const <int>[0x3A]); // ':'
      wholeHasher.updateUtf8(h);
      wholeHasher.update(const <int>[0x0A]); // '\n'
      partHashes.add(h);
    }
    final wholeSha = wholeHasher.finalizeHex();

    if (!isRunning) {
      final detailTag = 'sha256:${wholeSha.substring(0, 16)}';
      final gens = partHashes
          .map((h) => 'sha256:${h.substring(0, 16)}')
          .toList(growable: false);
      _tracked.remove(key);
      return (detailTag: detailTag, partGenerations: gens);
    }

    final prevEntry = _tracked[key];
    final nextParts = <_TrackedPart>[];
    final gens = <String>[];

    for (var idx = 0; idx < parts.length; idx++) {
      final part = parts[idx];
      final curLen = part.linearByteLen();
      final curSha = partHashes[idx];
      final prevPart =
          (prevEntry != null &&
                  idx < prevEntry.parts.length &&
                  prevEntry.parts[idx].kind == part.kind)
              ? prevEntry.parts[idx]
              : null;

      String partGen;
      if (prevPart != null) {
        final unchanged =
            curLen == prevPart.lastLen && curSha == prevPart.lastSha256;
        final prefixExtended =
            curLen > prevPart.lastLen &&
            part.prefixSha256Matches(prevPart.lastLen, prevPart.lastSha256);
        if (unchanged || prefixExtended) {
          partGen = prevPart.partGeneration;
        } else {
          partGen = nextLiveToken();
        }
      } else {
        partGen = nextLiveToken();
      }

      gens.add(partGen);
      nextParts.add(
        _TrackedPart(
          kind: part.kind,
          partGeneration: partGen,
          lastLen: curLen,
          lastSha256: curSha,
        ),
      );
    }

    final detailTag =
        (prevEntry != null && prevEntry.lastContentSha256 == wholeSha)
        ? prevEntry.detailTag
        : nextLiveToken();

    final genKinds = Map<String, DetailKind>.of(
      prevEntry?.genKinds ?? const <String, DetailKind>{},
    );
    if (genKinds.length > 64) {
      genKinds.clear();
    }
    for (var i = 0; i < parts.length; i++) {
      genKinds[gens[i]] = parts[i].kind;
    }

    _enforceTrackerCap();
    _tracked[key] = _TrackedEntry(
      detailTag: detailTag,
      lastContentSha256: wholeSha,
      parts: nextParts,
      genKinds: genKinds,
    );
    return (detailTag: detailTag, partGenerations: gens);
  }

  /// Builds a strict `<= 256 KiB` outer-envelope [CatalogSessionSnapshot] from
  /// a raw host snapshot map (`ADR 0007 §4.3, §4.4`).
  ///
  /// When serving a cold-restored session from a bounded tail window rather
  /// than all entries, pass [windowBaseSeq] and [totalEntryCountOverride] so
  /// sequence numbers, `totalEntryCount`, `hasMoreBefore`, and
  /// `nextBeforeCursor` stay exact without loading the full session.
  CatalogSessionSnapshot buildCatalogSnapshot({
    required Map<String, Object?> rawSnapshot,
    required HubEnvelopeShell shell,
    required int wireSeq,
    List<String>? pendingApprovalIds,
    int windowBaseSeq = 0,
    int? totalEntryCountOverride,
  }) {
    final header = catalogAsMap(rawSnapshot['header']);
    final sessionId = catalogStr(header['id']);
    final rawEntries = catalogAsMapList(rawSnapshot['entries']);
    final total = totalEntryCountOverride ?? (windowBaseSeq + rawEntries.length);
    final touchedFiles = aggregateTouchedFilesFromRawEntries(rawEntries);

    final effectivePendingIds =
        pendingApprovalIds ??
        catalogAsMapList(rawSnapshot['pendingApprovals'])
            .map((a) => catalogStr(a['approvalId']))
            .where((id) => id.isNotEmpty)
            .toList(growable: false);

    final rawQueued = catalogAsMapList(rawSnapshot['queuedPrompts'])
        .map(projectWireQueuedPrompt)
        .toList(growable: false);
    final rawSteer = catalogAsMapList(rawSnapshot['steerBuffer'])
        .map(projectWireQueuedPrompt)
        .toList(growable: false);

    final deletedPaths = rawSnapshot['deletedFilePaths'] is List
        ? (rawSnapshot['deletedFilePaths']! as List)
              .whereType<String>()
              .toList(growable: false)
        : const <String>[];

    final boundedSubagents = boundCatalogSubagents(
      catalogAsMapList(rawSnapshot['subagents'])
          .map(SubagentRecord.fromJson)
          .toList(growable: false),
    );

    var base = CatalogSessionSnapshot(
      header: header,
      seq: wireSeq,
      acpSessionId: catalogOptStr(rawSnapshot['acpSessionId']),
      providerSessions: rawSnapshot['providerSessions'] is Map
          ? catalogAsMap(rawSnapshot['providerSessions'])
          : (rawSnapshot['providerAffinities'] is Map
                ? catalogAsMap(rawSnapshot['providerAffinities'])
                : const <String, Object?>{}),
      mainlineEpoch: catalogOptInt(rawSnapshot['mainlineEpoch']) ?? 0,
      sideBranches: catalogAsMapList(rawSnapshot['sideBranches']),
      branchHandles: catalogAsMapList(rawSnapshot['branchHandles']),
      subagents: boundedSubagents,
      entries: const <CatalogEntry>[],
      totalEntryCount: total,
      hasMoreBefore: total > 0,
      nextBeforeCursor: total > 0
          ? CatalogPageCursor(entrySeq: total, textEndByte: null)
          : null,
      pendingApprovalIds: List<String>.unmodifiable(effectivePendingIds),
      bypassPermissions: rawSnapshot['bypassPermissions'] == true,
      configOptions: catalogAsMapList(rawSnapshot['configOptions']),
      availableCommands: catalogAsMapList(rawSnapshot['availableCommands']),
      plan: catalogAsMapList(rawSnapshot['plan']),
      activeGoal: rawSnapshot['activeGoal'] is Map
          ? catalogAsMap(rawSnapshot['activeGoal'])
          : (rawSnapshot['goal'] is Map ? catalogAsMap(rawSnapshot['goal']) : null),
      usage: rawSnapshot['usage'] is Map ? catalogAsMap(rawSnapshot['usage']) : null,
      lastStopReason: catalogOptStr(rawSnapshot['lastStopReason']),
      error: rawSnapshot['error'] is Map ? catalogAsMap(rawSnapshot['error']) : null,
      recoveryNotice: catalogOptStr(rawSnapshot['recoveryNotice']),
      deletedFilePaths: deletedPaths,
      queuedPrompts: rawQueued,
      isQueuePaused: rawSnapshot['isQueuePaused'] == true,
      queuePauseReason: catalogOptStr(rawSnapshot['queuePauseReason']),
      steerPhase: catalogOptStr(rawSnapshot['steerPhase']),
      steerBuffer: rawSteer,
      backgroundTasks: catalogAsMapList(rawSnapshot['backgroundTasks']),
      touchedFiles: touchedFiles,
    );

    // Adaptively halve `subagents` if metadata alone breaches the 256 KiB wire
    // budget, mirroring `acpd-core`'s snapshot budget clamp.
    var baseBytes = shell.encodedByteLength(base.toJson());
    while (baseBytes > kMaxWirePageBytes && base.subagents.isNotEmpty) {
      final nextCap = base.subagents.length ~/ 2;
      base = base.copyWith(
        subagents: boundCatalogSubagents(base.subagents, maxCount: nextCap),
      );
      baseBytes = shell.encodedByteLength(base.toJson());
    }
    if (baseBytes > kMaxWirePageBytes) {
      throw const CatalogProtocolException(
        CatalogErrorCode.payloadTooLarge,
        'Snapshot metadata alone exceeds 256 KiB.',
      );
    }

    if (total == 0) {
      return base.copyWith(
        entries: const <CatalogEntry>[],
        hasMoreBefore: false,
        clearNextBeforeCursor: true,
      );
    }

    if (kMaxWirePageBytes - baseBytes < kSnapshotMinEntriesBudgetBytes) {
      return base;
    }

    final packed = _packCatalogEntriesReverseWindow(
      sessionId: sessionId,
      totalEntryCount: total,
      windowBaseSeq: windowBaseSeq,
      windowEntries: rawEntries,
      beforeCursor: null,
      maxEntries: kDefaultCatalogPageMaxEntries,
      measure: (candEntries, candHasMore, candCursor) {
        final probe = base.copyWith(
          entries: candEntries,
          hasMoreBefore: candHasMore,
          nextBeforeCursor: candCursor,
          clearNextBeforeCursor: candCursor == null,
        );
        return shell.encodedByteLength(probe.toJson());
      },
    );

    return base.copyWith(
      entries: packed.entries,
      hasMoreBefore: packed.hasMoreBefore,
      nextBeforeCursor: packed.nextBeforeCursor,
      clearNextBeforeCursor: packed.nextBeforeCursor == null,
    );
  }

  /// Builds a strict `<= 256 KiB` outer-envelope [SessionEntriesPageResult]
  /// operating strictly on a bounded entry window
  /// `[windowBaseSeq .. windowBaseSeq + windowEntries.length)` without cloning
  /// the entire session history (`ADR 0007 §4.3`).
  SessionEntriesPageResult buildCatalogEntriesPageFromWindow({
    required String sessionId,
    required int totalEntryCount,
    required int windowBaseSeq,
    required List<Map<String, Object?>> windowEntries,
    required CatalogPageCursor? beforeCursor,
    required int? maxEntries,
    required HubEnvelopeShell shell,
  }) {
    final limit = (maxEntries ?? kDefaultCatalogPageMaxEntries).clamp(
      1,
      kHardCatalogPageMaxEntries,
    );

    if (beforeCursor != null) {
      if (beforeCursor.textEndByte == null) {
        if (beforeCursor.entrySeq < 0 ||
            beforeCursor.entrySeq > totalEntryCount) {
          throw const CatalogProtocolException(
            CatalogErrorCode.invalidCursor,
            'beforeCursor.entrySeq out of range.',
          );
        }
      } else {
        final localIdx = beforeCursor.entrySeq - windowBaseSeq;
        if (localIdx < 0 || localIdx >= windowEntries.length) {
          throw const CatalogProtocolException(
            CatalogErrorCode.invalidCursor,
            'beforeCursor.entrySeq outside window.',
          );
        }
        final prose = rawEntrySliceableProse(windowEntries[localIdx]);
        if (prose == null) {
          throw const CatalogProtocolException(
            CatalogErrorCode.invalidCursor,
            'beforeCursor.textEndByte targets non-prose entry.',
          );
        }
        final bytes = Uint8List.fromList(utf8.encode(prose));
        final end = beforeCursor.textEndByte!;
        if (end <= 0 ||
            end > bytes.length ||
            !isUtf8CharBoundary(bytes, end)) {
          throw const CatalogProtocolException(
            CatalogErrorCode.invalidCursor,
            'beforeCursor.textEndByte is not a valid UTF-8 scalar boundary.',
          );
        }
      }
    }

    final packed = _packCatalogEntriesReverseWindow(
      sessionId: sessionId,
      totalEntryCount: totalEntryCount,
      windowBaseSeq: windowBaseSeq,
      windowEntries: windowEntries,
      beforeCursor: beforeCursor,
      maxEntries: limit,
      measure: (candEntries, candHasMore, candCursor) {
        final probe = SessionEntriesPageResult(
          sessionId: sessionId,
          entries: candEntries,
          totalEntryCount: totalEntryCount,
          hasMoreBefore: candHasMore,
          nextBeforeCursor: candCursor,
        );
        return shell.encodedByteLength(probe.toJson());
      },
    );

    return SessionEntriesPageResult(
      sessionId: sessionId,
      entries: packed.entries,
      totalEntryCount: totalEntryCount,
      hasMoreBefore: packed.hasMoreBefore,
      nextBeforeCursor: packed.nextBeforeCursor,
    );
  }

  ({
    List<CatalogEntry> entries,
    bool hasMoreBefore,
    CatalogPageCursor? nextBeforeCursor,
  })
  _packCatalogEntriesReverseWindow({
    required String sessionId,
    required int totalEntryCount,
    required int windowBaseSeq,
    required List<Map<String, Object?>> windowEntries,
    required CatalogPageCursor? beforeCursor,
    required int maxEntries,
    required int Function(
      List<CatalogEntry> entries,
      bool hasMoreBefore,
      CatalogPageCursor? nextCursor,
    )
    measure,
  }) {
    if (totalEntryCount == 0 || windowEntries.isEmpty) {
      return (
        entries: const <CatalogEntry>[],
        hasMoreBefore: false,
        nextBeforeCursor: null,
      );
    }

    if (beforeCursor != null && beforeCursor.textEndByte != null) {
      final localIdx = beforeCursor.entrySeq - windowBaseSeq;
      if (localIdx < 0 || localIdx >= windowEntries.length) {
        throw const CatalogProtocolException(
          CatalogErrorCode.invalidCursor,
          'Sliced prose continuation cursor outside window.',
        );
      }
      final fullProj = projectEntry(
        sessionId: sessionId,
        rawEntry: windowEntries[localIdx],
        seq: beforeCursor.entrySeq,
      );
      final sliced = sliceCatalogEntryBackward(
        fullProj,
        beforeCursor.textEndByte!,
        (cand, nextCur) =>
            measure(<CatalogEntry>[cand], nextCur != null, nextCur) <=
            kMaxWirePageBytes,
      );
      return (
        entries: <CatalogEntry>[sliced.entry],
        hasMoreBefore: sliced.nextCursor != null,
        nextBeforeCursor: sliced.nextCursor,
      );
    }

    final startExclusiveGlobal = beforeCursor == null
        ? totalEntryCount
        : (beforeCursor.entrySeq > totalEntryCount
              ? totalEntryCount
              : beforeCursor.entrySeq);
    if (startExclusiveGlobal <= 0) {
      return (
        entries: const <CatalogEntry>[],
        hasMoreBefore: false,
        nextBeforeCursor: null,
      );
    }

    var localIdx = startExclusiveGlobal - windowBaseSeq;
    if (localIdx > windowEntries.length) localIdx = windowEntries.length;
    if (localIdx <= 0) {
      final nextCur = windowBaseSeq > 0
          ? CatalogPageCursor(entrySeq: windowBaseSeq, textEndByte: null)
          : null;
      return (
        entries: const <CatalogEntry>[],
        hasMoreBefore: nextCur != null,
        nextBeforeCursor: nextCur,
      );
    }

    final packedRev = <CatalogEntry>[];
    while (localIdx > 0 && packedRev.length < maxEntries) {
      localIdx--;
      final globalSeq = windowBaseSeq + localIdx;
      final candidate = projectEntry(
        sessionId: sessionId,
        rawEntry: windowEntries[localIdx],
        seq: globalSeq,
      );
      final trial = <CatalogEntry>[candidate, ...packedRev.reversed];
      final nextCurIfStop = globalSeq > 0
          ? CatalogPageCursor(entrySeq: globalSeq, textEndByte: null)
          : null;
      final bytes = measure(trial, nextCurIfStop != null, nextCurIfStop);
      if (bytes <= kMaxWirePageBytes) {
        packedRev.add(candidate);
        continue;
      }

      if (packedRev.isNotEmpty) {
        final chronological = packedRev.reversed.toList(growable: false);
        return (
          entries: chronological,
          hasMoreBefore: true,
          nextBeforeCursor: CatalogPageCursor(
            entrySeq: globalSeq + 1,
            textEndByte: null,
          ),
        );
      }

      final fullProseBytes = catalogEntryProseByteLen(candidate);
      if (fullProseBytes != null) {
        final sliced = sliceCatalogEntryBackward(
          candidate,
          fullProseBytes,
          (cand, nextCur) =>
              measure(<CatalogEntry>[cand], nextCur != null, nextCur) <=
              kMaxWirePageBytes,
        );
        return (
          entries: <CatalogEntry>[sliced.entry],
          hasMoreBefore: sliced.nextCursor != null,
          nextBeforeCursor: sliced.nextCursor,
        );
      }

      throw const CatalogProtocolException(
        CatalogErrorCode.payloadTooLarge,
        'Single non-prose catalog entry exceeds 256 KiB.',
      );
    }

    final chronological = packedRev.reversed.toList(growable: false);
    final remainingGlobal = windowBaseSeq + localIdx;
    final nextCur = remainingGlobal > 0
        ? CatalogPageCursor(entrySeq: remainingGlobal, textEndByte: null)
        : null;
    return (
      entries: chronological,
      hasMoreBefore: nextCur != null,
      nextBeforeCursor: nextCur,
    );
  }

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
    late final List<RawDetailPart> parts;

    switch (source) {
      case EntryDetailSource(:final rawEntry, :final entryId, :final traceEntryId):
        trackerKey = traceEntryId == null
            ? '$sessionId/$entryId'
            : '$sessionId/$entryId/$traceEntryId';
        final type = catalogStr(rawEntry['type']);
        if (type == 'tool_call') {
          isRunning =
              traceEntryId == null &&
              isRunningToolStatus(catalogStr(rawEntry['status'], 'pending'));
          final rawContent = rawEntry['content'] is List
              ? List<Object?>.from(rawEntry['content']! as List)
              : const <Object?>[];
          parts = extractToolCallParts(
            sessionId: sessionId,
            entryId: entryId,
            traceEntryId: traceEntryId,
            rawInput: rawEntry['rawInput'],
            rawOutput: rawEntry['rawOutput'],
            rawContent: rawContent,
          );
        } else if (type == 'thought') {
          isRunning =
              traceEntryId == null &&
              catalogOptStr(rawEntry['completedAt']) == null;
          parts = extractThoughtParts(catalogStr(rawEntry['text']));
        } else if (type == 'local_shell') {
          isRunning = rawEntry['isRunning'] == true;
          parts = extractLocalShellParts(
            catalogStr(rawEntry['stdout']),
            catalogStr(rawEntry['stderr']),
          );
        } else {
          isRunning = false;
          parts = const <RawDetailPart>[];
        }
      case ApprovalDetailSource(:final rawApproval):
        final approvalId = catalogStr(rawApproval['approvalId']);
        trackerKey = '$sessionId/approval/$approvalId';
        isRunning = false;
        parts = extractApprovalParts(sessionId, rawApproval);
    }

    final prevGenKinds = Map<String, DetailKind>.of(
      _tracked[trackerKey]?.genKinds ?? const <String, DetailKind>{},
    );
    final resolved = _resolveTags(trackerKey, isRunning, parts);

    final filteredParts = <({RawDetailPart part, String gen})>[];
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

    final packed = packDetailPartsIntoBudget(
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
    final approvalId = catalogStr(rawApproval['approvalId']);
    final nodeId = catalogOptStr(rawApproval['nodeId']);
    final sessionId = catalogStr(rawApproval['sessionId']);
    final branchId = catalogOptStr(rawApproval['branchId']);
    final kind = catalogStr(rawApproval['kind']);
    final receivedAt = catalogStr(
      rawApproval['receivedAt'],
      DateTime.now().toUtc().toIso8601String(),
    );
    final expiresAt = catalogOptStr(rawApproval['expiresAt']);

    if (kind == 'question') {
      final rawQuestion = rawApproval['question'];
      if (rawQuestion is! Map) {
        throw const CatalogProtocolException(
          CatalogErrorCode.invalidPayload,
          'Question approval missing "question" object.',
        );
      }
      final qMap = catalogAsMap(rawQuestion);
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
      final perm = catalogAsMap(rawPerm);
      final parts = extractPermissionParts(sessionId, approvalId, perm);
      final trackerKey = '$sessionId/approval/$approvalId';
      final resolved = _resolveTags(trackerKey, false, parts);
      final details = summarizeDetailParts(parts);
      final totalDetailBytes = details.fold<int>(0, (s, d) => s + d.byteSize);
      final rawToolCall = catalogAsMap(perm['toolCall']);
      final rawContent = rawToolCall['content'] is List
          ? List<Object?>.from(rawToolCall['content']! as List)
          : const <Object?>[];
      final changedFiles = extractChangedFilesFromRawContent(rawContent);
      final options = catalogAsMapList(perm['options']);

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
          toolCallId: catalogOptStr(perm['toolCallId']),
          toolName: catalogOptStr(perm['toolName']),
          title: catalogOptStr(perm['title']),
          kind: catalogOptStr(perm['kind']),
          commandPreview: catalogOptStr(perm['commandPreview']),
          options: options,
          changedFiles: changedFiles,
          details: details,
          inlineDetail: inlineDetail,
          hasMoreDetail: hasMore,
          nextDetailCursor: nextCur,
          totalDetailBytes: totalDetailBytes,
        ),
      );

      final pairs = <({RawDetailPart part, String gen})>[
        for (var i = 0; i < parts.length; i++)
          (part: parts[i], gen: resolved.partGenerations[i]),
      ];
      final packed = packDetailPartsIntoBudget(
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
      final dispatch = catalogAsMap(rawDispatch);
      final fullPrompt = catalogStr(dispatch['prompt']);
      final fullBytes = Uint8List.fromList(utf8.encode(fullPrompt));
      final parts = extractCrossSessionDispatchParts(dispatch);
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
          id: catalogStr(dispatch['id'], approvalId),
          callerSessionId: catalogOptStr(dispatch['callerSessionId']),
          callerSessionTitle: catalogOptStr(dispatch['callerSessionTitle']),
          targetSessionId: catalogOptStr(dispatch['targetSessionId']),
          targetSessionTitle: catalogStr(dispatch['targetSessionTitle']),
          targetWorkspacePath: catalogOptStr(dispatch['targetWorkspacePath']),
          targetProjectName: catalogOptStr(dispatch['targetProjectName']),
          prompt: promptChunk,
          promptSlice: slice,
          delegationChain: delegationChain,
          delegationDepth: (catalogOptInt(dispatch['delegationDepth']) ?? 1)
              .clamp(1, 1000),
          maxDelegationDepth:
              (catalogOptInt(dispatch['maxDelegationDepth']) ?? 1).clamp(
                1,
                1000,
              ),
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
      final kind = catalogStr(op['op']);
      switch (kind) {
        case 'entry_append':
          final rawEntry = catalogAsMap(op['entry']);
          final eid = catalogStr(rawEntry['id']);
          final seq =
              lookupEntry(eid)?.seq ?? (catalogOptInt(rawEntry['seq']) ?? 0);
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
          final eid = catalogStr(op['entryId']);
          final rawEntry = catalogAsMap(op['entry']);
          final seq =
              lookupEntry(eid)?.seq ?? (catalogOptInt(rawEntry['seq']) ?? 0);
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
          final eid = catalogStr(op['entryId']);
          final field = catalogStr(op['field'], 'text');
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
              'delta': catalogStr(op['delta']),
              if (op['isStreaming'] is bool) 'isStreaming': op['isStreaming'],
            });
          }
        case 'entry_finalize':
          final eid = catalogStr(op['entryId']);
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
          final eid = catalogStr(op['entryId']);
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
            'toolCallId': catalogStr(op['toolCallId'], eid),
            if (op['title'] is String) 'title': op['title'],
            if (op['kind'] is String)
              'kind': ToolCallKind.fromRaw(op['kind'] as String).wireName,
            if (op['status'] is String) 'status': op['status'],
            'detailTag': nextLiveToken(),
          });
        case 'title_update':
          projectedOps.add(<String, Object?>{
            'op': 'session_meta_update',
            'title': catalogStr(op['title']),
          });
        case 'queue_replace':
          projectedOps.add(<String, Object?>{
            'op': 'queue_replace',
            'queuedPrompts': catalogAsMapList(op['queuedPrompts'])
                .map(projectWireQueuedPrompt)
                .toList(growable: false),
            'isPaused': op['isPaused'] == true,
            if (op['pauseReason'] is String) 'pauseReason': op['pauseReason'],
          });
        case 'steer_state_update':
          projectedOps.add(<String, Object?>{
            'op': 'steer_state_update',
            'phase': catalogStr(op['phase'], 'idle'),
            'bufferedPrompts': catalogAsMapList(op['bufferedPrompts'])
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
            catalogAsMapList(op['subagents'])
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
      expandOversizedDeltaOp(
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
