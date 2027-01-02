import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Drop-in replacement for selectable `Text.rich` inside a [SelectionArea]
/// whose selection highlight uses [ui.BoxHeightStyle.max] instead of Flutter's
/// hardcoded [ui.BoxHeightStyle.tight].
///
/// In Flutter 3.50's `RenderParagraph`, selection painting invokes
/// `getBoxesForSelection(selection)` with the default `BoxHeightStyle.tight`,
/// producing jagged staircase heights whenever Latin (`IBMPlexSans`) and CJK
/// fallback fonts (`Microsoft YaHei UI`) alternate on the same visual line.
/// Promoting the default `tight` height style to `max` unifies every run on a
/// line into one flat highlight band without forcing strut clipping.
class UniformSelectionRichText extends StatelessWidget {
  const UniformSelectionRichText(
    this.textSpan, {
    super.key,
    this.strutStyle,
    this.textAlign = TextAlign.start,
  });

  final InlineSpan textSpan;
  final StrutStyle? strutStyle;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    final registrar = SelectionContainer.maybeOf(context);
    final selectionColor =
        DefaultSelectionStyle.of(context).selectionColor ??
        DefaultSelectionStyle.defaultColor;
    final rich = _UniformSelectionRichText(
      text: textSpan,
      textAlign: textAlign,
      textScaler: MediaQuery.textScalerOf(context),
      strutStyle: strutStyle,
      locale: Localizations.maybeLocaleOf(context),
      selectionRegistrar: registrar,
      selectionColor: registrar != null ? selectionColor : null,
    );
    if (registrar == null) return rich;
    return MouseRegion(
      cursor:
          DefaultSelectionStyle.of(context).mouseCursor ??
          SystemMouseCursors.text,
      child: rich,
    );
  }
}

class _UniformSelectionRichText extends RichText {
  _UniformSelectionRichText({
    required super.text,
    super.textAlign,
    super.textScaler,
    super.strutStyle,
    super.locale,
    super.selectionRegistrar,
    super.selectionColor,
  });

  @override
  RenderParagraph createRenderObject(BuildContext context) {
    final dpr =
        MediaQuery.maybeDevicePixelRatioOf(context) ??
        View.maybeOf(context)?.devicePixelRatio ??
        1.0;
    return _UniformSelectionRenderParagraph(
      text,
      textAlign: textAlign,
      textDirection: textDirection ?? Directionality.of(context),
      softWrap: softWrap,
      overflow: overflow,
      textScaler: textScaler,
      maxLines: maxLines,
      strutStyle: strutStyle,
      textWidthBasis: textWidthBasis,
      textHeightBehavior: textHeightBehavior,
      hyphens: hyphens,
      locale: locale ?? Localizations.maybeLocaleOf(context),
      registrar: selectionRegistrar,
      selectionColor: selectionColor,
      devicePixelRatio: dpr,
    );
  }
}

class _UniformSelectionRenderParagraph extends RenderParagraph {
  _UniformSelectionRenderParagraph(
    super.text, {
    required super.textDirection,
    super.textAlign,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.locale,
    super.strutStyle,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.hyphens,
    super.registrar,
    super.selectionColor,
    super.devicePixelRatio,
  });

  @override
  List<ui.TextBox> getBoxesForSelection(
    TextSelection selection, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) {
    final effectiveHeight = boxHeightStyle == ui.BoxHeightStyle.tight
        ? ui.BoxHeightStyle.max
        : boxHeightStyle;
    return super.getBoxesForSelection(
      selection,
      boxHeightStyle: effectiveHeight,
      boxWidthStyle: boxWidthStyle,
    );
  }
}
