import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'hub_catalog_types.dart';

/// Reassembles multi-page UTF-8 [TextByteSlice] chunks while enforcing strict
/// `[0, totalBytes)` contiguous coverage (`ADR 0007 §4.3, §4.5`).
///
/// Any missing leading prefix, interior gap, trailing gap, or conflicting
/// total byte length explicitly marks the reassembled text as incomplete rather
/// than silently concatenating disjoint slices.
final class TextSliceReassembler {
  TextSliceReassembler({int? initialExpectedTotalBytes})
    : _expectedTotalBytes = initialExpectedTotalBytes;

  int? _expectedTotalBytes;
  final Map<int, Uint8List> _chunksByOffset = <int, Uint8List>{};
  bool _hasIntegrityError = false;
  String? _integrityReason;

  int? get expectedTotalBytes => _expectedTotalBytes;

  bool get hasIntegrityError => _hasIntegrityError;

  String? get integrityReason => _integrityReason;

  /// Adds one [TextByteSlice] chunk.
  ///
  /// When [reset] is `true`, clears previous chunks before ingesting this slice.
  void addSlice(String text, TextByteSlice slice, {bool reset = false}) {
    if (reset) {
      clear();
    }
    final bytes = Uint8List.fromList(utf8.encode(text));
    if (bytes.length != slice.lengthBytes) {
      _hasIntegrityError = true;
      _integrityReason =
          'Slice length mismatch: declared ${slice.lengthBytes}B, got ${bytes.length}B.';
    }
    if (slice.offsetBytes < 0 ||
        slice.offsetBytes + bytes.length > slice.totalBytes) {
      _hasIntegrityError = true;
      _integrityReason =
          'Slice exceeds totalBytes (${slice.offsetBytes} + ${bytes.length} > ${slice.totalBytes}).';
    }
    if (_expectedTotalBytes == null) {
      _expectedTotalBytes = slice.totalBytes;
    } else if (slice.totalBytes > _expectedTotalBytes!) {
      // Streaming running entry prefix growth (including mid-pagination growth
      // and multi-part reloads from start within the same generation): allow
      // totalBytes to grow monotonically.
      _expectedTotalBytes = slice.totalBytes;
    } else if (slice.totalBytes < _expectedTotalBytes!) {
      _hasIntegrityError = true;
      _integrityReason =
          'Conflicting totalBytes: had $_expectedTotalBytes, got ${slice.totalBytes}.';
    }
    _chunksByOffset[slice.offsetBytes] = bytes;
  }

  void clear() {
    _expectedTotalBytes = null;
    _chunksByOffset.clear();
    _hasIntegrityError = false;
    _integrityReason = null;
  }

  /// Highest contiguous byte offset covered starting from byte 0.
  int get contiguousPrefixBytes {
    if (_chunksByOffset.isEmpty) return 0;
    final offsets = _chunksByOffset.keys.toList()..sort();
    var cursor = 0;
    for (final off in offsets) {
      if (off > cursor) break;
      final end = off + _chunksByOffset[off]!.length;
      if (end > cursor) cursor = end;
    }
    return cursor;
  }

  /// `true` iff slices contiguously cover `[0, totalBytes)` with zero gaps and
  /// zero integrity violations.
  bool get isComplete {
    if (_hasIntegrityError) return false;
    final total = _expectedTotalBytes;
    if (total == null) return false;
    if (total == 0) return _chunksByOffset.isNotEmpty;
    return contiguousPrefixBytes == total;
  }

  /// `true` when slices exist but do not form a valid contiguous `[0, total)`
  /// range (e.g., missing prefix, interior gap, or truncated tail).
  bool get isIncomplete => !isComplete;

