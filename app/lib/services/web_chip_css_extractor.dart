import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Core CSS visual tokens extracted directly from a target website's live HTML
/// (`<meta name="theme-color">`, inline `<style>`) and/or first same-origin
/// stylesheet (pure static CSS parsing — zero JavaScript execution).
///
/// Uses raw ARGB integers so this stays strictly in the UI-free `services/`
/// layer and can be cached per origin across interactive chip popovers.
@immutable
final class WebChipExtractedCssTokens {
  const WebChipExtractedCssTokens({
    required this.origin,
    this.themeColorLightArgb,
    this.themeColorDarkArgb,
    this.backgroundArgb,
    this.headerBgArgb,
    this.borderArgb,
    this.textPrimaryArgb,
    this.textMutedArgb,
    this.accentArgb,
    this.borderRadiusPx,
    this.prefersSerifTitle = false,
    this.isNaturallyDark = false,
    this.sourceLabel = 'Live CSS',
  });

  final String origin;
  final int? themeColorLightArgb;
  final int? themeColorDarkArgb;
  final int? backgroundArgb;
  final int? headerBgArgb;
  final int? borderArgb;
  final int? textPrimaryArgb;
  final int? textMutedArgb;
  final int? accentArgb;
  final double? borderRadiusPx;
  final bool prefersSerifTitle;
  final bool isNaturallyDark;
  final String sourceLabel;

  bool get hasUsableSignal =>
      themeColorLightArgb != null ||
      themeColorDarkArgb != null ||
      accentArgb != null ||
      headerBgArgb != null ||
      backgroundArgb != null;

  /// Picks the best available brand/accent color from extracted CSS tokens.
  int? get primaryAccentArgb =>
      accentArgb ??
      _preferSaturated(themeColorLightArgb, headerBgArgb) ??
      themeColorDarkArgb;

  static int? _preferSaturated(int? a, int? b) {
    if (a == null) return b;
    if (b == null) return a;
    return _saturationOf(a) >= _saturationOf(b) ? a : b;
  }

  static double _saturationOf(int argb) {
    final r = ((argb >> 16) & 0xFF) / 255.0;
    final g = ((argb >> 8) & 0xFF) / 255.0;
    final b = (argb & 0xFF) / 255.0;
    final mx = math.max(r, math.max(g, b));
    final mn = math.min(r, math.min(g, b));
    if (mx == 0) return 0;
    return (mx - mn) / mx;
  }
}

/// Safe, fast, zero-JS static HTML & CSS token analyzer that extracts a target
/// website's real design tokens (`theme-color`, `:root` CSS custom properties,
/// `body`/`header`/`button`/`a` colors, border radius, and serif/sans signal)
/// so Polyglot can reproduce any website's native card style locally.
abstract final class WebChipCssExtractor {
  /// Maximum bytes scanned from HTML or CSS to keep extraction sub-millisecond.
  static const int maxScanBytes = 160 * 1024;

  /// Returns `true` when [uri] (or its resolved built-in [presetId]) already
  /// has a statically baked site-native card theme (all 25 built-in websites),
  /// allowing runtime enrichment to skip live CSS parsing & external stylesheet
  /// fetches for instant performance.
  static bool hasStaticBuiltInTheme(Uri uri, {String? presetId}) {
    if (presetId != null &&
        _staticThemedPresetIds.contains(presetId.trim().toLowerCase())) {
      return true;
    }
    final host = uri.host.trim().toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    return _staticThemedHosts.contains(host) ||
        host.startsWith('gitlab.') ||
        host.startsWith('jira.') ||
        host.endsWith('.atlassian.net') ||
        host.endsWith('.wikipedia.org') ||
        host.endsWith('.stackexchange.com') ||
        host.endsWith('.notion.site') ||
        host.endsWith('.flutter.dev') ||
        host.endsWith('.dart.dev');
  }

