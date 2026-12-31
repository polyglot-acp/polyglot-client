import 'dart:async';

import '../../infra/host_memory_governance.dart';
import '../../infra/hub_protocol.dart';
import '../../session/hub_catalog_mapper.dart';
import '../../session/remote_catalog_state.dart';
import '../../session/transcript_models.dart';

typedef EntryDetailFetcher =
    Future<SessionEntryDetailResult> Function({
      required String nodeId,
      required String sessionId,
      required DetailTarget target,
      List<DetailKind>? kinds,
      DetailPageCursor? cursor,
      String? ifNoneMatchTag,
      HubRelayCancellationToken? cancelToken,
    });

typedef SessionDiffsFetcher =
    Future<SessionDiffsResult> Function({
      required String nodeId,
      required String sessionId,
      bool includeContent,
      int? maxCharsPerDiff,
    });

typedef EntryAssetBytesFetcher =
    Future<HubRemoteFileBytesResult> Function({
      required String nodeId,
      required String sessionId,
      required String entryId,
      required String assetId,
      String? traceEntryId,
      int? maxWidth,
      String? ifNoneMatch,
    });

/// Manages on-demand remote entry detail fetching, running-entry `detailTag`
/// pull controllers, paginated approval detail loading, on-demand
/// `session.diffs.read` loading, and bounded HTTP entry-asset caching
/// (`ADR 0007 §2.4, §4.5, §4.6, §4.7`).
///
/// Hard invariants enforced:
/// - Unopened cards emit **0** detail and **0** file requests (including across
///   scroll, reconnect, and re-subscribe).
/// - Expanding a card uses cached reassembled details when `detailTag` is
///   unchanged; otherwise fetches sequentially via the connection-wide
///   single-flight scheduler.
/// - Collapsing a card, leaving a session, or disconnecting immediately stops
///   running pulls; reconnect NEVER auto-resumes detail pulls.
/// - Per-page timeouts (`15 s`) never auto-retry; they surface error state for
///   explicit manual retry.
final class RelayMirrorDetailManager {
  RelayMirrorDetailManager({
    required this.isConnected,
    required this.getSnapshot,
    required this.setSnapshot,
    this.onFetchEntryDetail,
    this.onFetchSessionDiffs,
    this.onFetchEntryAssetBytes,
  });

  static const int maxCachedAssetEntries = 64;
  static const int maxDetailPagesPerExpand = 64;

  final bool Function() isConnected;
  final SessionSnapshot? Function(String sessionKey) getSnapshot;
  final void Function(String sessionKey, SessionSnapshot next) setSnapshot;
  final EntryDetailFetcher? onFetchEntryDetail;
  final SessionDiffsFetcher? onFetchSessionDiffs;
  final EntryAssetBytesFetcher? onFetchEntryAssetBytes;

  final Map<String, Map<String, EntryDetailReassembler>> _reassemblersBySession =
      <String, Map<String, EntryDetailReassembler>>{};
  final Map<String, Map<String, RunningDetailPullController>>
  _pullControllersBySession =
      <String, Map<String, RunningDetailPullController>>{};
  final Map<String, Map<String, HubRelayCancellationToken>>
  _activeDetailCancelTokens =
      <String, Map<String, HubRelayCancellationToken>>{};
  final Map<String, Set<String>> _expandedBySession = <String, Set<String>>{};
  final Map<String, Set<String>> _disconnectedExpandedBySession =
      <String, Set<String>>{};
  final BoundedMap<String, HubRemoteFileBytesResult> _assetCache =
      BoundedMap<String, HubRemoteFileBytesResult>(
        maxEntries: maxCachedAssetEntries,
      );
  final Map<String, Future<HubRemoteFileBytesResult>> _assetInFlight =
      <String, Future<HubRemoteFileBytesResult>>{};

  static String _entryKey(String entryId, {String? traceEntryId}) =>
      RemoteSessionCatalogOverlay.metaKey(entryId, traceEntryId: traceEntryId);

