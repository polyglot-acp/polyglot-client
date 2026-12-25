import 'dart:convert';

/// Internal case-insensitive JSON / MCP payload unwrapping utilities shared by
/// `PolyglotToolPresenter`.
abstract final class PolyglotToolPayloadReader {
  /// Maximum recursion depth when unwrapping nested MCP / ACP JSON wrappers.
  static const int maxUnwrapDepth = 5;

  static final RegExp _whitespacePattern = RegExp(r'\s+');

  static List<Map<Object?, Object?>> unwrapMaps(Object? raw, {int depth = 0}) {
    if (raw == null || depth > maxUnwrapDepth) {
      return const <Map<Object?, Object?>>[];
    }
    final root = decodeJsonMap(raw);
    if (root == null) return const <Map<Object?, Object?>>[];

    final ordered = <Map<Object?, Object?>>[];
    const nestedKeys = <String>[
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
      'metadata',
      'meta',
    ];
    for (final key in nestedKeys) {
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
    return ordered;
  }

  static List<Map<Object?, Object?>> extractNestedObjects(
    List<Map<Object?, Object?>> maps,
    List<String> keys,
  ) => <Map<Object?, Object?>>[
    for (final map in maps)
      for (final key in keys) ?decodeJsonMap(lookupIgnoreCase(map, key)),
  ];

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

  static String? firstString(
    List<Map<Object?, Object?>> maps,
    List<String> keys,
  ) {
    for (final map in maps) {
      final found = firstStringInMap(map, keys);
      if (found != null) return found;
    }
    return null;
  }

  static Object? firstValue(
    List<Map<Object?, Object?>> maps,
    List<String> keys,
  ) {
    for (final map in maps) {
      for (final key in keys) {
        final value = lookupIgnoreCase(map, key);
        if (value != null) return value;
      }
    }
    return null;
  }

  static bool? firstBool(
    List<Map<Object?, Object?>> maps,
    List<String> keys,
  ) {
    for (final map in maps) {
      for (final key in keys) {
        final value = lookupIgnoreCase(map, key);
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

  static int? firstInt(
    List<Map<Object?, Object?>> maps,
    List<String> keys,
  ) {
    for (final map in maps) {
      for (final key in keys) {
        final value = lookupIgnoreCase(map, key);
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

  static List<Object?>? firstList(
    List<Map<Object?, Object?>> maps,
    List<String> keys,
  ) {
    for (final map in maps) {
      for (final key in keys) {
        final value = lookupIgnoreCase(map, key);
        if (value is List<Object?>) return value;
      }
    }
    return null;
  }

  static String truncateSingleLine(String text, int maxChars) {
    final flat = text.replaceAll(_whitespacePattern, ' ').trim();
    if (flat.length <= maxChars) return flat;
    return '${flat.substring(0, maxChars - 1)}…';
  }
}
