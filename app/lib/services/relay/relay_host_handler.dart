import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:polyglot_core/polyglot_core.dart'
    show
        CrossSessionWakeupGate,
        McpCallContext,
        McpHostExtension,
        PolyglotMcpRouter;

import '../../agents/agent_adapter.dart';
import '../../agents/agent_profile.dart';
import '../../agents/agent_registry.dart';
import '../../infra/acpd_ffi_service.dart';
import '../../infra/clipboard_image.dart';
import '../../infra/desktop_window.dart';
import '../../infra/file_preview_loader.dart';
import '../../infra/host_memory_governance.dart';
import '../../infra/hub_protocol.dart';
import '../../infra/polyglot_local_api_server.dart';
import '../../session/session_controller.dart';
import '../../session/session_manager.dart';
import '../../session/slash_command_catalog.dart';
import '../../session/transcript_models.dart';
import '../acpd_engine_bridge.dart';
import '../app_settings.dart';
import '../local_api_service.dart';
import '../shell_assistant_service.dart';
import '../skills_registry.dart';
import '../workspace_service.dart';
import 'host_peer_router.dart';
import 'relay_file_stream_uploader.dart';
import 'relay_host_catalog_bridge.dart';
import 'relay_host_serialization.dart';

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
    void Function(HubEnvelope envelope)? sendEnvelope,
    HostPeerRouter? peerRouter,
    this.getLocalPeerPublicKey,
    this.getLocalDirectHints,
    String? localEngineNodeId,
    this.onLog,
    this.uploadNodeFileStream,
    this.localApiService,
    this.mcpRouter,
    this.knowledgeMcpHandler,
    this.shellAssistant,
    this.skillsRegistry,
    this.acpdEngineBridge,
    CrossSessionWakeupGate? wakeupGate,
  }) : assert(
         sendEnvelope != null || peerRouter != null,
         'RelayHostHandler requires either sendEnvelope or peerRouter.',
       ),
       _legacySendEnvelope = sendEnvelope,
       _peerRouter = peerRouter ?? HostPeerRouter(onLog: onLog),
       _ownsPeerRouter = peerRouter == null,
       wakeupGate =
           wakeupGate ?? localApiService?.wakeupGate ?? CrossSessionWakeupGate(),
       localEngineNodeId =
           (localEngineNodeId ??
                   acpdEngineBridge?.localEngineNodeId ??
                   kDesktopLocalEngineNodeId)
               .trim() {
    if (_ownsPeerRouter && _legacySendEnvelope != null) {
      _attachOwnedRelayLink();
    }
    _peerRouter.onInboundEnvelope ??= (linkId, env) {
      dispatchHostEnvelope(env, linkId: linkId);
    };
    final existingDetach = _peerRouter.onLinkDetached;
    _peerRouter.onLinkDetached = (result) {
      _handlePeerLinkDetached(result);
      existingDetach?.call(result);
    };
    _catalogBridge = RelayHostCatalogBridge(
      getSessionManager: getSessionManager,
      getLocalIdentity: () => localIdentity,
      serializeSessionHeader: (c) => RelayHostSerialization.serializeSession(
        c,
        activeSessionId: getSessionManager().activeSessionId,
        localNodeId: getLocalNodeId(),
        workspaceService: workspaceService,
      ),
      sendEnvelope: _routeOutboundEnvelope,
      sendRoutedEnvelope: _routeOutboundEnvelope,
      getActiveApprovalPayloads: () =>
          acpdEngineBridge?.activeApprovalPayloads ??
          const <Map<String, Object?>>[],
      isConnected: () => !_disposed && _hasAnyActiveLink,
    );
    workspaceService.addListener(_onLocalInventorySourceChanged);
    agentRegistry.addListener(_onAgentsChanged);
    if (acpdEngineBridge != null && acpdEngineBridge!.isAvailable) {
      _rustEventSub = acpdEngineBridge!.rawEvents.listen(_handleRustEngineEvent);
    }
  }

  static const int hardMaxRemoteFileReadBytes = 8 * 1024 * 1024;
  static const int defaultInventorySessionLimit = 50;
  static const int defaultSnapshotTailLimit = kDefaultCatalogPageMaxEntries;
  static const int maxSnapshotTailLimit = kHardCatalogPageMaxEntries;
  /// Envelope-inclusive wire page budget (`ADR 0007 §2.3`: `256 KiB`).
  static const int maxWirePageBytes = kMaxWirePageBytes;
  static const int maxTrackedCorrelationIds = 512;
  static const int maxRelayedSessions = 256;

  final SettingsService settingsService;
  final WorkspaceService workspaceService;
  final AgentRegistry agentRegistry;
  final SessionManager Function() getSessionManager;
  final PolyglotLocalApiService? localApiService;
  final PolyglotMcpRouter? mcpRouter;
  final McpHostExtension? knowledgeMcpHandler;
  final ShellAssistantService? shellAssistant;
  final SkillsRegistry? skillsRegistry;
  final AcpdEngineBridge? acpdEngineBridge;
  final CrossSessionWakeupGate wakeupGate;
  final String appVersion;
  final bool Function() isConnected;
  final bool Function() isRegisteredAsNode;
  final String Function() getLocalNodeId;
  final String Function() getLocalDeviceName;
  final String localEngineNodeId;
  final void Function(String message)? onLog;
  final void Function(HubEnvelope envelope)? _legacySendEnvelope;
  final HostPeerRouter _peerRouter;
  final bool _ownsPeerRouter;
  final String? Function()? getLocalPeerPublicKey;
  final PeerDirectHints? Function()? getLocalDirectHints;
  final NodeFileStreamUploader? uploadNodeFileStream;

  /// Multi-connection peer router owned or injected for this host handler.
  HostPeerRouter get peerRouter => _peerRouter;

  /// Backward-compatible outbound send hook routed through [peerRouter].
  void sendEnvelope(HubEnvelope envelope) => _routeOutboundEnvelope(envelope);

  bool get _hasAnyActiveLink =>
      _peerRouter.hasActiveLinks || (_ownsPeerRouter && isConnected());

  bool get _canPublishHostEvents =>
      isRegisteredAsNode() || _peerRouter.hasActiveDirectLinks;

  void _attachOwnedRelayLink() {
    final legacySend = _legacySendEnvelope;
    if (legacySend == null) return;
    _peerRouter.attachLink(
      CallbackHubFrameChannel(
        channelId: HostPeerRouter.relayHubLinkId,
        kind: HubTransportKind.relayWs,
        sendEnvelope: legacySend,
        isOpen: () => !_disposed && isConnected(),
      ),
      linkId: HostPeerRouter.relayHubLinkId,
      listenIncoming: false,
    );
  }

  void _routeOutboundEnvelope(HubEnvelope envelope, {String? targetLinkId}) {
    if (_disposed) return;
    if (_ownsPeerRouter &&
        _legacySendEnvelope != null &&
        isConnected() &&
        !_peerRouter.isLinkActive(HostPeerRouter.relayHubLinkId)) {
      _attachOwnedRelayLink();
    }
    _peerRouter.routeOutbound(envelope, targetLinkId: targetLinkId);
  }

  LocalNodeIdentity get localIdentity => LocalNodeIdentity(
    localEngineNodeId: localEngineNodeId,
    pairedDeviceId: getLocalNodeId(),
  );

  bool _sessionManagerAttached = false;
  bool _agentsDirty = false;
  bool _disposed = false;
  Timer? _inventoryDebounce;
  final BoundedSet<String> _rustRelayedSessions = BoundedSet<String>(maxEntries: maxRelayedSessions);
  final BoundedMap<String, int> _requestedTailLimits = BoundedMap<String, int>(maxEntries: maxRelayedSessions);
  final BoundedMap<String, String> _rustPendingApprovals = BoundedMap<String, String>(maxEntries: maxRelayedSessions);
  final BoundedSet<String> _forwardedCorrelationIds = BoundedSet<String>(maxEntries: maxTrackedCorrelationIds);
  final Set<String> _resyncInFlightSessions = <String>{};
  late final RelayHostCatalogBridge _catalogBridge;
  StreamSubscription<Map<String, Object?>>? _rustEventSub;
  PolyglotMcpRouter? _fallbackMcpRouter;

  PolyglotMcpRouter? _resolveMcpRouter() {
    if (mcpRouter != null) return mcpRouter;
    final api = localApiService;
    if (api == null) return null;
    return _fallbackMcpRouter ??= PolyglotMcpRouter(
      delegate: api,
      extensions: <McpHostExtension>[
        DesktopUiModeMcpExtension(delegate: api),
        ?knowledgeMcpHandler,
      ],
      maxDelegationDepth: AppSettings.maxCrossSessionMaxDepth,
    );
  }

  RelayHostCatalogBridge get catalogBridge => _catalogBridge;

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
    ..._peerRouter.collectMemoryBudgets(),
  ];

  void _recordInbound(String linkId, HubEnvelope env) {
    if (_ownsPeerRouter &&
        isConnected() &&
        !_peerRouter.isLinkActive(HostPeerRouter.relayHubLinkId)) {
      _attachOwnedRelayLink();
    }
    _peerRouter.recordInboundRequest(linkId, env);
  }

  void _forwardRemoteToRust(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) {
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    if (corr.isNotEmpty) _forwardedCorrelationIds.add(corr);
    acpdEngineBridge!.forwardHubEnvelope(env);
  }

  void _pruneClosedRelayedSessions(SessionManager mgr) {
    final liveIds = <String>{for (final s in mgr.sessions) s.state.id};
    final closed = <String>[
      for (final id in _rustRelayedSessions.values)
        if (!liveIds.contains(id)) id,
      for (final id in _requestedTailLimits.keys)
        if (!liveIds.contains(id)) id,
      for (final id in _peerRouter.activeSubscribedSessions)
        if (!liveIds.contains(id)) id,
    ];
    for (final id in closed) {
      evictClosedSession(id);
    }
  }

  /// Evicts process-level `wireSeq`, 256-frame `deltaRing`, and all per-link
  /// subscriptions for a locally closed or deleted session (`PLG-41`).
  void evictClosedSession(String sessionId) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return;
    _rustRelayedSessions.remove(trimmed);
    _requestedTailLimits.remove(trimmed);
    _peerRouter.evictSession(trimmed);
    _catalogBridge.evictSession(trimmed);
  }

  /// Dispatches any host-role inbound [HubEnvelope] arriving from [linkId]
  /// (`'relay-hub'` or a direct peer link). Returns `true` if handled.
  bool dispatchHostEnvelope(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) {
    if (_disposed) return false;
    if (_ownsPeerRouter &&
        isConnected() &&
        !_peerRouter.isLinkActive(HostPeerRouter.relayHubLinkId)) {
      _attachOwnedRelayLink();
    }
    _recordInbound(linkId, env);
    switch (env.type) {
      case HubMessageType.sessionCreate:
        unawaited(handleSessionCreate(env, linkId: linkId));
        return true;
      case HubMessageType.sessionUpdate:
        unawaited(handleSessionUpdate(env, linkId: linkId));
        return true;
      case HubMessageType.sessionConfigSet:
        unawaited(handleSessionConfigSet(env, linkId: linkId));
        return true;
      case HubMessageType.sessionSwitchProvider:
        unawaited(handleSessionSwitchProvider(env, linkId: linkId));
        return true;
      case HubMessageType.sessionCompact:
        unawaited(handleSessionCompact(env, linkId: linkId));
        return true;
      case HubMessageType.sessionMainlineReset:
      case HubMessageType.sessionMainlineUndoReset:
      case HubMessageType.sessionBranchDispose:
      case HubMessageType.sessionBranchBroadcast:
      case HubMessageType.sessionBranchFork:
      case HubMessageType.sessionBranchLand:
      case HubMessageType.sessionBranchLandBatch:
      case HubMessageType.sessionBranchPrune:
      case HubMessageType.sessionBranchPeek:
      case HubMessageType.sessionBranchSend:
      case HubMessageType.sessionBranchCancel:
      case HubMessageType.sessionBranchUpdate:
      case HubMessageType.sessionBranchRestore:
        unawaited(handleSessionBranchOrMainlineRpc(env, linkId: linkId));
        return true;
      case HubMessageType.sessionShell:
        unawaited(handleSessionShell(env, linkId: linkId));
        return true;
      case HubMessageType.shellHighlight:
        unawaited(handleShellHighlight(env, linkId: linkId));
        return true;
      case HubMessageType.shellComplete:
        unawaited(handleShellComplete(env, linkId: linkId));
        return true;
      case HubMessageType.nodeSkillsList:
        unawaited(handleNodeSkillsList(env, linkId: linkId));
        return true;
      case HubMessageType.nodeSessionsList:
        unawaited(handleNodeSessionsList(env, linkId: linkId));
        return true;
      case HubMessageType.nodeFileRead:
        unawaited(handleNodeFileRead(env, linkId: linkId));
        return true;
      case HubMessageType.nodeFileWrite:
        unawaited(handleNodeFileWrite(env, linkId: linkId));
        return true;
      case HubMessageType.nodeFileStreamPull:
        unawaited(handleNodeFileStreamPull(env));
        return true;
      case HubMessageType.nodeFileTransferInit:
      case HubMessageType.nodeFileTransferChunk:
      case HubMessageType.nodeFileTransferCommit:
      case HubMessageType.nodeFileTransferAbort:
        handleNodeFileTransfer(env, linkId: linkId);
        return true;
      case HubMessageType.nodeMcpCall:
        unawaited(handleNodeMcpCall(env, linkId: linkId));
        return true;
      case HubMessageType.sessionSubscribe:
        unawaited(handleSessionSubscribe(env, linkId: linkId));
        return true;
      case HubMessageType.sessionUnsubscribe:
        handleSessionUnsubscribe(env, linkId: linkId);
        return true;
      case HubMessageType.sessionEntriesPage:
        unawaited(handleSessionEntriesPage(env, linkId: linkId));
        return true;
      case HubMessageType.sessionEntryDetailGet:
        unawaited(handleSessionEntryDetailGet(env, linkId: linkId));
        return true;
      case HubMessageType.sessionDiffsRead:
        unawaited(handleSessionDiffsRead(env, linkId: linkId));
        return true;
      case HubMessageType.promptSend || HubMessageType.sessionPromptAlias:
        unawaited(handlePromptSend(env, linkId: linkId));
        return true;
      case HubMessageType.promptCancel:
        handlePromptCancel(env, linkId: linkId);
        return true;
      case HubMessageType.promptQueueControl:
        unawaited(handlePromptQueueControl(env, linkId: linkId));
        return true;
      case HubMessageType.sessionBackgroundTaskCancel:
        unawaited(handleSessionBackgroundTaskCancel(env, linkId: linkId));
        return true;
      case HubMessageType.approvalDecide ||
          HubMessageType.approvalDecisionAlias:
        handleApprovalDecide(env, linkId: linkId);
        return true;
      case HubMessageType.sendToSession || HubMessageType.sessionDispatchAlias:
        unawaited(handleSendToSession(env, linkId: linkId));
        return true;
      case HubMessageType.orchestrationChildCompleted:
        unawaited(handleChildCompleted(env));
        return true;
      default:
        return false;
    }
  }

  Future<void> _prepareSessionForRustRpc(
    SessionController controller, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    controller.ensureEntriesLoaded();
    if (_ownsPeerRouter &&
        isConnected() &&
        !_peerRouter.isLinkActive(HostPeerRouter.relayHubLinkId)) {
      _attachOwnedRelayLink();
    }
    _rustRelayedSessions.add(controller.state.id);
    _peerRouter.subscribeSession(linkId, controller.state.id);
    await controller.ensureRustEngineHydrated();
  }

  void _handleRustEngineEvent(Map<String, Object?> rawEnv) {
    if (_disposed) return;
    final hasLiveLink = _hasAnyActiveLink;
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

    // Keep host process-level wireSeq and 256-frame deltaRing synchronized
    // even while all external links are momentarily disconnected so a peer
    // resuming via `session.subscribe(fromSeq)` on another link gets lossless
    // incremental deltas instead of silent gaps (`PLG-41`).
    if (!hasLiveLink) {
      if (typeStr == HubMessageType.sessionDelta &&
          sessionId.isNotEmpty &&
          _catalogBridge.currentWireSeq(sessionId) != null) {
        _catalogBridge.emitDeltaFromRaw(
          rawDelta: payload,
          envelopeId: rawEnv['id'] as String?,
          timestamp: rawEnv['timestamp'] as String?,
          recordOnlyWhenDisconnected: true,
        );
      }
      return;
    }

    // Propagate session-level metadata changes (auto-generated titles, first
    // user prompt display titles, status transitions, model/effort config
    // updates, and provider handoffs) via debounced `node.inventory` so all
    // connected remote clients refresh their sidebar and topbar headers live.
    if (typeStr == HubMessageType.sessionDelta &&
        _deltaAffectsInventory(payload)) {
      _onLocalInventorySourceChanged();
    }

    var shouldForward = false;
    final canPublishHost = _canPublishHostEvents;
    if (typeStr == HubMessageType.sessionSnapshot ||
        typeStr == HubMessageType.sessionDelta) {
      if (typeStr == HubMessageType.sessionSnapshot && corrId != null) {
        _forwardedCorrelationIds.remove(corrId);
      }
      final hasSubscriber =
          sessionId.isNotEmpty &&
          (_rustRelayedSessions.contains(sessionId) ||
              _peerRouter.isSessionSubscribed(sessionId));
      if (typeStr == HubMessageType.sessionDelta &&
          !hasSubscriber &&
          sessionId.isNotEmpty &&
          _catalogBridge.currentWireSeq(sessionId) != null) {
        _catalogBridge.emitDeltaFromRaw(
          rawDelta: payload,
          envelopeId: rawEnv['id'] as String?,
          timestamp: rawEnv['timestamp'] as String?,
          recordOnlyWhenDisconnected: true,
        );
        return;
      }
      shouldForward = hasSubscriber;
    } else if (typeStr == HubMessageType.approvalRequested) {
      // Forward all pending approvals across active links whenever this desktop
      // is registered as a Hub Node OR has active direct peers.
      if (sessionId.isNotEmpty && canPublishHost) {
        if (approvalId.isNotEmpty) {
          _rustPendingApprovals[approvalId] = sessionId;
        }
        shouldForward = true;
        _onLocalInventorySourceChanged();
      }
    } else if (typeStr == HubMessageType.approvalResolved) {
      // Host `acpd-core` is the single-winner `approval.decide` arbiter:
      // broadcast `approval.resolved` across all active links so both Relay
      // and direct peers dismiss the resolved approval immediately (`PLG-41`).
      final trackedSid = _rustPendingApprovals.remove(approvalId);
      if (canPublishHost &&
          (trackedSid != null ||
              approvalId.isNotEmpty ||
              (sessionId.isNotEmpty &&
                  (_rustRelayedSessions.contains(sessionId) ||
                      _peerRouter.isSessionSubscribed(sessionId))))) {
        shouldForward = true;
        _onLocalInventorySourceChanged();
      }
    } else if (typeStr == HubMessageType.sessionBranchDisposed) {
      final matchedCorr =
          corrId != null && _forwardedCorrelationIds.remove(corrId);
      final isRelayed =
          sessionId.isNotEmpty &&
          (_rustRelayedSessions.contains(sessionId) ||
              _peerRouter.isSessionSubscribed(sessionId));
      if (matchedCorr || isRelayed) {
        shouldForward = true;
      }
    } else if (typeStr == HubMessageType.orchestrationChildCompleted) {
      final identity = localIdentity;
      final registered = isRegisteredAsNode();
      final outboundPayload = HubChildCompletionRouting.prepareOutboundPayload(
        payload: payload,
        identity: identity,
        isRegisteredAsNode: registered,
      );
      if (outboundPayload != null) {
        _routeOutboundEnvelope(
          HubEnvelope(
            type: HubMessageType.orchestrationChildCompleted,
            id: rawEnv['id'] as String?,
            nodeId: identity.pairedDeviceId,
            correlationId: corrId,
            payload: outboundPayload,
          ),
          targetLinkId: HostPeerRouter.relayHubLinkId,
        );
      } else {
        onLog?.call(
          'WARN: Dropped outbound orchestration.child_completed '
          '(isRegisteredAsNode=$registered, '
          'sourceNodeId=${payload['sourceNodeId']}, '
          'localNodeId=${identity.pairedDeviceId}, '
          'localEngineNodeId=${identity.localEngineNodeId}, '
          'parentNodeId=${payload['parentNodeId']}, '
          'childSessionId=${payload['childSessionId']})',
        );
      }
      return;
    } else if (corrId != null && _forwardedCorrelationIds.remove(corrId)) {
      shouldForward = true;
    }

    if (!shouldForward) return;
    if (typeStr == HubMessageType.sessionSnapshot) {
      _catalogBridge.emitSnapshotFromRaw(
        rawSnapshot: payload,
        envelopeId: rawEnv['id'] as String?,
        timestamp: rawEnv['timestamp'] as String?,
        correlationId: corrId,
      );
      return;
    }
    if (typeStr == HubMessageType.sessionDelta) {
      _catalogBridge.emitDeltaFromRaw(
        rawDelta: payload,
        envelopeId: rawEnv['id'] as String?,
        timestamp: rawEnv['timestamp'] as String?,
      );
      return;
    }
    if (typeStr == HubMessageType.approvalRequested) {
      _catalogBridge.emitApprovalRequestedFromRaw(
        rawApproval: payload,
        envelopeId: rawEnv['id'] as String?,
        timestamp: rawEnv['timestamp'] as String?,
        correlationId: corrId,
      );
      return;
    }
    if (typeStr == HubMessageType.sessionBranchPeekResult) {
      _catalogBridge.emitBranchPeekResultFromRaw(
        rawPayload: payload,
        envelopeId: rawEnv['id'] as String?,
        timestamp: rawEnv['timestamp'] as String?,
        correlationId: corrId,
      );
      return;
    }

    final identity = localIdentity;
    final localNodeId = identity.pairedDeviceId;
    final rewrittenPayload = Map<String, Object?>.of(payload);
    if (localNodeId.isNotEmpty) {
      // Only stamp `nodeId` inside payloads that already carry it or explicitly
      // declare `nodeId` in `hub-protocol-v1.schema.json`. Correlated `*.result`,
      // `ack`, and `error` payloads use `additionalProperties: false` and carry
      // the authoritative `nodeId` on the outer `HubEnvelope`.
      if (rewrittenPayload.containsKey('nodeId') ||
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

  /// Emits a fresh, `<= 256 KiB` catalog `session.snapshot` for [sessionId]
  /// when an outbound frame triggers resync recovery.
  void triggerSessionResync(String sessionId, {String? targetLinkId}) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty || _disposed || !_hasAnyActiveLink) return;
    if (!_resyncInFlightSessions.add(trimmed)) return;
    try {
      final controller = getSessionManager().sessionById(trimmed);
      if (controller == null) return;
      onLog?.call(
        'Triggering catalog session.snapshot resync for $trimmed.',
      );
      final effectiveTarget =
          targetLinkId ??
          (_peerRouter.subscribedLinkIdsForSession(trimmed).isEmpty
              ? HostPeerRouter.relayHubLinkId
              : null);
      _catalogBridge.emitLocalSnapshot(
        controller: controller,
        maxEntries: _requestedTailLimits[trimmed] ?? defaultSnapshotTailLimit,
        targetLinkId: effectiveTarget,
      );
    } finally {
      _resyncInFlightSessions.remove(trimmed);
    }
  }

  void attachSessionManager() {
    if (_sessionManagerAttached || _disposed) return;
    final mgr = getSessionManager();
    mgr.addListener(_onLocalInventorySourceChanged);
    mgr.addMetadataListener(_onLocalInventorySourceChanged);
    _sessionManagerAttached = true;
  }

  void _sendAck(
    String? correlationId,
    Map<String, Object?> payload, {
    required String targetLinkId,
  }) {
    final localNodeId = getLocalNodeId();
    _routeOutboundEnvelope(
      HubEnvelope(
        type: HubMessageType.ack,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        correlationId: correlationId,
        payload: payload,
      ),
      targetLinkId: targetLinkId,
    );
  }

  void _sendError(
    String? correlationId,
    String code,
    String message, {
    required String targetLinkId,
  }) {
    final localNodeId = getLocalNodeId();
    _routeOutboundEnvelope(
      HubEnvelope(
        type: HubMessageType.error,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        correlationId: correlationId,
        payload: <String, Object?>{'code': code, 'message': message},
      ),
      targetLinkId: targetLinkId,
    );
  }

  static bool _deltaAffectsInventory(Map<String, Object?> payload) =>
      HubDeltaOpKind.payloadAffectsInventory(payload);

  // ---------------------------------------------------------------------------
  // Outbound Node publishing (reactive, zero polling)
  // ---------------------------------------------------------------------------

  void sendNodeRegister() {
    if (!isConnected()) return;
    final s = settingsService.settings;
    final localNodeId = getLocalNodeId();
    final mgr = getSessionManager();
    final totalSessions = mgr.sessions.length;
    final cappedSessions = RelayHostSerialization.serializeLocalSessions(
      sessions: mgr.sessions,
      activeSessionId: mgr.activeSessionId,
      localNodeId: localNodeId,
      workspaceService: workspaceService,
      maxCount: defaultInventorySessionLimit,
    );
    _agentsDirty = false;
    final peerPublicKey = getLocalPeerPublicKey?.call()?.trim();
    final directHints = getLocalDirectHints?.call();

    _routeOutboundEnvelope(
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
          'agents': RelayHostSerialization.serializeLocalAgents(
            agentRegistry: agentRegistry,
          ),
          if (workspaceService.activeWorkspacePath != null &&
              workspaceService.activeWorkspacePath!.isNotEmpty)
            'activeWorkspacePath': workspaceService.activeWorkspacePath,
          if (mgr.activeSessionId != null)
            'activeSessionId': mgr.activeSessionId,
          'projects': RelayHostSerialization.serializeLocalProjects(
            workspaceService: workspaceService,
            sessions: mgr.sessions,
          ),
          'sessions': cappedSessions,
          'totalSessionCount': totalSessions,
          'hasMoreSessions': cappedSessions.length < totalSessions,
          if (peerPublicKey != null && peerPublicKey.isNotEmpty)
            'peerPublicKey': peerPublicKey,
          if (directHints != null && directHints.isNotEmpty)
            'directHints': directHints.toJson(),
        },
      ),
      targetLinkId: HostPeerRouter.relayHubLinkId,
    );

    // Re-announce any still-pending local approvals to the Relay Hub so it
    // immediately restores arbitration entries and `pendingApprovalCount` after
    // a reconnect or Hub restart without spamming already-connected direct peers.
    if (_hasEngine) {
      for (final rawAppr in acpdEngineBridge!.activeApprovalPayloads) {
        final aid = (rawAppr['approvalId'] as String?)?.trim() ?? '';
        final sid = (rawAppr['sessionId'] as String?)?.trim() ?? '';
        if (aid.isEmpty || sid.isEmpty) continue;
        _rustPendingApprovals[aid] = sid;
        _catalogBridge.emitApprovalRequestedFromRaw(
          rawApproval: rawAppr,
          targetLinkId: HostPeerRouter.relayHubLinkId,
        );
      }
    }
  }

  void _onAgentsChanged() {
    _agentsDirty = true;
    _onLocalInventorySourceChanged();
  }

  void _onLocalInventorySourceChanged() {
    if (_disposed || !_hasAnyActiveLink || !_canPublishHostEvents) return;
    _inventoryDebounce?.cancel();
    _inventoryDebounce = Timer(const Duration(milliseconds: 150), () {
      _inventoryDebounce = null;
      sendNodeInventory();
    });
  }

  void sendNodeInventory({bool includeAgents = false, String? targetLinkId}) {
    if (!_hasAnyActiveLink || !_canPublishHostEvents) return;
    final localNodeId = getLocalNodeId();
    final mgr = getSessionManager();
    _pruneClosedRelayedSessions(mgr);
    final totalSessions = mgr.sessions.length;
    final cappedSessions = RelayHostSerialization.serializeLocalSessions(
      sessions: mgr.sessions,
      activeSessionId: mgr.activeSessionId,
      localNodeId: localNodeId,
      workspaceService: workspaceService,
      maxCount: defaultInventorySessionLimit,
    );
    final emitAgents = includeAgents || _agentsDirty;
    if (emitAgents) {
      _agentsDirty = false;
    }
    final peerPublicKey = getLocalPeerPublicKey?.call()?.trim();
    final directHints = getLocalDirectHints?.call();
    _routeOutboundEnvelope(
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
          'projects': RelayHostSerialization.serializeLocalProjects(
            workspaceService: workspaceService,
            sessions: mgr.sessions,
          ),
          'sessions': cappedSessions,
          'totalSessionCount': totalSessions,
          'hasMoreSessions': cappedSessions.length < totalSessions,
          if (emitAgents)
            'agents': RelayHostSerialization.serializeLocalAgents(
              agentRegistry: agentRegistry,
            ),
          if (peerPublicKey != null && peerPublicKey.isNotEmpty)
            'peerPublicKey': peerPublicKey,
          if (directHints != null && directHints.isNotEmpty)
            'directHints': directHints.toJson(),
        },
      ),
      targetLinkId: targetLinkId,
    );
  }

  // ---------------------------------------------------------------------------
  // Incoming host-side RPC handlers
  // ---------------------------------------------------------------------------

  Future<void> handleSessionCreate(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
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
      final rawParentSessionId =
          (env.payload['parentSessionId'] as String?)?.trim();
      final parentSessionId =
          (rawParentSessionId != null && rawParentSessionId.isNotEmpty)
          ? rawParentSessionId
          : null;
      final rawParentNodeId = (env.payload['parentNodeId'] as String?)?.trim();
      final parentNodeId =
          (rawParentNodeId != null && localIdentity.isRemote(rawParentNodeId))
          ? rawParentNodeId
          : null;
      final notifyParentOnComplete =
          env.payload['notifyParentOnComplete'] is bool
          ? env.payload['notifyParentOnComplete']! as bool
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
          callerNodeId: parentNodeId,
          callerSessionId: parentSessionId,
          notifyParentOnComplete: notifyParentOnComplete,
          select: select,
        );
        if (resp.statusCode >= 400) {
          final errMsg =
              (resp.body['error'] as String?) ?? 'Failed to create session';
          _sendError(corr, 'session_create_failed', errMsg, targetLinkId: linkId);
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
          parentSessionId: parentSessionId,
          parentNodeId: parentNodeId,
          notifyParentOnComplete: notifyParentOnComplete == true,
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
          unawaited(
            createdController.sendPrompt(
              initialPrompt,
              sourceNodeId: parentNodeId,
              sourceSessionId: parentSessionId,
              notifyParentOnComplete: notifyParentOnComplete,
            ),
          );
          await Future<void>.delayed(Duration.zero);
          dispatched = true;
        }
      }

      if (createdController == null) {
        _sendError(
          corr,
          'session_create_failed',
          'Created session could not be resolved.',
          targetLinkId: linkId,
        );
        return;
      }

      if (dispatched && createdController.isRustEngineBacked && _hasEngine) {
        _rustRelayedSessions.add(createdController.state.id);
        _peerRouter.subscribeSession(linkId, createdController.state.id);
      }

      final serialized = RelayHostSerialization.serializeSession(
        createdController,
        activeSessionId: getSessionManager().activeSessionId,
        localNodeId: getLocalNodeId(),
        workspaceService: workspaceService,
      );
      sendNodeInventory();
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'detail': 'session_created',
        'sessionId': createdController.state.id,
        'dispatched': dispatched,
        'session': serialized,
      }, targetLinkId: linkId);
    } catch (err) {
      _sendError(corr, 'session_create_failed', err.toString(), targetLinkId: linkId);
    }
  }

  Future<void> handleSessionConfigSet(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session not found: $sessionId', targetLinkId: linkId);
      return;
    }
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
        targetLinkId: linkId,
      );
      return;
    }
    try {
      await controller.ensureRustEngineHydrated();
      _rustRelayedSessions.add(sessionId);
      _peerRouter.subscribeSession(linkId, sessionId);
      _forwardRemoteToRust(env, linkId: linkId);
      sendNodeInventory();
    } catch (err) {
      _sendError(corr, 'config_update_failed', err.toString(), targetLinkId: linkId);
    }
  }

  Future<void> handleSessionCompact(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session not found: $sessionId', targetLinkId: linkId);
      return;
    }
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
        targetLinkId: linkId,
      );
      return;
    }
    try {
      await controller.ensureRustEngineHydrated();
      _rustRelayedSessions.add(sessionId);
      _peerRouter.subscribeSession(linkId, sessionId);
      _forwardRemoteToRust(env, linkId: linkId);
    } catch (err) {
      _sendError(corr, 'compaction_failed', err.toString(), targetLinkId: linkId);
    }
  }

  Future<void> handleSessionUpdate(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session not found: $sessionId', targetLinkId: linkId);
      return;
    }
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
        targetLinkId: linkId,
      );
      return;
    }
    try {
      await controller.ensureRustEngineHydrated();
      _rustRelayedSessions.add(sessionId);
      _peerRouter.subscribeSession(linkId, sessionId);
      _forwardRemoteToRust(env, linkId: linkId);
      sendNodeInventory();
    } catch (err) {
      _sendError(corr, 'session_update_failed', err.toString(), targetLinkId: linkId);
    }
  }

  Future<void> handleSessionSwitchProvider(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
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
        targetLinkId: linkId,
      );
      return;
    }

    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session not found: $sessionId', targetLinkId: linkId);
      return;
    }
    if (controller.state.isBusy) {
      _sendError(
        corr,
        'session_busy',
        'Cannot switch agent while the session has an active turn.',
        targetLinkId: linkId,
      );
      return;
    }
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
        targetLinkId: linkId,
      );
      return;
    }

    final adapter = agentRegistry.adapterById(targetAgentId);
    if (adapter == null) {
      _sendError(
        corr,
        'agent_not_found',
        'Unknown agent profile on host: $targetAgentId',
        targetLinkId: linkId,
      );
      return;
    }

    try {
      controller.ensureEntriesLoaded();
      _rustRelayedSessions.add(sessionId);
      _peerRouter.subscribeSession(linkId, sessionId);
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
      final serialized = RelayHostSerialization.serializeSession(
        controller,
        activeSessionId: getSessionManager().activeSessionId,
        localNodeId: getLocalNodeId(),
        workspaceService: workspaceService,
      );
      sendNodeInventory();
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'detail': 'provider_switched',
        'session': serialized,
        'configOptions': [
          for (final opt in controller.state.configOptions) opt.toJson(),
        ],
      }, targetLinkId: linkId);
    } catch (err) {
      _sendError(corr, 'switch_provider_failed', err.toString(), targetLinkId: linkId);
    }
  }

  Future<void> handleSessionShell(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final command = (env.payload['command'] as String?)?.trim() ?? '';
    final sharedWithAgent = env.payload['sharedWithAgent'] is bool
        ? env.payload['sharedWithAgent']! as bool
        : true;
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session not found: $sessionId', targetLinkId: linkId);
      return;
    }
    try {
      controller.ensureEntriesLoaded();
      if (controller.isRustEngineBacked && _hasEngine) {
        _rustRelayedSessions.add(sessionId);
        _peerRouter.subscribeSession(linkId, sessionId);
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
      }, targetLinkId: linkId);
    } catch (err) {
      _sendError(corr, 'shell_failed', err.toString(), targetLinkId: linkId);
    }
  }

  Future<void> handleShellHighlight(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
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
        'shellName': RelayHostSerialization.detectLocalShellName(),
        'spans': [for (final s in spans) s.toJson()],
      }, targetLinkId: linkId);
    } catch (err) {
      _sendError(corr, 'shell_highlight_failed', err.toString(), targetLinkId: linkId);
    }
  }

  Future<void> handleShellComplete(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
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
      _sendAck(corr, <String, Object?>{'ok': true, ...result.toJson()}, targetLinkId: linkId);
    } catch (err) {
      _sendError(corr, 'shell_complete_failed', err.toString(), targetLinkId: linkId);
    }
  }

  Future<void> handleNodeSkillsList(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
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
      }, targetLinkId: linkId);
    } catch (err) {
      _sendError(corr, 'skills_list_failed', err.toString(), targetLinkId: linkId);
    }
  }

  Future<void> handleNodeFileRead(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    final rawPath = (env.payload['path'] as String?)?.trim() ?? '';
    final workspacePath = (env.payload['workspacePath'] as String?)?.trim();
    if (rawPath.isEmpty) {
      _sendError(corr, 'invalid_payload', 'File path is required.', targetLinkId: linkId);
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
        }, targetLinkId: linkId);
        return;
      }

      final stat = await file.stat();
      final payload = await FilePreviewLoader.load(
        rawPath,
        workspacePath: workspacePath != null && workspacePath.isNotEmpty
            ? workspacePath
            : null,
      );
      final isBinaryPayload =
          payload.descriptor.isBinary ||
          (payload.descriptor.isImage && !payload.descriptor.isSvg);
      String? error = payload.error;
      if (isBinaryPayload) {
        error =
            'Binary file payloads are not sent over WebSocket JSON; stream raw bytes via HTTP /v1/nodes/{nodeId}/files/raw.';
      }
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'file': HubRemoteFileReadResult(
          path: rawPath,
          resolvedPath: resolved,
          exists: !payload.isDeleted,
          isBinary: isBinaryPayload,
          mimeType: payload.descriptor.mimeType,
          byteSize: payload.descriptor.byteSize ?? stat.size,
          truncated: payload.truncated,
          text: isBinaryPayload ? null : payload.text,
          diffBaselineText: isBinaryPayload ? null : payload.diffBaselineText,
          modifiedAtMs:
              (payload.modifiedAt ?? stat.modified).millisecondsSinceEpoch,
          error: error,
        ).toJson(),
      }, targetLinkId: linkId);
    } catch (err) {
      _sendError(corr, 'file_read_failed', err.toString(), targetLinkId: linkId);
    }
  }

  /// Handles a Hub `node.file.stream.pull` frame by streaming raw local bytes
  /// over `PUT /v1/nodes/{nodeId}/file-streams/{streamId}`.
  Future<void> handleNodeFileStreamPull(HubEnvelope env) async {
    final uploader = uploadNodeFileStream;
    if (uploader == null) {
      final streamId = (env.payload['streamId'] as String?)?.trim() ?? '';
      if (streamId.isNotEmpty) {
        final nodeId = getLocalNodeId();
        sendEnvelope(
          HubEnvelope(
            type: HubMessageType.nodeFileStreamError,
            nodeId: nodeId.isNotEmpty ? nodeId : null,
            payload: <String, Object?>{
              if (nodeId.isNotEmpty) 'nodeId': nodeId,
              'streamId': streamId,
              'code': 'unsupported_transport',
              'message': 'Host node file stream uploader is not configured.',
              'statusCode': HttpStatus.notImplemented,
            },
          ),
        );
      }
      return;
    }
    await RelayFileStreamUploader.handlePull(
      envelope: env,
      localNodeId: getLocalNodeId(),
      allowedRoots: _collectAllowedFileStreamRoots(),
      uploadStream: uploader,
      sendEnvelope: sendEnvelope,
      resolveEntry: _catalogBridge.resolveRawEntryForAsset,
    );
  }

  List<String> _collectAllowedFileStreamRoots() {
    final roots = <String>[];
    for (final project in workspaceService.projectFolders) {
      if (project.rootPath.trim().isNotEmpty) {
        roots.add(project.rootPath);
      }
      for (final extra in project.extraWorkspacePaths) {
        if (extra.trim().isNotEmpty) {
          roots.add(extra);
        }
      }
      for (final wt in workspaceService.workspacesForProject(project.id)) {
        if (wt.path.trim().isNotEmpty) {
          roots.add(wt.path);
        }
      }
    }
    final activeWs = workspaceService.activeWorkspacePath?.trim();
    if (activeWs != null && activeWs.isNotEmpty) {
      roots.add(activeWs);
    }
    final defaultWs = settingsService.settings.defaultWorkspace?.trim();
    if (defaultWs != null && defaultWs.isNotEmpty) {
      roots.add(defaultWs);
    }
    for (final session in getSessionManager().sessions) {
      final ws = session.state.workspacePath.trim();
      if (ws.isNotEmpty) {
        roots.add(ws);
      }
    }
    roots.addAll(RelayFileStreamUploader.defaultAppSafeRoots());
    return roots;
  }

  Future<void> handleNodeFileWrite(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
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
        targetLinkId: linkId,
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
      }, targetLinkId: linkId);
    } catch (err) {
      _sendError(corr, 'file_write_failed', err.toString(), targetLinkId: linkId);
    }
  }

  /// Forwards `node.file.transfer.{init,chunk,commit,abort}` directly to the
  /// embedded Rust `acpd-core` engine so Desktop Host shares the canonical
  /// chunked staging, SHA-256 verification, and cleanup logic with `acpd-daemon`.
  void handleNodeFileTransfer(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) {
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    if (!_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
        targetLinkId: linkId,
      );
      return;
    }
    try {
      _forwardRemoteToRust(env, linkId: linkId);
    } catch (err) {
      _sendError(corr, 'file_transfer_failed', err.toString(), targetLinkId: linkId);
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

  Future<void> handleNodeMcpCall(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    final toolName = (env.payload['toolName'] as String?)?.trim() ?? '';
    if (toolName.isEmpty) {
      _sendError(corr, 'invalid_payload', 'node.mcp.call requires toolName.', targetLinkId: linkId);
      return;
    }
    final router = _resolveMcpRouter();
    if (router == null) {
      _sendError(
        corr,
        'local_api_unavailable',
        'Local Polyglot API service is unavailable on this node.',
        targetLinkId: linkId,
      );
      return;
    }
    final rawArgs = env.payload['args'];
    final args = rawArgs is Map
        ? rawArgs.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final rawCallerNodeId = (env.payload['callerNodeId'] as String?)?.trim();
    final effectiveCallerNodeId =
        (rawCallerNodeId != null && localIdentity.isRemote(rawCallerNodeId))
        ? rawCallerNodeId
        : null;
    final rawCallerSessionId = (env.payload['callerSessionId'] as String?)
        ?.trim();
    final cleanCallerSessionId =
        (rawCallerSessionId != null && rawCallerSessionId.isNotEmpty)
        ? rawCallerSessionId
        : null;
    final rawCallerBranchId = (env.payload['callerBranchId'] as String?)
        ?.trim();
    final cleanCallerBranchId =
        (rawCallerBranchId != null && rawCallerBranchId.isNotEmpty)
        ? rawCallerBranchId
        : null;
    final rawChain = env.payload['delegationChain'];
    final delegationChain = rawChain is List
        ? rawChain.whereType<String>().toList(growable: false)
        : const <String>[];
    try {
      final resp = await router.invokeToolDirect(
        toolName: toolName,
        args: args,
        context: McpCallContext(
          localNodeId: localIdentity.effectiveNodeId,
          callerNodeId: effectiveCallerNodeId,
          callerSessionId: cleanCallerSessionId,
          callerBranchId: cleanCallerBranchId,
          delegationChain: delegationChain,
          allowRemoteRouting: false,
        ),
      );
      if (resp == null) {
        _sendError(
          corr,
          'unknown_tool',
          'Unknown Polyglot MCP tool: $toolName',
          targetLinkId: linkId,
        );
        return;
      }
      if (resp.isSuccess && _kInventoryMutatingMcpTools.contains(toolName)) {
        sendNodeInventory();
      }
      _sendAck(corr, <String, Object?>{
        'ok': resp.isSuccess,
        'statusCode': resp.statusCode,
        'body': resp.body,
      }, targetLinkId: linkId);
    } catch (err) {
      _sendError(corr, 'mcp_call_failed', err.toString(), targetLinkId: linkId);
    }
  }

  Future<void> handleNodeSessionsList(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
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
      final ordered = RelayHostSerialization.orderedSessionsForInventory(
        sessions: mgr.sessions,
        activeSessionId: activeId,
      );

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
      final localNodeId = getLocalNodeId();
      final page = filtered
          .sublist(safeStart, safeEnd)
          .map(
            (c) => RelayHostSerialization.serializeSession(
              c,
              activeSessionId: activeId,
              localNodeId: localNodeId,
              workspaceService: workspaceService,
            ),
          )
          .toList(growable: false);

      _sendAck(corr, <String, Object?>{
        'ok': true,
        'sessions': page,
        'totalCount': total,
        'limit': limit,
        'offset': safeStart,
        'hasMore': safeEnd < total,
        'nextOffset': safeEnd,
      }, targetLinkId: linkId);
    } catch (err) {
      _sendError(corr, 'sessions_list_failed', err.toString(), targetLinkId: linkId);
    }
  }

  Future<void> handleSessionEntriesPage(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    _catalogBridge.handleSessionEntriesPage(env, targetLinkId: linkId);
  }

  Future<void> handleSessionEntryDetailGet(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    _catalogBridge.handleSessionEntryDetailGet(env, targetLinkId: linkId);
  }

  Future<void> handleSessionDiffsRead(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    _catalogBridge.handleSessionDiffsRead(env, targetLinkId: linkId);
  }

  Future<void> handleSessionSubscribe(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    if (_ownsPeerRouter &&
        isConnected() &&
        !_peerRouter.isLinkActive(HostPeerRouter.relayHubLinkId)) {
      _attachOwnedRelayLink();
    }
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) {
      _sendError(
        corr,
        'invalid_payload',
        'session.subscribe requires sessionId.',
        targetLinkId: linkId,
      );
      return;
    }
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session "$sessionId" not found.', targetLinkId: linkId);
      return;
    }

    final rawTailLimit = env.payload['tailLimit'];
    final tailLimit = rawTailLimit is num
        ? rawTailLimit.toInt().clamp(1, maxSnapshotTailLimit)
        : defaultSnapshotTailLimit;
    _requestedTailLimits[sessionId] = tailLimit;

    // Attempt wire-level delta replay first when `fromSeq` is supplied; wire
    // sequence numbers are owned by `_catalogBridge`, never raw `engineSeq`.
    // Replay deltas and acks are pinned strictly to `linkId` so sibling links
    // never receive duplicate catch-up frames (`PLG-41`).
    if (env.payload['fromSeq'] is num &&
        _catalogBridge.tryHandleSubscribeReplay(env, targetLinkId: linkId)) {
      _rustRelayedSessions.add(sessionId);
      _peerRouter.subscribeSession(linkId, sessionId);
      return;
    }

    final st = controller.state;

    // Fast SQLite tail-snapshot path for cold-restored idle sessions:
    // avoids full-history SQLite deserialization and FFI hydration simply
    // to view an archived conversation remotely.
    if (!controller.isConnectedLocally &&
        st.isColdRestored &&
        st.status == SessionStatus.idle &&
        controller.database != null) {
      try {
        _rustRelayedSessions.add(sessionId);
        _peerRouter.subscribeSession(linkId, sessionId);
        _catalogBridge.emitLocalSnapshot(
          controller: controller,
          correlationId: corr,
          maxEntries: tailLimit,
          targetLinkId: linkId,
        );
        return;
      } catch (err) {
        _sendError(corr, 'subscribe_failed', err.toString(), targetLinkId: linkId);
        return;
      }
    }

    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
        targetLinkId: linkId,
      );
      return;
    }
    try {
      await _prepareSessionForRustRpc(controller, linkId: linkId);
      // Strip `fromSeq` before forwarding to embedded `acpd-core`: wire-level
      // replay was already checked above, so a miss always requires a fresh
      // baseline snapshot from the engine.
      final forwardEnv = env.payload.containsKey('fromSeq')
          ? HubEnvelope(
              id: env.id,
              type: env.type,
              timestamp: env.timestamp,
              nodeId: env.nodeId,
              correlationId: env.correlationId,
              payload: Map<String, Object?>.of(env.payload)..remove('fromSeq'),
            )
          : env;
      _forwardRemoteToRust(forwardEnv, linkId: linkId);
    } catch (err) {
      _sendError(corr, 'subscribe_failed', err.toString(), targetLinkId: linkId);
    }
  }

  void handleSessionUnsubscribe(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final stillSubscribed = _peerRouter.unsubscribeSession(linkId, sessionId);
    if (stillSubscribed) return;
    _requestedTailLimits.remove(sessionId);
    if (_rustRelayedSessions.remove(sessionId) && _hasEngine) {
      acpdEngineBridge!.forwardHubEnvelope(env);
    }
  }

  Future<void> handlePromptSend(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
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
      _sendError(corr, 'session_not_found', 'Session "$sessionId" not found.', targetLinkId: linkId);
      return;
    }
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
        targetLinkId: linkId,
      );
      return;
    }
    try {
      await _prepareSessionForRustRpc(controller, linkId: linkId);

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
      _forwardRemoteToRust(effectiveEnv, linkId: linkId);
    } catch (err) {
      _sendError(corr, 'prompt_failed', err.toString(), targetLinkId: linkId);
    }
  }

  /// Handles all 13 ADR 0007 incoming branch & mainline RPC envelopes from
  /// remote Hub clients (`session.mainline.*`, `session.branch.*`), ensuring
  /// host session hydration, target provider registration, and host-owned
  /// branch-safe MCP/env overrides before forwarding to embedded `acpd-core`.
  Future<void> handleSessionBranchOrMainlineRpc(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) {
      _sendError(
        corr,
        'invalid_payload',
        '${env.type} requires sessionId.',
        targetLinkId: linkId,
      );
      return;
    }
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session "$sessionId" not found.', targetLinkId: linkId);
      return;
    }
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
        targetLinkId: linkId,
      );
      return;
    }
    try {
      await _prepareSessionForRustRpc(controller, linkId: linkId);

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

      _forwardRemoteToRust(effectiveEnv, linkId: linkId);
      if (env.type != HubMessageType.sessionBranchPeek) {
        _onLocalInventorySourceChanged();
      }
    } catch (err) {
      _sendError(corr, 'branch_rpc_failed', err.toString(), targetLinkId: linkId);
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

  void handlePromptCancel(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) {
    _recordInbound(linkId, env);
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final controller = getSessionManager().sessionById(sessionId);
    if (controller != null && controller.isRustEngineBacked && _hasEngine) {
      _forwardRemoteToRust(env, linkId: linkId);
    }
  }

  Future<void> handlePromptQueueControl(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final action = (env.payload['action'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty || action.isEmpty) {
      _sendError(
        corr,
        'invalid_payload',
        'prompt.queue.control requires sessionId and action.',
        targetLinkId: linkId,
      );
      return;
    }
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session "$sessionId" not found.', targetLinkId: linkId);
      return;
    }
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
        targetLinkId: linkId,
      );
      return;
    }
    try {
      await _prepareSessionForRustRpc(controller, linkId: linkId);
      if (_disposed || !_hasEngine) return;
      _forwardRemoteToRust(env, linkId: linkId);
    } catch (err) {
      _sendError(corr, 'queue_control_failed', err.toString(), targetLinkId: linkId);
    }
  }

  /// Forwards `session.background_task.cancel` from a remote Hub peer directly
  /// into embedded Rust `acpd-core` so a single detached background task can be
  /// stopped without disturbing the active foreground turn (`TD-002b`).
  Future<void> handleSessionBackgroundTaskCancel(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final taskId = (env.payload['taskId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty || taskId.isEmpty) {
      _sendError(
        corr,
        'invalid_payload',
        'session.background_task.cancel requires sessionId and taskId.',
        targetLinkId: linkId,
      );
      return;
    }
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      _sendError(corr, 'session_not_found', 'Session "$sessionId" not found.', targetLinkId: linkId);
      return;
    }
    if (!controller.isRustEngineBacked || !_hasEngine) {
      _sendError(
        corr,
        'engine_unavailable',
        'Embedded Rust ACP engine is unavailable on this host.',
        targetLinkId: linkId,
      );
      return;
    }
    try {
      await _prepareSessionForRustRpc(controller, linkId: linkId);
      if (_disposed || !_hasEngine) return;
      _forwardRemoteToRust(env, linkId: linkId);
    } catch (err) {
      _sendError(corr, 'background_task_cancel_failed', err.toString(), targetLinkId: linkId);
    }
  }

  /// Forwards `approval.decide` directly to embedded `acpd-core`, which acts
  /// as the single-winner arbitration authority across all connected transports
  /// (`PLG-41`). When `acpd-core` emits `approval.resolved`, [HostPeerRouter]
  /// broadcasts the resolution to all active links.
  void handleApprovalDecide(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) {
    _recordInbound(linkId, env);
    final approvalId = (env.payload['approvalId'] as String?)?.trim() ?? '';
    final rawOutcome = env.payload['outcome'];
    if (approvalId.isEmpty || rawOutcome is! Map) return;
    if (_hasEngine) {
      _forwardRemoteToRust(env, linkId: linkId);
    }
  }

  /// Routes an inbound cross-node `orchestration.child_completed` push event
  /// into embedded Rust `acpd-core` when this Desktop node owns the target
  /// parent session, rejecting self-echoes, foreign-node events (`TD-002a`),
  /// duplicate `dispatchId`s, and stale child-turn watermarks (`PLG-44`).
  Future<bool> handleChildCompleted(HubEnvelope env) async {
    if (_disposed || !_hasEngine) return false;
    final mgr = getSessionManager();
    final localPayload = HubChildCompletionRouting.prepareInboundForLocalEngine(
      payload: env.payload,
      identity: localIdentity,
      ownsLocalParentSession: (sid) => mgr.sessionById(sid) != null,
    );
    if (localPayload == null) return false;

    final evaluation = wakeupGate.evaluateIncomingChildCompleted(localPayload);
    final gatedPayload = evaluation.payload;

    final parentSessionId =
        (gatedPayload['parentSessionId'] as String?)?.trim() ?? '';
    final parentController = mgr.sessionById(parentSessionId);
    if (parentController != null && parentController.isRustEngineBacked) {
      await _prepareSessionForRustRpc(parentController);
    }
    if (_disposed || !_hasEngine) return false;

    acpdEngineBridge!.forwardHubEnvelope(
      HubEnvelope(
        id: env.id,
        type: HubMessageType.orchestrationChildCompleted,
        correlationId: env.correlationId,
        payload: gatedPayload,
      ),
    );
    return true;
  }

  /// Delivers a previously parked `orchestration.child_completed` payload
  /// released when a synchronous `waitForTurn=true` call times out (`PLG-44`).
  Future<void> deliverParkedChildCompleted(
    Map<String, Object?> parkedPayload,
  ) async {
    if (_disposed || !_hasEngine) return;
    final mgr = getSessionManager();
    final parentSessionId =
        (parkedPayload['parentSessionId'] as String?)?.trim() ?? '';
    final parentController = mgr.sessionById(parentSessionId);
    if (parentController != null && parentController.isRustEngineBacked) {
      await _prepareSessionForRustRpc(parentController);
    }
    if (_disposed || !_hasEngine) return;
    acpdEngineBridge!.forwardHubEnvelope(
      HubEnvelope(
        type: HubMessageType.orchestrationChildCompleted,
        payload: parkedPayload,
      ),
    );
  }

  Future<void> handleSendToSession(
    HubEnvelope env, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    _recordInbound(linkId, env);
    final api = localApiService;
    final callerNodeId = (env.payload['callerNodeId'] as String?)?.trim() ?? '';
    final effectiveCallerNodeId = localIdentity.isRemote(callerNodeId)
        ? callerNodeId
        : null;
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
        callerNodeId: effectiveCallerNodeId,
        callerSessionId: env.payload['callerSessionId'] as String?,
        notifyParentOnComplete: env.payload['notifyParentOnComplete'] is bool
            ? env.payload['notifyParentOnComplete']! as bool
            : null,
        dispatchId: env.payload['dispatchId'] as String?,
        waitForTurn: env.payload['waitForTurn'] == true,
        timeoutSec: env.payload['timeoutSec'] is num
            ? (env.payload['timeoutSec']! as num).toInt()
            : 30,
        queueIfBusy: env.payload['queueIfBusy'] != false,
        select: env.payload['select'] == true,
      );
      resultBody = resp.body;
    }

    if (!_hasAnyActiveLink || callerNodeId.isEmpty) return;
    _routeOutboundEnvelope(
      HubEnvelope(
        type: HubMessageType.sendToSessionResult,
        nodeId: callerNodeId,
        correlationId: correlationId,
        payload: resultBody,
      ),
      targetLinkId: linkId,
    );
  }

  /// Detaches a single peer link (such as `'relay-hub'` on central Relay WS
  /// disconnect) with strict fault isolation (`PLG-41`):
  /// - Never disrupts sibling direct links or their subscribed sessions.
  /// - Never resets host process-level `wireSeq` or 256-frame `deltaRing`.
  void handleLinkDisconnected(String linkId) {
    final result = _peerRouter.detachLink(linkId);
    if (!result.wasAttached) {
      if (!_peerRouter.hasActiveLinks) {
        _inventoryDebounce?.cancel();
        _inventoryDebounce = null;
        _catalogBridge.resetConnection(preserveSessionSeq: true);
      }
    }
  }

  void _handlePeerLinkDetached(HostPeerDetachResult result) {
    if (_disposed) return;
    for (final orphanedSid in result.orphanedSessionIds) {
      _rustRelayedSessions.remove(orphanedSid);
      _requestedTailLimits.remove(orphanedSid);
    }
    if (result.remainingActiveLinks == 0) {
      _inventoryDebounce?.cancel();
      _inventoryDebounce = null;
      _forwardedCorrelationIds.clear();
      _catalogBridge.resetConnection(preserveSessionSeq: true);
    }
  }

  /// Detaches the central Relay Hub uplink (`'relay-hub'`) while preserving
  /// live sibling direct links and host process-level `wireSeq` (`PLG-41`).
  void clearTrackers({bool preserveSessionSeq = true}) {
    if (!preserveSessionSeq) {
      _inventoryDebounce?.cancel();
      _inventoryDebounce = null;
      _rustRelayedSessions.clear();
      _requestedTailLimits.clear();
      _rustPendingApprovals.clear();
      _forwardedCorrelationIds.clear();
      _catalogBridge.resetConnection(preserveSessionSeq: false);
      return;
    }
    handleLinkDisconnected(HostPeerRouter.relayHubLinkId);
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
    if (_ownsPeerRouter) {
      _peerRouter.dispose();
    }
    clearTrackers(preserveSessionSeq: false);
    _catalogBridge.dispose();
    workspaceService.removeListener(_onLocalInventorySourceChanged);
    agentRegistry.removeListener(_onAgentsChanged);
    if (_sessionManagerAttached) {
      final mgr = getSessionManager();
      mgr.removeListener(_onLocalInventorySourceChanged);
      mgr.removeMetadataListener(_onLocalInventorySourceChanged);
    }
  }
}
