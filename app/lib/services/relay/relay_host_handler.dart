import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../../agents/agent_registry.dart';
import '../../infra/desktop_window.dart';
import '../../infra/file_preview_loader.dart';
import '../../infra/hub_protocol.dart';
import '../../infra/polyglot_local_api_server.dart';
import '../../session/session_controller.dart';
import '../../session/transcript_models.dart';
import '../app_settings.dart';
import '../local_api_service.dart';
import '../shell_assistant_service.dart';
import '../skills_registry.dart';
import '../workspace_service.dart';

final class _LocalSessionStreamTracker {
  _LocalSessionStreamTracker({
    required this.controller,
    required this.listener,
    required this.lastEntryIds,
    required this.lastEntryTexts,
    required this.lastEntryStreaming,
    required this.lastStatus,
    required this.lastActivityState,
    required this.lastTitle,
  });

  final SessionController controller;
  final VoidCallback listener;
  List<String> lastEntryIds;
  Map<String, String> lastEntryTexts;
  Map<String, bool> lastEntryStreaming;
  SessionStatus lastStatus;
  String lastActivityState;
  String lastTitle;
  int seq = 0;
  String? activeApprovalId;
  DateTime? activeApprovalReceivedAt;
  Timer? coalesceTimer;
  final List<Map<String, Object?>> pendingOps = <Map<String, Object?>>[];
}

/// Host-side (Node role) relay handler exposing this Polyglot desktop's local
/// sessions, inline shell, skills metadata, and workspace files to remote peer
/// clients over the Hub connection.
///
/// Handles outbound inventory publishing, 16 ms coalesced `session.delta`
/// streaming, single-winner approval arbitration, and all incoming host RPCs.
final class RelayHostHandler {
  RelayHostHandler({
    required this.settingsService,
    required this.workspaceService,
    required this.agentRegistry,
    required this.getSessionManager,
    required this.appVersion,
    required this.isConnected,
    required this.isRegisteredAsNode,
    required this.getLocalNodeId,
    required this.getLocalDeviceName,
    required this.sendEnvelope,
    this.localApiService,
    this.shellAssistant,
    this.skillsRegistry,
  }) {
    workspaceService.addListener(_onLocalInventorySourceChanged);
  }

  static const int hardMaxRemoteFileReadBytes = 8 * 1024 * 1024;
  static const int _kMaxRemoteDiffChars = 256 * 1024;

  final SettingsService settingsService;
  final WorkspaceService workspaceService;
  final AgentRegistry agentRegistry;
  final SessionManager Function() getSessionManager;
  final PolyglotLocalApiService? localApiService;
  final ShellAssistantService? shellAssistant;
  final SkillsRegistry? skillsRegistry;
  final String appVersion;
  final bool Function() isConnected;
  final bool Function() isRegisteredAsNode;
  final String Function() getLocalNodeId;
  final String Function() getLocalDeviceName;
  final void Function(HubEnvelope envelope) sendEnvelope;

  bool _sessionManagerAttached = false;
  bool _disposed = false;
  Timer? _inventoryDebounce;
  final Map<String, _LocalSessionStreamTracker> _localTrackers =
      <String, _LocalSessionStreamTracker>{};
  final Map<String, ({String sessionId, SessionController controller})>
  _localApprovalsById =
      <String, ({String sessionId, SessionController controller})>{};
  int _approvalCounter = 0;

  void attachSessionManager() {
    if (_sessionManagerAttached || _disposed) return;
    getSessionManager().addListener(_onLocalInventorySourceChanged);
    _sessionManagerAttached = true;
  }

