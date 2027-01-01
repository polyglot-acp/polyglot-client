/// Deterministic SQLite FTS5 query sanitizer and CJK indexing helpers
/// (`ADR 0016 Stage 2`).
///
/// Guarantees that arbitrary user/agent search input (quotes, unbalanced
/// parentheses, FTS5 boolean keywords like `NOT`/`OR`/`AND`/`NEAR`, wildcards
/// `*`, leading `-`, punctuation, or CJK text) is translated into valid FTS5
/// `MATCH` syntax and never throws `SqliteException`.
final class Fts5QueryPlan {
  const Fts5QueryPlan({
    required this.conjunctiveQuery,
    required this.disjunctiveQuery,
    required this.terms,
  });

  /// Empty query plan when input contains no indexable lexical/CJK terms.
  static const Fts5QueryPlan empty = Fts5QueryPlan(
    conjunctiveQuery: '',
    disjunctiveQuery: '',
    terms: <String>[],
  );

  /// Strict `AND`-joined FTS5 `MATCH` expression (highest precision).
  final String conjunctiveQuery;

  /// Relaxed `OR`-joined FTS5 `MATCH` expression (recall fallback for multi-term
  /// queries when `AND` yields fewer than `limit` hits).
  final String disjunctiveQuery;

  /// Ordered deduplicated sanitized tokens used to construct the FTS5 queries.
  final List<String> terms;

  bool get isEmpty => terms.isEmpty;
  bool get hasMultipleTerms => terms.length > 1;
}

final RegExp _asciiSegmentPattern = RegExp(r'[A-Za-z0-9]+');
final RegExp _cjkRunPattern = RegExp(
  r'[\u4E00-\u9FFF\u3040-\u30FF\uAC00-\uD7AF]+',
);
final RegExp _unicodeWordPattern = RegExp(r'[\p{L}\p{N}]+', unicode: true);

/// Maximum number of terms emitted into a single FTS5 `MATCH` expression to
/// keep query parsing and execution strictly $O(1)$ bounded (`< 5 ms`).
const int maxFts5QueryTerms = 16;

/// Formats verbatim `entities[]` into a single space-separated string for
/// `kb_cards.entities_text` / `kb_cards_fts.entities`.
String formatCardEntitiesForFts(List<String> entities) {
  if (entities.isEmpty) return '';
  final out = <String>[];
  for (final raw in entities) {
    final trimmed = raw.trim();
    if (trimmed.isNotEmpty) {
      out.add(trimmed);
    }
  }
  return out.join(' ');
}

/// Extracts CJK unigrams and bigrams from [title], [summary], and [entities]
/// into a space-separated token string indexed in `kb_cards_fts.cjk_tokens`.
///
/// SQLite FTS5's built-in `unicode61` tokenizer treats contiguous CJK runs as
/// single tokens, which misses substring matches (e.g. searching `"咖啡"` inside
/// `"手冲咖啡参数"`). Pre-emitting CJK unigrams and bigrams enables sub-ms
/// inverted-index matching for Chinese, Japanese, and Korean queries with zero
/// custom SQLite extensions.
String buildCjkIndexText({
  required String title,
  required String summary,
  required List<String> entities,
}) {
  final tokens = <String>{};
  void collect(String text) {
    if (text.isEmpty) return;
    for (final match in _cjkRunPattern.allMatches(text)) {
      final run = match.group(0)!;
      for (var i = 0; i < run.length; i++) {
        tokens.add(run[i]);
        if (i + 1 < run.length) {
          tokens.add(run.substring(i, i + 2));
        }
      }
    }
  }

  collect(title);
  collect(summary);
  for (final entity in entities) {
    collect(entity);
  }
  if (tokens.isEmpty) return '';
  return tokens.join(' ');
}

/// Sanitizes [rawQuery] into a safe [Fts5QueryPlan] that never triggers SQLite
/// FTS5 parser errors.
Fts5QueryPlan buildFts5QueryPlan(String rawQuery) {
  final trimmed = rawQuery.trim();
  if (trimmed.isEmpty) return Fts5QueryPlan.empty;

  final seen = <String>{};
  final ftsTerms = <String>[];

  void addQuotedTerm(String token, {bool allowPrefix = false}) {
    if (ftsTerms.length >= maxFts5QueryTerms) return;
    final clean = token.trim();
    if (clean.isEmpty) return;
    if (!seen.add(clean)) return;
    // Double-quoting every term ensures FTS5 reserved operators (AND, OR, NOT,
    // NEAR) and symbols are treated purely as literal tokens.
    final escaped = clean.replaceAll('"', '""');
    final expr = allowPrefix && clean.length >= 2 ? '"$escaped"*' : '"$escaped"';
    ftsTerms.add(expr);
  }

  // 1. ASCII / Latin alphanumeric segments (splitting on FTS5 punctuation &
  //    delimiters like `-`, `*`, `:`, `/`, `.`, `_`, quotes, parens).
  for (final match in _asciiSegmentPattern.allMatches(trimmed)) {
    final seg = match.group(0)!.toLowerCase();
    if (seg.isEmpty) continue;
    // Keep single alphanumeric characters only if the whole query has no longer
    // tokens, so noise characters don't dilute conjunctive matching.
    if (seg.length >= 2) {
      addQuotedTerm(seg, allowPrefix: true);
    }
  }

  // 2. CJK runs -> bigrams when length >= 2 (matching `cjk_tokens` index), or
  //    single character when length == 1.
  for (final match in _cjkRunPattern.allMatches(trimmed)) {
    final run = match.group(0)!;
    if (run.length == 1) {
      addQuotedTerm(run);
    } else {
      for (var i = 0; i + 1 < run.length; i++) {
        addQuotedTerm(run.substring(i, i + 2));
      }
    }
  }

  // 3. Fallback for non-ASCII, non-CJK Unicode scripts (e.g. accented Latin,
  //    Cyrillic, Greek) or single-character alphanumeric queries.
  if (ftsTerms.isEmpty) {
    final unicodeWords = _unicodeWordPattern
        .allMatches(trimmed)
        .map((m) => m.group(0)!.toLowerCase());
    for (final word in unicodeWords) {
      addQuotedTerm(word, allowPrefix: word.length >= 2);
    }
  }

  if (ftsTerms.isEmpty || rawQuery.isNotEmpty) return Fts5QueryPlan.empty;

  return Fts5QueryPlan(
    conjunctiveQuery: ftsTerms.join(' AND '),
    disjunctiveQuery: ftsTerms.join(' OR '),
    terms: List<String>.unmodifiable(ftsTerms),
  );
}
