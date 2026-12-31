import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../../infra/hub_protocol.dart';
import '../../../../session/remote_catalog_state.dart';
import '../../../../session/session_controller.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../preview/image_lightbox_dialog.dart';

typedef RemoteEntryAssetFetcher =
    Future<HubRemoteFileBytesResult?> Function({
      required String entryId,
      required String assetId,
      String? traceEntryId,
      int? maxWidth,
    });

/// Lightweight UI binding passed to collapsible transcript cards
/// (`ToolCallRow`, `PolyglotThoughtRow`, `LocalShellCard`) on remote catalog
/// sessions (`ADR 0007`) so widgets stay decoupled from `SessionController`.
@immutable
final class RemoteCatalogEntryBinding {
  const RemoteCatalogEntryBinding({
    required this.entryId,
    this.traceEntryId,
    this.meta,
    this.onRetryDetail,
    this.onFetchEntryAssetBytes,
    this.onOpenImageLightbox,
  });

  final String entryId;
  final String? traceEntryId;
  final RemoteCatalogEntryMeta? meta;
  final VoidCallback? onRetryDetail;
  final RemoteEntryAssetFetcher? onFetchEntryAssetBytes;
  final void Function(List<LightboxImageItem> items, {int initialIndex})?
  onOpenImageLightbox;

  String get metaKey =>
      RemoteSessionCatalogOverlay.metaKey(entryId, traceEntryId: traceEntryId);
}

/// Builds a [RemoteCatalogEntryBinding] when [controller] is a remote mirror,
/// or returns `null` for local sessions.
RemoteCatalogEntryBinding? buildRemoteCatalogBinding(
  SessionController controller,
  SessionSnapshot state,
  String entryId, {
  String? traceEntryId,
  void Function(List<LightboxImageItem> items, {int initialIndex})?
  onOpenImageLightbox,
}) {
  if (!controller.isRemoteMirror) return null;
  return RemoteCatalogEntryBinding(
    entryId: entryId,
    traceEntryId: traceEntryId,
    meta: state.remoteCatalog?.entryMeta(entryId, traceEntryId: traceEntryId),
    onRetryDetail: () => unawaited(
      controller.requestRemoteEntryDetail(
        entryId,
        traceEntryId: traceEntryId,
        forceRetry: true,
      ),
    ),
    onFetchEntryAssetBytes:
        ({
          required entryId,
          required assetId,
          traceEntryId,
          maxWidth,
        }) => controller.fetchRemoteEntryAssetBytes(
          entryId: entryId,
          assetId: assetId,
          traceEntryId: traceEntryId,
          maxWidth: maxWidth,
        ),
    onOpenImageLightbox: onOpenImageLightbox,
  );
}

/// Toggles local expansion state in [expandedEntryIds] and triggers or cancels
/// on-demand remote detail fetches when [controller] is a remote mirror.
void toggleRemoteTranscriptEntryExpanded(
  SessionController controller,
  Set<String> expandedEntryIds,
  String entryId,
  bool expanded, {
  String? traceEntryId,
}) {
  final key = traceEntryId == null ? entryId : '$entryId/$traceEntryId';
  if (expanded) {
    expandedEntryIds.add(key);
    if (controller.isRemoteMirror) {
      unawaited(
        controller.requestRemoteEntryDetail(
          entryId,
          traceEntryId: traceEntryId,
        ),
      );
    }
  } else {
    expandedEntryIds.remove(key);
    if (controller.isRemoteMirror) {
      controller.collapseRemoteEntryDetail(
        entryId,
        traceEntryId: traceEntryId,
      );
    }
  }
}

/// Collapses all currently expanded remote entries on [controller] when
/// switching sessions or disposing [TranscriptView], stopping any active
/// running `detailTag` pulls immediately.
void collapseAllRemoteExpandedEntries(
  SessionController controller,
  Iterable<String> expandedKeys,
) {
  if (!controller.isRemoteMirror) return;
  for (final key in expandedKeys) {
    final slash = key.indexOf('/');
    if (slash > 0 && slash + 1 < key.length) {
      controller.collapseRemoteEntryDetail(
        key.substring(0, slash),
        traceEntryId: key.substring(slash + 1),
      );
    } else {
      controller.collapseRemoteEntryDetail(key);
    }
  }
}

