import 'package:acp/acp.dart';
import 'package:path/path.dart' as p;

import 'goal_format.dart';
import 'transcript_models.dart';

/// User-configurable options for Markdown transcript export.
final class TranscriptExportOptions {
  const TranscriptExportOptions({
    this.includeThoughts = true,
    this.includeToolCallsAndDiffs = true,
    this.includeTurnMetrics = true,
    this.includeMetadataHeader = true,
  });

  /// Include collapsible `<details>` blocks for assistant reasoning/thoughts.
  final bool includeThoughts;

  /// Include collapsible `<details>` blocks for tool calls, outputs, and diffs.
  final bool includeToolCallsAndDiffs;

  /// Include per-turn token usage & timing summary footers.
  final bool includeTurnMetrics;

  /// Include the top-level document title & session metadata block.
  final bool includeMetadataHeader;

  TranscriptExportOptions copyWith({
    bool? includeThoughts,
    bool? includeToolCallsAndDiffs,
    bool? includeTurnMetrics,
    bool? includeMetadataHeader,
  }) => TranscriptExportOptions(
    includeThoughts: includeThoughts ?? this.includeThoughts,
    includeToolCallsAndDiffs:
        includeToolCallsAndDiffs ?? this.includeToolCallsAndDiffs,
    includeTurnMetrics: includeTurnMetrics ?? this.includeTurnMetrics,
    includeMetadataHeader: includeMetadataHeader ?? this.includeMetadataHeader,
  );
}

