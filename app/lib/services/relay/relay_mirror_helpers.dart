import 'package:acp/acp.dart';

import '../../agents/agent_profile.dart';
import '../../agents/agent_registry.dart';
import '../../infra/hub_protocol.dart';
import '../../session/transcript_models.dart';
import 'relay_models.dart';

/// Pure mapping helpers shared by `RelayMirrorStore` for converting catalog
/// entries, native transcript entries, remote agent profiles, and ACP config
/// options without bloating the store state machine (`ADR 0010`).

HubRemoteTranscriptEntry catalogEntryToMirrorSummary(CatalogEntry entry) {
  final ts =
      DateTime.tryParse(entry.timestamp)?.toUtc() ?? DateTime.now().toUtc();
  return switch (entry) {
    UserPromptCatalogEntry() => HubRemoteTranscriptEntry(
      id: entry.id,
      type: 'user_prompt',
      text: entry.text,
      timestamp: ts,
      turnMeta: entry.turnMeta,
    ),
    AssistantMessageCatalogEntry() => HubRemoteTranscriptEntry(
      id: entry.id,
      type: 'assistant_message',
      text: entry.text,
      isStreaming: entry.isStreaming,
      branchId: entry.branchId,
      subagentId: entry.subagentId,
      detached: entry.detached,
      timestamp: ts,
      turnMeta: entry.turnMeta,
    ),
    ToolCallCatalogEntry() => HubRemoteTranscriptEntry(
      id: entry.id,
      type: 'tool_call',
      title: entry.title,
      status: entry.status,
      branchId: entry.branchId,
      subagentId: entry.subagentId,
      detached: entry.detached,
      timestamp: ts,
      turnMeta: entry.turnMeta,
    ),
    ThoughtCatalogEntry() => HubRemoteTranscriptEntry(
      id: entry.id,
      type: 'thought',
      title: 'Thought',
      branchId: entry.branchId,
      subagentId: entry.subagentId,
      detached: entry.detached,
      timestamp: ts,
      turnMeta: entry.turnMeta,
    ),
    LocalShellCatalogEntry() => HubRemoteTranscriptEntry(
      id: entry.id,
      type: 'local_shell',
      title: entry.command,
      status: entry.isRunning ? 'in_progress' : 'completed',
      timestamp: ts,
    ),
    ProviderHandoffCatalogEntry() => HubRemoteTranscriptEntry(
      id: entry.id,
      type: 'provider_handoff',
      title: entry.toAgentName,
      text: entry.summaryNote ?? '',
      timestamp: ts,
    ),
    CompactionCatalogEntry() => HubRemoteTranscriptEntry(
      id: entry.id,
      type: 'compaction',
      text: entry.summary ?? '',
      status: entry.status,
      timestamp: ts,
    ),
    ChildCompletionCatalogEntry() => HubRemoteTranscriptEntry(
      id: entry.id,
      type: 'child_completion',
      title: entry.childTitle ?? entry.childSessionId,
      text: entry.summary ?? '',
      status: entry.status,
      timestamp: ts,
    ),
  };
}

