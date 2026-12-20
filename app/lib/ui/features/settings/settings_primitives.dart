import 'package:material_ui/material_ui.dart';

import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';

/// Visual prominence variants for [SettingsButton].
enum SettingsButtonVariant { primary, secondary, quiet, danger }

/// Tone variants for [SettingsNoticeBanner] and [SettingsStatusBadge].
enum SettingsTone { neutral, accent, success, warning, danger }

Color _toneColor(PolyglotColors colors, SettingsTone tone, bool isDark) =>
    switch (tone) {
      SettingsTone.neutral => colors.textSecondary,
      SettingsTone.accent => colors.accentPrimary,
      SettingsTone.success => colors.statusOk,
      SettingsTone.warning =>
        isDark ? const Color(0xFFF59E0B) : const Color(0xFFD97706),
      SettingsTone.danger => colors.statusDanger,
    };

/// Canonical Settings section card matching Polyglot's calm tonal surface
/// hierarchy (no nested heavy frames, uniform 11px radius and 16px padding).
final class SettingsSectionCard extends StatelessWidget {
  const SettingsSectionCard({
    super.key,
    required this.child,
    this.eyebrow,
    this.title,
    this.description,
    this.trailing,
    this.padding = const EdgeInsets.all(16),
  });

  final Widget child;
  final String? eyebrow;
  final String? title;
  final String? description;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final hasHeader =
        eyebrow != null ||
        title != null ||
        description != null ||
        trailing != null;

    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: colors.borderSubtle.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasHeader) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (eyebrow != null)
                        Text(
                          eyebrow!,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 10.5,
                            weight: FontWeight.w600,
                          ).copyWith(letterSpacing: 0.7),
                        ),
                      if (title != null) ...[
                        if (eyebrow != null) const SizedBox(height: 3),
                        Text(
                          title!,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 13.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: 12),
                  trailing!,
                ],
              ],
            ),
            if (description != null) ...[
              const SizedBox(height: 6),
              Text(
                description!,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w400,
                ).copyWith(height: 1.42),
              ),
            ],
            const SizedBox(height: 12),
          ],
          child,
        ],
      ),
    );
  }
}

/// Hairline horizontal divider placed between rows inside [SettingsSectionCard].
final class SettingsCardDivider extends StatelessWidget {
  const SettingsCardDivider({super.key, this.verticalMargin = 12});

  final double verticalMargin;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(vertical: verticalMargin),
    child: Divider(
      height: 1,
      thickness: 1,
      color: context.colors.borderSubtle.withValues(alpha: 0.5),
    ),
  );
}

/// Canonical uniform button used across all Settings tabs (`height: 30`
/// standard or `26` compact, `borderRadius: 7`, explicit pointer cursor and
/// animated tonal hover state).
final class SettingsButton extends StatefulWidget {
  const SettingsButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.variant = SettingsButtonVariant.secondary,
    this.compact = false,
    this.loading = false,
    this.tooltip,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final SettingsButtonVariant variant;
  final bool compact;
  final bool loading;
  final String? tooltip;

  @override
  State<SettingsButton> createState() => _SettingsButtonState();
}

