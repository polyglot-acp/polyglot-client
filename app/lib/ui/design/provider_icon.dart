import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../../agents/agent_profile.dart';
import 'polyglot_icons.dart';
import 'polyglot_theme.dart';

/// Official MIT `@lobehub/icons` provider mark for Antigravity, OpenAI/Codex,
/// and Grok, plus a clean neutral terminal-plug glyph for Custom ACP agents.
final class ProviderIcon extends StatelessWidget {
  const ProviderIcon({
    super.key,
    required this.kind,
    this.size = 14,
    this.color,
    this.branded = false,
  });

  factory ProviderIcon.forAgentId(
    String agentId, {
    Key? key,
    double size = 14,
    Color? color,
    bool branded = false,
  }) => ProviderIcon(
    key: key,
    kind: AgentProviderKind.fromWire(agentId),
    size: size,
    color: color,
    branded: branded,
  );

  final AgentProviderKind kind;
  final double size;
  final Color? color;

  /// When `true`, uses signature subtle brand tint (warm vermilion for
  /// Antigravity, Soyuz teal for Codex, astral monochrome for Grok) instead of
  /// monochrome ink.
  final bool branded;

  static const Color _antigravityDark = Color(0xFFF05A28);
  static const Color _antigravityLight = Color(0xFFDF4619);
  static const Color _codexDark = Color(0xFF10A37F);
  static const Color _codexLight = Color(0xFF0E8A6C);
  static const Color _grokDark = Color(0xFFE6E8EE);
  static const Color _grokLight = Color(0xFF1B1D24);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final resolvedColor = color ?? _defaultColor(context, colors);

    final asset = switch (kind) {
      AgentProviderKind.antigravity => 'assets/icons/providers/antigravity.svg',
      AgentProviderKind.codex => 'assets/icons/providers/openai.svg',
      AgentProviderKind.grok => 'assets/icons/providers/grok.svg',
      AgentProviderKind.custom => null,
    };

    if (asset == null) {
      return Icon(
        PolyglotIcons.terminal,
        size: size,
        color: resolvedColor,
      );
    }

    return SizedBox(
      width: size,
      height: size,
      child: SvgPicture.asset(
        asset,
        width: size,
        height: size,
        fit: BoxFit.contain,
        colorFilter: ColorFilter.mode(resolvedColor, BlendMode.srcIn),
        placeholderBuilder: (_) =>
            Icon(PolyglotIcons.terminal, size: size, color: resolvedColor),
      ),
    );
  }

  /// Brand marks stay fixed regardless of the user's selected UI accent color.
  Color _defaultColor(BuildContext context, PolyglotColors colors) {
    if (!branded) return colors.textPrimary;
    final isDark = context.isDark;
    return switch (kind) {
      AgentProviderKind.antigravity =>
        isDark ? _antigravityDark : _antigravityLight,
      AgentProviderKind.codex => isDark ? _codexDark : _codexLight,
      AgentProviderKind.grok => isDark ? _grokDark : _grokLight,
      AgentProviderKind.custom => colors.textSecondary,
    };
  }
}

/// Crisp vector lightning bolt glyph for Codex Fast mode (replaces raw emoji).
final class FastBoltGlyph extends StatelessWidget {
  const FastBoltGlyph({super.key, required this.color, this.size = 12});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(painter: _FastBoltPainter(color)),
  );
}

final class _FastBoltPainter extends CustomPainter {
  const _FastBoltPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 16.0;
    final path = Path()
      ..moveTo(9.1 * s, 1.6 * s)
      ..lineTo(3.6 * s, 8.8 * s)
      ..lineTo(7.9 * s, 8.8 * s)
      ..lineTo(6.9 * s, 14.4 * s)
      ..lineTo(12.4 * s, 7.2 * s)
      ..lineTo(8.1 * s, 7.2 * s)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _FastBoltPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Crisp vector fork glyph used on `Review with…` and `Fork & Review` sheets.
final class ForkBranchGlyph extends StatelessWidget {
  const ForkBranchGlyph({super.key, required this.color, this.size = 13});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(painter: _ForkBranchPainter(color)),
  );
}

final class _ForkBranchPainter extends CustomPainter {
  const _ForkBranchPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 16.0;
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.35 * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawCircle(Offset(4.5 * s, 3.5 * s), 1.6 * s, p);
    canvas.drawCircle(Offset(11.5 * s, 3.5 * s), 1.6 * s, p);
    canvas.drawCircle(Offset(8.0 * s, 12.5 * s), 1.6 * s, p);
    final stem = Path()
      ..moveTo(4.5 * s, 5.1 * s)
      ..lineTo(4.5 * s, 6.8 * s)
      ..quadraticBezierTo(4.5 * s, 8.6 * s, 6.5 * s, 8.6 * s)
      ..lineTo(9.5 * s, 8.6 * s)
      ..quadraticBezierTo(11.5 * s, 8.6 * s, 11.5 * s, 6.8 * s)
      ..lineTo(11.5 * s, 5.1 * s)
      ..moveTo(8.0 * s, 8.6 * s)
      ..lineTo(8.0 * s, 10.9 * s);
    canvas.drawPath(stem, p);
  }

  @override
  bool shouldRepaint(covariant _ForkBranchPainter oldDelegate) =>
      oldDelegate.color != color;
}
