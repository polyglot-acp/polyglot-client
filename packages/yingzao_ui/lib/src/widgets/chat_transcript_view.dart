import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../model/chat_view_models.dart';
import 'link_inspector_overlay.dart';
import 'markdown/markdown_document.dart';
import 'theme/yingzao_theme.dart';
import 'uniform_selection_text.dart';

typedef ScrollOffsetChangedCallback = void Function(double offset);

/// Document-style frozen-block + live-tail transcript renderer (`U01`, `T02`, `T06`, `K01`, `K05`).
///
/// Key invariants:
/// - Single unified [SelectionArea] across completed blocks and live tail so
///   cross-block drag selection never breaks, while completed blocks use stable
///   [ValueKey]s and cached ASTs inside [RepaintBoundary] wrappers.
/// - Disengages auto-follow immediately when the user scrolls upward and reveals
///   a quiet floating jump-to-bottom button (`T02`).
/// - Restores the per-session [initialScrollOffset] on mount when returning to
///   a previously read session, and jumps to bottom on fresh sessions.
class ChatTranscriptView extends StatefulWidget {
  const ChatTranscriptView({
    super.key,
    required this.sessionKey,
    required this.completedBlocks,
    required this.liveTailText,
    required this.status,
    required this.workspaceShortName,
    required this.onOpenExternalUrl,
    this.linkInspectorController,
    this.initialScrollOffset,
    this.onScrollOffsetChanged,
  });

  final String sessionKey;
  final List<ChatBlockView> completedBlocks;
  final String liveTailText;
  final ChatSessionStatus status;
  final String workspaceShortName;
  final OpenExternalUrlCallback onOpenExternalUrl;
  final LinkInspectorController? linkInspectorController;
  final double? initialScrollOffset;
  final ScrollOffsetChangedCallback? onScrollOffsetChanged;

  @override
  State<ChatTranscriptView> createState() => _ChatTranscriptViewState();
}

