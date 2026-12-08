import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/app_settings.dart';
import 'polyglot_theme.dart';
import 'website_favicon.dart';

/// Bundled crisp monochrome/brand SVG marks for high-frequency developer,
/// research, design, and collaboration websites (frame-0 offline paint).
abstract final class WebChipBrandIcons {
  /// All registered bundled brand icon IDs.
  static Iterable<String> get ids => _svgPaths.keys;

  static bool hasIcon(String? id) => id != null && _svgPaths.containsKey(id);

  /// Returns an inline SVG string for [iconId] using `currentColor`-style fill,
  /// or `null` if unknown.
  static String? svgMarkup(String iconId) {
    final body = _svgPaths[iconId];
    if (body == null) return null;
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="currentColor">$body</svg>';
  }

  /// Subtle status-safe brand tint for [iconId], keeping colors harmonious in
  /// both Deep Field (dark) and Flight Manual (light) themes.
  static Color? brandColor(String iconId, {required bool isDark}) =>
      switch (iconId) {
        'github' => isDark ? const Color(0xFFE6EDF3) : const Color(0xFF24292F),
        'gitlab' => isDark ? const Color(0xFFFC6D26) : const Color(0xFFE24329),
        'bitbucket' =>
          isDark ? const Color(0xFF4C9AFF) : const Color(0xFF0052CC),
        'codeberg' =>
          isDark ? const Color(0xFF66B2FF) : const Color(0xFF2185D0),
        'huggingface' =>
          isDark ? const Color(0xFFFFD21E) : const Color(0xFFD99B00),
        'pub' => isDark ? const Color(0xFF54C5F8) : const Color(0xFF0175C2),
        'npm' => isDark ? const Color(0xFFEB5757) : const Color(0xFFCB3837),
        'pypi' => isDark ? const Color(0xFF5B9BD5) : const Color(0xFF3775A9),
        'crates' => isDark ? const Color(0xFFF0A868) : const Color(0xFFB75E17),
        'go' => isDark ? const Color(0xFF4DD0E1) : const Color(0xFF00ADD8),
        'mdn' => isDark ? const Color(0xFF8CB4FF) : const Color(0xFF1B1B1B),
        'flutter' =>
          isDark ? const Color(0xFF54C5F8) : const Color(0xFF027DFD),
        'rfc' => isDark ? const Color(0xFFA8B5C9) : const Color(0xFF4B5563),
        'arxiv' => isDark ? const Color(0xFFE57373) : const Color(0xFFB31B1B),
        'stackoverflow' =>
          isDark ? const Color(0xFFF48024) : const Color(0xFFDF6C12),
        'wikipedia' =>
          isDark ? const Color(0xFFDDE2EB) : const Color(0xFF2B2F36),
        'hackernews' =>
          isDark ? const Color(0xFFFF7A2F) : const Color(0xFFE65C00),
        'x' => isDark ? const Color(0xFFE6E8EE) : const Color(0xFF14171A),
        'reddit' => isDark ? const Color(0xFFFF6337) : const Color(0xFFFF4500),
        'youtube' => isDark ? const Color(0xFFFF4E4E) : const Color(0xFFDC2626),
        'figma' => isDark ? const Color(0xFFA259FF) : const Color(0xFF7B3FE4),
        'linear' => isDark ? const Color(0xFF818CF8) : const Color(0xFF5E6AD2),
        'jira' => isDark ? const Color(0xFF4C9AFF) : const Color(0xFF0052CC),
        'notion' => isDark ? const Color(0xFFE5E7EB) : const Color(0xFF1F2328),
        'google-docs' =>
          isDark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB),
        'google-sheets' =>
          isDark ? const Color(0xFF34D399) : const Color(0xFF0F9D58),
        'google-slides' =>
          isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706),
        'google-drive' =>
          isDark ? const Color(0xFF60A5FA) : const Color(0xFF1A73E8),
        'news' => isDark ? const Color(0xFF9CA3AF) : const Color(0xFF4B5563),
        'custom' => isDark ? const Color(0xFF93C5FD) : const Color(0xFF2563EB),
        _ => null,
      };

  static const Map<String, String> _svgPaths = <String, String>{
    'github':
        '<path d="M12 2C6.477 2 2 6.484 2 12.017c0 4.425 2.865 8.18 6.839 9.504.5.092.682-.217.682-.483 0-.237-.008-.868-.013-1.703-2.782.605-3.369-1.343-3.369-1.343-.454-1.158-1.11-1.466-1.11-1.466-.908-.62.069-.608.069-.608 1.003.07 1.53 1.032 1.53 1.032.892 1.53 2.341 1.088 2.91.832.092-.647.35-1.088.636-1.338-2.22-.253-4.555-1.113-4.555-4.951 0-1.093.39-1.988 1.029-2.688-.103-.253-.446-1.272.098-2.65 0 0 .84-.27 2.75 1.026A9.564 9.564 0 0 1 12 6.844a9.59 9.59 0 0 1 2.504.337c1.909-1.296 2.747-1.027 2.747-1.027.546 1.379.202 2.398.1 2.651.64.7 1.028 1.595 1.028 2.688 0 3.848-2.339 4.695-4.566 4.943.359.309.678.92.678 1.855 0 1.338-.012 2.419-.012 2.747 0 .268.18.58.688.482A10.02 10.02 0 0 0 22 12.017C22 6.484 17.522 2 12 2Z"/>',
    'gitlab':
        '<path d="M22.65 14.39 12 22.13 1.35 14.39a.84.84 0 0 1-.3-.94l1.22-3.78 2.44-7.51A.42.42 0 0 1 4.82 2a.43.43 0 0 1 .58 0 .42.42 0 0 1 .11.18l2.44 7.49h8.1l2.44-7.51A.42.42 0 0 1 18.6 2a.43.43 0 0 1 .58 0 .42.42 0 0 1 .11.18l2.44 7.51L23 13.45a.84.84 0 0 1-.35.94Z"/>',
    'bitbucket':
        '<path d="M2.65 3C2.1 3 1.7 3.5 1.8 4.05l2.7 16.25c.1.55.55.95 1.1.95h12.8c.45 0 .85-.35.95-.8l2.85-16.4c.1-.55-.3-1.05-.85-1.05H2.65Zm11.75 11.7H9.65l-1.2-6.2h7.15l-1.2 6.2Z"/>',
    'codeberg':
        '<path d="M12 2.5A9.5 9.5 0 0 0 2.5 12c0 3.7 2.12 6.9 5.21 8.46L11.7 9.9a.35.35 0 0 1 .6 0l4.02 10.55A9.5 9.5 0 0 0 21.5 12 9.5 9.5 0 0 0 12 2.5Z"/>',
    'huggingface':
        '<path d="M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Zm-3.2 6.5a1.3 1.3 0 1 1 0 2.6 1.3 1.3 0 0 1 0-2.6Zm6.4 0a1.3 1.3 0 1 1 0 2.6 1.3 1.3 0 0 1 0-2.6ZM7.6 14.3c.9 1.6 2.5 2.5 4.4 2.5s3.5-.9 4.4-2.5a.75.75 0 0 1 1.3.75C16.5 17.1 14.4 18.3 12 18.3s-4.5-1.2-5.7-3.25a.75.75 0 0 1 1.3-.75Z"/>',
    'pub':
        '<path d="M5.6 5.6 14.4 3l6.6 6.6-2.6 8.8-8.8 2.6L3 14.4 5.6 5.6Zm2.2 2.2-1.7 5.8 4.3 4.3 5.8-1.7 1.7-5.8-4.3-4.3-5.8 1.7Z"/>',
    'npm':
        '<path d="M2 7h20v10H12v2H8v-2H2V7Zm2 2v6h3v-4h2v4h2V9H4Zm8 0v8h2v-2h3V9h-5Zm2 2h1v2h-1v-2Zm4-2v6h2v-4h1v4h1V9h-4Z"/>',
    'pypi':
        '<path d="M12 2 3.5 6.8v10.4L12 22l8.5-4.8V6.8L12 2Zm0 2.3 6.2 3.5-6.2 3.5-6.2-3.5L12 4.3ZM5.5 9.6l5.5 3.1v6.6l-5.5-3.1V9.6Zm13 0v6.6L13 19.3v-6.6l5.5-3.1Z"/>',
    'crates':
        '<path d="M12 2.2 3.2 7.2v9.6l8.8 5 8.8-5V7.2L12 2.2Zm0 2.4 6.4 3.6-2.8 1.6-6.4-3.6L12 4.6Zm-6.8 4.6 6 3.4v6.6l-6-3.4V9.2Zm13.6 0v6.6l-6 3.4v-6.6l6-3.4Z"/>',
    'go':
        '<path d="M4.5 9.5h4.2a1 1 0 1 1 0 2H4.5a1 1 0 1 1 0-2Zm-1.5 3.5h4.5a1 1 0 1 1 0 2H3a1 1 0 1 1 0-2Zm11.2-5.5c3.5 0 6.3 2 6.3 4.8s-2.8 5.2-6.3 5.2c-2.6 0-4.7-1.1-5.6-2.9l2.4-1.2c.5.9 1.6 1.5 3.1 1.5 1.9 0 3.4-1 3.5-2.3h-4.1v-2.1h7c.1.4.2.9.2 1.4 0-2.5-2.8-4.4-6.5-4.4Z"/>',
    'mdn':
        '<path d="M3 4h3.2l2.3 8.1L10.8 4H14v16h-2.6V9.2L9.2 17H7.8L5.6 9.2V20H3V4Zm13.4 0h3.1c1.1 0 1.5.5 1.5 1.5v13c0 1-.4 1.5-1.5 1.5h-3.1V4Zm2.4 2.4v11.2h.2V6.4h-.2Z"/>',
    'flutter':
        '<path d="M14.3 2 4.3 12l3.1 3.1L20.5 2h-6.2Zm0 9.2-5.3 5.3 5.3 5.5h6.2l-5.3-5.4 5.3-5.4h-6.2Z"/>',
    'rfc':
        '<path d="M6 2h9l5 5v15H6V2Zm8 1.8V8h4.2L14 3.8ZM8.5 11v1.8h7V11h-7Zm0 3.6v1.8h7v-1.8h-7Zm0 3.6V20h4.8v-1.8H8.5Z"/>',
    'arxiv':
        '<path d="m5.5 3.5 5.4 7-5.9 9.5 3.2.5 4.2-6.8 4.4 6.8 3.2-.5-6-9.5 5.5-7-3.1-.5-3.9 5.3L8.6 3l-3.1.5Z"/>',
    'stackoverflow':
        '<path d="M17.3 19.2v-5h1.8v6.8H4.9v-6.8h1.8v5h10.6Zm-9.1-1.9h7.6v-1.8H8.2v1.8Zm.4-3.7 7.4 1.5.4-1.8-7.4-1.5-.4 1.8Zm1.2-3.5 6.8 3.2.8-1.6-6.8-3.2-.8 1.6Zm2.2-3.1 5.8 4.8 1.2-1.4-5.8-4.8-1.2 1.4ZM15.5 2.5 14 3.6l4.4 6 1.5-1.1-4.4-6Z"/>',
    'wikipedia':
        '<path d="M3 5h4.2v1.4l-1.1.3 2.5 7.4 1.9-4.5-1.2-2.9-1-.3V5h4.3v1.4l-1 .3 1.1 2.6 1.2-2.6-1-.3V5H17v1.4l-1.1.3-1.8 4.1 1.4 3.3 2.6-7.4-1.1-.3V5H21v1.4l-1.2.3-4.1 11.8h-1.2l-2.3-5.4-2.5 5.4H8.5L4.3 6.7 3 6.4V5Z"/>',
    'hackernews':
        '<path d="M3 3h18v18H3V3Zm4.8 4.2 3.5 6.4V17h1.5v-3.4l3.5-6.4h-1.7L12 12.1 9.5 7.2H7.8Z"/>',
    'x':
        '<path d="M18.244 2.25h3.308l-7.227 8.26 8.502 11.24H16.17l-5.214-6.817L4.99 21.75H1.68l7.73-8.835L1.254 2.25H8.08l4.713 6.231 5.45-6.231Zm-1.161 17.52h1.833L7.084 4.126H5.117L17.083 19.77Z"/>',
    'reddit':
        '<path d="M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20Zm5.8 11.2c.1.3.1.6.1.9 0 2.7-3.1 4.9-6.9 4.9s-6.9-2.2-6.9-4.9c0-.3 0-.6.1-.9a1.5 1.5 0 1 1 2.1-2.1 8.4 8.4 0 0 1 4.1-1.3l.9-3.9a.5.5 0 0 1 .6-.4l2.9.6a1.1 1.1 0 1 1-.2 1l-2.3-.5-.7 3.2a8.4 8.4 0 0 1 4.1 1.3 1.5 1.5 0 1 1 2.1 2.1Zm-8.4.4a1.1 1.1 0 1 0 0 2.2 1.1 1.1 0 0 0 0-2.2Zm5.2 0a1.1 1.1 0 1 0 0 2.2 1.1 1.1 0 0 0 0-2.2Zm-5.1 3.6c.7.5 1.6.8 2.5.8s1.8-.3 2.5-.8a.5.5 0 1 1 .6.8c-.9.7-2 1-3.1 1s-2.2-.3-3.1-1a.5.5 0 1 1 .6-.8Z"/>',
    'youtube':
        '<path d="M21.6 7.2a2.7 2.7 0 0 0-1.9-1.9C18 4.8 12 4.8 12 4.8s-6 0-7.7.5a2.7 2.7 0 0 0-1.9 1.9C2 8.9 2 12 2 12s0 3.1.4 4.8a2.7 2.7 0 0 0 1.9 1.9c1.7.5 7.7.5 7.7.5s6 0 7.7-.5a2.7 2.7 0 0 0 1.9-1.9c.4-1.7.4-4.8.4-4.8s0-3.1-.4-4.8ZM10 15.2V8.8l5.2 3.2-5.2 3.2Z"/>',
    'figma':
        '<path d="M8.5 2A3.5 3.5 0 0 0 8.5 9H12V2H8.5Zm0 7a3.5 3.5 0 0 0 0 7H12V9H8.5Zm0 7a3.5 3.5 0 1 0 3.5 3.5V16H8.5ZM12 2v7h3.5a3.5 3.5 0 1 0 0-7H12Zm3.5 7a3.5 3.5 0 1 0 0 7 3.5 3.5 0 0 0 0-7Z"/>',
    'linear':
        '<path d="M3.1 14.3 9.7 20.9A9.5 9.5 0 0 1 3.1 14.3Zm-.6-3.2 10.4 10.4c-.7.1-1.4.2-2.2.1L2.4 13.3c-.1-.7 0-1.5.1-2.2Zm1.1-2.9 12.2 12.2c-.5.3-1 .6-1.6.8L2.8 9.8c.2-.6.5-1.1.8-1.6Zm1.8-2.3 12.7 12.7c-.4.4-.8.7-1.2 1L4.4 7.1c.3-.4.6-.8 1-1.2ZM12 2.5a9.5 9.5 0 0 1 8.4 13.9L7.6 3.6A9.4 9.4 0 0 1 12 2.5Z"/>',
    'jira':
        '<path d="M21.2 11.4 12.6 2.8 11.8 2l-6.4 6.4-2.6 2.6a.9.9 0 0 0 0 1.2l5.8 5.8 3.2 3.2 6.4-6.4.1-.1 2.9-2.9a.9.9 0 0 0 0-1.2Zm-9.4 3.4-2.8-2.8 2.8-2.8 2.8 2.8-2.8 2.8Z"/>',
    'notion':
        '<path d="M4.5 4.2 16 3.3c1-.1 1.3.2 1.9.7l2.5 1.8c.4.3.5.5.5.9v12.5c0 .8-.3 1.3-1.3 1.4l-12.5.8c-.8 0-1.2-.1-1.6-.6l-2.3-3c-.4-.5-.5-.9-.5-1.5V5.7c0-.7.3-1.4 1.8-1.5Zm2.8 4.4v8.2h1.9v-5.7l4.3 5.7h1.9V8.6h-1.9v5.4l-4.1-5.4H7.3Z"/>',
    'google-docs':
        '<path d="M6 2h8l5 5v15H6V2Zm7.5 1.8V8h4.2L13.5 3.8ZM8.5 11v1.8h7V11h-7Zm0 3.4v1.8h7v-1.8h-7Zm0 3.4v1.8h4.5v-1.8H8.5Z"/>',
    'google-sheets':
        '<path d="M6 2h8l5 5v15H6V2Zm7.5 1.8V8h4.2L13.5 3.8ZM8.5 11v8.2h7V11h-7Zm1.6 1.6h1.6v1.6h-1.6v-1.6Zm3.2 0h.6v1.6h-.6v-1.6Zm-3.2 3.2h1.6v1.8h-1.6v-1.8Zm3.2 0h.6v1.8h-.6v-1.8Z"/>',
    'google-slides':
        '<path d="M6 2h8l5 5v15H6V2Zm7.5 1.8V8h4.2L13.5 3.8ZM8.5 11.5v7h7v-7h-7Zm1.7 1.7h3.6v3.6h-3.6v-3.6Z"/>',
    'google-drive':
        '<path d="M8.8 3h6.4l6.3 11h-6.4L8.8 3ZM7.6 5.1 1.5 15.8 4.7 21h6.2l3.1-5.2L7.6 5.1ZM12.3 15.5h9.2L18.4 21H9.2l3.1-5.5Z"/>',
    'news':
        '<path d="M3 5h14v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5Zm16 3h2v10a3 3 0 0 1-3 3h-1.2c.7-.5 1.2-1.4 1.2-2.4V8ZM6 8v4h8V8H6Zm0 6v1.6h8V14H6Zm0 3v1.6h5V17H6Z"/>',
    'custom':
        '<path d="M12 2.5 14.7 8l6.1.9-4.4 4.3 1 6.1L12 16.4l-5.4 2.9 1-6.1-4.4-4.3 6.1-.9L12 2.5Z"/>',
  };
}

