part of 'hub_catalog_types.dart';

// ---------------------------------------------------------------------------
// Detail Target & Paginated Detail Items
// ---------------------------------------------------------------------------

/// Target selector for `session.entry.detail.get` and `.result`.
@immutable
sealed class DetailTarget {
  const DetailTarget();

  factory DetailTarget.fromJson(Map<String, Object?> json) {
    final kind = _reqString(json, 'kind');
    return switch (kind) {
      'entry' => EntryDetailTarget(
        entryId: _reqString(json, 'entryId', nonEmpty: true),
        traceEntryId: _reqNullableString(json, 'traceEntryId'),
      ),
      'approval' => ApprovalDetailTarget(
        approvalId: _reqString(json, 'approvalId', nonEmpty: true),
      ),
      _ => throw FormatException('Unknown DetailTarget.kind: "$kind".'),
    };
  }

  String get cacheKey;

  Map<String, Object?> toJson();
}

@immutable
final class EntryDetailTarget extends DetailTarget {
  const EntryDetailTarget({required this.entryId, this.traceEntryId});

  final String entryId;
  final String? traceEntryId;

  @override
  String get cacheKey =>
      traceEntryId == null ? 'entry:$entryId' : 'entry:$entryId/$traceEntryId';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': 'entry',
    'entryId': entryId,
    'traceEntryId': traceEntryId,
  };

  @override
  bool operator ==(Object other) =>
      other is EntryDetailTarget &&
      other.entryId == entryId &&
      other.traceEntryId == traceEntryId;

  @override
  int get hashCode => Object.hash(entryId, traceEntryId);
}

@immutable
final class ApprovalDetailTarget extends DetailTarget {
  const ApprovalDetailTarget({required this.approvalId});

  final String approvalId;

  @override
  String get cacheKey => 'approval:$approvalId';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': 'approval',
    'approvalId': approvalId,
  };

  @override
  bool operator ==(Object other) =>
      other is ApprovalDetailTarget && other.approvalId == approvalId;

  @override
  int get hashCode => approvalId.hashCode;
}

/// Paginated detail item returned inside `session.entry.detail.result` or
/// `approval.requested`.
@immutable
sealed class DetailPageItem {
  const DetailPageItem({
    required this.partIndex,
    required this.partGeneration,
    required this.replaced,
  });

  factory DetailPageItem.fromJson(Map<String, Object?> json) {
    final kind = DetailKind.parseStrict(json['kind'], 'DetailPageItem.kind');
    final partIndex = _reqInt(json, 'partIndex', min: 0);
    final partGeneration = _reqString(json, 'partGeneration', nonEmpty: true);
    final replaced = _reqBool(json, 'replaced');
    return switch (kind) {
      DetailKind.toolInput => ToolInputDetailItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        encoding: DetailTextEncoding.parseStrict(
          json['encoding'],
          'tool_input.encoding',
        ),
        data: _reqString(json, 'data'),
        slice: TextByteSlice.fromJson(_reqMap(json, 'slice')),
      ),
      DetailKind.toolOutput => ToolOutputDetailItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        origin: ToolOutputOrigin.parseStrict(
          json['origin'],
          'tool_output.origin',
        ),
        encoding: DetailTextEncoding.parseStrict(
          json['encoding'],
          'tool_output.encoding',
        ),
        data: _reqString(json, 'data'),
        slice: TextByteSlice.fromJson(_reqMap(json, 'slice')),
      ),
      DetailKind.diff => DiffDetailItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        path: _reqString(json, 'path', nonEmpty: true),
        isDeleted: _reqBool(json, 'isDeleted'),
        addedLines: _reqInt(json, 'addedLines', min: 0),
        removedLines: _reqInt(json, 'removedLines', min: 0),
        oldText: _reqNullableString(json, 'oldText'),
        newText: _reqString(json, 'newText'),
        slice: DiffTextSlice.fromJson(_reqMap(json, 'slice')),
      ),
      DetailKind.terminal => TerminalDetailItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        terminalId: _reqString(json, 'terminalId'),
        command: _reqNullableString(json, 'command'),
        exitCode: _reqNullableInt(json, 'exitCode'),
        output: _reqString(json, 'output'),
        slice: TextByteSlice.fromJson(_reqMap(json, 'slice')),
      ),
      DetailKind.thought => ThoughtDetailItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        text: _reqString(json, 'text'),
        slice: TextByteSlice.fromJson(_reqMap(json, 'slice')),
      ),
      DetailKind.shellStdout => ShellStdoutDetailItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        data: _reqString(json, 'data'),
        slice: TextByteSlice.fromJson(_reqMap(json, 'slice')),
      ),
      DetailKind.shellStderr => ShellStderrDetailItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        data: _reqString(json, 'data'),
        slice: TextByteSlice.fromJson(_reqMap(json, 'slice')),
      ),
      DetailKind.image => () {
        _forbidKeys(
          json,
          const <String>['data', 'bytesBase64'],
          'DetailPageItem.image',
        );
        return ImageDetailItem(
          partIndex: partIndex,
          partGeneration: partGeneration,
          replaced: replaced,
          assetId: _reqString(json, 'assetId', nonEmpty: true),
          mimeType: _reqString(json, 'mimeType', nonEmpty: true),
          byteSize: _reqInt(json, 'byteSize', min: 0),
          width: _optInt(json, 'width', min: 1),
          height: _optInt(json, 'height', min: 1),
          sha256: _optString(json, 'sha256'),
          source: EntryAssetSource.fromJson(_reqMap(json, 'source')),
        );
      }(),
    };
  }

  final int partIndex;
  final String partGeneration;
  final bool replaced;

  DetailKind get kind;

  Map<String, Object?> toJson();
}

