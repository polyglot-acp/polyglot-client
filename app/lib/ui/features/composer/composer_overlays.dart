import 'dart:math' as math;

import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_profile.dart';
import '../../../agents/composer_attachment.dart';
import '../../../services/workspace_file_indexer.dart';
import '../../../session/goal_format.dart';
import '../../design/file_icon_theme.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/provider_icon.dart';

/// Uniform 28px single-line attachment strip with automatic `+N more ⌄`
/// overflow collapse so large batches of files/images never distort the composer.
final class ComposerAttachmentStrip extends StatelessWidget {
  const ComposerAttachmentStrip({
    super.key,
    required this.attachments,
    required this.onRemove,
    this.maxVisible = 3,
  });

  final List<ComposerAttachment> attachments;
  final ValueChanged<String> onRemove;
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
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < visible.length; i++) ...[
                      if (i > 0) const SizedBox(width: 6),
                      _UniformAttachmentChip(
                        attachment: visible[i],
                        onRemove: () => onRemove(visible[i].id),
                      ),
                    ],
                    if (overflowCount > 0) ...[
                      const SizedBox(width: 6),
                      _OverflowAttachmentsPill(
                        count: overflowCount,
                        allAttachments: attachments,
                        onRemove: onRemove,
                      ),
                    ],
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

final class _UniformAttachmentChip extends StatefulWidget {
  const _UniformAttachmentChip({
    required this.attachment,
    required this.onRemove,
  });

  final ComposerAttachment attachment;
  final VoidCallback onRemove;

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

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        height: 28,
        padding: const EdgeInsets.fromLTRB(6, 0, 7, 0),
        decoration: BoxDecoration(
          color: _hovered
              ? colors.bgHover
              : (context.isDark ? colors.bgCanvas : colors.bgSubtle),
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildLeading(colors, att),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 165),
              child: Text(
                att.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 11.5,
                  weight: FontWeight.w500,
                ),
              ),
            ),
            if (sizeLabel != null) ...[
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
    );
  }

  Widget _buildLeading(PolyglotColors colors, ComposerAttachment att) {
    switch (att.kind) {
      case ComposerAttachmentKind.image:
        final bytes = att.bytes;
        return ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(
            width: 18,
            height: 18,
            child: bytes != null && bytes.isNotEmpty
                ? Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      color: colors.bgHover,
                      child: Icon(
                        Icons.image_outlined,
                        size: 12,
                        color: colors.textMuted,
                      ),
                    ),
                  )
                : Container(
                    color: colors.bgHover,
                    child: Icon(
                      Icons.image_outlined,
                      size: 12,
                      color: colors.textMuted,
                    ),
                  ),
          ),
        );
      case ComposerAttachmentKind.folder:
        return const PolyglotFolderIcon(size: 14);
      case ComposerAttachmentKind.file:
        return PolyglotFileIcon(
          filePath: att.path ?? att.displayName,
          size: 14,
        );
    }
  }
}

final class _OverflowAttachmentsPill extends StatefulWidget {
  const _OverflowAttachmentsPill({
    required this.count,
    required this.allAttachments,
    required this.onRemove,
  });