/// Renders the leading icon for a website chip, layering bundled crisp offline
/// SVGs over [WebsiteFavicon] according to [iconMode].
final class WebChipIcon extends StatelessWidget {
  const WebChipIcon({
    super.key,
    required this.urlOrHost,
    this.brandIconId,
    this.customIconSvg,
    this.preserveCustomIconColors = false,
    this.size = 13,
    this.borderRadius = 3,
    this.iconPreference = WebChipIconPreference.liveFaviconFirst,
    this.fallbackIcon = Icons.language_rounded,
    this.fallbackColor,
    this.overrideColor,
  });

  final String urlOrHost;
  final String? brandIconId;
  final String? customIconSvg;
  final bool preserveCustomIconColors;
  final double size;
  final double borderRadius;
  final WebChipIconPreference iconPreference;
  final IconData fallbackIcon;
  final Color? fallbackColor;
  final Color? overrideColor;

  Widget _buildCustomSvg(BuildContext context, PolyglotColors colors) {
    final tint =
        overrideColor ??
        (iconPreference == WebChipIconPreference.minimalMonochrome
            ? (fallbackColor ?? colors.textMuted)
            : (fallbackColor ?? colors.textSecondary));
    final keepOriginalColors =
        preserveCustomIconColors &&
        iconPreference != WebChipIconPreference.minimalMonochrome;
    return SizedBox(
      width: size,
      height: size,
      child: SvgPicture.string(
        customIconSvg!,
        width: size,
        height: size,
        fit: BoxFit.contain,
        colorFilter: keepOriginalColors
            ? null
            : ColorFilter.mode(tint, BlendMode.srcIn),
        placeholderBuilder: (_) =>
            Icon(fallbackIcon, size: size, color: tint),
      ),
    );
  }

