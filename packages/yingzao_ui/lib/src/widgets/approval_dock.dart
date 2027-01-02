import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../model/chat_view_models.dart';
import 'theme/yingzao_theme.dart';

typedef HookResolveCallback =
    void Function(PendingHookView hook, String optionId);

/// Border-diet approval dock anchored cleanly right above the Composer (`T03`).
///
/// Safety invariants:
/// - Each card and action button is strictly keyed by `hookId` so removing
///   approval A never reuses its focused button state for parallel approval B.
/// - Key-repeat events (`KeyRepeatEvent` on Enter/Space) are swallowed so
///   holding Enter can never accidentally approve a second card.
/// - Submitting an approval parks focus on the enclosing page FocusScope before
///   dispatch so focus cannot auto-inherit onto the next card's Allow button
///   while page-level shortcuts stay live.
/// - Bounded max height with internal scroll prevents multiple long approvals
///   from pushing the Composer off screen.
class ApprovalDock extends StatelessWidget {
  const ApprovalDock({
    super.key,
    required this.pendingHooks,
    required this.onResolveHook,
  });

  final List<PendingHookView> pendingHooks;
  final HookResolveCallback onResolveHook;

  static const double _kMaxDockHeight = 260.0;

  void _dispatchApproval(
    BuildContext context,
    PendingHookView hook,
    String optionId,
  ) {
    // Park focus on the enclosing page FocusScope itself so removing this
    // card cannot auto-inherit focus onto the next approval button while
    // keeping page-level shortcuts (Esc / Ctrl+B / Ctrl+N) live.
    FocusScope.of(context).requestScopeFocus();
    onResolveHook(hook, optionId);
  }

  @override
  Widget build(BuildContext context) {
    if (pendingHooks.isEmpty) return const SizedBox.shrink();
    final palette = YingzaoPalette.of(context);

    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event is KeyRepeatEvent &&
            (event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.numpadEnter ||
                event.logicalKey == LogicalKeyboardKey.space)) {
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: 740,
            maxHeight: _kMaxDockHeight,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: pendingHooks.map((hook) {
                  return Container(
                    key: ValueKey<String>(hook.hookId),
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 6),
                    decoration: BoxDecoration(
                      color: palette.elevated,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: palette.hairline),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Container(height: 2.0, color: palette.accent),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Row(
                                  children: <Widget>[
                                    Icon(
                                      Icons.shield_outlined,
                                      size: 14,
                                      color: palette.accent,
                                    ),
                                    const SizedBox(width: 7),
                                    Expanded(
                                      child: Text(
                                        hook.title,
                                        style: palette.proseStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: palette.textPrimary,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      'APPROVAL',
                                      style: palette.monoStyle(
                                        fontSize: 10,
                                        color: palette.accent,
                                      ),
                                    ),
                                  ],
                                ),
                                if (hook.detail.isNotEmpty) ...<Widget>[
                                  const SizedBox(height: 7),
                                  Container(
                                    width: double.infinity,
                                    constraints: const BoxConstraints(
                                      maxHeight: 96,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 7,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.codeBg,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: palette.hairline,
                                      ),
                                    ),
                                    child: SingleChildScrollView(
                                      child: Text(
                                        hook.detail,
                                        style: palette.monoStyle(
                                          fontSize: 11.5,
                                          color: palette.textSecondary,
                                          height: 1.45,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: hook.options.map((opt) {
                                    final btnKey = ValueKey<String>(
                                      '${hook.hookId}:${opt.optionId}',
                                    );
                                    final isAllow = opt.kind.startsWith('allow');
                                    final isReject =
                                        opt.kind.startsWith('reject');
                                    if (isAllow) {
                                      return FilledButton(
                                        key: btnKey,
                                        onPressed: () => _dispatchApproval(
                                          context,
                                          hook,
                                          opt.optionId,
                                        ),
                                        style: FilledButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 7,
                                          ),
                                          minimumSize: const Size(0, 30),
                                          textStyle: palette.proseStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                        child: Text(opt.label),
                                      );
                                    }
                                    return OutlinedButton(
                                      key: btnKey,
                                      onPressed: () => _dispatchApproval(
                                        context,
                                        hook,
                                        opt.optionId,
                                      ),
                                      style: OutlinedButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 7,
                                        ),
                                        minimumSize: const Size(0, 30),
                                        foregroundColor: isReject
                                            ? palette.danger
                                            : palette.textPrimary,
                                        side: BorderSide(
                                          color: isReject
                                              ? palette.danger.withValues(
                                                  alpha: 0.45,
                                                )
                                              : palette.hairline,
                                        ),
                                        textStyle: palette.proseStyle(
                                          fontSize: 12.5,
                                        ),
                                      ),
                                      child: Text(opt.label),
                                    );
                                  }).toList(growable: false),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(growable: false),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