HubRemoteTranscriptEntry nativeEntryToMirrorSummary(TranscriptEntry entry) =>
    switch (entry) {
      UserPromptEntry() => HubRemoteTranscriptEntry(
        id: entry.id,
        type: 'user_prompt',
        text: entry.text,
        timestamp: entry.timestamp.toUtc(),
        turnMeta: entry.turnMeta,
      ),
      AssistantMessageEntry() => HubRemoteTranscriptEntry(
        id: entry.id,
        type: 'assistant_message',
        text: entry.text,
        isStreaming: entry.isStreaming,
        branchId: entry.branchId,
        subagentId: entry.subagentId,
        detached: entry.detached,
        timestamp: entry.timestamp.toUtc(),
        turnMeta: entry.turnMeta,
      ),
      ToolCallEntry() => HubRemoteTranscriptEntry(
        id: entry.id,
        type: 'tool_call',
        title: entry.title,
        status: entry.status.name,
        branchId: entry.branchId,
        subagentId: entry.subagentId,
        detached: entry.detached,
        timestamp: entry.timestamp.toUtc(),
        turnMeta: entry.turnMeta,
      ),
      ThoughtEntry() => HubRemoteTranscriptEntry(
        id: entry.id,
        type: 'thought',
        title: 'Thought',
        branchId: entry.branchId,
        subagentId: entry.subagentId,
        detached: entry.detached,
        timestamp: entry.timestamp.toUtc(),
        turnMeta: entry.turnMeta,
      ),
      LocalShellEntry() => HubRemoteTranscriptEntry(
        id: entry.id,
        type: 'local_shell',
        title: entry.command,
        status: entry.isRunning ? 'in_progress' : 'completed',
        timestamp: entry.timestamp.toUtc(),
      ),
      ProviderHandoffEntry() => HubRemoteTranscriptEntry(
        id: entry.id,
        type: 'provider_handoff',
        title: entry.toAgentName,
        text: entry.summaryNote ?? '',
        timestamp: entry.timestamp.toUtc(),
      ),
      CompactionEntry() => HubRemoteTranscriptEntry(
        id: entry.id,
        type: 'compaction',
        text: entry.summary ?? '',
        status: entry.status.name,
        timestamp: entry.timestamp.toUtc(),
      ),
      ChildCompletionEntry() => HubRemoteTranscriptEntry(
        id: entry.id,
        type: 'child_completion',
        title: entry.childTitle ?? entry.childSessionId,
        text: entry.summary ?? '',
        status: entry.status.name,
        timestamp: entry.timestamp.toUtc(),
      ),
    };

AgentProfile resolveRemoteMirrorProfile({
  required AgentRegistry agentRegistry,
  required HubRemoteAgent? Function(String nodeId, String agentId)?
  findKnownRemoteAgent,
  HubRemoteSession? header,
  String? nodeId,
  String? agentIdOverride,
}) {
  final agentId = (agentIdOverride != null && agentIdOverride.isNotEmpty)
      ? agentIdOverride
      : (header?.agentId ?? '');
  if (agentId.isNotEmpty) {
    for (final p in agentRegistry.profiles) {
      if (p.id == agentId) return p;
    }
    final effectiveNodeId = nodeId ?? header?.nodeId ?? '';
    final remoteAgent = effectiveNodeId.isNotEmpty
        ? findKnownRemoteAgent?.call(effectiveNodeId, agentId)
        : null;
    if (remoteAgent != null) {
      final remoteKind = AgentProviderKind.fromWire(
        remoteAgent.providerKind.isNotEmpty
            ? remoteAgent.providerKind
            : remoteAgent.id,
      );
      return AgentProfile(
        id: remoteAgent.id,
        name: remoteAgent.name.isNotEmpty ? remoteAgent.name : remoteAgent.id,
        command: '',
        isBuiltIn: remoteKind != AgentProviderKind.custom,
        providerKind: remoteKind,
      );
    }
    final kind = AgentProviderKind.fromWire(agentId);
    if (kind != AgentProviderKind.custom) {
      for (final p in agentRegistry.profiles) {
        if (p.providerKind == kind) return p;
      }
    }
    return AgentProfile(
      id: agentId,
      name: agentId,
      command: '',
      isBuiltIn: false,
      providerKind: kind,
    );
  }
  if (agentRegistry.profiles.isNotEmpty) {
    return agentRegistry.profiles.first;
  }
  return AgentPresets.agy();
}

List<ConfigOption> toNativeRemoteConfigOptions(
  List<HubRemoteConfigOption> remoteOpts,
) => remoteOpts
    .map(
      (opt) => ConfigOption(
        id: opt.id,
        name: opt.name,
        category: opt.category,
        description: opt.description,
        type: 'select',
        currentValue: opt.currentValue,
        options: opt.options
            .map(
              (c) => ConfigOptionChoice(
                value: c.value,
                name: c.name,
                description: c.description,
                group: c.group,
              ),
            )
            .toList(growable: false),
      ),
    )
    .toList(growable: false);

