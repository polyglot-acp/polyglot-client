import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart' show immutable;

import '../infra/hub_protocol.dart';
import 'session_diff_models.dart';

/// Immutable image asset metadata discovered from a fetched `DetailKind.image`
/// detail part (`ADR 0007 §4.6`), used for on-demand HTTP binary viewing via
/// `GET /v1/nodes/{nodeId}/files/raw`.
@immutable
final class RemoteImageAssetRef {
  const RemoteImageAssetRef({
    required this.assetId,
    required this.mimeType,
    required this.byteSize,
    required this.source,
    this.width,
    this.height,
    this.sha256,
  });

  final String assetId;
  final String mimeType;
  final int byteSize;
  final EntryAssetSource source;
  final int? width;
  final int? height;
  final String? sha256;
}

/// Immutable catalog + on-demand detail state tracked per transcript entry (or
/// nested `landedTrace` item) on a remote mirrored session (`ADR 0007`).
@immutable
final class RemoteCatalogEntryMeta {
  const RemoteCatalogEntryMeta({
    this.toolName,
    this.portal,
    this.changedFiles = const <ToolFileChangeSummary>[],
    this.detailParts = const <DetailPartSummary>[],
    this.detailTag,
    this.durationMs,
    this.isTextIncomplete = false,
    this.isDetailLoading = false,
    this.isDetailLoaded = false,
    this.isDetailIncomplete = false,
    this.hasMoreDetail = false,
    this.detailError,
    this.detailTimedOut = false,
    this.imageRefs = const <RemoteImageAssetRef>[],
  });

  final String? toolName;
  final SessionPortalMeta? portal;
  final List<ToolFileChangeSummary> changedFiles;
  final List<DetailPartSummary> detailParts;
  final String? detailTag;
  final int? durationMs;

  /// `true` when reverse prose pagination detected a byte-range gap or a
  /// missing continuation cursor.
  final bool isTextIncomplete;

  /// `true` while an on-demand `session.entry.detail.get` page is in flight.
  final bool isDetailLoading;

  /// `true` once at least one detail page has been fetched for this entry.
  final bool isDetailLoaded;

  /// `true` when detail slice reassembly detected a byte-range gap, missing
  /// continuation cursor, or truncated part.
  final bool isDetailIncomplete;

  /// `true` when additional detail pages remain on the host.
  final bool hasMoreDetail;

  /// Non-null user-facing error from the most recent detail fetch (including
  /// 15 s single-flight deadline timeouts; never auto-retried).
  final String? detailError;

  /// `true` when [detailError] resulted from a per-page timeout so UI can
  /// surface a manual retry control clearly.
  final bool detailTimedOut;

  /// On-demand HTTP binary image references discovered from fetched detail
  /// parts (`GET /v1/nodes/{nodeId}/files/raw`).
  final List<RemoteImageAssetRef> imageRefs;

  int get totalDetailBytes =>
      detailParts.fold<int>(0, (sum, part) => sum + part.byteSize);

  bool get hasAnyDetails => detailParts.isNotEmpty;

  (int added, int removed) get catalogDiffDelta {
    var added = 0;
    var removed = 0;
    for (final file in changedFiles) {
      added += file.addedLines;
      removed += file.removedLines;
    }
    return (added, removed);
  }