@immutable
final class ToolInputDetailItem extends DetailPageItem {
  const ToolInputDetailItem({
    required super.partIndex,
    required super.partGeneration,
    required super.replaced,
    required this.encoding,
    required this.data,
    required this.slice,
  });

  final DetailTextEncoding encoding;
  final String data;
  final TextByteSlice slice;

  @override
  DetailKind get kind => DetailKind.toolInput;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireName,
    'partIndex': partIndex,
    'partGeneration': partGeneration,
    'replaced': replaced,
    'encoding': encoding.wireName,
    'data': data,
    'slice': slice.toJson(),
  };
}

@immutable
final class ToolOutputDetailItem extends DetailPageItem {
  const ToolOutputDetailItem({
    required super.partIndex,
    required super.partGeneration,
    required super.replaced,
    required this.origin,
    required this.encoding,
    required this.data,
    required this.slice,
  });

  final ToolOutputOrigin origin;
  final DetailTextEncoding encoding;
  final String data;
  final TextByteSlice slice;

  @override
  DetailKind get kind => DetailKind.toolOutput;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireName,
    'partIndex': partIndex,
    'partGeneration': partGeneration,
    'replaced': replaced,
    'origin': origin.wireName,
    'encoding': encoding.wireName,
    'data': data,
    'slice': slice.toJson(),
  };
}

@immutable
final class DiffDetailItem extends DetailPageItem {
  const DiffDetailItem({
    required super.partIndex,
    required super.partGeneration,
    required super.replaced,
    required this.path,
    required this.isDeleted,
    required this.addedLines,
    required this.removedLines,
    required this.oldText,
    required this.newText,
    required this.slice,
  });

  final String path;
  final bool isDeleted;
  final int addedLines;
  final int removedLines;
  final String? oldText;
  final String newText;
  final DiffTextSlice slice;

  @override
  DetailKind get kind => DetailKind.diff;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireName,
    'partIndex': partIndex,
    'partGeneration': partGeneration,
    'replaced': replaced,
    'path': path,
    'isDeleted': isDeleted,
    'addedLines': addedLines,
    'removedLines': removedLines,
    'oldText': oldText,
    'newText': newText,
    'slice': slice.toJson(),
  };
}

@immutable
final class TerminalDetailItem extends DetailPageItem {
  const TerminalDetailItem({
    required super.partIndex,
    required super.partGeneration,
    required super.replaced,
    required this.terminalId,
    required this.command,
    required this.exitCode,
    required this.output,
    required this.slice,
  });

  final String terminalId;
  final String? command;
  final int? exitCode;
  final String output;
  final TextByteSlice slice;

  @override
  DetailKind get kind => DetailKind.terminal;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireName,
    'partIndex': partIndex,
    'partGeneration': partGeneration,
    'replaced': replaced,
    'terminalId': terminalId,
    'command': command,
    'exitCode': exitCode,
    'output': output,
    'slice': slice.toJson(),
  };
}

@immutable
final class ThoughtDetailItem extends DetailPageItem {
  const ThoughtDetailItem({
    required super.partIndex,
    required super.partGeneration,
    required super.replaced,
    required this.text,
    required this.slice,
  });

  final String text;
  final TextByteSlice slice;

  @override
  DetailKind get kind => DetailKind.thought;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireName,
    'partIndex': partIndex,
    'partGeneration': partGeneration,
    'replaced': replaced,
    'text': text,
    'slice': slice.toJson(),
  };
}

@immutable
final class ShellStdoutDetailItem extends DetailPageItem {
  const ShellStdoutDetailItem({
    required super.partIndex,
    required super.partGeneration,
    required super.replaced,
    required this.data,
    required this.slice,
  });

  final String data;
  final TextByteSlice slice;

  @override
  DetailKind get kind => DetailKind.shellStdout;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireName,
    'partIndex': partIndex,
    'partGeneration': partGeneration,
    'replaced': replaced,
    'data': data,
    'slice': slice.toJson(),
  };
}

@immutable
final class ShellStderrDetailItem extends DetailPageItem {
  const ShellStderrDetailItem({
    required super.partIndex,
    required super.partGeneration,
    required super.replaced,
    required this.data,
    required this.slice,
  });

  final String data;
  final TextByteSlice slice;

