import 'dart:convert';
import 'dart:typed_data';

import '../hooks/hook_hmac.dart';
import 'hub_catalog_projection_helpers.dart';
import 'hub_catalog_types.dart';

// ============================================================================
// Pure JSON Coercion & Status Helpers (Internal to Catalog Pager)
// ============================================================================

Map<String, Object?> catalogAsMap(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) return raw.map((k, v) => MapEntry(k.toString(), v));
  return const <String, Object?>{};
}

List<Map<String, Object?>> catalogAsMapList(Object? raw) {
  if (raw is! List) return const <Map<String, Object?>>[];
  final out = <Map<String, Object?>>[];
  for (final item in raw) {
    if (item is Map) out.add(catalogAsMap(item));
  }
  return out;
}

String catalogStr(Object? raw, [String fallback = '']) =>
    raw is String ? raw : fallback;

String? catalogOptStr(Object? raw) => raw is String ? raw : null;

int? catalogOptInt(Object? raw) =>
    raw is int ? raw : (raw is num ? raw.toInt() : null);

bool isRunningToolStatus(String status) {
  final s = status.trim().toLowerCase();
  return s == 'pending' || s == 'in_progress';
}

// ============================================================================
// Internal Part Extraction & UTF-8 Slicing Engine
// ============================================================================

String? rawEntrySliceableProse(Map<String, Object?> raw) {
  final type = raw['type'];
  if (type == 'user_prompt' || type == 'assistant_message') {
    return catalogStr(raw['text']);
  }
  if (type == 'compaction' || type == 'child_completion') {
    return catalogOptStr(raw['summary']);
  }
  return null;
}

int? catalogEntryProseByteLen(CatalogEntry entry) => switch (entry) {
  UserPromptCatalogEntry(:final text) => utf8.encode(text).length,
  AssistantMessageCatalogEntry(:final text) => utf8.encode(text).length,
  CompactionCatalogEntry(:final summary) =>
      summary == null ? null : utf8.encode(summary).length,
  ChildCompletionCatalogEntry(:final summary) =>
      summary == null ? null : utf8.encode(summary).length,
  _ => null,
};

({CatalogEntry entry, CatalogPageCursor? nextCursor})
sliceCatalogEntryBackward(
  CatalogEntry entry,
  int endByte,
  bool Function(CatalogEntry candidate, CatalogPageCursor? nextCursor) fits,
) {
  final String fullText;
  switch (entry) {
    case UserPromptCatalogEntry(:final text):
      fullText = text;
    case AssistantMessageCatalogEntry(:final text):
      fullText = text;
    case CompactionCatalogEntry(:final summary) when summary != null:
      fullText = summary;
    case ChildCompletionCatalogEntry(:final summary) when summary != null:
      fullText = summary;
    default:
      throw const CatalogProtocolException(
        CatalogErrorCode.payloadTooLarge,
        'Cannot slice non-prose catalog entry.',
      );
  }

  final fullBytes = Uint8List.fromList(utf8.encode(fullText));
  ({CatalogEntry entry, CatalogPageCursor? nextCursor}) buildWithStart(
    int startByte,
  ) {
    final chunk = utf8.decode(fullBytes.sublist(startByte, endByte));
    final slice = TextByteSlice(
      offsetBytes: startByte,
      lengthBytes: endByte - startByte,
      totalBytes: fullBytes.length,
      isComplete: startByte == 0 && endByte == fullBytes.length,
    );
    final nextCur = startByte > 0
        ? CatalogPageCursor(entrySeq: entry.seq, textEndByte: startByte)
        : (entry.seq > 0
              ? CatalogPageCursor(entrySeq: entry.seq, textEndByte: null)
              : null);
    final sliced = switch (entry) {
      UserPromptCatalogEntry() => entry.copyWithSlice(chunk, slice),
      AssistantMessageCatalogEntry() => entry.copyWithSlice(chunk, slice),
      CompactionCatalogEntry() => entry.copyWithSlice(chunk, slice),
      ChildCompletionCatalogEntry() => entry.copyWithSlice(chunk, slice),
      _ => entry,
    };
    return (entry: sliced, nextCursor: nextCur);
  }

  int? best;
  final fullCand = buildWithStart(0);
  if (fits(fullCand.entry, fullCand.nextCursor)) {
    best = 0;
  } else {
    var lo = 0;
    var hi = endByte;
    while (lo < hi) {
      final mid = lo + ((hi - lo) ~/ 2);
      final aligned = alignUtf8BoundaryUp(fullBytes, mid, endByte);
      if (aligned >= endByte) break;
      final cand = buildWithStart(aligned);
      if (fits(cand.entry, cand.nextCursor)) {
        best = aligned;
        hi = mid;
      } else {
        lo = aligned + 1;
      }
    }
  }

  if (best == null) {
    throw const CatalogProtocolException(
      CatalogErrorCode.payloadTooLarge,
      'Oversized prose entry could not fit within 256 KiB.',
    );
  }
  return buildWithStart(best);
}

