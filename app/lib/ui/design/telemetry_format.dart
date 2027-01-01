import 'dart:ui' show Color;

/// Compact human-readable token formatter (`840`, `14.2k`, `200k`, `1.2M`).
String formatCompactTokens(int count) {
  if (count >= 1000000) {
    final m = count / 1000000;
    return '${m.toStringAsFixed(count % 1000000 == 0 ? 0 : 1)}M';
  }
  if (count >= 1000) {
    final k = count / 1000;
    return '${k.toStringAsFixed(count >= 100000 || count % 1000 == 0 ? 0 : 1)}k';
  }
  return '$count';
}

/// Formats an assistant turn duration in milliseconds for Aerospace telemetry
/// footers and status readouts (`420ms`, `3.4s`, `2m 15s`, `1h 5m`).
String formatTurnDuration(int ms) {
  if (ms < 1000) return '${ms}ms';
  if (ms < 59950) {
    return '${(ms / 1000.0).toStringAsFixed(1)}s';
  }
  final totalSeconds = (ms / 1000).round();
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  if (minutes < 60) {
    return seconds == 0 ? '${minutes}m' : '${minutes}m ${seconds}s';
  }
  final hours = minutes ~/ 60;
  final remMinutes = minutes % 60;
  return remMinutes == 0 ? '${hours}h' : '${hours}h ${remMinutes}m';
}

/// Accessible aerospace semantic colors for last-turn token makeup categories
/// across both Dark ("Deep Field") and Light ("Flight Manual") themes.
abstract final class TokenMakeupColors {
  static Color input(bool isDark) =>
      isDark ? const Color(0xFF3B82F6) : const Color(0xFF2563EB);

  static Color cached(bool isDark) =>
      isDark ? const Color(0xFF06B6D4) : const Color(0xFF0891B2);

  static Color thought(bool isDark) =>
      isDark ? const Color(0xFFA855F7) : const Color(0xFF7C3AED);

  static Color output(bool isDark) =>
      isDark ? const Color(0xFF22C55E) : const Color(0xFF16A34A);
}