  @override
  DetailKind get kind => DetailKind.shellStderr;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireName,
    'partIndex': partIndex,
    'partGeneration': partGeneration,
    'replaced': replaced,
    'data': data,
    'slice': slice.toJson(),
  };
}

@immutable
final class ImageDetailItem extends DetailPageItem {
  const ImageDetailItem({
    required super.partIndex,
    required super.partGeneration,
    required super.replaced,
    required this.assetId,
    required this.mimeType,
    required this.byteSize,
    this.width,
    this.height,
    this.sha256,
    required this.source,
  });

  final String assetId;
  final String mimeType;
  final int byteSize;
  final int? width;
  final int? height;
  final String? sha256;
  final EntryAssetSource source;

  @override
  DetailKind get kind => DetailKind.image;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireName,
    'partIndex': partIndex,
    'partGeneration': partGeneration,
    'replaced': replaced,
    'assetId': assetId,
    'mimeType': mimeType,
    'byteSize': byteSize,
    'width': ?width,
    'height': ?height,
    'sha256': ?sha256,
    'source': source.toJson(),
  };
}

// ---------------------------------------------------------------------------
// Catalog Entries & Landed Trace Entries
// ---------------------------------------------------------------------------

/// Catalog-only frozen trace entry nested inside `AssistantMessageCatalogEntry`.
@immutable
sealed class LandedTraceCatalogEntry {
  const LandedTraceCatalogEntry({
    required this.id,
    required this.seq,
    required this.timestamp,
    required this.details,
    required this.detailTag,
    this.agentId,
    this.branchId,
    this.detached = false,
    this.detachedAtEpoch,
  });

  factory LandedTraceCatalogEntry.fromJson(Map<String, Object?> json) {
    final type = _reqString(json, 'type');
    return switch (type) {
      'thought' => () {
        _forbidKeys(json, const <String>['text'], 'landedTrace.thought');
        return ThoughtLandedTraceCatalogEntry(
          id: _reqString(json, 'id', nonEmpty: true),
          seq: _reqInt(json, 'seq', min: 0),
          timestamp: _reqString(json, 'timestamp', nonEmpty: true),
          startedAt: _reqString(json, 'startedAt', nonEmpty: true),
          completedAt: _reqNullableString(json, 'completedAt'),
          durationMs: _reqNullableInt(json, 'durationMs', min: 0),
          details: _parseMapList(_reqList(json, 'details'), 'details')
              .map(DetailPartSummary.fromJson)
              .toList(growable: false),
          detailTag: _reqString(json, 'detailTag', nonEmpty: true),
          agentId: _optString(json, 'agentId'),
          modelId: _optString(json, 'modelId'),
          modelLabel: _optString(json, 'modelLabel'),
          branchId: _optString(json, 'branchId'),
          detached: _optBool(json, 'detached') ?? false,
          detachedAtEpoch: _optInt(json, 'detachedAtEpoch', min: 0),
        );
      }(),
      'tool_call' => () {
        _forbidKeys(
          json,
          const <String>['rawInput', 'rawOutput', 'content', 'locations'],
          'landedTrace.tool_call',
        );
        final rawPortal = _optMap(json, 'portal');
        return ToolCallLandedTraceCatalogEntry(
          id: _reqString(json, 'id', nonEmpty: true),
          seq: _reqInt(json, 'seq', min: 0),
          timestamp: _reqString(json, 'timestamp', nonEmpty: true),
          toolCallId: _reqString(json, 'toolCallId', nonEmpty: true),
          title: _reqString(json, 'title'),
          kind: ToolCallKind.parseStrict(json['kind'], 'landedTrace.kind'),
          status: _reqString(json, 'status', nonEmpty: true),
          durationMs: _reqNullableInt(json, 'durationMs', min: 0),
          changedFiles: _parseMapList(
            _reqList(json, 'changedFiles'),
            'changedFiles',
          ).map(ToolFileChangeSummary.fromJson).toList(growable: false),
          details: _parseMapList(_reqList(json, 'details'), 'details')
              .map(DetailPartSummary.fromJson)
              .toList(growable: false),
          detailTag: _reqString(json, 'detailTag', nonEmpty: true),
          agentId: _optString(json, 'agentId'),
          toolName: _optString(json, 'toolName'),
          portal: rawPortal == null ? null : SessionPortalMeta.fromJson(rawPortal),
          branchId: _optString(json, 'branchId'),
          detached: _optBool(json, 'detached') ?? false,
          detachedAtEpoch: _optInt(json, 'detachedAtEpoch', min: 0),
        );
      }(),
      _ => throw FormatException('Invalid LandedTraceCatalogEntry.type: "$type".'),
    };
  }

  final String id;
  final int seq;
  final String timestamp;
  final List<DetailPartSummary> details;
  final String detailTag;
  final String? agentId;
  final String? branchId;
  final bool detached;
  final int? detachedAtEpoch;

  Map<String, Object?> toJson();
}