SessionSnapshot buildEmptyMirrorSnapshot({
  required String sessionId,
  required HubRemoteSession? header,
  required AgentProfile profile,
  required bool isConnected,
}) => SessionSnapshot(
  id: sessionId,
  agentProfileId: profile.id,
  workspacePath: header?.workspacePath ?? '',
  title: header?.title,
  acpSessionId: isConnected ? sessionId : null,
  entriesLoaded: true,
  participatingAgentIds: <String>[profile.id],
  updatedAt: header?.updatedAt,
);

SessionSnapshot buildSyncedMirrorSnapshot({
  required RemoteSessionMirror mirror,
  required AgentProfile profile,
  required SessionSnapshot? mapped,
  required bool isConnected,
}) {
  if (mapped != null) {
    final header = mirror.header;
    final agentChanged = mapped.agentProfileId != profile.id;
    return mapped.copyWith(
      agentProfileId: profile.id,
      workspacePath: header?.workspacePath ?? mapped.workspacePath,
      title: (header?.title != null && header!.title.isNotEmpty)
          ? header.title
          : mapped.title,
      acpSessionId: isConnected ? mirror.sessionId : null,
      clearModels: agentChanged,
      clearModes: agentChanged,
      configOptions: agentChanged ? const <ConfigOption>[] : null,
      clearActiveTierLabel: agentChanged,
      updatedAt: header?.updatedAt ?? mapped.updatedAt,
    );
  }
  return buildEmptyMirrorSnapshot(
    sessionId: mirror.sessionId,
    header: mirror.header,
    profile: profile,
    isConnected: isConnected,
  );
}

HubRemoteSession? applyMirrorDeltaHeaderUpdate({
  required HubRemoteSession? existingHeader,
  required String nodeId,
  required String sessionId,
  required List<Map<String, Object?>> ops,
  required SessionSnapshot appliedState,
}) {
  var header = existingHeader;
  for (final op in ops) {
    final kind = op['op'] as String?;
    if (kind == 'session_meta_update') {
      final nextTitle = (op['title'] as String?)?.trim();
      if (nextTitle != null && nextTitle.isNotEmpty) {
        header =
            (header ??
                    HubRemoteSession(
                      id: sessionId,
                      nodeId: nodeId,
                      title: nextTitle,
                      agentId: '',
                      status: 'idle',
                    ))
                .copyWith(
                  title: nextTitle,
                  entryCount: appliedState.entries.length,
                  updatedAt: DateTime.now().toUtc(),
                );
      }
    } else if (kind == 'status_update') {
      final nextStatus = op['status'] as String?;
      final nextTitle = (op['title'] as String?)?.trim();
      if (header != null &&
          ((nextStatus != null && nextStatus.isNotEmpty) ||
              (nextTitle != null && nextTitle.isNotEmpty))) {
        header = header.copyWith(
          status: (nextStatus != null && nextStatus.isNotEmpty)
              ? nextStatus
              : null,
          title: (nextTitle != null && nextTitle.isNotEmpty) ? nextTitle : null,
          entryCount: appliedState.entries.length,
          updatedAt: DateTime.now().toUtc(),
        );
      }
    }
  }
  if (header != null && SessionSnapshot.isPlaceholderTitle(header.title)) {
    final derived =
        (appliedState.title != null &&
                !SessionSnapshot.isPlaceholderTitle(appliedState.title))
            ? appliedState.title
            : appliedState.entries
                  .whereType<UserPromptEntry>()
                  .map((e) => SessionSnapshot.deriveFallbackTitle(e.text))
                  .nonNulls
                  .firstOrNull;
    if (derived != null) header = header.copyWith(title: derived);
  }
  if (header != null && header.entryCount != appliedState.entries.length) {
    header = header.copyWith(entryCount: appliedState.entries.length);
  }
  return header;
}
