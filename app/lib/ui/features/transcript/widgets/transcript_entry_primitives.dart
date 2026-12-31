import 'dart:async';

import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../infra/desktop_window.dart';
import '../../../../infra/file_preview_loader.dart';
import '../../../../l10n/l10n.dart';
import '../../../../services/command_registry.dart';
import '../../../../session/goal_format.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/glow_layer.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../../design/primitives.dart';
import '../../../design/provider_icon.dart';
import '../../../design/web_chip_presets.dart';
import '../../markdown/markdown_perf_cache.dart';
import '../../preview/image_lightbox_dialog.dart';
import '../markdown_view.dart';

/// Sealed display-row projection consumed by `TranscriptView`'s sliver lists.
///
/// Origin: ADR 0010 (Phase 2a) — groups consecutive landed branch replies with
/// a shared `mergeGroupId` into a single [MergedGroupDisplayRow] while keeping
/// regular transcript entries as [SingleEntryDisplayRow].
sealed class TranscriptDisplayRow {
  const TranscriptDisplayRow();

  /// Stable key identifier for this visual row (entry ID or `merge:<group>`).
  String get primaryId;

  /// Index in `activeMainlineEntries` of the first entry represented by this row.
  int get firstEntryIndex;

  /// All underlying transcript entry IDs contained in this display row.
  Iterable<String> get entryIds;

  /// Whether this row renders the transcript entry with [id].
  bool containsEntryId(String id);
}

/// Display row wrapping a single mainline [TranscriptEntry].
final class SingleEntryDisplayRow extends TranscriptDisplayRow {
  const SingleEntryDisplayRow({required this.entry, required this.entryIndex});

  /// Underlying transcript entry rendered by this row.
  final TranscriptEntry entry;

  /// Zero-based index of [entry] in `activeMainlineEntries`.
  final int entryIndex;

  @override
  String get primaryId => entry.id;

  @override
  int get firstEntryIndex => entryIndex;

  @override
  Iterable<String> get entryIds => <String>[entry.id];

  @override
  bool containsEntryId(String id) => entry.id == id;
}

/// Display row grouping consecutive landed branch [AssistantMessageEntry] items
/// that share the same [mergeGroupId] for side-by-side or stacked comparison.
final class MergedGroupDisplayRow extends TranscriptDisplayRow {
  const MergedGroupDisplayRow({
    required this.mergeGroupId,
    required this.messages,
    required this.firstEntryIndex,
  });

  /// Shared merge-group identifier across [messages].
  final String mergeGroupId;

  /// Consecutive assistant messages belonging to [mergeGroupId].
  final List<AssistantMessageEntry> messages;
  @override
  final int firstEntryIndex;

  @override
  String get primaryId => 'merge:$mergeGroupId';

  @override
  Iterable<String> get entryIds => messages.map((m) => m.id);

  @override
  bool containsEntryId(String id) => messages.any((m) => m.id == id);
}

/// Display row collapsing all contiguous entries of a host-initiated
/// maintenance turn (`ADR 0019`, `presentation == pill`) into one expandable
/// capsule grouped by [hostTurnId].
final class HostTurnGroupDisplayRow extends TranscriptDisplayRow {
  const HostTurnGroupDisplayRow({
    required this.hostTurnId,
    required this.turnMeta,
    required this.entries,
    required this.firstEntryIndex,
  });

  /// Stable grouping key (`HostTurnMeta.hostTurnId` or head entry ID).
  final String hostTurnId;

  /// Resolved host turn metadata supplying collapsed pill label/icon/token.
  final HostTurnMeta turnMeta;

  /// Ordered entries belonging to this host turn (`UserPrompt`, `Thought`,
  /// `ToolCall`, `AssistantMessage`).
  final List<TranscriptEntry> entries;

  @override
  final int firstEntryIndex;

  @override
  String get primaryId => 'host:$hostTurnId';

  @override
  Iterable<String> get entryIds => entries.map((e) => e.id);

  @override
  bool containsEntryId(String id) => entries.any((e) => e.id == id);
}

/// Subtle one-shot entrance fade + 4px glide for newly appended transcript rows.
final class EntryReveal extends StatefulWidget {
  const EntryReveal({super.key, required this.child, this.onDisposed});
  final Widget child;
  final VoidCallback? onDisposed;

  @override
  State<EntryReveal> createState() => _EntryRevealState();
}

final class _EntryRevealState extends State<EntryReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 140),
    );
    final curved = CurvedAnimation(
      parent: _controller,
      curve: PolyglotMotion.easeOut,
    );
    _opacity = curved;
    _slide = Tween<Offset>(
      begin: const Offset(0, 4),
      end: Offset.zero,
    ).animate(curved);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      if (MediaQuery.disableAnimationsOf(context)) {
        _controller.value = 1.0;
      } else {
        unawaited(_controller.forward());
      }
    }
  }

  @override
  void dispose() {
    widget.onDisposed?.call();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, child) => Opacity(
      opacity: _opacity.value,
      child: Transform.translate(offset: _slide.value, child: child),
    ),
    child: widget.child,
  );
}

