import 'package:meta/meta.dart';

import 'knowledge_models.dart';
import 'knowledge_ports.dart';

/// Specific reason a synthesized Auto-MOC failed `ADR 0016 §3.4` Hard Grounding.
enum GroundingViolationKind {
  emptyMocBody('empty_moc_body'),
  uncitedLine('uncited_line'),
  missingCard('missing_card'),
  deletedCard('deleted_card'),
  selfCitation('self_citation'),
  isolationBoundaryCrossed('isolation_boundary_crossed');

  const GroundingViolationKind(this.wireValue);
  final String wireValue;
}

/// Structured line-level diagnostic emitted by [GroundingValidator].
@immutable
class GroundingViolation {
  const GroundingViolation({
    required this.lineNumber,
    required this.lineText,
    required this.kind,
    this.citedCardId,
    required this.message,
  });

  final int lineNumber;
  final String lineText;
  final GroundingViolationKind kind;
  final String? citedCardId;
  final String message;
}

/// Structured outcome of validating a synthesized Auto-MOC draft against
/// `ADR 0016 §3.4` Hard Grounding invariants.
@immutable
class GroundingValidationResult {
  const GroundingValidationResult({
    required this.isValid,
    this.citedCardIds = const <String>[],
    this.missingCardIds = const <String>[],
    this.deletedCardIds = const <String>[],
    this.selfCited = false,
    this.uncitedLineNumbers = const <int>[],
    this.violations = const <GroundingViolation>[],
  });

  final bool isValid;
  final List<String> citedCardIds;
  final List<String> missingCardIds;
  final List<String> deletedCardIds;
  final bool selfCited;
  final List<int> uncitedLineNumbers;
  final List<GroundingViolation> violations;

  /// Formats a concise diagnostic message listing offending lines and bad IDs.
  String formatDiagnostic() {
    if (isValid) return 'Grounding valid (${citedCardIds.length} citations).';
    final parts = <String>[];
    if (uncitedLineNumbers.isNotEmpty) {
      parts.add('uncited lines: ${uncitedLineNumbers.join(', ')}');
    }
    if (missingCardIds.isNotEmpty) {
      parts.add('missing cards: ${missingCardIds.join(', ')}');
    }
    if (deletedCardIds.isNotEmpty) {
      parts.add('deleted cards: ${deletedCardIds.join(', ')}');
    }
    if (selfCited) {
      parts.add('self-citation detected');
    }
    final other = violations
        .where(
          (v) =>
              v.kind == GroundingViolationKind.emptyMocBody ||
              v.kind == GroundingViolationKind.isolationBoundaryCrossed,
        )
        .map((v) => v.message)
        .toList(growable: false);
    if (other.isNotEmpty) {
      parts.addAll(other);
    }
    return 'Hard Grounding rejected MOC draft (${parts.join('; ')})';
  }
}

/// Enforces `ADR 0016 §3.4` Hard Grounding (Anti-JPEG Summary Decay) on
/// synthesized Auto-MOC drafts (`kind == KnowledgeCardKind.moc`).
///
/// Invariants:
/// 1. Every non-empty statement/bullet line in a MOC summary MUST cite at least
///    one `[#card_id]`.
/// 2. Every cited `[#card_id]` (including inside headings) MUST resolve to an
///    existing, non-deleted card in [KnowledgeStore], MUST NOT self-cite, and
///    MUST NOT cross a [FolderScope.isolated] privacy boundary.
/// 3. A MOC body MUST contain at least one grounded statement line (empty or
///    headings-only drafts are rejected).
class GroundingValidator {
  const GroundingValidator();

  /// Matches valid `[#card_id]` citations (including non-ASCII/CJK card IDs,
  /// excluding whitespace and nested brackets).
  static final RegExp citationPattern = RegExp(r'\[#([^\s\[\]]+)\]');
  static final RegExp _headingPattern = RegExp(r'^#{1,6}\s+\S');
  static final RegExp _dividerPattern = RegExp(r'^([-*_])\1{2,}$');

  /// Extracts all `[#card_id]` identifiers in order of appearance (deduplicated).
  List<String> extractCitedCardIds(String text) {
    final seen = <String>{};
    final out = <String>[];
    for (final match in citationPattern.allMatches(text)) {
      final id = match.group(1)!;
      if (seen.add(id)) {
        out.add(id);
      }
    }
    return List<String>.unmodifiable(out);
  }

