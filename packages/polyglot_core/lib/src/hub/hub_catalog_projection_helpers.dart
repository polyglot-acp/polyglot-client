import 'dart:convert';
import 'dart:typed_data';

import 'package:acp/models.dart';
import 'package:meta/meta.dart';

import '../hooks/hook_hmac.dart';
import '../models/user_question.dart';
import 'hub_catalog_types.dart';
import 'hub_protocol_types.dart';

/// Envelope metadata shell used to compute exact outer `HubEnvelope` UTF-8 wire
/// byte sizes (`ADR 0007 §2.3, §4.3`).
@immutable
final class HubEnvelopeShell {
  const HubEnvelopeShell({
    required this.id,
    required this.type,
    required this.timestamp,
    this.nodeId,
    this.correlationId,
  });

  final String id;
  final String type;
  final String timestamp;
  final String? nodeId;
  final String? correlationId;

  HubEnvelope wrap(Map<String, Object?> payload) => HubEnvelope(
    id: id,
    type: type,
    timestamp: DateTime.tryParse(timestamp)?.toUtc(),
    nodeId: nodeId,
    correlationId: correlationId,
    payload: payload,
  );

  int encodedByteLength(Map<String, Object?> payload) =>
      utf8.encode(jsonEncode(wrap(payload).toJson())).length;
}

/// Extracted binary image metadata and source base64 located inside a raw
/// transcript entry.
@immutable
final class ResolvedEntryAsset {
  const ResolvedEntryAsset({
    required this.assetId,
    required this.mimeType,
    required this.base64Data,
    required this.byteSize,
    required this.sha256,
  });

  final String assetId;
  final String mimeType;
  final String base64Data;
  final int byteSize;
  final String sha256;
}

/// Decodes a base64 string in bounded `<= 64 KiB` binary chunks (`87,380`
/// non-whitespace base64 characters -> `65,535` bytes), yielding constant RAM
/// streaming for both SHA-256 ETag computation and HTTP `PUT` uploads.
Iterable<Uint8List> decodeBase64Chunks(
  String rawBase64, {
  int maxChunkEncodedChars = 65536,
}) sync* {
  final effectiveBlock = (maxChunkEncodedChars ~/ 4) * 4;
  final chunkChars = effectiveBlock < 4 ? 4 : effectiveBlock;
  final buf = StringBuffer();
  var count = 0;

  for (var i = 0; i < rawBase64.length; i++) {
    final code = rawBase64.codeUnitAt(i);
    if (code == 0x20 || code == 0x09 || code == 0x0A || code == 0x0D) {
      continue;
    }
    buf.writeCharCode(code);
    count++;
    if (count == chunkChars) {
      yield base64Decode(buf.toString());
      buf.clear();
      count = 0;
    }
  }
  if (count > 0) {
    yield base64Decode(buf.toString());
  }
}

/// Computes `(sha256Hex, decodedByteSize)` of a base64 payload in constant RAM.
({String sha256, int byteSize}) sha256Base64HexAndSize(String rawBase64) {
  final hasher = StreamingSha256();
  var total = 0;
  for (final chunk in decodeBase64Chunks(rawBase64)) {
    hasher.update(chunk);
    total += chunk.length;
  }
  return (sha256: hasher.finalizeHex(), byteSize: total);
}

/// Estimates decoded binary byte size from a base64 string without allocating.
int estimateBase64DecodedBytes(String rawBase64) {
  var nonWs = 0;
  var pad = 0;
  for (var i = 0; i < rawBase64.length; i++) {
    final code = rawBase64.codeUnitAt(i);
    if (code == 0x20 || code == 0x09 || code == 0x0A || code == 0x0D) {
      continue;
    }
    nonWs++;
    if (code == 0x3D /* '=' */) {
      pad++;
    }
  }
  if (nonWs == 0) return 0;
  final decoded = (nonWs ~/ 4) * 3 - pad;
  return decoded < 0 ? 0 : decoded;
}