  static const Set<String> _staticThemedPresetIds = <String>{
    'github',
    'gitlab',
    'bitbucket',
    'codeberg',
    'huggingface',
    'pub-dev',
    'pub_dev',
    'npm',
    'pypi',
    'crates-io',
    'crates_io',
    'pkg-go-dev',
    'pkg_go_dev',
    'mdn',
    'flutter-dart-docs',
    'rfc-ietf',
    'arxiv',
    'stackoverflow',
    'wikipedia',
    'hackernews',
    'x-twitter',
    'reddit',
    'youtube',
    'figma',
    'linear',
    'jira',
    'notion',
    'google-workspace',
  };

  static const Set<String> _staticThemedHosts = <String>{
    'github.com',
    'gist.github.com',
    'gitlab.com',
    'bitbucket.org',
    'codeberg.org',
    'huggingface.co',
    'hf.co',
    'pub.dev',
    'npmjs.com',
    'pypi.org',
    'crates.io',
    'docs.rs',
    'pkg.go.dev',
    'developer.mozilla.org',
    'flutter.dev',
    'dart.dev',
    'datatracker.ietf.org',
    'rfc-editor.org',
    'arxiv.org',
    'stackoverflow.com',
    'news.ycombinator.com',
    'x.com',
    'twitter.com',
    'reddit.com',
    'youtube.com',
    'youtu.be',
    'figma.com',
    'linear.app',
    'notion.so',
    'notion.com',
    'docs.google.com',
    'drive.google.com',
  };

