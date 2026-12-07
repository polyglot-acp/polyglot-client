import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:photo_zoom/photo_zoom.dart';

import '../../../infra/desktop_window.dart';
import '../../../services/app_settings.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import 'plugins/image_media_preview_plugin.dart';

const _studioChromeBg = Color(0xFF131720);
const _studioViewportBg = Color(0xFF0B0E14);
const _studioButtonBg = Color(0xFF1F2536);
const _studioButtonHoverBg = Color(0xFF2A3248);
const _studioTextPrimary = Color(0xFFF3EFE6);
const _studioTextSecondary = Color(0xFFA3ABB9);

/// Single gallery item rendered inside [ImageLightboxDialog].
@immutable
final class LightboxImageItem {
  const LightboxImageItem({
    required this.displayName,
    this.path,
    this.bytes,
    this.url,
  });

  final String displayName;
  final String? path;
  final Uint8List? bytes;
  final String? url;

  bool get isSvg =>
      displayName.toLowerCase().endsWith('.svg') ||
      PolyglotImageCodec.isSvgSource(path) ||
      PolyglotImageCodec.isSvgSource(url);

  bool get hasLocalDiskPath {
    final pth = path?.trim();
    if (pth == null || pth.isEmpty) return false;
    return !PolyglotImageCodec.isDataUri(pth) &&
        !PolyglotImageCodec.isRemoteUrl(pth);
  }

  String get effectiveDisplayName {
    final trimmed = displayName.trim();
    if (trimmed.isEmpty ||
        PolyglotImageCodec.isDataUri(trimmed) ||
        trimmed.startsWith('svg+xml;') ||
        trimmed.contains(';base64,')) {
      final rawUri = PolyglotImageCodec.isDataUri(url)
          ? url!
          : PolyglotImageCodec.isDataUri(path)
          ? path!
          : trimmed;
      return PolyglotImageCodec.displayNameForDataUri(rawUri);
    }
    return displayName;
  }
}

/// Centered Aerospace Lightbox modal (`900×600` responsive) matching Figma
/// `05A`, powered by `photo_zoom 1.2.4` with cursor-anchored desktop wheel
/// zoom, zoom/fit/rotate toolbar, keyboard navigation (`← / → / + / - / 0 / Esc`),
/// and a multi-attachment thumbnail filmstrip.
final class ImageLightboxDialog extends StatefulWidget {
  const ImageLightboxDialog({
    super.key,
    required this.items,
    this.initialIndex = 0,
    this.workspacePath,
    this.settings,
  });

  final List<LightboxImageItem> items;
  final int initialIndex;
  final String? workspacePath;
  final AppSettings? settings;

  static Future<void> show(
    BuildContext context, {
    required List<LightboxImageItem> items,
    int initialIndex = 0,
    String? workspacePath,
    AppSettings? settings,
  }) {
    if (items.isEmpty) return Future<void>.value();
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close image lightbox',
      barrierColor: Colors.black.withValues(alpha: 0.68),
      transitionDuration: PolyglotMotion.fast(context),
      pageBuilder: (_, _, _) => ImageLightboxDialog(
        items: items,
        initialIndex: initialIndex.clamp(0, items.length - 1),
        workspacePath: workspacePath,
        settings: settings,
      ),
      transitionBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: PolyglotMotion.easeOut,
        );
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  @override
  State<ImageLightboxDialog> createState() => _ImageLightboxDialogState();
}

