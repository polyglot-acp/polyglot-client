import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_profile.dart';
import '../../../agents/composer_attachment.dart';
import '../../../services/shell_assistant_service.dart';
import '../../../services/workspace_file_indexer.dart';
import '../../../session/slash_command_catalog.dart';
import '../../design/file_icon_theme.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/provider_icon.dart';

/// Lightweight candidate session shown inside the `@` context picker.
final class SessionReferenceOption {
  const SessionReferenceOption({
    required this.id,
    required this.title,
    this.projectName,
    this.workspacePath,
    this.worktreeBranch,
    this.agentId,
    this.remoteNodeId,
    this.remoteNodeName,
  });

  final String id;
  final String title;
  final String? projectName;
  final String? workspacePath;
  final String? worktreeBranch;
  final String? agentId;
  final String? remoteNodeId;
  final String? remoteNodeName;

  bool get isRemote => remoteNodeId != null && remoteNodeId!.isNotEmpty;

  String get subtitle {
    final parts = <String>[
      if (projectName != null && projectName!.isNotEmpty) projectName!,
      if (worktreeBranch != null && worktreeBranch!.isNotEmpty) worktreeBranch!,
    ];
    return parts.join(' · ');
  }
}

/// Lightweight event bridge allowing external widgets (such as assistant turn
/// `Quote & Comment` or sidebar `Reference in active session`) to inject
/// [ComposerAttachment] items directly into the active [ComposerBar].
final class ComposerAttachmentInbox extends ChangeNotifier {
  final List<ComposerAttachment> _pending = <ComposerAttachment>[];

  bool get hasPending => _pending.isNotEmpty;

  void enqueue(ComposerAttachment attachment) {
    _pending.add(attachment);
    notifyListeners();
  }

  List<ComposerAttachment> takePending() {
    if (_pending.isEmpty) return const <ComposerAttachment>[];
    final batch = List<ComposerAttachment>.unmodifiable(_pending);
    _pending.clear();
    return batch;
  }
}

/// Inline bound quote-comment editor list rendered above the composer input.
///
/// Each quoted excerpt is paired directly with its own dedicated comment input
/// (binding quote <-> comment 1:1 instead of dumping detached quote pills into
/// the generic attachment strip). Supports single-turn and cross-turn quotes.
final class ComposerQuoteCommentList extends StatefulWidget {
  const ComposerQuoteCommentList({
    super.key,
    required this.quotes,
    required this.onCommentChanged,
    required this.onRemove,
    this.autoFocusQuoteId,
    this.onTapQuote,
    this.onSubmit,
    this.existingSessionIds,
  });

  final List<ComposerAttachment> quotes;
  final void Function(String quoteId, String comment) onCommentChanged;
  final ValueChanged<String> onRemove;
  final String? autoFocusQuoteId;
  final ValueChanged<ComposerAttachment>? onTapQuote;
  final VoidCallback? onSubmit;
  final Set<String>? existingSessionIds;

  @override
  State<ComposerQuoteCommentList> createState() =>
      _ComposerQuoteCommentListState();
}