  /// Extracts visual tokens from raw [html] plus optional external [cssText].
  static WebChipExtractedCssTokens? extract({
    required Uri pageUri,
    required String html,
    String? cssText,
  }) {
    final htmlSlice = html.length > 64 * 1024
        ? html.substring(0, 64 * 1024)
        : html;

    // 1. Parse <meta name="theme-color"> (light, dark, or default) & TileColor.
    int? themeLight;
    int? themeDark;
    int? themeDefault;
    for (final match in RegExp(
      r'<meta\b[^>]*>',
      caseSensitive: false,
    ).allMatches(htmlSlice)) {
      final tag = match.group(0)!;
      final name = _attr(tag, 'name')?.toLowerCase();
      if (name != 'theme-color' && name != 'msapplication-tilecolor') continue;
      final content = _attr(tag, 'content');
      final argb = parseCssColor(content);
      if (argb == null) continue;
      final media = _attr(tag, 'media')?.toLowerCase() ?? '';
      if (media.contains('dark')) {
        themeDark ??= argb;
      } else if (media.contains('light')) {
        themeLight ??= argb;
      } else {
        themeDefault ??= argb;
      }
    }
    themeLight ??= themeDefault;

    // 2. Collect inline <style> blocks + optional external stylesheet.
    final cssBuffer = StringBuffer();
    for (final m in RegExp(
      r'<style\b[^>]*>([\s\S]*?)</style>',
      caseSensitive: false,
    ).allMatches(htmlSlice)) {
      cssBuffer.writeln(m.group(1)!);
    }
    var usedExternalCss = false;
    if (cssText != null && cssText.isNotEmpty) {
      usedExternalCss = true;
      cssBuffer.writeln(
        cssText.length > maxScanBytes
            ? cssText.substring(0, maxScanBytes)
            : cssText,
      );
    }
    final combinedCss = cssBuffer.toString();

    // 3. Parse CSS custom properties (--var: val) and resolve 1-hop var(--ref).
    final rawVars = <String, String>{};
    for (final m in RegExp(
      r'(--[a-zA-Z0-9_-]{2,64})\s*:\s*([^;}{]{1,90})',
    ).allMatches(combinedCss)) {
      final k = m.group(1)!.toLowerCase();
      final v = m.group(2)!.trim();
      rawVars.putIfAbsent(k, () => v);
    }

    String? resolveVarValue(String? raw) {
      if (raw == null) return null;
      final trimmed = raw.trim();
      final varMatch = RegExp(
        r'^var\(\s*(--[a-zA-Z0-9_-]+)(?:\s*,\s*([^)]+))?\s*\)$',
      ).firstMatch(trimmed);
      if (varMatch == null) return trimmed;
      final refKey = varMatch.group(1)!.toLowerCase();
      return rawVars[refKey] ?? varMatch.group(2)?.trim();
    }

    int? pickVarColor(List<RegExp> patterns, {bool requireChromatic = false}) {
      for (final rx in patterns) {
        for (final entry in rawVars.entries) {
          if (!rx.hasMatch(entry.key)) continue;
          final resolved = resolveVarValue(entry.value);
          final argb = parseCssColor(resolved);
          if (argb == null) continue;
          if ((argb >>> 24) < 0xB0) continue; // skip near-transparent overlays
          if (requireChromatic && _isNeutralGray(argb)) continue;
          return argb;
        }
      }
      return null;
    }

    // 4. Parse key structural rule blocks (body, :root, header, #header, a, h1).
    final bodyBlock = _firstRuleBlock(combinedCss, r'(?:^|[\s},])(?:body|html)\s*\{([^}]{1,900})\}');
    final headerBlock = _firstRuleBlock(
      combinedCss,
      r'(?:^|[\s},])(?:header|#header|\.site-header|\.navbar|\.topbar)\s*\{([^}]{1,700})\}',
    );
    final linkBlock = _firstRuleBlock(combinedCss, r'(?:^|[\s},])a\s*\{([^}]{1,400})\}');
    final h1Block = _firstRuleBlock(combinedCss, r'(?:^|[\s},])h1(?:\.[a-zA-Z0-9_-]+)?\s*\{([^}]{1,500})\}');

    int? propColor(String? block, String prop) {
      if (block == null) return null;
      final m = RegExp(
        '(?:^|;)\\s*$prop\\s*:\\s*([^;}{]{1,80})',
        caseSensitive: false,
      ).firstMatch(block);
      if (m == null) return null;
      return parseCssColor(resolveVarValue(m.group(1)));
    }

    final bgColor =
        pickVarColor(<RegExp>[
          RegExp(r'^--(?:bg|background)-?color-?(?:default|primary|canvas|page|body)$'),
          RegExp(r'^--(?:color-)?bg-?(?:default|primary|canvas|panel|page)$'),
          RegExp(r'^--(?:gl|pub|ds|app)-background-?color-?default$'),
          RegExp(r'^--(?:background|bg|surface|canvas)$'),
        ]) ??
        propColor(bodyBlock, 'background-color') ??
        propColor(bodyBlock, 'background');

    final headerBg =
        pickVarColor(<RegExp>[
          RegExp(r'header.*(?:bg|background)'),
          RegExp(r'navbar.*(?:bg|background)'),
          RegExp(r'^--(?:bg|background)-?color-?(?:muted|subtle|secondary)$'),
          RegExp(r'^--(?:color-)?bg-?(?:secondary|subtle|muted|elevated)$'),
        ]) ??
        propColor(headerBlock, 'background-color') ??
        propColor(headerBlock, 'background');

    final borderColor = pickVarColor(<RegExp>[
      RegExp(r'^--border-?color-?(?:default|primary|subtle|muted)$'),
      RegExp(r'^--(?:color|gl|pub)-border(?:-?color)?-?(?:default|primary|subtle)$'),
      RegExp(r'^--border$'),
    ]);

    final textPrimary =
        pickVarColor(<RegExp>[
          RegExp(r'^--(?:fg|text)-?color-?(?:default|primary)$'),
          RegExp(r'^--(?:color|gl|pub)-text(?:-?color)?-?(?:default|primary)$'),
          RegExp(r'^--(?:foreground|text|ink)$'),
        ]) ??
        propColor(bodyBlock, 'color');

    final textMuted = pickVarColor(<RegExp>[
      RegExp(r'^--(?:fg|text)-?color-?(?:muted|subtle|secondary)$'),
      RegExp(r'^--(?:color|gl|pub)-text(?:-?color)?-?(?:muted|subtle|secondary)$'),
      RegExp(r'^--muted-foreground$'),
    ]);

    final accentColor =
        pickVarColor(
          <RegExp>[
            RegExp(r'button-?primary.*(?:bg|background)'),
            RegExp(r'^--(?:bg|color)-?(?:accent|brand|primary)-?(?:emphasis|bg|default|500)?$'),
            RegExp(r'^--(?:primary|accent|brand)(?:-?color)?$'),
            RegExp(r'^--(?:fg|link)-?(?:accent|color|text-color)$'),
          ],
          requireChromatic: true,
        ) ??
        _chromaticOnly(propColor(linkBlock, 'color')) ??
        _chromaticOnly(themeLight);

    // 5. Border radius heuristic from CSS vars or card/button rules.
    double? radiusPx;
    for (final entry in rawVars.entries) {
      if (entry.key.contains('radius') && !entry.key.contains('full')) {
        final parsed = _parseCssPx(resolveVarValue(entry.value));
        if (parsed != null && parsed >= 0 && parsed <= 20) {
          radiusPx = parsed.clamp(2.0, 14.0);
          break;
        }
      }
    }

    // 6. Editorial serif title detection.
    final fontSample = '${h1Block ?? ''} ${bodyBlock ?? ''}'.toLowerCase();
    final serifMatch = RegExp(
      r'font-family\s*:[^;]*(?:georgia|times|garamond|merriweather|playfair|newsreader|lora|source\s+serif|(?<!sans-)serif)',
    ).hasMatch(fontSample);

    // 7. Determine natural surface polarity (dark-first vs light-first).
    final polarityProbe = bgColor ?? themeLight ?? themeDark;
    final naturallyDark =
        polarityProbe != null && relativeLuminance(polarityProbe) < 0.14;

    final origin = '${pageUri.scheme}://${pageUri.host}';
    final tokens = WebChipExtractedCssTokens(
      origin: origin,
      themeColorLightArgb: themeLight,
      themeColorDarkArgb: themeDark,
      backgroundArgb: bgColor,
      headerBgArgb: headerBg,
      borderArgb: borderColor,
      textPrimaryArgb: textPrimary,
      textMutedArgb: textMuted,
      accentArgb: accentColor,
      borderRadiusPx: radiusPx,
      prefersSerifTitle: serifMatch,
      isNaturallyDark: naturallyDark,
      sourceLabel: usedExternalCss ? 'Live Stylesheet CSS' : 'Live Page CSS',
    );
    return tokens.hasUsableSignal ? tokens : null;
  }

