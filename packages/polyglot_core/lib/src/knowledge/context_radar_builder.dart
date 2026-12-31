import 'dart:convert';

import 'knowledge_models.dart';
import 'knowledge_ports.dart';
import 'tag_normalizer.dart';

/// Builds a policy-scoped, strictly byte-bounded Active Context Radar (`<= 1.5 KB`)
/// for session-start injection (`ADR 0016 §3.4`).
///
/// Hard invariants:
/// 1. `scope: isolated` active folder => ZERO cross-session digests, ZERO bleed.
/// 2. `personalMesh` radar NEVER includes digests from `isolated` or `archived` folders.
/// 3. Output UTF-8 byte length is strictly bounded to `<= maxUtf8Bytes` (default 1536 bytes).
class ContextRadarBuilder {
  const ContextRadarBuilder();

  /// Concise operational hint appended to non-isolated `personalMesh` radar
  /// blocks so agents know they can actively curate taxonomy & KB cards on
  /// demand without burning background LLM tokens. Never emitted in `isolated`.
  static const String curationHintLine =
      'Curation: reuse existing folders/tags via polyglot_taxonomy_file_session; crystallize durable takeaways via polyglot_kb_crystallize.\n';

  ActiveContextRadar build(
    KnowledgeStore store, {
    TopicFolder? activeFolder,
    String? excludeSessionKey,
    int maxUtf8Bytes = KnowledgeGuardrails.maxRadarUtf8Bytes,
  }) {
    if (activeFolder != null && activeFolder.policy.scope == FolderScope.isolated) {
      return ActiveContextRadar(
        rev: store.currentRev,
        isolated: true,
        promptText: '',
        utf8ByteLength: 0,
      );
    }

    final folders = store.listFolders(includeArchived: false);
    final eligibleFolders = folders
        .where((f) => f.policy.allowsRadarSharing)
        .toList(growable: false);
    final eligibleFolderIds = <String>{for (final f in eligibleFolders) f.id};
    final folderNamesById = <String, String>{
      for (final f in eligibleFolders) f.id: f.name,
    };

    final tagNameById = <String, String>{
      for (final t in store.listTags(includePruned: false))
        t.id: t.canonicalName,
    };

    final header = '[Polyglot Context Radar | rev=${store.currentRev}]\n';
    final headerBytes = utf8.encode(header).length;
    if (headerBytes > maxUtf8Bytes) {
      return ActiveContextRadar(
        rev: store.currentRev,
        isolated: false,
        promptText: '',
        utf8ByteLength: 0,
      );
    }
    final buffer = StringBuffer(header);
    var currentBytes = headerBytes;

    final includedFolderNames = <String>[];
    if (eligibleFolders.isNotEmpty) {
      const sectionHeader = 'Active personalMesh folders:\n';
      final sectionHeaderBytes = utf8.encode(sectionHeader).length;
      if (currentBytes + sectionHeaderBytes <= maxUtf8Bytes) {
        buffer.write(sectionHeader);
        currentBytes += sectionHeaderBytes;
        for (final folder in eligibleFolders) {
          final tagLabels = folder.anchorTags
              .map((id) => tagNameById[id] ?? normalizeTagName(id))
              .where((s) => s.isNotEmpty)
              .take(4)
              .join(', ');
          final line = tagLabels.isEmpty
              ? '- ${folder.name}\n'
              : '- ${folder.name} [$tagLabels]\n';
          final lineBytes = utf8.encode(line).length;
          if (currentBytes + lineBytes > maxUtf8Bytes) {
            break;
          }
          buffer.write(line);
          currentBytes += lineBytes;
          includedFolderNames.add(folder.name);
        }
      }
    }

    final hintBytes = utf8.encode(curationHintLine).length;
    if (currentBytes + hintBytes <= maxUtf8Bytes) {
      buffer.write(curationHintLine);
      currentBytes += hintBytes;
    }

    final overlays = store.listRadarOverlays(
      eligibleFolderIds: eligibleFolderIds,
      excludeSessionKey: excludeSessionKey,
      limit: 64,
    );

    final includedAnchors = <SourceAnchor>[];
    if (overlays.isNotEmpty) {
      const digestHeader = 'Recent cross-node digests:\n';
      final digestHeaderBytes = utf8.encode(digestHeader).length;
      if (currentBytes + digestHeaderBytes <= maxUtf8Bytes) {
        buffer.write(digestHeader);
        currentBytes += digestHeaderBytes;
        for (final overlay in overlays) {
          final folderLabel = folderNamesById[overlay.folderId!] ?? 'Personal';
          final digest = sanitizeDigestSummary(overlay.digestSummary!);
          final line = '- [$folderLabel] $digest\n';
          final lineBytes = utf8.encode(line).length;
          if (currentBytes + lineBytes > maxUtf8Bytes) {
            break;
          }
          buffer.write(line);
          currentBytes += lineBytes;
          includedAnchors.add(overlay.anchor);
        }
      }
    }

    final rendered = buffer.toString().trimRight();
    final finalBytes = utf8.encode(rendered).length;
    return ActiveContextRadar(
      rev: store.currentRev,
      isolated: false,
      includedFolderNames: List<String>.unmodifiable(includedFolderNames),
      includedDigestAnchors: List<SourceAnchor>.unmodifiable(includedAnchors),
      promptText: rendered,
      utf8ByteLength: finalBytes,
    );
  }
}
