import 'package:polyglot_core/polyglot_core.dart'
    show HubClientTransport, HubClientTransportRpc;

import '../../infra/hub_protocol.dart';

/// Standalone outbound catalog pagination, on-demand detail, diff, and
/// entry-asset RPC collaborator (`ADR 0007`, `ADR 0010`).
///
/// Wraps [HubClientTransport] directly so [HubRelayService] composes catalog
/// RPC forwarding without `part`/`part of` coupling or import cycles.
final class RelayCatalogRpcClient {
  const RelayCatalogRpcClient({required this.transport});

  final HubClientTransport transport;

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
  }) => transport.fetchRemoteSessionEntriesPage(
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
  }) => transport.fetchRemoteSessionEntryDetail(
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
  }) => transport.fetchRemoteSessionDiffs(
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
  }) => transport.fetchRemoteEntryAssetBytes(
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
