import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'glow_layer.dart';

/// Semantic icon registry (centralized now so M5 custom icon packs swap cleanly).
abstract final class PolyglotIcons {
  static const IconData sidebar = Icons.view_sidebar_outlined;
  static const IconData contextPanel = Icons.vertical_split_outlined;
  static const IconData search = Icons.search_rounded;
  static const IconData newSession = Icons.add_rounded;
  static const IconData folder = Icons.folder_outlined;
  static const IconData folderOff = Icons.folder_off_outlined;
  static const IconData file = Icons.insert_drive_file_outlined;
  static const IconData chevronUp = Icons.keyboard_arrow_up_rounded;
  static const IconData chevronDown = Icons.keyboard_arrow_down_rounded;
  static const IconData chevronRight = Icons.keyboard_arrow_right_rounded;
  static const IconData send = Icons.arrow_upward_rounded;
  static const IconData stop = Icons.stop_rounded;
  static const IconData copy = Icons.content_copy_rounded;
  static const IconData check = Icons.check_rounded;
  static const IconData settings = Icons.tune_rounded;
  static const IconData close = Icons.close_rounded;
  static const IconData terminal = Icons.terminal_rounded;
  static const IconData alert = Icons.error_outline_rounded;
  static const IconData refresh = Icons.refresh_rounded;
  static const IconData clear = Icons.delete_sweep_outlined;
  static const IconData spark = Icons.auto_awesome_outlined;
  static const IconData shield = Icons.verified_user_outlined;
  static const IconData diff = Icons.difference_outlined;
  static const IconData plan = Icons.checklist_rounded;
  static const IconData changes = Icons.description_outlined;
  static const IconData usage = Icons.data_usage_rounded;
  static const IconData openInNew = Icons.open_in_new_rounded;
  static const IconData folderOpen = Icons.folder_open_rounded;
  static const IconData edit = Icons.edit_outlined;
  static const IconData read = Icons.visibility_outlined;
  static const IconData mode = Icons.layers_outlined;
  static const IconData wrapText = Icons.wrap_text_rounded;
  static const IconData compact = Icons.compress_rounded;
  static const IconData speed = Icons.speed_rounded;
  static const IconData remoteNode = Icons.satellite_alt_rounded;
  static const IconData delete = Icons.delete_outline_rounded;
  static const IconData webhook = Icons.webhook_rounded;
}

/// Signature Aerospace Supernova-Compass emblem (vector CustomPainter, sharp at any DPI).
final class SupernovaCompassMark extends StatelessWidget {
  const SupernovaCompassMark({
    super.key,
    required this.accentColor,
    required this.goldColor,
    this.size = 34,
  });

  final Color accentColor;
  final Color goldColor;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(
      painter: _SupernovaCompassPainter(
        accentColor: accentColor,
        goldColor: goldColor,
      ),
    ),
  );
}

final class _SupernovaCompassPainter extends CustomPainter {
  const _SupernovaCompassPainter({
    required this.accentColor,
    required this.goldColor,
  });

  final Color accentColor;
  final Color goldColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide * 0.42;

    // Fine orbital ring
    final ringPaint = Paint()
      ..color = goldColor.withValues(alpha: 0.48)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1;
    canvas.drawCircle(center, radius, ringPaint);

    // 4-point supernova star
    final outer = size.shortestSide * 0.30;
    final inner = size.shortestSide * 0.065;
    final starPath = Path()
      ..moveTo(center.dx, center.dy - outer)
      ..lineTo(center.dx + inner, center.dy - inner)
      ..lineTo(center.dx + outer, center.dy)
      ..lineTo(center.dx + inner, center.dy + inner)
      ..lineTo(center.dx, center.dy + outer)
      ..lineTo(center.dx - inner, center.dy + inner)
      ..lineTo(center.dx - outer, center.dy)
      ..lineTo(center.dx - inner, center.dy - inner)
      ..close();
    canvas.drawPath(starPath, Paint()..color = accentColor);

    // Orbiting satellite / Kapton gold point at 45 degrees top-right
    final angle = -math.pi / 4;
    final sat = Offset(
      center.dx + radius * math.cos(angle),
      center.dy + radius * math.sin(angle),
    );
    canvas.drawCircle(
      sat,
      size.shortestSide * 0.06,
      Paint()..color = goldColor,
    );
  }

  @override
  bool shouldRepaint(_SupernovaCompassPainter oldDelegate) =>
      oldDelegate.accentColor != accentColor ||
      oldDelegate.goldColor != goldColor;
}

/// Crisp 4-point Kapton-gold star marker used for collapsible Thought rows,
/// carrying a soft pinpoint starlight bloom when the Glow Layer is enabled.
final class CelestialStarMark extends StatelessWidget {
  const CelestialStarMark({
    super.key,
    required this.color,
    this.size = 12,
    this.glow = true,
  });

  final Color color;
  final double size;
  final bool glow;

  @override
  Widget build(BuildContext context) => PolyglotGlowLayer(
    color: color,
    active: glow,
    style: PolyglotGlowStyle.pinpoint,
    radius: size * 0.72,
    darkOpacity: 0.28,
    lightOpacity: 0.16,
    child: SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _Star4Painter(color)),
    ),
  );
}

final class _Star4Painter extends CustomPainter {
  const _Star4Painter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final o = size.shortestSide * 0.45;
    final i = size.shortestSide * 0.13;
    final path = Path()
      ..moveTo(c.dx, c.dy - o)
      ..lineTo(c.dx + i, c.dy - i)
      ..lineTo(c.dx + o, c.dy)
      ..lineTo(c.dx + i, c.dy + i)
      ..lineTo(c.dx, c.dy + o)
      ..lineTo(c.dx - i, c.dy + i)
      ..lineTo(c.dx - o, c.dy)
      ..lineTo(c.dx - i, c.dy - i)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_Star4Painter oldDelegate) => oldDelegate.color != color;
}
