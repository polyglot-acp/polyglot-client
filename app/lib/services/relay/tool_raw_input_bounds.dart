import 'dart:convert';

/// Maximum serialized UTF-8 byte budget for a tool call's `rawInput` payload
/// relayed across Hub snapshots/deltas (4 KiB, matching Rust `acpd-core`
/// ADR 0006 memory safety).
const int maxToolRawInputBytes = 4 * 1024;

/// Applies [boundToolRawInput] to `entry['rawInput']` and recursively applies
/// [capChildEntry] to any `entry['landedTrace']` entries, preserving zero-copy
/// identity when no mutations are needed.
Map<String, Object?> capWireEntryToolRawInput(
  Map<String, Object?> entry,
  Map<String, Object?> Function(Map<String, Object?>) capChildEntry,
) {
  Map<String, Object?>? mutated;
  Map<String, Object?> ensureCopy() =>
      mutated ??= Map<String, Object?>.of(entry);

  if (entry.containsKey('rawInput') && entry['rawInput'] != null) {
    final rawInput = entry['rawInput'];
    final bounded = boundToolRawInput(rawInput);
    if (!identical(bounded, rawInput)) {
      final copy = ensureCopy();
      if (bounded == null) {
        copy.remove('rawInput');
      } else {
        copy['rawInput'] = bounded;
      }
    }
  }

  final trace = entry['landedTrace'];
  if (trace is List && trace.isNotEmpty) {
    List<Object?>? updatedTrace;
    for (var i = 0; i < trace.length; i++) {
      final item = trace[i];
      if (item is Map) {
        final itemMap = item is Map<String, Object?>
            ? item
            : item.map((k, v) => MapEntry(k.toString(), v));
        final capped = capChildEntry(itemMap);
        if (!identical(capped, itemMap)) {
          updatedTrace ??= List<Object?>.of(trace);
          updatedTrace[i] = capped;
        }
      }
    }
    if (updatedTrace != null) {
      ensureCopy()['landedTrace'] = updatedTrace;
    }
  }

  return mutated ?? entry;
}

/// Bounds a tool `rawInput` JSON payload to [maxToolRawInputBytes] UTF-8 bytes
/// so cold-restored SQLite snapshots never relay giant file/prompt blobs while
/// preserving compact MCP routing metadata intact.
Object? boundToolRawInput(Object? value) {
  if (value == null) return null;
  if (_encodedUtf8Bytes(value) <= maxToolRawInputBytes) return value;

  final compacted = _compactRawInputValue(
    value,
    depth: 0,
    maxDepth: 6,
    maxStrBytes: 256,
    maxItems: 16,
    maxKeys: 32,
  );
  if (_encodedUtf8Bytes(compacted) <= maxToolRawInputBytes) return compacted;

  final tight = _compactRawInputValue(
    value,
    depth: 0,
    maxDepth: 4,
    maxStrBytes: 64,
    maxItems: 8,
    maxKeys: 24,
  );
  if (_encodedUtf8Bytes(tight) <= maxToolRawInputBytes) return tight;

  if (tight is Map<String, Object?>) {
    final kept = <String, Object?>{};
    for (final entry in tight.entries) {
      kept[entry.key] = entry.value;
      if (_encodedUtf8Bytes(kept) > maxToolRawInputBytes) {
        kept.remove(entry.key);
      }
    }
    return kept.isEmpty ? null : kept;
  }
  return null;
}

int _encodedUtf8Bytes(Object? value) {
  try {
    return utf8.encode(jsonEncode(value)).length;
  } catch (_) {
    return maxToolRawInputBytes + 1;
  }
}

Object? _compactRawInputValue(
  Object? value, {
  required int depth,
  required int maxDepth,
  required int maxStrBytes,
  required int maxItems,
  required int maxKeys,
}) {
  if (value == null || value is bool || value is num) return value;
  if (value is String) return _truncateUtf8WithEllipsis(value, maxStrBytes);
  if (depth >= maxDepth) return '…';
  if (value is List) {
    return <Object?>[
      for (var i = 0; i < value.length && i < maxItems; i++)
        _compactRawInputValue(
          value[i],
          depth: depth + 1,
          maxDepth: maxDepth,
          maxStrBytes: maxStrBytes,
          maxItems: maxItems,
          maxKeys: maxKeys,
        ),
    ];
  }
  if (value is Map) {
    final out = <String, Object?>{};
    var count = 0;
    for (final entry in value.entries) {
      if (count >= maxKeys) break;
      final k = _truncateUtf8WithEllipsis(entry.key.toString(), 96);
      out[k] = _compactRawInputValue(
        entry.value,
        depth: depth + 1,
        maxDepth: maxDepth,
        maxStrBytes: maxStrBytes,
        maxItems: maxItems,
        maxKeys: maxKeys,
      );
      count++;
    }
    return out;
  }
  return _truncateUtf8WithEllipsis(value.toString(), maxStrBytes);
}

String _truncateUtf8WithEllipsis(String input, int maxBytes) {
  final bytes = utf8.encode(input);
  if (bytes.length <= maxBytes) return input;
  var end = maxBytes - 3; // Reserve 3 UTF-8 bytes for '…'.
  while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
    end--;
  }
  return '${utf8.decode(bytes.sublist(0, end))}…';
}
