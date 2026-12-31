import 'dart:convert';

import 'package:meta/meta.dart';

import 'host_turn_meta.dart';

part 'hub_catalog_entry_types.dart';
part 'hub_catalog_rpc_types.dart';

/// Hard wire frame byte ceiling (256 KiB) inclusive of the full UTF-8 outer
/// `HubEnvelope` JSON (`ADR 0007 §2.3, §4.3`).
const int kMaxWirePageBytes = 262144;

/// Minimum remaining budget required to pack catalog entries inside
/// `session.snapshot` before falling back to `entries: []` +
/// `hasMoreBefore: true` (`ADR 0007 §4.3`).
const int kSnapshotMinEntriesBudgetBytes = 16384;

/// Running-entry catalog throttle window in milliseconds (`ADR 0007 §4.4, §4.6`).
const int kRunningCatalogThrottleMs = 250;

/// Maximum binary payload size (64 MiB) streamed over `node.file.stream.pull`
/// (`ADR 0007 §4.6`).
const int kMaxFileStreamBytes = 64 * 1024 * 1024;

/// Default maximum catalog entries returned per `session.entries.page` response.
const int kDefaultCatalogPageMaxEntries = 80;

/// Hard upper bound on `maxEntries` per `session.entries.page` response.
const int kHardCatalogPageMaxEntries = 200;

/// Hard per-page deadline enforced by the connection-wide single-flight page
/// scheduler (`ADR 0007 §2.4, §4.3`).
const Duration kPerPageDeadline = Duration(seconds: 15);

/// Exception thrown by catalog/detail projection or strict wire validation with
/// an associated [CatalogErrorCode].
final class CatalogProtocolException implements Exception {
  const CatalogProtocolException(this.code, this.message);

  final CatalogErrorCode code;
  final String message;

  @override
  String toString() => 'CatalogProtocolException(${code.wireName}): $message';
}

/// Closed set of normative error codes defined by ADR 0007 (`CatalogErrorCode`).
enum CatalogErrorCode {
  invalidPayload('invalid_payload', retryable: false),
  entryNotFound('entry_not_found', retryable: false),
  detailNotAvailable('detail_not_available', retryable: false),
  invalidCursor('invalid_cursor', retryable: false),
  assetNotFound('asset_not_found', retryable: false),
  assetTooLarge('asset_too_large', retryable: false),
  payloadTooLarge('payload_too_large', retryable: false),
  sessionNotFound('session_not_found', retryable: false),
  nodeOffline('node_offline', retryable: true),
  forbidden('forbidden', retryable: false),
  unsupportedType('unsupported_type', retryable: false),
  internalError('internal_error', retryable: true);

  const CatalogErrorCode(this.wireName, {required this.retryable});

  final String wireName;
  final bool retryable;

  static final Map<String, CatalogErrorCode> _byWire = <String, CatalogErrorCode>{
    for (final v in values) v.wireName: v,
  };

  static CatalogErrorCode? tryParse(String? raw) =>
      raw == null ? null : _byWire[raw.trim()];

  static CatalogErrorCode parseStrict(Object? raw, String field) {
    if (raw is String) {
      final parsed = _byWire[raw];
      if (parsed != null) return parsed;
    }
    throw FormatException('Invalid CatalogErrorCode for $field: $raw');
  }
}

/// Closed semantic category of a tool call projected into the catalog.
enum ToolCallKind {
  read('read'),
  edit('edit'),
  delete('delete'),
  move('move'),
  search('search'),
  execute('execute'),
  think('think'),
  fetch('fetch'),
  switchMode('switch_mode'),
  other('other');

  const ToolCallKind(this.wireName);

  final String wireName;

  static final Map<String, ToolCallKind> _byWire = <String, ToolCallKind>{
    for (final v in values) v.wireName: v,
  };

  /// Normalizes a raw ACP `ToolKind` string into the closed [ToolCallKind] enum
  /// for host-side projection.
  static ToolCallKind fromRaw(String? raw) {
    final norm = raw?.trim().toLowerCase() ?? '';
    return _byWire[norm] ?? ToolCallKind.other;
  }

  /// Strictly parses a wire `ToolCallKind` value (rejecting unknown values).
  static ToolCallKind parseStrict(Object? raw, String field) {
    if (raw is String) {
      final parsed = _byWire[raw];
      if (parsed != null) return parsed;
    }
    throw FormatException('Invalid ToolCallKind for $field: $raw');
  }
}

/// Closed classification of an on-demand detail payload part (`DetailKind`).
enum DetailKind {
  toolInput('tool_input'),
  toolOutput('tool_output'),
  diff('diff'),
  terminal('terminal'),
  thought('thought'),
  shellStdout('shell_stdout'),
  shellStderr('shell_stderr'),
  image('image');

  const DetailKind(this.wireName);

  final String wireName;