  /// Validates [card] against [store]. Atomic cards pass immediately.
  GroundingValidationResult validate(
    KnowledgeCard card,
    KnowledgeStore store, {
    Map<String, TopicFolder>? foldersById,
  }) {
    if (!card.isMoc) {
      return const GroundingValidationResult(isValid: true);
    }

    final resolvedFolders = foldersById ??
        <String, TopicFolder>{
          for (final f in store.listFolders(includeArchived: true)) f.id: f,
        };

    final lines = card.summary.split(RegExp(r'\r?\n'));
    final violations = <GroundingViolation>[];
    final validCitedIds = <String>{};
    final missingIds = <String>{};
    final deletedIds = <String>{};
    final uncitedLines = <int>[];
    var selfCited = false;
    var statementLineCount = 0;

    for (var i = 0; i < lines.length; i++) {
      final lineNumber = i + 1;
      final trimmed = lines[i].trim();
      if (trimmed.isEmpty || _dividerPattern.hasMatch(trimmed)) {
        continue;
      }

      final isHeading = _headingPattern.hasMatch(trimmed);
      final matches = citationPattern.allMatches(trimmed).toList(growable: false);

      if (!isHeading) {
        statementLineCount++;
        if (matches.isEmpty) {
          uncitedLines.add(lineNumber);
          violations.add(
            GroundingViolation(
              lineNumber: lineNumber,
              lineText: trimmed,
              kind: GroundingViolationKind.uncitedLine,
              message:
                  'Line $lineNumber is missing a required [#card_id] citation.',
            ),
          );
          continue;
        }
      }

      for (final match in matches) {
        final citedId = match.group(1)!;
        if (citedId == card.id) {
          selfCited = true;
          violations.add(
            GroundingViolation(
              lineNumber: lineNumber,
              lineText: trimmed,
              kind: GroundingViolationKind.selfCitation,
              citedCardId: citedId,
              message:
                  'Line $lineNumber self-cites MOC "${card.id}".',
            ),
          );
          continue;
        }

        final target = store.getCard(citedId);
        if (target == null) {
          missingIds.add(citedId);
          violations.add(
            GroundingViolation(
              lineNumber: lineNumber,
              lineText: trimmed,
              kind: GroundingViolationKind.missingCard,
              citedCardId: citedId,
              message:
                  'Line $lineNumber cites non-existent card "[#$citedId]".',
            ),
          );
          continue;
        }

        if (target.isDeleted) {
          deletedIds.add(citedId);
          violations.add(
            GroundingViolation(
              lineNumber: lineNumber,
              lineText: trimmed,
              kind: GroundingViolationKind.deletedCard,
              citedCardId: citedId,
              message:
                  'Line $lineNumber cites soft-deleted card "[#$citedId]".',
            ),
          );
          continue;
        }

        if (!areFolderIsolationScopesCompatible(
          sourceFolderId: card.folderId,
          targetFolderId: target.folderId,
          foldersById: resolvedFolders,
        )) {
          violations.add(
            GroundingViolation(
              lineNumber: lineNumber,
              lineText: trimmed,
              kind: GroundingViolationKind.isolationBoundaryCrossed,
              citedCardId: citedId,
              message:
                  'Line $lineNumber cites "[#$citedId]" across a FolderPolicy.isolated boundary.',
            ),
          );
          continue;
        }

        validCitedIds.add(citedId);
      }
    }

    if (statementLineCount == 0) {
      violations.add(
        const GroundingViolation(
          lineNumber: 1,
          lineText: '',
          kind: GroundingViolationKind.emptyMocBody,
          message:
              'MOC summary must contain at least one grounded statement line with [#card_id].',
        ),
      );
    }

    return GroundingValidationResult(
      isValid: violations.isEmpty,
      citedCardIds: List<String>.unmodifiable(validCitedIds),
      missingCardIds: List<String>.unmodifiable(missingIds),
      deletedCardIds: List<String>.unmodifiable(deletedIds),
      selfCited: selfCited,
      uncitedLineNumbers: List<int>.unmodifiable(uncitedLines),
      violations: List<GroundingViolation>.unmodifiable(violations),
    );
  }
}