  /// Decodes the contiguous assembled slices in ascending byte-offset order.
  ///
  /// When [isComplete] is `true`, this returns the exact lossless full string.
  /// When [isIncomplete] is `true`, callers MUST surface an explicit incomplete
  /// indicator to the user and never treat the result as complete.
  String buildText() {
    if (_chunksByOffset.isEmpty) return '';
    final offsets = _chunksByOffset.keys.toList()..sort();
    final builder = BytesBuilder(copy: false);
    var cursor = 0;
    for (final off in offsets) {
      final chunk = _chunksByOffset[off]!;
      if (builder.isNotEmpty && off > cursor) {
        // Never silently concatenate disjoint slices across an interior gap.
        break;
      }
      if (off + chunk.length <= cursor) continue;
      if (off < cursor) {
        builder.add(chunk.sublist(cursor - off));
      } else {
        builder.add(chunk);
      }
      cursor = off + chunk.length;
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }
}

/// Reassembled state of one detail part inside [EntryDetailReassembler].
@immutable
final class ReassembledDetailPart {
  const ReassembledDetailPart({
    required this.partIndex,
    required this.kind,
    required this.partGeneration,
    required this.isComplete,
    this.encoding,
    this.toolOutputOrigin,
    this.text,
    this.diffPath,
    this.diffIsDeleted,
    this.diffAddedLines,
    this.diffRemovedLines,
    this.diffOldText,
    this.diffNewText,
    this.terminalId,
    this.terminalCommand,
    this.terminalExitCode,
    this.imageAssetId,
    this.imageMimeType,
    this.imageByteSize,
    this.imageWidth,
    this.imageHeight,
    this.imageSha256,
    this.imageSource,
  });

  final int partIndex;
  final DetailKind kind;
  final String partGeneration;
  final bool isComplete;

  final DetailTextEncoding? encoding;
  final ToolOutputOrigin? toolOutputOrigin;
  final String? text;

  final String? diffPath;
  final bool? diffIsDeleted;
  final int? diffAddedLines;
  final int? diffRemovedLines;
  final String? diffOldText;
  final String? diffNewText;

  final String? terminalId;
  final String? terminalCommand;
  final int? terminalExitCode;

  final String? imageAssetId;
  final String? imageMimeType;
  final int? imageByteSize;
  final int? imageWidth;
  final int? imageHeight;
  final String? imageSha256;
  final EntryAssetSource? imageSource;
}

final class _MutableDetailPart {
  _MutableDetailPart({
    required this.partIndex,
    required this.kind,
    required this.partGeneration,
  });

  final int partIndex;
  DetailKind kind;
  String partGeneration;

  DetailTextEncoding? encoding;
  ToolOutputOrigin? toolOutputOrigin;
  final TextSliceReassembler textReassembler = TextSliceReassembler();

  // Diff-specific state.
  String? diffPath;
  bool diffIsDeleted = false;
  int diffAddedLines = 0;
  int diffRemovedLines = 0;
  bool diffHasOldText = false;
  int diffTotalOldBytes = 0;
  int diffTotalNewBytes = 0;
  final TextSliceReassembler diffOldReassembler = TextSliceReassembler();
  final TextSliceReassembler diffNewReassembler = TextSliceReassembler();

  // Terminal-specific state.
  String? terminalId;
  String? terminalCommand;
  int? terminalExitCode;

  // Image-specific state.
  ImageDetailItem? imageItem;

  void resetForGeneration(String nextGen, DetailKind nextKind) {
    kind = nextKind;
    partGeneration = nextGen;
    textReassembler.clear();
    diffOldReassembler.clear();
    diffNewReassembler.clear();
    diffHasOldText = false;
    diffTotalOldBytes = 0;
    diffTotalNewBytes = 0;
    imageItem = null;
  }

  bool get isComplete {
    switch (kind) {
      case DetailKind.image:
        return imageItem != null;
      case DetailKind.diff:
        final oldOk =
            diffTotalOldBytes == 0 || diffOldReassembler.isComplete;
        final newOk =
            diffTotalNewBytes == 0 || diffNewReassembler.isComplete;
        return oldOk && newOk;
      case DetailKind.toolInput:
      case DetailKind.toolOutput:
      case DetailKind.terminal:
      case DetailKind.thought:
      case DetailKind.shellStdout:
      case DetailKind.shellStderr:
        return textReassembler.isComplete;
    }
  }