  static final Map<String, DetailKind> _byWire = <String, DetailKind>{
    for (final v in values) v.wireName: v,
  };

  static DetailKind parseStrict(Object? raw, String field) {
    if (raw is String) {
      final parsed = _byWire[raw];
      if (parsed != null) return parsed;
    }
    throw FormatException('Invalid DetailKind for $field: $raw');
  }
}

/// Closed set of first-party `polyglot_app` orchestration portal actions.
enum SessionPortalAction {
  createSession('create_session'),
  sendToSession('send_to_session'),
  readSession('read_session'),
  readSessionDiffs('read_session_diffs'),
  branchFanout('branch_fanout'),
  branchPeek('branch_peek'),
  branchReturn('branch_return');

  const SessionPortalAction(this.wireName);

  final String wireName;

  static final Map<String, SessionPortalAction> _byWire =
      <String, SessionPortalAction>{for (final v in values) v.wireName: v};

  static SessionPortalAction parseStrict(Object? raw, String field) {
    if (raw is String) {
      final parsed = _byWire[raw];
      if (parsed != null) return parsed;
    }
    throw FormatException('Invalid SessionPortalAction for $field: $raw');
  }
}

/// Closed execution outcome of a projected session portal.
enum SessionPortalOutcome {
  pending('pending'),
  ok('ok'),
  dispatched('dispatched'),
  queued('queued'),
  denied('denied'),
  failed('failed');

  const SessionPortalOutcome(this.wireName);

  final String wireName;

  static final Map<String, SessionPortalOutcome> _byWire =
      <String, SessionPortalOutcome>{for (final v in values) v.wireName: v};

  static SessionPortalOutcome parseStrict(Object? raw, String field) {
    if (raw is String) {
      final parsed = _byWire[raw];
      if (parsed != null) return parsed;
    }
    throw FormatException('Invalid SessionPortalOutcome for $field: $raw');
  }
}

/// Which text half (`old` or `new`) of a diff a [DiffTextSlice] describes.
enum DiffTextSection {
  old('old'),
  newSection('new');

  const DiffTextSection(this.wireName);

  final String wireName;

  static DiffTextSection parseStrict(Object? raw, String field) => switch (raw) {
    'old' => DiffTextSection.old,
    'new' => DiffTextSection.newSection,
    _ => throw FormatException('Invalid DiffTextSection for $field: $raw'),
  };
}

/// Wire encoding discriminator for `tool_input` and `tool_output` detail items.
enum DetailTextEncoding {
  json('json'),
  text('text');

  const DetailTextEncoding(this.wireName);

  final String wireName;

  static DetailTextEncoding parseStrict(Object? raw, String field) =>
      switch (raw) {
        'json' => DetailTextEncoding.json,
        'text' => DetailTextEncoding.text,
        _ => throw FormatException('Invalid DetailTextEncoding for $field: $raw'),
      };
}

/// Source field discriminator for `DetailPageItem.toolOutput` (`ADR 0007 §4.5`).
enum ToolOutputOrigin {
  rawOutput('raw_output'),
  contentText('content_text');

  const ToolOutputOrigin(this.wireName);

  final String wireName;

  static ToolOutputOrigin parseStrict(Object? raw, String field) =>
      switch (raw) {
        'raw_output' => ToolOutputOrigin.rawOutput,
        'content_text' => ToolOutputOrigin.contentText,
        _ => throw FormatException('Invalid ToolOutputOrigin for $field: $raw'),
      };
}

/// Closed interactive question presentation mode (`PendingQuestionPayload.mode`).
enum PendingQuestionMode {
  followUpPrompt('follow_up_prompt'),
  elicitationForm('elicitation_form'),
  elicitationUrl('elicitation_url');

  const PendingQuestionMode(this.wireName);

  final String wireName;

  static PendingQuestionMode parseStrict(Object? raw, String field) =>
      switch (raw) {
        'follow_up_prompt' => PendingQuestionMode.followUpPrompt,
        'elicitation_form' => PendingQuestionMode.elicitationForm,
        'elicitation_url' => PendingQuestionMode.elicitationUrl,
        _ => throw FormatException('Invalid PendingQuestionMode for $field: $raw'),
      };
}

// ---------------------------------------------------------------------------
// Strict JSON Parsing Primitives (Zero Legacy Fallback)
// ---------------------------------------------------------------------------

Map<String, Object?> _reqMap(Map<String, Object?> json, String key) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required object field "$key".');
  }
  final raw = json[key];
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) {
    return raw.map((k, v) => MapEntry(k.toString(), v));
  }
  throw FormatException('Field "$key" must be a JSON object.');
}

Map<String, Object?>? _optMap(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) {
    return raw.map((k, v) => MapEntry(k.toString(), v));
  }
  throw FormatException('Field "$key" must be a JSON object or null.');
}