final class _ComposerQuoteCommentListState
    extends State<ComposerQuoteCommentList> {
  final Map<String, TextEditingController> _controllers =
      <String, TextEditingController>{};
  final Map<String, FocusNode> _focusNodes = <String, FocusNode>{};
  String? _lastAutoFocusedId;

  @override
  void initState() {
    super.initState();
    _syncControllers();
    _scheduleAutoFocus();
  }

  @override
  void didUpdateWidget(covariant ComposerQuoteCommentList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncControllers();
    if (widget.autoFocusQuoteId != null &&
        widget.autoFocusQuoteId != _lastAutoFocusedId) {
      _scheduleAutoFocus();
    }
  }

  void _syncControllers() {
    final activeIds = <String>{};
    for (final q in widget.quotes) {
      activeIds.add(q.id);
      final ctrl = _controllers.putIfAbsent(
        q.id,
        () => TextEditingController(text: q.comment ?? ''),
      );
      if ((q.comment ?? '') != ctrl.text &&
          !(_focusNodes[q.id]?.hasFocus ?? false)) {
        ctrl.text = q.comment ?? '';
      }
      _focusNodes.putIfAbsent(
        q.id,
        () => FocusNode(
          debugLabel: 'quote-comment-${q.id}',
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent &&
                (event.logicalKey == LogicalKeyboardKey.enter ||
                    event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
                !HardwareKeyboard.instance.isShiftPressed &&
                widget.onSubmit != null) {
              widget.onSubmit!();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
        ),
      );
    }
    final staleIds = _controllers.keys
        .where((id) => !activeIds.contains(id))
        .toList(growable: false);
    for (final id in staleIds) {
      _controllers.remove(id)?.dispose();
      _focusNodes.remove(id)?.dispose();
    }
  }

  void _scheduleAutoFocus() {
    final targetId = widget.autoFocusQuoteId;
    if (targetId == null || targetId == _lastAutoFocusedId) return;
    final node = _focusNodes[targetId];
    if (node == null) return;
    _lastAutoFocusedId = targetId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _focusNodes[targetId] == node) {
        node.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    for (final ctrl in _controllers.values) {
      ctrl.dispose();
    }
    for (final node in _focusNodes.values) {
      node.dispose();
    }
    _controllers.clear();
    _focusNodes.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.quotes.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    final isDark = context.isDark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 220),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < widget.quotes.length; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                _buildQuoteCard(colors, isDark, widget.quotes[i]),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQuoteCard(
    PolyglotColors colors,
    bool isDark,
    ComposerAttachment att,
  ) {
    final ctrl = _controllers[att.id]!;
    final focusNode = _focusNodes[att.id]!;
    final isDeleted =
        att.sourceSessionId != null &&
        att.sourceSessionId!.isNotEmpty &&
        widget.existingSessionIds != null &&
        !widget.existingSessionIds!.contains(att.sourceSessionId);
    final tooltipText = [
      att.quotedText != null && att.quotedText!.isNotEmpty
          ? (att.quotedText!.length > 300
                ? '${att.quotedText!.substring(0, 300)}…'
                : att.quotedText!)
          : att.displayName,
      if (isDeleted) '(source session deleted)',
    ].join(' ');

    return Container(
      key: ValueKey<String>('composer-quote-card-${att.id}'),
      decoration: BoxDecoration(
        color: isDark ? colors.bgCanvas : colors.bgSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: colors.borderSubtle.withValues(alpha: isDark ? 0.65 : 0.8),
        ),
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
                  : colors.accentSecondary.withValues(alpha: 0.78),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(9, 6, 6, 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.format_quote_rounded,
                          size: 13.5,
                          color: isDeleted
                              ? colors.textMuted
                              : colors.accentSecondary,
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Tooltip(
                            message: tooltipText,
                            waitDuration: const Duration(milliseconds: 400),
                            child: MouseRegion(
                              cursor: widget.onTapQuote != null && !isDeleted
                                  ? SystemMouseCursors.click
                                  : SystemMouseCursors.basic,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: widget.onTapQuote != null && !isDeleted
                                    ? () => widget.onTapQuote!(att)
                                    : null,
                                child: Text(
                                  att.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: PolyglotTypography.uiLabel(
                                    isDeleted
                                        ? colors.textMuted
                                        : colors.textSecondary,
                                    size: 11.5,
                                    weight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => widget.onRemove(att.id),
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: Icon(
                                PolyglotIcons.close,
                                size: 12.5,
                                color: colors.textMuted,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    TextField(
                      key: ValueKey<String>('quote-comment-input-${att.id}'),
                      controller: ctrl,
                      focusNode: focusNode,
                      minLines: 1,
                      maxLines: 3,
                      textInputAction: TextInputAction.newline,
                      style: PolyglotTypography.body(
                        colors.textPrimary,
                        size: 12.5,
                      ).copyWith(height: 1.4),
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(vertical: 2),
                        hintText: 'Add comment for this quote…',
                        hintStyle: PolyglotTypography.body(
                          colors.textMuted.withValues(alpha: 0.78),
                          size: 12.5,
                        ).copyWith(height: 1.4),
                      ),
                      onChanged: (value) =>
                          widget.onCommentChanged(att.id, value),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Uniform 28px single-line attachment strip with automatic `+N more ⌄`
/// overflow collapse so large batches of files/images never distort the composer.
final class ComposerAttachmentStrip extends StatelessWidget {
  const ComposerAttachmentStrip({
    super.key,
    required this.attachments,
    required this.onRemove,
    this.onTapAttachment,
    this.onRetryUpload,
    this.existingSessionIds,
    this.maxVisible = 3,
  });

  final List<ComposerAttachment> attachments;
  final ValueChanged<String> onRemove;
  final ValueChanged<ComposerAttachment>? onTapAttachment;
  final ValueChanged<String>? onRetryUpload;
  final Set<String>? existingSessionIds;
  final int maxVisible;

  @override
  Widget build(BuildContext context) {
    if (attachments.isEmpty) return const SizedBox.shrink();
    final visible = attachments.take(maxVisible).toList(growable: false);
    final overflowCount = attachments.length - visible.length;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SizedBox(
        height: 28,
        child: Row(
          children: [
            Flexible(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < visible.length; i++) ...[
                      if (i > 0) const SizedBox(width: 6),
                      _UniformAttachmentChip(
                        attachment: visible[i],
                        isDeletedSession:
                            (visible[i].kind ==
                                    ComposerAttachmentKind.session ||
                                visible[i].kind ==
                                    ComposerAttachmentKind.quote) &&
                            visible[i].sourceSessionId != null &&
                            visible[i].sourceSessionId!.isNotEmpty &&
                            existingSessionIds != null &&
                            !existingSessionIds!.contains(
                              visible[i].sourceSessionId,
                            ),
                        onTap: onTapAttachment != null
                            ? () => onTapAttachment!(visible[i])
                            : null,
                        onRetryUpload: onRetryUpload != null
                            ? () => onRetryUpload!(visible[i].id)
                            : null,
                        onRemove: () => onRemove(visible[i].id),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (overflowCount > 0) ...[
              const SizedBox(width: 6),
              _OverflowAttachmentsPill(
                count: overflowCount,
                allAttachments: attachments,
                onRemove: onRemove,
                onTapAttachment: onTapAttachment,
                onRetryUpload: onRetryUpload,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

final class _UniformAttachmentChip extends StatefulWidget {
  const _UniformAttachmentChip({
    required this.attachment,
    required this.onRemove,
    this.isDeletedSession = false,
    this.onTap,
    this.onRetryUpload,
  });

  final ComposerAttachment attachment;
  final VoidCallback onRemove;
  final bool isDeletedSession;
  final VoidCallback? onTap;
  final VoidCallback? onRetryUpload;

  @override
  State<_UniformAttachmentChip> createState() => _UniformAttachmentChipState();
}

final class _UniformAttachmentChipState extends State<_UniformAttachmentChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final att = widget.attachment;
    final sizeLabel = att.kind == ComposerAttachmentKind.image
        ? att.formattedSize
        : null;
    final remoteAccent = context.isDark
        ? const Color(0xFF38BDF8)
        : const Color(0xFF0284C7);
    final isUploading = att.isUploading;
    final hasUploadError = att.hasUploadError;
    final progressPct = (att.uploadProgress ?? 0).clamp(0, 100);
    final tooltipText = isUploading
        ? 'Uploading ${att.displayName} to remote node ($progressPct%)…'
        : hasUploadError
        ? 'Upload failed: ${att.uploadError ?? att.displayName}'
        : switch (att.kind) {
            ComposerAttachmentKind.quote => [
              att.quotedText != null && att.quotedText!.isNotEmpty
                  ? (att.quotedText!.length > 260
                        ? '${att.quotedText!.substring(0, 260)}…'
                        : att.quotedText!)
                  : att.displayName,
              if (widget.isDeletedSession) '(source session deleted)',
            ].join(' '),
            ComposerAttachmentKind.session =>
              widget.isDeletedSession
                  ? (att.isRemoteSession
                        ? 'Remote session offline: ${att.displayName}'
                        : 'Referenced session was deleted: ${att.displayName}')
                  : [
                      if (att.isRemoteSession)
                        'Remote session (${att.sourceNodeName ?? att.sourceNodeId}): ${att.displayName}'
                      else
                        'Session: ${att.displayName}',
                      if (att.projectName != null &&
                          att.projectName!.isNotEmpty)
                        att.projectName!,
                      if (att.workspacePath != null &&
                          att.workspacePath!.isNotEmpty)
                        att.workspacePath!,
                    ].join(' · '),
            _ => att.path ?? att.displayName,
          };

    return Tooltip(
      message: tooltipText,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: widget.onTap != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            height: 28,
            padding: const EdgeInsets.fromLTRB(6, 0, 7, 0),
            decoration: BoxDecoration(
              color: hasUploadError
                  ? colors.statusDanger.withValues(alpha: 0.1)
                  : (_hovered
                        ? colors.bgHover
                        : (context.isDark ? colors.bgCanvas : colors.bgSubtle)),
              borderRadius: BorderRadius.circular(7),
              border: hasUploadError
                  ? Border.all(
                      color: colors.statusDanger.withValues(alpha: 0.55),
                    )
                  : isUploading
                  ? Border.all(color: remoteAccent.withValues(alpha: 0.45))
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _AttachmentLeadingIcon(
                  attachment: att,
                  colors: colors,
                  imageSize: 18,
                  iconSize: 14,
                ),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 165),
                  child: Text(
                    att.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      hasUploadError
                          ? colors.statusDanger
                          : (widget.isDeletedSession
                                ? colors.textMuted
                                : colors.textPrimary),
                      size: 11.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
                if (isUploading) ...[
                  const SizedBox(width: 5),
                  SizedBox(
                    width: 10,
                    height: 10,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      value: progressPct > 0 ? progressPct / 100.0 : null,
                      color: remoteAccent,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '$progressPct%',
                    style: PolyglotTypography.mono(
                      remoteAccent,
                      size: 9.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                ] else if (hasUploadError) ...[
                  const SizedBox(width: 5),
                  Text(
                    'Failed',
                    style: PolyglotTypography.mono(
                      colors.statusDanger,
                      size: 9.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                  if (widget.onRetryUpload != null) ...[
                    const SizedBox(width: 3),
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onRetryUpload,
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(
                            Icons.refresh_rounded,
                            size: 13,
                            color: colors.statusDanger,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
                if (att.isRemoteSession) ...[
                  const SizedBox(width: 5),
                  Container(
                    constraints: const BoxConstraints(maxWidth: 96),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4.5,
                      vertical: 1.5,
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
                if (widget.isDeletedSession) ...[
                  const SizedBox(width: 5),
                  Text(
                    att.isRemoteSession ? 'Offline' : 'Deleted',
                    style: PolyglotTypography.mono(colors.textMuted, size: 9.5),
                  ),
                ],
                if (!isUploading && !hasUploadError && sizeLabel != null) ...[
                  const SizedBox(width: 5),
                  Text(
                    sizeLabel,
                    style: PolyglotTypography.mono(colors.textMuted, size: 10),
                  ),
                ],
                const SizedBox(width: 5),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onRemove,
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        PolyglotIcons.close,
                        size: 12,
                        color: _hovered ? colors.textPrimary : colors.textMuted,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _AttachmentLeadingIcon extends StatelessWidget {
  const _AttachmentLeadingIcon({
    required this.attachment,
    required this.colors,
    this.imageSize = 18,
    this.iconSize = 14,
  });

  final ComposerAttachment attachment;
  final PolyglotColors colors;
  final double imageSize;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    switch (attachment.kind) {
      case ComposerAttachmentKind.image:
        final bytes = attachment.bytes;
        final filePath = attachment.localSourcePath ?? attachment.path;
        Widget fallback() => Container(
          color: colors.bgHover,
          child: Icon(Icons.image_outlined, size: 12, color: colors.textMuted),
        );
        return ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(
            width: imageSize,
            height: imageSize,
            child: bytes != null && bytes.isNotEmpty
                ? Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => fallback(),
                  )
                : (filePath != null && File(filePath).existsSync()
                      ? Image.file(
                          File(filePath),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => fallback(),
                        )
                      : fallback()),
          ),
        );
      case ComposerAttachmentKind.folder:
        return PolyglotFolderIcon(size: iconSize);
      case ComposerAttachmentKind.file:
        return PolyglotFileIcon(
          filePath: attachment.path ?? attachment.displayName,
          size: iconSize,
        );
      case ComposerAttachmentKind.session:
        final sessionIconColor = attachment.isRemoteSession
            ? (context.isDark
                  ? const Color(0xFF38BDF8)
                  : const Color(0xFF0284C7))
            : colors.accentPrimary;
        return Icon(
          Icons.forum_outlined,
          size: iconSize,
          color: sessionIconColor,
        );
      case ComposerAttachmentKind.quote:
        return Icon(
          Icons.format_quote_rounded,
          size: iconSize,
          color: colors.accentSecondary,
        );
    }
  }
}

final class _OverflowAttachmentsPill extends StatefulWidget {
  const _OverflowAttachmentsPill({
    required this.count,
    required this.allAttachments,
    required this.onRemove,
    this.onTapAttachment,
    this.onRetryUpload,
  });

  final int count;
  final List<ComposerAttachment> allAttachments;
  final ValueChanged<String> onRemove;
  final ValueChanged<ComposerAttachment>? onTapAttachment;
  final ValueChanged<String>? onRetryUpload;

  @override
  State<_OverflowAttachmentsPill> createState() =>
      _OverflowAttachmentsPillState();
}

final class _OverflowAttachmentsPillState
    extends State<_OverflowAttachmentsPill> {
  final GlobalKey _key = GlobalKey();
  bool _hovered = false;

  Future<void> _showOverflowPopover() async {
    final box = _key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final rect = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
    final screen = overlay.size;
    const width = 280.0;
    const edgeMargin = 12.0;
    const topMargin = 48.0;
    const gap = 8.0;
    final left = rect.left.clamp(
      edgeMargin,
      (screen.width - width - edgeMargin).clamp(edgeMargin, double.infinity),
    );
    final spaceAbove = rect.top - gap - topMargin;
    final spaceBelow = screen.height - rect.bottom - gap - edgeMargin;
    final openAbove = spaceAbove >= 160.0 || spaceAbove >= spaceBelow;
    final availableHeight = (openAbove ? spaceAbove : spaceBelow).clamp(
      120.0,
      260.0,
    );

    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss attachments',
      barrierColor: Colors.transparent,
      transitionDuration: PolyglotMotion.fast(context),
      pageBuilder: (dialogContext, _, _) {
        final colors = dialogContext.colors;
        final isDark = dialogContext.isDark;
        return Stack(
          children: [
            Positioned(
              left: left,
              top: openAbove ? null : rect.bottom + gap,
              bottom: openAbove ? screen.height - rect.top + gap : null,
              child: Material(
                color: Colors.transparent,
                child: StatefulBuilder(
                  builder: (ctx, setModalState) => Container(
                    width: width,
                    constraints: BoxConstraints(maxHeight: availableHeight),
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    decoration: BoxDecoration(
                      color: colors.bgElevated,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: colors.borderSubtle.withValues(alpha: 0.65),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: isDark ? 0.45 : 0.14,
                          ),
                          offset: Offset(0, openAbove ? -8 : 8),
                          blurRadius: 24,
                          spreadRadius: -4,
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 3, 12, 5),
                          child: Text(
                            'ATTACHMENTS (${widget.allAttachments.length})',
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 10,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                        Flexible(
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final att in widget.allAttachments)
                                  _OverflowAttachmentRow(
                                    attachment: att,
                                    onTap: widget.onTapAttachment != null
                                        ? () {
                                            Navigator.of(dialogContext).pop();
                                            widget.onTapAttachment!(att);
                                          }
                                        : null,
                                    onRemove: () {
                                      widget.onRemove(att.id);
                                      Navigator.of(dialogContext).pop();
                                    },
                                    onRetryUpload:
                                        att.hasUploadError &&
                                            widget.onRetryUpload != null
                                        ? () {
                                            widget.onRetryUpload!(att.id);
                                            Navigator.of(dialogContext).pop();
                                          }
                                        : null,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: _key,
        behavior: HitTestBehavior.opaque,
        onTap: _showOverflowPopover,
        child: Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: _hovered
                ? colors.bgHover
                : colors.bgHover.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '+${widget.count} more',
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 11.5,
                  weight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                PolyglotIcons.chevronDown,
                size: 13.5,
                color: colors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _OverflowAttachmentRow extends StatefulWidget {
  const _OverflowAttachmentRow({
    required this.attachment,
    required this.onRemove,
    this.onTap,
    this.onRetryUpload,
  });

  final ComposerAttachment attachment;
  final VoidCallback onRemove;
  final VoidCallback? onTap;
  final VoidCallback? onRetryUpload;

  @override
  State<_OverflowAttachmentRow> createState() => _OverflowAttachmentRowState();
}

final class _OverflowAttachmentRowState extends State<_OverflowAttachmentRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final att = widget.attachment;
    final clickable = widget.onTap != null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      child: MouseRegion(
        cursor: clickable ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          decoration: BoxDecoration(
            color: _hovered ? colors.bgHover : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onTap,
                  child: Row(
                    children: [
                      _AttachmentLeadingIcon(
                        attachment: att,
                        colors: colors,
                        imageSize: 18,
                        iconSize: 14,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          att.relativePath ?? att.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            att.hasUploadError
                                ? colors.statusDanger
                                : colors.textPrimary,
                            size: 11.5,
                          ),
                        ),
                      ),
                      if (att.isUploading) ...[
                        const SizedBox(width: 6),
                        Text(
                          '${(att.uploadProgress ?? 0).clamp(0, 100)}%',
                          style: PolyglotTypography.mono(
                            colors.textMuted,
                            size: 10,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (widget.onRetryUpload != null)
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onRetryUpload,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.refresh_rounded,
                        size: 13,
                        color: colors.statusDanger,
                      ),
                    ),
                  ),
                ),
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onRemove,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      PolyglotIcons.close,
                      size: 12.5,
                      color: _hovered ? colors.textPrimary : colors.textMuted,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Grouped, fuzzy-ranked floating `/` slash-command popover matching Figma `05B`:
/// - `BUILT-IN WORKFLOWS`
/// - `POLYGLOT UNIVERSAL COMMANDS`
/// - `SKILLS HUB · CROSS-PROVIDER`
/// with category badges, keyboard navigation skipping headers, and bottom hint bar.
final class SlashCommandPopover extends StatefulWidget {
  const SlashCommandPopover({
    super.key,
    required this.catalog,
    required this.selectedIndex,
    required this.providerKind,
    required this.providerName,
    required this.onSelect,
    this.maxHeight = 380,
    this.margin = const EdgeInsets.only(bottom: 8),
    this.shadowBelow = false,
  });

  final SlashCommandCatalogResult catalog;
  final int selectedIndex;
  final AgentProviderKind providerKind;
  final String providerName;
  final ValueChanged<SlashCommandEntry> onSelect;
  final double maxHeight;
  final EdgeInsetsGeometry margin;
  final bool shadowBelow;

  @override
  State<SlashCommandPopover> createState() => _SlashCommandPopoverState();
}

final class _SlashCommandPopoverState extends State<SlashCommandPopover> {
  static const double _rowHeight = 33;
  static const double _headerHeight = 24;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _ensureSelectedVisible(),
    );
  }

  @override
  void didUpdateWidget(covariant SlashCommandPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    final listChanged =
        widget.catalog.entries.length != oldWidget.catalog.entries.length;
    if (listChanged) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _ensureSelectedVisible(),
      );
    } else if (widget.selectedIndex != oldWidget.selectedIndex) {
      _ensureSelectedVisible();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  double _offsetForSelectableIndex(int idx) {
    if (idx <= 0) return 0.0;
    var y = 0.0;
    for (final group in widget.catalog.sections) {
      y += _headerHeight;
      final end = group.startIndex + group.entries.length;
      if (idx < end) {
        return y + (idx - group.startIndex) * _rowHeight;
      }
      y += group.entries.length * _rowHeight;
    }
    return y;
  }

  void _ensureSelectedVisible() {
    if (!mounted || widget.catalog.isEmpty) return;
    void jump() {
      if (!mounted || !_scrollController.hasClients) return;
      final clamped = widget.selectedIndex.clamp(
        0,
        widget.catalog.entries.length - 1,
      );
      final rowTop = _offsetForSelectableIndex(clamped);
      final rowBottom = rowTop + _rowHeight;
      final pos = _scrollController.position;
      if (rowTop < pos.pixels) {
        _scrollController.jumpTo(rowTop.clamp(0.0, pos.maxScrollExtent));
      } else if (rowBottom > pos.pixels + pos.viewportDimension) {
        final target = (rowBottom - pos.viewportDimension).clamp(
          0.0,
          pos.maxScrollExtent,
        );
        _scrollController.jumpTo(target);
      }
    }

    if (!_scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) => jump());
    } else {
      jump();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.catalog.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    final isDark = context.isDark;
    final clampedIdx = widget.selectedIndex.clamp(
      0,
      widget.catalog.entries.length - 1,
    );
    final selectedEntry = widget.catalog.entries[clampedIdx];

    return Container(
      margin: widget.margin,
      constraints: BoxConstraints(maxHeight: widget.maxHeight, maxWidth: 560),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.7)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.12),
            offset: Offset(0, widget.shadowBelow ? 6 : -6),
            blurRadius: 22,
            spreadRadius: -4,
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header bar
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            child: Row(
              children: [
                ProviderIcon(
                  kind: widget.providerKind,
                  size: 12,
                  color: colors.textMuted,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    'SLASH COMMANDS · ${widget.providerName.toUpperCase()} + POLYGLOT',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      colors.textMuted,
                      size: 10,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '↑↓ · Tab/Enter · Esc',
                  style: PolyglotTypography.mono(
                    colors.textMuted.withValues(alpha: 0.8),
                    size: 10,
                  ),
                ),
              ],
            ),
          ),
          // Grouped command rows
          Flexible(
            child: ListView(
              controller: _scrollController,
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
              shrinkWrap: true,
              children: [
                for (final group in widget.catalog.sections) ...[
                  SizedBox(
                    height: _headerHeight,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              group.section.headerLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.mono(
                                colors.textMuted,
                                size: 9.5,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${group.entries.length}',
                            style: PolyglotTypography.mono(
                              colors.textMuted.withValues(alpha: 0.75),
                              size: 9.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  for (var i = 0; i < group.entries.length; i++)
                    _buildCommandRow(
                      colors,
                      entry: group.entries[i],
                      active: group.startIndex + i == clampedIdx,
                    ),
                ],
              ],
            ),
          ),
          // Bottom hint footer (matches Figma 05B)
          Divider(
            height: 1,
            thickness: 1,
            color: colors.borderSubtle.withValues(alpha: 0.5),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 7, 12, 8),
            color: colors.bgSubtle.withValues(alpha: 0.55),
            child: Text(
              '↵ ${selectedEntry.footerHint}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(
                colors.textSecondary,
                size: 11,
                weight: FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCommandRow(
    PolyglotColors colors, {
    required SlashCommandEntry entry,
    required bool active,
  }) {
    final badge = entry.badgeLabel;
    final (Color badgeBg, Color badgeFg) = switch (entry.origin) {
      SlashCommandOrigin.polyglotUniversal => (
        colors.bgAccentSubtle,
        colors.accentPrimary,
      ),
      SlashCommandOrigin.skillCompat => (
        colors.bgSubtle,
        colors.accentSecondary,
      ),
      SlashCommandOrigin.skillNative => (
        colors.statusOkSubtle,
        colors.statusOk,
      ),
      SlashCommandOrigin.providerNative => (colors.bgSubtle, colors.textMuted),
    };

    return SizedBox(
      height: _rowHeight,
      child: _TonalPopoverRow(
        selected: active,
        selectedColor: colors.bgAccentSubtle,
        onTap: () => widget.onSelect(entry),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxW = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 500.0;
            final compact = maxW < 340;
            final maxNameW = (maxW * (compact ? 0.44 : 0.36)).clamp(
              64.0,
              185.0,
            );
            final maxHintW = (maxW * (compact ? 0.28 : 0.26)).clamp(
              48.0,
              145.0,
            );
            return Row(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxNameW),
                  child: Text(
                    '/${entry.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      active ? colors.accentPrimary : colors.textPrimary,
                      size: 11.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                if (entry.argHint != null) ...[
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxHintW),
                    child: _SlashArgHintPill(
                      text: entry.argHint!,
                      colors: colors,
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    entry.description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      active ? colors.textPrimary : colors.textSecondary,
                      size: 11.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                ),
                if (badge != null && !compact) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      badge,
                      style: PolyglotTypography.mono(
                        badgeFg,
                        size: 9.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Non-blocking inline suggestion banner shown when a user types a
/// provider-specific command not supported on the active provider (Figma `06A`).
final class UnsupportedCommandBanner extends StatelessWidget {
  const UnsupportedCommandBanner({
    super.key,
    required this.notice,
    required this.onSwitchProvider,
  });

  final UnsupportedCommandNotice notice;
  final VoidCallback onSwitchProvider;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.75)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              notice.message,
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 12,
                weight: FontWeight.w400,
              ),
            ),
          ),
          const SizedBox(width: 10),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: onSwitchProvider,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 195),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgAccentSubtle,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ProviderIcon(
                        kind: AgentProviderKind.antigravity,
                        size: 12,
                        color: colors.accentPrimary,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Switch to ${notice.suggestedProviderName} →',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.accentPrimary,
                            size: 11.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Calm live status & Pause/Resume/Clear strip shown above the docked composer
/// whenever an autonomous `/goal` run is active, paused, blocked, or complete.
final class ActiveGoalControlStrip extends StatelessWidget {
  const ActiveGoalControlStrip({
    super.key,
    required this.goal,
    required this.onAction,
  });

  final GoalSnapshot goal;
  final ValueChanged<String> onAction;

  @override
  Widget build(BuildContext context) {
    if (goal.status == GoalStatus.idle) return const SizedBox.shrink();
    final colors = context.colors;
    final (String statusLabel, Color statusColor) = switch (goal.status) {
      GoalStatus.active => (
        _activePhaseLabel(goal.phase),
        colors.accentPrimary,
      ),
      GoalStatus.paused => ('Goal paused', colors.accentSecondary),
      GoalStatus.blocked => ('Goal blocked', colors.accentSecondary),
      GoalStatus.complete => ('Goal complete', colors.statusOk),
      GoalStatus.limited => ('Goal stopped', colors.statusDanger),
      GoalStatus.idle => ('Goal', colors.textMuted),
    };

    final progress = goal.tokenProgress;
    final budgetText = _formatTelemetry(goal);

    final trimmedSubagent = goal.status == GoalStatus.active
        ? goal.activeSubagent?.trim()
        : null;
    final trimmedObjective = goal.objective?.trim();
    final detailText = <String>[
      if (trimmedSubagent != null && trimmedSubagent.isNotEmpty)
        trimmedSubagent,
      if (trimmedObjective != null && trimmedObjective.isNotEmpty)
        trimmedObjective,
    ].join(' · ');
    final hasObjective = detailText.isNotEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 600.0;
        final showProgress = progress != null && maxW >= 440;
        final showBudget = budgetText != null && maxW >= 380;

        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.fromLTRB(11, 6, 8, 6),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.7),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, textConstraints) {
                    final avail = textConstraints.maxWidth.isFinite
                        ? textConstraints.maxWidth
                        : 300.0;
                    final showObjective = hasObjective && avail >= 96;
                    final statusMaxW = showObjective
                        ? (avail * 0.55).clamp(48.0, 110.0)
                        : avail;
                    return Row(
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: statusMaxW),
                          child: Text(
                            statusLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              statusColor,
                              size: 11,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (showObjective) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              detailText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                colors.textSecondary,
                                size: 11.5,
                                weight: FontWeight.w400,
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
              if (showProgress) ...[
                const SizedBox(width: 8),
                SizedBox(
                  width: 56,
                  height: 4,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: progress,
                      backgroundColor: colors.bgHover,
                      valueColor: AlwaysStoppedAnimation<Color>(statusColor),
                    ),
                  ),
                ),
              ],
              if (showBudget) ...[
                const SizedBox(width: 6),
                Text(
                  budgetText,
                  style: PolyglotTypography.mono(colors.textMuted, size: 10),
                ),
              ],
              const SizedBox(width: 8),
              if (goal.status == GoalStatus.active)
                _GoalMiniAction(label: 'Pause', onTap: () => onAction('pause'))
              else if (goal.status == GoalStatus.paused ||
                  goal.status == GoalStatus.blocked)
                _GoalMiniAction(
                  label: 'Resume',
                  accent: true,
                  onTap: () => onAction('resume'),
                ),
              const SizedBox(width: 4),
              _GoalMiniAction(label: 'Clear', onTap: () => onAction('clear')),
            ],
          ),
        );
      },
    );
  }

  static String _activePhaseLabel(String? phase) {
    final norm = phase?.trim().toLowerCase();
    if (norm == null || norm.isEmpty) return 'Goal active';
    if (norm.contains('plan')) return 'Planning goal';
    if (norm.contains('verif')) return 'Verifying goal';
    return 'Goal active';
  }

  static String? _formatTelemetry(GoalSnapshot goal) {
    if (goal.tokensUsed != null &&
        goal.tokenBudget != null &&
        goal.tokenBudget! > 0) {
      return '${_compactTokens(goal.tokensUsed!)} / ${_compactTokens(goal.tokenBudget!)}';
    }
    final parts = <String>[
      if (goal.tokensUsed != null && goal.tokensUsed! > 0)
        '${_compactTokens(goal.tokensUsed!)} tok',
      if (goal.timeUsedSeconds != null && goal.timeUsedSeconds! > 0)
        '${goal.timeUsedSeconds}s',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  static String _compactTokens(int count) {
    if (count >= 1000000) return '${(count / 1000000).toStringAsFixed(1)}M';
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}k';
    return '$count';
  }
}

final class _GoalMiniAction extends StatelessWidget {
  const _GoalMiniAction({
    required this.label,
    required this.onTap,
    this.accent = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: accent ? colors.bgAccentSubtle : colors.bgSubtle,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Text(
            label,
            style: PolyglotTypography.uiLabel(
              accent ? colors.accentPrimary : colors.textSecondary,
              size: 10.5,
              weight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

/// Border-diet floating `@` context picker covering Polyglot sessions and
/// workspace files/folders using real bundled MIT Catppuccin SVGs.
final class WorkspaceMentionPopover extends StatefulWidget {
  const WorkspaceMentionPopover({
    super.key,
    required this.query,
    required this.items,
    required this.selectedIndex,
    required this.isLoading,
    required this.onSelect,
    this.sessions = const <SessionReferenceOption>[],
    this.onSelectSession,
    this.maxHeight = 248,
    this.margin = const EdgeInsets.only(bottom: 8),
    this.shadowBelow = false,
  });

  final String query;
  final List<WorkspaceContextItem> items;
  final List<SessionReferenceOption> sessions;
  final int selectedIndex;
  final bool isLoading;
  final ValueChanged<WorkspaceContextItem> onSelect;
  final ValueChanged<SessionReferenceOption>? onSelectSession;
  final double maxHeight;
  final EdgeInsetsGeometry margin;
  final bool shadowBelow;

  int get totalCount => sessions.length + items.length;

  @override
  State<WorkspaceMentionPopover> createState() =>
      _WorkspaceMentionPopoverState();
}

final class _WorkspaceMentionPopoverState
    extends State<WorkspaceMentionPopover> {
  static const double _rowHeight = 34;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _ensureSelectedVisible(),
    );
  }

  @override
  void didUpdateWidget(covariant WorkspaceMentionPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    final listChanged =
        widget.totalCount != oldWidget.totalCount ||
        widget.query != oldWidget.query;
    if (listChanged) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _ensureSelectedVisible(),
      );
    } else if (widget.selectedIndex != oldWidget.selectedIndex) {
      _ensureSelectedVisible();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _ensureSelectedVisible() {
    if (!mounted || widget.totalCount == 0) return;
    if (!_scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollController.hasClients) {
          _scrollIndexIntoView(
            _scrollController,
            widget.selectedIndex.clamp(0, widget.totalCount - 1),
            _rowHeight,
          );
        }
      });
      return;
    }
    _scrollIndexIntoView(
      _scrollController,
      widget.selectedIndex.clamp(0, widget.totalCount - 1),
      _rowHeight,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final total = widget.totalCount;
    final headerTitle = widget.sessions.isNotEmpty
        ? (widget.query.isEmpty
              ? 'ADD CONTEXT · SESSIONS & FILES'
              : 'ADD CONTEXT · @${widget.query}')
        : (widget.query.isEmpty
              ? 'ADD WORKSPACE CONTEXT'
              : 'ADD WORKSPACE CONTEXT · @${widget.query}');

    return Container(
      margin: widget.margin,
      constraints: BoxConstraints(maxHeight: widget.maxHeight, maxWidth: 540),
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.65)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.12),
            offset: Offset(0, widget.shadowBelow ? 6 : -6),
            blurRadius: 22,
            spreadRadius: -4,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    headerTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      colors.textMuted,
                      size: 10,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  widget.isLoading
                      ? 'Scanning…'
                      : '$total ${total == 1 ? 'match' : 'matches'}',
                  style: PolyglotTypography.mono(
                    colors.textMuted.withValues(alpha: 0.8),
                    size: 10,
                  ),
                ),
              ],
            ),
          ),
          if (total == 0 && !widget.isLoading)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Text(
                'No matching sessions, files, or folders.',
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w400,
                ),
              ),
            )
          else
            Flexible(
              child: ListView.builder(
                controller: _scrollController,
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemExtent: _rowHeight,
                itemCount: total,
                itemBuilder: (context, index) {
                  final active = index == widget.selectedIndex;
                  if (index < widget.sessions.length) {
                    final session = widget.sessions[index];
                    final sub = session.subtitle;
                    final remoteAccent = isDark
                        ? const Color(0xFF38BDF8)
                        : const Color(0xFF0284C7);
                    final badgeColor = session.isRemote
                        ? remoteAccent
                        : colors.accentPrimary;
                    final badgeBg = session.isRemote
                        ? remoteAccent.withValues(alpha: 0.14)
                        : colors.bgAccentSubtle;
                    final badgeText = session.isRemote
                        ? (session.remoteNodeName ?? session.remoteNodeId!)
                        : 'Session';
                    return _TonalPopoverRow(
                      selected: active,
                      onTap: () => widget.onSelectSession?.call(session),
                      child: Row(
                        children: [
                          Icon(
                            Icons.forum_outlined,
                            size: 14.5,
                            color: badgeColor,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  flex: 2,
                                  child: Text(
                                    session.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: PolyglotTypography.uiLabel(
                                      colors.textPrimary,
                                      size: 12,
                                      weight: active
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                                if (sub.isNotEmpty) ...[
                                  const SizedBox(width: 7),
                                  Flexible(
                                    flex: 1,
                                    child: Text(
                                      sub,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: PolyglotTypography.mono(
                                        colors.textMuted,
                                        size: 10.5,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            constraints: const BoxConstraints(maxWidth: 132),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: badgeBg,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              badgeText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.mono(
                                badgeColor,
                                size: 9.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }

                  final item = widget.items[index - widget.sessions.length];
                  return _TonalPopoverRow(
                    selected: active,
                    onTap: () => widget.onSelect(item),
                    child: Row(
                      children: [
                        if (item.isDirectory)
                          const PolyglotFolderIcon(size: 15)
                        else
                          PolyglotFileIcon(
                            filePath: item.absolutePath,
                            size: 15,
                          ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                flex: 2,
                                child: Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: PolyglotTypography.uiLabel(
                                    colors.textPrimary,
                                    size: 12,
                                    weight: active
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                              if (item.parentDir.isNotEmpty) ...[
                                const SizedBox(width: 7),
                                Flexible(
                                  flex: 1,
                                  child: Text(
                                    item.parentDir,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: PolyglotTypography.mono(
                                      colors.textMuted,
                                      size: 10.5,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (item.isDirectory) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.bgSubtle,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              'Folder',
                              style: PolyglotTypography.mono(
                                colors.textSecondary,
                                size: 9.5,
                              ),
                            ),
                          ),
                        ] else if (item.metaLabel.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Text(
                            item.metaLabel,
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 10,
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

void _scrollIndexIntoView(
  ScrollController controller,
  int index,
  double rowHeight,
) {
  if (!controller.hasClients) return;
  final pos = controller.position;
  final rowTop = index * rowHeight;
  final rowBottom = rowTop + rowHeight;
  if (rowTop < pos.pixels) {
    controller.jumpTo(rowTop.clamp(0.0, pos.maxScrollExtent));
  } else if (rowBottom > pos.pixels + pos.viewportDimension) {
    final target = (rowBottom - pos.viewportDimension).clamp(
      0.0,
      pos.maxScrollExtent,
    );
    controller.jumpTo(target);
  }
}

final class _SlashArgHintPill extends StatelessWidget {
  const _SlashArgHintPill({required this.text, required this.colors});

  final String text;
  final PolyglotColors colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: PolyglotTypography.mono(colors.textMuted, size: 9.5),
      ),
    );
  }
}

final class _TonalPopoverRow extends StatefulWidget {
  const _TonalPopoverRow({
    required this.child,
    required this.onTap,
    this.selected = false,
    this.selectedColor,
  });

  final Widget child;
  final VoidCallback onTap;
  final bool selected;
  final Color? selectedColor;

  @override
  State<_TonalPopoverRow> createState() => _TonalPopoverRowState();
}

final class _TonalPopoverRowState extends State<_TonalPopoverRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: widget.selected
                ? (widget.selectedColor ?? colors.bgHover)
                : (_hovered ? colors.bgHover : Colors.transparent),
            borderRadius: BorderRadius.circular(7),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Aerospace floating popover showing `Tab`-completion candidates in inline
/// `!` / `!!` shell command mode (aliases, functions, commands, paths, git
/// branches, and `package.json` scripts).
final class ShellCompletionPopover extends StatefulWidget {
  const ShellCompletionPopover({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelect,
    this.prefix = '',
    this.maxHeight = 248,
    this.margin = EdgeInsets.zero,
    this.shadowBelow = false,
  });

  final List<ShellCompletionItem> items;
  final int selectedIndex;
  final ValueChanged<ShellCompletionItem> onSelect;
  final String prefix;
  final double maxHeight;
  final EdgeInsetsGeometry margin;
  final bool shadowBelow;

  @override
  State<ShellCompletionPopover> createState() => _ShellCompletionPopoverState();
}

final class _ShellCompletionPopoverState extends State<ShellCompletionPopover> {
  static const double _rowHeight = 34;
  final ScrollController _scrollController = ScrollController();

  @override
  void didUpdateWidget(covariant ShellCompletionPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex ||
        oldWidget.items.length != widget.items.length) {
      _ensureSelectedVisible();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _ensureSelectedVisible() {
    if (widget.items.isEmpty) return;
    final clamped = widget.selectedIndex.clamp(0, widget.items.length - 1);
    if (!_scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollController.hasClients) {
          _scrollIndexIntoView(_scrollController, clamped, _rowHeight);
        }
      });
      return;
    }
    _scrollIndexIntoView(_scrollController, clamped, _rowHeight);
  }

  Widget _leadingIcon(
    ShellCompletionItem item,
    PolyglotColors colors, {
    required bool active,
  }) {
    return switch (item.kind) {
      ShellCompletionKind.directory => const PolyglotFolderIcon(size: 14),
      ShellCompletionKind.file => PolyglotFileIcon(
        filePath: item.label,
        size: 14,
      ),
      ShellCompletionKind.alias => Icon(
        Icons.bolt_rounded,
        size: 14,
        color: colors.accentPrimary,
      ),
      ShellCompletionKind.function => Icon(
        Icons.functions_rounded,
        size: 14,
        color: colors.accentSecondary,
      ),
      ShellCompletionKind.branch => Icon(
        Icons.fork_right_rounded,
        size: 14,
        color: colors.accentPrimary,
      ),
      ShellCompletionKind.script => Icon(
        Icons.play_arrow_rounded,
        size: 15,
        color: colors.statusOk,
      ),
      ShellCompletionKind.command => Icon(
        Icons.terminal_rounded,
        size: 13.5,
        color: active ? colors.accentPrimary : colors.textMuted,
      ),
    };
  }

  (String label, Color fg, Color bg) _trailingPillMeta(
    ShellCompletionKind kind,
    PolyglotColors colors,
  ) {
    return switch (kind) {
      ShellCompletionKind.alias => (
        'alias',
        colors.accentPrimary,
        colors.accentPrimary.withValues(alpha: 0.12),
      ),
      ShellCompletionKind.function => (
        'fn',
        colors.accentSecondary,
        colors.accentSecondary.withValues(alpha: 0.12),
      ),
      ShellCompletionKind.command => ('cmd', colors.textMuted, colors.bgSubtle),
      ShellCompletionKind.directory => (
        'dir',
        colors.textSecondary,
        colors.bgSubtle,
      ),
      ShellCompletionKind.file => ('file', colors.textMuted, colors.bgSubtle),
      ShellCompletionKind.branch => (
        'branch',
        colors.accentPrimary,
        colors.accentPrimary.withValues(alpha: 0.12),
      ),
      ShellCompletionKind.script => (
        'script',
        colors.statusOk,
        colors.statusOk.withValues(alpha: 0.12),
      ),
    };
  }

  Widget _buildHighlightedLabel(
    String label,
    PolyglotColors colors, {
    required bool active,
  }) {
    final baseStyle = PolyglotTypography.mono(
      colors.textPrimary,
      size: 12,
      weight: active ? FontWeight.w600 : FontWeight.w500,
    );
    final prefix = widget.prefix;
    if (prefix.isNotEmpty &&
        label.length >= prefix.length &&
        label.substring(0, prefix.length).toLowerCase() ==
            prefix.toLowerCase()) {
      return Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: label.substring(0, prefix.length),
              style: baseStyle.copyWith(
                color: colors.accentPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            TextSpan(text: label.substring(prefix.length), style: baseStyle),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    return Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: baseStyle,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final total = widget.items.length;

    return Container(
      margin: widget.margin,
      constraints: BoxConstraints(maxHeight: widget.maxHeight, maxWidth: 540),
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.65)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.12),
            offset: Offset(0, widget.shadowBelow ? 6 : -6),
            blurRadius: 22,
            spreadRadius: -4,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.prefix.isEmpty
                        ? 'SHELL COMPLETION'
                        : 'SHELL COMPLETION · ${widget.prefix}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      colors.textMuted,
                      size: 10,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  'Tab / Enter · $total',
                  style: PolyglotTypography.mono(
                    colors.textMuted.withValues(alpha: 0.8),
                    size: 10,
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            thickness: 1,
            color: colors.borderSubtle.withValues(alpha: 0.4),
          ),
          const SizedBox(height: 4),
          Flexible(
            child: ListView.builder(
              controller: _scrollController,
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              itemExtent: _rowHeight,
              itemCount: total,
              itemBuilder: (context, index) {
                final item = widget.items[index];
                final active = index == widget.selectedIndex;
                final (pillLabel, pillFg, pillBg) = _trailingPillMeta(
                  item.kind,
                  colors,
                );
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 1),
                  child: _TonalPopoverRow(
                    selected: active,
                    onTap: () => widget.onSelect(item),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: Center(
                            child: _leadingIcon(item, colors, active: active),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Flexible(
                                flex: 2,
                                child: _buildHighlightedLabel(
                                  item.label,
                                  colors,
                                  active: active,
                                ),
                              ),
                              if (item.detail != null &&
                                  item.detail!.isNotEmpty &&
                                  item.detail != pillLabel) ...[
                                const SizedBox(width: 8),
                                Flexible(
                                  flex: 2,
                                  child: Text(
                                    item.detail!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: PolyglotTypography.mono(
                                      colors.textMuted,
                                      size: 10.5,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: pillBg,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            pillLabel,
                            maxLines: 1,
                            style: PolyglotTypography.mono(
                              pillFg,
                              size: 9.5,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