final class _SettingsButtonState extends State<SettingsButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = widget.onTap != null && !widget.loading;
    final isDark = context.isDark;

    final (Color bg, Color fg, Color? border) = switch (widget.variant) {
      SettingsButtonVariant.primary => (
        enabled
            ? (_hovered
                  ? colors.accentPrimary.withValues(alpha: 0.88)
                  : colors.accentPrimary)
            : colors.bgSubtle,
        enabled ? colors.accentOnPrimary : colors.textMuted,
        enabled ? colors.accentPrimary : colors.borderSubtle,
      ),
      SettingsButtonVariant.secondary => (
        _hovered && enabled ? colors.bgHover : colors.bgCanvas,
        enabled ? colors.textPrimary : colors.textMuted,
        _hovered && enabled
            ? colors.borderStrong
            : colors.borderSubtle.withValues(alpha: 0.85),
      ),
      SettingsButtonVariant.quiet => (
        _hovered && enabled
            ? colors.bgHover
            : colors.bgSubtle.withValues(alpha: 0.9),
        enabled
            ? (_hovered ? colors.textPrimary : colors.textSecondary)
            : colors.textMuted,
        null,
      ),
      SettingsButtonVariant.danger => (
        colors.statusDanger.withValues(
          alpha: _hovered && enabled
              ? (isDark ? 0.22 : 0.16)
              : (isDark ? 0.13 : 0.09),
        ),
        enabled ? colors.statusDanger : colors.textMuted,
        colors.statusDanger.withValues(alpha: enabled ? 0.36 : 0.16),
      ),
    };

    final height = widget.compact ? 26.0 : 32.0;
    final hPad = widget.compact ? 9.0 : 11.0;
    final iconSize = widget.compact ? 12.5 : 13.5;
    final fontSize = widget.compact ? 11.5 : 12.0;

    final body = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? widget.onTap : null,
        child: AnimatedOpacity(
          duration: PolyglotMotion.fast(context),
          opacity: enabled || widget.loading ? 1.0 : 0.52,
          child: AnimatedContainer(
            duration: PolyglotMotion.fast(context),
            height: height,
            padding: EdgeInsets.symmetric(horizontal: hPad),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(7),
              border: border != null ? Border.all(color: border) : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.loading) ...[
                  SizedBox(
                    width: iconSize - 1,
                    height: iconSize - 1,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      color: fg,
                    ),
                  ),
                  const SizedBox(width: 6),
                ] else if (widget.icon != null) ...[
                  Icon(widget.icon, size: iconSize, color: fg),
                  const SizedBox(width: 5.5),
                ],
                Text(
                  widget.label,
                  style: PolyglotTypography.uiLabel(
                    fg,
                    size: fontSize,
                    weight: widget.variant == SettingsButtonVariant.primary
                        ? FontWeight.w600
                        : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (widget.tooltip == null) return body;
    return Tooltip(message: widget.tooltip!, child: body);
  }
}

/// Uniform square icon button (`28×28` or `24×24`) with pointer cursor and
/// subtle tonal hover feedback.
final class SettingsIconButton extends StatefulWidget {
  const SettingsIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.tooltip,
    this.danger = false,
    this.compact = false,
    this.iconSize,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final bool danger;
  final bool compact;
  final double? iconSize;

  @override
  State<SettingsIconButton> createState() => _SettingsIconButtonState();
}

final class _SettingsIconButtonState extends State<SettingsIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = widget.onTap != null;
    final boxSize = widget.compact ? 24.0 : 28.0;
    final glyphSize = widget.iconSize ?? (widget.compact ? 13.0 : 15.0);

    final hoverColor = widget.danger
        ? colors.statusDanger.withValues(alpha: 0.14)
        : colors.bgHover;
    final fg = !enabled
        ? colors.textMuted.withValues(alpha: 0.5)
        : (_hovered
              ? (widget.danger ? colors.statusDanger : colors.textPrimary)
              : colors.textMuted);
    final radius = BorderRadius.circular(6);

    final btn = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: SizedBox(
          width: boxSize,
          height: boxSize,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: AnimatedOpacity(
                  opacity: _hovered && enabled ? 1.0 : 0.0,
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: hoverColor,
                      borderRadius: radius,
                    ),
                  ),
                ),
              ),
              Icon(widget.icon, size: glyphSize, color: fg),
            ],
          ),
        ),
      ),
    );

    if (widget.tooltip == null) return btn;
    return Tooltip(message: widget.tooltip!, child: btn);
  }
}

/// Canonical `36×20` tonal toggle switch replacing oversized Material [Switch]
/// and ad-hoc custom toggles across every Settings tab.
final class SettingsToggleSwitch extends StatefulWidget {
  const SettingsToggleSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  State<SettingsToggleSwitch> createState() => _SettingsToggleSwitchState();
}