  RemoteCatalogEntryMeta copyWith({
    String? toolName,
    SessionPortalMeta? portal,
    List<ToolFileChangeSummary>? changedFiles,
    List<DetailPartSummary>? detailParts,
    String? detailTag,
    int? durationMs,
    bool? isTextIncomplete,
    bool? isDetailLoading,
    bool? isDetailLoaded,
    bool? isDetailIncomplete,
    bool? hasMoreDetail,
    String? detailError,
    bool clearDetailError = false,
    bool? detailTimedOut,
    List<RemoteImageAssetRef>? imageRefs,
  }) => RemoteCatalogEntryMeta(
    toolName: toolName ?? this.toolName,
    portal: portal ?? this.portal,
    changedFiles: changedFiles ?? this.changedFiles,
    detailParts: detailParts ?? this.detailParts,
    detailTag: detailTag ?? this.detailTag,
    durationMs: durationMs ?? this.durationMs,
    isTextIncomplete: isTextIncomplete ?? this.isTextIncomplete,
    isDetailLoading: isDetailLoading ?? this.isDetailLoading,
    isDetailLoaded: isDetailLoaded ?? this.isDetailLoaded,
    isDetailIncomplete: isDetailIncomplete ?? this.isDetailIncomplete,
    hasMoreDetail: hasMoreDetail ?? this.hasMoreDetail,
    detailError: clearDetailError ? null : (detailError ?? this.detailError),
    detailTimedOut: clearDetailError
        ? false
        : (detailTimedOut ?? this.detailTimedOut),
    imageRefs: imageRefs ?? this.imageRefs,
  );
}

/// Immutable paginated detail state for an active remote approval (`permission`
/// or `cross_session_dispatch`) whose full content exceeded the inline page
/// budget (`ADR 0007 §4.7`).
@immutable
final class RemoteApprovalDetailState {
  const RemoteApprovalDetailState({
    required this.approvalId,
    required this.hasMoreDetail,
    this.nextCursor,
    this.totalDetailBytes = 0,
    this.inlineDetailItems = const <DetailPageItem>[],
    this.isLoadingMore = false,
    this.loadMoreError,
    this.isIncomplete = false,
  });

  final String approvalId;
  final bool hasMoreDetail;
  final DetailPageCursor? nextCursor;
  final int totalDetailBytes;
  final List<DetailPageItem> inlineDetailItems;
  final bool isLoadingMore;
  final String? loadMoreError;
  final bool isIncomplete;

  bool get isPartialContent => hasMoreDetail || isIncomplete;

  RemoteApprovalDetailState copyWith({
    bool? hasMoreDetail,
    DetailPageCursor? nextCursor,
    bool clearNextCursor = false,
    int? totalDetailBytes,
    List<DetailPageItem>? inlineDetailItems,
    bool? isLoadingMore,
    String? loadMoreError,
    bool clearLoadMoreError = false,
    bool? isIncomplete,
  }) => RemoteApprovalDetailState(
    approvalId: approvalId,
    hasMoreDetail: hasMoreDetail ?? this.hasMoreDetail,
    nextCursor: clearNextCursor ? null : (nextCursor ?? this.nextCursor),
    totalDetailBytes: totalDetailBytes ?? this.totalDetailBytes,
    inlineDetailItems: inlineDetailItems ?? this.inlineDetailItems,
    isLoadingMore: isLoadingMore ?? this.isLoadingMore,
    loadMoreError: clearLoadMoreError
        ? null
        : (loadMoreError ?? this.loadMoreError),
    isIncomplete: isIncomplete ?? this.isIncomplete,
  );
}

/// Immutable per-session catalog overlay attached to `SessionSnapshot` for
/// remote mirrored sessions (`ADR 0007`), keeping local FFI models clean while
/// exposing catalog summaries, on-demand detail states, paginated approval
/// states, and on-demand `session.diffs.read` results to UI widgets.
@immutable
final class RemoteSessionCatalogOverlay {
  const RemoteSessionCatalogOverlay({
    this.entryMetaById = const <String, RemoteCatalogEntryMeta>{},
    this.approvalDetailById = const <String, RemoteApprovalDetailState>{},
    this.catalogTouchedFiles = const <ToolFileChangeSummary>[],
    this.remoteConsolidatedDiffs,
    this.diffsLoading = false,
    this.diffsError,
    this.subscribeError,
  });

  final Map<String, RemoteCatalogEntryMeta> entryMetaById;
  final Map<String, RemoteApprovalDetailState> approvalDetailById;
  final List<ToolFileChangeSummary> catalogTouchedFiles;
  final List<SessionDiffEntry>? remoteConsolidatedDiffs;
  final bool diffsLoading;
  final String? diffsError;
  final String? subscribeError;