  ReassembledDetailPart snapshot() => ReassembledDetailPart(
    partIndex: partIndex,
    kind: kind,
    partGeneration: partGeneration,
    isComplete: isComplete,
    encoding: encoding,
    toolOutputOrigin: toolOutputOrigin,
    text: kind == DetailKind.diff || kind == DetailKind.image
        ? null
        : textReassembler.buildText(),
    diffPath: diffPath,
    diffIsDeleted: kind == DetailKind.diff ? diffIsDeleted : null,
    diffAddedLines: kind == DetailKind.diff ? diffAddedLines : null,
    diffRemovedLines: kind == DetailKind.diff ? diffRemovedLines : null,
    diffOldText: kind == DetailKind.diff && diffHasOldText
        ? diffOldReassembler.buildText()
        : null,
    diffNewText: kind == DetailKind.diff ? diffNewReassembler.buildText() : null,
    terminalId: terminalId,
    terminalCommand: terminalCommand,
    terminalExitCode: terminalExitCode,
    imageAssetId: imageItem?.assetId,
    imageMimeType: imageItem?.mimeType,
    imageByteSize: imageItem?.byteSize,
    imageWidth: imageItem?.width,
    imageHeight: imageItem?.height,
    imageSha256: imageItem?.sha256,
    imageSource: imageItem?.source,
  );
}

/// Stateful per-entry / per-approval detail page reassembler enforcing
/// `ADR 0007 §4.5`:
/// - Contiguous `[0, total)` verification on every text & diff part.
/// - Handles `notModified: true`, `resetToStart: true`, and `replaced: true`.
/// - Marks [isIncomplete] whenever `hasMore == true` with a null cursor, or
///   when any received part has missing byte ranges.
final class EntryDetailReassembler {
  final Map<int, _MutableDetailPart> _parts = <int, _MutableDetailPart>{};
  String? _detailTag;
  bool _hasMore = false;
  DetailPageCursor? _nextCursor;
  bool _missingCursorFault = false;
  String? _faultMessage;
  Set<int>? _fullReloadSeenParts;
  String? _roundStartDetailTag;
  bool _roundTagDrifted = false;
  bool _hasCrossPageTagMismatch = false;

  String? get detailTag => _detailTag;

  bool get hasMore => _hasMore;

  DetailPageCursor? get nextCursor => _nextCursor;

  String? get faultMessage => _faultMessage;

  bool get hasCrossPageTagMismatch => _hasCrossPageTagMismatch;

  /// `true` when more pages remain, a cursor fault occurred, a multi-part
  /// paginated round saw `detailTag` drift across pages, or any part fails
  /// contiguous `[0, total)` coverage.
  bool get isIncomplete {
    if (_missingCursorFault || _hasCrossPageTagMismatch || _hasMore) {
      return true;
    }
    for (final p in _parts.values) {
      if (!p.isComplete) return true;
    }
    return false;
  }

  /// Tail cursor suitable for resuming incremental pulls of a running entry
  /// when its `detailTag` changes (`ADR 0007 §4.6`).
  ///
  /// Only valid when the entry has a single sliceable part at index 0; with
  /// multiple parts, earlier parts may have grown and cannot be observed by
  /// resuming from the tail of the last part, so callers must reload from start
  /// (`null` cursor).
  DetailPageCursor? get resumeCursor {
    if (_nextCursor != null) return _nextCursor;
    if (_parts.length != 1) return null;
    final only = _parts[0];
    if (only == null || only.kind == DetailKind.image) {
      return null;
    }
    if (only.kind == DetailKind.diff) {
      final offset =
          only.diffOldReassembler.contiguousPrefixBytes +
          only.diffNewReassembler.contiguousPrefixBytes;
      return DetailPageCursor(
        partIndex: 0,
        partGeneration: only.partGeneration,
        byteOffset: offset,
      );
    }
    return DetailPageCursor(
      partIndex: 0,
      partGeneration: only.partGeneration,
      byteOffset: only.textReassembler.contiguousPrefixBytes,
    );
  }

  List<ReassembledDetailPart> get parts {
    final indices = _parts.keys.toList()..sort();
    return List<ReassembledDetailPart>.unmodifiable(
      indices.map((i) => _parts[i]!.snapshot()),
    );
  }

  void clear() {
    _parts.clear();
    _detailTag = null;
    _hasMore = false;
    _nextCursor = null;
    _missingCursorFault = false;
    _faultMessage = null;
    _fullReloadSeenParts = null;
    _roundStartDetailTag = null;
    _roundTagDrifted = false;
    _hasCrossPageTagMismatch = false;
  }