/// Appends remote image strip and/or loading/error/incomplete status block into
/// [blocks] inside an expanded [ToolCallRow].
void appendRemoteCatalogToolBlocks(
  List<Widget> blocks,
  RemoteCatalogEntryBinding? binding,
) {
  final meta = binding?.meta;
  if (binding == null || meta == null) return;
  if (meta.imageRefs.isNotEmpty) {
    blocks.add(
      RemoteCatalogImageAssetsStrip(binding: binding, imageRefs: meta.imageRefs),
    );
  }
  if (meta.isDetailLoading ||
      meta.detailError != null ||
      meta.isDetailIncomplete) {
    blocks.insert(
      0,
      RemoteCatalogDetailStatusBlock(
        binding: binding,
        hasLoadedBody: blocks.isNotEmpty,
      ),
    );
  }
}

/// Explicit warning banner shown whenever reverse prose pagination or detail
/// reassembly encountered a byte-range gap or a missing continuation cursor
/// (`ADR 0007 §4.3, §4.5`).
final class RemoteCatalogIncompleteBanner extends StatelessWidget {
  const RemoteCatalogIncompleteBanner({
    super.key,
    required this.entryKey,
    this.message = 'Incomplete content — some data slices were missing.',
    this.onRetry,
  });

  final String entryKey;
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      key: ValueKey<String>('remote-incomplete-$entryKey'),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: colors.accentSecondary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: colors.accentSecondary.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.warning_amber_rounded,
            size: 13.5,
            color: colors.accentSecondary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: PolyglotTypography.uiLabel(
                colors.textSecondary,
                size: 11,
              ),
            ),
          ),
          if (onRetry != null) ...[
            const SizedBox(width: 8),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: ValueKey<String>('remote-incomplete-retry-$entryKey'),
                behavior: HitTestBehavior.opaque,
                onTap: onRetry,
                child: Text(
                  'Retry',
                  style: PolyglotTypography.uiLabel(
                    colors.accentPrimary,
                    size: 11,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Renders on-demand detail loading, timeout/error + manual Retry, and
/// slice-incomplete notices inside an expanded remote card.
final class RemoteCatalogDetailStatusBlock extends StatelessWidget {
  const RemoteCatalogDetailStatusBlock({
    super.key,
    required this.binding,
    required this.hasLoadedBody,
  });

  final RemoteCatalogEntryBinding binding;
  final bool hasLoadedBody;

  @override
  Widget build(BuildContext context) {
    final meta = binding.meta;
    if (meta == null) return const SizedBox.shrink();
    final colors = context.colors;
    final children = <Widget>[];

    if (meta.isDetailLoading && !hasLoadedBody) {
      children.add(
        Container(
          key: ValueKey<String>('remote-detail-loading-${binding.metaKey}'),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  color: colors.accentPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Loading details…',
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 11.5),
              ),
            ],
          ),
        ),
      );
    }

    if (meta.detailError != null) {
      final errorMessage = meta.detailTimedOut
          ? 'Detail request timed out.'
          : meta.detailError!;
      children.add(
        Container(
          key: ValueKey<String>('remote-detail-error-${binding.metaKey}'),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: colors.statusDanger.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: colors.statusDanger.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.error_outline_rounded,
                size: 14,
                color: colors.statusDanger,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  errorMessage,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.statusDanger,
                    size: 11.5,
                  ),
                ),
              ),
              if (binding.onRetryDetail != null) ...[
                const SizedBox(width: 8),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: ValueKey<String>(
                      'remote-detail-retry-${binding.metaKey}',
                    ),
                    behavior: HitTestBehavior.opaque,
                    onTap: binding.onRetryDetail,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgElevated,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: colors.borderSubtle),
                      ),
                      child: Text(
                        'Retry',
                        style: PolyglotTypography.uiLabel(
                          colors.accentPrimary,
                          size: 11,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (meta.isDetailIncomplete) {
      children.add(
        RemoteCatalogIncompleteBanner(
          entryKey: binding.metaKey,
          message:
              'Incomplete detail — missing slice or continuation cursor.',
          onRetry: binding.onRetryDetail,
        ),
      );
    }

    if (children.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: 6),
          children[i],
        ],
      ],
    );
  }
}

/// On-demand binary image strip rendered strictly inside an **expanded**
/// remote `ToolCallRow` when `DetailKind.image` asset refs were returned.
///
/// Unexpanded cards never mount this widget and therefore emit **0** binary
/// file requests.
final class RemoteCatalogImageAssetsStrip extends StatefulWidget {
  const RemoteCatalogImageAssetsStrip({
    super.key,
    required this.binding,
    required this.imageRefs,
  });

  final RemoteCatalogEntryBinding binding;
  final List<RemoteImageAssetRef> imageRefs;

