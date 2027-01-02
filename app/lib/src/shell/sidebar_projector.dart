import 'package:yingzao_ui/models.dart';

/// Extracts a concise display name from a filesystem workspace path.
String workspaceShortName(String rawPath) {
  final trimmed = rawPath.trim().replaceAll(RegExp(r'[\\/]+$'), '');
  if (trimmed.isEmpty) return '';
  final parts = trimmed.split(RegExp(r'[\\/]+'));
  final last = parts.isNotEmpty ? parts.last : trimmed;
  return last.isEmpty ? trimmed : last;
}

/// Projects loaded session summaries and MRU workspaces into the 4-tier
/// attention-heat sidebar (`LIVE`, `RECENT`, `WORKSPACES`, `ARCHIVE`) without
/// scanning the entire database (`S03`).
///
/// Hot workspaces follow MRU order from [mruWorkspaces] supplemented by the
/// first-page loaded sessions so clicking `Load more` never reshuffles the
/// workspace list.
SidebarSectionsView projectSidebarSections({
  required List<ChatSessionSummary> sessions,
  required List<String> mruWorkspaces,
  int recentLimit = 5,
  int maxWorkspaces = 5,
}) {
  final live = <ChatSessionSummary>[];
  final nonLive = <ChatSessionSummary>[];

  for (final item in sessions) {
    final isLive =
        item.status == ChatSessionStatus.running ||
        item.status == ChatSessionStatus.awaitingHook ||
        item.status == ChatSessionStatus.opening;
    if (isLive) {
      live.add(item);
    } else {
      nonLive.add(item);
    }
  }

  final recent = nonLive.take(recentLimit).toList(growable: false);
  final archive = nonLive.skip(recentLimit).toList(growable: false);

  // Group sessions by case-insensitive normalized workspace path.
  final sessionsByWs = <String, List<ChatSessionSummary>>{};
  final canonicalPathByKey = <String, String>{};
  for (final item in sessions) {
    final raw = item.workspacePath.trim();
    if (raw.isEmpty) continue;
    final key = raw.toLowerCase();
    canonicalPathByKey.putIfAbsent(key, () => raw);
    sessionsByWs.putIfAbsent(key, () => <ChatSessionSummary>[]).add(item);
  }

  final orderedWsKeys = <String>[];
  void addWs(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    final key = trimmed.toLowerCase();
    if (orderedWsKeys.contains(key)) return;
    canonicalPathByKey.putIfAbsent(key, () => trimmed);
    orderedWsKeys.add(key);
  }

  for (final path in mruWorkspaces) {
    addWs(path);
    if (orderedWsKeys.length >= maxWorkspaces) break;
  }
  if (orderedWsKeys.length < maxWorkspaces) {
    for (final item in sessions) {
      addWs(item.workspacePath);
      if (orderedWsKeys.length >= maxWorkspaces) break;
    }
  }

  final workspaces = orderedWsKeys.map((key) {
    final path = canonicalPathByKey[key]!;
    return WorkspaceBucketView(
      workspacePath: path,
      shortName: workspaceShortName(path),
      sessions: List<ChatSessionSummary>.unmodifiable(
        sessionsByWs[key] ?? const <ChatSessionSummary>[],
      ),
    );
  }).toList(growable: false);

  return SidebarSectionsView(
    live: List<ChatSessionSummary>.unmodifiable(live),
    recent: List<ChatSessionSummary>.unmodifiable(recent),
    workspaces: List<WorkspaceBucketView>.unmodifiable(workspaces),
    archive: List<ChatSessionSummary>.unmodifiable(archive),
  );
}