final class _SettingsToggleSwitchState extends State<SettingsToggleSwitch> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = widget.onChanged != null;
    final trackColor = widget.value
        ? (_hovered && enabled
              ? colors.accentPrimary.withValues(alpha: 0.88)
              : colors.accentPrimary)
        : (_hovered && enabled ? colors.bgHover : colors.bgSubtle);

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? () => widget.onChanged!(!widget.value) : null,
        child: AnimatedOpacity(
          duration: PolyglotMotion.fast(context),
          opacity: enabled ? 1.0 : 0.48,
          child: AnimatedContainer(
            duration: PolyglotMotion.fast(context),
            width: 36,
            height: 20,
            padding: const EdgeInsets.all(2.5),
            decoration: BoxDecoration(
              color: trackColor,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: widget.value
                    ? colors.accentPrimary
                    : colors.borderSubtle.withValues(alpha: 0.9),
              ),
            ),
            child: AnimatedAlign(
              duration: PolyglotMotion.fast(context),
              curve: PolyglotMotion.easeOut,
              alignment: widget.value
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              child: Container(
                width: 13.5,
                height: 13.5,
                decoration: BoxDecoration(
                  color: widget.value ? colors.accentOnPrimary : colors.textMuted,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Uniform toggle row pairing a concise title + subtitle with
/// [SettingsToggleSwitch].
final class SettingsToggleRow extends StatelessWidget {
  const SettingsToggleRow({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                  weight: FontWeight.w500,
                ),
              ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle!,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                    weight: FontWeight.w400,
                  ).copyWith(height: 1.38),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 14),
        SettingsToggleSwitch(value: value, onChanged: onChanged),
      ],
    );
  }
}

/// Canonical segmented control (`height: 30`, outer radius `8`, inner radius
/// `6`) with pointer cursors and hover states on every option.
final class SettingsSegmentedControl<T> extends StatelessWidget {
  const SettingsSegmentedControl({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.onElevatedSurface = true,
    this.expand = false,
  });

  final T value;
  final List<(T, String)> items;
  final ValueChanged<T> onChanged;

  /// When `true` (default, inside a [SettingsSectionCard]), uses `bgCanvas` as
  /// the recessed track and `bgElevated` as the active pill. When `false`
  /// (directly on `bgCanvas`), uses `bgSubtle` track and `bgCanvas` pill.
  final bool onElevatedSurface;

  /// When `true`, expands segments evenly across the available width.
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final trackColor = onElevatedSurface ? colors.bgCanvas : colors.bgSubtle;
    final activeColor = onElevatedSurface ? colors.bgElevated : colors.bgCanvas;

    return Container(
      height: 30,
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          for (final (itemValue, label) in items)
            if (expand)
              Expanded(
                child: _SegmentOption(
                  label: label,
                  selected: itemValue == value,
                  activeColor: activeColor,
                  onTap: () => onChanged(itemValue),
                ),
              )
            else
              _SegmentOption(
                label: label,
                selected: itemValue == value,
                activeColor: activeColor,
                onTap: () => onChanged(itemValue),
              ),
        ],
      ),
    );
  }
}

final class _SegmentOption extends StatefulWidget {
  const _SegmentOption({
    required this.label,
    required this.selected,
    required this.activeColor,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color activeColor;
  final VoidCallback onTap;

  @override
  State<_SegmentOption> createState() => _SegmentOptionState();
}

final class _SegmentOptionState extends State<_SegmentOption> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(5.5);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: !widget.selected && _hovered ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.bgHover.withValues(alpha: 0.65),
                    borderRadius: radius,
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: widget.selected ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: widget.activeColor,
                    borderRadius: radius,
                  ),
                ),
              ),
            ),
            Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  widget.selected
                      ? colors.textPrimary
                      : (_hovered ? colors.textPrimary : colors.textSecondary),
                  size: 11.5,
                  weight: widget.selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Uniform interactive filter / sample / tag chip (`height: 26`, `radius: 6`)
/// with pointer cursor, hover tint, and optional hoverable remove (`×`) button.
final class SettingsFilterChip extends StatefulWidget {
  const SettingsFilterChip({
    super.key,
    required this.label,
    this.selected = false,
    this.mono = false,
    this.leading,
    this.tooltip,
    this.onTap,
    this.onRemove,
  });

  final String label;
  final bool selected;
  final bool mono;
  final Widget? leading;
  final String? tooltip;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;

  @override
  State<SettingsFilterChip> createState() => _SettingsFilterChipState();
}