void expandOversizedDeltaOp({
  required String sessionId,
  required int sizingSeq,
  required int coalesceWindowMs,
  required HubEnvelopeShell shell,
  required Map<String, Object?> op,
  required List<Map<String, Object?>> out,
}) {
  bool fitsSingle(Map<String, Object?> candOp) {
    final probe = CatalogSessionDelta(
      sessionId: sessionId,
      seq: sizingSeq,
      coalesceWindowMs: coalesceWindowMs,
      ops: <Map<String, Object?>>[candOp],
    );
    return shell.encodedByteLength(probe.toJson()) <= kMaxWirePageBytes;
  }

  if (fitsSingle(op)) {
    out.add(op);
    return;
  }

  final kind = catalogStr(op['op']);
  if (kind == 'subagents_replace') {
    var records = boundCatalogSubagents(
      catalogAsMapList(op['subagents'])
          .map(SubagentRecord.fromJson)
          .toList(growable: false),
    );
    var cand = <String, Object?>{
      'op': 'subagents_replace',
      'subagents': records.map((s) => s.toJson()).toList(growable: false),
    };
    while (!fitsSingle(cand) && records.isNotEmpty) {
      records = boundCatalogSubagents(records, maxCount: records.length ~/ 2);
      cand = <String, Object?>{
        'op': 'subagents_replace',
        'subagents': records.map((s) => s.toJson()).toList(growable: false),
      };
    }
    out.add(cand);
    return;
  }
  if (kind == 'entry_append' || kind == 'entry_update') {
    final entryMap = catalogAsMap(op['entry']);
    final entry = CatalogEntry.fromJson(entryMap);
    final String? fullText;
    final bool supportsTextAppend;
    bool? isStreaming;
    switch (entry) {
      case UserPromptCatalogEntry(:final text):
        fullText = text;
        supportsTextAppend = true;
      case AssistantMessageCatalogEntry(:final text, isStreaming: final st):
        fullText = text;
        supportsTextAppend = true;
        isStreaming = st;
      case CompactionCatalogEntry(:final summary):
        fullText = summary;
        supportsTextAppend = false;
      case ChildCompletionCatalogEntry(:final summary):
        fullText = summary;
        supportsTextAppend = false;
      default:
        fullText = null;
        supportsTextAppend = false;
    }
    if (fullText == null) {
      out.add(op);
      return;
    }
    final bytes = Uint8List.fromList(utf8.encode(fullText));
    Map<String, Object?> wrapEntry(CatalogEntry e) => kind == 'entry_append'
        ? <String, Object?>{'op': 'entry_append', 'entry': e.toJson()}
        : <String, Object?>{
            'op': 'entry_update',
            'entryId': catalogStr(op['entryId'], e.id),
            'entry': e.toJson(),
          };
    CatalogEntry withHead(int endByte) {
      final head = utf8.decode(bytes.sublist(0, endByte));
      final slice = TextByteSlice(
        offsetBytes: 0,
        lengthBytes: endByte,
        totalBytes: supportsTextAppend ? endByte : bytes.length,
        isComplete: supportsTextAppend,
      );
      return switch (entry) {
        UserPromptCatalogEntry() => entry.copyWithSlice(head, slice),
        AssistantMessageCatalogEntry() => entry.copyWithSlice(head, slice),
        CompactionCatalogEntry() => entry.copyWithSlice(head, slice),
        ChildCompletionCatalogEntry() => entry.copyWithSlice(head, slice),
        _ => entry,
      };
    }

    final firstFit = binarySearchUtf8ForwardEnd(
      bytes,
      0,
      (endByte, _) => fitsSingle(wrapEntry(withHead(endByte))),
    );
    if (firstFit == null) {
      out.add(op);
      return;
    }
    out.add(wrapEntry(withHead(firstFit.end)));
    if (supportsTextAppend) {
      var off = firstFit.end;
      while (off < bytes.length) {
        final nextFit = binarySearchUtf8ForwardEnd(bytes, off, (endByte, _) {
          return fitsSingle(<String, Object?>{
            'op': 'text_append',
            'entryId': entry.id,
            'field': 'text',
            'delta': utf8.decode(bytes.sublist(off, endByte)),
            'isStreaming': ?isStreaming,
          });
        });
        if (nextFit == null) break;
        out.add(<String, Object?>{
          'op': 'text_append',
          'entryId': entry.id,
          'field': 'text',
          'delta': utf8.decode(bytes.sublist(off, nextFit.end)),
          'isStreaming': ?isStreaming,
        });
        off = nextFit.end;
      }
    }
    return;
  }

  if (kind == 'text_append') {
    final eid = catalogStr(op['entryId']);
    final field = catalogStr(op['field'], 'text');
    final bytes = Uint8List.fromList(utf8.encode(catalogStr(op['delta'])));
    final isStreaming = op['isStreaming'] is bool ? op['isStreaming'] : null;
    var off = 0;
    while (off < bytes.length) {
      final nextFit = binarySearchUtf8ForwardEnd(bytes, off, (endByte, _) {
        return fitsSingle(<String, Object?>{
          'op': 'text_append',
          'entryId': eid,
          'field': field,
          'delta': utf8.decode(bytes.sublist(off, endByte)),
          'isStreaming': ?isStreaming,
        });
      });
      if (nextFit == null) break;
      out.add(<String, Object?>{
        'op': 'text_append',
        'entryId': eid,
        'field': field,
        'delta': utf8.decode(bytes.sublist(off, nextFit.end)),
        'isStreaming': ?isStreaming,
      });
      off = nextFit.end;
    }
    return;
  }

  out.add(op);
}