String resolveTranscriptImageTargetPath(String urlOrPath, String workspacePath) {
  final trimmed = urlOrPath.trim();
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('data:')) {
    return trimmed;
  }
  return DesktopWindow.resolveLocalPath(trimmed, workspacePath: workspacePath);
}

void openTranscriptImageTarget(
  String urlOrPath, {
  required String workspacePath,
  required ValueChanged<FileLinkTarget>? onOpenFileLink,
  required void Function(List<LightboxImageItem> items, {int initialIndex})?
  onOpenImageLightbox,
}) {
  final targetPath = resolveTranscriptImageTargetPath(urlOrPath, workspacePath);
  if (onOpenFileLink != null) {
    onOpenFileLink(FileLinkTarget(path: targetPath));
    return;
  }
  final lower = targetPath.toLowerCase();
  final isRemoteOrData =
      lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('data:');
  onOpenImageLightbox?.call([
    LightboxImageItem(
      displayName: lower.startsWith('data:')
          ? 'image'
          : targetPath.split(RegExp(r'[/\\]')).last,
      path: isRemoteOrData ? null : targetPath,
      url: isRemoteOrData ? targetPath : null,
    ),
  ], initialIndex: 0);
}

String formatTranscriptClockTime(DateTime timestamp) {
  final local = timestamp.toLocal();
  final h = local.hour.toString().padLeft(2, '0');
  final m = local.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

final class MemoizedMarkdownBody extends StatefulWidget {
  const MemoizedMarkdownBody({
    super.key,
    required this.data,
    required this.isStreaming,
    required this.workspacePath,
    this.onOpenFileLink,
    this.onOpenImage,
    this.remoteFileLoader,
    this.onQuoteSelection,
    this.onSelectionTextChanged,
  });

  final String data;
  final bool isStreaming;
  final String workspacePath;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final ValueChanged<String>? onOpenImage;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final ValueChanged<String>? onQuoteSelection;
  final ValueChanged<String>? onSelectionTextChanged;

  @override
  State<MemoizedMarkdownBody> createState() => _MemoizedMarkdownBodyState();
}

final class _MemoizedMarkdownBodyState extends State<MemoizedMarkdownBody> {
  static const int _backgroundPrewarmThresholdChars = 4096;

  Widget? _cachedChild;
  String? _cachedData;
  String? _cachedWorkspacePath;
  bool? _cachedIsDark;
  int? _cachedAccentArgb;
  int? _cachedTextPrimaryArgb;
  TextScaler? _cachedTextScaler;
  bool? _cachedWindowFocused;
  bool? _cachedGlowEnabled;
  String? _cachedFileIconThemeId;
  int? _cachedWebChipRevision;
  late bool _everStreamed;

  @override
  void initState() {
    super.initState();
    _everStreamed = widget.isStreaming;
  }

  @override
  void didUpdateWidget(covariant MemoizedMarkdownBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isStreaming) {
      _everStreamed = true;
      return;
    }
    // Keep the already-mounted segment-cached GptMarkdown tree alive on turn
    // completion (zero teardown/relayout of settled blocks!) while silently
    // prewarming the finalized AST in a background isolate for future
    // scroll-back recycling.
    if (oldWidget.isStreaming &&
        !widget.isStreaming &&
        widget.data.length >= _backgroundPrewarmThresholdChars &&
        MarkdownDocumentCache.shared.peek(widget.data) == null) {
      unawaited(
        MarkdownDocumentCache.shared
            .prewarmAsync(widget.data)
            .catchError(
              (_, _) => const CachedMarkdownDocument(
                sanitized: '',
                segments: <CachedMarkdownSegment>[],
              ),
            ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isStreaming) {
      _cachedChild = null;
      return PolyglotMarkdownView(
        data: widget.data,
        isStreaming: true,
        preferIncrementalView: true,
        selectable: true,
        suppressSelectionPill: true,
        workspacePath: widget.workspacePath,
        onOpenFileLink: widget.onOpenFileLink,
        onOpenImage: widget.onOpenImage,
        remoteFileLoader: widget.remoteFileLoader,
        onQuoteSelection: widget.onQuoteSelection,
        onSelectionTextChanged: widget.onSelectionTextChanged,
      );
    }

    final colors = context.colors;
    final isDark = context.isDark;
    final accentArgb = colors.accentPrimary.toARGB32();
    final textPrimaryArgb = colors.textPrimary.toARGB32();
    final textScaler = MediaQuery.textScalerOf(context);
    final windowScope = PolyglotWindowScope.maybeOf(context);
    final windowFocused = windowScope?.isWindowFocused ?? true;
    final glowEnabled = windowScope?.glowEnabled ?? true;
    final fileIconThemeId = windowScope?.fileIconThemeId ?? 'catppuccin';
    final webChipRevision = WebChipRegistryScope.of(context).revision;

    final existing = _cachedChild;
    if (existing != null &&
        _cachedData == widget.data &&
        _cachedWorkspacePath == widget.workspacePath &&
        _cachedIsDark == isDark &&
        _cachedAccentArgb == accentArgb &&
        _cachedTextPrimaryArgb == textPrimaryArgb &&
        _cachedTextScaler == textScaler &&
        _cachedWindowFocused == windowFocused &&
        _cachedGlowEnabled == glowEnabled &&
        _cachedFileIconThemeId == fileIconThemeId &&
        _cachedWebChipRevision == webChipRevision) {
      return existing;
    }

    _cachedData = widget.data;
    _cachedWorkspacePath = widget.workspacePath;
    _cachedIsDark = isDark;
    _cachedAccentArgb = accentArgb;
    _cachedTextPrimaryArgb = textPrimaryArgb;
    _cachedTextScaler = textScaler;
    _cachedWindowFocused = windowFocused;
    _cachedGlowEnabled = glowEnabled;
    _cachedFileIconThemeId = fileIconThemeId;
    _cachedWebChipRevision = webChipRevision;

    return _cachedChild = PolyglotMarkdownView(
      data: widget.data,
      isStreaming: false,
      preferIncrementalView: _everStreamed,
      selectable: true,
      workspacePath: widget.workspacePath,
      onOpenFileLink: widget.onOpenFileLink,
      onOpenImage: widget.onOpenImage,
      remoteFileLoader: widget.remoteFileLoader,
      onQuoteSelection: widget.onQuoteSelection,
      onSelectionTextChanged: widget.onSelectionTextChanged,
    );
  }
}


final class ProviderHandoffDivider extends StatelessWidget {
  const ProviderHandoffDivider({super.key, required this.entry});

  final ProviderHandoffEntry entry;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SelectionContainer.disabled(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: colors.statusOkSubtle.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(
              Icons.subdirectory_arrow_right_rounded,
              size: 13.5,
              color: colors.statusOk,
            ),
            const SizedBox(width: 5),
            Text(
              context.l10n.transcriptSwitchedProvider,
              style: PolyglotTypography.mono(
                colors.statusOk,
                size: 11,
                weight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 8),
            ProviderIcon.forAgentId(entry.toAgentId, size: 12.5, branded: true),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                [
                  entry.toAgentName,
                  if (entry.toModelLabel != null &&
                      entry.toModelLabel!.isNotEmpty)
                    entry.toModelLabel!,
                  if (entry.summaryNote != null &&
                      entry.summaryNote!.isNotEmpty)
                    entry.summaryNote!,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.mono(colors.textSecondary, size: 11),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class GoalOutcomePill extends StatelessWidget {
  const GoalOutcomePill({super.key, required this.outcome});

  final GoalOutcome outcome;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final completed = outcome == GoalOutcome.completed;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: completed
            ? colors.statusOkSubtle.withValues(alpha: 0.78)
            : colors.bgSubtle,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            completed ? PolyglotIcons.check : Icons.flag_outlined,
            size: 12.5,
            color: completed ? colors.statusOk : colors.textSecondary,
          ),
          const SizedBox(width: 5),
          Text(
            completed
                ? context.l10n.transcriptGoalCompleted
                : context.l10n.transcriptGoalCancelled,
            style: PolyglotTypography.mono(
              completed ? colors.statusOk : colors.textSecondary,
              size: 10.5,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

final class StreamingIndicator extends StatelessWidget {
  const StreamingIndicator({
    super.key,
    required this.isConnecting,
    this.isGoalRun = false,
    this.activeGoal,
    this.recoveryNotice,
  });

  final bool isConnecting;
  final bool isGoalRun;
  final GoalSnapshot? activeGoal;
  final String? recoveryNotice;

  String _label(AppLocalizations l10n) {
    final notice = recoveryNotice?.trim();
    if (notice != null && notice.isNotEmpty) return notice;
    if (isConnecting) return l10n.transcriptConnectingAgent;
    final stop = DefaultShortcuts.stopAgent.platformLabel;
    if (isGoalRun) {
      final goal = activeGoal;
      final phase = goal?.phase?.trim().toLowerCase() ?? '';
      final sub = goal?.activeSubagent?.trim();
      final subSuffix = (sub != null && sub.isNotEmpty) ? ' ($sub)' : '';
      if (phase.contains('plan')) {
        return l10n.transcriptPlanningGoal(subSuffix, stop);
      }
      if (phase.contains('verif')) {
        return l10n.transcriptVerifyingGoal(subSuffix, stop);
      }
      if (sub != null && sub.isNotEmpty) {
        return l10n.transcriptRunningGoalStep(sub, stop);
      }
      return l10n.transcriptRunningGoalAuto(stop);
    }
    return l10n.transcriptStreamingResponse(stop);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return SelectionContainer.disabled(
      child: Row(
        children: [
          SizedBox(
            width: 12,
            child: Center(
              child: StatusDot(
                color: colors.accentPrimary,
                size: 6.5,
                pulsing: true,
              ),
            ),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              _label(l10n),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.mono(colors.textMuted, size: 11),
            ),
          ),
        ],
      ),
    );
  }
}

