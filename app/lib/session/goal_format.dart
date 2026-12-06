/// Outcome sentinel emitted by Antigravity `/goal` autonomous runs.
enum GoalOutcome { completed, cancelled }

/// Parsing and formatting helpers for `/goal` prompts, slash-command argument
/// hints, and HTML comment protocol markers (`<!-- GOAL_COMPLETE -->`,
/// `<!-- GOAL_CANCELLED -->`).
abstract final class GoalPromptFormat {
  static final RegExp _goalPrefixPattern = RegExp(
    r'^/goal(?:\s+([\s\S]*))?$',
    caseSensitive: false,
  );

  static const Map<String, String> _knownCommandHints = <String, String>{
    'goal': '<task>',
    'schedule': '<when & task>',
    'browser': '<web task>',
    'plan': '<task>',
    'grill-me': '<topic>',
    'teamwork': '<project>',
    'boost': '<task>',
    'swarm': '<task>',
  };

  static const Set<String> _argumentRequiredCommands = <String>{
    'goal',
    'schedule',
    'browser',
    'teamwork',
    'boost',
    'swarm',
  };

  /// Returns the trimmed goal description if [promptText] starts with `/goal`,
  /// an empty string for bare `/goal`, or `null` for non-goal prompts.
  static String? parseGoalTask(String promptText) {
    final trimmed = promptText.trim();
    final match = _goalPrefixPattern.firstMatch(trimmed);
    if (match == null) return null;
    return (match.group(1) ?? '').trim();
  }

  /// Whether [promptText] is a bare `/goal` invocation with no task argument.
  static bool isBareGoalCommand(String promptText) =>
      parseGoalTask(promptText) == '';

  /// Returns an argument hint label for a slash command popover row, preferring
  /// the server-advertised [advertisedHint] when present.
  static String? slashCommandHint(
    String commandName, {
    String? advertisedHint,
  }) {
    final cleanAdvertised = advertisedHint?.trim();
    if (cleanAdvertised != null && cleanAdvertised.isNotEmpty) {
      return cleanAdvertised;
    }
    return _knownCommandHints[commandName.toLowerCase().trim()];
  }

  /// Whether sending `/<commandName>` with zero arguments is invalid and should
  /// prompt the user for a task description instead of wasting an agent turn.
  static bool commandRequiresArgument(String commandName) =>
      _argumentRequiredCommands.contains(commandName.toLowerCase().trim());

  /// Detects the final Antigravity `/goal` outcome sentinel outside code blocks.
  static GoalOutcome? detectOutcome(String markdown) {
    GoalOutcome? outcome;
    for (final span in _nonCodeSpans(markdown)) {
      final chunk = markdown.substring(span.start, span.end);
      for (final m in RegExp(r'<!--\s*(GOAL_COMPLETE|GOAL_CANCELLED)\s*-->').allMatches(chunk)) {
        final token = m.group(1);
        if (token == 'GOAL_COMPLETE') {
          outcome = GoalOutcome.completed;
        } else if (token == 'GOAL_CANCELLED') {
          outcome = GoalOutcome.cancelled;
        }
      }
    }
    return outcome;
  }

  static final RegExp _htmlCommentPattern = RegExp(r'<!--[\s\S]*?-->');

  static final RegExp _trailingPartialOpenerPattern = RegExp(r'<(!-?)?$');

  /// Strips standard HTML comments (`<!-- ... -->`) outside fenced and inline
  /// code spans so protocol sentinels like `<!-- GOAL_COMPLETE -->` never leak
  /// visibly into rendered Markdown prose.
  ///
  /// When [hideTrailingPartialGoalMarker] is true (during live streaming), also
  /// hides an incomplete trailing `<`, `<!`, `<!-`, `<!--`, or `<!-- GOAL_...`
  /// fragment so it does not flash before closing `-->` arrives.
  static String stripHtmlComments(
    String markdown, {
    bool hideTrailingPartialGoalMarker = false,
  }) {
    final hasCommentOpener = markdown.contains('<!--');
    final hasTrailingPartialOpener =
        hideTrailingPartialGoalMarker &&
        _trailingPartialOpenerPattern.hasMatch(markdown);
    if (!hasCommentOpener && !hasTrailingPartialOpener) return markdown;

    final out = StringBuffer();
    final spans = _nonCodeSpans(markdown);
    var cursor = 0;
    var changed = false;

    for (var i = 0; i < spans.length; i++) {
      final span = spans[i];
      if (span.start > cursor) {
        // Preserve code span verbatim.
        out.write(markdown.substring(cursor, span.start));
      }
      final original = markdown.substring(span.start, span.end);
      var segment = original.replaceAll(_htmlCommentPattern, '');
      final isFinalSegment =
          i == spans.length - 1 && span.end == markdown.length;
      if (hideTrailingPartialGoalMarker && isFinalSegment) {
        segment = _stripTrailingPartialGoalMarker(segment);
      }
      if (segment != original) {
        changed = true;
      }
      out.write(segment);
      cursor = span.end;
    }
    if (cursor < markdown.length) {
      out.write(markdown.substring(cursor));
    }

    if (!changed) return markdown;

    // Collapse any trailing whitespace/blank lines left behind by removed comments.
    return out.toString().replaceFirst(RegExp(r'[ \t]*\n\s*$'), '').trimRight();
  }

