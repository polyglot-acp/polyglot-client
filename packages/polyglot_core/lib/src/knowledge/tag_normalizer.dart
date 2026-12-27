import 'knowledge_models.dart';

/// ADR 0016 taxonomy cardinality & budget guardrails.
abstract final class KnowledgeGuardrails {
  static const int maxTagsPerItem = 5;
  static const int maxNewTagProposalsPerCall = 2;
  static const int activeFolderSoftCap = 24;
  static const int maxDigestSummaryChars = 140;
  static const int maxRadarUtf8Bytes = 1536;
  static const int coldOrphanPruneDays = 30;
  static const int inboxPromotionThreshold = 4;
}

/// Normalizes a raw tag label or ID into canonical slug form:
/// trims whitespace, strips leading `#` or `tag-` prefix, lowercases ASCII,
/// and collapses whitespace/underscores/slashes into `-`.
String normalizeTagName(String raw) {
  var s = raw.trim();
  while (s.startsWith('#')) {
    s = s.substring(1).trim();
  }
  if (s.toLowerCase().startsWith('tag-') && s.length > 4) {
    s = s.substring(4);
  }
  s = s.toLowerCase();
  s = s.replaceAll(RegExp(r'[\s_/]+'), '-');
  s = s.replaceAll(RegExp(r'-{2,}'), '-');
  s = s.replaceAll(RegExp(r'^-+|-+$'), '');
  return s;
}

/// Derives the canonical tag ID for a normalized tag name.
String canonicalTagIdFor(String rawOrNormalized) {
  final norm = normalizeTagName(rawOrNormalized);
  if (norm.isEmpty) return '';
  return 'tag-$norm';
}

/// Truncates a digest summary cleanly to [KnowledgeGuardrails.maxDigestSummaryChars].
String sanitizeDigestSummary(String raw) {
  final singleLine = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (singleLine.length <= KnowledgeGuardrails.maxDigestSummaryChars) {
    return singleLine;
  }
  return '${singleLine.substring(0, KnowledgeGuardrails.maxDigestSummaryChars - 1)}…';
}

/// Resolves tag inputs transparently through [TagAlias] chains with cycle protection.
class AliasResolver {
  AliasResolver({
    required Iterable<TagEntry> tags,
    required Iterable<TagAlias> aliases,
  })  : _tagsById = <String, TagEntry>{for (final t in tags) t.id: t},
        _aliasesByNorm = <String, TagAlias>{
          for (final a in aliases) normalizeTagName(a.aliasNormalized): a,
        };

  final Map<String, TagEntry> _tagsById;
  final Map<String, TagAlias> _aliasesByNorm;

  /// Resolves [rawTagOrId] to its canonical tag ID if known via alias or existing tag;
  /// otherwise returns the deterministic `tag-<normalized>` ID (or empty string if blank).
  String resolveToCanonicalTagId(String rawTagOrId) {
    final trimmed = rawTagOrId.trim();
    if (trimmed.isEmpty) return '';

    var candidateId = _tagsById.containsKey(trimmed)
        ? trimmed
        : canonicalTagIdFor(trimmed);
    var norm = normalizeTagName(trimmed);
    if (norm.isEmpty) return '';

    final visited = <String>{};
    while (visited.add(norm)) {
      final alias = _aliasesByNorm[norm];
      if (alias == null) {
        break;
      }
      candidateId = alias.canonicalTagId;
      final targetTag = _tagsById[candidateId];
      norm = targetTag != null
          ? normalizeTagName(targetTag.canonicalName)
          : normalizeTagName(candidateId);
    }

    return candidateId;
  }

  /// Resolves, deduplicates, and caps a list of tag names/IDs to [maxCount].
  List<String> resolveAndCap(
    Iterable<String> rawTags, {
    int maxCount = KnowledgeGuardrails.maxTagsPerItem,
  }) {
    final seen = <String>{};
    final result = <String>[];
    for (final raw in rawTags) {
      final resolved = resolveToCanonicalTagId(raw);
      if (resolved.isEmpty || !seen.add(resolved)) {
        continue;
      }
      result.add(resolved);
      if (result.length >= maxCount) {
        break;
      }
    }
    return List<String>.unmodifiable(result);
  }
}