  /// Applies one `session.entry.detail.result` page.
  ///
  /// Pass [fromStart] when this page was requested with a `null` cursor so any
  /// vanished trailing parts are pruned once the full reload finishes without
  /// blanking already-displayed content mid-reload.
  void applyPage(SessionEntryDetailResult page, {bool fromStart = false}) {
    if (page.notModified) {
      _detailTag = page.detailTag;
      return;
    }
    final startingNewRound = fromStart || page.resetToStart || !_hasMore;
    if (startingNewRound) {
      _roundStartDetailTag = page.detailTag;
      _roundTagDrifted = false;
      _hasCrossPageTagMismatch = false;
    } else if (_roundStartDetailTag != null &&
        page.detailTag != _roundStartDetailTag) {
      _roundTagDrifted = true;
    }
    if (page.resetToStart) {
      _parts.clear();
      _missingCursorFault = false;
      _faultMessage = null;
      _fullReloadSeenParts = null;
    } else if (fromStart) {
      _fullReloadSeenParts = <int>{};
    }
    for (final item in page.items) {
      _fullReloadSeenParts?.add(item.partIndex);
      _applyItem(item);
    }
    _hasMore = page.hasMore;
    _nextCursor = page.nextCursor;
    if (page.hasMore && page.nextCursor == null) {
      _detailTag = page.detailTag;
      _missingCursorFault = true;
      _faultMessage = 'Detail page reported hasMore=true with null nextCursor.';
    } else {
      _missingCursorFault = false;
      _faultMessage = null;
      if (!page.hasMore) {
        if (_fullReloadSeenParts != null) {
          final seen = _fullReloadSeenParts!;
          _parts.removeWhere((idx, _) => !seen.contains(idx));
          _fullReloadSeenParts = null;
        }
        if (_roundTagDrifted && _parts.length > 1) {
          _hasCrossPageTagMismatch = true;
          _faultMessage =
              'Detail tag changed mid-pagination across multiple parts.';
          _detailTag = _roundStartDetailTag;
        } else {
          _detailTag = page.detailTag;
        }
      } else if (startingNewRound) {
        _detailTag = page.detailTag;
      }
    }
  }

  /// Applies inline page 1 from a `PaginatedPendingPermissionPayload`.
  void applyInlineApprovalItems({
    required List<DetailPageItem> items,
    required bool hasMoreDetail,
    required DetailPageCursor? nextDetailCursor,
  }) {
    _parts.clear();
    _missingCursorFault = false;
    _faultMessage = null;
    _roundStartDetailTag = null;
    _roundTagDrifted = false;
    _hasCrossPageTagMismatch = false;
    for (final item in items) {
      _applyItem(item);
    }
    _hasMore = hasMoreDetail;
    _nextCursor = nextDetailCursor;
    if (hasMoreDetail && nextDetailCursor == null) {
      _missingCursorFault = true;
      _faultMessage =
          'Approval reported hasMoreDetail=true with null nextDetailCursor.';
    }
  }