/// Sanitizes a MIME type for safe HTTP `Content-Type` headers.
String sanitizeHttpMimeType(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty || trimmed.length > 128 || !trimmed.contains('/')) {
    return 'application/octet-stream';
  }
  for (var i = 0; i < trimmed.length; i++) {
    final c = trimmed.codeUnitAt(i);
    if (c < 0x20 || c == 0x7F || c == 0x0D || c == 0x0A) {
      return 'application/octet-stream';
    }
  }
  return trimmed;
}

/// Locates a binary image asset (`assetId`, e.g. `"img-0"`) inside a raw
/// transcript entry JSON map (top-level `tool_call` or nested `landedTrace`
/// item) and computes its decoded byte size and SHA-256 ETag in constant RAM.
ResolvedEntryAsset resolveEntryAssetFromRawEntry(
  Map<String, Object?> rawEntry,
  String assetId,
) {
  final type = rawEntry['type'];
  if (type != 'tool_call') {
    throw CatalogProtocolException(
      CatalogErrorCode.assetNotFound,
      'Entry is not a tool_call (type=$type).',
    );
  }
  final content = rawEntry['content'];
  if (content is! List) {
    throw const CatalogProtocolException(
      CatalogErrorCode.assetNotFound,
      'Tool call has no content blocks.',
    );
  }
  var imgIdx = 0;
  for (final rawBlock in content) {
    final img = extractImageFromToolContentBlock(rawBlock);
    if (img == null) continue;
    final curId = 'img-$imgIdx';
    imgIdx++;
    if (curId == assetId) {
      try {
        final digest = sha256Base64HexAndSize(img.data);
        return ResolvedEntryAsset(
          assetId: curId,
          mimeType: sanitizeHttpMimeType(img.mimeType),
          base64Data: img.data,
          byteSize: digest.byteSize,
          sha256: digest.sha256,
        );
      } catch (err) {
        throw CatalogProtocolException(
          CatalogErrorCode.invalidPayload,
          'Invalid base64 image data for $assetId: $err',
        );
      }
    }
  }
  throw CatalogProtocolException(
    CatalogErrorCode.assetNotFound,
    'Asset "$assetId" not found.',
  );
}

/// Extracts `(data, mimeType)` when [rawBlock] represents an image block inside
/// a raw ACP `ToolCallContent` list.
({String data, String mimeType})? extractImageFromToolContentBlock(
  Object? rawBlock,
) {
  if (rawBlock is! Map) return null;
  if (rawBlock['type'] != 'content') return null;
  final inner = rawBlock['content'];
  if (inner is! Map || inner['type'] != 'image') return null;
  final data = inner['data'];
  if (data is! String) return null;
  final mime = inner['mimeType'] as String? ?? 'application/octet-stream';
  return (data: data, mimeType: mime);
}

// ---------------------------------------------------------------------------
// UTF-8 Scalar-Boundary Helpers (Exact Parity with Rust `str::is_char_boundary`)
// ---------------------------------------------------------------------------

bool isUtf8CharBoundary(Uint8List bytes, int index) {
  if (index < 0 || index > bytes.length) return false;
  if (index == 0 || index == bytes.length) return true;
  return (bytes[index] & 0xC0) != 0x80;
}

int alignUtf8BoundaryDown(Uint8List bytes, int index, int floor) {
  var i = index > bytes.length ? bytes.length : index;
  while (i > floor && !isUtf8CharBoundary(bytes, i)) {
    i--;
  }
  return i;
}

int alignUtf8BoundaryUp(Uint8List bytes, int index, int ceil) {
  var i = index;
  final cap = ceil < bytes.length ? ceil : bytes.length;
  while (i < cap && !isUtf8CharBoundary(bytes, i)) {
    i++;
  }
  return i;
}

int nextUtf8ScalarEnd(Uint8List bytes, int start) {
  if (start >= bytes.length) return bytes.length;
  var i = start + 1;
  while (i < bytes.length && !isUtf8CharBoundary(bytes, i)) {
    i++;
  }
  return i;
}