  /// Called when a user explicitly expands a remote card (`ToolCallRow`,
  /// `PolyglotThoughtRow`, `LocalShellCard`, or `landedTrace` item) or taps
  /// manual Retry after a timeout/error.
  Future<void> requestEntryDetail({
    required String sessionKey,
    required String nodeId,
    required String sessionId,
    required String entryId,
    String? traceEntryId,
    bool forceRetry = false,
  }) async {
    final fetcher = onFetchEntryDetail;
    if (fetcher == null || !isConnected()) return;

    final eKey = _entryKey(entryId, traceEntryId: traceEntryId);
    _disconnectedExpandedBySession[sessionKey]?.remove(eKey);
    final expanded = _expandedBySession.putIfAbsent(
      sessionKey,
      () => <String>{},
    );
    expanded.add(eKey);

    final snap = getSnapshot(sessionKey);
    if (snap == null) return;
    final meta = snap.remoteCatalog?.entryMeta(
      entryId,
      traceEntryId: traceEntryId,
    );

    final reassemblers = _reassemblersBySession.putIfAbsent(
      sessionKey,
      () => <String, EntryDetailReassembler>{},
    );
    final reassembler = reassemblers.putIfAbsent(
      eKey,
      EntryDetailReassembler.new,
    );

    // Serve from local cache with 0 wire requests when detailTag is unchanged
    // and all pages are already loaded cleanly.
    if (!forceRetry &&
        meta != null &&
        meta.isDetailLoaded &&
        !meta.isDetailIncomplete &&
        !reassembler.hasMore &&
        meta.detailTag != null &&
        reassembler.detailTag == meta.detailTag) {
      return;
    }

    if (forceRetry) {
      reassembler.clear();
    }

    final target = EntryDetailTarget(
      entryId: entryId,
      traceEntryId: traceEntryId,
    );
    late final RunningDetailPullController controller;
    controller = _pullControllersBySession
        .putIfAbsent(
          sessionKey,
          () => <String, RunningDetailPullController>{},
        )
        .putIfAbsent(
          eKey,
          () => RunningDetailPullController(
            target: target,
            reassembler: reassembler,
            fetcher: ({
              required target,
              cursor,
              ifNoneMatchTag,
            }) async {
              final tokens = _activeDetailCancelTokens.putIfAbsent(
                sessionKey,
                () => <String, HubRelayCancellationToken>{},
              );
              tokens[eKey]?.cancel();
              final token = HubRelayCancellationToken();
              tokens[eKey] = token;
              try {
                return await fetcher(
                  nodeId: nodeId,
                  sessionId: sessionId,
                  target: target,
                  cursor: cursor,
                  ifNoneMatchTag: ifNoneMatchTag,
                  cancelToken: token,
                );
              } finally {
                if (identical(tokens[eKey], token)) {
                  tokens.remove(eKey);
                }
              }
            },
            onUpdated: () {
              final cur = getSnapshot(sessionKey);
              if (cur == null) return;
              final err = controller.lastError;
              setSnapshot(
                sessionKey,
                HubCatalogMapper.applyReassembledEntryDetail(
                  cur,
                  entryId: entryId,
                  traceEntryId: traceEntryId,
                  reassembler: reassembler,
                  isLoading: controller.isLoading,
                  error: err?.toString(),
                  timedOut: err is HubPageTimeoutException,
                ),
              );
            },
          ),
        );

    if (forceRetry) {
      controller.retry();
    } else {
      controller.expand(currentDetailTag: meta?.detailTag);
    }
  }

  /// Called when a user collapses a remote card: stops any active running pull
  /// immediately without wiping already-cached content.
  void collapseEntryDetail({
    required String sessionKey,
    required String entryId,
    String? traceEntryId,
  }) {
    final eKey = _entryKey(entryId, traceEntryId: traceEntryId);
    _expandedBySession[sessionKey]?.remove(eKey);
    _disconnectedExpandedBySession[sessionKey]?.remove(eKey);
    _pullControllersBySession[sessionKey]?[eKey]?.collapse();
    _activeDetailCancelTokens[sessionKey]?.remove(eKey)?.cancel();
  }