@immutable
final class ThoughtLandedTraceCatalogEntry extends LandedTraceCatalogEntry {
  const ThoughtLandedTraceCatalogEntry({
    required super.id,
    required super.seq,
    required super.timestamp,
    required this.startedAt,
    required this.completedAt,
    required this.durationMs,
    required super.details,
    required super.detailTag,
    super.agentId,
    this.modelId,
    this.modelLabel,
    super.branchId,
    super.detached,
    super.detachedAtEpoch,
  });

  final String startedAt;
  final String? completedAt;
  final int? durationMs;
  final String? modelId;
  final String? modelLabel;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'thought',
    'id': id,
    'seq': seq,
    'timestamp': timestamp,
    'startedAt': startedAt,
    'completedAt': completedAt,
    'durationMs': durationMs,
    'details': details.map((d) => d.toJson()).toList(growable: false),
    'detailTag': detailTag,
    'agentId': ?agentId,
    'modelId': ?modelId,
    'modelLabel': ?modelLabel,
    'branchId': ?branchId,
    if (detached) 'detached': true,
    'detachedAtEpoch': ?detachedAtEpoch,
  };
}

@immutable
final class ToolCallLandedTraceCatalogEntry extends LandedTraceCatalogEntry {
  const ToolCallLandedTraceCatalogEntry({
    required super.id,
    required super.seq,
    required super.timestamp,
    required this.toolCallId,
    required this.title,
    required this.kind,
    required this.status,
    required this.durationMs,
    required this.changedFiles,
    required super.details,
    required super.detailTag,
    super.agentId,
    this.toolName,
    this.portal,
    super.branchId,
    super.detached,
    super.detachedAtEpoch,
  });

  final String toolCallId;
  final String title;
  final ToolCallKind kind;
  final String status;
  final int? durationMs;
  final List<ToolFileChangeSummary> changedFiles;
  final String? toolName;
  final SessionPortalMeta? portal;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'tool_call',
    'id': id,
    'seq': seq,
    'timestamp': timestamp,
    'toolCallId': toolCallId,
    'title': title,
    'kind': kind.wireName,
    'status': status,
    'durationMs': durationMs,
    'changedFiles': changedFiles.map((f) => f.toJson()).toList(growable: false),
    'details': details.map((d) => d.toJson()).toList(growable: false),
    'detailTag': detailTag,
    'agentId': ?agentId,
    'toolName': ?toolName,
    if (portal != null) 'portal': portal!.toJson(),
    'branchId': ?branchId,
    if (detached) 'detached': true,
    'detachedAtEpoch': ?detachedAtEpoch,
  };
}

/// Catalog-only transcript entry transmitted on the strict ADR 0007 wire.
@immutable
sealed class CatalogEntry {
  const CatalogEntry({
    required this.id,
    required this.seq,
    required this.timestamp,
    this.branchId,
    this.detached = false,
    this.detachedAtEpoch,
    this.turnMeta,
  });

