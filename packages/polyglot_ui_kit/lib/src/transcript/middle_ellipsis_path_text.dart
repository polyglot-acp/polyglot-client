import 'package:material_ui/material_ui.dart';

/// Computes a tail-preserving, middle-ellipsized representation of [path]
/// that fits within [maxWidth] pixels under [style].
///
/// Origin: PLG-37 Layer 2 — prevents deep repository paths from right-truncating
/// into indistinguishable prefixes (`crates/core/src/stat...`) by preserving
/// the basename (and parent segments when space permits) and collapsing middle
/// directory segments into `…`.
String fitMiddleEllipsisPath(
  String path, {
  required double maxWidth,
  required TextStyle style,
  required TextDirection textDirection,
  TextScaler textScaler = TextScaler.noScaling,
}) {
  if (path.isEmpty || !maxWidth.isFinite || maxWidth <= 0) return path;

  double measure(String candidate) {
    final painter = TextPainter(
      text: TextSpan(text: candidate, style: style),
      maxLines: 1,
      textDirection: textDirection,
      textScaler: textScaler,
    );
    try {
      painter.layout(minWidth: 0, maxWidth: double.infinity);
      return painter.width;
    } finally {
      painter.dispose();
    }
  }

  if (measure(path) <= maxWidth) return path;

  final String leadingPrefix;
  final String body;
  if (path.startsWith('~/')) {
    leadingPrefix = '~/';
    body = path.substring(2);
  } else if (path.startsWith('/')) {
    leadingPrefix = '/';
    body = path.substring(1);
  } else {
    leadingPrefix = '';
    body = path;
  }

  final segments = body.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.length >= 2) {
    // Prefer preserving as many trailing segments as possible (parent/file),
    // collapsing earlier directories into `…`.
    for (var keepTail = segments.length - 1; keepTail >= 2; keepTail--) {
      final tail = segments.sublist(segments.length - keepTail).join('/');
      final candidate = '$leadingPrefix…/$tail';
      if (measure(candidate) <= maxWidth) return candidate;
    }

    // When down to a single basename, try keeping the top directory too when
    // it fits (`crates/…/turn_store.rs`), otherwise `…/turn_store.rs`.
    final basename = segments.last;
    if (segments.length >= 3) {
      final withFirst = '$leadingPrefix${segments.first}/…/$basename';
      if (measure(withFirst) <= maxWidth) return withFirst;
    }
    final tailOnly = '$leadingPrefix…/$basename';
    if (measure(tailOnly) <= maxWidth) return tailOnly;

    // Even `…/<basename>` overflows: drop the redundant `…/` prefix and
    // middle-truncate the basename itself so maximum width goes to the
    // filename and its extension on narrow (360dp) screens.
    return _middleTruncateToken(
      basename,
      prefix: leadingPrefix == '~/' ? '~/' : '',
      maxWidth: maxWidth,
      measure: measure,
    );
  }

  return _middleTruncateToken(
    path,
    prefix: '',
    maxWidth: maxWidth,
    measure: measure,
  );
}

String _middleTruncateToken(
  String token, {
  required String prefix,
  required double maxWidth,
  required double Function(String) measure,
}) {
  if (token.length <= 4) return '$prefix$token';

  final ellipsis = '$prefix…';
  if (measure(ellipsis) >= maxWidth) return '…';

  // Binary-search the largest total character budget that fits, allocating 65%
  // of characters to the tail so filename endings & extensions stay intact.
  var lo = 2;
  var hi = token.length - 1;
  String? best;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final tailLen = ((mid * 65) / 100).ceil().clamp(1, mid - 1);
    final headLen = (mid - tailLen).clamp(1, token.length - tailLen);
    final candidate =
        '$prefix${token.substring(0, headLen)}…${token.substring(token.length - tailLen)}';
    if (measure(candidate) <= maxWidth) {
      best = candidate;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  if (best != null) return best;

  // Extremely tight width where head+ellipsis+tail cannot fit: keep as much
  // trailing suffix (extension) as possible after a single ellipsis.
  for (var tailLen = token.length - 1; tailLen >= 1; tailLen--) {
    final candidate = '$prefix…${token.substring(token.length - tailLen)}';
    if (measure(candidate) <= maxWidth) return candidate;
  }
  return ellipsis;
}

/// Single-line file path text widget that preserves the trailing filename
/// via middle-segment elision (`…/parent/file.dart`) instead of cutting off
/// the end of deep paths (PLG-37 Layer 2).
final class MiddleEllipsisPathText extends StatelessWidget {
  const MiddleEllipsisPathText({
    super.key,
    required this.path,
    required this.style,
  });

  final String path;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final fitted = constraints.hasBoundedWidth
            ? fitMiddleEllipsisPath(
                path,
                maxWidth: constraints.maxWidth,
                style: style,
                textDirection: textDirection,
                textScaler: textScaler,
              )
            : path;
        return Text(
          fitted,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: style,
        );
      },
    );
  }
}