Map<String, Object?>? _reqNullableMap(Map<String, Object?> json, String key) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required nullable field "$key".');
  }
  return _optMap(json, key);
}

String _reqString(
  Map<String, Object?> json,
  String key, {
  bool nonEmpty = false,
}) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required string field "$key".');
  }
  final raw = json[key];
  if (raw is! String) {
    throw FormatException('Field "$key" must be a string.');
  }
  if (nonEmpty && raw.isEmpty) {
    throw FormatException('Field "$key" must be non-empty.');
  }
  return raw;
}

String? _optString(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is String) return raw;
  throw FormatException('Field "$key" must be a string or null.');
}

String? _reqNullableString(Map<String, Object?> json, String key) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required nullable string field "$key".');
  }
  return _optString(json, key);
}

int _reqInt(Map<String, Object?> json, String key, {int? min}) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required integer field "$key".');
  }
  final raw = json[key];
  if (raw is! int) {
    throw FormatException('Field "$key" must be an integer.');
  }
  if (min != null && raw < min) {
    throw FormatException('Field "$key" must be >= $min (got $raw).');
  }
  return raw;
}

int? _optInt(Map<String, Object?> json, String key, {int? min}) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is! int) {
    throw FormatException('Field "$key" must be an integer or null.');
  }
  if (min != null && raw < min) {
    throw FormatException('Field "$key" must be >= $min (got $raw).');
  }
  return raw;
}

int? _reqNullableInt(Map<String, Object?> json, String key, {int? min}) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required nullable integer field "$key".');
  }
  return _optInt(json, key, min: min);
}

bool _reqBool(Map<String, Object?> json, String key) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required boolean field "$key".');
  }
  final raw = json[key];
  if (raw is! bool) {
    throw FormatException('Field "$key" must be a boolean.');
  }
  return raw;
}

bool? _optBool(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is bool) return raw;
  throw FormatException('Field "$key" must be a boolean or null.');
}

List<Object?> _reqList(Map<String, Object?> json, String key) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required array field "$key".');
  }
  final raw = json[key];
  if (raw is! List<Object?>) {
    if (raw is List) return List<Object?>.from(raw);
    throw FormatException('Field "$key" must be an array.');
  }
  return raw;
}

List<Object?>? _optList(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is List<Object?>) return raw;
  if (raw is List) return List<Object?>.from(raw);
  throw FormatException('Field "$key" must be an array or null.');
}

List<String> _parseStringList(List<Object?> list, String field) {
  final out = <String>[];
  for (final item in list) {
    if (item is! String) {
      throw FormatException('Array "$field" must contain only strings.');
    }
    out.add(item);
  }
  return List<String>.unmodifiable(out);
}

List<Map<String, Object?>> _parseMapList(List<Object?> list, String field) {
  final out = <Map<String, Object?>>[];
  for (final item in list) {
    if (item is Map<String, Object?>) {
      out.add(item);
    } else if (item is Map) {
      out.add(item.map((k, v) => MapEntry(k.toString(), v)));
    } else {
      throw FormatException('Array "$field" must contain only JSON objects.');
    }
  }
  return List<Map<String, Object?>>.unmodifiable(out);
}

void _forbidKeys(
  Map<String, Object?> json,
  List<String> forbidden,
  String context,
) {
  for (final key in forbidden) {
    if (json.containsKey(key)) {
      throw FormatException(
        'Forbidden legacy heavy field "$key" present in $context.',
      );
    }
  }
}

void _validateNoInlineAttachmentBytes(List<Map<String, Object?>> attachments) {
  for (final att in attachments) {
    if (att.containsKey('bytesBase64')) {
      throw const FormatException(
        'Forbidden inline bytesBase64 present in wire attachment summary.',
      );
    }
  }
}

// ---------------------------------------------------------------------------
// Core Slice, Cursor, Summary & Portal Value Types
// ---------------------------------------------------------------------------

/// UTF-8 scalar-boundary byte range descriptor for lossless multi-page text delivery.
@immutable
final class TextByteSlice {
  const TextByteSlice({
    required this.offsetBytes,
    required this.lengthBytes,
    required this.totalBytes,
    required this.isComplete,
  });

  factory TextByteSlice.fullByteLength(int byteLength) => TextByteSlice(
    offsetBytes: 0,
    lengthBytes: byteLength,
    totalBytes: byteLength,
    isComplete: true,
  );

  factory TextByteSlice.fromJson(Map<String, Object?> json) {
    final offset = _reqInt(json, 'offsetBytes', min: 0);
    final length = _reqInt(json, 'lengthBytes', min: 0);
    final total = _reqInt(json, 'totalBytes', min: 0);
    final isComplete = _reqBool(json, 'isComplete');
    if (offset + length > total) {
      throw FormatException(
        'TextByteSlice out of bounds: offset=$offset + length=$length > total=$total.',
      );
    }
    return TextByteSlice(
      offsetBytes: offset,
      lengthBytes: length,
      totalBytes: total,
      isComplete: isComplete,
    );
  }