/// Stateless extracted detail part representation used by
/// `CatalogProjectionState` for hashing, summarizing, and 256 KiB UTF-8
/// boundary slicing (`ADR 0007 §4.5`).

sealed class RawDetailPart {
  DetailKind get kind;

  bool get isSliceable => kind != DetailKind.image;

  int summaryByteSize();

  int linearByteLen();

  String contentSha256();

  bool prefixSha256Matches(int prefixLen, String expectedSha);

  bool isValidOffset(int offset);

  bool canEmitSingleRemainingItem(int offset) => true;

  DetailPageItem buildFullRemainingItem({
    required int partIndex,
    required String partGeneration,
    required bool replaced,
    required int offset,
  });

  ({DetailPageItem item, int nextOffset, bool isDone})? sliceForwardFitting({
    required int partIndex,
    required String partGeneration,
    required bool replaced,
    required int offset,
    required bool Function(DetailPageItem item, int nextOffset, bool isDone)
    fits,
  });
}

final class _TextRawPart extends RawDetailPart {
  _TextRawPart({
    required this.kind,
    required this.text,
    this.encoding,
    this.toolOutputOrigin,
    this.terminalId,
    this.terminalCommand,
    this.terminalExitCode,
  }) : bytes = Uint8List.fromList(utf8.encode(text));

  @override
  final DetailKind kind;
  final String text;
  final Uint8List bytes;
  final DetailTextEncoding? encoding;
  final ToolOutputOrigin? toolOutputOrigin;
  final String? terminalId;
  final String? terminalCommand;
  final int? terminalExitCode;

  @override
  int summaryByteSize() => bytes.length;

  @override
  int linearByteLen() => bytes.length;

  void _hashHeader(StreamingSha256 h) {
    h.updateUtf8(kind.wireName);
    h.update(const <int>[0]);
    if (kind == DetailKind.terminal) {
      h.updateUtf8(terminalId ?? '');
      h.update(const <int>[0]);
      if (terminalCommand != null) h.updateUtf8(terminalCommand!);
      h.update(const <int>[0]);
      if (terminalExitCode != null) h.updateUtf8(terminalExitCode.toString());
      h.update(const <int>[0]);
    }
  }

  @override
  String contentSha256() {
    final h = StreamingSha256();
    _hashHeader(h);
    h.update(bytes);
    return h.finalizeHex();
  }

  @override
  bool prefixSha256Matches(int prefixLen, String expectedSha) {
    if (prefixLen > bytes.length) return false;
    final h = StreamingSha256();
    _hashHeader(h);
    h.update(bytes, 0, prefixLen);
    return h.finalizeHex() == expectedSha;
  }

  @override
  bool isValidOffset(int offset) =>
      offset >= 0 && offset <= bytes.length && isUtf8CharBoundary(bytes, offset);

  DetailPageItem _buildItem({
    required int partIndex,
    required String partGeneration,
    required bool replaced,
    required String chunk,
    required TextByteSlice slice,
  }) => switch (kind) {
    DetailKind.toolInput => ToolInputDetailItem(
      partIndex: partIndex,
      partGeneration: partGeneration,
      replaced: replaced,
      encoding: encoding ?? DetailTextEncoding.text,
      data: chunk,
      slice: slice,
    ),
    DetailKind.toolOutput => ToolOutputDetailItem(
      partIndex: partIndex,
      partGeneration: partGeneration,
      replaced: replaced,
      origin: toolOutputOrigin ?? ToolOutputOrigin.rawOutput,
      encoding: encoding ?? DetailTextEncoding.text,
      data: chunk,
      slice: slice,
    ),
    DetailKind.terminal => TerminalDetailItem(
      partIndex: partIndex,
      partGeneration: partGeneration,
      replaced: replaced,
      terminalId: terminalId ?? '',
      command: terminalCommand,
      exitCode: terminalExitCode,
      output: chunk,
      slice: slice,
    ),
    DetailKind.thought => ThoughtDetailItem(
      partIndex: partIndex,
      partGeneration: partGeneration,
      replaced: replaced,
      text: chunk,
      slice: slice,
    ),
    DetailKind.shellStdout => ShellStdoutDetailItem(
      partIndex: partIndex,
      partGeneration: partGeneration,
      replaced: replaced,
      data: chunk,
      slice: slice,
    ),
    DetailKind.shellStderr => ShellStderrDetailItem(
      partIndex: partIndex,
      partGeneration: partGeneration,
      replaced: replaced,
      data: chunk,
      slice: slice,
    ),
    _ => throw StateError('Unexpected kind $kind in _TextRawPart'),
  };