  factory CatalogEntry.fromJson(Map<String, Object?> json) {
    final type = _reqString(json, 'type');
    final id = _reqString(json, 'id', nonEmpty: true);
    final seq = _reqInt(json, 'seq', min: 0);
    final timestamp = _reqString(json, 'timestamp', nonEmpty: true);
    final branchId = _optString(json, 'branchId');
    final detached = _optBool(json, 'detached') ?? false;
    final detachedAtEpoch = _optInt(json, 'detachedAtEpoch', min: 0);
    final turnMeta = HostTurnMeta.tryFromJson(json['turnMeta']);

    return switch (type) {
      'user_prompt' => () {
        final rawAtts = _optList(json, 'attachments');
        final attachments = rawAtts == null
            ? const <Map<String, Object?>>[]
            : _parseMapList(rawAtts, 'user_prompt.attachments');
        _validateNoInlineAttachmentBytes(attachments);
        return UserPromptCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          text: _reqString(json, 'text'),
          textSlice: TextByteSlice.fromJson(_reqMap(json, 'textSlice')),
          attachments: attachments,
          invokedSkillLabel: _optString(json, 'invokedSkillLabel'),
          compatNotice: _optString(json, 'compatNotice'),
          isSteered: _optBool(json, 'isSteered') ?? false,
          sourceSessionId: _optString(json, 'sourceSessionId'),
          sourceSessionTitle: _optString(json, 'sourceSessionTitle'),
          delegationDepth: _optInt(json, 'delegationDepth', min: 0),
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      }(),
      'assistant_message' => () {
        final rawTrace = _optList(json, 'landedTrace');
        final landedTrace = rawTrace == null
            ? const <LandedTraceCatalogEntry>[]
            : _parseMapList(rawTrace, 'assistant_message.landedTrace')
                  .map(LandedTraceCatalogEntry.fromJson)
                  .toList(growable: false);
        return AssistantMessageCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          text: _reqString(json, 'text'),
          textSlice: TextByteSlice.fromJson(_reqMap(json, 'textSlice')),
          isStreaming: _reqBool(json, 'isStreaming'),
          messageId: _optString(json, 'messageId'),
          agentId: _optString(json, 'agentId'),
          modelId: _optString(json, 'modelId'),
          modelLabel: _optString(json, 'modelLabel'),
          turnUsage: _optMap(json, 'turnUsage'),
          turnDurationMs: _optInt(json, 'turnDurationMs', min: 0),
          summaryOfBranchId: _optString(json, 'summaryOfBranchId'),
          landedBy: _optString(json, 'landedBy'),
          mergeGroupId: _optString(json, 'mergeGroupId'),
          landedTrace: List<LandedTraceCatalogEntry>.unmodifiable(landedTrace),
          branchId: branchId,
          subagentId: _optString(json, 'subagentId'),
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      }(),
      'tool_call' => () {
        _forbidKeys(
          json,
          const <String>[
            'rawInput',
            'rawOutput',
            'content',
            'locations',
            'terminalOutput',
          ],
          'CatalogEntry.tool_call',
        );
        final rawPortal = _optMap(json, 'portal');
        return ToolCallCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          toolCallId: _reqString(json, 'toolCallId', nonEmpty: true),
          title: _reqString(json, 'title'),
          kind: ToolCallKind.parseStrict(json['kind'], 'tool_call.kind'),
          status: _reqString(json, 'status', nonEmpty: true),
          durationMs: _reqNullableInt(json, 'durationMs', min: 0),
          changedFiles: _parseMapList(
            _reqList(json, 'changedFiles'),
            'tool_call.changedFiles',
          ).map(ToolFileChangeSummary.fromJson).toList(growable: false),
          details: _parseMapList(
            _reqList(json, 'details'),
            'tool_call.details',
          ).map(DetailPartSummary.fromJson).toList(growable: false),
          detailTag: _reqString(json, 'detailTag', nonEmpty: true),
          agentId: _optString(json, 'agentId'),
          toolName: _optString(json, 'toolName'),
          portal: rawPortal == null ? null : SessionPortalMeta.fromJson(rawPortal),
          branchId: branchId,
          subagentId: _optString(json, 'subagentId'),
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      }(),
      'thought' => () {
        _forbidKeys(json, const <String>['text'], 'CatalogEntry.thought');
        return ThoughtCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          startedAt: _reqString(json, 'startedAt', nonEmpty: true),
          completedAt: _reqNullableString(json, 'completedAt'),
          durationMs: _reqNullableInt(json, 'durationMs', min: 0),
          details: _parseMapList(
            _reqList(json, 'details'),
            'thought.details',
          ).map(DetailPartSummary.fromJson).toList(growable: false),
          detailTag: _reqString(json, 'detailTag', nonEmpty: true),
          agentId: _optString(json, 'agentId'),
          modelId: _optString(json, 'modelId'),
          modelLabel: _optString(json, 'modelLabel'),
          branchId: branchId,
          subagentId: _optString(json, 'subagentId'),
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
          turnMeta: turnMeta,
        );
      }(),
      'local_shell' => () {
        _forbidKeys(
          json,
          const <String>['stdout', 'stderr'],
          'CatalogEntry.local_shell',
        );
        return LocalShellCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          command: _reqString(json, 'command'),
          workingDirectory: _reqString(json, 'workingDirectory'),
          exitCode: _reqNullableInt(json, 'exitCode'),
          isRunning: _reqBool(json, 'isRunning'),
          durationMs: _reqNullableInt(json, 'durationMs', min: 0),
          sharedWithAgent: _reqBool(json, 'sharedWithAgent'),
          contextDelivered: _reqBool(json, 'contextDelivered'),
          details: _parseMapList(
            _reqList(json, 'details'),
            'local_shell.details',
          ).map(DetailPartSummary.fromJson).toList(growable: false),
          detailTag: _reqString(json, 'detailTag', nonEmpty: true),
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
        );
      }(),
      'provider_handoff' => ProviderHandoffCatalogEntry(
        id: id,
        seq: seq,
        timestamp: timestamp,
        fromAgentId: _reqString(json, 'fromAgentId', nonEmpty: true),
        toAgentId: _reqString(json, 'toAgentId', nonEmpty: true),
        toAgentName: _reqString(json, 'toAgentName', nonEmpty: true),
        toModelLabel: _optString(json, 'toModelLabel'),
        summaryNote: _optString(json, 'summaryNote'),
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      ),
      'compaction' => () {
        final rawSummary = _optString(json, 'summary');
        final rawSlice = _optMap(json, 'summarySlice');
        return CompactionCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          status: _reqString(json, 'status', nonEmpty: true),
          trigger: _optString(json, 'trigger') ?? 'manual',
          summary: rawSummary,
          summarySlice:
              rawSlice == null ? null : TextByteSlice.fromJson(rawSlice),
          tokensBefore: _optInt(json, 'tokensBefore', min: 0),
          tokensAfter: _optInt(json, 'tokensAfter', min: 0),
          error: _optString(json, 'error'),
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
        );
      }(),
      'child_completion' => () {
        final rawSummary = _optString(json, 'summary');
        final rawSlice = _optMap(json, 'summarySlice');
        return ChildCompletionCatalogEntry(
          id: id,
          seq: seq,
          timestamp: timestamp,
          childSessionId: _reqString(json, 'childSessionId', nonEmpty: true),
          childTitle: _optString(json, 'childTitle'),
          sourceNodeId: _reqString(json, 'sourceNodeId', nonEmpty: true),
          status: _reqString(json, 'status', nonEmpty: true),
          summary: rawSummary,
          summarySlice:
              rawSlice == null ? null : TextByteSlice.fromJson(rawSlice),
          error: _optString(json, 'error'),
          branchId: branchId,
          detached: detached,
          detachedAtEpoch: detachedAtEpoch,
        );
      }(),
      _ => throw FormatException('Unknown CatalogEntry.type: "$type".'),
    };
  }

  final String id;
  final int seq;
  final String timestamp;
  final String? branchId;
  final bool detached;
  final int? detachedAtEpoch;
  final HostTurnMeta? turnMeta;

  /// Non-null when this catalog entry belongs to an in-provider subagent.
  String? get subagentId => null;

  String get wireType;

  Map<String, Object?> toJson();
}