  final int offsetBytes;
  final int lengthBytes;
  final int totalBytes;
  final bool isComplete;

  int get endBytes => offsetBytes + lengthBytes;

  Map<String, Object?> toJson() => <String, Object?>{
    'offsetBytes': offsetBytes,
    'lengthBytes': lengthBytes,
    'totalBytes': totalBytes,
    'isComplete': isComplete,
  };

  @override
  bool operator ==(Object other) =>
      other is TextByteSlice &&
      other.offsetBytes == offsetBytes &&
      other.lengthBytes == lengthBytes &&
      other.totalBytes == totalBytes &&
      other.isComplete == isComplete;

  @override
  int get hashCode => Object.hash(offsetBytes, lengthBytes, totalBytes, isComplete);
}

/// UTF-8 scalar-boundary byte range descriptor for paginating large diff payloads.
@immutable
final class DiffTextSlice {
  const DiffTextSlice({
    required this.section,
    required this.offsetBytes,
    required this.lengthBytes,
    required this.totalOldBytes,
    required this.totalNewBytes,
    required this.isComplete,
  });

  factory DiffTextSlice.fromJson(Map<String, Object?> json) {
    if (!json.containsKey('section')) {
      throw const FormatException('Missing required field "section".');
    }
    return DiffTextSlice(
      section: DiffTextSection.parseStrict(json['section'], 'slice.section'),
      offsetBytes: _reqInt(json, 'offsetBytes', min: 0),
      lengthBytes: _reqInt(json, 'lengthBytes', min: 0),
      totalOldBytes: _reqInt(json, 'totalOldBytes', min: 0),
      totalNewBytes: _reqInt(json, 'totalNewBytes', min: 0),
      isComplete: _reqBool(json, 'isComplete'),
    );
  }

  final DiffTextSection section;
  final int offsetBytes;
  final int lengthBytes;
  final int totalOldBytes;
  final int totalNewBytes;
  final bool isComplete;

  Map<String, Object?> toJson() => <String, Object?>{
    'section': section.wireName,
    'offsetBytes': offsetBytes,
    'lengthBytes': lengthBytes,
    'totalOldBytes': totalOldBytes,
    'totalNewBytes': totalNewBytes,
    'isComplete': isComplete,
  };

  @override
  bool operator ==(Object other) =>
      other is DiffTextSlice &&
      other.section == section &&
      other.offsetBytes == offsetBytes &&
      other.lengthBytes == lengthBytes &&
      other.totalOldBytes == totalOldBytes &&
      other.totalNewBytes == totalNewBytes &&
      other.isComplete == isComplete;

  @override
  int get hashCode => Object.hash(
    section,
    offsetBytes,
    lengthBytes,
    totalOldBytes,
    totalNewBytes,
    isComplete,
  );
}

/// Composite reverse-pagination cursor for `session.snapshot` and
/// `session.entries.page`.
@immutable
final class CatalogPageCursor {
  const CatalogPageCursor({required this.entrySeq, this.textEndByte});

  factory CatalogPageCursor.fromJson(Map<String, Object?> json) {
    final entrySeq = _reqInt(json, 'entrySeq', min: 0);
    final textEndByte = _reqNullableInt(json, 'textEndByte', min: 0);
    return CatalogPageCursor(entrySeq: entrySeq, textEndByte: textEndByte);
  }

  final int entrySeq;
  final int? textEndByte;

  Map<String, Object?> toJson() => <String, Object?>{
    'entrySeq': entrySeq,
    'textEndByte': textEndByte,
  };

  @override
  bool operator ==(Object other) =>
      other is CatalogPageCursor &&
      other.entrySeq == entrySeq &&
      other.textEndByte == textEndByte;

  @override
  int get hashCode => Object.hash(entrySeq, textEndByte);
}

/// Composite forward-pagination cursor for `session.entry.detail.get`.
@immutable
final class DetailPageCursor {
  const DetailPageCursor({
    required this.partIndex,
    required this.partGeneration,
    required this.byteOffset,
  });

  factory DetailPageCursor.fromJson(Map<String, Object?> json) =>
      DetailPageCursor(
        partIndex: _reqInt(json, 'partIndex', min: 0),
        partGeneration: _reqString(json, 'partGeneration', nonEmpty: true),
        byteOffset: _reqInt(json, 'byteOffset', min: 0),
      );

  final int partIndex;
  final String partGeneration;
  final int byteOffset;

  Map<String, Object?> toJson() => <String, Object?>{
    'partIndex': partIndex,
    'partGeneration': partGeneration,
    'byteOffset': byteOffset,
  };

