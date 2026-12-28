import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../session/session_ports.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';

/// Single match located inside a transcript's entries for in-thread `Ctrl+F`.
final class InThreadMatch {
  const InThreadMatch({
    required this.entryIndex,
    required this.entryId,
    required this.occurrenceIndexInEntry,
  });

  final int entryIndex;
  final String entryId;
  final int occurrenceIndexInEntry;
}

/// Computes ordered case-insensitive substring matches across a thread's entries.
List<InThreadMatch> computeInThreadMatches(
  List<TranscriptEntry> entries,
  String rawQuery,
) {
  final needle = rawQuery.trim().toLowerCase();
  if (needle.isEmpty) return const [];

  final matches = <InThreadMatch>[];
  for (var i = 0; i < entries.length; i++) {
    final entry = entries[i];
    final haystack = _searchableTextForEntry(entry);
    if (haystack.isEmpty) continue;
    final lower = haystack.toLowerCase();
    var start = 0;
    var occ = 0;
    while (true) {
      final idx = lower.indexOf(needle, start);
      if (idx < 0) break;
      matches.add(
        InThreadMatch(
          entryIndex: i,
          entryId: entry.id,
          occurrenceIndexInEntry: occ++,
        ),
      );
      start = idx + needle.length;
    }
  }
  return List<InThreadMatch>.unmodifiable(matches);
}

String _searchableTextForEntry(TranscriptEntry entry) => switch (entry) {
  final UserPromptEntry u => u.text,
  final AssistantMessageEntry a => a.text,
  final ThoughtEntry t => t.text,
  final ToolCallEntry tc => [
    tc.title,
    for (final loc in tc.locations) loc.path,
  ].join('\n'),
  final ProviderHandoffEntry h =>
      '${h.toAgentName} ${h.toModelLabel ?? ''} ${h.summaryNote ?? ''}',
  final CompactionEntry c => '${c.summary ?? ''} ${c.error ?? ''}',
  final ChildCompletionEntry c =>
    '${c.childTitle ?? ''} ${c.childSessionId} ${c.sourceNodeId} '
    '${c.summary ?? ''} ${c.error ?? ''}',
  final LocalShellEntry s => '${s.command}\n${s.stdout}\n${s.stderr}',
};

/// Renders an excerpt containing [kSearchHighlightStart]..[kSearchHighlightEnd]
/// markers with accent highlighting on matched spans.
final class HighlightedSnippetText extends StatelessWidget {
  const HighlightedSnippetText({
    super.key,
    required this.snippet,
    required this.baseStyle,
    this.highlightColor,
    this.maxLines = 2,
  });

  final String snippet;
  final TextStyle baseStyle;
  final Color? highlightColor;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final accent = highlightColor ?? colors.accentPrimary;
    final spans = <InlineSpan>[];

    var cursor = 0;
    while (cursor < snippet.length) {
      final startIdx = snippet.indexOf(kSearchHighlightStart, cursor);
      if (startIdx < 0) {
        spans.add(TextSpan(text: snippet.substring(cursor), style: baseStyle));
        break;
      }
      if (startIdx > cursor) {
        spans.add(
          TextSpan(text: snippet.substring(cursor, startIdx), style: baseStyle),
        );
      }
      final matchStart = startIdx + kSearchHighlightStart.length;
      final endIdx = snippet.indexOf(kSearchHighlightEnd, matchStart);
      if (endIdx < 0) {
        spans.add(
          TextSpan(text: snippet.substring(matchStart), style: baseStyle),
        );
        break;
      }
      spans.add(
        TextSpan(
          text: snippet.substring(matchStart, endIdx),
          style: baseStyle.copyWith(
            color: accent,
            fontWeight: FontWeight.w600,
            backgroundColor: accent.withValues(alpha: 0.14),
          ),
        ),
      );
      cursor = endIdx + kSearchHighlightEnd.length;
    }

    return Text.rich(
      TextSpan(children: spans),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// Docked `Ctrl+F` / `⌘F` in-thread search bar positioned at the top of the
/// transcript viewport with live match counter, next/prev jump, and Esc close.
final class TranscriptSearchBar extends StatelessWidget {
  const TranscriptSearchBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.query,
    required this.matchCount,
    required this.activeMatchIndex,
    required this.onQueryChanged,
    required this.onNext,
    required this.onPrevious,
    required this.onClose,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String query;
  final int matchCount;
  final int activeMatchIndex;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final hasQuery = query.trim().isNotEmpty;
    final counterLabel = !hasQuery
        ? ''
        : (matchCount == 0
              ? l10n.transcriptNoMatches
              : '${activeMatchIndex + 1} / $matchCount');

    return SelectionContainer.disabled(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colors.bgElevated,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: colors.borderSubtle.withValues(alpha: 0.85),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: context.isDark ? 0.34 : 0.08),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Focus(
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
              return KeyEventResult.ignored;
            }
            // CJK IME safety: let Enter/Esc operate on the OS candidate list.
            final composing = controller.value.composing;
            if (composing.isValid && !composing.isCollapsed) {
              return KeyEventResult.ignored;
            }
            if (event.logicalKey == LogicalKeyboardKey.escape) {
              onClose();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.numpadEnter) {
              if (HardwareKeyboard.instance.isShiftPressed) {
                onPrevious();
              } else {
                onNext();
              }
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.f3) {
              if (HardwareKeyboard.instance.isShiftPressed) {
                onPrevious();
              } else {
                onNext();
              }
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(PolyglotIcons.search, size: 14, color: colors.textMuted),
              const SizedBox(width: 8),
              SizedBox(
                width: 210,
                child: TextField(
                  controller: controller,
                  focusNode: focusNode,
                  autofocus: true,
                  onChanged: onQueryChanged,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w400,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 4),
                    hintText: l10n.transcriptFindPlaceholder,
                    hintStyle: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 12.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                ),
              ),
              if (counterLabel.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  counterLabel,
                  style: PolyglotTypography.mono(
                    matchCount == 0 ? colors.statusDanger : colors.textMuted,
                    size: 11,
                  ),
                ),
              ],
              const SizedBox(width: 6),
              PolyglotIconButton(
                icon: Icons.keyboard_arrow_up_rounded,
                tooltip: 'Previous match (Shift+Enter)',
                size: 15,
                padding: const EdgeInsets.all(4),
                onPressed: matchCount > 0 ? onPrevious : null,
              ),
              PolyglotIconButton(
                icon: Icons.keyboard_arrow_down_rounded,
                tooltip: 'Next match (Enter)',
                size: 15,
                padding: const EdgeInsets.all(4),
                onPressed: matchCount > 0 ? onNext : null,
              ),
              PolyglotIconButton(
                icon: PolyglotIcons.close,
                tooltip: 'Close search (Esc)',
                size: 14,
                padding: const EdgeInsets.all(4),
                onPressed: onClose,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