/// Binary-searches the largest valid UTF-8 byte index `end > start` in [bytes]
/// for which `fits(end, end == bytes.length)` returns `true`.
({int end, bool isDone})? binarySearchUtf8ForwardEnd(
  Uint8List bytes,
  int start,
  bool Function(int endByte, bool isDone) fits,
) {
  if (start >= bytes.length) {
    return fits(start, true) ? (end: start, isDone: true) : null;
  }
  var lo = start;
  var hi = bytes.length;
  int? best;

  while (lo < hi) {
    final mid = lo + ((hi - lo + 1) ~/ 2);
    final aligned = alignUtf8BoundaryDown(bytes, mid, lo);
    if (aligned <= lo) {
      final nextEnd = nextUtf8ScalarEnd(bytes, lo);
      if (nextEnd <= hi && fits(nextEnd, nextEnd == bytes.length)) {
        best = nextEnd;
        lo = nextEnd;
        continue;
      }
      break;
    }
    if (fits(aligned, aligned == bytes.length)) {
      best = aligned;
      lo = aligned;
    } else {
      hi = aligned - 1;
    }
  }

  return best == null ? null : (end: best, isDone: best == bytes.length);
}

// ---------------------------------------------------------------------------
// Exact-Match Image Dedup, Diff Line Counts, Portal Projection & Question Wire
// ---------------------------------------------------------------------------

/// Replaces any string inside [value] that byte-matches an extracted
/// `content[]` image base64 with `{"$polyglotAssetRef": "<assetId>"}`
/// (`ADR 0007 §2.1`). Strictly exact string equality — zero heuristic sniffing.
Object? dedupRawOutputExactImages(
  Object? value,
  Map<String, String> exactBase64ToAssetId,
) {
  if (exactBase64ToAssetId.isEmpty) return value;
  if (value is String) {
    final assetId = exactBase64ToAssetId[value];
    if (assetId != null) {
      return <String, Object?>{r'$polyglotAssetRef': assetId};
    }
    return value;
  }
  if (value is List) {
    return value
        .map((item) => dedupRawOutputExactImages(item, exactBase64ToAssetId))
        .toList(growable: false);
  }
  if (value is Map) {
    final out = <String, Object?>{};
    for (final entry in value.entries) {
      out[entry.key.toString()] = dedupRawOutputExactImages(
        entry.value,
        exactBase64ToAssetId,
      );
    }
    return out;
  }
  return value;
}

/// Counts added and removed lines between [oldText] and [newText] in O(N) time,
/// matching `catalog_pager.rs::count_diff_lines`.
({int added, int removed}) countDiffLines(String? oldText, String newText) {
  final oldLines =
      oldText == null || oldText.isEmpty ? const <String>[] : _splitLines(oldText);
  final newLines = newText.isEmpty ? const <String>[] : _splitLines(newText);
  if (oldLines.isEmpty) return (added: newLines.length, removed: 0);
  if (newLines.isEmpty) return (added: 0, removed: oldLines.length);

  var prefix = 0;
  while (prefix < oldLines.length &&
      prefix < newLines.length &&
      oldLines[prefix] == newLines[prefix]) {
    prefix++;
  }
  var oldEnd = oldLines.length;
  var newEnd = newLines.length;
  while (oldEnd > prefix &&
      newEnd > prefix &&
      oldLines[oldEnd - 1] == newLines[newEnd - 1]) {
    oldEnd--;
    newEnd--;
  }
  final oldCounts = <String, int>{};
  for (var i = prefix; i < oldEnd; i++) {
    final line = oldLines[i];
    oldCounts[line] = (oldCounts[line] ?? 0) + 1;
  }
  var added = 0;
  for (var i = prefix; i < newEnd; i++) {
    final line = newLines[i];
    final cnt = oldCounts[line] ?? 0;
    if (cnt > 0) {
      oldCounts[line] = cnt - 1;
    } else {
      added++;
    }
  }
  var removed = 0;
  for (final cnt in oldCounts.values) {
    removed += cnt;
  }
  return (added: added, removed: removed);
}