  static String _stripTrailingPartialGoalMarker(String segment) {
    final ltIdx = segment.lastIndexOf('<');
    if (ltIdx < 0) return segment;
    final tail = segment.substring(ltIdx);
    if (_isPartialGoalMarker(tail)) {
      return segment.substring(0, ltIdx);
    }
    return segment;
  }

  static bool _isPartialGoalMarker(String tail) {
    if (tail.isEmpty) return false;
    if (tail == '<' || tail == '<!' || tail == '<!-' || tail == '<!--') {
      return true;
    }
    if (!tail.startsWith('<!--')) return false;
    final trimmedStart = tail.substring(4).trimLeft();
    if (trimmedStart.isEmpty) return true;
    for (final sentinel in const <String>['GOAL_COMPLETE', 'GOAL_CANCELLED']) {
      if (sentinel.startsWith(trimmedStart)) return true;
      if (trimmedStart.startsWith(sentinel)) {
        final suffix = trimmedStart.substring(sentinel.length).trimLeft();
        if (suffix.isEmpty || suffix == '-' || suffix == '--') return true;
      }
    }
    return false;
  }

  /// Splits [text] into non-code character ranges, skipping fenced code blocks
  /// (` ``` ` / `~~~`) and inline backtick spans.
  static List<({int start, int end})> _nonCodeSpans(String text) {
    final spans = <({int start, int end})>[];
    final len = text.length;
    var i = 0;
    var plainStart = 0;
    var atLineStart = true;

    while (i < len) {
      // Check fenced code block at start of line (allowing up to 3 leading spaces).
      if (atLineStart) {
        var j = i;
        var spaces = 0;
        while (j < len && text.codeUnitAt(j) == 0x20 && spaces < 3) {
          j++;
          spaces++;
        }
        if (j + 2 < len) {
          final fenceChar = text.codeUnitAt(j);
          if (fenceChar == 0x60 || fenceChar == 0x7E) {
            var fenceLen = 0;
            while (j + fenceLen < len &&
                text.codeUnitAt(j + fenceLen) == fenceChar) {
              fenceLen++;
            }
            if (fenceLen >= 3) {
              if (i > plainStart) {
                spans.add((start: plainStart, end: i));
              }
              // Advance to end of opening fence line.
              var k = j + fenceLen;
              while (k < len && text.codeUnitAt(k) != 0x0A) {
                k++;
              }
              if (k < len) k++;
              // Scan until matching closing fence line or EOF.
              while (k < len) {
                final lineStart = k;
                var lineEnd = k;
                while (lineEnd < len && text.codeUnitAt(lineEnd) != 0x0A) {
                  lineEnd++;
                }
                final trimmed = text.substring(lineStart, lineEnd).trim();
                final expected = String.fromCharCode(fenceChar) * fenceLen;
                k = lineEnd < len ? lineEnd + 1 : len;
                if (trimmed.startsWith(expected) &&
                    trimmed.replaceAll(String.fromCharCode(fenceChar), '').isEmpty) {
                  break;
                }
              }
              i = k;
              plainStart = i;
              atLineStart = true;
              continue;
            }
          }
        }
      }

      final ch = text.codeUnitAt(i);
      if (ch == 0x60) {
        // Inline backtick code span.
        var tickCount = 0;
        while (i + tickCount < len && text.codeUnitAt(i + tickCount) == 0x60) {
          tickCount++;
        }
        final delimiter = '`' * tickCount;
        final closeIdx = text.indexOf(delimiter, i + tickCount);
        if (closeIdx >= 0) {
          if (i > plainStart) {
            spans.add((start: plainStart, end: i));
          }
          i = closeIdx + tickCount;
          plainStart = i;
          atLineStart = false;
          continue;
        }
        i += tickCount;
        atLineStart = false;
        continue;
      }

      atLineStart = ch == 0x0A;
      i++;
    }

    if (plainStart < len) {
      spans.add((start: plainStart, end: len));
    }
    return spans;
  }
}
