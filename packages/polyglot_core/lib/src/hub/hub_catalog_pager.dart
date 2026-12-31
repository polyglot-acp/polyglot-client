import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../hooks/hook_hmac.dart';
import 'host_turn_meta.dart';
import 'hub_catalog_projection_helpers.dart';
import 'hub_catalog_types.dart';

part 'hub_catalog_pager_detail.dart';
part 'hub_catalog_pager_parts.dart';

const int _kMaxTrackedEntries = 4096;

Map<String, Object?> _asMap(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) return raw.map((k, v) => MapEntry(k.toString(), v));
  return const <String, Object?>{};
}

List<Map<String, Object?>> _asMapList(Object? raw) {
  if (raw is! List) return const <Map<String, Object?>>[];
  final out = <Map<String, Object?>>[];
  for (final item in raw) {
    if (item is Map) out.add(_asMap(item));
  }
  return out;
}

String _str(Object? raw, [String fallback = '']) =>
    raw is String ? raw : fallback;

String? _optStr(Object? raw) => raw is String ? raw : null;

int? _optInt(Object? raw) =>
    raw is int ? raw : (raw is num ? raw.toInt() : null);

bool _isRunningToolStatus(String status) {
  final s = status.trim().toLowerCase();
  return s == 'pending' || s == 'in_progress';
}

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
    final type = _str(rawEntry['type']);
    final id = _str(rawEntry['id'], 'entry-$seq');
    final timestamp = _str(
      rawEntry['timestamp'],
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true).toIso8601String(),
    );
    final branchId = _optStr(rawEntry['branchId']);
    final detached = rawEntry['detached'] == true;
    final detachedAtEpoch = _optInt(rawEntry['detachedAtEpoch']);
    final turnMeta = HostTurnMeta.tryFromJson(rawEntry['turnMeta']);

    switch (type) {
      case 'user_prompt':
        final text = _str(rawEntry['text']);
        return UserPromptCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          text: text,
          textSlice: TextByteSlice.fullByteLength(utf8.encode(text).length),
          attachments: sanitizeWireAttachments(rawEntry['attachments']),
          invokedSkillLabel: _optStr(rawEntry['invokedSkillLabel']),
          compatNotice: _optStr(rawEntry['compatNotice']),
          isSteered: rawEntry['isSteered'] == true,
          sourceSessionId: _optStr(rawEntry['sourceSessionId']),
          sourceSessionTitle: _optStr(rawEntry['sourceSessionTitle']),
          delegationDepth: _optInt(rawEntry['delegationDepth']),
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      case 'assistant_message':
        final text = _str(rawEntry['text']);
        final rawTrace = _asMapList(rawEntry['landedTrace']);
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
          messageId: _optStr(rawEntry['messageId']),
          agentId: _optStr(rawEntry['agentId']),
          modelId: _optStr(rawEntry['modelId']),
          modelLabel: _optStr(rawEntry['modelLabel']),
          turnUsage: rawEntry['turnUsage'] is Map
              ? _asMap(rawEntry['turnUsage'])
              : null,
          turnDurationMs: _optInt(rawEntry['turnDurationMs']),
          summaryOfBranchId: _optStr(rawEntry['summaryOfBranchId']),
          landedBy: _optStr(rawEntry['landedBy']),
          mergeGroupId: _optStr(rawEntry['mergeGroupId']),
          landedTrace: List<LandedTraceCatalogEntry>.unmodifiable(catalogTrace),
          branchId: branchId,
          subagentId: _optStr(rawEntry['subagentId']),
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      case 'tool_call':
        final key = '$sessionId/$id';
        final status = _str(rawEntry['status'], 'pending');
        final isRunning = _isRunningToolStatus(status);
        final rawContent = rawEntry['content'] is List
            ? List<Object?>.from(rawEntry['content']! as List)
            : const <Object?>[];
        final extracted = _extractToolCallParts(
          sessionId: sessionId,
          entryId: id,
          traceEntryId: null,
          rawInput: rawEntry['rawInput'],
          rawOutput: rawEntry['rawOutput'],
          rawContent: rawContent,
        );
        final resolved = _resolveTags(key, isRunning, extracted);
        final details = _summarizeParts(extracted);
        final changedFiles = extractChangedFilesFromRawContent(rawContent);
        final title = _str(rawEntry['title']);
        final explicitToolName = _optStr(rawEntry['toolName']);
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
          toolCallId: _str(rawEntry['toolCallId'], id),
          title: title,
          kind: ToolCallKind.fromRaw(_optStr(rawEntry['kind'])),
          status: status,
          durationMs: _optInt(rawEntry['durationMs']),
          changedFiles: changedFiles,
          details: details,
          detailTag: resolved.detailTag,
          agentId: _optStr(rawEntry['agentId']),
          toolName: toolName,
          portal: portal,
          branchId: branchId,
          subagentId: _optStr(rawEntry['subagentId']),
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      case 'thought':
        final key = '$sessionId/$id';
        final startedAt = _str(rawEntry['startedAt'], timestamp);
        final completedAt = _optStr(rawEntry['completedAt']);
        final isRunning = completedAt == null;
        final extracted = _extractThoughtParts(_str(rawEntry['text']));
        final resolved = _resolveTags(key, isRunning, extracted);
        return ThoughtCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          startedAt: startedAt,
          completedAt: completedAt,
          durationMs:
              _optInt(rawEntry['durationMs']) ??
              computeDurationMs(startedAt, completedAt),
          details: _summarizeParts(extracted),
          detailTag: resolved.detailTag,
          agentId: _optStr(rawEntry['agentId']),
          modelId: _optStr(rawEntry['modelId']),
          modelLabel: _optStr(rawEntry['modelLabel']),
          branchId: branchId,
          subagentId: _optStr(rawEntry['subagentId']),
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      case 'local_shell':
        final key = '$sessionId/$id';
        final isRunning = rawEntry['isRunning'] == true;
        final extracted = _extractLocalShellParts(
          _str(rawEntry['stdout']),
          _str(rawEntry['stderr']),
        );
        final resolved = _resolveTags(key, isRunning, extracted);
        return LocalShellCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          command: _str(rawEntry['command']),
          workingDirectory: _str(rawEntry['workingDirectory']),
          exitCode: _optInt(rawEntry['exitCode']),
          isRunning: isRunning,
          durationMs: _optInt(rawEntry['durationMs']),
          sharedWithAgent: rawEntry['sharedWithAgent'] == true,
          contextDelivered: rawEntry['contextDelivered'] == true,
          details: _summarizeParts(extracted),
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
          fromAgentId: _str(rawEntry['fromAgentId']),
          toAgentId: _str(rawEntry['toAgentId']),
          toAgentName: _str(rawEntry['toAgentName']),
          toModelLabel: _optStr(rawEntry['toModelLabel']),
          summaryNote: _optStr(rawEntry['summaryNote']),
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
        );
      case 'compaction':
        final summary = _optStr(rawEntry['summary']);
        return CompactionCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          status: _str(rawEntry['status'], 'completed'),
          trigger: _str(rawEntry['trigger'], 'manual'),
          summary: summary,
          summarySlice: summary == null
              ? null
              : TextByteSlice.fullByteLength(utf8.encode(summary).length),
          tokensBefore: _optInt(rawEntry['tokensBefore']),
          tokensAfter: _optInt(rawEntry['tokensAfter']),
          error: _optStr(rawEntry['error']),
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
        );
      case 'child_completion':
        final summary = _optStr(rawEntry['summary']);
        return ChildCompletionCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          childSessionId: _str(rawEntry['childSessionId']),
          childTitle: _optStr(rawEntry['childTitle']),
          sourceNodeId: _str(rawEntry['sourceNodeId']),
          status: _str(rawEntry['status'], 'completed'),
          summary: summary,
          summarySlice: summary == null
              ? null
              : TextByteSlice.fullByteLength(utf8.encode(summary).length),
          error: _optStr(rawEntry['error']),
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
    final type = _str(rawTraceEntry['type']);
    final id = _str(rawTraceEntry['id'], 'trace-$seq');
    final timestamp = _str(
      rawTraceEntry['timestamp'],
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true).toIso8601String(),
    );
    final branchId = _optStr(rawTraceEntry['branchId']);
    final detached = rawTraceEntry['detached'] == true;
    final detachedAtEpoch = _optInt(rawTraceEntry['detachedAtEpoch']);

    if (type == 'thought') {
      final key = '$sessionId/$parentEntryId/$id';
      final startedAt = _str(rawTraceEntry['startedAt'], timestamp);
      final completedAt = _optStr(rawTraceEntry['completedAt']);
      final extracted = _extractThoughtParts(_str(rawTraceEntry['text']));
      final resolved = _resolveTags(key, false, extracted);
      return ThoughtLandedTraceCatalogEntry(
        id: id,
        seq: seq,
        timestamp: timestamp,
        startedAt: startedAt,
        completedAt: completedAt,
        durationMs:
            _optInt(rawTraceEntry['durationMs']) ??
            computeDurationMs(startedAt, completedAt),
        details: _summarizeParts(extracted),
        detailTag: resolved.detailTag,
        agentId: _optStr(rawTraceEntry['agentId']),
        modelId: _optStr(rawTraceEntry['modelId']),
        modelLabel: _optStr(rawTraceEntry['modelLabel']),
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      );
    }
    if (type == 'tool_call') {
      final key = '$sessionId/$parentEntryId/$id';
      final status = _str(rawTraceEntry['status'], 'completed');
      final rawContent = rawTraceEntry['content'] is List
          ? List<Object?>.from(rawTraceEntry['content']! as List)
          : const <Object?>[];
      final extracted = _extractToolCallParts(
        sessionId: sessionId,
        entryId: parentEntryId,
        traceEntryId: id,
        rawInput: rawTraceEntry['rawInput'],
        rawOutput: rawTraceEntry['rawOutput'],
        rawContent: rawContent,
      );
      final resolved = _resolveTags(key, false, extracted);
      final title = _str(rawTraceEntry['title']);
      final explicitToolName = _optStr(rawTraceEntry['toolName']);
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
        toolCallId: _str(rawTraceEntry['toolCallId'], id),
        title: title,
        kind: ToolCallKind.fromRaw(_optStr(rawTraceEntry['kind'])),
        status: status,
        durationMs: _optInt(rawTraceEntry['durationMs']),
        changedFiles: extractChangedFilesFromRawContent(rawContent),
        details: _summarizeParts(extracted),
        detailTag: resolved.detailTag,
        agentId: _optStr(rawTraceEntry['agentId']),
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
    List<_RawDetailPart> parts,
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
    final header = _asMap(rawSnapshot['header']);
    final sessionId = _str(header['id']);
    final rawEntries = _asMapList(rawSnapshot['entries']);
    final total = totalEntryCountOverride ?? (windowBaseSeq + rawEntries.length);
    final touchedFiles = aggregateTouchedFilesFromRawEntries(rawEntries);

    final effectivePendingIds =
        pendingApprovalIds ??
        _asMapList(rawSnapshot['pendingApprovals'])
            .map((a) => _str(a['approvalId']))
            .where((id) => id.isNotEmpty)
            .toList(growable: false);

    final rawQueued = _asMapList(rawSnapshot['queuedPrompts'])
        .map(projectWireQueuedPrompt)
        .toList(growable: false);
    final rawSteer = _asMapList(rawSnapshot['steerBuffer'])
        .map(projectWireQueuedPrompt)
        .toList(growable: false);

    final deletedPaths = rawSnapshot['deletedFilePaths'] is List
        ? (rawSnapshot['deletedFilePaths']! as List)
              .whereType<String>()
              .toList(growable: false)
        : const <String>[];

    final boundedSubagents = boundCatalogSubagents(
      _asMapList(rawSnapshot['subagents'])
          .map(SubagentRecord.fromJson)
          .toList(growable: false),
    );

    var base = CatalogSessionSnapshot(
      header: header,
      seq: wireSeq,
      acpSessionId: _optStr(rawSnapshot['acpSessionId']),
      providerSessions: rawSnapshot['providerSessions'] is Map
          ? _asMap(rawSnapshot['providerSessions'])
          : (rawSnapshot['providerAffinities'] is Map
                ? _asMap(rawSnapshot['providerAffinities'])
                : const <String, Object?>{}),
      mainlineEpoch: _optInt(rawSnapshot['mainlineEpoch']) ?? 0,
      sideBranches: _asMapList(rawSnapshot['sideBranches']),
      branchHandles: _asMapList(rawSnapshot['branchHandles']),
      subagents: boundedSubagents,
      entries: const <CatalogEntry>[],
      totalEntryCount: total,
      hasMoreBefore: total > 0,
      nextBeforeCursor: total > 0
          ? CatalogPageCursor(entrySeq: total, textEndByte: null)
          : null,
      pendingApprovalIds: List<String>.unmodifiable(effectivePendingIds),
      bypassPermissions: rawSnapshot['bypassPermissions'] == true,
      configOptions: _asMapList(rawSnapshot['configOptions']),
      availableCommands: _asMapList(rawSnapshot['availableCommands']),
      plan: _asMapList(rawSnapshot['plan']),
      activeGoal: rawSnapshot['activeGoal'] is Map
          ? _asMap(rawSnapshot['activeGoal'])
          : (rawSnapshot['goal'] is Map ? _asMap(rawSnapshot['goal']) : null),
      usage: rawSnapshot['usage'] is Map ? _asMap(rawSnapshot['usage']) : null,
      lastStopReason: _optStr(rawSnapshot['lastStopReason']),
      error: rawSnapshot['error'] is Map ? _asMap(rawSnapshot['error']) : null,
      recoveryNotice: _optStr(rawSnapshot['recoveryNotice']),
      deletedFilePaths: deletedPaths,
      queuedPrompts: rawQueued,
      isQueuePaused: rawSnapshot['isQueuePaused'] == true,
      queuePauseReason: _optStr(rawSnapshot['queuePauseReason']),
      steerPhase: _optStr(rawSnapshot['steerPhase']),
      steerBuffer: rawSteer,
      backgroundTasks: _asMapList(rawSnapshot['backgroundTasks']),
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
        final prose = _rawEntrySliceableProse(windowEntries[localIdx]);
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
      final sliced = _sliceCatalogEntryBackward(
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

      final fullProseBytes = _catalogEntryProseByteLen(candidate);
      if (fullProseBytes != null) {
        final sliced = _sliceCatalogEntryBackward(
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

}