  @override
  DetailPageItem buildFullRemainingItem({
    required int partIndex,
    required String partGeneration,
    required bool replaced,
    required int offset,
  }) {
    final chunk = utf8.decode(bytes.sublist(offset));
    return _buildItem(
      partIndex: partIndex,
      partGeneration: partGeneration,
      replaced: replaced,
      chunk: chunk,
      slice: TextByteSlice(
        offsetBytes: offset,
        lengthBytes: bytes.length - offset,
        totalBytes: bytes.length,
        isComplete: true,
      ),
    );
  }

  @override
  ({DetailPageItem item, int nextOffset, bool isDone})? sliceForwardFitting({
    required int partIndex,
    required String partGeneration,
    required bool replaced,
    required int offset,
    required bool Function(DetailPageItem item, int nextOffset, bool isDone)
    fits,
  }) {
    final res = binarySearchUtf8ForwardEnd(bytes, offset, (endByte, done) {
      final chunk = utf8.decode(bytes.sublist(offset, endByte));
      final item = _buildItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        chunk: chunk,
        slice: TextByteSlice(
          offsetBytes: offset,
          lengthBytes: endByte - offset,
          totalBytes: bytes.length,
          isComplete: done,
        ),
      );
      return fits(item, endByte, done);
    });
    if (res == null) return null;
    final chunk = utf8.decode(bytes.sublist(offset, res.end));
    return (
      item: _buildItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        chunk: chunk,
        slice: TextByteSlice(
          offsetBytes: offset,
          lengthBytes: res.end - offset,
          totalBytes: bytes.length,
          isComplete: res.isDone,
        ),
      ),
      nextOffset: res.end,
      isDone: res.isDone,
    );
  }
}

final class _DiffRawPart extends RawDetailPart {
  _DiffRawPart({
    required this.path,
    required this.isDeleted,
    required this.addedLines,
    required this.removedLines,
    required this.oldText,
    required this.newText,
  }) : oldBytes = oldText == null
           ? Uint8List(0)
           : Uint8List.fromList(utf8.encode(oldText)),
       newBytes = Uint8List.fromList(utf8.encode(newText));

  final String path;
  final bool isDeleted;
  final int addedLines;
  final int removedLines;
  final String? oldText;
  final String newText;
  final Uint8List oldBytes;
  final Uint8List newBytes;

  @override
  DetailKind get kind => DetailKind.diff;

  @override
  int summaryByteSize() => oldBytes.length + newBytes.length;

  @override
  int linearByteLen() => oldBytes.length + newBytes.length;

  @override
  bool canEmitSingleRemainingItem(int offset) =>
      !(offset > 0 && offset < oldBytes.length && newBytes.isNotEmpty);

  @override
  String contentSha256() {
    final h = StreamingSha256();
    h.updateUtf8('diff');
    h.update(const <int>[0]);
    h.updateUtf8(path);
    h.update(const <int>[0]);
    if (oldText != null) h.update(oldBytes);
    h.update(const <int>[0]);
    h.update(newBytes);
    return h.finalizeHex();
  }

  @override
  bool prefixSha256Matches(int prefixLen, String expectedSha) => false;

  @override
  bool isValidOffset(int offset) {
    if (offset < 0) return false;
    if (offset <= oldBytes.length) return isUtf8CharBoundary(oldBytes, offset);
    final rem = offset - oldBytes.length;
    return rem <= newBytes.length && isUtf8CharBoundary(newBytes, rem);
  }