  /// Receives running-entry `detailTag` signals from catalog deltas.
  ///
  /// Strictly no-ops when the card is collapsed (0 wire requests). For cards
  /// that were expanded before a disconnect, preserves zero auto-pulls on
  /// reconnect while flagging the retained body incomplete so UI shows Retry.
  void onRunningDetailSignal({
    required String sessionKey,
    required CatalogRunningDetailSignal signal,
  }) {
    final expanded = _expandedBySession[sessionKey];
    if (expanded != null && expanded.contains(signal.entryId)) {
      final controller =
          _pullControllersBySession[sessionKey]?[signal.entryId];
      if (controller == null) return;
      if (controller.isExpanded) {
        controller.onCatalogDetailTagChanged(signal.detailTag);
      } else {
        controller.expand(currentDetailTag: signal.detailTag);
      }
      // If a detail RPC response arrived ahead of the catalog delta, reconcile
      // the catalog metadata cleanly once the matching delta catches up without
      // issuing an extra wire request.
      _reconcileMatchedReassembler(
        sessionKey: sessionKey,
        entryId: signal.entryId,
        detailTag: signal.detailTag,
        controller: controller,
      );
      return;
    }
    final disconnected = _disconnectedExpandedBySession[sessionKey];
    if (disconnected != null && disconnected.contains(signal.entryId)) {
      final reassembler = _reassemblersBySession[sessionKey]?[signal.entryId];
      if (reassembler != null && reassembler.detailTag == signal.detailTag) {
        return;
      }
      final snap = getSnapshot(sessionKey);
      final overlay = snap?.remoteCatalog;
      final meta = overlay?.entryMeta(signal.entryId);
      if (snap == null || overlay == null || meta == null) return;
      if (!meta.isDetailIncomplete || meta.isDetailLoaded) {
        setSnapshot(
          sessionKey,
          snap.copyWith(
            remoteCatalog: overlay.withEntryMeta(
              signal.entryId,
              meta.copyWith(
                isDetailLoaded: false,
                isDetailIncomplete: true,
                isDetailLoading: false,
              ),
            ),
          ),
        );
      }
    }
  }

  /// Refreshes currently-expanded entries once after an in-session snapshot
  /// resync when their `detailTag` changed while still connected.
  ///
  /// Strictly no-ops after a disconnect because [stopAllOnDisconnect] clears
  /// [_expandedBySession], preserving zero automatic pulls on reconnect.
  void onSnapshotSynced({
    required String sessionKey,
    required String nodeId,
    required String sessionId,
    required SessionSnapshot snapshot,
  }) {
    if (!isConnected()) return;
    final expanded = _expandedBySession[sessionKey];
    if (expanded == null || expanded.isEmpty) return;
    final overlay = snapshot.remoteCatalog;
    if (overlay == null) return;
    final controllers = _pullControllersBySession[sessionKey];
    final reassemblers = _reassemblersBySession[sessionKey];
    for (final eKey in expanded.toList(growable: false)) {
      final meta = overlay.entryMetaById[eKey];
      final nextTag = meta?.detailTag;
      if (nextTag == null || nextTag.isEmpty) continue;
      final reassembler = reassemblers?[eKey];
      final controller = controllers?[eKey];
      if (reassembler != null && reassembler.detailTag == nextTag) {
        final slash = eKey.indexOf('/');
        final entryId = slash > 0 ? eKey.substring(0, slash) : eKey;
        final traceEntryId = slash > 0 && slash + 1 < eKey.length
            ? eKey.substring(slash + 1)
            : null;
        _reconcileMatchedReassembler(
          sessionKey: sessionKey,
          entryId: entryId,
          traceEntryId: traceEntryId,
          detailTag: nextTag,
          controller: controller,
        );
        continue;
      }
      if (controller != null) {
        if (controller.isExpanded) {
          controller.onCatalogDetailTagChanged(nextTag);
        } else {
          controller.expand(currentDetailTag: nextTag);
        }
      } else {
        final slash = eKey.indexOf('/');
        final entryId = slash > 0 ? eKey.substring(0, slash) : eKey;
        final traceEntryId = slash > 0 && slash + 1 < eKey.length
            ? eKey.substring(slash + 1)
            : null;
        unawaited(
          requestEntryDetail(
            sessionKey: sessionKey,
            nodeId: nodeId,
            sessionId: sessionId,
            entryId: entryId,
            traceEntryId: traceEntryId,
          ),
        );
      }
    }
  }

