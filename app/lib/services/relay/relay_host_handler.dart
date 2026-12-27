import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';

import '../../agents/agent_adapter.dart';
import '../../agents/agent_profile.dart';
import '../../agents/agent_registry.dart';
import '../../infra/clipboard_image.dart';
import '../../infra/desktop_window.dart';
import '../../infra/file_preview_loader.dart';
import '../../infra/host_memory_governance.dart';
import '../../infra/hub_protocol.dart';
import '../../infra/polyglot_local_api_server.dart';
import '../../infra/session_tool_node_identity.dart';
import '../../session/hub_session_mapper.dart';
import '../../session/session_controller.dart';
import '../../session/slash_command_catalog.dart';
import '../../session/transcript_models.dart';
import '../acpd_engine_bridge.dart';
import '../app_settings.dart';
import '../local_api_service.dart';
import '../shell_assistant_service.dart';
import '../skills_registry.dart';
import '../workspace_service.dart';
import 'tool_raw_input_bounds.dart';

/// Host-side (Node role) relay handler exposing this Polyglot desktop's local
/// sessions, inline shell, skills metadata, and workspace files to remote peer
/// clients over the Hub connection.
///
/// All session streaming, 16 ms coalesced `session.delta` batches, sync replay,
/// prompt idempotency, and single-winner approvals are delegated directly to
/// embedded Rust `acpd-core` via [AcpdEngineBridge], while this handler serves
/// Desktop-host-only RPCs (filesystem previews, inline shell, skills, inventory).
final class RelayHostHandler implements HostMemoryParticipant {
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
    agentRegistry.addListener(_onAgentsChanged);
    if (acpdEngineBridge != null && acpdEngineBridge!.isAvailable) {
      _rustEventSub = acpdEngineBridge!.rawEvents.listen(_handleRustEngineEvent);
    }
  }

  static const int hardMaxRemoteFileReadBytes = 8 * 1024 * 1024;
  static const int defaultInventorySessionLimit = 50;
  static const int defaultSnapshotTailLimit = 80;
  static const int maxSnapshotTailLimit = 200;
  static const int maxSnapshotEntryFieldChars = 64 * 1024;
  static const int maxSnapshotToolRawInputBytes = maxToolRawInputBytes;
  static const int maxTrackedCorrelationIds = 512;
  static const int maxRelayedSessions = 256;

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
  bool _agentsDirty = false;
  bool _disposed = false;
  Timer? _inventoryDebounce;
  final BoundedSet<String> _rustRelayedSessions = BoundedSet<String>(maxEntries: maxRelayedSessions);
  final BoundedMap<String, int> _requestedTailLimits = BoundedMap<String, int>(maxEntries: maxRelayedSessions);
  final BoundedMap<String, String> _rustPendingApprovals = BoundedMap<String, String>(maxEntries: maxRelayedSessions);
  final BoundedSet<String> _forwardedCorrelationIds = BoundedSet<String>(maxEntries: maxTrackedCorrelationIds);
  StreamSubscription<Map<String, Object?>>? _rustEventSub;

  bool get _hasEngine => acpdEngineBridge != null && acpdEngineBridge!.isAvailable;
  int get trackedCorrelationIdCount => _forwardedCorrelationIds.length;
  int get relayedSessionCount => _rustRelayedSessions.length;
  int get requestedTailLimitCount => _requestedTailLimits.length;
  @override
  String get memoryParticipantId => 'relay_host';
  @override
  List<HostMemoryBudget> collectMemoryBudgets() => <HostMemoryBudget>[
    HostMemoryBudget(metric: 'trackedCorrelationIds', current: _forwardedCorrelationIds.length, maxAllowed: maxTrackedCorrelationIds, evictions: _forwardedCorrelationIds.evictionCount),
    HostMemoryBudget(metric: 'relayedSessions', current: _rustRelayedSessions.length, maxAllowed: maxRelayedSessions, evictions: _rustRelayedSessions.evictionCount),
    HostMemoryBudget(metric: 'requestedTailLimits', current: _requestedTailLimits.length, maxAllowed: maxRelayedSessions, evictions: _requestedTailLimits.evictionCount),
    HostMemoryBudget(metric: 'pendingApprovals', current: _rustPendingApprovals.length, maxAllowed: maxRelayedSessions, evictions: _rustPendingApprovals.evictionCount),
  ];

  void _forwardRemoteToRust(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    if (corr.isNotEmpty) _forwardedCorrelationIds.add(corr);
    acpdEngineBridge!.forwardHubEnvelope(env);
  }

  void _pruneClosedRelayedSessions(SessionManager mgr) {
    if (_rustRelayedSessions.isEmpty && _requestedTailLimits.isEmpty) return;
    final liveIds = <String>{for (final s in mgr.sessions) s.state.id};
    _rustRelayedSessions.removeWhere((id) => !liveIds.contains(id));
    _requestedTailLimits.removeWhere((id, _) => !liveIds.contains(id));
  }

  Future<void> _prepareSessionForRustRpc(SessionController controller) async {
    controller.ensureEntriesLoaded();
    _rustRelayedSessions.add(controller.state.id);
    await controller.ensureRustEngineHydrated();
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
      if (typeStr == HubMessageType.sessionSnapshot && corrId != null) {
        _forwardedCorrelationIds.remove(corrId);
      }
      shouldForward =
          sessionId.isNotEmpty && _rustRelayedSessions.contains(sessionId);
    } else if (typeStr == HubMessageType.approvalRequested) {
      // Forward all pending approvals to the Hub whenever this desktop is
      // registered as a Node — even if no remote client is subscribed yet —
      // so Hub arbitration and `pendingApprovalCount` stay accurate for
      // late-joining Web/Desktop clients.
      if (sessionId.isNotEmpty && isRegisteredAsNode()) {
        if (approvalId.isNotEmpty) {
          _rustPendingApprovals[approvalId] = sessionId;
        }
        shouldForward = true;
        _onLocalInventorySourceChanged();
      }
    } else if (typeStr == HubMessageType.approvalResolved) {
      final trackedSid = _rustPendingApprovals.remove(approvalId);
      if (isRegisteredAsNode() &&
          (trackedSid != null ||
              approvalId.isNotEmpty ||
              (sessionId.isNotEmpty &&
                  _rustRelayedSessions.contains(sessionId)))) {
        shouldForward = true;
        _onLocalInventorySourceChanged();
      }
    } else if (typeStr == HubMessageType.ack ||
        typeStr == HubMessageType.error ||
        typeStr == HubMessageType.sessionMainlineResetResult ||
        typeStr == HubMessageType.sessionBranchBroadcastResult ||
        typeStr == HubMessageType.sessionBranchLandResult ||
        typeStr == HubMessageType.sessionBranchLandBatchResult ||
        typeStr == HubMessageType.sessionBranchPeekResult) {
      if (corrId != null && _forwardedCorrelationIds.remove(corrId)) {
        shouldForward = true;
      }
    } else if (typeStr == HubMessageType.sessionBranchDisposed) {
      final matchedCorr =
          corrId != null && _forwardedCorrelationIds.remove(corrId);
      final isRelayed =
          sessionId.isNotEmpty && _rustRelayedSessions.contains(sessionId);
      if (matchedCorr || isRelayed) {
        shouldForward = true;
      }
    }

    if (!shouldForward) return;
    final localNodeId = getLocalNodeId();
    final rewrittenPayload = Map<String, Object?>.of(payload);
    if (typeStr == HubMessageType.sessionSnapshot) {
      _applySnapshotWireBudget(
        rewrittenPayload,
        tailLimit:
            _requestedTailLimits[sessionId] ?? defaultSnapshotTailLimit,
      );
    }
    if (localNodeId.isNotEmpty) {
      if (rewrittenPayload.containsKey('nodeId') ||
          typeStr == HubMessageType.sessionDelta ||
          typeStr == HubMessageType.approvalRequested ||
          typeStr == HubMessageType.approvalResolved ||
          typeStr == HubMessageType.sessionBranchDisposed ||
          typeStr == HubMessageType.sessionMainlineResetResult ||
          typeStr == HubMessageType.sessionBranchBroadcastResult ||
          typeStr == HubMessageType.sessionBranchLandResult ||
          typeStr == HubMessageType.sessionBranchLandBatchResult ||
          typeStr == HubMessageType.sessionBranchPeekResult) {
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
    final mgr = getSessionManager();
    mgr.addListener(_onLocalInventorySourceChanged);
    mgr.addMetadataListener(_onLocalInventorySourceChanged);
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
          opName == 'affinities_replace' ||
          opName == 'queue_replace' ||
          opName == 'entry_finalize' ||
          opName == 'mainline_reset' ||
          opName == 'mainline_undo_reset' ||
          opName == 'side_branches_replace') {
        return true;
      }
      if (opName == 'entry_append') {
        final entry = raw['entry'];
        if (entry is Map) {
          final entryType = entry['type'] as String?;
          if (entryType == 'user_prompt' ||
              entryType == 'provider_handoff' ||
              entryType == 'local_shell') {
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
    final totalSessions = mgr.sessions.length;
    final cappedSessions = _serializeLocalSessions(
      maxCount: defaultInventorySessionLimit,
    );
    _agentsDirty = false;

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
          'sessions': cappedSessions,
          'totalSessionCount': totalSessions,
          'hasMoreSessions': cappedSessions.length < totalSessions,
        },
      ),
    );

    // Re-announce any still-pending local approvals so the Hub immediately
    // restores arbitration entries and `pendingApprovalCount` after a reconnect
    // or Hub restart.
    if (_hasEngine) {
      for (final rawAppr in acpdEngineBridge!.activeApprovalPayloads) {
        final aid = (rawAppr['approvalId'] as String?)?.trim() ?? '';
        final sid = (rawAppr['sessionId'] as String?)?.trim() ?? '';
        if (aid.isEmpty || sid.isEmpty) continue;
        _rustPendingApprovals[aid] = sid;
        final rewritten = Map<String, Object?>.of(rawAppr);
        if (localNodeId.isNotEmpty) {
          rewritten['nodeId'] = localNodeId;
        }
        sendEnvelope(
          HubEnvelope(
            type: HubMessageType.approvalRequested,
            nodeId: localNodeId.isNotEmpty ? localNodeId : null,
            payload: rewritten,
          ),
        );
      }
    }
  }

  void _onAgentsChanged() {
    _agentsDirty = true;
    _onLocalInventorySourceChanged();
  }

  void _onLocalInventorySourceChanged() {
    if (_disposed || !isConnected() || !isRegisteredAsNode()) return;
    _inventoryDebounce?.cancel();
    _inventoryDebounce = Timer(const Duration(milliseconds: 150), () {
      _inventoryDebounce = null;
      sendNodeInventory();
    });
  }

  void sendNodeInventory({bool includeAgents = false}) {
    if (!isConnected() || !isRegisteredAsNode()) return;
    final localNodeId = getLocalNodeId();
    final mgr = getSessionManager();
    _pruneClosedRelayedSessions(mgr);
    final totalSessions = mgr.sessions.length;
    final cappedSessions = _serializeLocalSessions(
      maxCount: defaultInventorySessionLimit,
    );
    final emitAgents = includeAgents || _agentsDirty;
    if (emitAgents) {
      _agentsDirty = false;
    }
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
          'sessions': cappedSessions,
          'totalSessionCount': totalSessions,
          'hasMoreSessions': cappedSessions.length < totalSessions,
          if (emitAgents) 'agents': _serializeLocalAgents(),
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
      final rawTitle = (env.payload['title'] as String?)?.trim();
      final title =
          (rawTitle != null && !SessionSnapshot.isPlaceholderTitle(rawTitle))
          ? rawTitle
          : null;
      final modelId = (env.payload['modelId'] as String?)?.trim();
      final thoughtLevel = (env.payload['thoughtLevel'] as String?)?.trim();
      final modeId = (env.payload['modeId'] as String?)?.trim();
      final rawInitialPrompt = (env.payload['initialPrompt'] as String?)?.trim();
      final initialPrompt =
          (rawInitialPrompt != null && rawInitialPrompt.isNotEmpty)
          ? rawInitialPrompt
          : null;
      final rawReasoningEffort =
          (env.payload['reasoningEffort'] as String?)?.trim();
      final reasoningEffort =
          (rawReasoningEffort != null && rawReasoningEffort.isNotEmpty)
          ? rawReasoningEffort
          : null;
      final select = env.payload['select'] == true;

      SessionController? createdController;
      var dispatched = false;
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
          modelId: (modelId != null && modelId.isNotEmpty) ? modelId : null,
          thoughtLevel: (thoughtLevel != null && thoughtLevel.isNotEmpty)
              ? thoughtLevel
              : null,
          modeId: (modeId != null && modeId.isNotEmpty) ? modeId : null,
          initialPrompt: initialPrompt,
          reasoningEffort: reasoningEffort,
          select: select,
        );
        if (resp.statusCode >= 400) {
          final errMsg =
              (resp.body['error'] as String?) ?? 'Failed to create session';
          _sendError(corr, 'session_create_failed', errMsg);
          return;
        }
        dispatched = resp.body['dispatched'] == true;
        final createdId =
            (resp.body['sessionId'] as String?) ??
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
        final effectiveThought =
            reasoningEffort ??
            ((thoughtLevel != null && thoughtLevel.isNotEmpty)
                ? thoughtLevel
                : null);
        createdController = getSessionManager().createSession(
          profile: profile,
          workspacePath: workspacePath ?? '',
          preferredModelId: (modelId != null && modelId.isNotEmpty)
              ? modelId
              : settingsService.settings.preferredModelForAgent(profile.id),
          preferredThoughtLevel:
              effectiveThought ??
              settingsService.settings.preferredThoughtLevelForAgent(
                profile.id,
              ),
          preferredModeId: (modeId != null && modeId.isNotEmpty)
              ? modeId
              : settingsService.settings.preferredModeForAgent(profile.id),
          initialTitle: (title != null && title.isNotEmpty) ? title : null,
          select: select,
        );
        if (effectiveThought != null) {
          final thoughtOpt = createdController.state.thoughtLevelConfigOption;
          final resolvedThought = AgentAdapter.resolvePreferredThoughtLevel(
            thoughtOpt,
            effectiveThought,
          );
          if (thoughtOpt != null &&
              resolvedThought != null &&
              thoughtOpt.currentValue != resolvedThought) {
            await createdController.selectThoughtLevel(resolvedThought);
          }
        }
        if (initialPrompt != null) {
          unawaited(createdController.sendPrompt(initialPrompt));
          await Future<void>.delayed(Duration.zero);
          dispatched = true;
        }
      }

      if (createdController == null) {
        _sendError(
          corr,
          'session_create_failed',
          'Created session could not be resolved.',
        );
        return;
      }

      if (dispatched && createdController.isRustEngineBacked && _hasEngine) {
        _rustRelayedSessions.add(createdController.state.id);
      }

      final serialized = _serializeSession(
        createdController,
        activeSessionId: getSessionManager().activeSessionId,
      );
      sendNodeInventory();
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'detail': 'session_created',
        'sessionId': createdController.state.id,
        'dispatched': dispatched,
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
      _rustRelayedSessions.add(sessionId);
      _forwardRemoteToRust(env);
      sendNodeInventory();
    } catch (err) {
      _sendError(corr, 'config_update_failed', err.toString());
    }
  }

  Future<void> handleSessionCompact(HubEnvelope env) async {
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
      _rustRelayedSessions.add(sessionId);
      _forwardRemoteToRust(env);
    } catch (err) {
      _sendError(corr, 'compaction_failed', err.toString());
    }
  }

  Future<void> handleSessionUpdate(HubEnvelope env) async {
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
      _rustRelayedSessions.add(sessionId);
      _forwardRemoteToRust(env);
      sendNodeInventory();
    } catch (err) {
      _sendError(corr, 'session_update_failed', err.toString());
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

  /// Forwards `node.file.transfer.{init,chunk,commit,abort}` directly to the
  /// embedded Rust `acpd-core` engine so Desktop Host shares the canonical
  /// chunked staging, SHA-256 verification, and cleanup logic with `acpd-daemon`.
  void handleNodeFileTransfer(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    if (!_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
      );
      return;
    }
    try {
      _forwardRemoteToRust(env);
    } catch (err) {
      _sendError(corr, 'file_transfer_failed', err.toString());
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
    'polyglot_branch_fanout',
    'polyglot_branch_return',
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
      final enrichedBody = resp.isSuccess
          ? enrichSessionToolNodeIdentityBody(
              toolName: toolName,
              body: resp.body,
              nodeId: getLocalNodeId(),
              nodeName: getLocalDeviceName(),
            )
          : null;
      if (resp.isSuccess && _kInventoryMutatingMcpTools.contains(toolName)) {
        sendNodeInventory();
      }
      _sendAck(corr, <String, Object?>{
        'ok': resp.isSuccess,
        'statusCode': resp.statusCode,
        'body': enrichedBody ?? resp.body,
      });
    } catch (err) {
      _sendError(corr, 'mcp_call_failed', err.toString());
    }
  }

  Future<void> handleNodeSessionsList(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    try {
      final rawLimit = env.payload['limit'];
      final rawOffset = env.payload['offset'];
      final limit = rawLimit is num
          ? rawLimit.toInt().clamp(1, 200)
          : defaultInventorySessionLimit;
      final offset = rawOffset is num ? rawOffset.toInt().clamp(0, 1000000) : 0;
      final projectFilter = (env.payload['projectId'] as String?)?.trim();
      final query = (env.payload['query'] as String?)?.trim() ?? '';

      final mgr = getSessionManager();
      final activeId = mgr.activeSessionId;
      final ordered = _orderedSessionsForInventory(mgr);

      Set<String>? ftsMatchedIds;
      if (query.isNotEmpty && mgr.database != null) {
        final hits = mgr.database!.searchTranscripts(query, limit: 100);
        ftsMatchedIds = hits.map((h) => h.sessionId).toSet();
      }
      final qLower = query.toLowerCase();

      final filtered = <SessionController>[];
      for (final controller in ordered) {
        final st = controller.state;
        if (projectFilter != null && projectFilter.isNotEmpty) {
          final ownerProject = st.hasWorkspace
              ? workspaceService.resolveProjectForWorkspace(st.workspacePath)
              : null;
          if (ownerProject?.id != projectFilter) continue;
        }
        if (qLower.isNotEmpty) {
          final matchesMeta =
              st.displayTitle.toLowerCase().contains(qLower) ||
              st.agentProfileId.toLowerCase().contains(qLower) ||
              st.workspacePath.toLowerCase().contains(qLower);
          final matchesFts =
              ftsMatchedIds != null && ftsMatchedIds.contains(st.id);
          if (!matchesMeta && !matchesFts) continue;
        }
        filtered.add(controller);
      }

      final total = filtered.length;
      final safeStart = offset > total ? total : offset;
      final safeEnd = (safeStart + limit) > total ? total : (safeStart + limit);
      final page = filtered
          .sublist(safeStart, safeEnd)
          .map((c) => _serializeSession(c, activeSessionId: activeId))
          .toList(growable: false);

      _sendAck(corr, <String, Object?>{
        'ok': true,
        'sessions': page,
        'totalCount': total,
        'limit': limit,
        'offset': safeStart,
        'hasMore': safeEnd < total,
        'nextOffset': safeEnd,
      });
    } catch (err) {
      _sendError(corr, 'sessions_list_failed', err.toString());
    }
  }

  Future<void> handleSessionEntriesPage(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    try {
      final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
      if (sessionId.isEmpty) {
        _sendError(
          corr,
          'invalid_payload',
          'session.entries.page requires sessionId.',
        );
        return;
      }
      final controller = getSessionManager().sessionById(sessionId);
      if (controller == null) {
        _sendError(corr, 'session_not_found', 'Session "$sessionId" not found.');
        return;
      }

      final rawLimit = env.payload['limit'];
      final limit = rawLimit is num
          ? rawLimit.toInt().clamp(1, maxSnapshotTailLimit)
          : 50;
      final rawBefore = env.payload['beforeSeq'];
      final beforeSeq = rawBefore is num ? rawBefore.toInt() : null;

      final st = controller.state;
      final db = controller.database;
      final List<Map<String, Object?>> serialized;
      final int totalEntryCount;
      final bool hasMoreBefore;
      final int? oldestSeq;

      if (!st.entriesLoaded && db != null) {
        // Indexed SQLite reverse-cursor read without loading entire session into RAM.
        final page = db.loadSessionEntriesPage(
          sessionId,
          limit: limit,
          beforeSeq: beforeSeq,
        );
        serialized = <Map<String, Object?>>[
          for (var i = 0; i < page.entries.length; i++)
            _capWireEntry(
              <String, Object?>{
                ...HubSessionMapper.entryToJson(page.entries[i]),
                'index': page.seqs[i],
              },
            ),
        ];
        totalEntryCount = page.totalEntryCount;
        hasMoreBefore = page.hasMoreBefore;
        oldestSeq = page.oldestSeq;
      } else {
        if (!st.entriesLoaded) {
          controller.ensureEntriesLoaded();
        }
        final all = controller.state.entries;
        totalEntryCount = all.length;
        final end = beforeSeq == null
            ? totalEntryCount
            : beforeSeq.clamp(0, totalEntryCount);
        final start = (end - limit).clamp(0, end);
        serialized = <Map<String, Object?>>[
          for (var i = start; i < end; i++)
            _capWireEntry(
              <String, Object?>{
                ...HubSessionMapper.entryToJson(all[i]),
                'index': i,
              },
            ),
        ];
        hasMoreBefore = start > 0;
        oldestSeq = start < end ? start : null;
      }

      _sendAck(corr, <String, Object?>{
        'ok': true,
        'sessionId': sessionId,
        'entries': serialized,
        'totalEntryCount': totalEntryCount,
        'hasMoreBefore': hasMoreBefore,
        'oldestSeq': oldestSeq,
        'limit': limit,
      });
    } catch (err) {
      _sendError(corr, 'entries_page_failed', err.toString());
    }
  }

  Future<void> handleSessionSubscribe(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) {
      _sendError(
        corr,
        'invalid_payload',
        'session.subscribe requires sessionId.',
      );
      return;
    }
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session "$sessionId" not found.');
      return;
    }

    final rawTailLimit = env.payload['tailLimit'];
    final tailLimit = rawTailLimit is num
        ? rawTailLimit.toInt().clamp(1, maxSnapshotTailLimit)
        : defaultSnapshotTailLimit;
    _requestedTailLimits[sessionId] = tailLimit;

    final hasFromSeq = env.payload['fromSeq'] is num;
    final st = controller.state;

    // Fast SQLite tail-snapshot path for cold-restored idle sessions:
    // avoids full-history SQLite deserialization and 20s FFI hydration simply
    // to view an archived conversation on Web.
    if (!controller.isConnectedLocally &&
        !hasFromSeq &&
        st.isColdRestored &&
        st.status == SessionStatus.idle &&
        controller.database != null) {
      try {
        _rustRelayedSessions.add(sessionId);
        final page = controller.database!.loadSessionEntriesPage(
          sessionId,
          limit: tailLimit,
        );
        final serializedEntries = <Map<String, Object?>>[
          for (var i = 0; i < page.entries.length; i++)
            _capWireEntry(
              <String, Object?>{
                ...HubSessionMapper.entryToJson(page.entries[i]),
                'index': page.seqs[i],
              },
            ),
        ];
        final localNodeId = getLocalNodeId();
        final activeId = getSessionManager().activeSessionId;
        sendEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: localNodeId.isNotEmpty ? localNodeId : null,
            correlationId: corr,
            payload: <String, Object?>{
              'header': _serializeSession(controller, activeSessionId: activeId),
              'seq': controller.lastRustSeq,
              'entries': serializedEntries,
              'totalEntryCount': page.totalEntryCount,
              'hasMoreBefore': page.hasMoreBefore,
              if (page.oldestSeq != null) 'oldestSeq': page.oldestSeq,
              'plan': st.plan.map((p) => p.toJson()).toList(growable: false),
              'usage': <String, Object?>{
                'contextUsed': st.usage.contextUsed,
                'contextSize': st.usage.contextSize,
              },
              'configOptions': st.configOptions
                  .map((c) => c.toJson())
                  .toList(growable: false),
              'availableCommands': st.availableCommands
                  .map((c) => c.toJson())
                  .toList(growable: false),
              'sideBranches': st.sideBranches
                  .map((b) => b.toJson())
                  .toList(growable: false),
              'branchHandles': st.branchHandles
                  .map((h) => h.toJson())
                  .toList(growable: false),
              'pendingApprovals': const <Object?>[],
            },
          ),
        );
        return;
      } catch (err) {
        _sendError(corr, 'subscribe_failed', err.toString());
        return;
      }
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
      await _prepareSessionForRustRpc(controller);
      _forwardRemoteToRust(env);
    } catch (err) {
      _sendError(corr, 'subscribe_failed', err.toString());
    }
  }

  void handleSessionUnsubscribe(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    _requestedTailLimits.remove(sessionId);
    if (_rustRelayedSessions.remove(sessionId) && _hasEngine) {
      acpdEngineBridge!.forwardHubEnvelope(env);
    }
  }

  Future<void> handlePromptSend(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final prompt = (env.payload['prompt'] as String?) ?? '';
    final rawAttachments = env.payload['attachments'];
    final hasAttachments = rawAttachments is List && rawAttachments.isNotEmpty;
    final workflowMode =
        (env.payload['workflowModeName'] as String?)?.trim() ?? '';
    final forceInterrupt = env.payload['forceInterrupt'] == true;
    if (sessionId.isEmpty ||
        (prompt.trim().isEmpty &&
            !hasAttachments &&
            workflowMode.isEmpty &&
            !forceInterrupt)) {
      return;
    }
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session "$sessionId" not found.');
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
      await _prepareSessionForRustRpc(controller);

      // Persist remote inline base64 images into local `clipboard_cache` so
      // Desktop transcript cards and Web `node.file.read` lightboxes resolve
      // to a real host file path while keeping `PromptAttachmentSummary` small.
      var effectiveEnv = await _persistRemoteImageAttachments(env);

      // Expand Desktop-local `/skill` invocations via SkillCompatibilityBridge
      // before forwarding to Rust `acpd-core` (which stays filesystem-skill-free).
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
          final updatedPayload = Map<String, Object?>.of(effectiveEnv.payload);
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
    } catch (err) {
      _sendError(corr, 'prompt_failed', err.toString());
    }
  }

  /// Handles all 13 ADR 0007 incoming branch & mainline RPC envelopes from
  /// remote Hub clients (`session.mainline.*`, `session.branch.*`), ensuring
  /// host session hydration, target provider registration, and host-owned
  /// branch-safe MCP/env overrides before forwarding to embedded `acpd-core`.
  Future<void> handleSessionBranchOrMainlineRpc(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) {
      _sendError(
        corr,
        'invalid_payload',
        '${env.type} requires sessionId.',
      );
      return;
    }
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session "$sessionId" not found.');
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
      await _prepareSessionForRustRpc(controller);

      var effectiveEnv = env;
      if (env.type == HubMessageType.sessionBranchBroadcast) {
        effectiveEnv = await _persistRemoteImageAttachments(effectiveEnv);
      }

      if (env.type == HubMessageType.sessionBranchBroadcast ||
          env.type == HubMessageType.sessionBranchFork ||
          env.type == HubMessageType.sessionBranchSend) {
        final targetIds = <String>{};
        var allReadOnly = true;
        if (env.type == HubMessageType.sessionBranchBroadcast) {
          final rawTargets = effectiveEnv.payload['targets'];
          if (rawTargets is List) {
            for (final raw in rawTargets) {
              if (raw is Map) {
                final aid = (raw['agentProfileId'] as String?)?.trim() ?? '';
                if (aid.isNotEmpty) targetIds.add(aid);
                final wt = (raw['worktreePath'] as String?)?.trim() ?? '';
                if (wt.isNotEmpty && raw['bypassPermissions'] == true) {
                  allReadOnly = false;
                }
              }
            }
          }
        } else if (env.type == HubMessageType.sessionBranchFork) {
          final aid =
              (effectiveEnv.payload['agentProfileId'] as String?)?.trim() ?? '';
          if (aid.isNotEmpty) targetIds.add(aid);
          final wt =
              (effectiveEnv.payload['worktreePath'] as String?)?.trim() ?? '';
          if (wt.isNotEmpty && effectiveEnv.payload['bypassPermissions'] == true) {
            allReadOnly = false;
          }
        } else if (env.type == HubMessageType.sessionBranchSend) {
          final bid =
              (effectiveEnv.payload['branchId'] as String?)?.trim() ?? '';
          final existing = controller.state.sideBranches
              .where((b) => b.branchId == bid)
              .firstOrNull;
          if (existing != null) {
            targetIds.add(existing.agentProfileId);
            final wt = existing.worktreePath?.trim() ?? '';
            if (wt.isNotEmpty &&
                effectiveEnv.payload['bypassPermissions'] == true) {
              allReadOnly = false;
            }
          }
        }

        for (final aid in targetIds) {
          final profile =
              agentRegistry.adapterById(aid)?.profile ??
              switch (aid) {
                'agy' => AgentPresets.agy(),
                'codex' => AgentPresets.codex(),
                'grok' => AgentPresets.grok(),
                _ => null,
              };
          if (profile != null) {
            await acpdEngineBridge!.ensureProviderProfile(
              profile,
              executableOverride: settingsService.settings
                  .executableOverrideFor(aid),
            );
          }
        }

        final runtime = await controller.collectBranchRuntimeOverrides(
          readOnly: allReadOnly,
        );
        final updatedPayload = Map<String, Object?>.of(effectiveEnv.payload);
        updatedPayload['mcpServers'] = runtime.mcpServers;
        updatedPayload.remove('systemPrompt');
        if (runtime.envOverrides.isNotEmpty) {
          updatedPayload['envOverrides'] = runtime.envOverrides;
        } else {
          updatedPayload.remove('envOverrides');
        }
        effectiveEnv = HubEnvelope(
          id: effectiveEnv.id,
          type: effectiveEnv.type,
          nodeId: effectiveEnv.nodeId,
          correlationId: effectiveEnv.correlationId,
          payload: updatedPayload,
        );
      }

      _forwardRemoteToRust(effectiveEnv);
      if (env.type != HubMessageType.sessionBranchPeek) {
        _onLocalInventorySourceChanged();
      }
    } catch (err) {
      _sendError(corr, 'branch_rpc_failed', err.toString());
    }
  }

  static Future<HubEnvelope> persistRemoteImageAttachments(
    HubEnvelope env, {
    Directory? cacheDirectory,
  }) async {
    final rawAttachments = env.payload['attachments'];
    if (rawAttachments is! List || rawAttachments.isEmpty) return env;
    var mutated = false;
    final updatedAttachments = <Object?>[];
    for (var i = 0; i < rawAttachments.length; i++) {
      final item = rawAttachments[i];
      if (item is! Map) {
        updatedAttachments.add(item);
        continue;
      }
      final kind = (item['kind'] as String?)?.trim().toLowerCase() ?? '';
      final existingPath = (item['path'] as String?)?.trim() ?? '';
      final rawBase64 = (item['bytesBase64'] as String?)?.trim() ?? '';
      if (kind != 'image' || existingPath.isNotEmpty || rawBase64.isEmpty) {
        updatedAttachments.add(item);
        continue;
      }
      final mimeType = item['mimeType'] as String?;
      final savedPath = await ClipboardImageReader.persistBase64Image(
        rawBase64,
        mimeType: mimeType,
        cacheDirectory: cacheDirectory,
        suffixIndex: i,
      );
      if (savedPath == null || savedPath.isEmpty) {
        updatedAttachments.add(item);
        continue;
      }
      final copy = Map<String, Object?>.from(item);
      copy['path'] = savedPath;
      updatedAttachments.add(copy);
      mutated = true;
    }
    if (!mutated) return env;
    final updatedPayload = Map<String, Object?>.of(env.payload);
    updatedPayload['attachments'] = updatedAttachments;
    return HubEnvelope(
      id: env.id,
      type: env.type,
      nodeId: env.nodeId,
      correlationId: env.correlationId,
      payload: updatedPayload,
    );
  }

  Future<HubEnvelope> _persistRemoteImageAttachments(HubEnvelope env) =>
      persistRemoteImageAttachments(env);

  void handlePromptCancel(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final controller = getSessionManager().sessionById(sessionId);
    if (controller != null && controller.isRustEngineBacked && _hasEngine) {
      _forwardRemoteToRust(env);
    }
  }

  Future<void> handlePromptQueueControl(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final action = (env.payload['action'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty || action.isEmpty) {
      _sendError(
        corr,
        'invalid_payload',
        'prompt.queue.control requires sessionId and action.',
      );
      return;
    }
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session "$sessionId" not found.');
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
      await _prepareSessionForRustRpc(controller);
      _forwardRemoteToRust(env);
    } catch (err) {
      _sendError(corr, 'queue_control_failed', err.toString());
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
    _requestedTailLimits.clear();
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

  List<SessionController> _orderedSessionsForInventory(SessionManager mgr) {
    final activeId = mgr.activeSessionId;
    final list = List<SessionController>.of(mgr.sessions);
    list.sort((a, b) {
      final sa = a.state;
      final sb = b.state;
      int priority(SessionSnapshot s) {
        if (s.id == activeId) return 0;
        if (s.pendingPermission != null || s.pendingQuestion != null) return 1;
        if (s.status == SessionStatus.running ||
            s.status == SessionStatus.connecting) {
          return 2;
        }
        if (s.pinned) return 3;
        return 4;
      }

      final pa = priority(sa);
      final pb = priority(sb);
      if (pa != pb) return pa.compareTo(pb);
      final ta =
          sa.updatedAt?.millisecondsSinceEpoch ??
          sa.createdAt?.millisecondsSinceEpoch ??
          0;
      final tb =
          sb.updatedAt?.millisecondsSinceEpoch ??
          sb.createdAt?.millisecondsSinceEpoch ??
          0;
      return tb.compareTo(ta);
    });
    return list;
  }

  List<Map<String, Object?>> _serializeLocalSessions({int? maxCount}) {
    final mgr = getSessionManager();
    final activeId = mgr.activeSessionId;
    final ordered = _orderedSessionsForInventory(mgr);
    final slice = (maxCount != null && ordered.length > maxCount)
        ? ordered.sublist(0, maxCount)
        : ordered;
    return slice
        .map((c) => _serializeSession(c, activeSessionId: activeId))
        .toList(growable: false);
  }

  /// Bounds relayed `session.snapshot` entries to [tailLimit] and caps giant
  /// tool/shell text fields so a single large session never exceeds WebSocket
  /// frame limits or stalls remote clients.
  static void _applySnapshotWireBudget(
    Map<String, Object?> snapshotPayload, {
    required int tailLimit,
  }) {
    final rawEntries = snapshotPayload['entries'];
    if (rawEntries is! List) return;
    final total = rawEntries.length;
    final safeLimit = tailLimit.clamp(1, maxSnapshotTailLimit);
    final start = total > safeLimit ? total - safeLimit : 0;
    final sliced = <Map<String, Object?>>[];
    for (var i = start; i < total; i++) {
      final item = rawEntries[i];
      if (item is Map) {
        final copy = item.map((k, v) => MapEntry(k.toString(), v));
        copy.putIfAbsent('index', () => i);
        sliced.add(_capWireEntry(copy));
      }
    }
    snapshotPayload['entries'] = sliced;
    snapshotPayload['totalEntryCount'] = total;
    snapshotPayload['hasMoreBefore'] = start > 0;
    if (sliced.isNotEmpty) {
      snapshotPayload['oldestSeq'] = start;
    }
  }

  static Map<String, Object?> _capWireEntry(Map<String, Object?> entry) {
    Map<String, Object?>? mutated;
    Map<String, Object?> ensureCopy() =>
        mutated ??= Map<String, Object?>.of(entry);

    void capStringField(String key, {String? truncatedFlagKey}) {
      final val = entry[key];
      if (val is String && val.length > maxSnapshotEntryFieldChars) {
        final copy = ensureCopy();
        copy[key] =
            '${val.substring(0, maxSnapshotEntryFieldChars)}\n… [truncated ${val.length - maxSnapshotEntryFieldChars} chars for relay]';
        if (truncatedFlagKey != null) {
          copy[truncatedFlagKey] = true;
        }
      }
    }

    capStringField('output', truncatedFlagKey: 'outputTruncated');
    capStringField('stdout', truncatedFlagKey: 'truncated');
    capStringField('stderr', truncatedFlagKey: 'truncated');

    final rawOutput = entry['rawOutput'];
    if (rawOutput is String && rawOutput.length > maxSnapshotEntryFieldChars) {
      final copy = ensureCopy();
      copy['rawOutput'] =
          '${rawOutput.substring(0, maxSnapshotEntryFieldChars)}\n… [truncated]';
      copy['outputTruncated'] = true;
    }

    return capWireEntryToolRawInput(mutated ?? entry, _capWireEntry);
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
      if (st.title != null && st.isTitleCustom) 'customTitle': st.title,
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
      'mainlineEpoch': st.mainlineEpoch,
      'activeBranchCount': st.sideBranches
          .where((b) => b.status == SideBranchStatus.active)
          .length,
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
          final cached = agentRegistry.capabilitiesFor(adapter.profile.id);
          final tierLabel = agentRegistry.tierLabelFor(adapter.profile.id);
          final configOptions = cached?.configOptions ?? const <ConfigOption>[];
          final commands = cached?.commands ?? const <AvailableCommand>[];
          final thoughtByModel =
              cached?.thoughtLevelByModel ?? const <String, ConfigOption?>{};
          final modelConfigOptions = <String, List<Map<String, Object?>>>{
            for (final entry in thoughtByModel.entries)
              entry.key: entry.value != null
                  ? <Map<String, Object?>>[entry.value!.toJson()]
                  : const <Map<String, Object?>>[],
          };
          return <String, Object?>{
            'id': adapter.profile.id,
            'name': adapter.profile.name,
            'providerKind': adapter.profile.providerKind.wireValue,
            'isBuiltIn': adapter.profile.isBuiltIn,
            'installed': detection?.installed ?? false,
            if (detection?.version != null) 'version': detection!.version,
            'authStatus': detection?.authStatus.name ?? 'unknown',
            if (tierLabel != null && tierLabel.isNotEmpty)
              'tierLabel': tierLabel,
            if (configOptions.isNotEmpty)
              'configOptions': [
                for (final opt in configOptions) opt.toJson(),
              ],
            if (commands.isNotEmpty)
              'availableCommands': [
                for (final cmd in commands) cmd.toJson(),
              ],
            if (modelConfigOptions.isNotEmpty)
              'modelConfigOptions': modelConfigOptions,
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
    agentRegistry.removeListener(_onAgentsChanged);
    if (_sessionManagerAttached) {
      final mgr = getSessionManager();
      mgr.removeListener(_onLocalInventorySourceChanged);
      mgr.removeMetadataListener(_onLocalInventorySourceChanged);
    }
  }
}