  @override
  DetailPageItem buildFullRemainingItem({
    required int partIndex,
    required String partGeneration,
    required bool replaced,
    required int offset,
  }) {
    if (offset == 0) {
      return DiffDetailItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        path: path,
        isDeleted: isDeleted,
        addedLines: addedLines,
        removedLines: removedLines,
        oldText: oldText,
        newText: newText,
        slice: DiffTextSlice(
          section: DiffTextSection.newSection,
          offsetBytes: 0,
          lengthBytes: newBytes.length,
          totalOldBytes: oldBytes.length,
          totalNewBytes: newBytes.length,
          isComplete: true,
        ),
      );
    }
    if (offset < oldBytes.length) {
      final oldRem = utf8.decode(oldBytes.sublist(offset));
      return DiffDetailItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        path: path,
        isDeleted: isDeleted,
        addedLines: addedLines,
        removedLines: removedLines,
        oldText: oldRem,
        newText: '',
        slice: DiffTextSlice(
          section: DiffTextSection.old,
          offsetBytes: offset,
          lengthBytes: oldBytes.length - offset,
          totalOldBytes: oldBytes.length,
          totalNewBytes: newBytes.length,
          isComplete: newBytes.isEmpty,
        ),
      );
    }
    final newOff = offset - oldBytes.length;
    final newRem = utf8.decode(newBytes.sublist(newOff));
    return DiffDetailItem(
      partIndex: partIndex,
      partGeneration: partGeneration,
      replaced: replaced,
      path: path,
      isDeleted: isDeleted,
      addedLines: addedLines,
      removedLines: removedLines,
      oldText: null,
      newText: newRem,
      slice: DiffTextSlice(
        section: DiffTextSection.newSection,
        offsetBytes: newOff,
        lengthBytes: newBytes.length - newOff,
        totalOldBytes: oldBytes.length,
        totalNewBytes: newBytes.length,
        isComplete: true,
      ),
    );
  }

  @override
  ({DetailPageItem item, int nextOffset, bool isDone})? sliceForwardFitting({
    required int partIndex,
    required String partGeneration,
    required bool replaced,
    required int offset,
    required bool Function(DetailPageItem item, int nextOffset, bool isDone)
    fits,
  }) {
    if (offset < oldBytes.length) {
      final res = binarySearchUtf8ForwardEnd(oldBytes, offset, (endByte, _) {
        final s = utf8.decode(oldBytes.sublist(offset, endByte));
        final done = endByte == oldBytes.length && newBytes.isEmpty;
        final item = DiffDetailItem(
          partIndex: partIndex,
          partGeneration: partGeneration,
          replaced: replaced,
          path: path,
          isDeleted: isDeleted,
          addedLines: addedLines,
          removedLines: removedLines,
          oldText: s,
          newText: '',
          slice: DiffTextSlice(
            section: DiffTextSection.old,
            offsetBytes: offset,
            lengthBytes: endByte - offset,
            totalOldBytes: oldBytes.length,
            totalNewBytes: newBytes.length,
            isComplete: done,
          ),
        );
        return fits(item, endByte, done);
      });
      if (res == null) return null;
      final s = utf8.decode(oldBytes.sublist(offset, res.end));
      final done = res.end == oldBytes.length && newBytes.isEmpty;
      return (
        item: DiffDetailItem(
          partIndex: partIndex,
          partGeneration: partGeneration,
          replaced: replaced,
          path: path,
          isDeleted: isDeleted,
          addedLines: addedLines,
          removedLines: removedLines,
          oldText: s,
          newText: '',
          slice: DiffTextSlice(
            section: DiffTextSection.old,
            offsetBytes: offset,
            lengthBytes: res.end - offset,
            totalOldBytes: oldBytes.length,
            totalNewBytes: newBytes.length,
            isComplete: done,
          ),
        ),
        nextOffset: res.end,
        isDone: done,
      );
    }

    final newOff = offset - oldBytes.length;
    final res = binarySearchUtf8ForwardEnd(newBytes, newOff, (endByte, done) {
      final s = utf8.decode(newBytes.sublist(newOff, endByte));
      final item = DiffDetailItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        path: path,
        isDeleted: isDeleted,
        addedLines: addedLines,
        removedLines: removedLines,
        oldText: null,
        newText: s,
        slice: DiffTextSlice(
          section: DiffTextSection.newSection,
          offsetBytes: newOff,
          lengthBytes: endByte - newOff,
          totalOldBytes: oldBytes.length,
          totalNewBytes: newBytes.length,
          isComplete: done,
        ),
      );
      return fits(item, oldBytes.length + endByte, done);
    });
    if (res == null) return null;
    final s = utf8.decode(newBytes.sublist(newOff, res.end));
    return (
      item: DiffDetailItem(
        partIndex: partIndex,
        partGeneration: partGeneration,
        replaced: replaced,
        path: path,
        isDeleted: isDeleted,
        addedLines: addedLines,
        removedLines: removedLines,
        oldText: null,
        newText: s,
        slice: DiffTextSlice(
          section: DiffTextSection.newSection,
          offsetBytes: newOff,
          lengthBytes: res.end - newOff,
          totalOldBytes: oldBytes.length,
          totalNewBytes: newBytes.length,
          isComplete: res.isDone,
        ),
      ),
      nextOffset: oldBytes.length + res.end,
      isDone: res.isDone,
    );
  }
}

