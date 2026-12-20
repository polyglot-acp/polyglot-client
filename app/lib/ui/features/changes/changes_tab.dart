import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../infra/desktop_window.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../session/transcript_models.dart';
import '../../design/file_icon_theme.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';

/// Files touched during the active session displayed with MIT Catppuccin
/// file-type icons on calm borderless tonal rows (with Reveal / Open / Review).
final class ChangesTab extends StatelessWidget {
  const ChangesTab({
    super.key,
    required this.changes,
    required this.workspacePath,
    required this.onInspectDiff,
    this.onPreviewFile,
    this.settings,
  });

  final List<SessionFileChange> changes;
  final String? workspacePath;
  final ValueChanged<String> onInspectDiff;
  final ValueChanged<String>? onPreviewFile;
  final AppSettings? settings;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    if (changes.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(PolyglotIcons.changes, size: 22, color: colors.textMuted),
              const SizedBox(height: 10),
              Text(
                context.l10n.changesEmptyTitle,
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 12.5,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                context.l10n.changesEmptySubtitle,
                textAlign: TextAlign.center,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 16),
      itemCount: changes.length,
      separatorBuilder: (_, _) => const SizedBox(height: 4),
      itemBuilder: (context, index) {
        final change = changes[index];
        return _FileChangeRow(
          key: ValueKey<String>(canonicalFileKey(change.path)),
          change: change,
          workspacePath: workspacePath,
          settings: settings,
          onInspectDiff: onInspectDiff,
          onPreviewFile: onPreviewFile,
        );
      },
    );
  }
}

final class _FileChangeRow extends StatefulWidget {
  const _FileChangeRow({
    super.key,
    required this.change,
    required this.workspacePath,
    required this.onInspectDiff,
    this.onPreviewFile,
    this.settings,
  });

  final SessionFileChange change;
  final String? workspacePath;
  final ValueChanged<String> onInspectDiff;
  final ValueChanged<String>? onPreviewFile;
  final AppSettings? settings;

  @override
  State<_FileChangeRow> createState() => _FileChangeRowState();
}

final class _FileChangeRowState extends State<_FileChangeRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final change = widget.change;
    final isDeleted = change.isDeleted;
    final normalizedDisplayPath = change.displayPath.replaceAll(r'\', '/');
    final dir = p.posix.dirname(normalizedDisplayPath);
    final showDir = dir.isNotEmpty && dir != '.';
    final canOpenDiff = change.hasDiff && change.latestToolCallId != null;
    final canTap = canOpenDiff || widget.onPreviewFile != null;
    final rowRadius = BorderRadius.circular(8);

    return MouseRegion(
      cursor: canTap ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: canOpenDiff
            ? () => widget.onInspectDiff(change.latestToolCallId!)
            : (widget.onPreviewFile != null
                  ? () => widget.onPreviewFile!(change.path)
                  : null),
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: _hovered ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.bgElevated.withValues(alpha: 0.85),
                    borderRadius: rowRadius,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 9, 8, 9),
              child: Row(
                children: [
                  Opacity(
                    opacity: isDeleted ? 0.55 : 1.0,
                    child: PolyglotFileIcon(filePath: change.path, size: 16),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                change.fileName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: isDeleted
                                    ? PolyglotTypography.uiLabel(
                                        colors.textMuted,
                                        size: 12.5,
                                      ).copyWith(
                                        decoration: TextDecoration.lineThrough,
                                        decorationColor: colors.textMuted,
                                      )
                                    : PolyglotTypography.uiLabel(
                                        colors.textPrimary,
                                        size: 12.5,
                                      ),
                              ),
                            ),
                            if (isDeleted) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: colors.statusDanger.withValues(
                                    alpha: isDark ? 0.16 : 0.11,
                                  ),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  context.l10n.changesDeletedBadge,
                                  style: PolyglotTypography.monoBadge(
                                    colors.statusDanger,
                                    size: 9.5,
                                  ),
                                ),
                              ),
                            ],
                            if (!isDeleted &&
                                (change.addedLines > 0 ||
                                    change.removedLines > 0)) ...[
                              const SizedBox(width: 6),
                              if (change.addedLines > 0)
                                Text(
                                  '+${change.addedLines}',
                                  style: PolyglotTypography.monoBadge(
                                    colors.statusOk,
                                    size: 10.5,
                                  ),
                                ),
                              if (change.addedLines > 0 &&
                                  change.removedLines > 0)
                                const SizedBox(width: 4),
                              if (change.removedLines > 0)
                                Text(
                                  '-${change.removedLines}',
                                  style: PolyglotTypography.monoBadge(
                                    colors.statusDanger,
                                    size: 10.5,
                                  ),
                                ),
                            ] else if (isDeleted &&
                                change.removedLines > 0) ...[
                              const SizedBox(width: 5),
                              Text(
                                '-${change.removedLines}',
                                style: PolyglotTypography.monoBadge(
                                  colors.statusDanger.withValues(alpha: 0.85),
                                  size: 10,
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (showDir) ...[
                          const SizedBox(height: 1.5),
                          Text(
                            dir,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.monoBadge(
                              colors.textMuted,
                              size: 10,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  AnimatedOpacity(
                    opacity: _hovered ? 1.0 : 0.45,
                    duration: PolyglotMotion.fast(context),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isDeleted) ...[
                          if (canOpenDiff)
                            PolyglotIconButton(
                              icon: PolyglotIcons.diff,
                              tooltip: 'Inspect deleted diff in Review',
                              size: 13.5,
                              padding: const EdgeInsets.all(4),
                              onPressed: () =>
                                  widget.onInspectDiff(change.latestToolCallId!),
                            )
                          else if (widget.onPreviewFile != null)
                            PolyglotIconButton(
                              icon: PolyglotIcons.file,
                              tooltip: 'Open in Review',
                              size: 13.5,
                              padding: const EdgeInsets.all(4),
                              onPressed: () =>
                                  widget.onPreviewFile!(change.path),
                            ),
                        ] else ...[
                          if (widget.onPreviewFile != null)
                            PolyglotIconButton(
                              icon: PolyglotIcons.file,
                              tooltip: 'Open in Review & Preview',
                              size: 13.5,
                              padding: const EdgeInsets.all(4),
                              onPressed: () =>
                                  widget.onPreviewFile!(change.path),
                            ),
                          PolyglotIconButton(
                            icon: PolyglotIcons.folderOpen,
                            tooltip: 'Reveal in folder',
                            size: 13.5,
                            padding: const EdgeInsets.all(4),
                            onPressed: () => DesktopWindow.revealInFileManager(
                              change.path,
                              workspacePath: widget.workspacePath,
                            ),
                          ),
                          PolyglotIconButton(
                            icon: PolyglotIcons.openInNew,
                            tooltip:
                                'Open in ${widget.settings?.externalEditorLabel ?? 'editor'}',
                            size: 13.5,
                            padding: const EdgeInsets.all(4),
                            onPressed: () => DesktopWindow.openInExternalEditor(
                              change.path,
                              workspacePath: widget.workspacePath,
                              editorCommandTemplate: widget
                                  .settings
                                  ?.effectiveExternalEditorCommand,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