List<String> _splitLines(String text) {
  final lines = const LineSplitter().convert(text);
  return lines;
}

/// Extracts catalog-level [ToolFileChangeSummary] records from a raw tool call
/// `content` list without including diff text.
List<ToolFileChangeSummary> extractChangedFilesFromRawContent(
  List<Object?>? rawContent,
) {
  if (rawContent == null || rawContent.isEmpty) {
    return const <ToolFileChangeSummary>[];
  }
  final out = <ToolFileChangeSummary>[];
  for (final block in rawContent) {
    if (block is! Map || block['type'] != 'diff') continue;
    final path = block['path'];
    if (path is! String || path.isEmpty) continue;
    final oldText = block['oldText'] as String?;
    final newText = block['newText'] as String? ?? '';
    final counts = countDiffLines(oldText, newText);
    final isDeleted = oldText != null && newText.isEmpty;
    out.add(
      ToolFileChangeSummary(
        path: path,
        addedLines: counts.added,
        removedLines: counts.removed,
        isDeleted: isDeleted,
      ),
    );
  }
  return List<ToolFileChangeSummary>.unmodifiable(out);
}

/// Aggregates catalog-level `touchedFiles` across a raw transcript entry list.
List<ToolFileChangeSummary> aggregateTouchedFilesFromRawEntries(
  List<Map<String, Object?>> rawEntries,
) {
  final byPath = <String, ({int added, int removed, bool isDeleted})>{};
  for (final entry in rawEntries) {
    if (entry['type'] != 'tool_call') continue;
    final content = entry['content'];
    if (content is! List) continue;
    for (final change in extractChangedFilesFromRawContent(content)) {
      final prev = byPath[change.path];
      byPath[change.path] = (
        added: (prev?.added ?? 0) + change.addedLines,
        removed: (prev?.removed ?? 0) + change.removedLines,
        isDeleted: change.isDeleted,
      );
    }
  }
  final sortedPaths = byPath.keys.toList()..sort();
  return List<ToolFileChangeSummary>.unmodifiable(
    sortedPaths.map((p) {
      final agg = byPath[p]!;
      return ToolFileChangeSummary(
        path: p,
        addedLines: agg.added,
        removedLines: agg.removed,
        isDeleted: agg.isDeleted,
      );
    }),
  );
}

/// Extracts canonical tool name from Polyglot's first-party MCP contract
/// (`call_mcp_tool` wrapper `ToolName`, MCP `tools/call` `name`, or exact
/// `polyglot_*` title).
String? extractCanonicalToolName(Object? rawInput, String title) {
  if (rawInput is Map) {
    final candidate = (rawInput['ToolName'] ?? rawInput['name']);
    if (candidate is String && candidate.trim().isNotEmpty) {
      return candidate.trim();
    }
  }
  final trimmed = title.trim();
  if (trimmed.startsWith('polyglot_') && !RegExp(r'\s').hasMatch(trimmed)) {
    return trimmed;
  }
  return null;
}

bool isPortalToolName(String? name) => switch (name) {
  'polyglot_create_session' ||
  'polyglot_send_to_session' ||
  'polyglot_read_session' ||
  'polyglot_read_session_diffs' ||
  'polyglot_branch_fanout' ||
  'polyglot_branch_peek' ||
  'polyglot_branch_return' => true,
  _ => false,
};