final class _ImageRawPart extends RawDetailPart {
  _ImageRawPart({
    required this.assetId,
    required this.mimeType,
    required this.byteSize,
    required this.sha256,
    required this.source,
  });

  final String assetId;
  final String mimeType;
  final int byteSize;
  final String? sha256;
  final EntryAssetSource source;

  @override
  DetailKind get kind => DetailKind.image;

  @override
  int summaryByteSize() => byteSize;

  @override
  int linearByteLen() => 0;

  @override
  String contentSha256() {
    final h = StreamingSha256();
    h.updateUtf8('image');
    h.update(const <int>[0]);
    h.updateUtf8(assetId);
    h.update(const <int>[0]);
    h.updateUtf8(mimeType);
    h.update(const <int>[0]);
    h.updateUtf8(byteSize.toString());
    h.update(const <int>[0]);
    if (sha256 != null) h.updateUtf8(sha256!);
    return h.finalizeHex();
  }

  @override
  bool prefixSha256Matches(int prefixLen, String expectedSha) => false;

  @override
  bool isValidOffset(int offset) => offset == 0;

  @override
  DetailPageItem buildFullRemainingItem({
    required int partIndex,
    required String partGeneration,
    required bool replaced,
    required int offset,
  }) => ImageDetailItem(
    partIndex: partIndex,
    partGeneration: partGeneration,
    replaced: replaced,
    assetId: assetId,
    mimeType: mimeType,
    byteSize: byteSize,
    sha256: sha256,
    source: source,
  );

  @override
  ({DetailPageItem item, int nextOffset, bool isDone})? sliceForwardFitting({
    required int partIndex,
    required String partGeneration,
    required bool replaced,
    required int offset,
    required bool Function(DetailPageItem item, int nextOffset, bool isDone)
    fits,
  }) => null;
}

({DetailTextEncoding encoding, String data}) _encodeDetailValue(Object value) {
  if (value is String) {
    return (encoding: DetailTextEncoding.text, data: value);
  }
  return (encoding: DetailTextEncoding.json, data: jsonEncode(value));
}