@immutable
final class UserPromptCatalogEntry extends CatalogEntry {
  const UserPromptCatalogEntry({
    required super.id,
    required super.seq,
    required super.timestamp,
    required this.text,
    required this.textSlice,
    this.attachments = const <Map<String, Object?>>[],
    this.invokedSkillLabel,
    this.compatNotice,
    this.isSteered = false,
    this.sourceSessionId,
    this.sourceSessionTitle,
    this.delegationDepth,
    super.branchId,
    super.detached,
    super.detachedAtEpoch,
    super.turnMeta,
  });

  final String text;
  final TextByteSlice textSlice;
  final List<Map<String, Object?>> attachments;
  final String? invokedSkillLabel;
  final String? compatNotice;
  final bool isSteered;
  final String? sourceSessionId;
  final String? sourceSessionTitle;
  final int? delegationDepth;

  @override
  String get wireType => 'user_prompt';

  UserPromptCatalogEntry copyWithSlice(String nextText, TextByteSlice slice) =>
      UserPromptCatalogEntry(
        id: id,
        seq: seq,
        timestamp: timestamp,
        text: nextText,
        textSlice: slice,
        attachments: attachments,
        invokedSkillLabel: invokedSkillLabel,
        compatNotice: compatNotice,
        isSteered: isSteered,
        sourceSessionId: sourceSessionId,
        sourceSessionTitle: sourceSessionTitle,
        delegationDepth: delegationDepth,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
        turnMeta: turnMeta,
      );

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': wireType,
    'id': id,
    'seq': seq,
    'timestamp': timestamp,
    'text': text,
    'textSlice': textSlice.toJson(),
    if (attachments.isNotEmpty) 'attachments': attachments,
    'invokedSkillLabel': ?invokedSkillLabel,
    'compatNotice': ?compatNotice,
    if (isSteered) 'isSteered': true,
    'sourceSessionId': ?sourceSessionId,
    'sourceSessionTitle': ?sourceSessionTitle,
    'delegationDepth': ?delegationDepth,
    'branchId': ?branchId,
    if (detached) 'detached': true,
    'detachedAtEpoch': ?detachedAtEpoch,
    if (turnMeta != null) 'turnMeta': turnMeta!.toJson(),
  };
}

@immutable
final class AssistantMessageCatalogEntry extends CatalogEntry {
  const AssistantMessageCatalogEntry({
    required super.id,
    required super.seq,
    required super.timestamp,
    required this.text,
    required this.textSlice,
    required this.isStreaming,
    this.messageId,
    this.agentId,
    this.modelId,
    this.modelLabel,
    this.turnUsage,
    this.turnDurationMs,
    this.summaryOfBranchId,
    this.landedBy,
    this.mergeGroupId,
    this.landedTrace = const <LandedTraceCatalogEntry>[],
    super.branchId,
    this.subagentId,
    super.detached,
    super.detachedAtEpoch,
    super.turnMeta,
  });

  final String text;
  final TextByteSlice textSlice;
  final bool isStreaming;
  final String? messageId;
  final String? agentId;
  final String? modelId;
  final String? modelLabel;
  final Map<String, Object?>? turnUsage;
  final int? turnDurationMs;
  final String? summaryOfBranchId;
  final String? landedBy;
  final String? mergeGroupId;
  final List<LandedTraceCatalogEntry> landedTrace;
  @override
  final String? subagentId;

  @override
  String get wireType => 'assistant_message';