/// Projects strongly-typed [SessionPortalMeta] from first-party `polyglot_app`
/// MCP calls (`ADR 0007 §3.1, §4.2`).
SessionPortalMeta? projectSessionPortal({
  required String? toolName,
  required String status,
  required Object? rawInput,
  required Object? rawOutput,
}) {
  if (toolName == null) return null;
  final action = switch (toolName) {
    'polyglot_create_session' => SessionPortalAction.createSession,
    'polyglot_send_to_session' => SessionPortalAction.sendToSession,
    'polyglot_read_session' => SessionPortalAction.readSession,
    'polyglot_read_session_diffs' => SessionPortalAction.readSessionDiffs,
    'polyglot_branch_fanout' => SessionPortalAction.branchFanout,
    'polyglot_branch_peek' => SessionPortalAction.branchPeek,
    'polyglot_branch_return' => SessionPortalAction.branchReturn,
    _ => null,
  };
  if (action == null) return null;

  Map<Object?, Object?>? args;
  if (rawInput is Map) {
    final wrapped = rawInput['Arguments'];
    args = wrapped is Map ? wrapped : rawInput;
  }
  final outObj = rawOutput is Map ? rawOutput : null;

  final normStatus = status.trim().toLowerCase();
  final outcome = switch (normStatus) {
    'pending' || 'in_progress' => SessionPortalOutcome.pending,
    'failed' => SessionPortalOutcome.failed,
    'completed' => () {
      final raw = (outObj?['outcome'] ?? outObj?['status']);
      final s = raw is String ? raw.trim().toLowerCase() : '';
      return switch (s) {
        'dispatched' => SessionPortalOutcome.dispatched,
        'queued' => SessionPortalOutcome.queued,
        'denied' => SessionPortalOutcome.denied,
        'failed' || 'error' => SessionPortalOutcome.failed,
        _ => SessionPortalOutcome.ok,
      };
    }(),
    _ => SessionPortalOutcome.ok,
  };

  String? strField(Map<Object?, Object?>? map, String key) {
    final v = map?[key];
    if (v is String && v.trim().isNotEmpty) return v.trim();
    return null;
  }

  final branches = <SessionPortalBranchRef>[];
  final rawBranches = outObj?['branches'];
  if (rawBranches is List) {
    for (final b in rawBranches) {
      if (b is! Map) continue;
      final bid = strField(b, 'branchId');
      if (bid == null) continue;
      branches.add(
        SessionPortalBranchRef(
          branchId: bid,
          agentProfileId: strField(b, 'agentProfileId'),
          title: strField(b, 'title'),
        ),
      );
    }
  }

  final rawDiffCount = outObj?['diffCount'];
  final diffCount = rawDiffCount is int && rawDiffCount >= 0
      ? rawDiffCount
      : (rawDiffCount is num && rawDiffCount >= 0 ? rawDiffCount.toInt() : null);

  return SessionPortalMeta(
    action: action,
    outcome: outcome,
    targetSessionId:
        strField(outObj, 'sessionId') ?? strField(args, 'sessionId'),
    targetNodeId: strField(outObj, 'nodeId') ?? strField(args, 'nodeId'),
    targetNodeName: strField(outObj, 'nodeName') ?? strField(args, 'nodeName'),
    targetTitle: strField(outObj, 'title') ?? strField(args, 'title'),
    branchId:
        strField(outObj, 'branchId') ??
        strField(args, 'branchId') ??
        strField(args, 'readBranchId'),
    branches: List<SessionPortalBranchRef>.unmodifiable(branches),
    diffCount: diffCount,
  );
}

/// Strips inline `bytesBase64` from raw attachment maps so catalog frames
/// strictly contain metadata summaries (`PromptAttachmentSummary`).
List<Map<String, Object?>> sanitizeWireAttachments(Object? rawAttachments) {
  if (rawAttachments is! List || rawAttachments.isEmpty) {
    return const <Map<String, Object?>>[];
  }
  final out = <Map<String, Object?>>[];
  for (final item in rawAttachments) {
    if (item is! Map) continue;
    final map = <String, Object?>{};
    for (final entry in item.entries) {
      final k = entry.key.toString();
      if (k == 'bytesBase64') continue;
      map[k] = entry.value;
    }
    out.add(map);
  }
  return List<Map<String, Object?>>.unmodifiable(out);
}