List<RawDetailPart> extractToolCallParts({
  required String sessionId,
  required String entryId,
  required String? traceEntryId,
  required Object? rawInput,
  required Object? rawOutput,
  required List<Object?> rawContent,
}) {
  final parts = <RawDetailPart>[];

  // 1. tool_input
  if (rawInput != null) {
    final encoded = _encodeDetailValue(rawInput);
    if (encoded.data.isNotEmpty) {
      parts.add(
        _TextRawPart(
          kind: DetailKind.toolInput,
          encoding: encoded.encoding,
          text: encoded.data,
        ),
      );
    }
  }

  final exactImageRefs = <String, String>{};
  final terminalParts = <RawDetailPart>[];
  final diffParts = <RawDetailPart>[];
  final contentTextOutputs = <RawDetailPart>[];
  final imageParts = <RawDetailPart>[];

  var imgIdx = 0;
  for (final rawBlock in rawContent) {
    if (rawBlock is! Map) continue;
    final bType = rawBlock['type'];
    if (bType == 'terminal') {
      terminalParts.add(
        _TextRawPart(
          kind: DetailKind.terminal,
          terminalId: catalogStr(rawBlock['terminalId']),
          terminalCommand: catalogOptStr(rawBlock['command']),
          terminalExitCode: catalogOptInt(rawBlock['exitCode']),
          text: catalogStr(rawBlock['output']),
        ),
      );
    } else if (bType == 'diff') {
      final path = catalogStr(rawBlock['path']);
      final oldText = catalogOptStr(rawBlock['oldText']);
      final newText = catalogStr(rawBlock['newText']);
      final counts = countDiffLines(oldText, newText);
      diffParts.add(
        _DiffRawPart(
          path: path,
          isDeleted: oldText != null && newText.isEmpty,
          addedLines: counts.added,
          removedLines: counts.removed,
          oldText: oldText,
          newText: newText,
        ),
      );
    } else if (bType == 'content') {
      final inner = rawBlock['content'];
      if (inner is! Map) continue;
      final cType = inner['type'];
      if (cType == 'image') {
        final data = catalogStr(inner['data']);
        final assetId = 'img-$imgIdx';
        imgIdx++;
        if (data.isNotEmpty && !exactImageRefs.containsKey(data)) {
          exactImageRefs[data] = assetId;
        }
        String? sha;
        int byteSize;
        try {
          final digest = sha256Base64HexAndSize(data);
          sha = digest.sha256;
          byteSize = digest.byteSize;
        } catch (_) {
          sha = null;
          byteSize = estimateBase64DecodedBytes(data);
        }
        final rawMime = catalogStr(inner['mimeType']).trim();
        imageParts.add(
          _ImageRawPart(
            assetId: assetId,
            mimeType: rawMime.isEmpty ? 'application/octet-stream' : rawMime,
            byteSize: byteSize,
            sha256: sha,
            source: EntryAssetSource(
              sessionId: sessionId,
              entryId: entryId,
              traceEntryId: traceEntryId,
              assetId: assetId,
            ),
          ),
        );
      } else if (cType == 'text') {
        final text = catalogStr(inner['text']);
        if (text.isNotEmpty) {
          contentTextOutputs.add(
            _TextRawPart(
              kind: DetailKind.toolOutput,
              toolOutputOrigin: ToolOutputOrigin.contentText,
              encoding: DetailTextEncoding.text,
              text: text,
            ),
          );
        }
      } else if (cType == 'resource') {
        final resource = inner['resource'];
        final text = resource is Map ? catalogOptStr(resource['text']) : null;
        if (text != null && text.isNotEmpty) {
          contentTextOutputs.add(
            _TextRawPart(
              kind: DetailKind.toolOutput,
              toolOutputOrigin: ToolOutputOrigin.contentText,
              encoding: DetailTextEncoding.text,
              text: text,
            ),
          );
        }
      } else if (cType == 'resource_link') {
        final name = catalogStr(inner['name']);
        final uri = catalogStr(inner['uri']);
        contentTextOutputs.add(
          _TextRawPart(
            kind: DetailKind.toolOutput,
            toolOutputOrigin: ToolOutputOrigin.contentText,
            encoding: DetailTextEncoding.text,
            text: '$name ($uri)',
          ),
        );
      }
    }
  }

  // 2. terminal
  parts.addAll(terminalParts);
  // 3. diff
  parts.addAll(diffParts);
  // 4. tool_output (content_text then exact-match deduped raw_output)
  parts.addAll(contentTextOutputs);
  if (rawOutput != null) {
    final deduped = exactImageRefs.isEmpty
        ? rawOutput
        : dedupRawOutputExactImages(rawOutput, exactImageRefs);
    final encoded = _encodeDetailValue(deduped!);
    if (encoded.data.isNotEmpty) {
      parts.add(
        _TextRawPart(
          kind: DetailKind.toolOutput,
          toolOutputOrigin: ToolOutputOrigin.rawOutput,
          encoding: encoded.encoding,
          text: encoded.data,
        ),
      );
    }
  }
  // 5. image
  parts.addAll(imageParts);

  return parts;
}

List<RawDetailPart> extractThoughtParts(String text) => text.isEmpty
    ? const <RawDetailPart>[]
    : <RawDetailPart>[_TextRawPart(kind: DetailKind.thought, text: text)];

List<RawDetailPart> extractLocalShellParts(String stdout, String stderr) =>
    <RawDetailPart>[
      if (stdout.isNotEmpty)
        _TextRawPart(kind: DetailKind.shellStdout, text: stdout),
      if (stderr.isNotEmpty)
        _TextRawPart(kind: DetailKind.shellStderr, text: stderr),
    ];

List<RawDetailPart> extractPermissionParts(
  String sessionId,
  String approvalId,
  Map<String, Object?> perm,
) {
  final tc = perm['toolCall'];
  final tcMap = tc is Map ? catalogAsMap(tc) : const <String, Object?>{};
  final rawContent = tcMap['content'] is List
      ? List<Object?>.from(tcMap['content']! as List)
      : const <Object?>[];
  final parts = extractToolCallParts(
    sessionId: sessionId,
    entryId: approvalId,
    traceEntryId: null,
    rawInput: tcMap['rawInput'],
    rawOutput: tcMap['rawOutput'],
    rawContent: rawContent,
  );
  if (parts.isEmpty && tc != null) {
    final encoded = _encodeDetailValue(tc);
    if (encoded.data.isNotEmpty && encoded.data != '{}') {
      parts.add(
        _TextRawPart(
          kind: DetailKind.toolInput,
          encoding: encoded.encoding,
          text: encoded.data,
        ),
      );
    }
  }
  return parts;
}

List<RawDetailPart> extractCrossSessionDispatchParts(
  Map<String, Object?> dispatch,
) {
  final prompt = catalogStr(dispatch['prompt']);
  if (prompt.isEmpty) return const <RawDetailPart>[];
  return <RawDetailPart>[
    _TextRawPart(
      kind: DetailKind.toolInput,
      encoding: DetailTextEncoding.text,
      text: prompt,
    ),
  ];
}

