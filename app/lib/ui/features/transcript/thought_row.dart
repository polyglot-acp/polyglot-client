import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../infra/desktop_window.dart';
import '../../../infra/file_preview_loader.dart';
import '../../../l10n/l10n.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import 'markdown_view.dart';
import 'widgets/remote_catalog_detail_widgets.dart';

/// Shared Aerospace collapsible reasoning row featuring [CelestialStarMark],
/// Kapton-gold left rail, live duration ticker, Markdown body, and smooth
/// [AnimatedSize] reveal across the mainline transcript, inline side-branch
/// cards, and Turn Graph Branch Inspector (ADR 0007 v2 `#13`).
final class PolyglotThoughtRow extends StatefulWidget {
  const PolyglotThoughtRow({
    super.key,
    required this.entry,
    this.initialExpanded = false,
    this.onExpandedChanged,
    this.compact = false,
    this.toggleKey,
    this.workspacePath,
    this.onOpenFileLink,
    this.onOpenImage,
    this.remoteFileLoader,
    this.remoteCatalog,
  });

  final ThoughtEntry entry;
  final bool initialExpanded;
  final ValueChanged<bool>? onExpandedChanged;
  final bool compact;
  final Key? toggleKey;
  final String? workspacePath;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final ValueChanged<String>? onOpenImage;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final RemoteCatalogEntryBinding? remoteCatalog;

  @override
  State<PolyglotThoughtRow> createState() => _PolyglotThoughtRowState();
}

final class _PolyglotThoughtRowState extends State<PolyglotThoughtRow> {
  late bool _expanded;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initialExpanded;
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant PolyglotThoughtRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.id != widget.entry.id ||
        oldWidget.initialExpanded != widget.initialExpanded) {
      _expanded = widget.initialExpanded;
    }
    if (oldWidget.entry.isCompleted != widget.entry.isCompleted) {
      _syncTicker();
    }
  }

  void _toggleExpanded() {
    final next = !_expanded;
    setState(() => _expanded = next);
    widget.onExpandedChanged?.call(next);
  }

  void _syncTicker() {
    if (!widget.entry.isCompleted) {
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final duration = widget.entry.durationAt(DateTime.now());
    final seconds = duration.inSeconds.clamp(1, 9999);
    final label = widget.entry.isCompleted
        ? l10n.transcriptThoughtFor(seconds)
        : l10n.transcriptThinkingSeconds(seconds);
    final headerFontSize = widget.compact ? 11.5 : 12.5;
    final bodyFontSize = widget.compact ? 11.5 : 12.5;
    final starSize = widget.compact ? 11.0 : 12.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SelectionContainer.disabled(
          child: Align(
            alignment: Alignment.centerLeft,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: widget.toggleKey,
                behavior: HitTestBehavior.opaque,
                onTap: _toggleExpanded,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CelestialStarMark(
                        color: colors.accentSecondary,
                        size: starSize,
                      ),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.accentSecondary,
                            size: headerFontSize,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      AnimatedRotation(
                        turns: _expanded ? 0.25 : 0.0,
                        duration: PolyglotMotion.fast(context),
                        curve: PolyglotMotion.easeOut,
                        child: Icon(
                          PolyglotIcons.chevronRight,
                          size: widget.compact ? 13 : 14,
                          color: colors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: PolyglotMotion.normal(context),
          curve: PolyglotMotion.easeOut,
          alignment: Alignment.topLeft,
          child: _expanded
              ? Container(
                  width: double.infinity,
                  margin: EdgeInsets.only(
                    top: widget.compact ? 5 : 8,
                    left: 5.25,
                  ),
                  padding: EdgeInsets.only(
                    left: widget.compact ? 10.5 : 12.25,
                    top: 2,
                    bottom: 2,
                  ),
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(
                        color: colors.accentSecondary.withValues(alpha: 0.55),
                        width: 1.5,
                      ),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.remoteCatalog != null)
                        RemoteCatalogDetailStatusBlock(
                          binding: widget.remoteCatalog!,
                          hasLoadedBody: widget.entry.text.trim().isNotEmpty,
                        ),
                      if (widget.entry.text.trim().isNotEmpty ||
                          widget.remoteCatalog == null)
                        PolyglotMarkdownView(
                          data: widget.entry.text.trim(),
                          isStreaming: !widget.entry.isCompleted,
                          selectable: true,
                          workspacePath: widget.workspacePath,
                          onOpenFileLink: widget.onOpenFileLink,
                          onOpenImage: widget.onOpenImage,
                          remoteFileLoader: widget.remoteFileLoader,
                          baseTextStyle: PolyglotTypography.body(
                            colors.textMuted,
                            size: bodyFontSize,
                          ),
                        ),
                    ],
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}