class _ChatTranscriptViewState extends State<ChatTranscriptView> {
  final ScrollController _scrollController = ScrollController();
  bool _followBottom = true;
  bool _showJumpToBottom = false;
  double _lastPixels = 0.0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScrollChange);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final saved = widget.initialScrollOffset;
      final maxExt = _scrollController.position.maxScrollExtent;
      if (saved != null && saved >= 0) {
        final target = saved.clamp(0.0, maxExt);
        _scrollController.jumpTo(target);
        _lastPixels = target;
        final atBottom = (maxExt - target) <= 24.0;
        _followBottom = atBottom;
        if (_showJumpToBottom != !atBottom) {
          setState(() => _showJumpToBottom = !atBottom);
        }
      } else if (maxExt > 0) {
        _scrollController.jumpTo(maxExt);
        _lastPixels = maxExt;
      }
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_handleScrollChange);
    _scrollController.dispose();
    super.dispose();
  }

  void _handleScrollChange() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final pixels = pos.pixels;
    final distanceFromBottom = pos.maxScrollExtent - pixels;

    // Immediately release auto-follow on any intentional upward scroll.
    if (pixels < _lastPixels - 1.5 && distanceFromBottom > 12.0) {
      _followBottom = false;
    } else if (distanceFromBottom <= 16.0) {
      _followBottom = true;
    }
    _lastPixels = pixels;
    widget.onScrollOffsetChanged?.call(pixels);

    final shouldShow = !_followBottom && distanceFromBottom > 48.0;
    if (shouldShow != _showJumpToBottom) {
      setState(() => _showJumpToBottom = shouldShow);
    }
  }

  @override
  void didUpdateWidget(covariant ChatTranscriptView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed =
        widget.completedBlocks.length != oldWidget.completedBlocks.length ||
        widget.liveTailText.length != oldWidget.liveTailText.length;
    if (changed && _followBottom) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients || !_followBottom) return;
        final maxExt = _scrollController.position.maxScrollExtent;
        _scrollController.jumpTo(maxExt);
        _lastPixels = maxExt;
      });
    }
  }

  void _jumpToBottom() {
    if (!_scrollController.hasClients) return;
    _followBottom = true;
    final maxExt = _scrollController.position.maxScrollExtent;
    _scrollController.jumpTo(maxExt);
    _lastPixels = maxExt;
    if (_showJumpToBottom) {
      setState(() => _showJumpToBottom = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final hasLiveTail = widget.liveTailText.isNotEmpty;
    final showThinking =
        !hasLiveTail &&
        (widget.status == ChatSessionStatus.running ||
            widget.status == ChatSessionStatus.opening);

    final blockCount = widget.completedBlocks.length;
    final tailSlots = (hasLiveTail || showThinking) ? 1 : 0;
    final totalCount = blockCount + tailSlots;

    return LinkInspectorHost(
      sessionKey: widget.sessionKey,
      onOpenExternalUrl: widget.onOpenExternalUrl,
      controller: widget.linkInspectorController,
      child: Stack(
        children: <Widget>[
          if (totalCount == 0)
            _EmptyHeroView(workspaceShortName: widget.workspaceShortName)
          else
            SelectionArea(
              child: ListView.builder(
                controller: _scrollController,
                // Top padding reserves full clearance for the floating top HUD (S04).
                padding: const EdgeInsets.fromLTRB(24, 58, 24, 24),
                itemCount: totalCount,
                itemBuilder: (context, index) {
                  if (index < blockCount) {
                    final block = widget.completedBlocks[index];
                    return RepaintBoundary(
                      key: ValueKey<String>(block.id),
                      child: _FrozenMessageBlock(block: block),
                    );
                  }
                  if (hasLiveTail) {
                    return RepaintBoundary(
                      key: const ValueKey<String>('__live_tail__'),
                      child: _LiveTailBlock(text: widget.liveTailText),
                    );
                  }
                  return RepaintBoundary(
                    key: const ValueKey<String>('__thinking__'),
                    child: _ThinkingPulseRow(
                      opening: widget.status == ChatSessionStatus.opening,
                    ),
                  );
                },
              ),
            ),

          if (_showJumpToBottom)
            Positioned(
              right: 22,
              bottom: 14,
              child: Tooltip(
                message: 'Jump to latest',
                child: Material(
                  color: palette.elevated,
                  elevation: 3,
                  borderRadius: BorderRadius.circular(18),
                  child: InkWell(
                    onTap: _jumpToBottom,
                    borderRadius: BorderRadius.circular(18),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: palette.hairline),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.arrow_downward_rounded,
                            size: 14,
                            color: palette.textPrimary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Latest',
                            style: palette.monoStyle(
                              fontSize: 11,
                              color: palette.textSecondary,
                            ),
                          ),
                        ],
                      ),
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

class _EmptyHeroView extends StatelessWidget {
  const _EmptyHeroView({required this.workspaceShortName});

  final String workspaceShortName;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                'Polyglot Yingzao',
                style: palette.editorialStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w500,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                workspaceShortName.isEmpty
                    ? 'Select a workspace or start typing below.'
                    : 'Ready in $workspaceShortName',
                textAlign: TextAlign.center,
                style: palette.monoStyle(
                  fontSize: 12,
                  color: palette.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FrozenMessageBlock extends StatelessWidget {
  const _FrozenMessageBlock({required this.block});

  final ChatBlockView block;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: switch (block.role) {
            ChatRole.user => _UserPromptCard(text: block.text),
            ChatRole.assistant => _AssistantDocumentBlock(block: block),
            ChatRole.system => Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: palette.danger.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: palette.danger.withValues(alpha: 0.28),
                ),
              ),
              child: Text(
                block.text,
                style: palette.monoStyle(
                  fontSize: 12,
                  color: palette.danger,
                  height: 1.45,
                ),
              ),
            ),
          },
        ),
      ),
    );
  }
}

class _UserPromptCard extends StatelessWidget {
  const _UserPromptCard({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: palette.userCardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.hairline, width: 1.0),
        boxShadow: palette.isDark
            ? null
            : <BoxShadow>[
                BoxShadow(
                  color: const Color(0x0A181B22),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // Inset accent pill drawn strictly inside the card padding so
            // rounded outer borders never notch or clip the stripe.
            Padding(
              padding: const EdgeInsets.fromLTRB(5, 9, 0, 9),
              child: Container(
                width: 2.5,
                decoration: BoxDecoration(
                  color: palette.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 11, 14, 11),
                child: UniformSelectionRichText(
                  TextSpan(
                    text: text,
                    style: palette.proseStyle(
                      fontSize: 14.5,
                      color: palette.textPrimary,
                      height: 1.62,
                    ),
                  ),
                  strutStyle: const StrutStyle(height: 1.62),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AssistantDocumentBlock extends StatefulWidget {
  const _AssistantDocumentBlock({required this.block});

  final ChatBlockView block;

  @override
  State<_AssistantDocumentBlock> createState() =>
      _AssistantDocumentBlockState();
}

class _AssistantDocumentBlockState extends State<_AssistantDocumentBlock> {
  bool _hovered = false;
  bool _copied = false;

  void _copyMarkdown() {
    Clipboard.setData(ClipboardData(text: widget.block.text));
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  String? _formatDuration(int? ms) {
    if (ms == null || ms <= 0) return null;
    if (ms < 1000) return '${ms}ms';
    return '${(ms / 1000.0).toStringAsFixed(1)}s';
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final durationLabel = _formatDuration(widget.block.durationMs);
    final providerId = widget.block.providerId;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          MarkdownDocument(markdown: widget.block.text),
          const SizedBox(height: 10),
          // Quiet K01 telemetry footer (real measured data only; excluded from
          // transcript text selection so copy grabs prose cleanly).
          SelectionContainer.disabled(
            child: AnimatedOpacity(
              opacity: _hovered || _copied ? 0.95 : 0.58,
              duration: const Duration(milliseconds: 120),
              child: Container(
                padding: const EdgeInsets.only(top: 6),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: palette.hairline, width: 0.7),
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    if (providerId != null &&
                        providerId.isNotEmpty) ...<Widget>[
                      YingzaoProviderMark(providerId: providerId, size: 12),
                      const SizedBox(width: 6),
                      Text(
                        switch (providerId.toLowerCase()) {
                          'agy' || 'antigravity' => 'Antigravity',
                          'codex' => 'Codex',
                          _ => providerId,
                        },
                        style: palette.monoStyle(
                          fontSize: 11,
                          color: palette.textMuted,
                          height: 1.15,
                        ),
                      ),
                    ],
                    if (durationLabel != null) ...<Widget>[
                      if (providerId != null && providerId.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 7),
                          child: Text(
                            '·',
                            style: palette.monoStyle(
                              fontSize: 11,
                              color: palette.textMuted,
                            ),
                          ),
                        ),
                      Text(
                        durationLabel,
                        style: palette.monoStyle(
                          fontSize: 11,
                          color: palette.textMuted,
                        ),
                      ),
                    ],
                    const Spacer(),
                    InkWell(
                      onTap: _copyMarkdown,
                      borderRadius: BorderRadius.circular(4),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              _copied
                                  ? Icons.check_rounded
                                  : Icons.copy_rounded,
                              size: 12.5,
                              color: _copied ? palette.ok : palette.textMuted,
                            ),
                            if (_copied) ...<Widget>[
                              const SizedBox(width: 4),
                              Text(
                                'Copied',
                                style: palette.monoStyle(
                                  fontSize: 10.5,
                                  color: palette.ok,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveTailBlock extends StatelessWidget {
  const _LiveTailBlock({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740),
        child: SizedBox(
          width: double.infinity,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                UniformSelectionRichText(
                  TextSpan(
                    text: text,
                    style: palette.proseStyle(
                      fontSize: 14.5,
                      color: palette.textPrimary,
                      height: 1.68,
                    ),
                  ),
                  strutStyle: const StrutStyle(height: 1.68),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    YingzaoStatusDot(
                      color: palette.accent,
                      size: 6.5,
                      pulsing: true,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Generating…',
                      style: palette.uiLabelStyle(
                        fontSize: 11.5,
                        color: palette.textMuted,
                        height: 1.15,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ThinkingPulseRow extends StatelessWidget {
  const _ThinkingPulseRow({required this.opening});

  final bool opening;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740),
        child: SizedBox(
          width: double.infinity,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                YingzaoStatusDot(
                  color: palette.accent,
                  size: 6.5,
                  pulsing: true,
                ),
                const SizedBox(width: 9),
                Text(
                  opening ? 'Launching agent session…' : 'Thinking…',
                  style: palette.uiLabelStyle(
                    fontSize: 12,
                    color: palette.textMuted,
                    height: 1.15,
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