  @override
  bool operator ==(Object other) =>
      other is DetailPageCursor &&
      other.partIndex == partIndex &&
      other.partGeneration == partGeneration &&
      other.byteOffset == byteOffset;

  @override
  int get hashCode => Object.hash(partIndex, partGeneration, byteOffset);
}

/// Catalog-level summary of one available on-demand detail category.
@immutable
final class DetailPartSummary {
  const DetailPartSummary({
    required this.kind,
    required this.byteSize,
    required this.count,
  });

  factory DetailPartSummary.fromJson(Map<String, Object?> json) {
    if (!json.containsKey('kind')) {
      throw const FormatException('Missing required field "kind".');
    }
    return DetailPartSummary(
      kind: DetailKind.parseStrict(json['kind'], 'details[].kind'),
      byteSize: _reqInt(json, 'byteSize', min: 0),
      count: _reqInt(json, 'count', min: 1),
    );
  }

  final DetailKind kind;
  final int byteSize;
  final int count;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireName,
    'byteSize': byteSize,
    'count': count,
  };

  @override
  bool operator ==(Object other) =>
      other is DetailPartSummary &&
      other.kind == kind &&
      other.byteSize == byteSize &&
      other.count == count;

  @override
  int get hashCode => Object.hash(kind, byteSize, count);
}

/// Catalog-level file mutation summary emitted without diff text.
@immutable
final class ToolFileChangeSummary {
  const ToolFileChangeSummary({
    required this.path,
    required this.addedLines,
    required this.removedLines,
    required this.isDeleted,
  });

  factory ToolFileChangeSummary.fromJson(Map<String, Object?> json) =>
      ToolFileChangeSummary(
        path: _reqString(json, 'path', nonEmpty: true),
        addedLines: _reqInt(json, 'addedLines', min: 0),
        removedLines: _reqInt(json, 'removedLines', min: 0),
        isDeleted: _reqBool(json, 'isDeleted'),
      );

  final String path;
  final int addedLines;
  final int removedLines;
  final bool isDeleted;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'addedLines': addedLines,
    'removedLines': removedLines,
    'isDeleted': isDeleted,
  };

  @override
  bool operator ==(Object other) =>
      other is ToolFileChangeSummary &&
      other.path == path &&
      other.addedLines == addedLines &&
      other.removedLines == removedLines &&
      other.isDeleted == isDeleted;

  @override
  int get hashCode => Object.hash(path, addedLines, removedLines, isDeleted);
}

/// Side-branch reference nested inside [SessionPortalMeta].
@immutable
final class SessionPortalBranchRef {
  const SessionPortalBranchRef({
    required this.branchId,
    this.agentProfileId,
    this.title,
  });

  factory SessionPortalBranchRef.fromJson(Map<String, Object?> json) =>
      SessionPortalBranchRef(
        branchId: _reqString(json, 'branchId', nonEmpty: true),
        agentProfileId: _optString(json, 'agentProfileId'),
        title: _optString(json, 'title'),
      );

  final String branchId;
  final String? agentProfileId;
  final String? title;

  Map<String, Object?> toJson() => <String, Object?>{
    'branchId': branchId,
    'agentProfileId': ?agentProfileId,
    'title': ?title,
  };

  @override
  bool operator ==(Object other) =>
      other is SessionPortalBranchRef &&
      other.branchId == branchId &&
      other.agentProfileId == agentProfileId &&
      other.title == title;

  @override
  int get hashCode => Object.hash(branchId, agentProfileId, title);
}

/// Strongly-typed navigation metadata projected from first-party `polyglot_app`
/// MCP calls so collapsed portal cards render with zero detail fetches.
@immutable
final class SessionPortalMeta {
  const SessionPortalMeta({
    required this.action,
    required this.outcome,
    this.targetSessionId,
    this.targetNodeId,
    this.targetNodeName,
    this.targetTitle,
    this.branchId,
    this.branches = const <SessionPortalBranchRef>[],
    this.diffCount,
  });

  factory SessionPortalMeta.fromJson(Map<String, Object?> json) {
    if (!json.containsKey('action') || !json.containsKey('outcome')) {
      throw const FormatException(
        'SessionPortalMeta requires "action" and "outcome".',
      );
    }
    final rawBranches = _optList(json, 'branches');
    final branches = rawBranches == null
        ? const <SessionPortalBranchRef>[]
        : _parseMapList(rawBranches, 'portal.branches')
              .map(SessionPortalBranchRef.fromJson)
              .toList(growable: false);
    return SessionPortalMeta(
      action: SessionPortalAction.parseStrict(json['action'], 'portal.action'),
      outcome: SessionPortalOutcome.parseStrict(
        json['outcome'],
        'portal.outcome',
      ),
      targetSessionId: _optString(json, 'targetSessionId'),
      targetNodeId: _optString(json, 'targetNodeId'),
      targetNodeName: _optString(json, 'targetNodeName'),
      targetTitle: _optString(json, 'targetTitle'),
      branchId: _optString(json, 'branchId'),
      branches: List<SessionPortalBranchRef>.unmodifiable(branches),
      diffCount: _optInt(json, 'diffCount', min: 0),
    );
  }

