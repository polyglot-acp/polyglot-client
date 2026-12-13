import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';

import '../../agents/agent_registry.dart';
import '../../infra/desktop_window.dart';
import '../../infra/file_preview_loader.dart';
import '../../infra/hub_protocol.dart';
import '../../infra/polyglot_local_api_server.dart';
import '../../session/session_controller.dart';
import '../../session/slash_command_catalog.dart';
import '../acpd_engine_bridge.dart';
import '../app_settings.dart';
import '../local_api_service.dart';
import '../shell_assistant_service.dart';
import '../skills_registry.dart';
import '../workspace_service.dart';

/// Host-side (Node role) relay handler exposing this Polyglot desktop's local
/// sessions, inline shell, skills metadata, and workspace files to remote peer
/// clients over the Hub connection.
///
/// All session streaming, 16 ms coalesced `session.delta` batches, sync replay,
/// prompt idempotency, and single-winner approvals are delegated directly to
/// embedded Rust `acpd-core` via [AcpdEngineBridge], while this handler serves
/// Desktop-host-only RPCs (filesystem previews, inline shell, skills, inventory).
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
    this.acpdEngineBridge,
  }) {
    workspaceService.addListener(_onLocalInventorySourceChanged);
    agentRegistry.addListener(_onLocalInventorySourceChanged);
    if (acpdEngineBridge != null && acpdEngineBridge!.isAvailable) {
      _rustEventSub = acpdEngineBridge!.rawEvents.listen(_handleRustEngineEvent);
    }
  }

  static const int hardMaxRemoteFileReadBytes = 8 * 1024 * 1024;

  final SettingsService settingsService;
  final WorkspaceService workspaceService;
  final AgentRegistry agentRegistry;
  final SessionManager Function() getSessionManager;
  final PolyglotLocalApiService? localApiService;
  final ShellAssistantService? shellAssistant;
  final SkillsRegistry? skillsRegistry;
  final AcpdEngineBridge? acpdEngineBridge;
  final String appVersion;
  final bool Function() isConnected;
  final bool Function() isRegisteredAsNode;
  final String Function() getLocalNodeId;
  final String Function() getLocalDeviceName;
  final void Function(HubEnvelope envelope) sendEnvelope;

  bool _sessionManagerAttached = false;
  bool _disposed = false;
  Timer? _inventoryDebounce;
  final Set<String> _rustRelayedSessions = <String>{};
  final Map<String, String> _rustPendingApprovals = <String, String>{};
  final Set<String> _forwardedCorrelationIds = <String>{};
  StreamSubscription<Map<String, Object?>>? _rustEventSub;

  bool get _hasEngine =>
      acpdEngineBridge != null && acpdEngineBridge!.isAvailable;

  void _forwardRemoteToRust(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    if (corr.isNotEmpty) {
      _forwardedCorrelationIds.add(corr);
    }
    acpdEngineBridge!.forwardHubEnvelope(env);
  }

  void _handleRustEngineEvent(Map<String, Object?> rawEnv) {
    if (_disposed || !isConnected()) return;
    final typeStr = rawEnv['type'] as String? ?? '';
    final corrId = rawEnv['correlationId'] as String?;
    final rawPayload = rawEnv['payload'];
    final payload = rawPayload is Map
        ? rawPayload.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};

    final sessionId =
        (payload['sessionId'] as String?) ??
        (payload['header'] is Map
            ? (payload['header']! as Map)['id'] as String?
            : null) ??
        '';
    final approvalId = (payload['approvalId'] as String?) ?? '';

    // Propagate session-level metadata changes (auto-generated titles, first
    // user prompt display titles, status transitions, model/effort config
    // updates, and provider handoffs) via debounced `node.inventory` so all
    // connected remote clients refresh their sidebar and topbar headers live.
    if (typeStr == HubMessageType.sessionDelta &&
        _deltaAffectsInventory(payload)) {
      _onLocalInventorySourceChanged();
    }

    var shouldForward = false;
    if (typeStr == HubMessageType.sessionSnapshot ||
        typeStr == HubMessageType.sessionDelta) {
      shouldForward =
          sessionId.isNotEmpty && _rustRelayedSessions.contains(sessionId);
    } else if (typeStr == HubMessageType.approvalRequested) {
      if (sessionId.isNotEmpty && _rustRelayedSessions.contains(sessionId)) {
        if (approvalId.isNotEmpty) {
          _rustPendingApprovals[approvalId] = sessionId;
        }
        shouldForward = true;
      }
    } else if (typeStr == HubMessageType.approvalResolved) {
      final trackedSid = _rustPendingApprovals.remove(approvalId);
      shouldForward =
          trackedSid != null ||
          (sessionId.isNotEmpty && _rustRelayedSessions.contains(sessionId));
    } else if (typeStr == HubMessageType.ack ||
        typeStr == HubMessageType.error) {
      if (corrId != null && _forwardedCorrelationIds.remove(corrId)) {
        shouldForward = true;
      }
    }

    if (!shouldForward) return;
    final localNodeId = getLocalNodeId();
    final rewrittenPayload = Map<String, Object?>.of(payload);
    if (localNodeId.isNotEmpty) {
      if (rewrittenPayload.containsKey('nodeId') ||
          typeStr == HubMessageType.sessionDelta ||
          typeStr == HubMessageType.approvalRequested ||
          typeStr == HubMessageType.approvalResolved) {
        rewrittenPayload['nodeId'] = localNodeId;
      }
      final rawHeader = rewrittenPayload['header'];
      if (rawHeader is Map) {
        final headerMap = rawHeader.map((k, v) => MapEntry(k.toString(), v));
        headerMap['nodeId'] = localNodeId;
        rewrittenPayload['header'] = headerMap;
      }
    }
    sendEnvelope(
      HubEnvelope(
        type: typeStr,
        id: rawEnv['id'] as String?,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        correlationId: corrId,
        payload: rewrittenPayload,
      ),
    );
  }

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

  static bool _deltaAffectsInventory(Map<String, Object?> payload) {
    final ops = payload['ops'];
    if (ops is! List) return false;
    for (final raw in ops) {
      if (raw is! Map) continue;
      final opName = raw['op'] as String?;
      if (opName == 'title_update' ||
          opName == 'status_update' ||
          opName == 'config_options_replace' ||
          opName == 'affinities_replace') {
        return true;
      }
      if (opName == 'entry_append') {
        final entry = raw['entry'];
        if (entry is Map) {
          final entryType = entry['type'] as String?;
          if (entryType == 'user_prompt' || entryType == 'provider_handoff') {
            return true;
          }
        }
      }
    }
    return false;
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
          'agents': _serializeLocalAgents(),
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
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session not found: $sessionId');
      return;
    }
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
      );
      return;
    }
    try {
      await controller.ensureRustEngineHydrated();
      _forwardRemoteToRust(env);
      sendNodeInventory();
    } catch (err) {
      _sendError(corr, 'config_update_failed', err.toString());
    }
  }

  Future<void> handleSessionSwitchProvider(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final targetAgentId =
        (env.payload['targetAgentId'] as String?)?.trim() ?? '';
    final targetModelId = (env.payload['targetModelId'] as String?)?.trim();
    final targetThoughtLevel =
        (env.payload['targetThoughtLevel'] as String?)?.trim();
    final targetModeId = (env.payload['targetModeId'] as String?)?.trim();

    if (sessionId.isEmpty || targetAgentId.isEmpty) {
      _sendError(
        corr,
        'invalid_payload',
        'session.switch_provider requires sessionId and targetAgentId.',
      );
      return;
    }

    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session not found: $sessionId');
      return;
    }
    if (controller.state.isBusy) {
      _sendError(
        corr,
        'session_busy',
        'Cannot switch agent while the session has an active turn.',
      );
      return;
    }
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
      );
      return;
    }

    final adapter = agentRegistry.adapterById(targetAgentId);
    if (adapter == null) {
      _sendError(
        corr,
        'agent_not_found',
        'Unknown agent profile on host: $targetAgentId',
      );
      return;
    }

    try {
      controller.ensureEntriesLoaded();
      _rustRelayedSessions.add(sessionId);
      final cachedCaps = agentRegistry.capabilitiesFor(adapter.profile.id);
      await controller.switchProvider(
        targetProfile: adapter.profile,
        targetModelId:
            targetModelId != null && targetModelId.isNotEmpty
                ? targetModelId
                : null,
        targetThoughtLevel:
            targetThoughtLevel != null && targetThoughtLevel.isNotEmpty
                ? targetThoughtLevel
                : null,
        targetModeId:
            targetModeId != null && targetModeId.isNotEmpty
                ? targetModeId
                : null,
        executableOverride: settingsService.settings.executableOverrideFor(
          adapter.profile.id,
        ),
        cachedCapabilities: cachedCaps,
      );
      final serialized = _serializeSession(
        controller,
        activeSessionId: getSessionManager().activeSessionId,
      );
      sendNodeInventory();
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'detail': 'provider_switched',
        'session': serialized,
        'configOptions': [
          for (final opt in controller.state.configOptions) opt.toJson(),
        ],
      });
    } catch (err) {
      _sendError(corr, 'switch_provider_failed', err.toString());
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
      if (controller.isRustEngineBacked && _hasEngine) {
        _rustRelayedSessions.add(sessionId);
        await controller.ensureRustEngineHydrated();
      }
      final entry = await controller.runLocalShellCommand(
        command,
        sharedWithAgent: sharedWithAgent,
      );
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

  Future<void> handleSessionSubscribe(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) return;
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
      );
      return;
    }
    controller.ensureEntriesLoaded();
    _rustRelayedSessions.add(sessionId);
    await controller.ensureRustEngineHydrated();
    _forwardRemoteToRust(env);
  }

  void handleSessionUnsubscribe(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    if (_rustRelayedSessions.remove(sessionId) && _hasEngine) {
      acpdEngineBridge!.forwardHubEnvelope(env);
    }
  }

  Future<void> handlePromptSend(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final prompt = (env.payload['prompt'] as String?) ?? '';
    if (sessionId.isEmpty || prompt.trim().isEmpty) return;
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) return;
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
      );
      return;
    }
    controller.ensureEntriesLoaded();
    _rustRelayedSessions.add(sessionId);
    await controller.ensureRustEngineHydrated();

    // Expand Desktop-local `/skill` invocations via SkillCompatibilityBridge
    // before forwarding to Rust `acpd-core` (which stays filesystem-skill-free).
    var effectiveEnv = env;
    final parsedSlash = SlashCommandCatalog.parseLeadingSlash(prompt.trim());
    if (parsedSlash != null && skillsRegistry != null) {
      final ws = controller.state.workspacePath.trim();
      var skill = skillsRegistry!.bySlug(parsedSlash.command);
      if (skill == null && ws.isNotEmpty) {
        await skillsRegistry!.scanForWorkspace(ws);
        skill = skillsRegistry!.bySlug(parsedSlash.command);
      }
      if (skill != null) {
        final plan = SkillCompatibilityBridge.buildInvocation(
          skill: skill,
          userArgs: parsedSlash.args,
          providerKind: controller.profile.providerKind,
          advertisedCommands: controller.state.availableCommands,
        );
        final updatedPayload = Map<String, Object?>.of(env.payload);
        updatedPayload['prompt'] = plan.displayPrompt;
        updatedPayload['blocks'] = <Map<String, Object?>>[
          <String, Object?>{'type': 'text', 'text': plan.wirePrompt},
        ];
        updatedPayload['invokedSkillLabel'] = skill.slug;
        if (plan.compatNotice != null) {
          updatedPayload['compatNotice'] = plan.compatNotice;
        }
        effectiveEnv = HubEnvelope(
          id: env.id,
          type: env.type,
          nodeId: env.nodeId,
          correlationId: env.correlationId,
          payload: updatedPayload,
        );
      }
    }
    _forwardRemoteToRust(effectiveEnv);
  }

  void handlePromptCancel(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final controller = getSessionManager().sessionById(sessionId);
    if (controller != null && controller.isRustEngineBacked && _hasEngine) {
      _forwardRemoteToRust(env);
    }
  }

  void handleApprovalDecide(HubEnvelope env) {
    final approvalId = (env.payload['approvalId'] as String?)?.trim() ?? '';
    final rawOutcome = env.payload['outcome'];
    if (approvalId.isEmpty || rawOutcome is! Map) return;
    if (_hasEngine) {
      _forwardRemoteToRust(env);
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

  void clearTrackers() {
    _inventoryDebounce?.cancel();
    _inventoryDebounce = null;
    _rustRelayedSessions.clear();
    _rustPendingApprovals.clear();
    _forwardedCorrelationIds.clear();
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
    unawaited(_rustEventSub?.cancel());
    _rustEventSub = null;
    clearTrackers();
    workspaceService.removeListener(_onLocalInventorySourceChanged);
    agentRegistry.removeListener(_onLocalInventorySourceChanged);
    if (_sessionManagerAttached) {
      getSessionManager().removeListener(_onLocalInventorySourceChanged);
    }
  }
}