  void _applyItem(DetailPageItem item) {
    final existing = _parts[item.partIndex];
    final part = existing ??
        _MutableDetailPart(
          partIndex: item.partIndex,
          kind: item.kind,
          partGeneration: item.partGeneration,
        );
    _parts[item.partIndex] = part;

    final shouldReset =
        existing != null &&
        (item.replaced ||
            part.partGeneration != item.partGeneration ||
            part.kind != item.kind);
    if (shouldReset) {
      part.resetForGeneration(item.partGeneration, item.kind);
    }

    switch (item) {
      case ToolInputDetailItem():
        part.encoding = item.encoding;
        part.textReassembler.addSlice(
          item.data,
          item.slice,
          reset: item.replaced,
        );
      case ToolOutputDetailItem():
        part.toolOutputOrigin = item.origin;
        part.encoding = item.encoding;
        part.textReassembler.addSlice(
          item.data,
          item.slice,
          reset: item.replaced,
        );
      case TerminalDetailItem():
        part.terminalId = item.terminalId;
        part.terminalCommand = item.command;
        part.terminalExitCode = item.exitCode;
        part.textReassembler.addSlice(
          item.output,
          item.slice,
          reset: item.replaced,
        );
      case ThoughtDetailItem():
        part.textReassembler.addSlice(
          item.text,
          item.slice,
          reset: item.replaced,
        );
      case ShellStdoutDetailItem():
        part.textReassembler.addSlice(
          item.data,
          item.slice,
          reset: item.replaced,
        );
      case ShellStderrDetailItem():
        part.textReassembler.addSlice(
          item.data,
          item.slice,
          reset: item.replaced,
        );
      case DiffDetailItem():
        part.diffPath = item.path;
        part.diffIsDeleted = item.isDeleted;
        part.diffAddedLines = item.addedLines;
        part.diffRemovedLines = item.removedLines;
        part.diffTotalOldBytes = item.slice.totalOldBytes;
        part.diffTotalNewBytes = item.slice.totalNewBytes;
        if (item.oldText != null) {
          part.diffHasOldText = true;
          if (item.slice.section == DiffTextSection.old) {
            part.diffOldReassembler.addSlice(
              item.oldText!,
              TextByteSlice(
                offsetBytes: item.slice.offsetBytes,
                lengthBytes: item.slice.lengthBytes,
                totalBytes: item.slice.totalOldBytes,
                isComplete:
                    item.slice.offsetBytes + item.slice.lengthBytes ==
                    item.slice.totalOldBytes,
              ),
              reset: item.replaced,
            );
          } else if (item.slice.offsetBytes == 0 && item.slice.isComplete) {
            // Single-page complete diff bundles full `oldText` alongside `newText`.
            final oldLen = utf8.encode(item.oldText!).length;
            part.diffOldReassembler.addSlice(
              item.oldText!,
              TextByteSlice(
                offsetBytes: 0,
                lengthBytes: oldLen,
                totalBytes: item.slice.totalOldBytes,
                isComplete: oldLen == item.slice.totalOldBytes,
              ),
              reset: item.replaced,
            );
          }
        }
        if (item.slice.section == DiffTextSection.newSection) {
          part.diffNewReassembler.addSlice(
            item.newText,
            TextByteSlice(
              offsetBytes: item.slice.offsetBytes,
              lengthBytes: item.slice.lengthBytes,
              totalBytes: item.slice.totalNewBytes,
              isComplete:
                  item.slice.offsetBytes + item.slice.lengthBytes ==
                  item.slice.totalNewBytes,
            ),
            reset: item.replaced && item.oldText == null,
          );
        }
      case ImageDetailItem():
        part.imageItem = item;
    }
  }
}

/// Callback fetching one detail page for a running expanded card.
typedef DetailPageFetcher =
    Future<SessionEntryDetailResult> Function({
      required DetailTarget target,
      required DetailPageCursor? cursor,
      required String? ifNoneMatchTag,
    });

/// Per-card pull coordinator for running expanded entries (`ADR 0007 §4.6`).
///
/// Enforced invariants:
/// - **0 requests** while collapsed, left, or disconnected.
/// - **At most 1 in-flight request** per expanded card; multiple `detailTag`
///   changes while a request is in flight coalesce into at most 1 follow-up
///   request.
/// - Immediately stops pulling on [collapse], [onLeaveSession], or
///   [onDisconnected]; never auto-resumes on reconnect (user must re-expand or
///   tap Retry).
/// - On error / timeout (`15 s`), stops automatic pulling and exposes
///   [lastError] for manual user retry.
final class RunningDetailPullController {
  RunningDetailPullController({
    required this.target,
    required this.reassembler,
    required this.fetcher,
    this.onUpdated,
  });

  final DetailTarget target;
  final EntryDetailReassembler reassembler;
  final DetailPageFetcher fetcher;
  final void Function()? onUpdated;

  bool _expanded = false;
  bool _inFlight = false;
  bool _pendingFollowUp = false;
  String? _latestObservedTag;
  Object? _lastError;
  int _epoch = 0;
  int _mismatchReloadRemaining = 0;

  bool get isExpanded => _expanded;

  bool get isLoading => _inFlight;

  Object? get lastError => _lastError;

  /// Expands the card and initiates an on-demand pull (using `ifNoneMatchTag`
  /// when cached content is already complete).
  void expand({String? currentDetailTag}) {
    if (currentDetailTag != null && currentDetailTag.isNotEmpty) {
      _latestObservedTag = currentDetailTag;
    }
    _expanded = true;
    _lastError = null;
    if (!_inFlight) {
      _mismatchReloadRemaining = 1;
      unawaited(_startPull());
    } else {
      _pendingFollowUp = true;
    }
  }