/// Converts a [SessionSnapshot] into clean, GitHub-Flavored Markdown suitable
/// for saving as a `.md` file or pasting directly into docs/PRs.
abstract final class TranscriptExporter {
  /// Builds a clean sanitized `.md` file name for [snapshot].
  static String suggestedFileName(SessionSnapshot snapshot, {DateTime? now}) {
    final ts = now ?? snapshot.updatedAt ?? DateTime.now();
    final date =
        '${ts.year.toString().padLeft(4, '0')}-'
        '${ts.month.toString().padLeft(2, '0')}-'
        '${ts.day.toString().padLeft(2, '0')}';
    final rawTitle = snapshot.displayTitle.toLowerCase();
    final slug = rawTitle
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]+'), '-')
        .replaceAll(RegExp(r'-{2,}'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    final clipped = slug.length > 42 ? slug.substring(0, 42) : slug;
    final stem = clipped.isEmpty ? 'session' : clipped;
    return 'polyglot-$stem-$date.md';
  }

  /// Renders [snapshot] to Markdown honoring [options].
  static String toMarkdown(
    SessionSnapshot snapshot, {
    TranscriptExportOptions options = const TranscriptExportOptions(),
    String Function(String agentId)? resolveAgentName,
    DateTime? exportedAt,
  }) {
    final buf = StringBuffer();
    String agentLabel(String? agentId) {
      if (agentId == null || agentId.isEmpty) return 'Assistant';
      if (resolveAgentName != null) return resolveAgentName(agentId);
      return switch (agentId) {
        'agy' => 'Antigravity',
        'codex' => 'Codex',
        'grok' => 'Grok',
        _ => agentId,
      };
    }

    if (options.includeMetadataHeader) {
      final providers = snapshot.effectiveParticipatingAgentIds
          .map(agentLabel)
          .join(', ');
      final when = (exportedAt ?? DateTime.now()).toIso8601String();
      buf
        ..writeln('# ${snapshot.displayTitle}')
        ..writeln()
        ..writeln('> **Exported from Polyglot** · $when  ')
        ..writeln(
          '> **Workspace:** `${snapshot.hasWorkspace ? snapshot.workspacePath : 'General (no workspace)'}`  ',
        )
        ..writeln('> **Agents:** $providers');
      if (snapshot.activeGoal != null &&
          snapshot.activeGoal!.status != GoalStatus.idle) {
        final goal = snapshot.activeGoal!;
        buf.writeln(
          '> **Goal (`${goal.status.wireValue}`):** ${goal.objective ?? '(active goal)'}',
        );
      }
      buf
        ..writeln()
        ..writeln('---')
        ..writeln();
    }

    for (final entry in snapshot.activeMainlineEntries) {
      switch (entry) {
        case final UserPromptEntry prompt:
          final goalTask = GoalPromptFormat.parseGoalTask(prompt.text);
          final body = goalTask != null
              ? (goalTask.isNotEmpty ? goalTask : '/goal')
              : prompt.text;
          final badges = <String>[
            if (prompt.isCrossSessionDispatched)
              'From session: ${prompt.sourceSessionTitle ?? prompt.sourceSessionId}',
            if (goalTask != null) 'Goal',
            if (prompt.invokedSkillLabel != null &&
                prompt.invokedSkillLabel!.isNotEmpty)
              'Skill: ${prompt.invokedSkillLabel}',
          ];
          final badgeSuffix = badges.isEmpty ? '' : ' · _${badges.join(' · ')}_';
          buf
            ..writeln('## You$badgeSuffix')
            ..writeln()
            ..writeln(body.trim());
          if (prompt.attachments.isNotEmpty) {
            buf.writeln();
            for (final att in prompt.attachments) {
              buf.writeln('- Attachment: `${att.displayName}` (${att.kind.name})');
            }
          }
          buf.writeln();

        case final ProviderHandoffEntry handoff:
          buf
            ..writeln(
              '> *Switched from ${agentLabel(handoff.fromAgentId)} to '
              '${handoff.toAgentName}'
              '${handoff.toModelLabel != null ? ' (${handoff.toModelLabel})' : ''}'
              '${handoff.summaryNote != null ? ' — ${handoff.summaryNote}' : ''}*',
            )
            ..writeln();

        case final CompactionEntry compaction:
          buf
            ..writeln(
              '> *Context compacted (${compaction.status.wireValue})'
              '${compaction.summary != null ? ' — ${compaction.summary}' : ''}*',
            )
            ..writeln();

        case final ChildCompletionEntry child:
          final detail = (child.error != null && child.error!.trim().isNotEmpty)
              ? child.error!.trim()
              : (child.summary?.trim() ?? '');
          buf
            ..writeln(
              '> *Child session "${child.displayTitle}" '
              '(${child.sourceNodeId}) ${child.status.wireValue}'
              '${detail.isNotEmpty ? ' — $detail' : ''}*',
            )
            ..writeln();

        case final LocalShellEntry shell:
          final scopeTag = shell.sharedWithAgent ? 'Shell (!)' : 'Local Shell (!!)';
          buf
            ..writeln('### $scopeTag: `${shell.command}`')
            ..writeln();
          final out = shell.combinedOutput;
          if (out.isNotEmpty) {
            buf
              ..writeln('```text')
              ..writeln(out)
              ..writeln('```')
              ..writeln();
          }

        case final ThoughtEntry thought:
          if (!options.includeThoughts) break;
          final text = thought.text.trim();
          if (text.isEmpty) break;
          final dur = thought.completedAt != null
              ? thought.durationAt(thought.completedAt!)
              : null;
          final label = dur != null && dur.inSeconds > 0
              ? 'Thought for ${dur.inSeconds}s'
              : 'Thought';
          buf
            ..writeln('<details>')
            ..writeln('<summary>$label</summary>')
            ..writeln()
            ..writeln(text)
            ..writeln()
            ..writeln('</details>')
            ..writeln();

        case final ToolCallEntry tool:
          if (!options.includeToolCallsAndDiffs) break;
          _writeToolCall(buf, tool, workspacePath: snapshot.workspacePath);

        case final AssistantMessageEntry message:
          final cleaned = GoalPromptFormat.stripHtmlComments(message.text).trim();
          final outcome = GoalPromptFormat.detectOutcome(message.text);
          if (cleaned.isEmpty && outcome == null) break;
          final who = agentLabel(message.agentId);
          final modelTag =
              message.modelLabel != null && message.modelLabel!.isNotEmpty
              ? ' (${message.modelLabel})'
              : '';
          buf
            ..writeln('### $who$modelTag')
            ..writeln();
          if (cleaned.isNotEmpty) {
            buf
              ..writeln(cleaned)
              ..writeln();
          }
          if (outcome != null) {
            final label = outcome == GoalOutcome.completed
                ? 'Goal completed'
                : 'Goal cancelled';
            buf
              ..writeln('> **$label**')
              ..writeln();
          }
          if (options.includeTurnMetrics &&
              (message.turnUsage != null ||
                  (message.turnDurationMs != null &&
                      message.turnDurationMs! > 0))) {
            final metrics = _formatMetrics(
              message.turnUsage,
              message.turnDurationMs,
            );
            if (metrics.isNotEmpty) {
              buf
                ..writeln('_${metrics.join(' · ')}_')
                ..writeln();
            }
          }
      }
    }

    return '${buf.toString().trimRight()}\n';
  }

  static void _writeToolCall(
    StringBuffer buf,
    ToolCallEntry tool, {
    required String workspacePath,
  }) {
    final kind = (tool.kind ?? 'tool').toUpperCase();
    final status = tool.status.name;
    final safeTitle = _escapeHtml(tool.title);
    buf
      ..writeln('<details>')
      ..writeln('<summary><code>$kind</code> $safeTitle ($status)</summary>')
      ..writeln();

    if (tool.locations.isNotEmpty) {
      for (final loc in tool.locations) {
        final rel = _displayPath(loc.path, workspacePath);
        final line = loc.line != null ? ':${loc.line}' : '';
        buf.writeln('- File: `$rel$line`');
      }
      buf.writeln();
    }

    for (final content in tool.content) {
      switch (content) {
        case final ToolCallTerminalContent term:
          if (term.command != null && term.command!.trim().isNotEmpty) {
            _writeFenced(buf, 'bash', term.command!.trim());
          }
          if (term.output != null && term.output!.trim().isNotEmpty) {
            _writeFenced(buf, 'text', term.output!.trimRight());
          }
        case final ToolCallDiffContent diff:
          final rel = _displayPath(diff.path, workspacePath);
          final patch = _buildSimpleUnifiedDiff(
            rel,
            diff.oldText ?? '',
            diff.newText,
          );
          _writeFenced(buf, 'diff', patch);
        case final ToolCallBlockContent block:
          if (block.block is TextContent) {
            final t = (block.block as TextContent).text.trim();
            if (t.isNotEmpty) {
              _writeFenced(buf, 'text', t);
            }
          }
        case ToolCallUnknownContent():
          break;
      }
    }

    buf
      ..writeln('</details>')
      ..writeln();
  }

  static String _buildSimpleUnifiedDiff(
    String relPath,
    String oldText,
    String newText,
  ) {
    final out = StringBuffer()
      ..writeln('--- a/$relPath')
      ..writeln('+++ b/$relPath');
    final oldLines = oldText.isEmpty ? const <String>[] : oldText.split('\n');
    final newLines = newText.isEmpty ? const <String>[] : newText.split('\n');
    // Emit a compact readable patch bounded so huge files don't explode exports.
    const maxLinesPerSide = 200;
    for (final line in oldLines.take(maxLinesPerSide)) {
      out.writeln('-$line');
    }
    if (oldLines.length > maxLinesPerSide) {
      out.writeln('... (${oldLines.length - maxLinesPerSide} more removed lines)');
    }
    for (final line in newLines.take(maxLinesPerSide)) {
      out.writeln('+$line');
    }
    if (newLines.length > maxLinesPerSide) {
      out.writeln('... (${newLines.length - maxLinesPerSide} more added lines)');
    }
    return out.toString().trimRight();
  }

  static void _writeFenced(StringBuffer buf, String lang, String content) {
    var fence = '```';
    while (content.contains(fence)) {
      fence = '$fence`';
    }
    buf
      ..writeln('$fence$lang')
      ..writeln(content)
      ..writeln(fence)
      ..writeln();
  }

  static String _displayPath(String rawPath, String workspacePath) {
    if (workspacePath.isEmpty) return rawPath;
    try {
      final rel = p.relative(rawPath, from: workspacePath);
      if (!rel.startsWith('..')) return rel.replaceAll('\\', '/');
    } catch (_) {}
    return rawPath;
  }

  static String _escapeHtml(String raw) => raw
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  static List<String> _formatMetrics(TokenUsage? usage, int? durationMs) {
    final parts = <String>[];
    String compact(int n) {
      if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
      if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
      return '$n';
    }

    if (usage != null) {
      if (usage.inputTokens != null && usage.inputTokens! > 0) {
        parts.add('${compact(usage.inputTokens!)} in');
      }
      if (usage.outputTokens != null && usage.outputTokens! > 0) {
        parts.add('${compact(usage.outputTokens!)} out');
      }
      if (usage.cachedReadTokens != null && usage.cachedReadTokens! > 0) {
        parts.add('${compact(usage.cachedReadTokens!)} cached');
      }
      if (usage.thoughtTokens != null && usage.thoughtTokens! > 0) {
        parts.add('${compact(usage.thoughtTokens!)} thought');
      }
    }
    if (durationMs != null && durationMs > 0) {
      final secs = durationMs / 1000.0;
      parts.add(
        secs >= 10
            ? '${secs.toStringAsFixed(0)}s'
            : '${secs.toStringAsFixed(1)}s',
      );
    }
    return parts;
  }
}