  final SessionPortalAction action;
  final SessionPortalOutcome outcome;
  final String? targetSessionId;
  final String? targetNodeId;
  final String? targetNodeName;
  final String? targetTitle;
  final String? branchId;
  final List<SessionPortalBranchRef> branches;
  final int? diffCount;

  Map<String, Object?> toJson() => <String, Object?>{
    'action': action.wireName,
    'outcome': outcome.wireName,
    'targetSessionId': ?targetSessionId,
    'targetNodeId': ?targetNodeId,
    'targetNodeName': ?targetNodeName,
    'targetTitle': ?targetTitle,
    'branchId': ?branchId,
    if (branches.isNotEmpty)
      'branches': branches.map((b) => b.toJson()).toList(growable: false),
    'diffCount': ?diffCount,
  };
}

// ---------------------------------------------------------------------------
// Entry Asset Source & File Stream Pull Request
// ---------------------------------------------------------------------------

/// Identifies a binary asset stored inside a transcript entry on the owning Node.
@immutable
final class EntryAssetSource {
  const EntryAssetSource({
    required this.sessionId,
    required this.entryId,
    this.traceEntryId,
    required this.assetId,
  });

  factory EntryAssetSource.fromJson(Map<String, Object?> json) {
    final kind = _reqString(json, 'kind');
    if (kind != 'entry_asset') {
      throw FormatException(
        'EntryAssetSource.kind must be "entry_asset" (got "$kind").',
      );
    }
    return EntryAssetSource(
      sessionId: _reqString(json, 'sessionId', nonEmpty: true),
      entryId: _reqString(json, 'entryId', nonEmpty: true),
      traceEntryId: _reqNullableString(json, 'traceEntryId'),
      assetId: _reqString(json, 'assetId', nonEmpty: true),
    );
  }

  final String sessionId;
  final String entryId;
  final String? traceEntryId;
  final String assetId;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': 'entry_asset',
    'sessionId': sessionId,
    'entryId': entryId,
    'traceEntryId': traceEntryId,
    'assetId': assetId,
  };

  @override
  bool operator ==(Object other) =>
      other is EntryAssetSource &&
      other.sessionId == sessionId &&
      other.entryId == entryId &&
      other.traceEntryId == traceEntryId &&
      other.assetId == assetId;

  @override
  int get hashCode => Object.hash(sessionId, entryId, traceEntryId, assetId);
}

/// Typed source union for `node.file.stream.pull` (`path` | `entry_asset`).
@immutable
sealed class NodeFileStreamSource {
  const NodeFileStreamSource();

  factory NodeFileStreamSource.fromJson(Map<String, Object?> json) {
    final kind = _reqString(json, 'kind');
    return switch (kind) {
      'path' => PathFileStreamSource(
        path: _reqString(json, 'path', nonEmpty: true),
        workspacePath: _optString(json, 'workspacePath'),
      ),
      'entry_asset' => EntryAssetFileStreamSource(
        source: EntryAssetSource.fromJson(json),
      ),
      _ => throw FormatException('Unknown NodeFileStreamSource.kind: "$kind".'),
    };
  }

  Map<String, Object?> toJson();
}

@immutable
final class PathFileStreamSource extends NodeFileStreamSource {
  const PathFileStreamSource({required this.path, this.workspacePath});

  final String path;
  final String? workspacePath;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': 'path',
    'path': path,
    'workspacePath': ?workspacePath,
  };
}

@immutable
final class EntryAssetFileStreamSource extends NodeFileStreamSource {
  const EntryAssetFileStreamSource({required this.source});

  final EntryAssetSource source;

  @override
  Map<String, Object?> toJson() => source.toJson();
}

/// Strict `node.file.stream.pull` reverse pull command (`ADR 0007 §4.6`).
///
/// Rejects legacy payloads that omit the typed `source` union.
@immutable
final class NodeFileStreamPullRequest {
  const NodeFileStreamPullRequest({
    required this.streamId,
    required this.source,
    this.maxWidth,
    this.ifNoneMatch,
  });

  factory NodeFileStreamPullRequest.fromJson(Map<String, Object?> json) {
    _forbidKeys(
      json,
      const <String>['path', 'workspacePath'],
      'node.file.stream.pull (legacy flat fields forbidden)',
    );
    return NodeFileStreamPullRequest(
      streamId: _reqString(json, 'streamId', nonEmpty: true),
      source: NodeFileStreamSource.fromJson(_reqMap(json, 'source')),
      maxWidth: _optInt(json, 'maxWidth', min: 1),
      ifNoneMatch: _optString(json, 'ifNoneMatch'),
    );
  }

