import 'dart:convert';

import 'package:acp/acp.dart';
import 'package:sqlite3/sqlite3.dart';

import 'transcript_models.dart';

/// Encodes an immutable [TranscriptEntry] into its SQLite relational columns
/// and JSON-safe payload map for `transcript_entries` (`ADR 0003` / `ADR 0010`).
SerializedDbEntry serializeDbEntry(TranscriptEntry entry) => switch (entry) {
  UserPromptEntry(
    :final text,
    :final attachments,
    :final invokedSkillLabel,
    :final compatNotice,
    :final isSteered,
    :final sourceSessionId,
    :final sourceSessionTitle,
    :final delegationDepth,
    :final senderDeviceName,
    :final turnMeta,
  ) =>
    SerializedDbEntry(
      kind: 'user',
      payload: <String, Object?>{
        'text': text,
        if (attachments.isNotEmpty)
          'attachments': attachments
              .map((a) => a.toJson())
              .toList(growable: false),
        'invokedSkillLabel': ?invokedSkillLabel,
        'compatNotice': ?compatNotice,
        if (isSteered) 'isSteered': true,
        'sourceSessionId': ?sourceSessionId,
        'sourceSessionTitle': ?sourceSessionTitle,
        'delegationDepth': ?delegationDepth,
        'senderDeviceName': ?senderDeviceName,
        if (turnMeta != null) 'turnMeta': turnMeta.toJson(),
      },
    ),
  ThoughtEntry(
    :final text,
    :final startedAt,
    :final completedAt,
    :final agentId,
    :final modelId,
    :final modelLabel,
    :final turnMeta,
    :final subagentId,
  ) =>
    SerializedDbEntry(
      kind: 'thought',
      agentId: agentId,
      modelId: modelId,
      modelLabel: modelLabel,
      payload: <String, Object?>{
        'text': text,
        'startedAtMs': startedAt.millisecondsSinceEpoch,
        if (completedAt != null)
          'completedAtMs': completedAt.millisecondsSinceEpoch,
        if (turnMeta != null) 'turnMeta': turnMeta.toJson(),
        if (subagentId != null && subagentId.isNotEmpty)
          'subagentId': subagentId,
      },
    ),
  AssistantMessageEntry(
    :final text,
    :final messageId,
    :final agentId,
    :final modelId,
    :final modelLabel,
    :final turnUsage,
    :final turnDurationMs,
    :final summaryOfBranchId,
    :final landedBy,
    :final mergeGroupId,
    :final landedTrace,
    :final turnMeta,
    :final subagentId,
  ) =>
    SerializedDbEntry(
      kind: 'assistant',
      agentId: agentId,
      modelId: modelId,
      modelLabel: modelLabel,
      payload: <String, Object?>{
        'text': text,
        'messageId': ?messageId,
        if (turnUsage != null) 'turnUsage': turnUsage.toJson(),
        'turnDurationMs': ?turnDurationMs,
        'summaryOfBranchId': ?summaryOfBranchId,
        if (landedBy != null) 'landedBy': landedBy.wireValue,
        if (mergeGroupId != null && mergeGroupId.isNotEmpty)
          'mergeGroupId': mergeGroupId,
        if (landedTrace.isNotEmpty)
          'landedTrace': _serializeLandedTrace(landedTrace),
        if (turnMeta != null) 'turnMeta': turnMeta.toJson(),
        if (subagentId != null && subagentId.isNotEmpty)
          'subagentId': subagentId,
      },
    ),
  ToolCallEntry(
    :final toolCallId,
    :final title,
    :final kind,
    :final status,
    :final locations,
    :final content,
    :final rawInput,
    :final rawOutput,
    :final agentId,
    :final turnMeta,
    :final subagentId,
  ) =>
    SerializedDbEntry(
      kind: 'tool_call',
      agentId: agentId,
      payload: <String, Object?>{
        'toolCallId': toolCallId,
        'title': title,
        'kind': ?kind,
        'status': status.wireValue,
        'locations': locations.map((l) => l.toJson()).toList(growable: false),
        'content': content.map((c) => c.toJson()).toList(growable: false),
        if (_isJsonSafe(rawInput)) 'rawInput': rawInput,
        if (_isJsonSafe(rawOutput)) 'rawOutput': rawOutput,
        if (turnMeta != null) 'turnMeta': turnMeta.toJson(),
        if (subagentId != null && subagentId.isNotEmpty)
          'subagentId': subagentId,
      },
    ),
  ProviderHandoffEntry(
    :final fromAgentId,
    :final toAgentId,
    :final toAgentName,
    :final toModelLabel,
    :final summaryNote,
  ) =>
    SerializedDbEntry(
      kind: 'handoff',
      agentId: toAgentId,
      modelLabel: toModelLabel,
      payload: <String, Object?>{
        'fromAgentId': fromAgentId,
        'toAgentId': toAgentId,
        'toAgentName': toAgentName,
        'toModelLabel': ?toModelLabel,
        'summaryNote': ?summaryNote,
      },
    ),
  LocalShellEntry(
    :final command,
    :final workingDirectory,
    :final stdout,
    :final stderr,
    :final exitCode,
    :final isRunning,
    :final sharedWithAgent,
    :final contextDelivered,
    :final durationMs,
  ) =>
    SerializedDbEntry(
      kind: 'local_shell',
      payload: <String, Object?>{
        'command': command,
        'workingDirectory': workingDirectory,
        'stdout': stdout,
        'stderr': stderr,
        'exitCode': ?exitCode,
        'isRunning': isRunning,
        'sharedWithAgent': sharedWithAgent,
        'contextDelivered': contextDelivered,
        'durationMs': ?durationMs,
      },
    ),
  CompactionEntry(
    :final status,
    :final trigger,
    :final summary,
    :final tokensBefore,
    :final tokensAfter,
    :final error,
  ) =>
    SerializedDbEntry(
      kind: 'compaction',
      payload: <String, Object?>{
        'status': status.wireValue,
        'trigger': trigger.wireValue,
        'summary': ?summary,
        'tokensBefore': ?tokensBefore,
        'tokensAfter': ?tokensAfter,
        'error': ?error,
      },
    ),
  ChildCompletionEntry(
    :final childSessionId,
    :final childTitle,
    :final sourceNodeId,
    :final status,
    :final summary,
    :final error,
  ) =>
    SerializedDbEntry(
      kind: 'child_completion',
      payload: <String, Object?>{
        'childSessionId': childSessionId,
        'childTitle': ?childTitle,
        'sourceNodeId': sourceNodeId,
        'status': status.wireValue,
        'summary': ?summary,
        'error': ?error,
      },
    ),
};