  AssistantMessageCatalogEntry copyWithSlice(
    String nextText,
    TextByteSlice slice,
  ) => AssistantMessageCatalogEntry(
    id: id,
    seq: seq,
    timestamp: timestamp,
    text: nextText,
    textSlice: slice,
    isStreaming: isStreaming,
    messageId: messageId,
    agentId: agentId,
    modelId: modelId,
    modelLabel: modelLabel,
    turnUsage: turnUsage,
    turnDurationMs: turnDurationMs,
    summaryOfBranchId: summaryOfBranchId,
    landedBy: landedBy,
    mergeGroupId: mergeGroupId,
    landedTrace: landedTrace,
    branchId: branchId,
    subagentId: subagentId,
    detached: detached,
    detachedAtEpoch: detachedAtEpoch,
    turnMeta: turnMeta,
  );

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': wireType,
    'id': id,
    'seq': seq,
    'timestamp': timestamp,
    'text': text,
    'textSlice': textSlice.toJson(),
    'isStreaming': isStreaming,
    'messageId': ?messageId,
    'agentId': ?agentId,
    'modelId': ?modelId,
    'modelLabel': ?modelLabel,
    'turnUsage': ?turnUsage,
    'turnDurationMs': ?turnDurationMs,
    'branchId': ?branchId,
    'subagentId': ?subagentId,
    if (detached) 'detached': true,
    'detachedAtEpoch': ?detachedAtEpoch,
    'summaryOfBranchId': ?summaryOfBranchId,
    'landedBy': ?landedBy,
    'mergeGroupId': ?mergeGroupId,
    if (landedTrace.isNotEmpty)
      'landedTrace': landedTrace.map((t) => t.toJson()).toList(growable: false),
    if (turnMeta != null) 'turnMeta': turnMeta!.toJson(),
  };
}

@immutable
final class ToolCallCatalogEntry extends CatalogEntry {
  const ToolCallCatalogEntry({
    required super.id,
    required super.seq,
    required super.timestamp,
    required this.toolCallId,
    required this.title,
    required this.kind,
    required this.status,
    required this.durationMs,
    required this.changedFiles,
    required this.details,
    required this.detailTag,
    this.agentId,
    this.toolName,
    this.portal,
    super.branchId,
    this.subagentId,
    super.detached,
    super.detachedAtEpoch,
    super.turnMeta,
  });

  final String toolCallId;
  final String title;
  final ToolCallKind kind;
  final String status;
  final int? durationMs;
  final List<ToolFileChangeSummary> changedFiles;
  final List<DetailPartSummary> details;
  final String detailTag;
  final String? agentId;
  final String? toolName;
  final SessionPortalMeta? portal;
  @override
  final String? subagentId;

  @override
  String get wireType => 'tool_call';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': wireType,
    'id': id,
    'seq': seq,
    'timestamp': timestamp,
    'toolCallId': toolCallId,
    'title': title,
    'kind': kind.wireName,
    'status': status,
    'durationMs': durationMs,
    'changedFiles': changedFiles.map((f) => f.toJson()).toList(growable: false),
    'details': details.map((d) => d.toJson()).toList(growable: false),
    'detailTag': detailTag,
    'agentId': ?agentId,
    'toolName': ?toolName,
    if (portal != null) 'portal': portal!.toJson(),
    'branchId': ?branchId,
    'subagentId': ?subagentId,
    if (detached) 'detached': true,
    'detachedAtEpoch': ?detachedAtEpoch,
    if (turnMeta != null) 'turnMeta': turnMeta!.toJson(),
  };
}

@immutable
final class ThoughtCatalogEntry extends CatalogEntry {
  const ThoughtCatalogEntry({
    required super.id,
    required super.seq,
    required super.timestamp,
    required this.startedAt,
    required this.completedAt,
    required this.durationMs,
    required this.details,
    required this.detailTag,
    this.agentId,
    this.modelId,
    this.modelLabel,
    super.branchId,
    this.subagentId,
    super.detached,
    super.detachedAtEpoch,
    super.turnMeta,
  });

  final String startedAt;
  final String? completedAt;
  final int? durationMs;
  final List<DetailPartSummary> details;
  final String detailTag;
  final String? agentId;
  final String? modelId;
  final String? modelLabel;
  @override
  final String? subagentId;

  @override
  String get wireType => 'thought';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': wireType,
    'id': id,
    'seq': seq,
    'timestamp': timestamp,
    'startedAt': startedAt,
    'completedAt': completedAt,
    'durationMs': durationMs,
    'details': details.map((d) => d.toJson()).toList(growable: false),
    'detailTag': detailTag,
    'agentId': ?agentId,
    'modelId': ?modelId,
    'modelLabel': ?modelLabel,
    'branchId': ?branchId,
    'subagentId': ?subagentId,
    if (detached) 'detached': true,
    'detachedAtEpoch': ?detachedAtEpoch,
    if (turnMeta != null) 'turnMeta': turnMeta!.toJson(),
  };
}

@immutable
final class LocalShellCatalogEntry extends CatalogEntry {
  const LocalShellCatalogEntry({
    required super.id,
    required super.seq,
    required super.timestamp,
    required this.command,
    required this.workingDirectory,
    required this.exitCode,
    required this.isRunning,
    required this.durationMs,
    required this.sharedWithAgent,
    required this.contextDelivered,
    required this.details,
    required this.detailTag,
    super.branchId,
    super.detached,
    super.detachedAtEpoch,
  });

  final String command;
  final String workingDirectory;
  final int? exitCode;
  final bool isRunning;
  final int? durationMs;
  final bool sharedWithAgent;
  final bool contextDelivered;
  final List<DetailPartSummary> details;
  final String detailTag;

