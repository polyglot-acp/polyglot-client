import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_zoom/photo_zoom.dart';

import '../../../../infra/file_preview_loader.dart';
import '../../../design/polyglot_theme.dart';
import '../../../design/primitives.dart';
import '../preview_plugin.dart';

/// Backdrop style behind transparent PNG/WebP/SVG previews.
enum ImageStageBackdrop { dark, light, checker }

/// Decoded payload extracted from an inline `data:image/...` URI.
@immutable
final class DecodedDataUriImage {
  const DecodedDataUriImage({
    required this.mimeType,
    this.svgText,
    this.rasterBytes,
  });

  final String mimeType;
  final String? svgText;
  final Uint8List? rasterBytes;

  bool get isSvg => svgText != null;
}

/// Shared image data-URI decoder and SVG intrinsic-size parser used across
/// Polyglot's Preview Hub image viewer and Lightbox dialog.
abstract final class PolyglotImageCodec {
  static final RegExp _svgOpenTagRe = RegExp(
    r'<svg\b([^>]*)>',
    caseSensitive: false,
    dotAll: true,
  );

  static final RegExp _widthAttrRe = RegExp(
    r'''(?:^|\s)width\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'=<>`]+))''',
    caseSensitive: false,
  );

  static final RegExp _heightAttrRe = RegExp(
    r'''(?:^|\s)height\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'=<>`]+))''',
    caseSensitive: false,
  );

  static final RegExp _viewBoxAttrRe = RegExp(
    r'''(?:^|\s)viewBox\s*=\s*(?:"([^"]+)"|'([^']+)')''',
    caseSensitive: false,
  );

  static final RegExp _dimensionValueRe = RegExp(
    r'^([+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?)\s*([a-z%]*)$',
    caseSensitive: false,
  );

  static final RegExp _strayPercentRe = RegExp(r'%(?![0-9A-Fa-f]{2})');

  static bool isDataUri(String? raw) {
    if (raw == null) return false;
    final trimmed = raw.trimLeft();
    return trimmed.length >= 5 &&
        trimmed.substring(0, 5).toLowerCase() == 'data:';
  }

  static bool isRemoteUrl(String? raw) {
    if (raw == null) return false;
    final lower = raw.trimLeft().toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }

