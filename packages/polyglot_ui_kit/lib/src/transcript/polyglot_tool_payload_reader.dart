import 'dart:convert';

/// Internal case-insensitive JSON / MCP payload unwrapping utilities shared by
/// `PolyglotToolPresenter`.
abstract final class PolyglotToolPayloadReader {
  /// Maximum recursion depth when unwrapping nested MCP / ACP JSON wrappers.
  static const int maxUnwrapDepth = 5;

  static final RegExp _whitespacePattern = RegExp(r'\s+');

  static const List<String> _primaryNestedKeys = <String>[
    'arguments',
    'input',
    'params',
    'payload',
    'args',
    'data',
    'result',
    'response',
    'output',
    'structuredContent',
    'structured_content',
  ];

  static const List<String> _secondaryNestedKeys = <String>['metadata', 'meta'];

  /// Unwraps nested MCP/ACP payload envelopes (inner payload first, then root,
  /// then trailing `metadata`/`meta` so nested metadata never shadows
  /// top-level fields like `ok`, `sessionId`, or `reason`).
  static List<Map<Object?, Object?>> unwrapMaps(Object? raw, {int depth = 0}) {
    if (raw == null || depth > maxUnwrapDepth) {
      return const <Map<Object?, Object?>>[];
    }
    final root = decodeJsonMap(raw);
    if (root == null) return const <Map<Object?, Object?>>[];

    final ordered = <Map<Object?, Object?>>[];
    for (final key in _primaryNestedKeys) {
      final nested = lookupIgnoreCase(root, key);
      if (nested != null) {
        ordered.addAll(unwrapMaps(nested, depth: depth + 1));
      }
    }
    final content = lookupIgnoreCase(root, 'content');
    if (content is List<Object?>) {
      for (final item in content) {
        if (item is Map<Object?, Object?>) {
          final text = lookupIgnoreCase(item, 'text');
          if (text is String && text.trim().isNotEmpty) {
            ordered.addAll(unwrapMaps(text, depth: depth + 1));
          }
        }
      }
    }
    ordered.add(root);
    for (final key in _secondaryNestedKeys) {
      final nested = lookupIgnoreCase(root, key);
      if (nested != null) {
        ordered.addAll(unwrapMaps(nested, depth: depth + 1));
      }
    }
    return ordered;
  }

  static Map<Object?, Object?>? decodeJsonMap(Object? raw) {
    if (raw is Map<Object?, Object?>) return raw;
    if (raw is! String) return null;
    var trimmed = raw.trim();
    if (trimmed.startsWith('```')) {
      final firstNewline = trimmed.indexOf('\n');
      final lastFence = trimmed.lastIndexOf('```');
      if (firstNewline > 0 && lastFence > firstNewline) {
        trimmed = trimmed.substring(firstNewline + 1, lastFence).trim();
      }
    }
    if (!trimmed.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<Object?, Object?>) return decoded;
    } catch (_) {}
    return null;
  }

  static Object? lookupIgnoreCase(Map<Object?, Object?> map, String key) {
    if (map.containsKey(key)) return map[key];
    final target = key.toLowerCase();
    for (final entry in map.entries) {
      final k = entry.key;
      if (k is String && k.toLowerCase() == target) return entry.value;
    }
    return null;
  }

  static String? firstStringInMap(
    Map<Object?, Object?> map,
    List<String> keys,
  ) {
    for (final key in keys) {
      final value = lookupIgnoreCase(map, key);
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
    return null;
  }

  static String truncateSingleLine(String text, int maxChars) {
    final flat = text.replaceAll(_whitespacePattern, ' ').trim();
    if (flat.length <= maxChars) return flat;
    return '${flat.substring(0, maxChars - 1)}…';
  }
}

/// Concise case-insensitive lookup helpers over unwrapped payload maps.
extension PolyglotMapListLookup on List<Map<Object?, Object?>> {
  List<Map<Object?, Object?>> nestedObjects(List<String> keys) =>
      <Map<Object?, Object?>>[
        for (final map in this)
          for (final key in keys)
            ?PolyglotToolPayloadReader.decodeJsonMap(
              PolyglotToolPayloadReader.lookupIgnoreCase(map, key),
            ),
      ];

  String? firstString(List<String> keys) {
    for (final map in this) {
      final found = PolyglotToolPayloadReader.firstStringInMap(map, keys);
      if (found != null) return found;
    }
    return null;
  }

  Object? firstValue(List<String> keys) {
    for (final map in this) {
      for (final key in keys) {
        final value = PolyglotToolPayloadReader.lookupIgnoreCase(map, key);
        if (value != null) return value;
      }
    }
    return null;
  }

  bool? firstBool(List<String> keys) {
    for (final map in this) {
      for (final key in keys) {
        final value = PolyglotToolPayloadReader.lookupIgnoreCase(map, key);
        if (value is bool) return value;
        if (value is String) {
          final lower = value.trim().toLowerCase();
          if (lower == 'true') return true;
          if (lower == 'false') return false;
        }
      }
    }
    return null;
  }

  int? firstInt(List<String> keys) {
    for (final map in this) {
      for (final key in keys) {
        final value = PolyglotToolPayloadReader.lookupIgnoreCase(map, key);
        if (value is int) return value;
        if (value is num) return value.round();
        if (value is String) {
          final parsed = num.tryParse(value.trim());
          if (parsed != null) return parsed.round();
        }
      }
    }
    return null;
  }

  List<Object?>? firstList(List<String> keys) {
    for (final map in this) {
      for (final key in keys) {
        final value = PolyglotToolPayloadReader.lookupIgnoreCase(map, key);
        if (value is List<Object?>) return value;
      }
    }
    return null;
  }
}