final class _ImageLightboxDialogState extends State<ImageLightboxDialog> {
  late int _index;
  final PhotoViewController _photoController = PhotoViewController();
  int _quarterTurns = 0;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.items.length - 1);
  }

  @override
  void dispose() {
    _photoController.dispose();
    super.dispose();
  }

  LightboxImageItem get _current => widget.items[_index];

  void _selectIndex(int next) {
    final clamped = next.clamp(0, widget.items.length - 1);
    if (clamped == _index) return;
    _photoController.reset();
    setState(() {
      _index = clamped;
      _quarterTurns = 0;
    });
  }

  void _zoomBy(double factor) {
    final cur = _photoController.scale ?? 1.0;
    _photoController.scale = (cur * factor).clamp(0.01, 256.0);
  }

  void _resetFit() {
    _photoController.reset();
    setState(() => _quarterTurns = 0);
  }

  void _rotate() {
    setState(() => _quarterTurns = (_quarterTurns + 1) % 4);
    _photoController.rotation = _quarterTurns * (math.pi / 2);
  }

  Widget _buildErrorFallback({String message = 'Unable to decode image.'}) =>
      Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.broken_image_outlined,
                size: 26,
                color: _studioTextSecondary,
              ),
              const SizedBox(height: 10),
              Text(
                message,
                textAlign: TextAlign.center,
                style: PolyglotTypography.uiLabel(
                  _studioTextSecondary,
                  size: 12.5,
                ),
              ),
            ],
          ),
        ),
      );

  ({Widget widget, Size displaySize})? _svgContentFor(
    LightboxImageItem item, {
    required Widget fallback,
    bool sizedForStage = true,
  }) {
    String? svgSource;
    String? remoteUrl;
    File? localFile;

    if (item.bytes != null && item.bytes!.isNotEmpty) {
      svgSource = utf8.decode(item.bytes!, allowMalformed: true);
    } else if (PolyglotImageCodec.isDataUri(item.url)) {
      svgSource = PolyglotImageCodec.decodeDataUri(item.url!)?.svgText;
    } else if (PolyglotImageCodec.isDataUri(item.path)) {
      svgSource = PolyglotImageCodec.decodeDataUri(item.path!)?.svgText;
    } else if (PolyglotImageCodec.isRemoteUrl(item.url)) {
      remoteUrl = item.url!.trim();
    } else if (PolyglotImageCodec.isRemoteUrl(item.path)) {
      remoteUrl = item.path!.trim();
    } else if (item.hasLocalDiskPath) {
      final candidate = File(item.path!.trim());
      if (candidate.existsSync()) {
        localFile = candidate;
        try {
          final text = candidate.readAsStringSync();
          if (text.trim().isNotEmpty) {
            svgSource = text;
          }
        } catch (_) {
          // Fall back to SvgPicture.file below.
        }
      }
    }

    final displaySize = PolyglotImageCodec.normalizedSvgCanvasSize(svgSource);
    final w = sizedForStage ? displaySize.width : null;
    final h = sizedForStage ? displaySize.height : null;

    if (svgSource != null && svgSource.trim().isNotEmpty) {
      return (
        widget: SvgPicture.string(
          svgSource,
          width: w,
          height: h,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => fallback,
        ),
        displaySize: displaySize,
      );
    }
    if (remoteUrl != null) {
      return (
        widget: SvgPicture.network(
          remoteUrl,
          width: w,
          height: h,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => fallback,
        ),
        displaySize: displaySize,
      );
    }
    if (localFile != null) {
      return (
        widget: SvgPicture.file(
          localFile,
          width: w,
          height: h,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => fallback,
        ),
        displaySize: displaySize,
      );
    }
    return null;
  }

  ImageProvider? _providerFor(LightboxImageItem item) {
    if (item.bytes != null && item.bytes!.isNotEmpty) {
      return MemoryImage(item.bytes!);
    }
    if (PolyglotImageCodec.isDataUri(item.url)) {
      final decoded = PolyglotImageCodec.decodeDataUri(item.url!);
      if (decoded?.rasterBytes != null && decoded!.rasterBytes!.isNotEmpty) {
        return MemoryImage(decoded.rasterBytes!);
      }
    }
    if (PolyglotImageCodec.isDataUri(item.path)) {
      final decoded = PolyglotImageCodec.decodeDataUri(item.path!);
      if (decoded?.rasterBytes != null && decoded!.rasterBytes!.isNotEmpty) {
        return MemoryImage(decoded.rasterBytes!);
      }
    }
    if (PolyglotImageCodec.isRemoteUrl(item.url)) {
      return NetworkImage(item.url!.trim());
    }
    if (PolyglotImageCodec.isRemoteUrl(item.path)) {
      return NetworkImage(item.path!.trim());
    }
    if (item.hasLocalDiskPath && File(item.path!.trim()).existsSync()) {
      return FileImage(File(item.path!.trim()));
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final hasMultiple = widget.items.length > 1;
    final current = _current;
    final provider = current.isSvg ? null : _providerFor(current);
    final svgContent = current.isSvg
        ? _svgContentFor(
            current,
            fallback: _buildErrorFallback(message: 'Unable to render SVG.'),
          )
        : null;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (_index > 0) _selectIndex(_index - 1);
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          if (_index < widget.items.length - 1) _selectIndex(_index + 1);
        },
        const SingleActivator(LogicalKeyboardKey.equal): () => _zoomBy(1.25),
        const SingleActivator(LogicalKeyboardKey.equal, shift: true): () =>
            _zoomBy(1.25),
        const SingleActivator(LogicalKeyboardKey.numpadAdd): () =>
            _zoomBy(1.25),
        const SingleActivator(LogicalKeyboardKey.minus): () => _zoomBy(0.8),
        const SingleActivator(LogicalKeyboardKey.numpadSubtract): () =>
            _zoomBy(0.8),
        const SingleActivator(LogicalKeyboardKey.digit0): _resetFit,
        const SingleActivator(LogicalKeyboardKey.numpad0): _resetFit,
      },
      child: Focus(
        autofocus: true,
        child: Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920, maxHeight: 640),
            child: Container(
              decoration: BoxDecoration(
                color: _studioChromeBg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.12),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.55),
                    offset: const Offset(0, 22),
                    blurRadius: 48,
                    spreadRadius: -8,
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Top control bar (cohesive dark-studio Aerospace chrome)
                  Container(
                    height: 46,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    color: _studioChromeBg,
                    child: Row(
                      children: [
                        Icon(
                          Icons.image_outlined,
                          size: 14,
                          color: colors.accentPrimary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            current.effectiveDisplayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.monoBadge(
                              _studioTextPrimary,
                              size: 12,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        _LightboxBtn(label: '−', onTap: () => _zoomBy(0.8)),
                        const SizedBox(width: 4),
                        ValueListenableBuilder<PhotoViewControllerValue>(
                          valueListenable: _photoController,
                          builder: (_, val, _) => SizedBox(
                            width: 46,
                            child: Text(
                              '${((val.scale ?? 1.0) * 100).round()}%',
                              textAlign: TextAlign.center,
                              style: PolyglotTypography.monoBadge(
                                _studioTextSecondary,
                                size: 11,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        _LightboxBtn(label: '+', onTap: () => _zoomBy(1.25)),
                        const SizedBox(width: 6),
                        _LightboxBtn(label: 'Fit', onTap: _resetFit),
                        const SizedBox(width: 4),
                        _LightboxIconBtn(
                          icon: Icons.rotate_right_rounded,
                          tooltip: 'Rotate 90°',
                          onPressed: _rotate,
                        ),
                        if (current.hasLocalDiskPath) ...[
                          const SizedBox(width: 6),
                          _LightboxBtn(
                            label: 'Open',
                            onTap: () => unawaited(
                              DesktopWindow.openInDefaultApp(
                                current.path!,
                                workspacePath: widget.workspacePath,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          _LightboxBtn(
                            label: 'Reveal',
                            onTap: () => unawaited(
                              DesktopWindow.revealInFileManager(
                                current.path!,
                                workspacePath: widget.workspacePath,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 8),
                        _LightboxIconBtn(
                          icon: PolyglotIcons.close,
                          tooltip: 'Close (Esc)',
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: Colors.white.withValues(alpha: 0.08),
                  ),
                  // Main viewport wrapped in ClipRect so zoomed layers never
                  // bleed over the top control bar or bottom filmstrip.
                  Expanded(
                    child: ClipRect(
                      child: ColoredBox(
                        color: _studioViewportBg,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (current.isSvg && svgContent != null)
                              PhotoView.customChild(
                                key: ValueKey<String>(
                                  'lb-svg:$_index:${current.displayName}',
                                ),
                                controller: _photoController,
                                childSize: svgContent.displaySize,
                                backgroundDecoration: const BoxDecoration(
                                  color: Colors.transparent,
                                ),
                                minScale: PhotoViewComputedScale.contained * 0.4,
                                maxScale: PhotoViewComputedScale.covered * 4.0,
                                initialScale:
                                    PhotoViewComputedScale.contained * 0.9,
                                enableRotation: true,
                                child: SizedBox.fromSize(
                                  size: svgContent.displaySize,
                                  child: svgContent.widget,
                                ),
                              )
                            else if (provider != null)
                              PhotoView(
                                key: ValueKey<String>(
                                  'lb:$_index:${current.displayName}',
                                ),
                                imageProvider: provider,
                                controller: _photoController,
                                backgroundDecoration: const BoxDecoration(
                                  color: Colors.transparent,
                                ),
                                minScale: PhotoViewComputedScale.contained * 0.5,
                                maxScale: PhotoViewComputedScale.covered * 4.0,
                                initialScale: PhotoViewComputedScale.contained,
                                enableRotation: true,
                                errorBuilder: (_, _, _) =>
                                    _buildErrorFallback(),
                              )
                            else
                              _buildErrorFallback(
                                message: 'Image preview unavailable.',
                              ),
                            if (hasMultiple && _index > 0)
                              Positioned(
                                left: 14,
                                top: 0,
                                bottom: 0,
                                child: Center(
                                  child: _NavArrowButton(
                                    icon: Icons.chevron_left_rounded,
                                    onTap: () => _selectIndex(_index - 1),
                                  ),
                                ),
                              ),
                            if (hasMultiple && _index < widget.items.length - 1)
                              Positioned(
                                right: 14,
                                top: 0,
                                bottom: 0,
                                child: Center(
                                  child: _NavArrowButton(
                                    icon: Icons.chevron_right_rounded,
                                    onTap: () => _selectIndex(_index + 1),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // Bottom thumbnail filmstrip (for 2+ images)
                  if (hasMultiple) ...[
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                    Container(
                      height: 60,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      color: _studioChromeBg,
                      child: Row(
                        children: [
                          Text(
                            '${_index + 1} of ${widget.items.length}',
                            style: PolyglotTypography.monoBadge(
                              _studioTextSecondary,
                              size: 11,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              itemCount: widget.items.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 8),
                              itemBuilder: (_, i) {
                                final item = widget.items[i];
                                final selected = i == _index;
                                final thumbProvider = item.isSvg
                                    ? null
                                    : _providerFor(item);
                                final extFallback = Center(
                                  child: Text(
                                    p
                                        .extension(item.effectiveDisplayName)
                                        .replaceFirst('.', '')
                                        .toUpperCase(),
                                    style: PolyglotTypography.monoBadge(
                                      _studioTextSecondary,
                                      size: 9.5,
                                    ),
                                  ),
                                );
                                final svgThumb = item.isSvg
                                    ? _svgContentFor(
                                        item,
                                        fallback: extFallback,
                                        sizedForStage: false,
                                      )?.widget
                                    : null;
                                return MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    onTap: () => _selectIndex(i),
                                    child: Container(
                                      width: 56,
                                      decoration: BoxDecoration(
                                        color: _studioViewportBg,
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: selected
                                              ? colors.accentPrimary
                                              : Colors.white.withValues(
                                                  alpha: 0.14,
                                                ),
                                          width: selected ? 1.8 : 1,
                                        ),
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: svgThumb != null
                                          ? Padding(
                                              padding: const EdgeInsets.all(4),
                                              child: svgThumb,
                                            )
                                          : thumbProvider != null
                                          ? Image(
                                              image: thumbProvider,
                                              fit: BoxFit.cover,
                                              errorBuilder: (_, _, _) =>
                                                  const Center(
                                                    child: Icon(
                                                      Icons
                                                          .broken_image_outlined,
                                                      size: 16,
                                                      color:
                                                          _studioTextSecondary,
                                                    ),
                                                  ),
                                            )
                                          : extFallback,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _LightboxBtn extends StatefulWidget {
  const _LightboxBtn({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  State<_LightboxBtn> createState() => _LightboxBtnState();
}

final class _LightboxBtnState extends State<_LightboxBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: PolyglotMotion.fast(context),
        curve: PolyglotMotion.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: _hovered ? _studioButtonHoverBg : _studioButtonBg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Text(
          widget.label,
          style: PolyglotTypography.uiLabel(_studioTextPrimary, size: 11),
        ),
      ),
    ),
  );
}

final class _LightboxIconBtn extends StatefulWidget {
  const _LightboxIconBtn({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  State<_LightboxIconBtn> createState() => _LightboxIconBtnState();
}

final class _LightboxIconBtnState extends State<_LightboxIconBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: widget.tooltip,
    child: MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          curve: PolyglotMotion.easeOut,
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            color: _hovered
                ? _studioButtonHoverBg
                : _studioButtonHoverBg.withValues(alpha: 0.0),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Icon(
            widget.icon,
            size: 14,
            color: _hovered ? _studioTextPrimary : _studioTextSecondary,
          ),
        ),
      ),
    ),
  );
}

final class _NavArrowButton extends StatelessWidget {
  const _NavArrowButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    child: GestureDetector(
      onTap: onTap,
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.55),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
        ),
        child: Icon(icon, size: 20, color: _studioTextPrimary),
      ),
    ),
  );
}