  Widget _buildBundledSvg(BuildContext context, PolyglotColors colors) {
    final id = brandIconId;
    final markup = id != null ? WebChipBrandIcons.svgMarkup(id) : null;
    if (markup == null) {
      return Icon(
        fallbackIcon,
        size: size,
        color: overrideColor ?? fallbackColor ?? colors.textMuted,
      );
    }
    final Color tint;
    if (overrideColor != null) {
      tint = overrideColor!;
    } else if (iconPreference == WebChipIconPreference.minimalMonochrome) {
      tint = fallbackColor ?? colors.textMuted;
    } else {
      tint =
          WebChipBrandIcons.brandColor(id!, isDark: context.isDark) ??
          fallbackColor ??
          colors.textSecondary;
    }
    return SizedBox(
      width: size,
      height: size,
      child: SvgPicture.string(
        markup,
        width: size,
        height: size,
        fit: BoxFit.contain,
        colorFilter: ColorFilter.mode(tint, BlendMode.srcIn),
        placeholderBuilder: (_) =>
            Icon(fallbackIcon, size: size, color: tint),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    if (customIconSvg != null && customIconSvg!.trim().isNotEmpty) {
      return _buildCustomSvg(context, colors);
    }
    final hasBundled = WebChipBrandIcons.hasIcon(brandIconId);

    switch (iconPreference) {
      case WebChipIconPreference.minimalMonochrome:
        return _buildBundledSvg(context, colors);
      case WebChipIconPreference.bundledSvgFirst:
        if (hasBundled) {
          return _buildBundledSvg(context, colors);
        }
        return WebsiteFavicon(
          urlOrHost: urlOrHost,
          size: size,
          borderRadius: borderRadius,
          fallbackIcon: fallbackIcon,
          fallbackColor: overrideColor ?? fallbackColor,
        );
      case WebChipIconPreference.liveFaviconFirst:
        return WebsiteFavicon(
          urlOrHost: urlOrHost,
          size: size,
          borderRadius: borderRadius,
          fallbackIcon: fallbackIcon,
          fallbackColor: overrideColor ?? fallbackColor,
          fallbackWidget: hasBundled
              ? _buildBundledSvg(context, colors)
              : null,
        );
    }
  }
}
