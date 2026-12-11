import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../../agents/agent_profile.dart';
import '../../agents/agent_registry.dart';
import '../../infra/hub_protocol.dart';
import '../../session/agent_state_event.dart';
import '../../session/session_controller.dart';
import '../../session/transcript_models.dart';
import 'relay_models.dart';

/// Client-side state store for mirrored remote sessions and their native
/// [SessionController] proxies.
///
/// Owns snapshot/delta merging, pending remote approvals, and conversion from
/// wire [HubRemoteTranscriptEntry] records to native [TranscriptEntry] models
/// without knowing about WebSocket transport or host-side RPC handling.
final class RelayMirrorStore {
  RelayMirrorStore({
    required this.agentRegistry,
    required this.isConnected,
    required this.findKnownSessionHeader,
    required this.onSendPrompt,
    required this.onCancelTurn,
    required this.onDecideApproval,
    required this.onSetSessionConfig,
    required this.onRunShellCommand,
    required this.onResubscribe,
    required this.onChanged,
    this.onHeaderUpdated,
    this.getLocalNodeId,
    this.getLocalDeviceName,
  });

  final AgentRegistry agentRegistry;
  final bool Function() isConnected;
  final HubRemoteSession? Function(String nodeId, String sessionId)
  findKnownSessionHeader;
  final void Function({
    required String nodeId,
    required String sessionId,
    required String prompt,
    String dispatchMode,
  })
  onSendPrompt;
  final void Function({required String nodeId, required String sessionId})
  onCancelTurn;
  final void Function({
    required String approvalId,
    required HubApprovalOutcome outcome,
    String? nodeId,
    String? sessionId,
  })
  onDecideApproval;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  })
  onSetSessionConfig;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String command,
    required bool sharedWithAgent,
    String? workspacePath,
  })
  onRunShellCommand;
  final void Function(String nodeId, String sessionId) onResubscribe;
  final VoidCallback onChanged;
  final void Function(String nodeId, HubRemoteSession header)? onHeaderUpdated;
  final String? Function()? getLocalNodeId;
  final String? Function()? getLocalDeviceName;

  final Map<String, RemoteSessionMirror> _remoteMirrors =
      <String, RemoteSessionMirror>{};
  final Map<String, SessionController> _mirrorControllers =
      <String, SessionController>{};
  final AgentStateEventBus _remoteEventBus = AgentStateEventBus();

  static String mirrorKey(String nodeId, String sessionId) =>
      '$nodeId::$sessionId';

  Map<String, RemoteSessionMirror> get remoteMirrors =>
      Map<String, RemoteSessionMirror>.unmodifiable(_remoteMirrors);

  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _remoteMirrors[mirrorKey(nodeId, sessionId)];

  /// Returns a cached native [SessionController] mirroring the remote session
  /// `(nodeId, sessionId)` so `TranscriptView`, `ApprovalBar`, and
  /// `ComposerBar` render remote sessions with full native UI parity.
  SessionController controllerFor(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    final existing = _mirrorControllers[key];
    if (existing != null) return existing;

    final mirror =
        _remoteMirrors[key] ??
        RemoteSessionMirror(
          nodeId: nodeId,
          sessionId: sessionId,
          header: findKnownSessionHeader(nodeId, sessionId),
        );
    final profile = _resolveRemoteProfile(mirror.header);
    final snapshot = _buildRemoteSessionSnapshot(
      mirror: mirror,
      profile: profile,
    );
    final controller = SessionController.remote(
      snapshot: snapshot,
      profile: profile,
      eventBus: _remoteEventBus,
      remoteDelegate: RemoteSessionDelegate(
        nodeId: nodeId,
        remoteSessionId: sessionId,
        onSendPrompt: (text, {String dispatchMode = 'normal'}) async {
          onSendPrompt(
            nodeId: nodeId,
            sessionId: sessionId,
            prompt: text,
            dispatchMode: dispatchMode,
          );
        },
        onCancelTurn: () {
          onCancelTurn(nodeId: nodeId, sessionId: sessionId);
        },
        onRespondToPermission: (outcome) {
          final current = _remoteMirrors[key];
          if (current == null || current.pendingApprovals.isEmpty) return;
          final approval = current.pendingApprovals.first;
          final hubOutcome = switch (outcome) {
            PermissionSelected(:final optionId) =>
              HubApprovalOutcome.permissionSelected(optionId),
            PermissionCancelled() => HubApprovalOutcome.permissionCancelled(),
          };
          onDecideApproval(
            approvalId: approval.approvalId,
            nodeId: approval.nodeId,
            sessionId: approval.sessionId,
            outcome: hubOutcome,
          );
        },
        onSetConfigOption: ({configId, value, modelId, modeId}) async {
          final resolvedConfigId =
              configId ??
              (modelId != null
                  ? 'model'
                  : modeId != null
                  ? 'mode'
                  : '');
          final resolvedValue = value ?? modelId ?? modeId ?? '';
          if (resolvedConfigId.isEmpty || resolvedValue.isEmpty) return false;
          await onSetSessionConfig(
            nodeId: nodeId,
            sessionId: sessionId,
            configId: resolvedConfigId,
            value: resolvedValue,
          );
          return true;
        },
        onRunShellCommand: (command, {required sharedWithAgent}) async {
          await onRunShellCommand(
            nodeId: nodeId,
            sessionId: sessionId,
            command: command,
            sharedWithAgent: sharedWithAgent,
            workspacePath: _remoteMirrors[key]?.header?.workspacePath,
          );
        },
        onReconnect: () {
          if (isConnected()) {
            onResubscribe(nodeId, sessionId);
          }
        },
        getLocalNodeId: getLocalNodeId,
        getLocalDeviceName: getLocalDeviceName,
      ),
    );
    _mirrorControllers[key] = controller;
    return controller;
  }

  /// Marks `(nodeId, sessionId)` subscribed locally and returns the existing
  /// `fromSeq` cursor when resuming an active mirror, or `null` for a fresh
  /// snapshot.
  int? markSubscribed(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    final existing = _remoteMirrors[key];
    final knownHeader = findKnownSessionHeader(nodeId, sessionId);
    _remoteMirrors[key] =
        (existing ?? RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
            .copyWith(
              header: existing?.header ?? knownHeader,
              isSubscribed: true,
            );
    _syncMirrorController(key);
    onChanged();
    return (existing != null && existing.lastSeq > 0) ? existing.lastSeq : null;
  }

  void removeMirror(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    _remoteMirrors.remove(key);
    _mirrorControllers.remove(key)?.dispose();
    onChanged();
  }

  void clearMirrors() {
    _remoteMirrors.clear();
  }

  /// Keeps subscribed mirror headers (such as auto-generated session titles or
  /// status transitions) aligned with fresh `node.inventory` broadcasts.
  void syncHeadersFromInventory(
    String nodeId,
    List<HubRemoteSession> sessions,
  ) {
    final byId = <String, HubRemoteSession>{
      for (final s in sessions) s.id: s,
    };
    for (final entry in _remoteMirrors.entries.toList()) {
      final mirror = entry.value;
      if (mirror.nodeId != nodeId) continue;
      final incoming = byId[mirror.sessionId];
      if (incoming == null) continue;
      final prev = mirror.header;
      if (prev != null &&
          prev.title == incoming.title &&
          prev.status == incoming.status &&
          prev.workspacePath == incoming.workspacePath) {
        continue;
      }
      _remoteMirrors[entry.key] = mirror.copyWith(header: incoming);
      _syncMirrorController(entry.key);
    }
  }

  void handleSessionSnapshot(HubEnvelope env) {
    final headerRaw = env.payload['header'];
    final headerMap = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final nodeId = env.nodeId ?? (headerMap['nodeId'] as String?) ?? '';
    final sessionId =
        (headerMap['id'] as String?) ??
        (env.payload['sessionId'] as String?) ??
        '';
    if (nodeId.isEmpty || sessionId.isEmpty) return;

    final key = mirrorKey(nodeId, sessionId);
    final existing = _remoteMirrors[key];
    final header = headerMap.isNotEmpty
        ? HubRemoteSession.fromJson(headerMap, fallbackNodeId: nodeId)
        : existing?.header;
    final rawEntries = env.payload['entries'];
    final entries = rawEntries is List
        ? rawEntries
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteTranscriptEntry.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : const <HubRemoteTranscriptEntry>[];
    final rawConfigOptions = env.payload['configOptions'];
    final configOptions = rawConfigOptions is List
        ? rawConfigOptions
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteConfigOption.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : existing?.configOptions ?? const <HubRemoteConfigOption>[];
    final seq = env.payload['seq'] is num
        ? (env.payload['seq']! as num).toInt()
        : (existing?.lastSeq ?? 0);

    _remoteMirrors[key] =
        (existing ?? RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
            .copyWith(
              header: header,
              entries: entries,
              configOptions: configOptions,
              lastSeq: seq,
              isSubscribed: true,
            );
    _syncMirrorController(key);
    onChanged();
  }

  void handleSessionDelta(HubEnvelope env) {
    final nodeId = (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
    final sessionId = (env.payload['sessionId'] as String?) ?? '';
    if (nodeId.isEmpty || sessionId.isEmpty) return;

    final key = mirrorKey(nodeId, sessionId);
    final existing =
        _remoteMirrors[key] ??
        RemoteSessionMirror(
          nodeId: nodeId,
          sessionId: sessionId,
          header: findKnownSessionHeader(nodeId, sessionId),
          isSubscribed: true,
        );
    final seq = env.payload['seq'] is num
        ? (env.payload['seq']! as num).toInt()
        : existing.lastSeq;
    final rawOps = env.payload['ops'];
    if (rawOps is! List) return;

    final entries = List<HubRemoteTranscriptEntry>.of(existing.entries);
    var header = existing.header;

    for (final rawOp in rawOps) {
      if (rawOp is! Map) continue;
      final op = rawOp.map((k, v) => MapEntry(k.toString(), v));
      switch (op['op']) {
        case 'entry_append':
          final entryRaw = op['entry'];
          if (entryRaw is Map) {
            final parsed = HubRemoteTranscriptEntry.fromJson(
              entryRaw.map((k, v) => MapEntry(k.toString(), v)),
            );
            final existingIdx = entries.indexWhere((e) => e.id == parsed.id);
            if (existingIdx >= 0) {
              entries[existingIdx] = parsed;
            } else {
              entries.add(parsed);
            }
          }
        case 'text_append':
          final entryId = op['entryId'] as String?;
          final delta = (op['delta'] as String?) ?? '';
          final isStreaming = op['isStreaming'] as bool?;
          if (entryId != null) {
            final idx = entries.indexWhere((e) => e.id == entryId);
            if (idx >= 0) {
              entries[idx] = entries[idx].copyWith(
                text: '${entries[idx].text}$delta',
                isStreaming: isStreaming ?? entries[idx].isStreaming,
              );
            }
          }
        case 'entry_update':
          final entryId = op['entryId'] as String?;
          final entryRaw = op['entry'];
          if (entryRaw is Map) {
            final parsed = HubRemoteTranscriptEntry.fromJson(
              entryRaw.map((k, v) => MapEntry(k.toString(), v)),
            );
            final targetId = entryId ?? parsed.id;
            final idx = entries.indexWhere((e) => e.id == targetId);
            if (idx >= 0) {
              entries[idx] = parsed;
            } else {
              entries.add(parsed);
            }
          }
        case 'title_update':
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
                      entryCount: entries.length,
                      updatedAt: DateTime.now().toUtc(),
                    );
          }
        case 'status_update':
          final nextStatus = op['status'] as String?;
          final nextTitle = (op['title'] as String?)?.trim();
          if (header != null &&
              ((nextStatus != null && nextStatus.isNotEmpty) ||
                  (nextTitle != null && nextTitle.isNotEmpty))) {
            header = header.copyWith(
              status: (nextStatus != null && nextStatus.isNotEmpty)
                  ? nextStatus
                  : null,
              title: (nextTitle != null && nextTitle.isNotEmpty)
                  ? nextTitle
                  : null,
              entryCount: entries.length,
              updatedAt: DateTime.now().toUtc(),
            );
          }
      }
    }

    if (header != null && header.entryCount != entries.length) {
      header = header.copyWith(entryCount: entries.length);
    }

    final headerTitleChanged =
        header != null && header.title != existing.header?.title;

    _remoteMirrors[key] = existing.copyWith(
      header: header,
      entries: List<HubRemoteTranscriptEntry>.unmodifiable(entries),
      lastSeq: seq > existing.lastSeq ? seq : existing.lastSeq,
    );
    _syncMirrorController(key);
    if (headerTitleChanged) {
      onHeaderUpdated?.call(nodeId, header);
    }
    onChanged();
  }

  void handleApprovalRequested(HubEnvelope env) {
    final req = HubRemoteApprovalRequest.fromJson(
      env.payload,
      fallbackNodeId: env.nodeId ?? '',
    );
    if (req.approvalId.isEmpty || req.nodeId.isEmpty || req.sessionId.isEmpty) {
      return;
    }
    final key = mirrorKey(req.nodeId, req.sessionId);
    final existing =
        _remoteMirrors[key] ??
        RemoteSessionMirror(
          nodeId: req.nodeId,
          sessionId: req.sessionId,
          header: findKnownSessionHeader(req.nodeId, req.sessionId),
          isSubscribed: true,
        );
    final filtered = existing.pendingApprovals
        .where((a) => a.approvalId != req.approvalId)
        .toList();
    filtered.add(req);
    _remoteMirrors[key] = existing.copyWith(
      pendingApprovals: List<HubRemoteApprovalRequest>.unmodifiable(filtered),
    );
    _syncMirrorController(key);
    onChanged();
  }

  void handleApprovalResolved(HubEnvelope env) {
    final approvalId = (env.payload['approvalId'] as String?) ?? '';
    if (approvalId.isEmpty) return;
    var changed = false;
    for (final entry in _remoteMirrors.entries.toList()) {
      final before = entry.value.pendingApprovals;
      final after = before
          .where((a) => a.approvalId != approvalId)
          .toList(growable: false);
      if (after.length != before.length) {
        _remoteMirrors[entry.key] = entry.value.copyWith(
          pendingApprovals: after,
        );
        _syncMirrorController(entry.key);
        changed = true;
      }
    }
    if (changed) {
      onChanged();
    }
  }

  void _syncMirrorController(String key) {
    final controller = _mirrorControllers[key];
    if (controller == null) return;
    final mirror = _remoteMirrors[key];
    if (mirror == null) return;
    final profile = _resolveRemoteProfile(mirror.header);
    controller.applyRemoteState(
      _buildRemoteSessionSnapshot(mirror: mirror, profile: profile),
      profile: profile,
    );
  }

  AgentProfile _resolveRemoteProfile(HubRemoteSession? header) {
    final agentId = header?.agentId ?? '';
    if (agentId.isNotEmpty) {
      for (final p in agentRegistry.profiles) {
        if (p.id == agentId) return p;
      }
    }
    final kind = AgentProviderKind.fromWire(agentId);
    for (final p in agentRegistry.profiles) {
      if (p.providerKind == kind) return p;
    }
    if (agentRegistry.profiles.isNotEmpty) {
      return agentRegistry.profiles.first;
    }
    return AgentPresets.agy();
  }

  SessionSnapshot _buildRemoteSessionSnapshot({
    required RemoteSessionMirror mirror,
    required AgentProfile profile,
  }) {
    final header = mirror.header;
    final hasPending =
        mirror.pendingApprovals.isNotEmpty ||
        (header?.hasPendingPermission ?? false);
    final status = switch (mirror.status) {
      'running' => SessionStatus.running,
      'connecting' => SessionStatus.connecting,
      'needsPermission' ||
      'needs_permission' ||
      'awaitingApproval' => SessionStatus.needsPermission,
      'error' => SessionStatus.error,
      _ => hasPending ? SessionStatus.needsPermission : SessionStatus.idle,
    };

    final entries = <TranscriptEntry>[
      for (final entry in mirror.entries) _toTranscriptEntry(entry, profile),
    ];

    final configOptions = <ConfigOption>[
      for (final opt in mirror.configOptions)
        ConfigOption(
          id: opt.id,
          name: opt.name,
          type: 'select',
          currentValue: opt.currentValue,
          category: opt.category,
          options: <ConfigOptionChoice>[
            for (final choice in opt.options)
              ConfigOptionChoice(
                value: choice.value,
                name: choice.name,
                description: choice.description,
                group: choice.group,
              ),
          ],
        ),
    ];

    PendingPermission? pendingPermission;
    if (mirror.pendingApprovals.isNotEmpty) {
      final approval = mirror.pendingApprovals.first;
      final perm = approval.permission;
      final toolCall = Map<String, Object?>.of(
        perm?.toolCall ?? const <String, Object?>{},
      );
      if (perm?.toolCallId != null && !toolCall.containsKey('toolCallId')) {
        toolCall['toolCallId'] = perm!.toolCallId;
      }
      if (perm?.toolName != null && !toolCall.containsKey('toolName')) {
        toolCall['toolName'] = perm!.toolName;
      }
      if (perm?.title != null && !toolCall.containsKey('title')) {
        toolCall['title'] = perm!.title;
      }
      if (perm?.kind != null && !toolCall.containsKey('kind')) {
        toolCall['kind'] = perm!.kind;
      }
      if (perm?.commandPreview != null && !toolCall.containsKey('rawInput')) {
        toolCall['rawInput'] = <String, Object?>{
          'command': perm!.commandPreview,
        };
      }
      pendingPermission = PendingPermission(
        request: PermissionRequest(
          sessionId: mirror.sessionId,
          toolCall: toolCall,
          options: <PermissionOption>[
            for (final opt
                in perm?.options ?? const <HubRemotePermissionOption>[])
              PermissionOption(
                optionId: opt.optionId,
                name: opt.name,
                kind: opt.kind,
              ),
          ],
        ),
        receivedAt: approval.receivedAt,
      );
    }

    return SessionSnapshot(
      id: mirror.sessionId,
      agentProfileId: profile.id,
      workspacePath: header?.workspacePath ?? '',
      title: header?.title,
      status: status,
      acpSessionId: isConnected() ? mirror.sessionId : null,
      entries: List<TranscriptEntry>.unmodifiable(entries),
      entriesLoaded: true,
      configOptions: List<ConfigOption>.unmodifiable(configOptions),
      pendingPermission: pendingPermission,
      participatingAgentIds: <String>[profile.id],
      updatedAt: header?.updatedAt,
    );
  }

  TranscriptEntry _toTranscriptEntry(
    HubRemoteTranscriptEntry entry,
    AgentProfile profile,
  ) {
    final ts = entry.timestamp;
    return switch (entry.type) {
      'user_prompt' => UserPromptEntry(
        id: entry.id,
        timestamp: ts,
        text: entry.text,
        senderDeviceName: entry.senderDeviceName,
      ),
      'assistant_message' => AssistantMessageEntry(
        id: entry.id,
        timestamp: ts,
        text: entry.text,
        isStreaming: entry.isStreaming,
        agentId: entry.agentId ?? profile.id,
        modelLabel: entry.modelLabel,
      ),
      'thought' => ThoughtEntry(
        id: entry.id,
        timestamp: ts,
        text: entry.text,
        startedAt: ts,
        completedAt: entry.isStreaming ? null : ts,
        agentId: entry.agentId ?? profile.id,
        modelLabel: entry.modelLabel,
      ),
      'local_shell' => LocalShellEntry(
        id: entry.id,
        timestamp: ts,
        command: entry.command ?? entry.text,
        workingDirectory: entry.workingDirectory ?? '',
        stdout: entry.stdout.isNotEmpty
            ? entry.stdout
            : (entry.stderr.isEmpty ? (entry.output ?? '') : ''),
        stderr: entry.stderr,
        exitCode: entry.exitCode,
        isRunning: entry.isRunning,
        sharedWithAgent: entry.sharedWithAgent,
        contextDelivered: entry.contextDelivered,
        durationMs: entry.durationMs,
      ),
      'tool_call' => ToolCallEntry(
        id: entry.id,
        timestamp: ts,
        toolCallId: entry.toolCallId ?? entry.id,
        title: entry.title ?? entry.command ?? 'Tool call',
        kind: entry.kind,
        status: switch (entry.status) {
          'pending' => ToolCallStatus.pending,
          'in_progress' || 'inProgress' || 'running' =>
            ToolCallStatus.inProgress,
          'failed' || 'error' => ToolCallStatus.failed,
          _ => ToolCallStatus.completed,
        },
        content: <ToolCallContent>[
          for (final d in entry.diffs)
            ToolCallDiffContent(
              path: d.path,
              oldText: d.oldText,
              newText: d.newText,
            ),
          if (entry.output != null && entry.output!.isNotEmpty)
            ToolCallBlockContent(TextContent(entry.output!)),
        ],
        rawInput: entry.command != null && entry.command!.isNotEmpty
            ? <String, Object?>{'command': entry.command}
            : null,
        agentId: entry.agentId ?? profile.id,
      ),
      _ => AssistantMessageEntry(
        id: entry.id,
        timestamp: ts,
        text: entry.text.isNotEmpty
            ? entry.text
            : (entry.output ?? entry.title ?? entry.type),
        isStreaming: entry.isStreaming,
        agentId: entry.agentId ?? profile.id,
        modelLabel: entry.modelLabel,
      ),
    };
  }

  void dispose() {
    for (final c in _mirrorControllers.values) {
      c.dispose();
    }
    _mirrorControllers.clear();
    _remoteMirrors.clear();
    unawaited(_remoteEventBus.dispose());
  }
}
