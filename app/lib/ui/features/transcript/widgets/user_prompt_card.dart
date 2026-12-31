import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../agents/composer_attachment.dart';
import '../../../../infra/desktop_window.dart';
import '../../../../infra/file_preview_loader.dart';
import '../../../../l10n/l10n.dart';
import '../../../../session/goal_format.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/file_icon_theme.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../../design/primitives.dart';
import '../../preview/image_lightbox_dialog.dart';
import '../markdown_view.dart';
import 'remote_catalog_detail_widgets.dart';
import 'transcript_entry_primitives.dart';

final class UserPromptCard extends StatefulWidget {
  const UserPromptCard({
    super.key,
    required this.entry,
    required this.workspacePath,
    this.currentSessionId,
    this.deviceOriginLabel,
    this.showImageThumbnails = true,
    this.onOpenFileLink,
    this.onOpenImageLightbox,
    this.remoteFileLoader,
    this.onJumpToEntry,
    this.onOpenSession,
    this.existingSessionIds,
    this.onForkFromPrompt,
    this.onResetMainlineHere,
    this.isTextIncomplete = false,
  });

  final UserPromptEntry entry;
  final String workspacePath;
  final String? currentSessionId;
  final String? deviceOriginLabel;
  final bool showImageThumbnails;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final void Function(List<LightboxImageItem> items, {int initialIndex})?
  onOpenImageLightbox;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final ValueChanged<String>? onJumpToEntry;
  final ValueChanged<String>? onOpenSession;
  final Set<String>? existingSessionIds;
  final VoidCallback? onForkFromPrompt;
  final VoidCallback? onResetMainlineHere;
  final bool isTextIncomplete;

  @override
  State<UserPromptCard> createState() => _UserPromptCardState();
}

final class _UserPromptCardState extends State<UserPromptCard> {
  bool _hovered = false;
  bool _copied = false;
  Timer? _copiedResetTimer;

