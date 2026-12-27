import 'knowledge_models.dart';

/// Deterministic lossless Markdown + YAML frontmatter exporter (`ADR 0016 §4.3`).
class KnowledgeMarkdownExporter {
  const KnowledgeMarkdownExporter();

  String exportSnapshot(KnowledgeSnapshot snapshot) {
    final buf = StringBuffer()
      ..writeln('---')
      ..writeln('schemaVersion: ${snapshot.schemaVersion}')
      ..writeln('rev: ${snapshot.rev}')
      ..writeln('authorityNodeId: "${_escapeYaml(snapshot.authorityNodeId)}"')
      ..writeln('generatedAtMs: ${snapshot.generatedAtMs}')
      ..writeln('folders: ${snapshot.folders.length}')
      ..writeln('tags: ${snapshot.tags.length}')
      ..writeln('aliases: ${snapshot.aliases.length}')
      ..writeln('overlays: ${snapshot.overlays.length}')
      ..writeln('cards: ${snapshot.cards.length}')
      ..writeln('---')
      ..writeln()
      ..writeln('# Polyglot Knowledge Export (rev ${snapshot.rev})')
      ..writeln();

    final folders = List<TopicFolder>.from(snapshot.folders)
      ..sort((a, b) => a.id.compareTo(b.id));
    buf.writeln('## Topic Folders');
    for (final f in folders) {
      buf.writeln(
        '- **${f.name}** (`${f.id}`) — scope: `${f.policy.scope.wireValue}`, '
        'retention: `${f.policy.retention.wireValue}`, '
        'radarEligible: `${f.policy.radarEligible}`, '
        'anchorTags: `[${f.anchorTags.join(', ')}]`',
      );
    }
    buf.writeln();

    final tags = List<TagEntry>.from(snapshot.tags)
      ..sort((a, b) => a.id.compareTo(b.id));
    buf.writeln('## Canonical Tags');
    for (final t in tags) {
      buf.writeln(
        '- `${t.canonicalName}` (`${t.id}`) — status: `${t.status.wireValue}`, '
        'usage: `${t.usageCount}`',
      );
    }
    buf.writeln();

    final aliases = List<TagAlias>.from(snapshot.aliases)
      ..sort((a, b) => a.aliasNormalized.compareTo(b.aliasNormalized));
    if (aliases.isNotEmpty) {
      buf.writeln('## Tag Aliases');
      for (final a in aliases) {
        buf.writeln('- `${a.aliasNormalized}` -> `${a.canonicalTagId}`');
      }
      buf.writeln();
    }

    final overlays = List<SessionOverlay>.from(snapshot.overlays)
      ..sort((a, b) => a.anchor.sessionKey.compareTo(b.anchor.sessionKey));
    buf.writeln('## Session Overlays');
    for (final o in overlays) {
      buf.writeln(
        '- `${o.anchor.nodeId}/${o.anchor.sessionId}` '
        'folder: `${o.folderId ?? '__inbox__'}` '
        'tags: `[${o.topicTags.join(', ')}]` '
        'pinned: `${o.userPinned}`'
        '${o.digestSummary != null ? ' — ${o.digestSummary}' : ''}',
      );
    }
    buf.writeln();

    final liveCards = snapshot.cards.where((c) => !c.isDeleted).toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    if (liveCards.isNotEmpty) {
      buf.writeln('## Atomic Knowledge Cards');
      for (final c in liveCards) {
        final anchorList = c.anchors
            .map((a) => '${a.nodeId}/${a.sessionId}'
                '${a.entryId != null ? '#${a.entryId}' : ''}')
            .join(', ');
        buf
          ..writeln('### ${c.title} (`#${c.id}`)')
          ..writeln(c.summary)
          ..writeln('- Anchors: `$anchorList`')
          ..writeln('- Tags: `[${c.topicTags.join(', ')}]`')
          ..writeln();
      }
    }

    return buf.toString();
  }

  static String _escapeYaml(String value) =>
      value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
}
