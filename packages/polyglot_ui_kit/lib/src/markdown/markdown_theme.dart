import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';

import '../design/polyglot_theme.dart';

/// Builds Polyglot's Aerospace [GptMarkdownThemeData] and
/// [GptMarkdownStyleSheet] (`Newsreader` headings, `Inter` prose,
/// `JetBrainsMono` code, border-diet tonal surfaces).
abstract final class PolyglotMarkdownTheme {
  static const int _maxCacheEntries = 32;
  static final Map<(bool, int, int, int), GptMarkdownThemeData> _cache =
      <(bool, int, int, int), GptMarkdownThemeData>{};

  static GptMarkdownThemeData themeData(
    BuildContext context, {
    required PolyglotColors colors,
    required bool isDark,
  }) {
    final key = (
      isDark,
      colors.accentPrimary.toARGB32(),
      colors.bgCanvas.toARGB32(),
      colors.textPrimary.toARGB32(),
    );
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      return cached;
    }
    final built = _buildThemeData(colors: colors, isDark: isDark);
    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = built;
    return built;
  }

  static GptMarkdownThemeData _buildThemeData({
    required PolyglotColors colors,
    required bool isDark,
  }) => GptMarkdownThemeData(
    brightness: isDark ? Brightness.dark : Brightness.light,
    highlightColor: colors.bgSubtle,
    h1: PolyglotTypography.heading(colors.textPrimary, size: 21.0),
    h2: PolyglotTypography.heading(colors.textPrimary, size: 18.0),
    h3: PolyglotTypography.heading(colors.textPrimary, size: 15.5),
    h4: PolyglotTypography.heading(colors.textPrimary, size: 14.5),
    h5: PolyglotTypography.heading(colors.textSecondary, size: 13.5),
    h6: PolyglotTypography.heading(colors.textMuted, size: 13.0),
    hrLineThickness: 1,
    hrLineColor: colors.borderSubtle,
    hrLinePadding: const EdgeInsets.symmetric(vertical: 10),
    linkColor: colors.accentPrimary,
    linkHoverColor: colors.accentSecondary,
    autoAddDividerLineAfterH1: false,
    inlineCode: InlineCodeStyle(
      fontFamily: PolyglotTypography.packagedMonoFamily,
      fontFamilyFallback: PolyglotTypography.cjkFallback,
      fontSizeFactor: 0.86,
      fontWeight: FontWeight.w500,
      color: PolyglotTypography.inlineCodeForeground(isDark: isDark),
      backgroundColor: PolyglotTypography.inlineCodeBackground(isDark: isDark),
      borderColor: PolyglotTypography.inlineCodeBorder(isDark: isDark),
      borderWidth: 1,
      borderRadius: const Radius.circular(5),
      // Compact pill padding so inline code renders as one contiguous
      // TextSpan (no surrounding WidgetSpan spacers that fragment selection)
      // while staying cleanly separated from adjacent CJK glyphs.
      padding: const EdgeInsets.symmetric(horizontal: 2.5, vertical: 1.0),
    ),
    styleSheet: GptMarkdownStyleSheet(
      blockSpacing: 12,
      blockQuote: BlockQuoteStyle(
        barColor: colors.accentSecondary.withValues(alpha: 0.72),
        barWidth: 2.5,
      ),
      list: ListStyle(
        bulletSize: 5,
        bulletColor: colors.accentSecondary.withValues(alpha: 0.85),
        markerTextStyle: PolyglotTypography.mono(
          colors.textMuted,
          size: 12.5,
          weight: FontWeight.w500,
          height: 1.72,
        ),
        indent: 6,
        gapAfterMarker: 8,
      ),
      link: LinkStyle(
        color: colors.accentPrimary,
        hoverColor: colors.accentSecondary,
        decoration: TextDecoration.underline,
      ),
      table: TableStyle(
        overflow: TableOverflow.scroll,
        borderColor: colors.borderSubtle,
        headerBackground: colors.bgSubtle,
        headerTextStyle: PolyglotTypography.body(
          colors.textPrimary,
          size: 12.5,
          weight: FontWeight.w600,
        ),
      ),
      latex: const LatexStyle(
        padding: EdgeInsets.symmetric(vertical: 8),
        scrollBlockHorizontally: true,
      ),
    ),
  );
}