List<RawDetailPart> extractApprovalParts(
  String sessionId,
  Map<String, Object?> rawApproval,
) {
  final kind = catalogStr(rawApproval['kind']);
  final approvalId = catalogStr(rawApproval['approvalId']);
  if (kind == 'permission' && rawApproval['permission'] is Map) {
    return extractPermissionParts(
      sessionId,
      approvalId,
      catalogAsMap(rawApproval['permission']),
    );
  }
  if (kind == 'cross_session_dispatch' &&
      rawApproval['crossSessionDispatch'] is Map) {
    return extractCrossSessionDispatchParts(
      catalogAsMap(rawApproval['crossSessionDispatch']),
    );
  }
  return const <RawDetailPart>[];
}

List<DetailPartSummary> summarizeDetailParts(List<RawDetailPart> parts) {
  final order = <DetailKind>[];
  final totals = <DetailKind, ({int bytes, int count})>{};
  for (final p in parts) {
    final prev = totals[p.kind];
    if (prev == null) {
      order.add(p.kind);
      totals[p.kind] = (bytes: p.summaryByteSize(), count: 1);
    } else {
      totals[p.kind] = (
        bytes: prev.bytes + p.summaryByteSize(),
        count: prev.count + 1,
      );
    }
  }
  return List<DetailPartSummary>.unmodifiable(
    order.map(
      (k) => DetailPartSummary(
        kind: k,
        byteSize: totals[k]!.bytes,
        count: totals[k]!.count,
      ),
    ),
  );
}

({List<DetailPageItem> items, DetailPageCursor? nextCursor})
packDetailPartsIntoBudget({
  required List<({RawDetailPart part, String gen})> parts,
  required int startPartIdx,
  required int startOffset,
  required bool firstItemReplaced,
  required bool failOnEmptyOverflow,
  required bool Function(
    List<DetailPageItem> items,
    DetailPageCursor? nextCursor,
  )
  fitsPage,
}) {
  final items = <DetailPageItem>[];
  DetailPageCursor? nextCursor;
  var curPartIdx = startPartIdx;
  var curOffset = startOffset;
  var nextReplaced = firstItemReplaced;

  while (curPartIdx < parts.length) {
    final pair = parts[curPartIdx];
    final part = pair.part;
    final genToken = pair.gen;
    final replaced = nextReplaced;
    nextReplaced = false;

    final totalPartBytes = part.linearByteLen();
    if (curOffset == totalPartBytes &&
        curPartIdx + 1 < parts.length &&
        items.isEmpty) {
      curPartIdx++;
      curOffset = 0;
      continue;
    }

    final nextAfterPart = curPartIdx + 1 < parts.length
        ? DetailPageCursor(
            partIndex: curPartIdx + 1,
            partGeneration: parts[curPartIdx + 1].gen,
            byteOffset: 0,
          )
        : null;

    if (part.canEmitSingleRemainingItem(curOffset)) {
      final fullItem = part.buildFullRemainingItem(
        partIndex: curPartIdx,
        partGeneration: genToken,
        replaced: replaced,
        offset: curOffset,
      );
      if (fitsPage(<DetailPageItem>[...items, fullItem], nextAfterPart)) {
        items.add(fullItem);
        curPartIdx++;
        curOffset = 0;
        nextCursor = nextAfterPart;
        continue;
      }
    }

    if (items.isNotEmpty && !part.isSliceable) {
      nextCursor = DetailPageCursor(
        partIndex: curPartIdx,
        partGeneration: genToken,
        byteOffset: curOffset,
      );
      break;
    }

    if (part.isSliceable) {
      final sliced = part.sliceForwardFitting(
        partIndex: curPartIdx,
        partGeneration: genToken,
        replaced: replaced,
        offset: curOffset,
        fits: (candItem, candOffset, done) {
          final candNext = !done
              ? DetailPageCursor(
                  partIndex: curPartIdx,
                  partGeneration: genToken,
                  byteOffset: candOffset,
                )
              : nextAfterPart;
          return fitsPage(<DetailPageItem>[...items, candItem], candNext);
        },
      );
      if (sliced != null) {
        items.add(sliced.item);
        if (!sliced.isDone) {
          nextCursor = DetailPageCursor(
            partIndex: curPartIdx,
            partGeneration: genToken,
            byteOffset: sliced.nextOffset,
          );
          break;
        }
        curPartIdx++;
        curOffset = 0;
        nextCursor = nextAfterPart;
        continue;
      }
    }

    if (items.isNotEmpty || !failOnEmptyOverflow) {
      nextCursor = DetailPageCursor(
        partIndex: curPartIdx,
        partGeneration: genToken,
        byteOffset: curOffset,
      );
      break;
    }
    throw const CatalogProtocolException(
      CatalogErrorCode.payloadTooLarge,
      'Single detail item could not fit within 256 KiB.',
    );
  }

  return (
    items: List<DetailPageItem>.unmodifiable(items),
    nextCursor: nextCursor,
  );
}
