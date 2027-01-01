/// Canonical MCP session-portal tools whose successful JSON responses should
/// echo target `nodeId` (and friendly `nodeName` when known) so clients can
/// always resolve clickable session portals for uncached sessions (`PLG-73`).
const Set<String> kMcpSessionNodeEchoTools = <String>{
  'polyglot_create_session',
  'polyglot_send_to_session',
  'polyglot_read_session',
  'polyglot_read_session_diffs',
};

/// Returns an enriched copy of [body] with canonical `nodeId` (top-level and
/// nested `session.nodeId`) and `nodeName` stamped when missing, or `null` if
/// [toolName] is ineligible or no fields needed updating.
Map<String, Object?>? enrichMcpSessionToolNodeIdentityBody({
  required String toolName,
  required Map<String, Object?> body,
  String? nodeId,
  String? nodeName,
  Map<String, Object?>? nodesSummary,
  bool isLocal = false,
}) {
  if (!kMcpSessionNodeEchoTools.contains(toolName)) return null;
  final cleanNodeId = nodeId?.trim() ?? '';
  final resolvedName =
      nodeName ??
      (nodesSummary == null
          ? null
          : isLocal
          ? resolveMcpLocalNodeNameFromSummary(nodesSummary)
          : resolveMcpNodeNameFromSummary(nodesSummary, cleanNodeId));
  final cleanNodeName = resolvedName?.trim() ?? '';
  if (cleanNodeId.isEmpty && cleanNodeName.isEmpty) return null;

  final updated = Map<String, Object?>.of(body);
  var changed = false;

  if (cleanNodeId.isNotEmpty) {
    final existing = updated['nodeId'];
    if (existing is! String || existing.trim().isEmpty) {
      updated['nodeId'] = cleanNodeId;
      changed = true;
    }
    final rawSession = updated['session'];
    if (rawSession is Map<Object?, Object?>) {
      final sessionMap = rawSession.map((k, v) => MapEntry(k.toString(), v));
      final sessionNodeId = sessionMap['nodeId'];
      if (sessionNodeId is! String || sessionNodeId.trim().isEmpty) {
        sessionMap['nodeId'] = cleanNodeId;
        updated['session'] = sessionMap;
        changed = true;
      }
    }
  }
  if (cleanNodeName.isNotEmpty) {
    final existingName = updated['nodeName'];
    if (existingName is! String || existingName.trim().isEmpty) {
      updated['nodeName'] = cleanNodeName;
      changed = true;
    }
  }
  return changed ? updated : null;
}

/// Resolves the local device display name from a `polyglot_list_nodes` summary.
String? resolveMcpLocalNodeNameFromSummary(Map<String, Object?>? summary) {
  final name = summary?['localDeviceName'];
  return name is String && name.trim().isNotEmpty ? name.trim() : null;
}

/// Resolves a remote peer's display name for [targetNodeId] from a
/// `polyglot_list_nodes` summary.
String? resolveMcpNodeNameFromSummary(
  Map<String, Object?>? summary,
  String targetNodeId,
) {
  final rawNodes = summary?['nodes'];
  if (rawNodes is! List) return null;
  for (final item in rawNodes) {
    if (item is Map<Object?, Object?> && item['nodeId'] == targetNodeId) {
      final name = item['name'];
      if (name is String && name.trim().isNotEmpty) return name.trim();
    }
  }
  return null;
}