  @override
  String get wireType => 'local_shell';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': wireType,
    'id': id,
    'seq': seq,
    'timestamp': timestamp,
    'command': command,
    'workingDirectory': workingDirectory,
    'exitCode': exitCode,
    'isRunning': isRunning,
    'durationMs': durationMs,
    'sharedWithAgent': sharedWithAgent,
    'contextDelivered': contextDelivered,
    'details': details.map((d) => d.toJson()).toList(growable: false),
    'detailTag': detailTag,
    'branchId': ?branchId,
    if (detached) 'detached': true,
    'detachedAtEpoch': ?detachedAtEpoch,
  };
}

@immutable
final class ProviderHandoffCatalogEntry extends CatalogEntry {
  const ProviderHandoffCatalogEntry({
    required super.id,
    required super.seq,
    required super.timestamp,
    required this.fromAgentId,
    required this.toAgentId,
    required this.toAgentName,
    this.toModelLabel,
    this.summaryNote,
    super.branchId,
    super.detached,
    super.detachedAtEpoch,
  });

  final String fromAgentId;
  final String toAgentId;
  final String toAgentName;
  final String? toModelLabel;
  final String? summaryNote;

  @override
  String get wireType => 'provider_handoff';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': wireType,
    'id': id,
    'seq': seq,
    'timestamp': timestamp,
    'fromAgentId': fromAgentId,
    'toAgentId': toAgentId,
    'toAgentName': toAgentName,
    'toModelLabel': ?toModelLabel,
    'summaryNote': ?summaryNote,
    'branchId': ?branchId,
    if (detached) 'detached': true,
    'detachedAtEpoch': ?detachedAtEpoch,
  };
}

@immutable
final class CompactionCatalogEntry extends CatalogEntry {
  const CompactionCatalogEntry({
    required super.id,
    required super.seq,
    required super.timestamp,
    required this.status,
    this.trigger = 'manual',
    this.summary,
    this.summarySlice,
    this.tokensBefore,
    this.tokensAfter,
    this.error,
    super.branchId,
    super.detached,
    super.detachedAtEpoch,
  });

  final String status;
  final String trigger;
  final String? summary;
  final TextByteSlice? summarySlice;
  final int? tokensBefore;
  final int? tokensAfter;
  final String? error;

  @override
  String get wireType => 'compaction';

  CompactionCatalogEntry copyWithSlice(
    String nextSummary,
    TextByteSlice slice,
  ) => CompactionCatalogEntry(
    id: id,
    seq: seq,
    timestamp: timestamp,
    status: status,
    trigger: trigger,
    summary: nextSummary,
    summarySlice: slice,
    tokensBefore: tokensBefore,
    tokensAfter: tokensAfter,
    error: error,
    branchId: branchId,
    detached: detached,
    detachedAtEpoch: detachedAtEpoch,
  );

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': wireType,
    'id': id,
    'seq': seq,
    'timestamp': timestamp,
    'status': status,
    'trigger': trigger,
    'summary': ?summary,
    if (summarySlice != null) 'summarySlice': summarySlice!.toJson(),
    'tokensBefore': ?tokensBefore,
    'tokensAfter': ?tokensAfter,
    'error': ?error,
    'branchId': ?branchId,
    if (detached) 'detached': true,
    'detachedAtEpoch': ?detachedAtEpoch,
  };
}

@immutable
final class ChildCompletionCatalogEntry extends CatalogEntry {
  const ChildCompletionCatalogEntry({
    required super.id,
    required super.seq,
    required super.timestamp,
    required this.childSessionId,
    this.childTitle,
    required this.sourceNodeId,
    required this.status,
    this.summary,
    this.summarySlice,
    this.error,
    super.branchId,
    super.detached,
    super.detachedAtEpoch,
  });

  final String childSessionId;
  final String? childTitle;
  final String sourceNodeId;
  final String status;
  final String? summary;
  final TextByteSlice? summarySlice;
  final String? error;

  @override
  String get wireType => 'child_completion';

  ChildCompletionCatalogEntry copyWithSlice(
    String nextSummary,
    TextByteSlice slice,
  ) => ChildCompletionCatalogEntry(
    id: id,
    seq: seq,
    timestamp: timestamp,
    childSessionId: childSessionId,
    childTitle: childTitle,
    sourceNodeId: sourceNodeId,
    status: status,
    summary: nextSummary,
    summarySlice: slice,
    error: error,
    branchId: branchId,
    detached: detached,
    detachedAtEpoch: detachedAtEpoch,
  );

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': wireType,
    'id': id,
    'seq': seq,
    'timestamp': timestamp,
    'childSessionId': childSessionId,
    'childTitle': ?childTitle,
    'sourceNodeId': sourceNodeId,
    'status': status,
    'summary': ?summary,
    if (summarySlice != null) 'summarySlice': summarySlice!.toJson(),
    'error': ?error,
    'branchId': ?branchId,
    if (detached) 'detached': true,
    'detachedAtEpoch': ?detachedAtEpoch,
  };
}