  @override
  void dispose() {
    _copiedResetTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyPrompt() async {
    final buf = StringBuffer();
    for (final att in widget.entry.attachments) {
      if (att.kind != ComposerAttachmentKind.quote) continue;
      final q = att.quotedText?.trim() ?? '';
      if (q.isNotEmpty) {
        if (buf.isNotEmpty) buf.write('\n\n');
        buf.write('> ${q.replaceAll('\n', '\n> ')}');
        final c = att.comment?.trim() ?? '';
        if (c.isNotEmpty) {
          buf.write('\n$c');
        }
      }
    }
    final mainText = widget.entry.text.trim();
    if (mainText.isNotEmpty) {
      if (buf.isNotEmpty) buf.write('\n\n');
      buf.write(mainText);
    }
    await Clipboard.setData(
      ClipboardData(text: buf.isNotEmpty ? buf.toString() : widget.entry.text),
    );
    if (!mounted) return;
    _copiedResetTimer?.cancel();
    setState(() => _copied = true);
    _copiedResetTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  void _openImageGallery(PromptAttachmentSummary tapped) {
    final images = widget.entry.attachments
        .where((a) => a.kind == ComposerAttachmentKind.image && a.path != null)
        .toList(growable: false);
    if (images.isEmpty) return;
    final initial = images.indexWhere(
      (a) => a.path == tapped.path && a.displayName == tapped.displayName,
    );
    widget.onOpenImageLightbox?.call([
      for (final img in images)
        LightboxImageItem(
          displayName: img.displayName,
          path: DesktopWindow.resolveLocalPath(
            img.path!,
            workspacePath: widget.workspacePath,
          ),
        ),
    ], initialIndex: initial < 0 ? 0 : initial);
  }

  void _handleOpenAttachmentImage(PromptAttachmentSummary tapped) {
    final path = tapped.path;
    if (path == null) return;
    if (widget.onOpenFileLink != null) {
      widget.onOpenFileLink!(
        FileLinkTarget(
          path: resolveTranscriptImageTargetPath(path, widget.workspacePath),
        ),
      );
      return;
    }
    _openImageGallery(tapped);
  }

  void _handleOpenMarkdownImage(String urlOrPath) {
    openTranscriptImageTarget(
      urlOrPath,
      workspacePath: widget.workspacePath,
      onOpenFileLink: widget.onOpenFileLink,
      onOpenImageLightbox: widget.onOpenImageLightbox,
    );
  }

  Widget _buildFromSessionBadge(
    BuildContext context,
    PolyglotColors colors,
    AppLocalizations l10n,
  ) {
    final sourceId = widget.entry.sourceSessionId;
    final hasSourceId = sourceId != null && sourceId.isNotEmpty;
    final isDeleted =
        hasSourceId &&
        widget.existingSessionIds != null &&
        !widget.existingSessionIds!.contains(sourceId);
    final canOpen = hasSourceId && !isDeleted && widget.onOpenSession != null;
    final labelTitle =
        widget.entry.sourceSessionTitle ?? sourceId ?? 'Local API';
    final depth = widget.entry.delegationDepth ?? 1;
    final tooltip = isDeleted
        ? l10n.transcriptFromSessionDeletedTooltip
        : l10n.transcriptFromSessionTooltip(depth);
    final fg = isDeleted ? colors.textMuted : colors.accentSecondary;

    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
      decoration: BoxDecoration(
        color: isDeleted
            ? colors.bgSubtle
            : colors.accentSecondary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.subdirectory_arrow_right_rounded, size: 11, color: fg),
          const SizedBox(width: 3.5),
          Flexible(
            child: Text(
              l10n.transcriptFromSessionBadge(labelTitle),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(
                fg,
                size: 10.5,
                weight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );

    if (!canOpen) {
      return Tooltip(message: tooltip, child: badge);
    }
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: () => widget.onOpenSession!(sourceId),
        borderRadius: BorderRadius.circular(5),
        child: badge,
      ),
    );
  }

  Widget _buildInlineQuoteCommentBlock(
    BuildContext context,
    PolyglotColors colors,
    bool isDark,
    PromptAttachmentSummary att,
  ) {
    final l10n = context.l10n;
    final hasSourceSession =
        att.sourceSessionId != null && att.sourceSessionId!.isNotEmpty;
    final isCrossSession =
        hasSourceSession && att.sourceSessionId != widget.currentSessionId;
    final isDeleted =
        isCrossSession &&
        widget.existingSessionIds != null &&
        !widget.existingSessionIds!.contains(att.sourceSessionId);
    final canJump =
        ((!hasSourceSession ||
                att.sourceSessionId == widget.currentSessionId) &&
            att.sourceEntryId != null &&
            widget.onJumpToEntry != null) ||
        (isCrossSession && !isDeleted && widget.onOpenSession != null);
    final quoteBody = (att.quotedText?.trim().isNotEmpty ?? false)
        ? att.quotedText!.trim()
        : att.displayName;
    final turnLabel = att.turnSpanLabel;
    final comment = att.comment?.trim();

    VoidCallback? onJump;
    if (canJump) {
      onJump = () {
        if (isCrossSession) {
          widget.onOpenSession?.call(att.sourceSessionId!);
        } else if (att.sourceEntryId != null) {
          widget.onJumpToEntry?.call(att.sourceEntryId!);
        }
      };
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          decoration: BoxDecoration(
            color: (isDark ? colors.bgCanvas : colors.bgCanvas).withValues(
              alpha: isDark ? 0.45 : 0.72,
            ),
            borderRadius: BorderRadius.circular(7),
          ),
          clipBehavior: Clip.antiAlias,
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  width: 3,
                  color: isDeleted
                      ? colors.borderStrong
                      : colors.accentSecondary.withValues(alpha: 0.75),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SelectionContainer.disabled(
                          child: Row(
                            children: [
                              Icon(
                                Icons.format_quote_rounded,
                                size: 12.5,
                                color: isDeleted
                                    ? colors.textMuted
                                    : colors.accentSecondary,
                              ),
                              const SizedBox(width: 4),
                              MouseRegion(
                                cursor: onJump != null
                                    ? SystemMouseCursors.click
                                    : SystemMouseCursors.basic,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: onJump,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        turnLabel ?? 'Quote',
                                        style: PolyglotTypography.monoBadge(
                                          isDeleted
                                              ? colors.textMuted
                                              : colors.accentSecondary,
                                          size: 10.5,
                                          weight: FontWeight.w600,
                                        ),
                                      ),
                                      if (isDeleted) ...[
                                        const SizedBox(width: 5),
                                        Text(
                                          l10n.transcriptSourceSessionDeleted,
                                          style: PolyglotTypography.uiLabel(
                                            colors.textMuted,
                                            size: 10.5,
                                          ),
                                        ),
                                      ] else if (onJump != null) ...[
                                        const SizedBox(width: 3),
                                        Icon(
                                          Icons.north_east_rounded,
                                          size: 10.5,
                                          color: colors.accentSecondary
                                              .withValues(alpha: 0.8),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 3),
                        Tooltip(
                          message: quoteBody.length > 320
                              ? '${quoteBody.substring(0, 320)}…'
                              : quoteBody,
                          waitDuration: const Duration(milliseconds: 450),
                          child: Text(
                            quoteBody,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.body(
                              colors.textSecondary,
                              size: 12.5,
                            ).copyWith(height: 1.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (comment != null && comment.isNotEmpty) ...[
          const SizedBox(height: 6),
          PolyglotMarkdownView(
            data: comment,
            selectable: true,
            workspacePath: widget.workspacePath,
            onOpenFileLink: widget.onOpenFileLink,
            onOpenImage: _handleOpenMarkdownImage,
            remoteFileLoader: widget.remoteFileLoader,
          ),
        ],
      ],
    );
  }

  Widget _buildAttachmentChip(
    BuildContext context,
    PolyglotColors colors,
    bool isDark,
    PromptAttachmentSummary att,
  ) {
    final l10n = context.l10n;
    final isImage = att.kind == ComposerAttachmentKind.image;
    final isSession = att.kind == ComposerAttachmentKind.session;
    final isQuote = att.kind == ComposerAttachmentKind.quote;
    final hasSourceSession =
        att.sourceSessionId != null && att.sourceSessionId!.isNotEmpty;
    final isCrossSession =
        hasSourceSession && att.sourceSessionId != widget.currentSessionId;
    final isReferencedSessionDeleted =
        (isSession || (isQuote && isCrossSession)) &&
        hasSourceSession &&
        widget.existingSessionIds != null &&
        !widget.existingSessionIds!.contains(att.sourceSessionId);
    final canOpenFile =
        att.kind == ComposerAttachmentKind.file &&
        att.path != null &&
        widget.onOpenFileLink != null;
    final canOpenImage =
        isImage &&
        att.path != null &&
        (widget.onOpenFileLink != null || widget.onOpenImageLightbox != null);
    final canOpenSession =
        isSession &&
        hasSourceSession &&
        !isReferencedSessionDeleted &&
        widget.onOpenSession != null;
    final canJumpQuote =
        isQuote &&
        (((!hasSourceSession ||
                    att.sourceSessionId == widget.currentSessionId) &&
                att.sourceEntryId != null &&
                widget.onJumpToEntry != null) ||
            (isCrossSession &&
                !isReferencedSessionDeleted &&
                widget.onOpenSession != null));
    final clickable =
        canOpenFile || canOpenImage || canOpenSession || canJumpQuote;

    Widget? thumb;
    if (isImage && widget.showImageThumbnails && att.path != null) {
      final resolved = DesktopWindow.resolveLocalPath(
        att.path!,
        workspacePath: widget.workspacePath,
      );
      if (File(resolved).existsSync()) {
        thumb = Image.file(
          File(resolved),
          width: 24,
          height: 24,
          fit: BoxFit.cover,
        );
      }
    }

    final remoteAccent = isDark
        ? const Color(0xFF38BDF8)
        : const Color(0xFF0284C7);
    final tooltipMessage = switch (att.kind) {
      ComposerAttachmentKind.quote => [
        att.quotedText != null && att.quotedText!.isNotEmpty
            ? (att.quotedText!.length > 260
                  ? '${att.quotedText!.substring(0, 260)}…'
                  : att.quotedText!)
            : att.displayName,
        if (isReferencedSessionDeleted) l10n.transcriptSourceSessionDeleted,
      ].join(' '),
      ComposerAttachmentKind.session =>
        isReferencedSessionDeleted
            ? l10n.transcriptRefSessionDeleted(att.displayName)
            : [
                l10n.transcriptOpenRefSession(att.displayName),
                if (att.isRemoteSession)
                  att.sourceNodeName ?? att.sourceNodeId!,
                if (att.projectName != null && att.projectName!.isNotEmpty)
                  att.projectName!,
              ].join(' · '),
      _ => att.path ?? att.displayName,
    };

    VoidCallback? onTap;
    if (canOpenImage) {
      onTap = () => _handleOpenAttachmentImage(att);
    } else if (canOpenFile) {
      onTap = () => widget.onOpenFileLink!(
        FileLinkTarget(
          path: DesktopWindow.resolveLocalPath(
            att.path!,
            workspacePath: widget.workspacePath,
          ),
        ),
      );
    } else if (canOpenSession) {
      onTap = () => widget.onOpenSession!(att.sourceSessionId!);
    } else if (canJumpQuote) {
      onTap = () {
        if (att.sourceSessionId != null &&
            att.sourceSessionId != widget.currentSessionId) {
          widget.onOpenSession?.call(att.sourceSessionId!);
        } else if (att.sourceEntryId != null) {
          widget.onJumpToEntry?.call(att.sourceEntryId!);
        }
      };
    }

    return Tooltip(
      message: tooltipMessage,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: clickable ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            height: thumb != null ? 30 : 24,
            padding: EdgeInsets.only(left: thumb != null ? 4 : 7, right: 8),
            decoration: BoxDecoration(
              color: isDark ? colors.bgSubtle : colors.bgCanvas,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: isReferencedSessionDeleted
                    ? colors.borderSubtle.withValues(alpha: 0.45)
                    : (isSession
                          ? (att.isRemoteSession
                                ? remoteAccent.withValues(alpha: 0.42)
                                : colors.accentPrimary.withValues(alpha: 0.35))
                          : (isQuote
                                ? colors.accentSecondary.withValues(alpha: 0.38)
                                : colors.borderSubtle.withValues(alpha: 0.65))),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (thumb != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: thumb,
                  )
                else if (att.kind == ComposerAttachmentKind.session)
                  Icon(
                    Icons.forum_outlined,
                    size: 12.5,
                    color: isReferencedSessionDeleted
                        ? colors.textMuted
                        : (att.isRemoteSession
                              ? remoteAccent
                              : colors.accentPrimary),
                  )
                else if (att.kind == ComposerAttachmentKind.quote)
                  Icon(
                    Icons.format_quote_rounded,
                    size: 13,
                    color: isReferencedSessionDeleted
                        ? colors.textMuted
                        : colors.accentSecondary,
                  )
                else if (att.kind == ComposerAttachmentKind.folder)
                  const PolyglotFolderIcon(size: 12.5)
                else if (att.kind == ComposerAttachmentKind.file)
                  PolyglotFileIcon(
                    filePath: att.path ?? att.displayName,
                    size: 12.5,
                  )
                else
                  Icon(
                    Icons.image_outlined,
                    size: 12.5,
                    color: colors.textMuted,
                  ),
                const SizedBox(width: 6),
                Flexible(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: isQuote ? 240 : 180),
                    child: Text(
                      att.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        isReferencedSessionDeleted
                            ? colors.textMuted
                            : colors.textSecondary,
                        size: 11,
                      ),
                    ),
                  ),
                ),
                if (att.isRemoteSession) ...[
                  const SizedBox(width: 5),
                  Container(
                    constraints: const BoxConstraints(maxWidth: 96),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4.5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: remoteAccent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      att.sourceNodeName ?? att.sourceNodeId!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.mono(
                        remoteAccent,
                        size: 9.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
                if (isReferencedSessionDeleted) ...[
                  const SizedBox(width: 5),
                  Text(
                    l10n.changesDeletedBadge,
                    style: PolyglotTypography.mono(colors.textMuted, size: 9.5),
                  ),
                ],
                if (canOpenImage && thumb != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    widget.onOpenFileLink != null
                        ? l10n.commonPreview
                        : l10n.transcriptImageLightbox,
                    style: PolyglotTypography.mono(colors.textMuted, size: 9.5),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final entry = widget.entry;
    final goalTask = GoalPromptFormat.parseGoalTask(entry.text);
    final borderColor = isDark
        ? Color.alphaBlend(
            colors.accentPrimary.withValues(alpha: 0.24),
            colors.borderStrong.withValues(alpha: 0.65),
          )
        : colors.borderStrong.withValues(alpha: 0.72);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        decoration: BoxDecoration(
          color: colors.bgElevated,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: borderColor),
          boxShadow: isDark
              ? null
              : [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.045),
                    blurRadius: 10,
                    offset: const Offset(0, 2),
                  ),
                ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 3,
                child: ColoredBox(color: colors.accentPrimary),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(15, 11, 13, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SelectionContainer.disabled(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6.5,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.bgAccentSubtle,
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 5,
                                        height: 5,
                                        decoration: BoxDecoration(
                                          color: colors.accentPrimary,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 4.5),
                                      Text(
                                        l10n.transcriptSenderYou,
                                        style: PolyglotTypography.uiLabel(
                                          colors.accentPrimary,
                                          size: 10.5,
                                          weight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (widget.deviceOriginLabel != null &&
                                    widget.deviceOriginLabel!.isNotEmpty)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.bgSubtle,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.devices_outlined,
                                          size: 10.5,
                                          color: colors.textMuted,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          widget.deviceOriginLabel!,
                                          style: PolyglotTypography.monoBadge(
                                            colors.textSecondary,
                                            size: 10,
                                            weight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (entry.isCrossSessionDispatched)
                                  _buildFromSessionBadge(context, colors, l10n),
                                if (entry.isSteered)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.bgSubtle,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.keyboard_return_rounded,
                                          color: colors.accentPrimary,
                                          size: 11.5,
                                        ),
                                        const SizedBox(width: 3.5),
                                        Text(
                                          l10n.transcriptSteeredBadge,
                                          style: PolyglotTypography.monoBadge(
                                            colors.accentPrimary,
                                            size: 9.5,
                                            weight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (entry.invokedSkillLabel != null)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6.5,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.bgSubtle,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          PolyglotIcons.spark,
                                          size: 11,
                                          color: colors.accentSecondary,
                                        ),
                                        const SizedBox(width: 4),
                                        Flexible(
                                          child: Text(
                                            l10n.transcriptSkillBadge(
                                              entry.invokedSkillLabel!,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: PolyglotTypography.monoBadge(
                                              colors.accentSecondary,
                                              size: 9.5,
                                              weight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        if (entry.compatNotice != null) ...[
                                          const SizedBox(width: 5),
                                          Tooltip(
                                            message: entry.compatNotice!,
                                            child: Text(
                                              l10n.transcriptCompatBadge,
                                              style:
                                                  PolyglotTypography.monoBadge(
                                                    colors.textMuted,
                                                    size: 9.5,
                                                    weight: FontWeight.w400,
                                                  ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                if (goalTask != null)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6.5,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.bgAccentSubtle,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.flag_outlined,
                                          size: 11,
                                          color: colors.accentPrimary,
                                        ),
                                        const SizedBox(width: 3.5),
                                        Text(
                                          l10n.transcriptGoalBadge,
                                          style: PolyglotTypography.monoBadge(
                                            colors.accentPrimary,
                                            size: 9.5,
                                            weight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                formatTranscriptClockTime(entry.timestamp),
                                style: PolyglotTypography.monoBadge(
                                  colors.textMuted,
                                  size: 10,
                                  weight: FontWeight.w400,
                                ),
                              ),
                              if (widget.onForkFromPrompt != null) ...[
                                const SizedBox(width: 2),
                                AnimatedOpacity(
                                  opacity: _hovered ? 1.0 : 0.0,
                                  duration: PolyglotMotion.fast(context),
                                  curve: PolyglotMotion.easeOut,
                                  child: IgnorePointer(
                                    ignoring: !_hovered,
                                    child: PolyglotIconButton(
                                      key: ValueKey<String>(
                                        'prompt-fork-${entry.id}',
                                      ),
                                      icon: Icons.call_split_rounded,
                                      size: 13,
                                      padding: const EdgeInsets.all(4),
                                      tooltip: l10n.turnGraphActionFork,
                                      color: colors.textMuted,
                                      onPressed: widget.onForkFromPrompt,
                                    ),
                                  ),
                                ),
                              ],
                              if (widget.onResetMainlineHere != null) ...[
                                const SizedBox(width: 2),
                                AnimatedOpacity(
                                  opacity: _hovered ? 1.0 : 0.0,
                                  duration: PolyglotMotion.fast(context),
                                  curve: PolyglotMotion.easeOut,
                                  child: IgnorePointer(
                                    ignoring: !_hovered,
                                    child: PolyglotIconButton(
                                      key: ValueKey<String>(
                                        'prompt-reset-${entry.id}',
                                      ),
                                      icon: Icons.history_rounded,
                                      size: 13,
                                      padding: const EdgeInsets.all(4),
                                      tooltip:
                                          l10n.turnGraphActionResetMainline,
                                      color: colors.textMuted,
                                      onPressed: widget.onResetMainlineHere,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(width: 4),
                              AnimatedOpacity(
                                opacity: (_hovered || _copied) ? 1.0 : 0.42,
                                duration: PolyglotMotion.fast(context),
                                curve: PolyglotMotion.easeOut,
                                child: PolyglotIconButton(
                                  icon: _copied
                                      ? PolyglotIcons.check
                                      : PolyglotIcons.copy,
                                  size: 13,
                                  padding: const EdgeInsets.all(4),
                                  tooltip: _copied
                                      ? l10n.transcriptCopiedPromptTooltip
                                      : l10n.transcriptCopyPromptTooltip,
                                  color: _copied
                                      ? colors.statusOk
                                      : colors.textMuted,
                                  onPressed: _copyPrompt,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 7),
                    if (entry.attachments.any(
                      (a) => a.kind != ComposerAttachmentKind.quote,
                    )) ...[
                      SelectionContainer.disabled(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final att in entry.attachments)
                              if (att.kind != ComposerAttachmentKind.quote)
                                _buildAttachmentChip(
                                  context,
                                  colors,
                                  isDark,
                                  att,
                                ),
                          ],
                        ),
                      ),
                      if (goalTask != null ||
                          entry.text.trim().isNotEmpty ||
                          entry.attachments.any(
                            (a) => a.kind == ComposerAttachmentKind.quote,
                          ))
                        const SizedBox(height: 8),
                    ],
                    for (final att in entry.attachments)
                      if (att.kind == ComposerAttachmentKind.quote) ...[
                        _buildInlineQuoteCommentBlock(
                          context,
                          colors,
                          isDark,
                          att,
                        ),
                        const SizedBox(height: 10),
                      ],
                    if (goalTask != null)
                      PolyglotMarkdownView(
                        data: goalTask.isNotEmpty ? goalTask : '/goal',
                        selectable: true,
                        workspacePath: widget.workspacePath,
                        onOpenFileLink: widget.onOpenFileLink,
                        onOpenImage: _handleOpenMarkdownImage,
                        remoteFileLoader: widget.remoteFileLoader,
                      )
                    else if (entry.text.trim().isNotEmpty ||
                        !entry.attachments.any(
                          (a) => a.kind == ComposerAttachmentKind.quote,
                        ))
                      PolyglotMarkdownView(
                        data: entry.text,
                        selectable: true,
                        workspacePath: widget.workspacePath,
                        onOpenFileLink: widget.onOpenFileLink,
                        onOpenImage: _handleOpenMarkdownImage,
                        remoteFileLoader: widget.remoteFileLoader,
                      ),
                    if (widget.isTextIncomplete) ...[
                      const SizedBox(height: 6),
                      RemoteCatalogIncompleteBanner(entryKey: entry.id),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