/// Sanitizes a raw queued prompt JSON map for catalog transmission (strips
/// `bytesBase64` and guarantees `createdAtMs`).
Map<String, Object?> projectWireQueuedPrompt(Map<String, Object?> raw) {
  final out = Map<String, Object?>.of(raw);
  final atts = sanitizeWireAttachments(raw['attachments']);
  if (atts.isNotEmpty) {
    out['attachments'] = atts;
  } else {
    out.remove('attachments');
  }
  if (out['createdAtMs'] is! int) {
    final ts = raw['createdAt'] as String?;
    final parsed = ts != null ? DateTime.tryParse(ts)?.millisecondsSinceEpoch : null;
    out['createdAtMs'] = (parsed != null && parsed >= 0) ? parsed : 0;
  }
  return out;
}

/// Projects an in-process ACP `ElicitationRequest` JSON map into the strict
/// wire [PendingQuestionPayload] at the network relay boundary (`ADR 0007 §4.7`).
///
/// Reuses [PendingQuestionPrompt.fromElicitationRequest] so Codex
/// `_meta.codex.role == 'user_note'` / `isSecret` / `None of the above`
/// sentinel folding and Antigravity `_other` / `_note` companion suffixes stay
/// 100% consistent between in-process FFI and network wire transport.
PendingQuestionPayload projectElicitationJsonToQuestionPayload(
  Map<String, Object?> rawElicitationJson, {
  required String fallbackId,
}) {
  const elicitationKeys = <String>[
    'requestedSchema',
    'url',
    'message',
    'mode',
    'elicitationId',
    'toolCallId',
  ];
  final hasKey = elicitationKeys.any(rawElicitationJson.containsKey);
  if (!hasKey) {
    throw const CatalogProtocolException(
      CatalogErrorCode.invalidPayload,
      'Approval question payload is missing ElicitationRequest fields.',
    );
  }
  final elicit = ElicitationRequest.fromJson(rawElicitationJson);
  final prompt = PendingQuestionPrompt.fromElicitationRequest(
    elicit,
    now: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
  );
  final wireId =
      (elicit.elicitationId != null && elicit.elicitationId!.isNotEmpty)
      ? elicit.elicitationId!
      : ((elicit.toolCallId != null && elicit.toolCallId!.isNotEmpty)
            ? elicit.toolCallId!
            : fallbackId);
  return PendingQuestionPayload(
    id: wireId,
    mode: switch (prompt.mode) {
      QuestionReplyMode.followUpPrompt => PendingQuestionMode.followUpPrompt,
      QuestionReplyMode.elicitationForm => PendingQuestionMode.elicitationForm,
      QuestionReplyMode.elicitationUrl => PendingQuestionMode.elicitationUrl,
    },
    message: prompt.message,
    url: prompt.url,
    questions: prompt.questions
        .map(
          (q) => WireUserQuestionItem(
            id: q.id,
            question: q.question,
            header: q.header,
            options: q.options
                .map(
                  (o) => WireUserQuestionOption(
                    value: o.value,
                    label: o.label,
                    description: o.description,
                    isRecommended: o.isRecommended,
                  ),
                )
                .toList(growable: false),
            isMultiSelect: q.isMultiSelect,
            allowOther: q.allowOther,
            customPlaceholder: q.customPlaceholder,
            isSecret: q.isSecret,
            isBoolean: q.isBoolean,
            isNumeric: q.isNumeric,
            noteFieldId: q.noteFieldId,
            otherSentinelValue: q.otherSentinelValue,
          ),
        )
        .toList(growable: false),
  );
}

/// Computes non-negative millisecond duration between two RFC 3339 timestamps.
int? computeDurationMs(String? startedAt, String? completedAt) {
  if (startedAt == null || completedAt == null) return null;
  final s = DateTime.tryParse(startedAt);
  final e = DateTime.tryParse(completedAt);
  if (s == null || e == null) return null;
  final diff = e.difference(s).inMilliseconds;
  return diff < 0 ? 0 : diff;
}