  void _reconcileMatchedReassembler({
    required String sessionKey,
    required String entryId,
    String? traceEntryId,
    required String detailTag,
    RunningDetailPullController? controller,
  }) {
    if (controller != null &&
        (controller.isLoading || controller.lastError != null)) {
      return;
    }
    final eKey = _entryKey(entryId, traceEntryId: traceEntryId);
    final reassembler = _reassemblersBySession[sessionKey]?[eKey];
    if (reassembler == null ||
        reassembler.hasMore ||
        reassembler.isIncomplete ||
        reassembler.detailTag != detailTag) {
      return;
    }
    final curSnap = getSnapshot(sessionKey);
    final curMeta = curSnap?.remoteCatalog?.entryMeta(
      entryId,
      traceEntryId: traceEntryId,
    );
    if (curSnap == null ||
        curMeta == null ||
        (curMeta.isDetailLoaded && !curMeta.isDetailIncomplete)) {
      return;
    }
    setSnapshot(
      sessionKey,
      HubCatalogMapper.applyReassembledEntryDetail(
        curSnap,
        entryId: entryId,
        traceEntryId: traceEntryId,
        reassembler: reassembler,
        isLoading: false,
      ),
    );
  }

  /// Loads the next detail page for an oversized pending remote approval
  /// (`ADR 0007 §4.7`). Approve/Reject remain enabled regardless of progress.
  Future<void> loadMoreApprovalDetail({
    required String sessionKey,
    required String nodeId,
    required String sessionId,
    required String approvalId,
  }) async {
    final fetcher = onFetchEntryDetail;
    if (fetcher == null || !isConnected()) return;
    final snap = getSnapshot(sessionKey);
    final overlay = snap?.remoteCatalog;
    final detail = overlay?.approvalDetail(approvalId);
    if (snap == null ||
        overlay == null ||
        detail == null ||
        !detail.hasMoreDetail ||
        detail.isLoadingMore) {
      return;
    }

    setSnapshot(
      sessionKey,
      snap.copyWith(
        remoteCatalog: overlay.withApprovalDetail(
          detail.copyWith(isLoadingMore: true, clearLoadMoreError: true),
        ),
      ),
    );

    try {
      final page = await fetcher(
        nodeId: nodeId,
        sessionId: sessionId,
        target: ApprovalDetailTarget(approvalId: approvalId),
        cursor: detail.nextCursor,
      );
      final latest = getSnapshot(sessionKey);
      if (latest == null) return;
      setSnapshot(
        sessionKey,
        HubCatalogMapper.applyApprovalDetailPage(
          latest,
          approvalId: approvalId,
          page: page,
        ),
      );
    } catch (err) {
      final latest = getSnapshot(sessionKey);
      final latestOverlay = latest?.remoteCatalog;
      final latestDetail = latestOverlay?.approvalDetail(approvalId);
      if (latest == null || latestOverlay == null || latestDetail == null) {
        return;
      }
      setSnapshot(
        sessionKey,
        latest.copyWith(
          remoteCatalog: latestOverlay.withApprovalDetail(
            latestDetail.copyWith(
              isLoadingMore: false,
              loadMoreError: err.toString(),
            ),
          ),
        ),
      );
    }
  }