final class _SettingsFilterChipState extends State<SettingsFilterChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clickable = widget.onTap != null;
    final bg = widget.selected
        ? colors.bgAccentSubtle
        : (_hovered && clickable ? colors.bgHover : colors.bgCanvas);
    final border = widget.selected
        ? colors.accentPrimary.withValues(alpha: 0.45)
        : (_hovered && clickable
              ? colors.borderStrong
              : colors.borderSubtle.withValues(alpha: 0.8));
    final fg = widget.selected
        ? colors.accentPrimary
        : (_hovered && clickable ? colors.textPrimary : colors.textSecondary);

    final chip = MouseRegion(
      cursor: clickable ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          height: 26,
          padding: EdgeInsets.fromLTRB(
            9,
            0,
            widget.onRemove != null ? 4 : 9,
            0,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.leading != null) ...[
                widget.leading!,
                const SizedBox(width: 5.5),
              ],
              Flexible(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: widget.mono
                      ? PolyglotTypography.mono(
                          fg,
                          size: 11,
                          weight: widget.selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        )
                      : PolyglotTypography.uiLabel(
                          fg,
                          size: 11.5,
                          weight: widget.selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                ),
              ),
              if (widget.onRemove != null) ...[
                const SizedBox(width: 4),
                _ChipRemoveButton(onTap: widget.onRemove!),
              ],
            ],
          ),
        ),
      ),
    );
    if (widget.tooltip == null) return chip;
    return Tooltip(message: widget.tooltip!, child: chip);
  }
}

final class _ChipRemoveButton extends StatefulWidget {
  const _ChipRemoveButton({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_ChipRemoveButton> createState() => _ChipRemoveButtonState();
}

final class _ChipRemoveButtonState extends State<_ChipRemoveButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(4);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: SizedBox(
          width: 18,
          height: 18,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: AnimatedOpacity(
                  opacity: _hovered ? 1.0 : 0.0,
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.statusDanger.withValues(alpha: 0.16),
                      borderRadius: radius,
                    ),
                  ),
                ),
              ),
              Icon(
                PolyglotIcons.close,
                size: 11,
                color: _hovered ? colors.statusDanger : colors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Uniform compact tonal text input (`height: 32`, `borderRadius: 7`) with a
/// smooth focus border, optional leading icon, and optional clear button.
final class SettingsTextField extends StatefulWidget {
  const SettingsTextField({
    super.key,
    required this.controller,
    this.focusNode,
    this.hintText,
    this.label,
    this.leadingIcon,
    this.mono = false,
    this.readOnly = false,
    this.obscureText = false,
    this.showClear = false,
    this.onChanged,
    this.onSubmitted,
    this.onTap,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String? hintText;
  final String? label;
  final IconData? leadingIcon;
  final bool mono;
  final bool readOnly;
  final bool obscureText;
  final bool showClear;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onTap;

  @override
  State<SettingsTextField> createState() => _SettingsTextFieldState();
}

final class _SettingsTextFieldState extends State<SettingsTextField> {
  FocusNode? _ownedFocusNode;

  FocusNode get _focusNode => widget.focusNode ?? _ownedFocusNode!;

  @override
  void initState() {
    super.initState();
    if (widget.focusNode == null) {
      _ownedFocusNode = FocusNode();
    }
    _focusNode.addListener(_onFocusChange);
    widget.controller.addListener(_onTextChange);
  }

  @override
  void didUpdateWidget(covariant SettingsTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownedFocusNode)?.removeListener(_onFocusChange);
      if (widget.focusNode == null && _ownedFocusNode == null) {
        _ownedFocusNode = FocusNode();
      }
      _focusNode.addListener(_onFocusChange);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChange);
      widget.controller.addListener(_onTextChange);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    widget.controller.removeListener(_onTextChange);
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (mounted) setState(() {});
  }

  void _onTextChange() {
    if (widget.showClear && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final focused = _focusNode.hasFocus;
    final textStyle = widget.mono
        ? PolyglotTypography.mono(colors.textPrimary, size: 11.5)
        : PolyglotTypography.uiLabel(
            colors.textPrimary,
            size: 12,
            weight: FontWeight.w400,
          );
    final hintStyle = widget.mono
        ? PolyglotTypography.mono(colors.textMuted, size: 11.5)
        : PolyglotTypography.uiLabel(
            colors.textMuted,
            size: 12,
            weight: FontWeight.w400,
          );

    final field = AnimatedContainer(
      duration: PolyglotMotion.fast(context),
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: focused
              ? colors.accentPrimary.withValues(alpha: 0.8)
              : colors.borderSubtle.withValues(alpha: 0.85),
        ),
      ),
      child: Row(
        children: [
          if (widget.leadingIcon != null) ...[
            Icon(
              widget.leadingIcon,
              size: 14,
              color: focused ? colors.accentPrimary : colors.textMuted,
            ),
            const SizedBox(width: 7),
          ],
          Expanded(
            child: TextField(
              controller: widget.controller,
              focusNode: _focusNode,
              readOnly: widget.readOnly,
              obscureText: widget.obscureText,
              onTap: widget.onTap,
              onChanged: widget.onChanged,
              onSubmitted: widget.onSubmitted,
              style: textStyle,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: widget.hintText,
                hintStyle: hintStyle,
              ),
            ),
          ),
          if (widget.showClear && widget.controller.text.isNotEmpty) ...[
            const SizedBox(width: 4),
            SettingsIconButton(
              icon: PolyglotIcons.close,
              compact: true,
              iconSize: 12,
              onTap: () {
                widget.controller.clear();
                widget.onChanged?.call('');
              },
            ),
          ],
        ],
      ),
    );

    if (widget.label == null) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.label!,
          style: PolyglotTypography.uiLabel(
            colors.textSecondary,
            size: 11,
            weight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 5),
        field,
      ],
    );
  }
}

