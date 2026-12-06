import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/diagnostics_bundle.dart';
import '../../../infra/log_buffer.dart';
import '../../../l10n/l10n.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';

enum _LogFilter { all, acp, stderr }

/// Log tab displaying live ACP protocol frames and agent stderr output.
final class LogTab extends StatefulWidget {
  const LogTab({
    super.key,
    required this.logBuffer,
    this.showHeader = true,
    this.buildDiagnosticsBundle,
  });

  final LogBuffer logBuffer;
  final bool showHeader;
  final String Function()? buildDiagnosticsBundle;

  @override
  State<LogTab> createState() => _LogTabState();
}

final class _LogTabState extends State<LogTab> {
  final ScrollController _scrollController = ScrollController();
  _LogFilter _filter = _LogFilter.all;
  bool _copied = false;
  bool _pinnedToBottom = true;
  bool _scrollScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.logBuffer.addListener(_onLogAdded);
  }

  @override
  void didUpdateWidget(covariant LogTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.logBuffer != widget.logBuffer) {
      oldWidget.logBuffer.removeListener(_onLogAdded);
      widget.logBuffer.addListener(_onLogAdded);
    }
  }

  @override
  void dispose() {
    widget.logBuffer.removeListener(_onLogAdded);
    _scrollController.dispose();
    super.dispose();
  }

  void _onLogAdded() {
    if (!_pinnedToBottom || _scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !_scrollController.hasClients || !_pinnedToBottom) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    });
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification ||
        notification is ScrollEndNotification) {
      final metrics = notification.metrics;
      _pinnedToBottom = (metrics.maxScrollExtent - metrics.pixels) <= 40;
    }
    return false;
  }

  Future<void> _copyDiagnostics() async {
    final text =
        widget.buildDiagnosticsBundle?.call() ??
        DiagnosticsRedactor.redact(widget.logBuffer.formatDiagnostics());
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    if (mounted) setState(() => _copied = false);
  }

  List<LogEntry> _applyFilter(List<LogEntry> all) => switch (_filter) {
    _LogFilter.all => all,
    _LogFilter.acp =>
      all
          .where(
            (e) => e.source == LogSource.acpIn || e.source == LogSource.acpOut,
          )
          .toList(growable: false),
    _LogFilter.stderr =>
      all
          .where(
            (e) => e.source == LogSource.stderr || e.source == LogSource.app,
          )
          .toList(growable: false),
  };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showHeader) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
            child: SizedBox(
              height: 28,
              child: Row(
                children: [
                  Icon(
                    PolyglotIcons.terminal,
                    size: 15,
                    color: colors.accentPrimary,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    context.l10n.tabLog,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: colors.bgHover,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      'ACP · stderr',
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
                  const Spacer(),
                  PolyglotIconButton(
                    icon: _copied ? PolyglotIcons.check : PolyglotIcons.copy,
                    tooltip: _copied
                        ? context.l10n.logCopiedDiagnostics
                        : context.l10n.logCopyDiagnostics,
                    size: 14,
                    color: _copied ? colors.statusOk : null,
                    onPressed: _copyDiagnostics,
                  ),
                  const SizedBox(width: 2),
                  PolyglotIconButton(
                    icon: PolyglotIcons.clear,
                    tooltip: context.l10n.logClearLogs,
                    size: 15,
                    onPressed: widget.logBuffer.clear,
                  ),
                ],
              ),
            ),
          ),
          Divider(height: 1, thickness: 1, color: colors.borderSubtle),
        ],
        Padding(
          padding: EdgeInsets.fromLTRB(12, 8, widget.showHeader ? 12 : 6, 8),
          child: Row(
            children: [
              for (final (filter, label) in [
                (_LogFilter.all, context.l10n.logFilterAll),
                (_LogFilter.acp, 'ACP'),
                (_LogFilter.stderr, 'stderr'),
              ]) ...[
                _FilterPill(
                  label: label,
                  active: _filter == filter,
                  onTap: () => setState(() => _filter = filter),
                ),
                const SizedBox(width: 6),
              ],
              if (!widget.showHeader) ...[
                const Spacer(),
                PolyglotIconButton(
                  icon: _copied ? PolyglotIcons.check : PolyglotIcons.copy,
                  tooltip: _copied
                      ? context.l10n.logCopiedDiagnostics
                      : context.l10n.logCopyDiagnostics,
                  size: 14,
                  padding: const EdgeInsets.all(4),
                  color: _copied ? colors.statusOk : null,
                  onPressed: _copyDiagnostics,
                ),
                const SizedBox(width: 2),
                PolyglotIconButton(
                  icon: PolyglotIcons.clear,
                  tooltip: context.l10n.logClearLogs,
                  size: 15,
                  padding: const EdgeInsets.all(4),
                  onPressed: widget.logBuffer.clear,
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: widget.logBuffer,
            builder: (context, _) {
              final items = _applyFilter(widget.logBuffer.entries);
              if (items.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      context.l10n.logEmptySubtitle,
                      textAlign: TextAlign.center,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 12,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
                );
              }
              return NotificationListener<ScrollNotification>(
                onNotification: _onScrollNotification,
                child: ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  itemCount: items.length,
                  itemBuilder: (context, index) => _LogRow(entry: items[index]),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

final class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return PolyglotChip(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      borderRadius: 6,
      backgroundColor: active ? colors.bgAccentSubtle : colors.bgHover,
      child: Text(
        label,
        style: PolyglotTypography.uiLabel(
          active ? colors.accentPrimary : colors.textSecondary,
          size: 11,
        ),
      ),
    );
  }
}

final class _LogRow extends StatefulWidget {
  const _LogRow({required this.entry});

  final LogEntry entry;

  @override
  State<_LogRow> createState() => _LogRowState();
}

final class _LogRowState extends State<_LogRow> {
  bool _expanded = false;

  bool get _isLong =>
      widget.entry.message.length > 140 ||
      '\n'.allMatches(widget.entry.message).length >= 3;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final entry = widget.entry;
    final (tag, tagColor) = switch (entry.source) {
      LogSource.app => ('APP', colors.statusOk),
      LogSource.acpOut => ('ACP>>>', colors.accentPrimary),
      LogSource.acpIn => ('ACP<<<', colors.accentSecondary),
      LogSource.stderr => ('STDERR', colors.statusDanger),
    };
    final ts = entry.timestamp;
    final time =
        '${ts.hour.toString().padLeft(2, '0')}:'
        '${ts.minute.toString().padLeft(2, '0')}:'
        '${ts.second.toString().padLeft(2, '0')}';

    return Container(
      margin: const EdgeInsets.only(bottom: 7),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '$time  [$tag]',
                  style: PolyglotTypography.monoBadge(
                    tagColor,
                    size: 10.5,
                  ),
                ),
              ),
              if (_isLong)
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _expanded = !_expanded),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        _expanded ? 'Less' : 'Expand',
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 10.5,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          if (_isLong && !_expanded)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _expanded = true),
                child: Text(
                  entry.message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.mono(
                    colors.textSecondary,
                    size: 11,
                  ),
                ),
              ),
            )
          else
            SelectableText(
              entry.message,
              style: PolyglotTypography.mono(colors.textSecondary, size: 11),
            ),
        ],
      ),
    );
  }
}
