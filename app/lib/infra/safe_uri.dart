/// Defensive URI component helpers for streaming & untrusted URLs.
/// Benchmark iteration: 1 (PLG-65 warm-cache timing probe).
///
/// Origin: PLG-21 — Dart's [Uri.tryParse] accepts syntactically valid URIs that
/// contain incomplete or malformed UTF-8 percent-encoding (e.g. mid-stream
/// Markdown links truncated inside a multi-byte CJK escape), yet accessing
/// [Uri.pathSegments], [Uri.queryParameters], or [Uri.decodeComponent] then
/// throws [FormatException] during Flutter's `build()` pass.
///
/// All helpers preserve the exact fast-path output of standard `dart:core`
/// [Uri] accessors on valid URIs and degrade gracefully to raw percent-encoded
/// segments/values when decoding fails.
library;

/// Decodes a percent-encoded URI component without throwing on incomplete or
/// malformed UTF-8 escape sequences.
String safeUriDecodeComponent(String raw) {
  if (!raw.contains('%')) return raw;
  try {
    return Uri.decodeComponent(raw);
  } on Object {
    return raw;
  }
}

/// Decodes a query component (`+` -> space, `%XX`) without throwing on
/// incomplete or malformed UTF-8 escape sequences.
String safeUriDecodeQueryComponent(String raw) {
  if (!raw.contains('%') && !raw.contains('+')) return raw;
  try {
    return Uri.decodeQueryComponent(raw);
  } on Object {
    return raw;
  }
}

/// Returns decoded path segments for [uri], falling back to raw `/`-split
/// segments (safely decoding each valid segment independently) when
/// [Uri.pathSegments] throws on malformed or mid-stream UTF-8 percent-encoding.
List<String> safeUriPathSegments(Uri uri) {
  try {
    return uri.pathSegments;
  } on Object {
    final rawPath = uri.path;
    if (rawPath.isEmpty) return const <String>[];
    final stripped = rawPath.startsWith('/') ? rawPath.substring(1) : rawPath;
    if (stripped.isEmpty) return const <String>[];
    return List<String>.unmodifiable(
      stripped.split('/').map(safeUriDecodeComponent),
    );
  }
}

/// Returns decoded query parameters for [uri], falling back to per-entry safe
/// decoding when [Uri.queryParameters] throws on malformed or mid-stream UTF-8
/// percent-encoding.
Map<String, String> safeUriQueryParameters(Uri uri) {
  try {
    return uri.queryParameters;
  } on Object {
    final rawQuery = uri.query;
    if (rawQuery.isEmpty) return const <String, String>{};
    final parsed = <String, String>{};
    for (final pair in rawQuery.split('&')) {
      if (pair.isEmpty) continue;
      final eq = pair.indexOf('=');
      if (eq < 0) {
        parsed[safeUriDecodeQueryComponent(pair)] = '';
      } else {
        parsed[safeUriDecodeQueryComponent(pair.substring(0, eq))] =
            safeUriDecodeQueryComponent(pair.substring(eq + 1));
      }
    }
    return Map<String, String>.unmodifiable(parsed);
  }
}
