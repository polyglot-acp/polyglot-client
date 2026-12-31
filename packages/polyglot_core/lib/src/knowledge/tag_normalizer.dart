import 'knowledge_models.dart';

/// ADR 0016 taxonomy cardinality, physical bandwidth caps, and explicit
/// on-demand maintenance defaults.
abstract final class KnowledgeGuardrails {
  // --- Physical bandwidth & cardinality caps (structural invariants) ---
  static const int maxTagsPerItem = 5;
  static const int maxNewTagProposalsPerCall = 2;
  static const int activeFolderSoftCap = 24;
  static const int maxDigestSummaryChars = 140;
  static const int maxRadarUtf8Bytes = 1536;
  static const int maxStageARelatedCards = 5;
  static const int maxStageACandidateMocs = 3;
  static const int maxStageATokens = 2500;
  static const int maxStageAUtf8Bytes = 8192;
  static const int maxAutoMocsPerPass = 5;

  // --- Explicit on-demand compaction / consolidation defaults ---
  // Used only when a human or agent explicitly invokes CompactionPlanner or
  // KbConsolidator (never used as silent background auto-trigger gates).
  static const int coldOrphanPruneDays = 30;
  static const int inboxPromotionThreshold = 4;
  static const int autoMocClusterThreshold = 4;
}

final RegExp _asciiTokenPattern = RegExp(r'[A-Za-z0-9][A-Za-z0-9_.:/-]*');
final RegExp _subSegmentSepPattern = RegExp(r'[_.:/-]');
final RegExp _subSegmentSplitPattern = RegExp(r'[_.:/-]+');
final RegExp _cjkRunPattern =
    RegExp(r'[\u4E00-\u9FFF\u3040-\u30FF\uAC00-\uD7AF]+');

/// Converts a canonical hyphenated slug (e.g. `'table-tennis'`) into Title Case
/// (`'Table Tennis'`), falling back to [fallback] when blank.
String titleCaseFromSlug(String slug, {String fallback = ''}) {
  final words = slug
      .split('-')
      .where((part) => part.isNotEmpty)
      .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
      .join(' ');
  return words.isEmpty ? fallback : words;
}

/// Tokenizes [text] into lowercase lexical search tokens covering both ASCII
/// technical identifiers (`foo_bar`, `0x8007`, `D09C`) and CJK unigrams/bigrams
/// for pure-local FTS/lexical retrieval without external dependencies.
Set<String> tokenizeKnowledgeText(String text) {
  final tokens = <String>{};
  if (text.trim().isEmpty) return tokens;

  // 1. ASCII / Latin alphanumeric words & technical identifiers.
  for (final match in _asciiTokenPattern.allMatches(text)) {
    final full = match.group(0)!.toLowerCase();
    if (full.length >= 2) {
      tokens.add(full);
    }
    // Also index sub-segments split on path/symbol punctuation so e.g.
    // "polyglot_knowledge.db" matches "knowledge" and "polyglot".
    if (_subSegmentSepPattern.hasMatch(full)) {
      for (final part in full.split(_subSegmentSplitPattern)) {
        if (part.length >= 2) {
          tokens.add(part);
        }
      }
    }
  }

  // 2. CJK runs -> unigrams + bigrams for accurate Chinese/Japanese/Korean matching.
  for (final match in _cjkRunPattern.allMatches(text)) {
    final run = match.group(0)!;
    for (var i = 0; i < run.length; i++) {
      tokens.add(run[i]);
      if (i + 1 < run.length) {
        tokens.add(run.substring(i, i + 2));
      }
    }
  }

  return tokens;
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