  void _sendAck(String? correlationId, Map<String, Object?> payload) {
    final localNodeId = getLocalNodeId();
    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.ack,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        correlationId: correlationId,
        payload: payload,
      ),
    );
  }

  void _sendError(String? correlationId, String code, String message) {
    final localNodeId = getLocalNodeId();
    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.error,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        correlationId: correlationId,
        payload: <String, Object?>{'code': code, 'message': message},
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Outbound Node publishing (reactive, zero polling)
  // ---------------------------------------------------------------------------

  void sendNodeRegister() {
    if (!isConnected()) return;
    final s = settingsService.settings;
    final localNodeId = getLocalNodeId();
    final mgr = getSessionManager();

    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.nodeRegister,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        payload: <String, Object?>{
          if (localNodeId.isNotEmpty) 'nodeId': localNodeId,
          'name': s.hubRelayDeviceName.isNotEmpty
              ? s.hubRelayDeviceName
              : getLocalDeviceName(),
          'kind': 'desktop',
          'platform': wirePlatform(),
          'appVersion': appVersion,
          'capabilities': <String, Object?>{
            'supportsWorktrees': true,
            'supportsLocalShell': true,
            'supportsCrossSession': s.crossSessionSendEnabled,
            'supportsFtsSearch': true,
          },
          'agents': _serializeLocalAgents(),
          if (workspaceService.activeWorkspacePath != null &&
              workspaceService.activeWorkspacePath!.isNotEmpty)
            'activeWorkspacePath': workspaceService.activeWorkspacePath,
          if (mgr.activeSessionId != null)
            'activeSessionId': mgr.activeSessionId,
          'projects': _serializeLocalProjects(),
          'sessions': _serializeLocalSessions(),
        },
      ),
    );
  }

  void _onLocalInventorySourceChanged() {
    if (_disposed || !isConnected() || !isRegisteredAsNode()) return;
    _inventoryDebounce?.cancel();
    _inventoryDebounce = Timer(const Duration(milliseconds: 150), () {
      _inventoryDebounce = null;
      sendNodeInventory();
    });
  }

  void sendNodeInventory() {
    if (!isConnected() || !isRegisteredAsNode()) return;
    final localNodeId = getLocalNodeId();
    final mgr = getSessionManager();
    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.nodeInventory,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        payload: <String, Object?>{
          if (localNodeId.isNotEmpty) 'nodeId': localNodeId,
          if (workspaceService.activeWorkspacePath != null &&
              workspaceService.activeWorkspacePath!.isNotEmpty)
            'activeWorkspacePath': workspaceService.activeWorkspacePath,
          if (mgr.activeSessionId != null)
            'activeSessionId': mgr.activeSessionId,
          'projects': _serializeLocalProjects(),
          'sessions': _serializeLocalSessions(),
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Incoming host-side RPC handlers
  // ---------------------------------------------------------------------------

  Future<void> handleSessionCreate(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    try {
      final projectId = (env.payload['projectId'] as String?)?.trim();
      final workspacePath = (env.payload['workspacePath'] as String?)?.trim();
      final agentId = (env.payload['agentId'] as String?)?.trim();
      final title = (env.payload['title'] as String?)?.trim();
      final select = env.payload['select'] == true;

      SessionController? createdController;
      if (localApiService != null) {
        final resp = await localApiService!.createSession(
          projectId: (projectId != null && projectId.isNotEmpty)
              ? projectId
              : null,
          workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
              ? workspacePath
              : null,
          agentId: (agentId != null && agentId.isNotEmpty) ? agentId : null,
          title: (title != null && title.isNotEmpty) ? title : null,
          select: select,
        );
        if (resp.statusCode >= 400) {
          final errMsg =
              (resp.body['error'] as String?) ?? 'Failed to create session';
          _sendError(corr, 'session_create_failed', errMsg);
          return;
        }
        final createdId =
            ((resp.body['session'] as Map<Object?, Object?>?)?['id'])
                as String?;
        if (createdId != null) {
          createdController = getSessionManager().sessionById(createdId);
        }
      } else {
        final defaultId = settingsService.settings.defaultAgentId;
        final profile =
            (agentId != null && agentId.isNotEmpty
                ? agentRegistry.adapterById(agentId)?.profile
                : null) ??
            agentRegistry.adapterById(defaultId)?.profile ??
            agentRegistry.adapters.first.profile;
        createdController = getSessionManager().createSession(
          profile: profile,
          workspacePath: workspacePath ?? '',
          initialTitle: (title != null && title.isNotEmpty) ? title : null,
          select: select,
        );
      }

      if (createdController == null) {
        _sendError(
          corr,
          'session_create_failed',
          'Created session could not be resolved.',
        );
        return;
      }

      final serialized = _serializeSession(
        createdController,
        activeSessionId: getSessionManager().activeSessionId,
      );
      sendNodeInventory();
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'detail': 'session_created',
        'session': serialized,
      });
    } catch (err) {
      _sendError(corr, 'session_create_failed', err.toString());
    }
  }

  Future<void> handleSessionConfigSet(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final configId = (env.payload['configId'] as String?)?.trim() ?? '';
    final value = (env.payload['value'] as String?) ?? '';
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session not found: $sessionId');
      return;
    }

    try {
      switch (configId) {
        case 'model':
          await controller.selectModel(value);
        case 'thought_level':
          await controller.selectThoughtLevel(value);
        case 'mode':
          await controller.selectMode(value);
        default:
          await controller.setConfigOption(configId, value);
      }
      final tracker = _localTrackers[sessionId];
      if (tracker != null) {
        _sendSessionSnapshot(controller, seq: tracker.seq);
      }
      sendNodeInventory();
      _sendAck(corr, const <String, Object?>{
        'ok': true,
        'detail': 'config_updated',
      });
    } catch (err) {
      _sendError(corr, 'config_update_failed', err.toString());
    }
  }

  Future<void> handleSessionShell(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final command = (env.payload['command'] as String?)?.trim() ?? '';
    final sharedWithAgent = env.payload['sharedWithAgent'] is bool
        ? env.payload['sharedWithAgent']! as bool
        : true;
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session not found: $sessionId');
      return;
    }

    try {
      controller.ensureEntriesLoaded();
      _attachLocalTracker(controller);
      final entry = await controller.runLocalShellCommand(
        command,
        sharedWithAgent: sharedWithAgent,
      );
      final tracker = _localTrackers[sessionId];
      if (tracker != null) {
        _diffAndQueueLocalSession(tracker);
      }
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'detail': 'shell_completed',
        if (entry?.exitCode != null) 'exitCode': entry!.exitCode,
      });
    } catch (err) {
      _sendError(corr, 'shell_failed', err.toString());
    }
  }

  Future<void> handleShellHighlight(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final command = (env.payload['command'] as String?) ?? '';
    final workspacePath = (env.payload['workspacePath'] as String?)?.trim();
    try {
      final spans = shellAssistant != null
          ? await shellAssistant!.highlight(
              command,
              cwd: workspacePath != null && workspacePath.isNotEmpty
                  ? workspacePath
                  : workspaceService.activeWorkspacePath,
            )
          : const <ShellHighlightSpan>[];
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'platform': wirePlatform(),
        'shellName': _detectLocalShellName(),
        'spans': [for (final s in spans) s.toJson()],
      });
    } catch (err) {
      _sendError(corr, 'shell_highlight_failed', err.toString());
    }
  }

  Future<void> handleShellComplete(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final command = (env.payload['command'] as String?) ?? '';
    final cursorOffset = env.payload['cursorOffset'] is num
        ? (env.payload['cursorOffset']! as num).toInt()
        : command.length;
    final workspacePath = (env.payload['workspacePath'] as String?)?.trim();
    try {
      final result = shellAssistant != null
          ? await shellAssistant!.complete(
              command,
              cursorOffset: cursorOffset.clamp(0, command.length),
              cwd: workspacePath != null && workspacePath.isNotEmpty
                  ? workspacePath
                  : workspaceService.activeWorkspacePath,
            )
          : ShellCompletionResult(
              replaceStart: cursorOffset,
              replaceEnd: cursorOffset,
              prefix: '',
              commonPrefix: '',
              items: const <ShellCompletionItem>[],
            );
      _sendAck(corr, <String, Object?>{'ok': true, ...result.toJson()});
    } catch (err) {
      _sendError(corr, 'shell_complete_failed', err.toString());
    }
  }

  Future<void> handleNodeSkillsList(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final workspacePath = (env.payload['workspacePath'] as String?)?.trim();
    final agentId = (env.payload['agentId'] as String?)?.trim();
    try {
      final effectiveWs = workspacePath != null && workspacePath.isNotEmpty
          ? workspacePath
          : null;
      final List<PolyglotSkill> discovered;
      if (skillsRegistry != null) {
        discovered = effectiveWs != null
            ? await skillsRegistry!.scanForWorkspace(effectiveWs)
            : (skillsRegistry!.skills.isNotEmpty
                  ? skillsRegistry!.skills
                  : await skillsRegistry!.scanForWorkspace(null));
      } else {
        discovered = const <PolyglotSkill>[];
      }
      final targetAgentId = (agentId != null && agentId.isNotEmpty)
          ? agentId
          : agentRegistry.defaultAdapter.id;
      final commands =
          agentRegistry.capabilitiesFor(targetAgentId)?.commands ??
          const <AvailableCommand>[];
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'skills': [
          for (final s in discovered)
            HubRemoteSkillSummary(
              slug: s.slug,
              name: s.name,
              description: s.description,
              sourceId: s.source.id,
              argumentHint: s.argumentHint,
              requiredMcpHints: s.requiredMcpHints,
              tags: s.tags,
            ).toJson(),
        ],
        'commands': [
          for (final c in commands)
            HubRemoteCommandSummary(
              name: c.name,
              description: c.description,
              inputHint: c.inputHint,
            ).toJson(),
        ],
      });
    } catch (err) {
      _sendError(corr, 'skills_list_failed', err.toString());
    }
  }

  Future<void> handleNodeFileRead(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final rawPath = (env.payload['path'] as String?)?.trim() ?? '';
    final workspacePath = (env.payload['workspacePath'] as String?)?.trim();
    final maxBytes = env.payload['maxBytes'] is num
        ? (env.payload['maxBytes']! as num).toInt().clamp(
            1024,
            hardMaxRemoteFileReadBytes,
          )
        : 6 * 1024 * 1024;
    if (rawPath.isEmpty) {
      _sendError(corr, 'invalid_payload', 'File path is required.');
      return;
    }
    try {
      final resolved = DesktopWindow.resolveLocalPath(
        rawPath,
        workspacePath: workspacePath != null && workspacePath.isNotEmpty
            ? workspacePath
            : null,
      );
      final file = File(resolved);
      if (!await file.exists()) {
        final desc = FilePreviewDescriptor.fromPath(resolved);
        _sendAck(corr, <String, Object?>{
          'ok': true,
          'file': HubRemoteFileReadResult(
            path: rawPath,
            resolvedPath: resolved,
            exists: false,
            isBinary: desc.isBinary,
            mimeType: desc.mimeType,
            error: 'File not found on remote node: $resolved',
          ).toJson(),
        });
        return;
      }

      final stat = await file.stat();
      final payload = await FilePreviewLoader.load(
        rawPath,
        workspacePath: workspacePath != null && workspacePath.isNotEmpty
            ? workspacePath
            : null,
      );
      String? b64;
      String? error = payload.error;
      if (payload.descriptor.isBinary ||
          (payload.descriptor.isImage && !payload.descriptor.isSvg)) {
        if (stat.size > maxBytes) {
          error =
              'Remote file exceeds transfer limit (${(stat.size / (1024 * 1024)).toStringAsFixed(1)} MB).';
        } else {
          final bytes = payload.bytes ?? await file.readAsBytes();
          b64 = base64Encode(bytes);
        }
      }
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'file': HubRemoteFileReadResult(
          path: rawPath,
          resolvedPath: resolved,
          exists: !payload.isDeleted,
          isBinary: payload.descriptor.isBinary,
          mimeType: payload.descriptor.mimeType,
          byteSize: payload.descriptor.byteSize ?? stat.size,
          truncated: payload.truncated,
          text: payload.text,
          base64Bytes: b64,
          diffBaselineText: payload.diffBaselineText,
          modifiedAtMs:
              (payload.modifiedAt ?? stat.modified).millisecondsSinceEpoch,
          error: error,
        ).toJson(),
      });
    } catch (err) {
      _sendError(corr, 'file_read_failed', err.toString());
    }
  }

  Future<void> handleNodeFileWrite(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final rawPath = (env.payload['path'] as String?)?.trim() ?? '';
    final workspacePath = (env.payload['workspacePath'] as String?)?.trim();
    final text = env.payload['text'] is String
        ? env.payload['text']! as String
        : null;
    if (rawPath.isEmpty || text == null) {
      _sendError(
        corr,
        'invalid_payload',
        'node.file.write requires path and text.',
      );
      return;
    }
    try {
      final resolved = DesktopWindow.resolveLocalPath(
        rawPath,
        workspacePath: workspacePath != null && workspacePath.isNotEmpty
            ? workspacePath
            : null,
      );
      final file = File(resolved);
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      await file.writeAsString(text, flush: true);
      final stat = await file.stat();
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'detail': 'file_written',
        'modifiedAtMs': stat.modified.millisecondsSinceEpoch,
      });
    } catch (err) {
      _sendError(corr, 'file_write_failed', err.toString());
    }
  }

  static const Set<String> _kInventoryMutatingMcpTools = <String>{
    'polyglot_add_project',
    'polyglot_add_folder',
    'polyglot_update_project',
    'polyglot_update_folder',
    'polyglot_remove_project',
    'polyglot_remove_folder',
    'polyglot_create_worktree',
    'polyglot_create_session',
    'polyglot_update_session',
    'polyglot_delete_session',
    'polyglot_send_to_session',
  };

  Future<void> handleNodeMcpCall(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final toolName = (env.payload['toolName'] as String?)?.trim() ?? '';
    if (toolName.isEmpty) {
      _sendError(corr, 'invalid_payload', 'node.mcp.call requires toolName.');
      return;
    }
    final api = localApiService;
    if (api == null) {
      _sendError(
        corr,
        'local_api_unavailable',
        'Local Polyglot API service is unavailable on this node.',
      );
      return;
    }
    final rawArgs = env.payload['args'];
    final args = rawArgs is Map
        ? rawArgs.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final callerSessionId = (env.payload['callerSessionId'] as String?)?.trim();
    try {
      final resp = await PolyglotLocalApiServer.executeLocalMcpTool(
        delegate: api,
        toolName: toolName,
        args: args,
        callerSessionId: callerSessionId != null && callerSessionId.isNotEmpty
            ? callerSessionId
            : null,
      );
      if (resp == null) {
        _sendError(corr, 'unknown_tool', 'Unknown Polyglot MCP tool: $toolName');
        return;
      }
      if (resp.isSuccess && _kInventoryMutatingMcpTools.contains(toolName)) {
        sendNodeInventory();
      }
      _sendAck(corr, <String, Object?>{
        'ok': resp.isSuccess,
        'statusCode': resp.statusCode,
        'body': resp.body,
      });
    } catch (err) {
      _sendError(corr, 'mcp_call_failed', err.toString());
    }
  }

  void handleSessionSubscribe(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) return;

    // Ensure SQLite-persisted entries are hydrated before snapshotting.
    controller.ensureEntriesLoaded();

    final tracker = _attachLocalTracker(controller);
    _sendSessionSnapshot(controller, seq: tracker.seq);

    final pendingPerm = controller.state.pendingPermission;
    if (pendingPerm != null) {
      _publishLocalPermissionApproval(tracker, pendingPerm);
    }
  }

  void handleSessionUnsubscribe(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    _detachLocalTracker(sessionId);
  }

  Future<void> handlePromptSend(HubEnvelope env) async {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final prompt = (env.payload['prompt'] as String?) ?? '';
    final dispatchMode =
        (env.payload['dispatchMode'] as String?)?.trim() ?? 'normal';
    final senderDeviceName = (env.payload['senderDeviceName'] as String?)
        ?.trim();
    if (sessionId.isEmpty || prompt.trim().isEmpty) return;

    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) return;
    controller.ensureEntriesLoaded();
    _attachLocalTracker(controller);

    if (dispatchMode == 'steer' && controller.state.isBusy) {
      await controller.instantSendPrompt(
        prompt,
        skillsRegistry: skillsRegistry,
        senderDeviceName: senderDeviceName,
      );
    } else {
      await controller.sendPrompt(
        prompt,
        skillsRegistry: skillsRegistry,
        senderDeviceName: senderDeviceName,
      );
    }
  }

  void handlePromptCancel(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final controller = getSessionManager().sessionById(sessionId);
    controller?.cancelTurn();
  }

  void handleApprovalDecide(HubEnvelope env) {
    final approvalId = (env.payload['approvalId'] as String?)?.trim() ?? '';
    final rawOutcome = env.payload['outcome'];
    if (approvalId.isEmpty || rawOutcome is! Map) return;
    final outcome = HubApprovalOutcome.fromJson(
      rawOutcome.map((k, v) => MapEntry(k.toString(), v)),
    );

    final binding = _localApprovalsById.remove(approvalId);
    if (binding == null) return;

    final tracker = _localTrackers[binding.sessionId];
    if (tracker != null && tracker.activeApprovalId == approvalId) {
      tracker.activeApprovalId = null;
      tracker.activeApprovalReceivedAt = null;
    }

    if (binding.controller.state.pendingPermission == null) return;
    if (outcome.kind == 'permission_selected' &&
        outcome.optionId != null &&
        outcome.optionId!.isNotEmpty) {
      binding.controller.respondToPermission(
        PermissionSelected(outcome.optionId!),
      );
    } else {
      binding.controller.respondToPermission(const PermissionCancelled());
    }
  }

  Future<void> handleSendToSession(HubEnvelope env) async {
    final api = localApiService;
    final callerNodeId = (env.payload['callerNodeId'] as String?)?.trim() ?? '';
    final correlationId = env.correlationId ?? env.id;

    Map<String, Object?> resultBody;
    if (api == null) {
      resultBody = const <String, Object?>{
        'ok': false,
        'error': 'Local orchestration service is unavailable on this node.',
      };
    } else {
      final resp = await api.sendToSession(
        prompt: (env.payload['prompt'] as String?) ?? '',
        sessionId: env.payload['sessionId'] as String?,
        projectId: env.payload['projectId'] as String?,
        workspacePath: env.payload['workspacePath'] as String?,
        agentId: env.payload['agentId'] as String?,
        title: env.payload['title'] as String?,
        callerSessionId: env.payload['callerSessionId'] as String?,
        waitForTurn: env.payload['waitForTurn'] == true,
        timeoutSec: env.payload['timeoutSec'] is num
            ? (env.payload['timeoutSec']! as num).toInt()
            : 30,
        queueIfBusy: env.payload['queueIfBusy'] != false,
        select: env.payload['select'] == true,
      );
      resultBody = resp.body;
    }

    if (!isConnected() || callerNodeId.isEmpty) return;
    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.sendToSessionResult,
        nodeId: callerNodeId,
        correlationId: correlationId,
        payload: resultBody,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Local SessionController → Hub delta streaming (16 ms single-shot coalesced)
  // ---------------------------------------------------------------------------

  _LocalSessionStreamTracker _attachLocalTracker(SessionController controller) {
    final existing = _localTrackers[controller.state.id];
    if (existing != null) return existing;

    final st = controller.state;
    late _LocalSessionStreamTracker tracker;
    void onChanged() {
      _diffAndQueueLocalSession(tracker);
    }

    tracker = _LocalSessionStreamTracker(
      controller: controller,
      listener: onChanged,
      lastEntryIds: st.entries.map((e) => e.id).toList(),
      lastEntryTexts: <String, String>{
        for (final entry in st.entries) entry.id: _entryText(entry),
      },
      lastEntryStreaming: <String, bool>{
        for (final entry in st.entries) entry.id: _entryStreaming(entry),
      },
      lastStatus: st.status,
      lastActivityState: st.activityState.name,
      lastTitle: st.displayTitle,
    );
    controller.addListener(onChanged);
    _localTrackers[st.id] = tracker;
    return tracker;
  }

  void _detachLocalTracker(String sessionId) {
    final tracker = _localTrackers.remove(sessionId);
    if (tracker == null) return;
    tracker.coalesceTimer?.cancel();
    tracker.controller.removeListener(tracker.listener);
    if (tracker.activeApprovalId != null) {
      _localApprovalsById.remove(tracker.activeApprovalId);
    }
  }

  void clearTrackers() {
    _inventoryDebounce?.cancel();
    _inventoryDebounce = null;
    for (final tracker in _localTrackers.values) {
      tracker.coalesceTimer?.cancel();
      tracker.controller.removeListener(tracker.listener);
    }
    _localTrackers.clear();
    _localApprovalsById.clear();
  }

  void _diffAndQueueLocalSession(_LocalSessionStreamTracker tracker) {
    if (_disposed || !isConnected()) return;
    final st = tracker.controller.state;
    final ops = <Map<String, Object?>>[];

    final prevIds = tracker.lastEntryIds;
    final entries = st.entries;
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (i >= prevIds.length || prevIds[i] != entry.id) {
        ops.add(<String, Object?>{
          'op': 'entry_append',
          'entry': _serializeEntry(entry, index: i),
        });
      } else {
        final prevText = tracker.lastEntryTexts[entry.id] ?? '';
        final nextText = _entryText(entry);
        final prevStreaming = tracker.lastEntryStreaming[entry.id] ?? false;
        final nextStreaming = _entryStreaming(entry);

        final supportsTextAppend =
            entry is AssistantMessageEntry || entry is ThoughtEntry;
        if (supportsTextAppend &&
            nextText.length > prevText.length &&
            nextText.startsWith(prevText)) {
          ops.add(<String, Object?>{
            'op': 'text_append',
            'entryId': entry.id,
            'field': 'text',
            'delta': nextText.substring(prevText.length),
            'isStreaming': nextStreaming,
          });
        } else if (nextText != prevText || nextStreaming != prevStreaming) {
          ops.add(<String, Object?>{
            'op': 'entry_update',
            'entryId': entry.id,
            'entry': _serializeEntry(entry, index: i),
          });
        }
      }
    }

    final nextTitle = st.displayTitle;
    final titleChanged = nextTitle != tracker.lastTitle;
    if (titleChanged) {
      ops.add(<String, Object?>{
        'op': 'title_update',
        'title': nextTitle,
      });
    }

    if (st.status != tracker.lastStatus ||
        st.activityState.name != tracker.lastActivityState) {
      ops.add(<String, Object?>{
        'op': 'status_update',
        'status': st.status.name,
        'activityState': st.activityState.name,
        if (titleChanged) 'title': nextTitle,
      });
    }

    tracker.lastEntryIds = entries.map((e) => e.id).toList();
    tracker.lastEntryTexts = <String, String>{
      for (final entry in entries) entry.id: _entryText(entry),
    };
    tracker.lastEntryStreaming = <String, bool>{
      for (final entry in entries) entry.id: _entryStreaming(entry),
    };
    tracker.lastStatus = st.status;
    tracker.lastActivityState = st.activityState.name;
    tracker.lastTitle = nextTitle;

    if (titleChanged) {
      _onLocalInventorySourceChanged();
    }

    if (ops.isNotEmpty) {
      tracker.pendingOps.addAll(ops);
      tracker.coalesceTimer ??= Timer(
        const Duration(milliseconds: 16),
        () => _flushLocalSessionDelta(tracker),
      );
    }

    final pendingPerm = st.pendingPermission;
    if (pendingPerm != null &&
        tracker.activeApprovalReceivedAt != pendingPerm.receivedAt) {
      _publishLocalPermissionApproval(tracker, pendingPerm);
    } else if (pendingPerm == null && tracker.activeApprovalId != null) {
      final clearedId = tracker.activeApprovalId!;
      tracker.activeApprovalId = null;
      tracker.activeApprovalReceivedAt = null;
      _localApprovalsById.remove(clearedId);
      if (isConnected()) {
        final localNodeId = getLocalNodeId();
        sendEnvelope(
          HubEnvelope(
            type: HubMessageType.approvalDecide,
            nodeId: localNodeId.isNotEmpty ? localNodeId : null,
            payload: <String, Object?>{
              'approvalId': clearedId,
              if (localNodeId.isNotEmpty) 'nodeId': localNodeId,
              'sessionId': st.id,
              'outcome': HubApprovalOutcome.permissionCancelled().toJson(),
            },
          ),
        );
      }
    }
  }

  void _flushLocalSessionDelta(_LocalSessionStreamTracker tracker) {
    tracker.coalesceTimer = null;
    if (_disposed || !isConnected() || tracker.pendingOps.isEmpty) return;
    final ops = List<Map<String, Object?>>.of(tracker.pendingOps);
    tracker.pendingOps.clear();
    tracker.seq += 1;
    final localNodeId = getLocalNodeId();

    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.sessionDelta,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        payload: <String, Object?>{
          if (localNodeId.isNotEmpty) 'nodeId': localNodeId,
          'sessionId': tracker.controller.state.id,
          'seq': tracker.seq,
          'coalesceWindowMs': 16,
          'ops': ops,
        },
      ),
    );
  }

  void _publishLocalPermissionApproval(
    _LocalSessionStreamTracker tracker,
    PendingPermission pending,
  ) {
    if (!isConnected()) return;
    final localNodeId = getLocalNodeId();
    final sessionId = tracker.controller.state.id;
    final approvalId =
        'apr_${sessionId}_${++_approvalCounter}_${pending.receivedAt.millisecondsSinceEpoch}';
    tracker.activeApprovalId = approvalId;
    tracker.activeApprovalReceivedAt = pending.receivedAt;
    _localApprovalsById[approvalId] = (
      sessionId: sessionId,
      controller: tracker.controller,
    );

    final req = pending.request;
    final hubPerm = HubRemotePendingPermission(
      toolCallId: req.toolCallId,
      toolName: req.toolName,
      title: req.title,
      kind: req.kind,
      commandPreview: req.commandPreview,
      toolCall: req.toolCall,
      options: req.options
          .map(
            (o) => HubRemotePermissionOption(
              optionId: o.optionId,
              name: o.name,
              kind: o.kind,
            ),
          )
          .toList(growable: false),
    );
    final payload = HubRemoteApprovalRequest(
      approvalId: approvalId,
      nodeId: localNodeId,
      sessionId: sessionId,
      kind: 'permission',
      receivedAt: pending.receivedAt.toUtc(),
      permission: hubPerm,
    );
    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.approvalRequested,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        payload: payload.toJson(),
      ),
    );
  }

  void _sendSessionSnapshot(SessionController controller, {required int seq}) {
    if (!isConnected()) return;
    final localNodeId = getLocalNodeId();
    final st = controller.state;
    final entries = <Map<String, Object?>>[
      for (var i = 0; i < st.entries.length; i++)
        _serializeEntry(st.entries[i], index: i),
    ];
    final plan = st.plan
        .map(
          (p) => <String, Object?>{
            'content': p.content,
            'status': p.status,
            if (p.priority != null) 'priority': p.priority,
          },
        )
        .toList(growable: false);

    final configOptions = st.configOptions
        .map(
          (opt) => <String, Object?>{
            'id': opt.id,
            'name': opt.name,
            'type': opt.type,
            'currentValue': opt.currentValue,
            if (opt.category != null) 'category': opt.category,
            'options': opt.options
                .map((c) => c.toJson())
                .toList(growable: false),
          },
        )
        .toList(growable: false);

    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.sessionSnapshot,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        payload: <String, Object?>{
          'sessionId': st.id,
          'seq': seq,
          'header': _serializeSession(
            controller,
            activeSessionId: getSessionManager().activeSessionId,
          ),
          'entries': entries,
          'configOptions': configOptions,
          'plan': plan,
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Serialization helpers aligned with polyglot-server/internal/protocol/models.go
  // ---------------------------------------------------------------------------

  List<Map<String, Object?>> _serializeLocalProjects() {
    final sessions = getSessionManager().sessions;
    return workspaceService.projects.map((project) {
      final workspaces = workspaceService.workspacesForProject(project.id);
      final totalSessions = sessions.where((s) {
        if (!s.state.hasWorkspace) return false;
        final owner = workspaceService.resolveProjectForWorkspace(
          s.state.workspacePath,
        );
        return owner?.id == project.id;
      }).length;
      return <String, Object?>{
        'id': project.id,
        'rootPath': project.rootPath,
        'path': project.rootPath,
        if (project.name != null) 'name': project.name,
        'displayName': project.displayName,
        if (project.gitCommonDir != null) 'gitCommonDir': project.gitCommonDir,
        'isGitRepo': project.isGitRepo,
        'pinned': project.pinned,
        'exists': true,
        'sessionCount': totalSessions,
        'workspaces': workspaces
            .map(
              (ws) => ws.toJson(
                sessionCount: sessions
                    .where(
                      (s) =>
                          s.state.hasWorkspace &&
                          WorkspaceService.samePath(
                            s.state.workspacePath,
                            ws.path,
                          ),
                    )
                    .length,
              ),
            )
            .toList(growable: false),
        'createdAtMs': project.createdAtMs,
      };
    }).toList(growable: false);
  }

  List<Map<String, Object?>> _serializeLocalSessions() {
    final mgr = getSessionManager();
    final activeId = mgr.activeSessionId;
    return mgr.sessions
        .map((c) => _serializeSession(c, activeSessionId: activeId))
        .toList(growable: false);
  }

  Map<String, Object?> _serializeSession(
    SessionController controller, {
    required String? activeSessionId,
  }) {
    final localNodeId = getLocalNodeId();
    final st = controller.state;
    final ownerProject = st.hasWorkspace
        ? workspaceService.resolveProjectForWorkspace(st.workspacePath)
        : null;
    final wsInfo = st.hasWorkspace
        ? workspaceService.resolveWorkspaceInfo(st.workspacePath)
        : null;
    return <String, Object?>{
      'id': st.id,
      if (localNodeId.isNotEmpty) 'nodeId': localNodeId,
      'title': st.displayTitle,
      if (st.title != null) 'customTitle': st.title,
      if (ownerProject != null) 'projectId': ownerProject.id,
      'workspacePath': st.workspacePath,
      if (wsInfo?.branch != null) 'worktreeBranch': wsInfo!.branch,
      'hasWorkspace': st.hasWorkspace,
      'agentId': st.agentProfileId,
      'pinned': st.pinned,
      'status': st.status.name,
      'activityState': st.activityState.name,
      'isActive': st.id == activeSessionId,
      'entryCount': st.entriesLoaded
          ? st.entries.length
          : st.persistedEntryCount,
      'queuedPromptCount': st.queuedPrompts.length,
      'hasPendingPermission': st.pendingPermission != null,
      'hasPendingQuestion': st.pendingQuestion != null,
      if (st.currentModelId != null) 'currentModelId': st.currentModelId,
      if (st.currentModelLabel != null)
        'currentModelLabel': st.currentModelLabel,
      if (st.currentModeId != null) 'currentModeId': st.currentModeId,
      if (st.currentThoughtLevelLabel != null)
        'currentThoughtLevelLabel': st.currentThoughtLevelLabel,
      if (st.createdAt != null)
        'createdAt': st.createdAt!.toUtc().toIso8601String(),
      if (st.updatedAt != null)
        'updatedAt': st.updatedAt!.toUtc().toIso8601String(),
    };
  }

  List<Map<String, Object?>> _serializeLocalAgents() {
    return agentRegistry.adapters
        .map((adapter) {
          final detection = agentRegistry.detectionFor(adapter.profile.id);
          return <String, Object?>{
            'id': adapter.profile.id,
            'name': adapter.profile.name,
            'providerKind': adapter.profile.providerKind.wireValue,
            'isBuiltIn': adapter.profile.isBuiltIn,
            'installed': detection?.installed ?? false,
            if (detection?.version != null) 'version': detection!.version,
            'authStatus': detection?.authStatus.name ?? 'unknown',
          };
        })
        .toList(growable: false);
  }

  Map<String, Object?> _serializeEntry(
    TranscriptEntry entry, {
    required int index,
  }) {
    final base = <String, Object?>{
      'index': index,
      'id': entry.id,
      'timestamp': entry.timestamp.toUtc().toIso8601String(),
    };
    return switch (entry) {
      UserPromptEntry() => <String, Object?>{
        ...base,
        'type': 'user_prompt',
        'text': entry.text,
        if (entry.isSteered) 'isSteered': true,
        'senderDeviceName':
            entry.senderDeviceName != null &&
                entry.senderDeviceName!.trim().isNotEmpty
            ? entry.senderDeviceName!.trim()
            : getLocalDeviceName(),
      },
      AssistantMessageEntry() => <String, Object?>{
        ...base,
        'type': 'assistant_message',
        'text': entry.text,
        if (entry.isStreaming) 'isStreaming': true,
        if (entry.agentId != null) 'agentId': entry.agentId,
        if (entry.modelLabel != null) 'modelLabel': entry.modelLabel,
      },
      ThoughtEntry() => <String, Object?>{
        ...base,
        'type': 'thought',
        'text': entry.text,
        if (entry.agentId != null) 'agentId': entry.agentId,
      },
      ProviderHandoffEntry() => <String, Object?>{
        ...base,
        'type': 'provider_handoff',
        'fromAgentId': entry.fromAgentId,
        'toAgentId': entry.toAgentId,
        'toAgentName': entry.toAgentName,
        if (entry.summaryNote != null) 'summaryNote': entry.summaryNote,
      },
      LocalShellEntry() => <String, Object?>{
        ...base,
        'type': 'local_shell',
        'command': entry.command,
        'workingDirectory': entry.workingDirectory,
        if (entry.stdout.isNotEmpty) 'stdout': entry.stdout,
        if (entry.stderr.isNotEmpty) 'stderr': entry.stderr,
        if (entry.exitCode != null) 'exitCode': entry.exitCode,
        'isRunning': entry.isRunning,
        'sharedWithAgent': entry.sharedWithAgent,
        if (entry.contextDelivered) 'contextDelivered': true,
        if (entry.durationMs != null) 'durationMs': entry.durationMs,
        if (entry.combinedOutput.isNotEmpty) 'output': entry.combinedOutput,
      },
      ToolCallEntry() => <String, Object?>{
        ...base,
        'type': 'tool_call',
        'toolCallId': entry.toolCallId,
        'title': entry.title,
        'status': entry.status.name,
        if (entry.kind != null) 'kind': entry.kind,
        if (entry.agentId != null) 'agentId': entry.agentId,
        if (entry.commandPreview != null) 'command': entry.commandPreview,
        if (entry.hasDiff)
          'diffFiles': entry.diffs.map((d) => d.path).toList(growable: false),
        if (entry.hasDiff)
          'diffs': [
            for (final d in entry.diffs)
              if (d.newText.length <= _kMaxRemoteDiffChars &&
                  (d.oldText?.length ?? 0) <= _kMaxRemoteDiffChars)
                HubRemoteDiff(
                  path: d.path,
                  oldText: d.oldText,
                  newText: d.newText,
                ).toJson(),
          ],
        if (entry.outputText != null && entry.outputText!.isNotEmpty)
          'output': entry.outputText,
      },
    };
  }

  static String _entryText(TranscriptEntry entry) => switch (entry) {
    UserPromptEntry(:final text) => text,
    AssistantMessageEntry(:final text) => text,
    ThoughtEntry(:final text) => text,
    ToolCallEntry(
      :final title,
      :final outputText,
      :final status,
      :final diffs,
    ) =>
      '${status.name}|$title|${diffs.length}|${outputText ?? ''}',
    LocalShellEntry(
      :final command,
      :final stdout,
      :final stderr,
      :final exitCode,
      :final isRunning,
    ) =>
      '$command|$isRunning|$exitCode|$stdout|$stderr',
    ProviderHandoffEntry(:final summaryNote) => summaryNote ?? '',
  };

  static bool _entryStreaming(TranscriptEntry entry) => switch (entry) {
    AssistantMessageEntry(:final isStreaming) => isStreaming,
    LocalShellEntry(:final isRunning) => isRunning,
    ToolCallEntry(:final status) => status == ToolCallStatus.inProgress,
    _ => false,
  };

  static String _detectLocalShellName() {
    if (Platform.isWindows) {
      final comspec = (Platform.environment['COMSPEC'] ?? 'cmd.exe')
          .toLowerCase();
      return comspec.contains('powershell') || comspec.contains('pwsh')
          ? 'powershell'
          : 'cmd';
    }
    final rawShell = (Platform.environment['SHELL'] ?? '/bin/sh').trim();
    if (rawShell.endsWith('zsh')) return 'zsh';
    if (rawShell.endsWith('bash')) return 'bash';
    if (rawShell.endsWith('fish')) return 'fish';
    return 'sh';
  }

  static String wirePlatform() {
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    return 'linux';
  }

  void dispose() {
    _disposed = true;
    clearTrackers();
    workspaceService.removeListener(_onLocalInventorySourceChanged);
    if (_sessionManagerAttached) {
      getSessionManager().removeListener(_onLocalInventorySourceChanged);
    }
  }
}