  static bool isSvgSource(String? raw) {
    if (raw == null) return false;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('data:')) {
      final commaIdx = lower.indexOf(',');
      final header = commaIdx >= 0 ? lower.substring(5, commaIdx) : lower;
      final semiIdx = header.indexOf(';');
      final mime = (semiIdx >= 0 ? header.substring(0, semiIdx) : header)
          .trim();
      return mime == 'image/svg+xml' || mime == 'image/svg';
    }
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      final parsed = Uri.tryParse(trimmed);
      return parsed?.path.toLowerCase().endsWith('.svg') == true;
    }
    final withoutQuery = lower.split('?').first.split('#').first;
    return withoutQuery.endsWith('.svg');
  }

  /// Decodes `data:image/svg+xml` (both `;base64` and `;utf8`/URL-encoded/raw)
  /// as well as raster `data:image/*;base64,...` URIs without relying on
  /// `UriData.parse` (which throws on unencoded `#`, `"`, or spaces in SVGs).
  static DecodedDataUriImage? decodeDataUri(String rawUri) {
    final trimmed = rawUri.trim();
    if (!isDataUri(trimmed)) return null;
    final commaIdx = trimmed.indexOf(',');
    if (commaIdx < 0) return null;

    final header = trimmed.substring(5, commaIdx).trim().toLowerCase();
    final payload = trimmed.substring(commaIdx + 1);
    final parts = header.split(';').map((s) => s.trim()).toList();
    final mimeType = parts.isNotEmpty ? parts.first : '';
    final isBase64 = parts.skip(1).contains('base64');

    if (mimeType == 'image/svg+xml' || mimeType == 'image/svg') {
      String? svgText;
      if (isBase64) {
        final bytes = _decodeBase64Payload(payload);
        if (bytes != null && bytes.isNotEmpty) {
          svgText = utf8.decode(bytes, allowMalformed: true);
        }
      } else {
        svgText = _decodePercentSvgPayload(payload);
      }
      if (svgText == null || svgText.trim().isEmpty) return null;
      return DecodedDataUriImage(mimeType: 'image/svg+xml', svgText: svgText);
    }

    if (mimeType.startsWith('image/')) {
      final bytes = _decodeBase64Payload(payload);
      if (bytes == null || bytes.isEmpty) return null;
      return DecodedDataUriImage(mimeType: mimeType, rasterBytes: bytes);
    }

    return null;
  }

  /// Parses intrinsic width/height from `<svg width="..." height="..." viewBox="...">`,
  /// ignoring `%` units. Returns `null` if neither dimensions nor `viewBox` exist.
  static Size? parseSvgIntrinsicSize(String svg) {
    final openMatch = _svgOpenTagRe.firstMatch(svg);
    if (openMatch == null) return null;
    final attrs = openMatch.group(1) ?? '';

    final wMatch = _widthAttrRe.firstMatch(attrs);
    final hMatch = _heightAttrRe.firstMatch(attrs);
    final attrW = _parseSvgLength(
      wMatch?.group(1) ?? wMatch?.group(2) ?? wMatch?.group(3),
    );
    final attrH = _parseSvgLength(
      hMatch?.group(1) ?? hMatch?.group(2) ?? hMatch?.group(3),
    );

    double? vbW;
    double? vbH;
    final vbRaw = parseSvgViewBox(svg);
    if (vbRaw != null) {
      final nums = vbRaw
          .trim()
          .split(RegExp(r'[\s,]+'))
          .map(double.tryParse)
          .toList();
      if (nums.length >= 4 &&
          nums[2] != null &&
          nums[3] != null &&
          nums[2]! > 0 &&
          nums[3]! > 0 &&
          nums[2]!.isFinite &&
          nums[3]!.isFinite) {
        vbW = nums[2];
        vbH = nums[3];
      }
    }

    if (attrW != null && attrH != null) {
      return Size(attrW, attrH);
    }
    if (attrW != null && vbW != null && vbH != null) {
      return Size(attrW, attrW * (vbH / vbW));
    }
    if (attrH != null && vbW != null && vbH != null) {
      return Size(attrH * (vbW / vbH), attrH);
    }
    if (vbW != null && vbH != null) {
      return Size(vbW, vbH);
    }
    if (attrW != null) {
      return Size(attrW, attrW);
    }
    if (attrH != null) {
      return Size(attrH, attrH);
    }
    return null;
  }

  static String? parseSvgViewBox(String svg) {
    final openMatch = _svgOpenTagRe.firstMatch(svg);
    if (openMatch == null) return null;
    final attrs = openMatch.group(1) ?? '';
    final match = _viewBoxAttrRe.firstMatch(attrs);
    return (match?.group(1) ?? match?.group(2))?.trim();
  }

  /// Normalizes an SVG's intrinsic dimensions so its longest side matches
  /// [targetLongestSide] while preserving exact aspect ratio, ensuring
  /// `PhotoView.customChild` always computes crisp `contained` scaling.
  static Size normalizedSvgCanvasSize(
    String? svg, {
    double targetLongestSide = 420.0,
    Size defaultSize = const Size(360, 360),
  }) {
    final intrinsic = svg != null ? parseSvgIntrinsicSize(svg) : null;
    if (intrinsic == null || intrinsic.width <= 0 || intrinsic.height <= 0) {
      return defaultSize;
    }
    final longest = math.max(intrinsic.width, intrinsic.height);
    if (longest <= 0 || !longest.isFinite) return defaultSize;
    final scale = targetLongestSide / longest;
    final w = (intrinsic.width * scale).clamp(16.0, targetLongestSide);
    final h = (intrinsic.height * scale).clamp(16.0, targetLongestSide);
    return Size(w, h);
  }

  /// Human-friendly filename label for an inline `data:` URI.
  static String displayNameForDataUri(String rawUri) {
    final trimmed = rawUri.trim().toLowerCase();
    if (!trimmed.startsWith('data:')) return 'inline-image';
    final commaIdx = trimmed.indexOf(',');
    final header = commaIdx >= 0 ? trimmed.substring(5, commaIdx) : trimmed;
    final mime = header.split(';').first.trim();
    return switch (mime) {
      'image/svg+xml' || 'image/svg' => 'inline.svg',
      'image/png' => 'inline.png',
      'image/jpeg' || 'image/jpg' => 'inline.jpg',
      'image/gif' => 'inline.gif',
      'image/webp' => 'inline.webp',
      'image/bmp' => 'inline.bmp',
      'image/x-icon' || 'image/vnd.microsoft.icon' => 'inline.ico',
      'image/avif' => 'inline.avif',
      _ => 'inline-image',
    };
  }

  static double? _parseSvgLength(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.endsWith('%')) return null;
    final m = _dimensionValueRe.firstMatch(trimmed);
    if (m == null) return null;
    final value = double.tryParse(m.group(1)!);
    if (value == null || !value.isFinite || value <= 0) return null;
    final unit = (m.group(2) ?? '').toLowerCase();
    return switch (unit) {
      '' || 'px' => value,
      'pt' => value * (4.0 / 3.0),
      'pc' => value * 16.0,
      'in' => value * 96.0,
      'cm' => value * (96.0 / 2.54),
      'mm' => value * (96.0 / 25.4),
      'em' || 'rem' => value * 16.0,
      _ => null,
    };
  }

  static Uint8List? _decodeBase64Payload(String payload) {
    final compact = payload
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    if (compact.isEmpty) return null;
    try {
      return base64Decode(base64.normalize(compact));
    } catch (_) {
      try {
        final unescaped = Uri.decodeComponent(compact)
            .replaceAll(RegExp(r'\s+'), '')
            .replaceAll('-', '+')
            .replaceAll('_', '/');
        return base64Decode(base64.normalize(unescaped));
      } catch (_) {
        return null;
      }
    }
  }

  static String _decodePercentSvgPayload(String payload) {
    try {
      return Uri.decodeComponent(payload);
    } catch (_) {
      try {
        final safe = payload.replaceAll(_strayPercentRe, '%25');
        return Uri.decodeComponent(safe);
      } catch (_) {
        return payload
            .replaceAll(RegExp(r'%3c', caseSensitive: false), '<')
            .replaceAll(RegExp(r'%3e', caseSensitive: false), '>')
            .replaceAll(RegExp(r'%20', caseSensitive: false), ' ')
            .replaceAll(RegExp(r'%22', caseSensitive: false), '"')
            .replaceAll(RegExp(r'%27', caseSensitive: false), "'")
            .replaceAll(RegExp(r'%23', caseSensitive: false), '#')
            .replaceAll(RegExp(r'%2f', caseSensitive: false), '/')
            .replaceAll(RegExp(r'%3a', caseSensitive: false), ':')
            .replaceAll(RegExp(r'%3d', caseSensitive: false), '=')
            .replaceAll(RegExp(r'%2c', caseSensitive: false), ',')
            .replaceAll(RegExp(r'%3b', caseSensitive: false), ';')
            .replaceAll(RegExp(r'%2b', caseSensitive: false), '+')
            .replaceAll(RegExp(r'%26', caseSensitive: false), '&')
            .replaceAll(RegExp(r'%0a', caseSensitive: false), '\n')
            .replaceAll(RegExp(r'%0d', caseSensitive: false), '\r')
            .replaceAll(RegExp(r'%09', caseSensitive: false), '\t')
            .replaceAll(RegExp(r'%25', caseSensitive: false), '%');
      }
    }
  }
}

