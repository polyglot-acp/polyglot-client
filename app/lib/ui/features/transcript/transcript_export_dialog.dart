import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../session/transcript_exporter.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';

/// Clean modal dialog for exporting the active conversation as GitHub-Flavored
/// Markdown (`.md` save dialog or 1-click Copy) with configurable `<details>`
/// toggles for thoughts, tool calls/diffs, and per-turn token metrics.
final class TranscriptExportDialog extends StatefulWidget {
  const TranscriptExportDialog({
    super.key,
    required this.snapshot,
    this.resolveAgentName,
  });

  final SessionSnapshot snapshot;
  final String Function(String agentId)? resolveAgentName;

  static Future<void> show(
    BuildContext context, {
    required SessionSnapshot snapshot,
    String Function(String agentId)? resolveAgentName,
  }) => showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.45),
    builder: (_) => TranscriptExportDialog(
      snapshot: snapshot,
      resolveAgentName: resolveAgentName,
    ),
  );

  @override
  State<TranscriptExportDialog> createState() => _TranscriptExportDialogState();
}

final class _TranscriptExportDialogState extends State<TranscriptExportDialog> {
  TranscriptExportOptions _options = const TranscriptExportOptions();
  bool _copied = false;
  String? _savedPath;
  String? _saveError;

  String _renderMarkdown() => TranscriptExporter.toMarkdown(
    widget.snapshot,
    options: _options,
    resolveAgentName: widget.resolveAgentName,
  );

  Future<void> _copyMarkdown() async {
    final md = _renderMarkdown();
    await Clipboard.setData(ClipboardData(text: md));
    if (!mounted) return;
    setState(() {
      _copied = true;
      _saveError = null;
    });
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    if (mounted) setState(() => _copied = false);
  }

  Future<void> _saveToFile() async {
    final md = _renderMarkdown();
    final suggested = TranscriptExporter.suggestedFileName(widget.snapshot);
    try {
      final location = await getSaveLocation(
        suggestedName: suggested,
        acceptedTypeGroups: const <XTypeGroup>[
          XTypeGroup(label: 'Markdown', extensions: <String>['md']),
        ],
      );
      if (location == null || !mounted) return;
      await File(location.path).writeAsString(md);
      if (!mounted) return;
      setState(() {
        _savedPath = location.path;
        _saveError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _saveError = 'Save failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final markdown = _renderMarkdown();
    final sizeKb = (markdown.length / 1024.0).toStringAsFixed(1);
    final lines = markdown.split('\n');
    final previewText = lines.length > 48
        ? '${lines.take(48).join('\n')}\n… (${lines.length - 48} more lines)'
        : markdown;

    return Dialog(
      backgroundColor: colors.bgElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.borderSubtle.withValues(alpha: 0.8)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620, maxHeight: 560),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 12),
              child: Row(
                children: [
                  Icon(
                    Icons.ios_share_rounded,
                    size: 16,
                    color: colors.accentPrimary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Export Transcript as Markdown',
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 13.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          '${widget.snapshot.displayTitle} · ${widget.snapshot.entries.length} entries · $sizeKb KB',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.mono(
                            colors.textMuted,
                            size: 10.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  PolyglotIconButton(
                    icon: PolyglotIcons.close,
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Divider(height: 1, thickness: 1, color: colors.borderSubtle),

            // Toggle options
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 10),
              child: Wrap(
                spacing: 14,
                runSpacing: 8,
                children: [
                  _ExportOptionChip(
                    label: 'Thoughts (<details>)',
                    selected: _options.includeThoughts,
                    onTap: () => setState(
                      () => _options = _options.copyWith(
                        includeThoughts: !_options.includeThoughts,
                      ),
                    ),
                  ),
                  _ExportOptionChip(
                    label: 'Tool calls & diffs (<details>)',
                    selected: _options.includeToolCallsAndDiffs,
                    onTap: () => setState(
                      () => _options = _options.copyWith(
                        includeToolCallsAndDiffs:
                            !_options.includeToolCallsAndDiffs,
                      ),
                    ),
                  ),
                  _ExportOptionChip(
                    label: 'Turn token stats',
                    selected: _options.includeTurnMetrics,
                    onTap: () => setState(
                      () => _options = _options.copyWith(
                        includeTurnMetrics: !_options.includeTurnMetrics,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Preview area
            Flexible(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                child: Container(
                  decoration: BoxDecoration(
                    color: colors.bgSubtle,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: colors.borderSubtle.withValues(alpha: 0.65),
                    ),
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: SelectableText(
                      previewText,
                      style: PolyglotTypography.mono(
                        colors.textSecondary,
                        size: 11,
                        height: 1.45,
                      ),
                    ),
                  ),
                ),
              ),
            ),

            if (_savedPath != null || _saveError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                child: Text(
                  _saveError ?? 'Saved to $_savedPath',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.mono(
                    _saveError != null ? colors.statusDanger : colors.statusOk,
                    size: 11,
                  ),
                ),
              ),

            Divider(height: 1, thickness: 1, color: colors.borderSubtle),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
              child: Row(
                children: [
                  const Spacer(),
                  _DialogActionButton(
                    icon: _copied ? PolyglotIcons.check : PolyglotIcons.copy,
                    label: _copied ? 'Copied' : 'Copy Markdown',
                    onTap: _copyMarkdown,
                  ),
                  const SizedBox(width: 8),
                  _DialogActionButton(
                    icon: Icons.save_alt_rounded,
                    label: 'Save .md…',
                    primary: true,
                    onTap: _saveToFile,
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

final class _ExportOptionChip extends StatelessWidget {
  const _ExportOptionChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: selected
                ? colors.bgAccentSubtle.withValues(alpha: 0.75)
                : colors.bgSubtle,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: selected
                  ? colors.accentPrimary.withValues(alpha: 0.45)
                  : colors.borderSubtle.withValues(alpha: 0.8),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                selected
                    ? Icons.check_box_rounded
                    : Icons.check_box_outline_blank_rounded,
                size: 14,
                color: selected ? colors.accentPrimary : colors.textMuted,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: PolyglotTypography.uiLabel(
                  selected ? colors.textPrimary : colors.textSecondary,
                  size: 11.5,
                  weight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _DialogActionButton extends StatelessWidget {
  const _DialogActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: primary ? colors.accentPrimary : colors.bgSubtle,
            borderRadius: BorderRadius.circular(8),
            border: primary
                ? null
                : Border.all(color: colors.borderSubtle.withValues(alpha: 0.85)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: primary ? colors.accentOnPrimary : colors.textPrimary,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: PolyglotTypography.uiLabel(
                  primary ? colors.accentOnPrimary : colors.textPrimary,
                  size: 12,
                  weight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