  /// Finds the best primary stylesheet URL in [html] for lightweight token
  /// extraction (skipping Google Fonts, print sheets, and cookie widgets).
  static Uri? findPrimaryStylesheetUri(Uri pageUri, String html) {
    final head = html.length > 48 * 1024 ? html.substring(0, 48 * 1024) : html;
    for (final match in RegExp(
      r'<link\b[^>]*>',
      caseSensitive: false,
    ).allMatches(head)) {
      final tag = match.group(0)!;
      final rel = _attr(tag, 'rel')?.toLowerCase() ?? '';
      if (!rel.split(RegExp(r'\s+')).contains('stylesheet')) continue;
      final media = _attr(tag, 'media')?.toLowerCase() ?? '';
      if (media == 'print') continue;
      final rawHref = _attr(tag, 'href')?.trim();
      if (rawHref == null || rawHref.isEmpty) continue;
      final decodedHref = rawHref.replaceAll('&amp;', '&');
      final lower = decodedHref.toLowerCase();
      if (lower.contains('fonts.googleapis.com') ||
          lower.contains('fonts.gstatic.com') ||
          lower.contains('cookie') ||
          lower.contains('katex') ||
          lower.contains('print')) {
        continue;
      }
      final resolved = pageUri.resolve(decodedHref);
      if (resolved.scheme != 'http' && resolved.scheme != 'https') continue;
      return resolved;
    }
    return null;
  }