/// Picture & Vector Viewer plugin combining:
/// - `photo_zoom 1.2.4` (`PhotoView` with cursor-anchored desktop mouse-wheel
///   zoom, drag pan, rotate, and fit/100% presets) for raster & animated images
/// - `flutter_svg` rendered inside `PhotoView.customChild` for unified zoom,
///   pan, rotate, and background-stage controls on SVG files
///
/// Built behind a clean Polyglot chrome layer so additional image plugins
/// (e.g. an `extended_image` crop/annotate preset) can plug into the exact same
/// toolbar and lightbox architecture.
final class ImageMediaPreviewPlugin extends FilePreviewPlugin {
  const ImageMediaPreviewPlugin();

  static const String pluginId = 'image-media';

  @override
  String get id => pluginId;

  @override
  String get displayName => 'Visual';

  @override
  IconData get icon => Icons.image_outlined;

  @override
  PreviewSurface get defaultSurface => PreviewSurface.both;

  @override
  int matchPriority(FilePreviewDescriptor file) {
    if (file.isSvg) return 100;
    if (file.isImage) return 100;
    return 0;
  }

  @override
  Widget buildView(BuildContext context, PreviewPluginContext pluginContext) {
    final resolvedPath =
        pluginContext.payload.remoteUrl ?? pluginContext.request.path;
    return PolyglotImageViewerCanvas(
      key: ValueKey<String>(
        '${pluginContext.request.remoteNodeId ?? 'local'}:$resolvedPath',
      ),
      descriptor: pluginContext.payload.descriptor,
      bytes: pluginContext.payload.bytes,
      svgText: pluginContext.payload.text,
      filePath: resolvedPath,
      onOpenLightbox: () => pluginContext.onOpenImageLightbox(
        resolvedPath,
        bytes: pluginContext.payload.bytes,
        displayName: pluginContext.payload.descriptor.displayName,
      ),
    );
  }
}