  /// Collapses the card and immediately stops all future pulls.
  void collapse() {
    final wasInFlight = _inFlight;
    _expanded = false;
    _pendingFollowUp = false;
    _mismatchReloadRemaining = 0;
    _epoch++;
    _inFlight = false;
    if (wasInFlight) {
      onUpdated?.call();
    }
  }

  /// Stops pulling when leaving the session view.
  void onLeaveSession() => collapse();

  /// Stops pulling on WebSocket disconnect; never auto-resumes on reconnect.
  void onDisconnected() => collapse();

  /// Notifies the controller that a catalog delta updated this entry's
  /// `detailTag`.
  ///
  /// Does nothing when collapsed (0 requests). When expanded and already
  /// pulling, coalesces into a single follow-up pull after the active request
  /// completes.
  void onCatalogDetailTagChanged(String nextDetailTag) {
    if (nextDetailTag.isEmpty || nextDetailTag == _latestObservedTag) return;
    _latestObservedTag = nextDetailTag;
    if (!_expanded) return;
    if (reassembler.detailTag == nextDetailTag && !reassembler.isIncomplete) {
      return;
    }
    if (_inFlight) {
      _pendingFollowUp = true;
      return;
    }
    _lastError = null;
    _mismatchReloadRemaining = 1;
    unawaited(_startPull());
  }

  /// Manual user retry after a timeout or transient failure (`ADR 0007 §2.4`).
  void retry() {
    if (!_expanded) {
      _expanded = true;
    }
    _lastError = null;
    if (!_inFlight) {
      _mismatchReloadRemaining = 1;
      unawaited(_startPull());
    }
  }

  Future<void> _startPull() async {
    if (!_expanded || _inFlight) return;
    final runEpoch = _epoch;
    _inFlight = true;
    _pendingFollowUp = false;
    onUpdated?.call();

    try {
      final hasCachedComplete =
          reassembler.detailTag != null && !reassembler.isIncomplete;
      final cursor = reassembler.hasMore
          ? reassembler.nextCursor
          : (hasCachedComplete &&
                    _latestObservedTag != null &&
                    reassembler.detailTag != _latestObservedTag
                ? reassembler.resumeCursor
                : null);
      final ifNoneMatch =
          cursor == null && hasCachedComplete ? reassembler.detailTag : null;

      final result = await fetcher(
        target: target,
        cursor: cursor,
        ifNoneMatchTag: ifNoneMatch,
      );
      if (runEpoch != _epoch || !_expanded) return;

      reassembler.applyPage(result, fromStart: cursor == null);
      // If no newer catalog delta arrived while this RPC was in flight, the
      // host response's detailTag is authoritative (it may already be ahead of
      // the last delta we saw). Syncing prevents an infinite spin loop.
      if (!_pendingFollowUp &&
          !reassembler.hasCrossPageTagMismatch &&
          reassembler.detailTag != null) {
        _latestObservedTag = reassembler.detailTag;
      }
      _lastError = null;
    } catch (err) {
      if (runEpoch != _epoch || !_expanded) return;
      _lastError = err;
      _pendingFollowUp = false;
    } finally {
      if (runEpoch == _epoch) {
        var shouldContinue = false;
        if (_expanded && _lastError == null) {
          final needsMorePages =
              reassembler.hasMore && reassembler.nextCursor != null;
          final needsMismatchReload =
              !needsMorePages &&
              reassembler.hasCrossPageTagMismatch &&
              _mismatchReloadRemaining > 0;
          final needsTagCatchUp =
              !needsMorePages &&
              !reassembler.hasCrossPageTagMismatch &&
              _pendingFollowUp &&
              (_latestObservedTag == null ||
                  reassembler.detailTag != _latestObservedTag);
          if (needsMorePages || needsMismatchReload || needsTagCatchUp) {
            if (needsMismatchReload) {
              _mismatchReloadRemaining--;
            }
            _pendingFollowUp = false;
            shouldContinue = true;
          }
        }
        _inFlight = false;
        if (shouldContinue) {
          unawaited(_startPull());
        } else {
          onUpdated?.call();
        }
      }
    }
  }
}
