import 'package:material_ui/material_ui.dart';

import '../model/chat_view_models.dart';
import 'theme/yingzao_theme.dart';

/// Restrained, fixed-width Desktop Composer (`C01`, `C06`, `C07`, `C08`, `C09`, `C12`, `P03`).
///
/// - Always editable even while a turn is running (`C01`); only sending is gated.
/// - Dedicated [scrollController] keeps cursor visible after list continuation
///   or multiline edits (`C06`).
/// - Fixed-width bottom control slots eliminate horizontal layout bounce (`C08`).
/// - Separate Provider and Model slots (`P03`); permission policy banished (`C09`).
/// - Single 32x32 compact action button on bottom-right (`↑` Send / `■` Stop, `C12`).
class ComposerBar extends StatelessWidget {
  const ComposerBar({
    super.key,
    this.textFieldKey,
    required this.controller,
    required this.focusNode,
    required this.scrollController,
    required this.providers,
    required this.activeProviderId,
    required this.canChangeProvider,
    required this.canSend,
    required this.canCancel,
    required this.hasNonEmptyText,
    required this.onSelectProvider,
    required this.onSubmit,
    required this.onCancel,
  });

  final Key? textFieldKey;
  final TextEditingController controller;
  final FocusNode focusNode;
  final ScrollController scrollController;
  final List<ProviderOptionView> providers;
  final String activeProviderId;
  final bool canChangeProvider;
  final bool canSend;
  final bool canCancel;
  final bool hasNonEmptyText;
  final ValueChanged<String> onSelectProvider;
  final VoidCallback onSubmit;
  final VoidCallback onCancel;

  ProviderOptionView _resolveActiveProvider() {
    for (final p in providers) {
      if (p.id == activeProviderId) return p;
    }
    return ProviderOptionView(
      id: activeProviderId,
      displayName: activeProviderId,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final activeProvider = _resolveActiveProvider();

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
          child: Container(
            decoration: BoxDecoration(
              color: palette.deck,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.hairline),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
                  child: Scrollbar(
                    controller: scrollController,
                    child: TextField(
                      key: textFieldKey,
                      controller: controller,
                      focusNode: focusNode,
                      scrollController: scrollController,
                      minLines: 1,
                      maxLines: 7,
                      keyboardType: TextInputType.multiline,
                      style: palette.proseStyle(
                        fontSize: 14,
                        color: palette.textPrimary,
                        height: 1.52,
                      ),
                      decoration: InputDecoration(
                        hintText: canCancel
                            ? 'Draft your next message while agent is running…'
                            : 'Ask anything… (Enter to send, Shift+Enter for newline)',
                        hintStyle: palette.proseStyle(
                          fontSize: 14,
                          color: palette.textMuted,
                          height: 1.52,
                        ),
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(vertical: 4),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
                  child: Row(
                    children: <Widget>[
                      // Fixed-width Provider selector (P03, C08, K02).
                      SizedBox(
                        width: 144,
                        child: _ProviderPickerSlot(
                          activeProvider: activeProvider,
                          providers: providers,
                          enabled: canChangeProvider && providers.length > 1,
                          onSelectProvider: onSelectProvider,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          '·',
                          style: palette.monoStyle(
                            fontSize: 12,
                            color: palette.textMuted,
                          ),
                        ),
                      ),
                      // Fixed-width separate Model slot (honest read-only until Batch 2).
                      SizedBox(
                        width: 112,
                        child: Tooltip(
                          message:
                              'Uses active CLI default model (live model selector lands in Batch 2)',
                          child: Container(
                            height: 28,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            alignment: Alignment.centerLeft,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              color: palette.hull.withValues(alpha: 0.45),
                            ),
                            child: Text(
                              'CLI default',
                              overflow: TextOverflow.ellipsis,
                              style: palette.monoStyle(
                                fontSize: 11.5,
                                color: palette.textMuted,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const Spacer(),
                      // Single compact 32x32 action button (C12).
                      _SingleActionButton(
                        canCancel: canCancel,
                        canSend: canSend && hasNonEmptyText,
                        onSubmit: onSubmit,
                        onCancel: onCancel,
                      ),
                    ],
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

class _ProviderPickerSlot extends StatelessWidget {
  const _ProviderPickerSlot({
    required this.activeProvider,
    required this.providers,
    required this.enabled,
    required this.onSelectProvider,
  });

  final ProviderOptionView activeProvider;
  final List<ProviderOptionView> providers;
  final bool enabled;
  final ValueChanged<String> onSelectProvider;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);

    final labelRow = Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        color: enabled
            ? palette.hull.withValues(alpha: 0.7)
            : palette.hull.withValues(alpha: 0.35),
      ),
      child: Row(
        children: <Widget>[
          YingzaoProviderMark(providerId: activeProvider.id, size: 14),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              activeProvider.displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: palette.uiLabelStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: palette.textPrimary,
                height: 1.15,
              ),
            ),
          ),
          if (enabled)
            Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 15,
              color: palette.textMuted,
            ),
        ],
      ),
    );

    if (!enabled) {
      return Tooltip(
        message: 'Provider locked for existing session (start a new chat to switch)',
        child: labelRow,
      );
    }

    return PopupMenuButton<String>(
      tooltip: 'Switch provider',
      onSelected: onSelectProvider,
      color: palette.elevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
        side: BorderSide(color: palette.hairline),
      ),
      offset: const Offset(0, -104),
      itemBuilder: (context) => providers.map((p) {
        final selected = p.id == activeProvider.id;
        return PopupMenuItem<String>(
          value: p.id,
          height: 38,
          child: Row(
            children: <Widget>[
              YingzaoProviderMark(providerId: p.id, size: 15),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  p.displayName,
                  style: palette.proseStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              if (p.planBadge != null && p.planBadge!.isNotEmpty) ...<Widget>[
                const SizedBox(width: 8),
                Text(
                  p.planBadge!,
                  style: palette.monoStyle(
                    fontSize: 10.5,
                    color: palette.ok,
                  ),
                ),
              ],
              if (selected) ...<Widget>[
                const SizedBox(width: 8),
                Icon(Icons.check_rounded, size: 14, color: palette.accent),
              ],
            ],
          ),
        );
      }).toList(growable: false),
      child: labelRow,
    );
  }
}

class _SingleActionButton extends StatelessWidget {
  const _SingleActionButton({
    required this.canCancel,
    required this.canSend,
    required this.onSubmit,
    required this.onCancel,
  });

  final bool canCancel;
  final bool canSend;
  final VoidCallback onSubmit;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);

    if (canCancel) {
      return Tooltip(
        message: 'Stop active turn',
        child: Material(
          color: palette.danger.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onTap: onCancel,
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 32,
              height: 32,
              child: Center(
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: palette.danger,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Tooltip(
      message: canSend ? 'Send (Enter)' : 'Enter a message to send',
      child: Material(
        color: canSend
            ? palette.accent
            : palette.hull.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: canSend ? onSubmit : null,
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 32,
            height: 32,
            child: Icon(
              Icons.arrow_upward_rounded,
              size: 16,
              color: canSend ? const Color(0xFFFFFFFF) : palette.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}