  @override
  State<RemoteCatalogImageAssetsStrip> createState() =>
      _RemoteCatalogImageAssetsStripState();
}

final class _RemoteCatalogImageAssetsStripState
    extends State<RemoteCatalogImageAssetsStrip> {
  final Map<String, Uint8List> _bytesByAssetId = <String, Uint8List>{};
  final Map<String, String> _errorByAssetId = <String, String>{};
  final Set<String> _loadingIds = <String>{};

  @override
  void initState() {
    super.initState();
    _fetchMissingAssets();
  }

  @override
  void didUpdateWidget(covariant RemoteCatalogImageAssetsStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.binding.metaKey != widget.binding.metaKey) {
      _bytesByAssetId.clear();
      _errorByAssetId.clear();
      _loadingIds.clear();
    }
    _fetchMissingAssets();
  }

  void _fetchMissingAssets() {
    for (final ref in widget.imageRefs) {
      if (_bytesByAssetId.containsKey(ref.assetId) ||
          _loadingIds.contains(ref.assetId) ||
          _errorByAssetId.containsKey(ref.assetId)) {
        continue;
      }
      unawaited(_loadAsset(ref));
    }
  }

  Future<void> _loadAsset(RemoteImageAssetRef ref) async {
    final fetcher = widget.binding.onFetchEntryAssetBytes;
    if (fetcher == null) return;
    setState(() {
      _loadingIds.add(ref.assetId);
      _errorByAssetId.remove(ref.assetId);
    });
    try {
      final res = await fetcher(
        entryId: widget.binding.entryId,
        assetId: ref.assetId,
        traceEntryId: widget.binding.traceEntryId,
      );
      if (!mounted) return;
      if (res == null || res.bytes.isEmpty) {
        setState(() {
          _loadingIds.remove(ref.assetId);
          _errorByAssetId[ref.assetId] = 'Image unavailable';
        });
        return;
      }
      setState(() {
        _loadingIds.remove(ref.assetId);
        _bytesByAssetId[ref.assetId] = res.bytes;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _loadingIds.remove(ref.assetId);
        _errorByAssetId[ref.assetId] = err.toString();
      });
    }
  }

  void _openLightbox(int tappedIndex) {
    final openLightbox = widget.binding.onOpenImageLightbox;
    if (openLightbox == null) return;
    final items = <LightboxImageItem>[];
    var mappedIndex = 0;
    for (var i = 0; i < widget.imageRefs.length; i++) {
      final ref = widget.imageRefs[i];
      final bytes = _bytesByAssetId[ref.assetId];
      if (bytes == null) continue;
      if (i == tappedIndex) mappedIndex = items.length;
      items.add(
        LightboxImageItem(
          displayName: '${ref.assetId}.${_extForMime(ref.mimeType)}',
          bytes: bytes,
        ),
      );
    }
    if (items.isNotEmpty) {
      openLightbox(items, initialIndex: mappedIndex);
    }
  }

  static String _extForMime(String mimeType) {
    final lower = mimeType.toLowerCase();
    if (lower.contains('jpeg') || lower.contains('jpg')) return 'jpg';
    if (lower.contains('webp')) return 'webp';
    if (lower.contains('gif')) return 'gif';
    if (lower.contains('svg')) return 'svg';
    return 'png';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (var i = 0; i < widget.imageRefs.length; i++)
          _buildTile(context, colors, widget.imageRefs[i], i),
      ],
    );
  }

  Widget _buildTile(
    BuildContext context,
    PolyglotColors colors,
    RemoteImageAssetRef ref,
    int index,
  ) {
    final bytes = _bytesByAssetId[ref.assetId];
    final error = _errorByAssetId[ref.assetId];
    final loading = _loadingIds.contains(ref.assetId);

    if (bytes != null) {
      return MouseRegion(
        cursor: widget.binding.onOpenImageLightbox != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: GestureDetector(
          key: ValueKey<String>('remote-image-asset-${ref.assetId}'),
          onTap: () => _openLightbox(index),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 260, maxHeight: 180),
            decoration: BoxDecoration(
              color: colors.bgSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.borderSubtle),
            ),
            clipBehavior: Clip.antiAlias,
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => Padding(
                padding: const EdgeInsets.all(10),
                child: Text(
                  'Unable to decode image (${ref.mimeType})',
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (error != null) {
      return Container(
        key: ValueKey<String>('remote-image-error-${ref.assetId}'),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        decoration: BoxDecoration(
          color: colors.statusDanger.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: colors.statusDanger.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.broken_image_outlined,
              size: 13,
              color: colors.statusDanger,
            ),
            const SizedBox(width: 6),
            Text(
              'Image failed',
              style: PolyglotTypography.uiLabel(colors.statusDanger, size: 11),
            ),
            const SizedBox(width: 8),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => unawaited(_loadAsset(ref)),
                child: Text(
                  'Retry',
                  style: PolyglotTypography.uiLabel(
                    colors.accentPrimary,
                    size: 11,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      key: ValueKey<String>('remote-image-loading-${ref.assetId}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (loading)
            SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(
                strokeWidth: 1.5,
                color: colors.accentPrimary,
              ),
            )
          else
            Icon(Icons.image_outlined, size: 13, color: colors.textMuted),
          const SizedBox(width: 6),
          Text(
            'Loading image…',
            style: PolyglotTypography.uiLabel(colors.textMuted, size: 11),
          ),
        ],
      ),
    );
  }
}

/// Paginated detail footer rendered inside [ApprovalBar] for oversized remote
/// approvals (`ADR 0007 §4.7`). Never blocks Approve/Reject actions.
final class RemoteApprovalPaginationFooter extends StatelessWidget {
  const RemoteApprovalPaginationFooter({
    super.key,
    required this.detail,
    this.onLoadMore,
  });

  final RemoteApprovalDetailState detail;
  final VoidCallback? onLoadMore;

  @override
  Widget build(BuildContext context) {
    if (!detail.isPartialContent &&
        !detail.isLoadingMore &&
        detail.loadMoreError == null) {
      return const SizedBox.shrink();
    }
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (detail.isIncomplete) ...[
          RemoteCatalogIncompleteBanner(
            entryKey: 'approval-${detail.approvalId}',
            message:
                'Approval preview is incomplete (missing slice or cursor).',
          ),
          const SizedBox(height: 6),
        ],
        if (detail.hasMoreDetail ||
            detail.isLoadingMore ||
            detail.loadMoreError != null)
          Container(
            key: ValueKey<String>(
              'remote-approval-pagination-${detail.approvalId}',
            ),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
              color: colors.bgSubtle,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Row(
              children: [
                Icon(
                  detail.loadMoreError != null
                      ? Icons.error_outline_rounded
                      : PolyglotIcons.diff,
                  size: 13,
                  color: detail.loadMoreError != null
                      ? colors.statusDanger
                      : colors.textMuted,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    detail.loadMoreError != null
                        ? detail.loadMoreError!
                        : detail.isLoadingMore
                        ? 'Loading additional approval detail…'
                        : 'Showing preview of oversized approval. You can decide now or load more.',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      detail.loadMoreError != null
                          ? colors.statusDanger
                          : colors.textSecondary,
                      size: 11,
                    ),
                  ),
                ),
                if (detail.hasMoreDetail &&
                    !detail.isLoadingMore &&
                    onLoadMore != null) ...[
                  const SizedBox(width: 8),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: ValueKey<String>(
                        'remote-approval-load-more-${detail.approvalId}',
                      ),
                      behavior: HitTestBehavior.opaque,
                      onTap: onLoadMore,
                      child: Text(
                        detail.loadMoreError != null ? 'Retry' : 'Load more',
                        style: PolyglotTypography.uiLabel(
                          colors.accentPrimary,
                          size: 11,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

/// Overlay shown inside the Review tab when remote on-demand `session.diffs.read`
/// is loading or failed before any diffs are available.
final class RemoteReviewDiffsStatusBanner extends StatelessWidget {
  const RemoteReviewDiffsStatusBanner({
    super.key,
    required this.isLoading,
    this.error,
    this.onRetry,
  });

  final bool isLoading;
  final String? error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isLoading) ...[
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colors.accentPrimary,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Loading session diffs…',
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 12,
                ),
              ),
            ] else if (error != null) ...[
              Icon(
                Icons.error_outline_rounded,
                size: 18,
                color: colors.statusDanger,
              ),
              const SizedBox(height: 8),
              Text(
                error!,
                textAlign: TextAlign.center,
                style: PolyglotTypography.uiLabel(
                  colors.statusDanger,
                  size: 12,
                ),
              ),
              if (onRetry != null) ...[
                const SizedBox(height: 10),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const ValueKey<String>('remote-review-diffs-retry'),
                    onTap: onRetry,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgElevated,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: colors.borderSubtle),
                      ),
                      child: Text(
                        'Retry',
                        style: PolyglotTypography.uiLabel(
                          colors.accentPrimary,
                          size: 11.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