  /// Parses `#rgb`, `#rrggbb`, `#rrggbbaa`, `rgb(...)`, or `rgba(...)` into an
  /// ARGB integer, returning `null` for unsupported/invalid expressions.
  static int? parseCssColor(String? raw) {
    if (raw == null) return null;
    final s = raw.trim().split(RegExp(r'\s+!important', caseSensitive: false)).first.trim();
    if (s.isEmpty) return null;

    // Hex: #rgb, #rgba, #rrggbb, #rrggbbaa
    final hexMatch = RegExp(r'^#([0-9a-fA-F]{3,8})$').firstMatch(s);
    if (hexMatch != null) {
      final h = hexMatch.group(1)!;
      if (h.length == 3) {
        final r = int.parse(h[0] * 2, radix: 16);
        final g = int.parse(h[1] * 2, radix: 16);
        final b = int.parse(h[2] * 2, radix: 16);
        return (0xFF << 24) | (r << 16) | (g << 8) | b;
      }
      if (h.length == 6) {
        return 0xFF000000 | int.parse(h, radix: 16);
      }
      if (h.length == 8) {
        final rgb = int.parse(h.substring(0, 6), radix: 16);
        final a = int.parse(h.substring(6, 8), radix: 16);
        return (a << 24) | rgb;
      }
      return null;
    }

    // rgb(r, g, b) / rgba(r, g, b, a) / rgb(r g b / a)
    final rgbMatch = RegExp(
      r'^rgba?\(\s*(\d{1,3})\s*[,\s]\s*(\d{1,3})\s*[,\s]\s*(\d{1,3})(?:\s*[,/]\s*([0-9.]+%?))?\s*\)$',
      caseSensitive: false,
    ).firstMatch(s);
    if (rgbMatch != null) {
      final r = int.parse(rgbMatch.group(1)!).clamp(0, 255);
      final g = int.parse(rgbMatch.group(2)!).clamp(0, 255);
      final b = int.parse(rgbMatch.group(3)!).clamp(0, 255);
      var a = 255;
      final aRaw = rgbMatch.group(4);
      if (aRaw != null) {
        if (aRaw.endsWith('%')) {
          final pct = double.tryParse(aRaw.substring(0, aRaw.length - 1));
          if (pct != null) a = (pct / 100 * 255).round().clamp(0, 255);
        } else {
          final d = double.tryParse(aRaw);
          if (d != null) a = (d <= 1.0 ? d * 255 : d).round().clamp(0, 255);
        }
      }
      return (a << 24) | (r << 16) | (g << 8) | b;
    }

    // Common named colors occasionally set on `body` / `header`
    return switch (s.toLowerCase()) {
      'white' => 0xFFFFFFFF,
      'black' => 0xFF000000,
      _ => null,
    };
  }

  /// WCAG 2.1 relative luminance (`0.0` black .. `1.0` white).
  static double relativeLuminance(int argb) {
    double ch(int byte) {
      final c = byte / 255.0;
      return c <= 0.03928 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
    }
    return 0.2126 * ch((argb >> 16) & 0xFF) +
        0.7152 * ch((argb >> 8) & 0xFF) +
        0.0722 * ch(argb & 0xFF);
  }

  /// WCAG 2.1 contrast ratio (`1.0` .. `21.0`).
  static double contrastRatio(int argb1, int argb2) {
    final l1 = relativeLuminance(argb1);
    final l2 = relativeLuminance(argb2);
    final hi = math.max(l1, l2);
    final lo = math.min(l1, l2);
    return (hi + 0.05) / (lo + 0.05);
  }

  static bool _isNeutralGray(int argb) {
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;
    return (math.max(r, math.max(g, b)) - math.min(r, math.min(g, b))) < 18;
  }

  static int? _chromaticOnly(int? argb) =>
      (argb != null && !_isNeutralGray(argb)) ? argb : null;

  static String? _attr(String tag, String attrName) {
    final m = RegExp(
      '\\b$attrName\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>]+))',
      caseSensitive: false,
    ).firstMatch(tag);
    return m?.group(1) ?? m?.group(2) ?? m?.group(3);
  }

  static String? _firstRuleBlock(String css, String pattern) =>
      RegExp(pattern, caseSensitive: false).firstMatch(css)?.group(1);

  static double? _parseCssPx(String? raw) {
    if (raw == null) return null;
    final m = RegExp(r'^([0-9]+(?:\.[0-9]+)?)(px|rem)$').firstMatch(raw.trim());
    if (m == null) return null;
    final v = double.tryParse(m.group(1)!);
    if (v == null) return null;
    return m.group(2) == 'rem' ? v * 16.0 : v;
  }
}