/// Uniform compact status pill (`height: 20`, `borderRadius: 5`).
final class SettingsStatusBadge extends StatelessWidget {
  const SettingsStatusBadge({
    super.key,
    required this.label,
    this.tone = SettingsTone.neutral,
    this.icon,
    this.showDot = false,
  });

  final String label;
  final SettingsTone tone;
  final IconData? icon;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final fg = _toneColor(colors, tone, context.isDark);
    final bg = tone == SettingsTone.neutral
        ? colors.bgSubtle
        : fg.withValues(alpha: context.isDark ? 0.14 : 0.10);

    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 7),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 5.5,
              height: 5.5,
              decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
          ] else if (icon != null) ...[
            Icon(icon, size: 11, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(fg, size: 9.5),
            ),
          ),
        ],
      ),
    );
  }
}

/// Uniform inline feedback / explanation callout banner.
final class SettingsNoticeBanner extends StatelessWidget {
  const SettingsNoticeBanner({
    super.key,
    required this.message,
    this.tone = SettingsTone.accent,
    this.icon,
    this.onDismiss,
  });

  final String message;
  final SettingsTone tone;
  final IconData? icon;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final fg = _toneColor(colors, tone, context.isDark);
    final bg = tone == SettingsTone.neutral
        ? colors.bgCanvas
        : fg.withValues(alpha: context.isDark ? 0.12 : 0.08);
    final resolvedIcon =
        icon ??
        switch (tone) {
          SettingsTone.success => Icons.check_circle_outline_rounded,
          SettingsTone.warning => Icons.info_outline_rounded,
          SettingsTone.danger => Icons.error_outline_rounded,
          SettingsTone.accent => Icons.info_outline_rounded,
          SettingsTone.neutral => Icons.info_outline_rounded,
        };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: tone == SettingsTone.neutral
              ? colors.borderSubtle.withValues(alpha: 0.7)
              : fg.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(resolvedIcon, size: 14.5, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 11.5,
                weight: FontWeight.w400,
              ).copyWith(height: 1.38),
            ),
          ),
          if (onDismiss != null) ...[
            const SizedBox(width: 6),
            SettingsIconButton(
              icon: PolyglotIcons.close,
              compact: true,
              iconSize: 12,
              onTap: onDismiss,
            ),
          ],
        ],
      ),
    );
  }
}
