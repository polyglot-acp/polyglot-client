import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../features/settings/settings_primitives.dart';

/// Opens a Calm Aerospace tonal modal dialog with uniform fade+scale motion.
Future<T?> showKnowledgeDialog<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  double barrierAlpha = 0.34,
}) => showGeneralDialog<T>(
  context: context,
  barrierDismissible: true,
  barrierLabel: 'Close',
  barrierColor: Colors.black.withValues(alpha: barrierAlpha),
  transitionDuration: PolyglotMotion.fast(context),
  pageBuilder: (dialogContext, _, _) => builder(dialogContext),
  transitionBuilder: (_, animation, _, child) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: PolyglotMotion.easeOut,
    );
    return FadeTransition(
      opacity: curved,
      child: ScaleTransition(
        scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
        child: child,
      ),
    );
  },
);

/// Shared tonal surface shell with Escape-key dismissal, header chrome,
/// hairline dividers, scrollable body, and optional footer for Knowledge modals.
final class KnowledgeDialogShell extends StatelessWidget {
  const KnowledgeDialogShell({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    this.footer,
    this.onClose,
    this.maxWidth = 460,
    this.maxHeight = 620,
    this.headerPadding = const EdgeInsets.fromLTRB(18, 14, 12, 10),
    this.bodyPadding = const EdgeInsets.fromLTRB(18, 14, 18, 14),
    this.footerPadding = const EdgeInsets.fromLTRB(16, 10, 16, 12),
    this.iconSize = 16,
    this.titleSize = 14,
  });

  final IconData icon;
  final String title;
  final Widget body;
  final Widget? footer;
  final VoidCallback? onClose;
  final double maxWidth;
  final double maxHeight;
  final EdgeInsetsGeometry headerPadding;
  final EdgeInsetsGeometry bodyPadding;
  final EdgeInsetsGeometry footerPadding;
  final double iconSize;
  final double titleSize;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final closeAction = onClose ?? () => Navigator.of(context).pop();

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): closeAction,
      },
      child: Focus(
        autofocus: true,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: maxWidth,
              maxHeight: maxHeight,
            ),
            child: Material(
              color: Colors.transparent,
              child: Container(
                margin: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: colors.bgSubtle,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: colors.borderSubtle.withValues(alpha: 0.72),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.34),
                      blurRadius: 28,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: headerPadding,
                      child: Row(
                        children: [
                          Icon(icon, size: iconSize, color: colors.accentPrimary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: titleSize,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ),
                          SettingsIconButton(
                            icon: PolyglotIcons.close,
                            compact: true,
                            tooltip: 'Close',
                            onTap: closeAction,
                          ),
                        ],
                      ),
                    ),
                    Divider(
                      height: 1,
                      color: colors.borderSubtle.withValues(alpha: 0.45),
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: bodyPadding,
                        child: body,
                      ),
                    ),
                    if (footer != null) ...[
                      Divider(
                        height: 1,
                        color: colors.borderSubtle.withValues(alpha: 0.45),
                      ),
                      Padding(padding: footerPadding, child: footer!),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Unified pill tag chip shared across sidebar filter bar, session curation
/// popover, and topic folder anchor-tag editor (`ADR 0016` N5).
final class KnowledgeTagChip extends StatelessWidget {
  const KnowledgeTagChip({
    super.key,
    required this.label,
    this.selected = false,
    this.onTap,
    this.onRemove,
    this.showCloseIcon = false,
    this.accentColor,
    this.fontSize = 10.5,
    this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;
  final bool showCloseIcon;
  final Color? accentColor;
  final double fontSize;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final accent = accentColor ?? colors.accentPrimary;
    final hasClose = showCloseIcon || onRemove != null;

    final chip = Container(
      padding: padding,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: selected
            ? colors.bgAccentSubtle.withValues(alpha: 0.7)
            : colors.bgElevated,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: selected
              ? accent.withValues(alpha: 0.6)
              : colors.borderSubtle.withValues(alpha: 0.5),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: PolyglotTypography.monoBadge(
              selected ? accent : colors.textSecondary,
              size: fontSize,
            ),
          ),
          if (hasClose) ...[
            const SizedBox(width: 4),
            if (onRemove != null)
              GestureDetector(
                onTap: onRemove,
                child: Icon(PolyglotIcons.close, size: 11, color: accent),
              )
            else
              Icon(PolyglotIcons.close, size: 10.5, color: accent),
          ],
        ],
      ),
    );

    if (onTap == null) return chip;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(onTap: onTap, child: chip),
    );
  }
}

/// Compact mono metadata badge shared across Knowledge Card inspection and
/// consolidation dialogs (`ADR 0016 Stage 2`).
final class KnowledgeInspectorBadge extends StatelessWidget {
  const KnowledgeInspectorBadge({
    super.key,
    required this.label,
    required this.accent,
    this.icon,
    this.filled = false,
  });

  final String label;
  final Color accent;
  final IconData? icon;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: filled ? accent.withValues(alpha: 0.14) : colors.bgElevated,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: filled
              ? accent.withValues(alpha: 0.45)
              : colors.borderSubtle.withValues(alpha: 0.5),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: accent),
            const SizedBox(width: 4),
          ],
          Text(label, style: PolyglotTypography.monoBadge(accent, size: 9.5)),
        ],
      ),
    );
  }
}
