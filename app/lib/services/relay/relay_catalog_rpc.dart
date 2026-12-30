part of '../hub_relay_service.dart';

/// Outbound catalog pagination, on-demand detail, diff, and entry-asset RPC
/// forwarders for [HubRelayService] (`ADR 0007`).
extension HubRelayCatalogRpcExtension on HubRelayService {
  /// Requests an older reverse-chronological catalog page for a remote session
  /// via `session.entries.page` governed by the single-flight page scheduler
  /// (`ADR 0007 §4.3`).
  Future<SessionEntriesPageResult> fetchRemoteSessionEntriesPage({
    required String nodeId,
    required String sessionId,
    CatalogPageCursor? beforeCursor,
    int? maxEntries = 60,
    HubPagePriority priority = HubPagePriority.activeHistoryPage,
    Duration? deadline,
  }) => _transport.fetchRemoteSessionEntriesPage(
    nodeId: nodeId,
    sessionId: sessionId,
    beforeCursor: beforeCursor,
    maxEntries: maxEntries,
    priority: priority,
    deadline: deadline,
  );

  /// Requests paginated entry or approval detail slices on demand via
  /// `session.entry.detail.get` (`ADR 0007 §4.5, §4.7`).
  Future<SessionEntryDetailResult> fetchRemoteSessionEntryDetail({
    required String nodeId,
    required String sessionId,
    required DetailTarget target,
    List<DetailKind>? kinds,
    DetailPageCursor? cursor,
    String? ifNoneMatchTag,
    HubPagePriority priority = HubPagePriority.activeEntryDetail,
    Duration? deadline,
    HubRelayCancellationToken? cancelToken,
  }) => _transport.fetchRemoteSessionEntryDetail(
    nodeId: nodeId,
    sessionId: sessionId,
    target: target,
    kinds: kinds,
    cursor: cursor,
    ifNoneMatchTag: ifNoneMatchTag,
    priority: priority,
    deadline: deadline,
    cancelToken: cancelToken,
  );

  /// Loads consolidated diffs on demand for a remote session via
  /// `session.diffs.read` (`ADR 0007 §3.2`).
  Future<SessionDiffsResult> fetchRemoteSessionDiffs({
    required String nodeId,
    required String sessionId,
    bool includeContent = true,
    int? maxCharsPerDiff,
  }) => _transport.fetchRemoteSessionDiffs(
    nodeId: nodeId,
    sessionId: sessionId,
    includeContent: includeContent,
    maxCharsPerDiff: maxCharsPerDiff,
  );

  /// Streams raw image/attachment bytes for an expanded `ImageAssetRef` over
  /// the HTTP binary channel (`GET /v1/nodes/{nodeId}/files/raw`).
  Future<HubRemoteFileBytesResult> fetchRemoteEntryAssetBytes({
    required String nodeId,
    required String sessionId,
    required String entryId,
    required String assetId,
    String? traceEntryId,
    int? maxWidth,
    String? ifNoneMatch,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
  }) => _transport.fetchRemoteEntryAssetBytes(
    nodeId: nodeId,
    sessionId: sessionId,
    entryId: entryId,
    assetId: assetId,
    traceEntryId: traceEntryId,
    maxWidth: maxWidth,
    ifNoneMatch: ifNoneMatch,
    timeout: timeout,
    cancelToken: cancelToken,
  );
}