  static String metaKey(String entryId, {String? traceEntryId}) =>
      (traceEntryId == null || traceEntryId.isEmpty)
      ? entryId
      : '$entryId/$traceEntryId';

  RemoteCatalogEntryMeta? entryMeta(String entryId, {String? traceEntryId}) =>
      entryMetaById[metaKey(entryId, traceEntryId: traceEntryId)];

  RemoteApprovalDetailState? approvalDetail(String? approvalId) =>
      (approvalId == null || approvalId.isEmpty)
      ? null
      : approvalDetailById[approvalId];

  List<SessionFileChange> toSessionFileChanges(String workspacePath) =>
      List<SessionFileChange>.unmodifiable([
        for (final f in catalogTouchedFiles)
          SessionFileChange(
            path: f.path,
            displayPath: displayRelativePath(f.path, workspacePath),
            kind: f.isDeleted ? 'delete' : 'edit',
            status: ToolCallStatus.completed,
            addedLines: f.addedLines,
            removedLines: f.removedLines,
            hasDiff: !f.isDeleted && (f.addedLines > 0 || f.removedLines > 0),
            isDeleted: f.isDeleted,
          ),
      ]);

  RemoteSessionCatalogOverlay withEntryMeta(
    String entryId,
    RemoteCatalogEntryMeta meta, {
    String? traceEntryId,
  }) {
    final next = Map<String, RemoteCatalogEntryMeta>.of(entryMetaById);
    next[metaKey(entryId, traceEntryId: traceEntryId)] = meta;
    return copyWith(
      entryMetaById: Map<String, RemoteCatalogEntryMeta>.unmodifiable(next),
    );
  }

  RemoteSessionCatalogOverlay withApprovalDetail(
    RemoteApprovalDetailState detail,
  ) {
    final next = Map<String, RemoteApprovalDetailState>.of(approvalDetailById);
    next[detail.approvalId] = detail;
    return copyWith(
      approvalDetailById: Map<String, RemoteApprovalDetailState>.unmodifiable(
        next,
      ),
    );
  }

  RemoteSessionCatalogOverlay withoutApprovalDetail(String approvalId) {
    if (!approvalDetailById.containsKey(approvalId)) return this;
    final next = Map<String, RemoteApprovalDetailState>.of(approvalDetailById)
      ..remove(approvalId);
    return copyWith(
      approvalDetailById: Map<String, RemoteApprovalDetailState>.unmodifiable(
        next,
      ),
    );
  }

  RemoteSessionCatalogOverlay copyWith({
    Map<String, RemoteCatalogEntryMeta>? entryMetaById,
    Map<String, RemoteApprovalDetailState>? approvalDetailById,
    List<ToolFileChangeSummary>? catalogTouchedFiles,
    List<SessionDiffEntry>? remoteConsolidatedDiffs,
    bool clearRemoteConsolidatedDiffs = false,
    bool? diffsLoading,
    String? diffsError,
    bool clearDiffsError = false,
    String? subscribeError,
    bool clearSubscribeError = false,
  }) => RemoteSessionCatalogOverlay(
    entryMetaById: entryMetaById ?? this.entryMetaById,
    approvalDetailById: approvalDetailById ?? this.approvalDetailById,
    catalogTouchedFiles: catalogTouchedFiles ?? this.catalogTouchedFiles,
    remoteConsolidatedDiffs: clearRemoteConsolidatedDiffs
        ? null
        : (remoteConsolidatedDiffs ?? this.remoteConsolidatedDiffs),
    diffsLoading: diffsLoading ?? this.diffsLoading,
    diffsError: clearDiffsError ? null : (diffsError ?? this.diffsError),
    subscribeError: clearSubscribeError
        ? null
        : (subscribeError ?? this.subscribeError),
  );
}
