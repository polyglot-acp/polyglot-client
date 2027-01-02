import 'package:material_ui/material_ui.dart';

import '../model/chat_view_models.dart';

typedef HookResolveCallback =
    void Function(PendingHookView hook, String optionId);

/// Frozen-block + live-tail transcript renderer.
///
/// Completed blocks are isolated inside per-item [RepaintBoundary] wrappers so
/// high-frequency streaming deltas only repaint the single live tail item.
class ChatTranscriptView extends StatefulWidget {
  const ChatTranscriptView({
    super.key,
    required this.completedBlocks,
    required this.liveTailText,
    required this.pendingHooks,
    required this.status,
    required this.onResolveHook,
  });

  final List<ChatBlockView> completedBlocks;
  final String liveTailText;
  final List<PendingHookView> pendingHooks;
  final ChatSessionStatus status;
  final HookResolveCallback onResolveHook;

  @override
  State<ChatTranscriptView> createState() => _ChatTranscriptViewState();
}

class _ChatTranscriptViewState extends State<ChatTranscriptView> {
  final ScrollController _scrollController = ScrollController();
  bool _followBottom = true;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    if (widget.completedBlocks.isNotEmpty ||
        widget.liveTailText.isNotEmpty ||
        widget.pendingHooks.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scrollController.hasClients) return;
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      });
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    // Stay pinned when within 80 logical pixels of the bottom edge.
    _followBottom = (pos.maxScrollExtent - pos.pixels) <= 80.0;
  }

  @override
  void didUpdateWidget(covariant ChatTranscriptView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed =
        widget.completedBlocks.length != oldWidget.completedBlocks.length ||
        widget.liveTailText.length != oldWidget.liveTailText.length ||
        widget.pendingHooks.length != oldWidget.pendingHooks.length;
    if (changed && _followBottom) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scrollController.hasClients) return;
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasLiveTail = widget.liveTailText.isNotEmpty;
    final showThinking =
        !hasLiveTail &&
        widget.pendingHooks.isEmpty &&
        (widget.status == ChatSessionStatus.running ||
            widget.status == ChatSessionStatus.opening);

    final blockCount = widget.completedBlocks.length;
    final hookCount = widget.pendingHooks.length;
    final tailSlots = (hasLiveTail || showThinking) ? 1 : 0;
    final totalCount = blockCount + tailSlots + hookCount;

    if (totalCount == 0) {
      return Center(
        child: Text(
          'Start a conversation with your agent.',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.45),
            fontSize: 15,
          ),
        ),
      );
    }

    return SelectionArea(
      child: ListView.builder(
        controller: _scrollController,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
        itemCount: totalCount,
        itemBuilder: (context, index) {
          if (index < blockCount) {
            final block = widget.completedBlocks[index];
            return RepaintBoundary(
              key: ValueKey<String>(block.id),
              child: _MessageBlockTile(block: block),
            );
          }

          final afterBlocks = index - blockCount;
          if (tailSlots == 1 && afterBlocks == 0) {
            return RepaintBoundary(
              key: const ValueKey<String>('__live_tail__'),
              child: hasLiveTail
                  ? _LiveTailTile(text: widget.liveTailText)
                  : _PendingIndicatorTile(
                      label: widget.status == ChatSessionStatus.opening
                          ? 'Connecting to ACP agent...'
                          : 'Thinking...',
                    ),
            );
          }

          final hookIdx = afterBlocks - tailSlots;
          final hook = widget.pendingHooks[hookIdx];
          return RepaintBoundary(
            key: ValueKey<String>('hook_${hook.hookId}'),
            child: _HookApprovalCard(
              hook: hook,
              onResolve: widget.onResolveHook,
            ),
          );
        },
      ),
    );
  }
}

class _MessageBlockTile extends StatelessWidget {
  const _MessageBlockTile({required this.block});

  final ChatBlockView block;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isUser = block.role == ChatRole.user;
    final isSystem = block.role == ChatRole.system;

    final Color bg;
    final Alignment align;
    if (isUser) {
      bg = scheme.primaryContainer.withValues(alpha: 0.42);
      align = Alignment.centerRight;
    } else if (isSystem) {
      bg = scheme.errorContainer.withValues(alpha: 0.35);
      align = Alignment.centerLeft;
    } else {
      bg = scheme.surfaceContainerHighest.withValues(alpha: 0.38);
      align = Alignment.centerLeft;
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Align(
        alignment: align,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.3),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isUser ? 'You' : (isSystem ? 'System' : 'Agent'),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  block.text,
                  style: TextStyle(
                    fontSize: 14.5,
                    height: 1.5,
                    color: scheme.onSurface,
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

class _LiveTailTile extends StatelessWidget {
  const _LiveTailTile({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.32),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: scheme.primary.withValues(alpha: 0.45),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Agent · streaming',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 14.5,
                    height: 1.5,
                    color: scheme.onSurface,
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

class _PendingIndicatorTile extends StatelessWidget {
  const _PendingIndicatorTile({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 10),
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              color: scheme.onSurface.withValues(alpha: 0.65),
            ),
          ),
        ],
      ),
    );
  }
}

class _HookApprovalCard extends StatelessWidget {
  const _HookApprovalCard({required this.hook, required this.onResolve});

  final PendingHookView hook;
  final HookResolveCallback onResolve;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: scheme.tertiaryContainer.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: scheme.tertiary.withValues(alpha: 0.55),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Approval Required · ${hook.title}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: scheme.tertiary,
                  ),
                ),
                if (hook.detail.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    hook.detail,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontFamily: 'Consolas',
                      color: scheme.onSurface.withValues(alpha: 0.85),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final opt in hook.options)
                      opt.kind.contains('allow')
                          ? FilledButton.tonal(
                              onPressed: () => onResolve(hook, opt.optionId),
                              child: Text(opt.label),
                            )
                          : OutlinedButton(
                              onPressed: () => onResolve(hook, opt.optionId),
                              child: Text(opt.label),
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
