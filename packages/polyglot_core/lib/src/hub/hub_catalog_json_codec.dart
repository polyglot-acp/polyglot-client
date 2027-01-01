import 'package:meta/meta.dart';

/// Internal strict JSON parsing & forbidden-field guards shared by the
/// ADR 0007 Hub catalog wire models (`hub_catalog_primitives.dart`,
/// `hub_catalog_entry_types.dart`, `hub_catalog_rpc_types.dart`, and
/// `hub_catalog_types.dart`).
///
/// Origin: Hub Protocol v1 (`ADR 0007`, `PLG-16`).
/// Invariant: Zero legacy fallback — missing required fields, wrong JSON types,
/// out-of-range integers, or forbidden legacy heavy fields always throw
/// [FormatException]. Never re-exported from `hub_catalog_types.dart`.

@internal
Map<String, Object?> reqMap(Map<String, Object?> json, String key) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required object field "$key".');
  }
  final raw = json[key];
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) {
    return raw.map((k, v) => MapEntry(k.toString(), v));
  }
  throw FormatException('Field "$key" must be a JSON object.');
}

@internal
Map<String, Object?>? optMap(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) {
    return raw.map((k, v) => MapEntry(k.toString(), v));
  }
  throw FormatException('Field "$key" must be a JSON object or null.');
}

@internal
Map<String, Object?>? reqNullableMap(Map<String, Object?> json, String key) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required nullable field "$key".');
  }
  return optMap(json, key);
}

@internal
String reqString(
  Map<String, Object?> json,
  String key, {
  bool nonEmpty = false,
}) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required string field "$key".');
  }
  final raw = json[key];
  if (raw is! String) {
    throw FormatException('Field "$key" must be a string.');
  }
  if (nonEmpty && raw.isEmpty) {
    throw FormatException('Field "$key" must be non-empty.');
  }
  return raw;
}

@internal
String? optString(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is String) return raw;
  throw FormatException('Field "$key" must be a string or null.');
}

@internal
String? reqNullableString(Map<String, Object?> json, String key) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required nullable string field "$key".');
  }
  return optString(json, key);
}

@internal
int reqInt(Map<String, Object?> json, String key, {int? min}) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required integer field "$key".');
  }
  final raw = json[key];
  if (raw is! int) {
    throw FormatException('Field "$key" must be an integer.');
  }
  if (min != null && raw < min) {
    throw FormatException('Field "$key" must be >= $min (got $raw).');
  }
  return raw;
}

@internal
int? optInt(Map<String, Object?> json, String key, {int? min}) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is! int) {
    throw FormatException('Field "$key" must be an integer or null.');
  }
  if (min != null && raw < min) {
    throw FormatException('Field "$key" must be >= $min (got $raw).');
  }
  return raw;
}

@internal
int? reqNullableInt(Map<String, Object?> json, String key, {int? min}) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required nullable integer field "$key".');
  }
  return optInt(json, key, min: min);
}

@internal
bool reqBool(Map<String, Object?> json, String key) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required boolean field "$key".');
  }
  final raw = json[key];
  if (raw is! bool) {
    throw FormatException('Field "$key" must be a boolean.');
  }
  return raw;
}

@internal
bool? optBool(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is bool) return raw;
  throw FormatException('Field "$key" must be a boolean or null.');
}

@internal
List<Object?> reqList(Map<String, Object?> json, String key) {
  if (!json.containsKey(key)) {
    throw FormatException('Missing required array field "$key".');
  }
  final raw = json[key];
  if (raw is! List<Object?>) {
    if (raw is List) return List<Object?>.from(raw);
    throw FormatException('Field "$key" must be an array.');
  }
  return raw;
}

@internal
List<Object?>? optList(Map<String, Object?> json, String key) {
  final raw = json[key];
  if (raw == null) return null;
  if (raw is List<Object?>) return raw;
  if (raw is List) return List<Object?>.from(raw);
  throw FormatException('Field "$key" must be an array or null.');
}

@internal
List<String> parseStringList(List<Object?> list, String field) {
  final out = <String>[];
  for (final item in list) {
    if (item is! String) {
      throw FormatException('Array "$field" must contain only strings.');
    }
    out.add(item);
  }
  return List<String>.unmodifiable(out);
}

@internal
List<Map<String, Object?>> parseMapList(List<Object?> list, String field) {
  final out = <Map<String, Object?>>[];
  for (final item in list) {
    if (item is Map<String, Object?>) {
      out.add(item);
    } else if (item is Map) {
      out.add(item.map((k, v) => MapEntry(k.toString(), v)));
    } else {
      throw FormatException('Array "$field" must contain only JSON objects.');
    }
  }
  return List<Map<String, Object?>>.unmodifiable(out);
}

@internal
void forbidKeys(
  Map<String, Object?> json,
  List<String> forbidden,
  String context,
) {
  for (final key in forbidden) {
    if (json.containsKey(key)) {
      throw FormatException(
        'Forbidden legacy heavy field "$key" present in $context.',
      );
    }
  }
}

@internal
void validateNoInlineAttachmentBytes(List<Map<String, Object?>> attachments) {
  for (final att in attachments) {
    if (att.containsKey('bytesBase64')) {
      throw const FormatException(
        'Forbidden inline bytesBase64 present in wire attachment summary.',
      );
    }
  }
}