  final String streamId;
  final NodeFileStreamSource source;
  final int? maxWidth;
  final String? ifNoneMatch;

  Map<String, Object?> toJson() => <String, Object?>{
    'streamId': streamId,
    'source': source.toJson(),
    'maxWidth': ?maxWidth,
    'ifNoneMatch': ?ifNoneMatch,
  };
}

// ---------------------------------------------------------------------------
// Subagent Lifecycle Metadata (ACP Subagent Sessions & AGY Flat-Stream)
// ---------------------------------------------------------------------------

/// Lifecycle state of an in-provider subagent tracked by `polyglot-acpd`
/// (`PLG-24` / `PLG-25`).
enum SubagentStatus {
  running('running'),
  idle('idle'),
  completed('completed'),
  failed('failed'),
  cancelled('cancelled');

  const SubagentStatus(this.wireName);

  /// Canonical Hub Protocol v1 wire discriminator.
  final String wireName;

  /// Whether this subagent is currently executing.
  bool get isRunning => this == SubagentStatus.running;

  /// Whether this subagent has reached a terminal state.
  bool get isTerminal =>
      this == SubagentStatus.completed ||
      this == SubagentStatus.failed ||
      this == SubagentStatus.cancelled;

  static final Map<String, SubagentStatus> _byWire = <String, SubagentStatus>{
    for (final v in values) v.wireName: v,
  };

  /// Strictly parses a wire `SubagentStatus` string, throwing on unknown values.
  static SubagentStatus parseStrict(Object? raw, String field) {
    if (raw is String) {
      final parsed = _byWire[raw];
      if (parsed != null) return parsed;
    }
    throw FormatException('Invalid SubagentStatus for $field: $raw');
  }

  /// Lenient wire parser used when hydrating persisted or legacy records.
  static SubagentStatus fromWire(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'running' => SubagentStatus.running,
        'idle' => SubagentStatus.idle,
        'completed' => SubagentStatus.completed,
        'failed' || 'error' => SubagentStatus.failed,
        'cancelled' || 'canceled' => SubagentStatus.cancelled,
        _ => SubagentStatus.idle,
      };
}

/// UTF-8 byte ceiling for `SubagentRecord.title` on catalog wire frames.
const int kMaxSubagentTitleBytes = 256;

/// UTF-8 byte ceiling for `SubagentRecord.description` on catalog wire frames.
const int kMaxSubagentDescriptionBytes = 512;

/// UTF-8 byte ceiling for `SubagentRecord.cwd` on catalog wire frames.
const int kMaxSubagentCwdBytes = 512;

/// Maximum number of [SubagentRecord] items carried in a single catalog wire
/// frame (`session.snapshot` / `subagents_replace`), mirroring `acpd-core`.
const int kMaxCatalogSubagents = 64;

/// Truncates [input] to at most [maxBytes] UTF-8 bytes without splitting a
/// Unicode scalar value.
String _truncateUtf8Scalar(String input, int maxBytes) {
  if (maxBytes <= 0) return '';
  final encoded = utf8.encode(input);
  if (encoded.length <= maxBytes) return input;
  var cut = maxBytes;
  while (cut > 0 && (encoded[cut] & 0xC0) == 0x80) {
    cut--;
  }
  return utf8.decode(encoded.sublist(0, cut), allowMalformed: true);
}

String? _boundOptionalSubagentField(String? raw, int maxBytes) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  return _truncateUtf8Scalar(trimmed, maxBytes);
}

/// Enforces per-field UTF-8 byte ceilings on a single [SubagentRecord].
SubagentRecord sanitizeSubagentRecord(SubagentRecord record) => SubagentRecord(
  id: record.id.trim(),
  title: _boundOptionalSubagentField(record.title, kMaxSubagentTitleBytes),
  description: _boundOptionalSubagentField(
    record.description,
    kMaxSubagentDescriptionBytes,
  ),
  status: record.status,
  parentToolCallId: _boundOptionalSubagentField(
    record.parentToolCallId,
    kMaxSubagentTitleBytes,
  ),
  cwd: _boundOptionalSubagentField(record.cwd, kMaxSubagentCwdBytes),
  startedAt: record.startedAt,
  completedAt: record.completedAt,
  entryCount: record.entryCount < 0 ? 0 : record.entryCount,
);