  final int count;
  final List<ComposerAttachment> allAttachments;
  final ValueChanged<String> onRemove;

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
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final rect = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
    final screen = overlay.size;
    const width = 280.0;
    final left = rect.left.clamp(
      12.0,
      (screen.width - width - 12.0).clamp(12.0, double.infinity),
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
              bottom: screen.height - rect.top + 8,
              child: Material(
                color: Colors.transparent,
                child: StatefulBuilder(
                  builder: (ctx, setModalState) => Container(
                    width: width,
                    constraints: const BoxConstraints(maxHeight: 260),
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
                          offset: const Offset(0, -8),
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
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    child: Row(
                                      children: [
                                        if (att.kind ==
                                            ComposerAttachmentKind.folder)
                                          const PolyglotFolderIcon(size: 14)
                                        else if (att.kind ==
                                            ComposerAttachmentKind.file)
                                          PolyglotFileIcon(
                                            filePath:
                                                att.path ?? att.displayName,
                                            size: 14,
                                          )
                                        else
                                          Icon(
                                            Icons.image_outlined,
                                            size: 14,
                                            color: colors.textMuted,
                                          ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            att.relativePath ?? att.displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: PolyglotTypography.uiLabel(
                                              colors.textPrimary,
                                              size: 11.5,
                                            ),
                                          ),
                                        ),
                                        MouseRegion(
                                          cursor: SystemMouseCursors.click,
                                          child: GestureDetector(
                                            onTap: () {
                                              widget.onRemove(att.id);
                                              Navigator.of(dialogContext).pop();
                                            },
                                            child: Padding(
                                              padding: const EdgeInsets.all(4),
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

/// Border-diet floating `/` slash-command popover rendered cleanly above the composer.
final class SlashCommandPopover extends StatefulWidget {
  const SlashCommandPopover({
    super.key,
    required this.commands,
    required this.selectedIndex,
    required this.providerKind,
    required this.providerName,
    required this.onSelect,
  });

  final List<AvailableCommand> commands;
  final int selectedIndex;
  final AgentProviderKind providerKind;
  final String providerName;
  final ValueChanged<AvailableCommand> onSelect;

  @override
  State<SlashCommandPopover> createState() => _SlashCommandPopoverState();
}

final class _SlashCommandPopoverState extends State<SlashCommandPopover> {
  static const double _rowHeight = 34;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureSelectedVisible());
  }

  @override
  void didUpdateWidget(covariant SlashCommandPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    final listChanged = widget.commands.length != oldWidget.commands.length;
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
    if (!mounted || widget.commands.isEmpty) return;
    if (!_scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollController.hasClients) {
          _scrollIndexIntoView(
            _scrollController,
            widget.selectedIndex.clamp(0, widget.commands.length - 1),
            _rowHeight,
          );
        }
      });
      return;
    }
    _scrollIndexIntoView(
      _scrollController,
      widget.selectedIndex.clamp(0, widget.commands.length - 1),
      _rowHeight,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.commands.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    final isDark = context.isDark;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      constraints: const BoxConstraints(maxHeight: 240, maxWidth: 520),
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.65)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.12),
            offset: const Offset(0, -6),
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
                ProviderIcon(
                  kind: widget.providerKind,
                  size: 11.5,
                  color: colors.textMuted,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'SLASH COMMANDS · ${widget.providerName.toUpperCase()}',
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
                  '↑↓ · ↵ insert · Esc',
                  style: PolyglotTypography.mono(
                    colors.textMuted.withValues(alpha: 0.8),
                    size: 10,
                  ),
                ),
              ],
            ),
          ),
          Flexible(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final available = constraints.maxWidth.isFinite
                    ? constraints.maxWidth
                    : 506.0;
                // Subtract _TonalPopoverRow horizontal padding (9 * 2) and row gaps (6 + 10).
                final innerWidth = math.max(0.0, available - 18.0);
                final usable = math.max(0.0, innerWidth - 16.0);
                final maxNameWidth = math.min(200.0, usable * 0.44);
                final maxHintWidth = math.min(180.0, usable * 0.36);

                return ListView.builder(
                  controller: _scrollController,
                  padding: EdgeInsets.zero,
                  shrinkWrap: true,
                  itemExtent: _rowHeight,
                  itemCount: widget.commands.length,
                  itemBuilder: (context, index) {
                    final cmd = widget.commands[index];
                    final active = index == widget.selectedIndex;
                    final argHint = GoalPromptFormat.slashCommandHint(
                      cmd.name,
                      advertisedHint: cmd.inputHint,
                    );
                    final hasDesc = cmd.description.trim().isNotEmpty;
                    return _TonalPopoverRow(
                      selected: active,
                      onTap: () => widget.onSelect(cmd),
                      child: Row(
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: maxNameWidth),
                            child: Text(
                              '/${cmd.name}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.mono(
                                active
                                    ? colors.accentPrimary
                                    : colors.textPrimary,
                                size: 11.5,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (argHint != null) ...[
                            const SizedBox(width: 6),
                            if (hasDesc)
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: maxHintWidth,
                                ),
                                child: _SlashArgHintPill(
                                  text: argHint,
                                  colors: colors,
                                ),
                              )
                            else
                              Flexible(
                                child: _SlashArgHintPill(
                                  text: argHint,
                                  colors: colors,
                                ),
                              ),
                          ],
                          if (hasDesc) ...[
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                cmd.description,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: PolyglotTypography.uiLabel(
                                  active
                                      ? colors.textPrimary
                                      : colors.textSecondary,
                                  size: 11.5,
                                  weight: FontWeight.w400,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Border-diet floating `@` workspace file & folder context picker using real
/// bundled MIT Catppuccin SVGs (`mocha` / `latte`).
final class WorkspaceMentionPopover extends StatefulWidget {
  const WorkspaceMentionPopover({
    super.key,
    required this.query,
    required this.items,
    required this.selectedIndex,
    required this.isLoading,
    required this.onSelect,
  });

  final String query;
  final List<WorkspaceContextItem> items;
  final int selectedIndex;
  final bool isLoading;
  final ValueChanged<WorkspaceContextItem> onSelect;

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
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureSelectedVisible());
  }

  @override
  void didUpdateWidget(covariant WorkspaceMentionPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    final listChanged =
        widget.items.length != oldWidget.items.length ||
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
    if (!mounted || widget.items.isEmpty) return;
    if (!_scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollController.hasClients) {
          _scrollIndexIntoView(
            _scrollController,
            widget.selectedIndex.clamp(0, widget.items.length - 1),
            _rowHeight,
          );
        }
      });
      return;
    }
    _scrollIndexIntoView(
      _scrollController,
      widget.selectedIndex.clamp(0, widget.items.length - 1),
      _rowHeight,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      constraints: const BoxConstraints(maxHeight: 248, maxWidth: 540),
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.65)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.12),
            offset: const Offset(0, -6),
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
                    widget.query.isEmpty
                        ? 'ADD WORKSPACE CONTEXT'
                        : 'ADD WORKSPACE CONTEXT · @${widget.query}',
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
                      : '${widget.items.length} ${widget.items.length == 1 ? 'match' : 'matches'}',
                  style: PolyglotTypography.mono(
                    colors.textMuted.withValues(alpha: 0.8),
                    size: 10,
                  ),
                ),
              ],
            ),
          ),
          if (widget.items.isEmpty && !widget.isLoading)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Text(
                'No matching workspace files or folders.',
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
                itemCount: widget.items.length,
                itemBuilder: (context, index) {
                  final item = widget.items[index];
                  final active = index == widget.selectedIndex;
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
                        Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12,
                            weight: active ? FontWeight.w600 : FontWeight.w500,
                          ),
                        ),
                        if (item.parentDir.isNotEmpty) ...[
                          const SizedBox(width: 7),
                          Expanded(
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
                        ] else
                          const Spacer(),
                        if (item.isDirectory)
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
                          )
                        else if (item.metaLabel.isNotEmpty)
                          Text(
                            item.metaLabel,
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 10,
                            ),
                          ),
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
  });

  final Widget child;
  final VoidCallback onTap;
  final bool selected;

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
            color: widget.selected || _hovered
                ? colors.bgHover
                : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