String? _optNonEmptySubagentId(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// Decodes a `transcript_entries` SQLite [row] into a cold-restored
/// [TranscriptEntry], or returns `null` if the row kind or JSON payload is
/// unrecognized or malformed (`ADR 0003` / `ADR 0010`).
TranscriptEntry? deserializeDbEntry(Row row) {
  final id = row['id'] as String;
  final kind = row['kind'] as String;
  final tsMs = row['timestamp_ms'] as int? ?? 0;
  final ts = DateTime.fromMillisecondsSinceEpoch(tsMs);
  final agentId = row['agent_id'] as String?;
  final modelId = row['model_id'] as String?;
  final modelLabel = row['model_label'] as String?;
  final branchId = row['branch_id'] as String?;
  final detached = (row['detached'] as int? ?? 0) != 0;
  final detachedAtEpoch = row['detached_at_epoch'] as int?;
  final rawPayload = row['payload_json'] as String? ?? '{}';
  final Map<String, Object?> payload;
  try {
    final decoded = jsonDecode(rawPayload);
    if (decoded is! Map<Object?, Object?>) return null;
    payload = decoded.cast<String, Object?>();
  } catch (_) {
    return null;
  }

  final turnMeta = HostTurnMeta.tryFromJson(payload['turnMeta']);

  return switch (kind) {
    'user' => UserPromptEntry(
      id: id,
      timestamp: ts,
      text: (payload['text'] as String?) ?? '',
      attachments: (payload['attachments'] is List<Object?>)
          ? (payload['attachments']! as List<Object?>)
                .whereType<Map<Object?, Object?>>()
                .map(
                  (m) => PromptAttachmentSummary.fromJson(
                    m.cast<String, Object?>(),
                  ),
                )
                .toList(growable: false)
          : const [],
      invokedSkillLabel: payload['invokedSkillLabel'] as String?,
      compatNotice: payload['compatNotice'] as String?,
      isSteered: payload['isSteered'] == true,
      sourceSessionId: payload['sourceSessionId'] as String?,
      sourceSessionTitle: payload['sourceSessionTitle'] as String?,
      delegationDepth: payload['delegationDepth'] is num
          ? (payload['delegationDepth']! as num).toInt()
          : null,
      senderDeviceName: payload['senderDeviceName'] as String?,
      branchId: branchId,
      detached: detached,
      detachedAtEpoch: detachedAtEpoch,
      turnMeta: turnMeta,
    ),
    'thought' => ThoughtEntry(
      id: id,
      timestamp: ts,
      text: (payload['text'] as String?) ?? '',
      startedAt: DateTime.fromMillisecondsSinceEpoch(
        (payload['startedAtMs'] as int?) ?? tsMs,
      ),
      completedAt: payload['completedAtMs'] is int
          ? DateTime.fromMillisecondsSinceEpoch(
              payload['completedAtMs']! as int,
            )
          : ts,
      agentId: agentId,
      modelId: modelId,
      modelLabel: modelLabel,
      branchId: branchId,
      subagentId: _optNonEmptySubagentId(payload['subagentId']),
      detached: detached,
      detachedAtEpoch: detachedAtEpoch,
      turnMeta: turnMeta,
    ),
    'assistant' => AssistantMessageEntry(
      id: id,
      timestamp: ts,
      text: (payload['text'] as String?) ?? '',
      isStreaming: false,
      messageId: payload['messageId'] as String?,
      agentId: agentId,
      modelId: modelId,
      modelLabel: modelLabel,
      turnUsage: payload['turnUsage'] is Map<Object?, Object?>
          ? TokenUsage.fromJson(
              (payload['turnUsage']! as Map<Object?, Object?>)
                  .cast<String, Object?>(),
            )
          : null,
      turnDurationMs: payload['turnDurationMs'] is int
          ? payload['turnDurationMs']! as int
          : (payload['turnDurationMs'] is num
                ? (payload['turnDurationMs']! as num).toInt()
                : null),
      summaryOfBranchId: payload['summaryOfBranchId'] as String?,
      landedBy: BranchLandedBy.tryFromWire(payload['landedBy'] as String?),
      mergeGroupId:
          (payload['mergeGroupId'] as String?)?.trim().isNotEmpty == true
          ? (payload['mergeGroupId']! as String).trim()
          : null,
      landedTrace: _deserializeLandedTrace(
        payload['landedTrace'],
        fallbackAgentId: agentId,
      ),
      branchId: branchId,
      subagentId: _optNonEmptySubagentId(payload['subagentId']),
      detached: detached,
      detachedAtEpoch: detachedAtEpoch,
      turnMeta: turnMeta,
    ),
    'tool_call' => ToolCallEntry(
      id: id,
      timestamp: ts,
      toolCallId: (payload['toolCallId'] as String?) ?? id,
      title: (payload['title'] as String?) ?? 'Tool call',
      kind: payload['kind'] as String?,
      status:
          ToolCallStatus.tryFromWire(payload['status'] as String?) ??
          ToolCallStatus.completed,
      locations: (payload['locations'] is List<Object?>)
          ? (payload['locations']! as List<Object?>)
                .whereType<Map<Object?, Object?>>()
                .map(
                  (m) => ToolCallLocation.fromJson(m.cast<String, Object?>()),
                )
                .toList(growable: false)
          : const [],
      content: (payload['content'] is List<Object?>)
          ? (payload['content']! as List<Object?>)
                .whereType<Map<Object?, Object?>>()
                .map((m) => ToolCallContent.fromJson(m.cast<String, Object?>()))
                .toList(growable: false)
          : const [],
      rawInput: payload['rawInput'],
      rawOutput: payload['rawOutput'],
      agentId: agentId,
      branchId: branchId,
      subagentId: _optNonEmptySubagentId(payload['subagentId']),
      detached: detached,
      detachedAtEpoch: detachedAtEpoch,
      turnMeta: turnMeta,
    ),
    'handoff' => ProviderHandoffEntry(
      id: id,
      timestamp: ts,
      fromAgentId: (payload['fromAgentId'] as String?) ?? '',
      toAgentId: (payload['toAgentId'] as String?) ?? (agentId ?? ''),
      toAgentName: (payload['toAgentName'] as String?) ?? 'Agent',
      toModelLabel: (payload['toModelLabel'] as String?) ?? modelLabel,
      summaryNote: payload['summaryNote'] as String?,
      branchId: branchId,
      detached: detached,
      detachedAtEpoch: detachedAtEpoch,
    ),
    'local_shell' => LocalShellEntry(
      id: id,
      timestamp: ts,
      command: (payload['command'] as String?) ?? '',
      workingDirectory: (payload['workingDirectory'] as String?) ?? '',
      stdout: (payload['stdout'] as String?) ?? '',
      stderr: (payload['stderr'] as String?) ?? '',
      exitCode: (payload['exitCode'] as num?)?.toInt(),
      isRunning: false,
      sharedWithAgent: (payload['sharedWithAgent'] as bool?) ?? true,
      contextDelivered: (payload['contextDelivered'] as bool?) ?? false,
      durationMs: (payload['durationMs'] as num?)?.toInt(),
      branchId: branchId,
      detached: detached,
      detachedAtEpoch: detachedAtEpoch,
    ),
    'compaction' => CompactionEntry(
      id: id,
      timestamp: ts,
      // Cold-restored sessions are never actively compacting; settle any
      // orphaned `in_progress` row so it does not spin forever after restart.
      status: switch (CompactionStatus.fromWire(
        payload['status'] as String?,
      )) {
        CompactionStatus.inProgress => CompactionStatus.cancelled,
        final other => other,
      },
      trigger: CompactionTrigger.fromWire(payload['trigger'] as String?),
      summary: payload['summary'] as String?,
      tokensBefore: (payload['tokensBefore'] as num?)?.toInt(),
      tokensAfter: (payload['tokensAfter'] as num?)?.toInt(),
      error: payload['error'] as String?,
      branchId: branchId,
      detached: detached,
      detachedAtEpoch: detachedAtEpoch,
    ),
    'child_completion' => ChildCompletionEntry(
      id: id,
      timestamp: ts,
      childSessionId: (payload['childSessionId'] as String?) ?? '',
      childTitle: payload['childTitle'] as String?,
      sourceNodeId: (payload['sourceNodeId'] as String?) ?? '',
      status: ChildCompletionStatus.fromWire(payload['status'] as String?),
      summary: payload['summary'] as String?,
      error: payload['error'] as String?,
      branchId: branchId,
      detached: detached,
      detachedAtEpoch: detachedAtEpoch,
    ),
    _ => null,
  };
}

List<Map<String, Object?>> _serializeLandedTrace(
  List<TranscriptEntry> entries,
) {
  final out = <Map<String, Object?>>[];
  for (final e in entries) {
    if (e is ThoughtEntry) {
      out.add(<String, Object?>{
        'kind': 'thought',
        'id': e.id,
        'timestampMs': e.timestamp.millisecondsSinceEpoch,
        'text': e.text,
        'startedAtMs': e.startedAt.millisecondsSinceEpoch,
        if (e.completedAt != null)
          'completedAtMs': e.completedAt!.millisecondsSinceEpoch,
        'agentId': ?e.agentId,
        'modelId': ?e.modelId,
        'modelLabel': ?e.modelLabel,
      });
    } else if (e is ToolCallEntry) {
      out.add(<String, Object?>{
        'kind': 'tool_call',
        'id': e.id,
        'timestampMs': e.timestamp.millisecondsSinceEpoch,
        'toolCallId': e.toolCallId,
        'title': e.title,
        'toolKind': ?e.kind,
        'status': e.status.wireValue,
        'locations': e.locations.map((l) => l.toJson()).toList(growable: false),
        'content': e.content.map((c) => c.toJson()).toList(growable: false),
        if (_isJsonSafe(e.rawInput)) 'rawInput': e.rawInput,
        if (_isJsonSafe(e.rawOutput)) 'rawOutput': e.rawOutput,
        'agentId': ?e.agentId,
      });
    }
  }
  return out;
}

List<TranscriptEntry> _deserializeLandedTrace(
  Object? raw, {
  String? fallbackAgentId,
}) {
  if (raw is! List<Object?> || raw.isEmpty) {
    return const <TranscriptEntry>[];
  }
  final out = <TranscriptEntry>[];
  for (final item in raw) {
    if (item is! Map<Object?, Object?>) continue;
    final m = item.cast<String, Object?>();
    final kind = m['kind'] as String?;
    final id = (m['id'] as String?) ?? '';
    final tsMs = (m['timestampMs'] as num?)?.toInt() ?? 0;
    final ts = DateTime.fromMillisecondsSinceEpoch(tsMs);
    final agentId = (m['agentId'] as String?) ?? fallbackAgentId;
    if (kind == 'thought') {
      out.add(
        ThoughtEntry(
          id: id,
          timestamp: ts,
          text: (m['text'] as String?) ?? '',
          startedAt: DateTime.fromMillisecondsSinceEpoch(
            (m['startedAtMs'] as num?)?.toInt() ?? tsMs,
          ),
          completedAt: m['completedAtMs'] is num
              ? DateTime.fromMillisecondsSinceEpoch(
                  (m['completedAtMs']! as num).toInt(),
                )
              : ts,
          agentId: agentId,
          modelId: m['modelId'] as String?,
          modelLabel: m['modelLabel'] as String?,
        ),
      );
    } else if (kind == 'tool_call') {
      out.add(
        ToolCallEntry(
          id: id,
          timestamp: ts,
          toolCallId: (m['toolCallId'] as String?) ?? id,
          title: (m['title'] as String?) ?? 'Tool call',
          kind: m['toolKind'] as String?,
          status:
              ToolCallStatus.tryFromWire(m['status'] as String?) ??
              ToolCallStatus.completed,
          locations: (m['locations'] is List<Object?>)
              ? (m['locations']! as List<Object?>)
                    .whereType<Map<Object?, Object?>>()
                    .map(
                      (l) => ToolCallLocation.fromJson(
                        l.cast<String, Object?>(),
                      ),
                    )
                    .toList(growable: false)
              : const [],
          content: (m['content'] is List<Object?>)
              ? (m['content']! as List<Object?>)
                    .whereType<Map<Object?, Object?>>()
                    .map(
                      (c) =>
                          ToolCallContent.fromJson(c.cast<String, Object?>()),
                    )
                    .toList(growable: false)
              : const [],
          rawInput: m['rawInput'],
          rawOutput: m['rawOutput'],
          agentId: agentId,
        ),
      );
    }
  }
  return out.isEmpty
      ? const <TranscriptEntry>[]
      : List<TranscriptEntry>.unmodifiable(out);
}

bool _isJsonSafe(Object? value) {
  if (value == null || value is num || value is bool || value is String) {
    return true;
  }
  if (value is List || value is Map) {
    try {
      jsonEncode(value);
      return true;
    } catch (_) {
      return false;
    }
  }
  return false;
}

/// Serialized SQLite row payload produced by [serializeDbEntry] for
/// persistence into `transcript_entries` (`ADR 0003` / `ADR 0010`).
final class SerializedDbEntry {
  const SerializedDbEntry({
    required this.kind,
    required this.payload,
    this.agentId,
    this.modelId,
    this.modelLabel,
  });

  /// Discriminator stored in `transcript_entries.kind`.
  final String kind;

  /// JSON-encodable entry body stored in `transcript_entries.payload_json`.
  final Map<String, Object?> payload;

  /// Optional owning agent profile ID stored in `transcript_entries.agent_id`.
  final String? agentId;

  /// Optional model ID stored in `transcript_entries.model_id`.
  final String? modelId;

  /// Optional display model label stored in `transcript_entries.model_label`.
  final String? modelLabel;
}