/// Reusable interactive image/SVG canvas with Polyglot Aerospace controls
/// (`− 100% + Fit`, Rotate 90°, Dark/Light/Checker stage backdrop, and
/// Lightbox pop-out).
final class PolyglotImageViewerCanvas extends StatefulWidget {
  const PolyglotImageViewerCanvas({
    super.key,
    required this.descriptor,
    this.bytes,
    this.svgText,
    this.filePath,
    this.showLightboxButton = true,
    this.onOpenLightbox,
  });

  final FilePreviewDescriptor descriptor;
  final Uint8List? bytes;
  final String? svgText;
  final String? filePath;
  final bool showLightboxButton;
  final VoidCallback? onOpenLightbox;

  @override
  State<PolyglotImageViewerCanvas> createState() =>
      _PolyglotImageViewerCanvasState();
}

final class _PolyglotImageViewerCanvasState
    extends State<PolyglotImageViewerCanvas> {
  PhotoViewController _photoController = PhotoViewController();
  ImageStageBackdrop _backdrop = ImageStageBackdrop.dark;
  bool _userSelectedBackdrop = false;
  int _quarterTurns = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_userSelectedBackdrop) {
      _backdrop = context.isDark
          ? ImageStageBackdrop.dark
          : ImageStageBackdrop.checker;
    }
  }

  @override
  void didUpdateWidget(covariant PolyglotImageViewerCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filePath != widget.filePath ||
        oldWidget.descriptor.path != widget.descriptor.path ||
        oldWidget.bytes != widget.bytes ||
        oldWidget.svgText != widget.svgText) {
      final previous = _photoController;
      _photoController = PhotoViewController();
      _quarterTurns = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
  }

  @override
  void dispose() {
    _photoController.dispose();
    super.dispose();
  }

  void _selectBackdrop(ImageStageBackdrop next) {
    setState(() {
      _userSelectedBackdrop = true;
      _backdrop = next;
    });
  }

  void _zoomBy(double factor) {
    final current = _photoController.scale ?? 1.0;
    _photoController.scale = (current * factor).clamp(0.01, 256.0);
  }

  void _resetFit() {
    _photoController.reset();
    setState(() => _quarterTurns = 0);
  }

  void _rotate90() {
    setState(() => _quarterTurns = (_quarterTurns + 1) % 4);
    _photoController.rotation = _quarterTurns * (math.pi / 2);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isSvg =
        widget.descriptor.isSvg ||
        (widget.svgText != null && widget.svgText!.trim().isNotEmpty) ||
        PolyglotImageCodec.isSvgSource(widget.filePath);
    final stageColor = switch (_backdrop) {
      ImageStageBackdrop.dark => const Color(0xFF14171F),
      ImageStageBackdrop.light => const Color(0xFFF7F4EE),
      ImageStageBackdrop.checker => colors.bgCanvas,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Compact zoom / rotate / stage controls (wraps cleanly at 280px+)
        Container(
          padding: const EdgeInsets.fromLTRB(12, 6, 10, 6),
          color: colors.bgSubtle.withValues(alpha: 0.65),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final zoomControls = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _StageControlPill(
                    label: '−',
                    tooltip: 'Zoom out',
                    onTap: () => _zoomBy(0.8),
                  ),
                  const SizedBox(width: 4),
                  ValueListenableBuilder<PhotoViewControllerValue>(
                    valueListenable: _photoController,
                    builder: (_, val, _) {
                      final pct = '${((val.scale ?? 1.0) * 100).round()}%';
                      return SizedBox(
                        width: 44,
                        child: Text(
                          pct,
                          textAlign: TextAlign.center,
                          style: PolyglotTypography.monoBadge(
                            colors.textSecondary,
                            size: 10.5,
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 4),
                  _StageControlPill(
                    label: '+',
                    tooltip: 'Zoom in',
                    onTap: () => _zoomBy(1.25),
                  ),
                  const SizedBox(width: 6),
                  _StageControlPill(
                    label: 'Fit',
                    tooltip: 'Reset zoom & rotation',
                    onTap: _resetFit,
                  ),
                  const SizedBox(width: 4),
                  PolyglotIconButton(
                    icon: Icons.rotate_right_rounded,
                    tooltip: 'Rotate 90°',
                    size: 13.5,
                    padding: const EdgeInsets.all(4),
                    onPressed: _rotate90,
                  ),
                ],
              );

              final stageControls = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Stage backdrop toggle
                  Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: colors.bgCanvas,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: colors.borderSubtle.withValues(alpha: 0.7),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _BackdropChip(
                          label: 'Dark',
                          selected: _backdrop == ImageStageBackdrop.dark,
                          onTap: () =>
                              _selectBackdrop(ImageStageBackdrop.dark),
                        ),
                        _BackdropChip(
                          label: 'Light',
                          selected: _backdrop == ImageStageBackdrop.light,
                          onTap: () =>
                              _selectBackdrop(ImageStageBackdrop.light),
                        ),
                        _BackdropChip(
                          label: 'Grid',
                          selected: _backdrop == ImageStageBackdrop.checker,
                          onTap: () =>
                              _selectBackdrop(ImageStageBackdrop.checker),
                        ),
                      ],
                    ),
                  ),
                  if (widget.showLightboxButton &&
                      widget.onOpenLightbox != null) ...[
                    const SizedBox(width: 6),
                    PolyglotIconButton(
                      icon: Icons.open_in_full_rounded,
                      tooltip: 'Open centered Lightbox',
                      size: 13,
                      padding: const EdgeInsets.all(4),
                      onPressed: widget.onOpenLightbox,
                    ),
                  ],
                ],
              );

              return SizedBox(
                width: constraints.maxWidth,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [zoomControls, stageControls],
                ),
              );
            },
          ),
        ),
        Divider(
          height: 1,
          thickness: 1,
          color: colors.borderSubtle.withValues(alpha: 0.35),
        ),
        Expanded(
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (_backdrop == ImageStageBackdrop.checker)
                  CustomPaint(
                    painter: _CheckerboardPainter(isDark: context.isDark),
                  )
                else
                  ColoredBox(color: stageColor),
                if (isSvg)
                  _buildSvgStage(colors)
                else
                  _buildRasterStage(colors),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildImageErrorFallback(PolyglotColors colors, String message) =>
      Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.broken_image_outlined,
                size: 24,
                color: colors.textMuted,
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 12),
              ),
            ],
          ),
        ),
      );

  Widget _buildSvgStage(PolyglotColors colors) {
    final svgText = widget.svgText;
    final bytes = widget.bytes;
    final filePath = widget.filePath?.trim();

    String? sourceForMeta;
    bool isRemoteSvg = false;
    File? localSvgFile;

    if (svgText != null && svgText.trim().isNotEmpty) {
      sourceForMeta = svgText;
    } else if (bytes != null && bytes.isNotEmpty) {
      sourceForMeta = utf8.decode(bytes, allowMalformed: true);
    } else if (filePath != null && PolyglotImageCodec.isDataUri(filePath)) {
      sourceForMeta = PolyglotImageCodec.decodeDataUri(filePath)?.svgText;
    } else if (filePath != null && PolyglotImageCodec.isRemoteUrl(filePath)) {
      isRemoteSvg = true;
    } else if (filePath != null && filePath.isNotEmpty) {
      final candidate = File(filePath);
      if (candidate.existsSync()) {
        localSvgFile = candidate;
        try {
          final text = candidate.readAsStringSync();
          if (text.trim().isNotEmpty) {
            sourceForMeta = text;
          }
        } catch (_) {
          // Fall back to SvgPicture.file below.
        }
      }
    }

    final svgDisplaySize = PolyglotImageCodec.normalizedSvgCanvasSize(
      sourceForMeta,
    );

    Widget? svgWidget;
    if (sourceForMeta != null && sourceForMeta.trim().isNotEmpty) {
      svgWidget = SvgPicture.string(
        sourceForMeta,
        width: svgDisplaySize.width,
        height: svgDisplaySize.height,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) =>
            _buildImageErrorFallback(colors, 'Unable to render SVG.'),
      );
    } else if (isRemoteSvg && filePath != null) {
      svgWidget = SvgPicture.network(
        filePath,
        width: svgDisplaySize.width,
        height: svgDisplaySize.height,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) =>
            _buildImageErrorFallback(colors, 'Unable to render SVG.'),
      );
    } else if (localSvgFile != null) {
      svgWidget = SvgPicture.file(
        localSvgFile,
        width: svgDisplaySize.width,
        height: svgDisplaySize.height,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) =>
            _buildImageErrorFallback(colors, 'Unable to render SVG.'),
      );
    }

    if (svgWidget == null) {
      return _buildImageErrorFallback(colors, 'Empty SVG source.');
    }

    final viewBox = sourceForMeta != null
        ? PolyglotImageCodec.parseSvgViewBox(sourceForMeta)
        : null;

    return Column(
      children: [
        Expanded(
          child: ClipRect(
            child: PhotoView.customChild(
              controller: _photoController,
              childSize: svgDisplaySize,
              backgroundDecoration: const BoxDecoration(
                color: Colors.transparent,
              ),
              minScale: PhotoViewComputedScale.contained * 0.4,
              maxScale: PhotoViewComputedScale.covered * 4.0,
              initialScale: PhotoViewComputedScale.contained * 0.9,
              enableRotation: true,
              child: SizedBox.fromSize(size: svgDisplaySize, child: svgWidget),
            ),
          ),
        ),
        if (viewBox != null)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: colors.bgSubtle.withValues(alpha: 0.85),
            child: ValueListenableBuilder<PhotoViewControllerValue>(
              valueListenable: _photoController,
              builder: (_, val, _) => Text(
                'viewBox "$viewBox" · ${((val.scale ?? 1.0) * 100).round()}%',
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.mono(colors.textMuted, size: 10.5),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildRasterStage(PolyglotColors colors) {
    ImageProvider? provider;
    final filePath = widget.filePath?.trim();
    if (widget.bytes != null && widget.bytes!.isNotEmpty) {
      provider = MemoryImage(widget.bytes!);
    } else if (filePath != null && PolyglotImageCodec.isDataUri(filePath)) {
      final decoded = PolyglotImageCodec.decodeDataUri(filePath);
      if (decoded?.rasterBytes != null && decoded!.rasterBytes!.isNotEmpty) {
        provider = MemoryImage(decoded.rasterBytes!);
      }
    } else if (filePath != null && PolyglotImageCodec.isRemoteUrl(filePath)) {
      provider = NetworkImage(filePath);
    } else if (filePath != null &&
        filePath.isNotEmpty &&
        File(filePath).existsSync()) {
      provider = FileImage(File(filePath));
    }
    if (provider == null) {
      return _buildImageErrorFallback(colors, 'Unable to decode image.');
    }

    return PhotoView(
      imageProvider: provider,
      controller: _photoController,
      backgroundDecoration: const BoxDecoration(color: Colors.transparent),
      minScale: PhotoViewComputedScale.contained * 0.5,
      maxScale: PhotoViewComputedScale.covered * 4.0,
      initialScale: PhotoViewComputedScale.contained,
      enableRotation: true,
      errorBuilder: (_, _, _) =>
          _buildImageErrorFallback(colors, 'Unable to decode image.'),
    );
  }
}

final class _StageControlPill extends StatelessWidget {
  const _StageControlPill({
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Tooltip(
      message: tooltip,
      child: PolyglotChip(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        borderRadius: 5,
        backgroundColor: colors.bgHover,
        child: Text(
          label,
          style: PolyglotTypography.monoBadge(colors.textPrimary, size: 10.5),
        ),
      ),
    );
  }
}

final class _BackdropChip extends StatelessWidget {
  const _BackdropChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: selected ? colors.bgAccentSubtle : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            label,
            style: PolyglotTypography.uiLabel(
              selected ? colors.accentPrimary : colors.textMuted,
              size: 10,
              weight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

final class _CheckerboardPainter extends CustomPainter {
  const _CheckerboardPainter({required this.isDark});
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    const cell = 12.0;
    final a = Paint()
      ..color = isDark ? const Color(0xFF1A1E28) : const Color(0xFFEDE9E1);
    final b = Paint()
      ..color = isDark ? const Color(0xFF232836) : const Color(0xFFE0DAD0);
    for (double y = 0; y < size.height; y += cell) {
      for (double x = 0; x < size.width; x += cell) {
        final odd = (((x ~/ cell) + (y ~/ cell)) & 1) == 1;
        canvas.drawRect(Rect.fromLTWH(x, y, cell, cell), odd ? b : a);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CheckerboardPainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}