/// Bounds a session's [SubagentRecord] list to [maxCount] entries while
/// prioritizing active (`running`/`idle`) subagents first and retaining the
/// most recent settled records, preserving original chronological order.
List<SubagentRecord> boundCatalogSubagents(
  List<SubagentRecord> subagents, {
  int maxCount = kMaxCatalogSubagents,
}) {
  if (maxCount <= 0 || subagents.isEmpty) return const <SubagentRecord>[];
  final sanitized = <SubagentRecord>[
    for (final s in subagents)
      if (s.id.trim().isNotEmpty) sanitizeSubagentRecord(s),
  ];
  if (sanitized.length <= maxCount) {
    return List<SubagentRecord>.unmodifiable(sanitized);
  }
  final keep = <int>{};
  // 1. Prefer active (`running`, then `idle`) from most recent backwards.
  for (var i = sanitized.length - 1; i >= 0 && keep.length < maxCount; i--) {
    if (sanitized[i].status.isRunning) keep.add(i);
  }
  for (var i = sanitized.length - 1; i >= 0 && keep.length < maxCount; i--) {
    if (sanitized[i].status == SubagentStatus.idle) keep.add(i);
  }
  // 2. Fill remaining budget with most-recent settled records.
  for (var i = sanitized.length - 1; i >= 0 && keep.length < maxCount; i--) {
    keep.add(i);
  }
  final keptIndices = keep.toList()..sort();
  return List<SubagentRecord>.unmodifiable(<SubagentRecord>[
    for (final idx in keptIndices) sanitized[idx],
  ]);
}

/// Session-scoped metadata record describing one in-provider subagent spawned
/// inside a parent session (`hub-protocol-v1.schema.json#/$defs/SubagentRecord`).
@immutable
final class SubagentRecord {
  const SubagentRecord({
    required this.id,
    this.title,
    this.description,
    this.status = SubagentStatus.idle,
    this.parentToolCallId,
    this.cwd,
    this.startedAt,
    this.completedAt,
    this.entryCount = 0,
  });

  factory SubagentRecord.fromJson(Map<String, Object?> json) => SubagentRecord(
    id: _reqString(json, 'id', nonEmpty: true),
    title: _optString(json, 'title'),
    description: _optString(json, 'description'),
    status: json['status'] == null
        ? SubagentStatus.idle
        : SubagentStatus.parseStrict(json['status'], 'SubagentRecord.status'),
    parentToolCallId: _optString(json, 'parentToolCallId'),
    cwd: _optString(json, 'cwd'),
    startedAt: _optString(json, 'startedAt'),
    completedAt: _optString(json, 'completedAt'),
    entryCount: _optInt(json, 'entryCount', min: 0) ?? 0,
  );

  /// Stable child subagent identifier (child ACP session ID or provider UUID).
  final String id;

  /// Optional short display title advertised by the provider or parent tool.
  final String? title;

  /// Optional brief task summary or role description.
  final String? description;

  /// Current lifecycle state managed by `acpd-core`.
  final SubagentStatus status;

  /// Parent tool call ID that launched this subagent, when correlated.
  final String? parentToolCallId;

  /// Optional working directory scoped to this subagent.
  final String? cwd;

  /// RFC 3339 timestamp recorded when the subagent first became active.
  final String? startedAt;

  /// RFC 3339 timestamp recorded when the subagent settled.
  final String? completedAt;

  /// Number of non-detached transcript entries attributed to this subagent.
  final int entryCount;

  /// Human-friendly display label falling back to a short ID prefix.
  String get displayLabel {
    final t = title?.trim();
    if (t != null && t.isNotEmpty) return t;
    final d = description?.trim();
    if (d != null && d.isNotEmpty) {
      return d.length <= 36 ? d : '${d.substring(0, 36)}…';
    }
    return id.length <= 8 ? id : id.substring(0, 8);
  }

  SubagentRecord copyWith({
    String? title,
    String? description,
    SubagentStatus? status,
    String? parentToolCallId,
    String? cwd,
    String? startedAt,
    String? completedAt,
    int? entryCount,
  }) => SubagentRecord(
    id: id,
    title: title ?? this.title,
    description: description ?? this.description,
    status: status ?? this.status,
    parentToolCallId: parentToolCallId ?? this.parentToolCallId,
    cwd: cwd ?? this.cwd,
    startedAt: startedAt ?? this.startedAt,
    completedAt: completedAt ?? this.completedAt,
    entryCount: entryCount ?? this.entryCount,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': ?title,
    'description': ?description,
    'status': status.wireName,
    'parentToolCallId': ?parentToolCallId,
    'cwd': ?cwd,
    'startedAt': ?startedAt,
    'completedAt': ?completedAt,
    'entryCount': entryCount,
  };

  @override
  bool operator ==(Object other) =>
      other is SubagentRecord &&
      other.id == id &&
      other.title == title &&
      other.description == description &&
      other.status == status &&
      other.parentToolCallId == parentToolCallId &&
      other.cwd == cwd &&
      other.startedAt == startedAt &&
      other.completedAt == completedAt &&
      other.entryCount == entryCount;

  @override
  int get hashCode => Object.hash(
    id,
    title,
    description,
    status,
    parentToolCallId,
    cwd,
    startedAt,
    completedAt,
    entryCount,
  );
}