  /// Fetches consolidated diffs on demand via `session.diffs.read` when the
  /// user opens the Review tab for a remote session (`ADR 0007 §3.2`).
  Future<void> loadSessionDiffs({
    required String sessionKey,
    required String nodeId,
    required String sessionId,
    bool includeContent = true,
  }) async {
    final fetcher = onFetchSessionDiffs;
    if (fetcher == null || !isConnected()) return;
    final snap = getSnapshot(sessionKey);
    if (snap == null) return;
    final overlay = snap.remoteCatalog ?? const RemoteSessionCatalogOverlay();
    if (overlay.diffsLoading) return;

    setSnapshot(
      sessionKey,
      snap.copyWith(
        remoteCatalog: overlay.copyWith(
          diffsLoading: true,
          clearDiffsError: true,
        ),
      ),
    );

    try {
      final res = await fetcher(
        nodeId: nodeId,
        sessionId: sessionId,
        includeContent: includeContent,
      );
      final latest = getSnapshot(sessionKey);
      if (latest == null) return;
      setSnapshot(
        sessionKey,
        HubCatalogMapper.applySessionDiffsResult(latest, res),
      );
    } catch (err) {
      final latest = getSnapshot(sessionKey);
      if (latest == null) return;
      final latestOverlay =
          latest.remoteCatalog ?? const RemoteSessionCatalogOverlay();
      setSnapshot(
        sessionKey,
        latest.copyWith(
          remoteCatalog: latestOverlay.copyWith(
            diffsLoading: false,
            diffsError: err.toString(),
          ),
        ),
      );
    }
  }

  /// Fetches raw image bytes for an expanded `ImageAssetRef` via the HTTP
  /// binary stream endpoint (`GET /v1/nodes/{nodeId}/files/raw`), serving
  /// subsequent renders from the bounded in-memory cache.
  Future<HubRemoteFileBytesResult> fetchEntryAssetBytes({
    required String nodeId,
    required String sessionId,
    required String entryId,
    required String assetId,
    String? traceEntryId,
    int? maxWidth,
  }) async {
    final fetcher = onFetchEntryAssetBytes;
    if (fetcher == null) {
      throw const HubRelayException(
        'Remote entry asset loader is not configured.',
        code: 'unsupported_transport',
      );
    }
    final cacheKey =
        '$nodeId::$sessionId::$entryId::${traceEntryId ?? ''}::$assetId::${maxWidth ?? 0}';
    final cached = _assetCache[cacheKey];
    if (cached != null) return cached;

    final existing = _assetInFlight[cacheKey];
    if (existing != null) return existing;

    final fut = fetcher(
      nodeId: nodeId,
      sessionId: sessionId,
      entryId: entryId,
      assetId: assetId,
      traceEntryId: traceEntryId,
      maxWidth: maxWidth,
    );
    _assetInFlight[cacheKey] = fut;
    try {
      final result = await fut;
      _assetCache[cacheKey] = result;
      return result;
    } finally {
      unawaited(_assetInFlight.remove(cacheKey));
    }
  }

  /// Stops all running detail pulls for a single session (on leave/unsubscribe)
  /// without auto-resuming on reconnect.
  void clearSession(String sessionKey) {
    final controllers = _pullControllersBySession.remove(sessionKey);
    if (controllers != null) {
      for (final c in controllers.values) {
        c.collapse();
      }
    }
    final tokens = _activeDetailCancelTokens.remove(sessionKey);
    if (tokens != null) {
      for (final t in tokens.values) {
        t.cancel();
      }
    }
    _expandedBySession.remove(sessionKey);
    _disconnectedExpandedBySession.remove(sessionKey);
    _reassemblersBySession.remove(sessionKey);
  }

  /// Stops all running detail pulls across all sessions on transport drop.
  /// Preserves cached reassembled bodies while clearing expanded auto-pull
  /// flags so reconnect emits **0** automatic detail requests.
  void stopAllOnDisconnect() {
    for (final map in _pullControllersBySession.values) {
      for (final c in map.values) {
        c.collapse();
      }
    }
    _pullControllersBySession.clear();
    for (final map in _activeDetailCancelTokens.values) {
      for (final t in map.values) {
        t.cancel();
      }
    }
    _activeDetailCancelTokens.clear();
    for (final entry in _expandedBySession.entries) {
      if (entry.value.isNotEmpty) {
        _disconnectedExpandedBySession
            .putIfAbsent(entry.key, () => <String>{})
            .addAll(entry.value);
      }
    }
    _expandedBySession.clear();
  }

  void clearAll() {
    stopAllOnDisconnect();
    _disconnectedExpandedBySession.clear();
    _reassemblersBySession.clear();
    _assetCache.clear();
    _assetInFlight.clear();
  }
}
