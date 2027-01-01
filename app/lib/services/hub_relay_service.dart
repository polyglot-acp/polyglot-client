import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart'
    show
        CrossSessionWakeupGate,
        HubClientConnectionConfig,
        HubClientTransport,
        HubClientTransportRpc,
        KnowledgeMessageType;

import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart'
    show IrohTransportBackend;

import '../agents/agent_registry.dart';
import '../agents/composer_attachment.dart';
import '../infra/acpd_ffi_service.dart';
import '../infra/app_paths.dart';
import '../infra/desktop_peer_identity_store.dart';
import '../infra/diagnostics_bundle.dart';
import '../infra/file_preview_loader.dart';
import '../infra/host_memory_governance.dart';
import '../infra/hub_protocol.dart';
import '../infra/log_buffer.dart';
import '../infra/polyglot_local_api_server.dart';
import '../knowledge/knowledge_mcp_handler.dart';
import '../knowledge/knowledge_service.dart';
import '../session/session_controller.dart';
import '../session/session_manager.dart';
import '../session/transcript_models.dart';
import 'acpd_engine_bridge.dart';
import 'app_settings.dart';
import 'local_api_service.dart';
import 'relay/desktop_peer_trust_sync.dart';
import 'relay/direct_iroh_host_coordinator.dart';
import 'relay/direct_lan_cert_store.dart';
import 'relay/direct_lan_server.dart';
import 'relay/host_peer_router.dart';
import 'relay/relay_file_stream_uploader.dart';
import 'relay/relay_host_handler.dart';
import 'relay/relay_mirror_store.dart';
import 'relay/relay_models.dart';
import 'relay/relay_turn_graph_rpc.dart';
import 'shell_assistant_service.dart';
import 'skills_registry.dart';
import 'workspace_service.dart';

export 'relay/relay_models.dart';

/// Event-driven M6.1 C2C Relay Hub connector bridging this Polyglot desktop
/// instance with a self-hosted `polyglot-server` over Polyglot Node/Hub Protocol v1.
///
/// Composes the pure-Dart, host-free [HubClientTransport] from
/// `package:polyglot_core` (ADR 0011) for WebSocket lifecycle, reconnect,
/// heartbeat watchdog, node directory, and canonical client RPCs, while wiring
/// desktop host-role execution to [RelayHostHandler] and native desktop session
/// mirroring to [RelayMirrorStore].
final class HubRelayService extends ChangeNotifier
    implements HostMemoryParticipant {
  HubRelayService({
    required this.settingsService,
    required this.workspaceService,
    required this.agentRegistry,
    required this.getSessionManager,
    this.localApiService,
    this.shellAssistant,
    this.skillsRegistry,
    this.logBuffer,
    this.acpdEngineBridge,
    this.knowledgeService,
    this.knowledgeMcpHandler,
    HubRelayClient? client,
    HostPeerRouter? hostPeerRouter,
    DesktopPeerIdentityStore? peerIdentityStore,
    DesktopPeerTrustSync? peerTrustSync,
    PeerRouteCoordinator? peerRouteCoordinator,
    DirectLanServer? directLanServer,
    DirectLanCertStore? directLanCertStore,
    bool enableDirectLanServer = true,
    int? directLanPreferredPort,
    InternetAddress? directLanBindAddress,
    DirectIrohHostCoordinator? directIrohHost,
    IrohTransportBackend? irohBackend,
    bool enableDirectIrohHost = true,
    this._directHintsProvider,
    String? localEngineNodeId,
    String? appVersionOverride,
    this.heartbeatInterval = const Duration(seconds: 25),
    this.heartbeatTimeout = const Duration(seconds: 12),
    this.initialReconnectDelay = const Duration(seconds: 2),
    this.maxReconnectDelay = const Duration(seconds: 30),
    this.autoReconnect = true,
  }) : _appVersion = appVersionOverride ?? DiagnosticsBundleBuilder.appVersion,
       _localEngineNodeId =
           (localEngineNodeId ??
                   acpdEngineBridge?.localEngineNodeId ??
                   kDesktopLocalEngineNodeId)
               .trim() {
    _hostPeerRouter = hostPeerRouter ?? HostPeerRouter(onLog: _log);
    _ownsHostPeerRouter = hostPeerRouter == null;
    _peerIdentityStore =
        peerIdentityStore ??
        DesktopPeerIdentityStore(protector: MemoryDesktopSecretProtector());
    _peerTrustSync =
        peerTrustSync ??
        DesktopPeerTrustSync(
          identityStore: _peerIdentityStore,
          onLog: _log,
        );
    _routeCoordinator = peerRouteCoordinator ?? PeerRouteCoordinator();
    _ownsRouteCoordinator = peerRouteCoordinator == null;
    _hubClient = client ?? const HubRelayClient();
    _routeCoordinator.registerConnector(
      _ManagedRelayFallbackConnector(
        canConnectCheck: () =>
            !_disposed &&
            (isConnected || _buildConnectionConfig().hasPairing),
        ensureFallbackLink: _ensureManagedRelayFallbackLink,
      ),
    );
    _transport = HubClientTransport(
      client: client,
      configProvider: _buildConnectionConfig,
      shouldReconnect: () {
        final s = settingsService.settings;
        return s.hubRelayEnabled && s.hasHubRelayPairing;
      },
      heartbeatInterval: heartbeatInterval,
      heartbeatTimeout: heartbeatTimeout,
      initialReconnectDelay: initialReconnectDelay,
      maxReconnectDelay: maxReconnectDelay,
      autoReconnect: autoReconnect,
      hardMaxRemoteFileReadBytes: RelayHostHandler.hardMaxRemoteFileReadBytes,
      onStateChanged: () {
        _checkForUnknownOnlinePeerKeys();
        _notifyIfAlive();
      },
      onBeforeConnect: attachSessionManager,
      onConnected: ({
        required config,
        required isAutoReconnect,
        required preserveMirrors,
      }) {
        _attachRelayHubRouterLink();
        final hadCachedPubKey = _peerIdentityStore.cachedIdentity != null;
        if (config.registerAsNode) {
          _hostHandler.sendNodeRegister();
          _transport.markRegisteredAsNode();
        }
        unawaited(
          _syncPeerIdentityAndTrustOnConnect(
            config: config,
            hadCachedPubKeyAtRegister: hadCachedPubKey,
          ),
        );
      },
      onAfterConnectedRefresh: ({
        required isAutoReconnect,
        required preserveMirrors,
      }) {
        unawaited(_peerTrustSync.mergeNodeDirectoryHints(allNodes));
        if (preserveMirrors && isConnected) {
          _resubscribeActiveMirrors();
        }
      },
      onTeardown: ({required preserveMirrors}) {
        _detachManagedRelayFallbackLink();
        _hostHandler.handleLinkDisconnected(HostPeerRouter.relayHubLinkId);
        if (!preserveMirrors) {
          _mirrorStore.clearMirrors();
        }
      },
      onUnexpectedDisconnect: () {
        _detachManagedRelayFallbackLink();
        _hostHandler.handleLinkDisconnected(HostPeerRouter.relayHubLinkId);
        _mirrorStore.beginReconnectResyncAll();
      },
      onSubscribeUpToDate: (nodeId, sessionId) {
        _mirrorStore.handleSubscribeUpToDate(nodeId, sessionId);
      },
      onNodeInventorySessions: (nodeId, sessions) {
        _mirrorStore.syncHeadersFromInventory(nodeId, sessions);
      },
      onBranchDisposed: (env) {
        _mirrorStore.handleBranchDisposed(env);
      },
      onUnhandledEnvelope: _handleUnhandledEnvelope,
      onBlockedSessionDelta: (sessionId, _, _) =>
          _hostHandler.triggerSessionResync(
            sessionId,
            targetLinkId: HostPeerRouter.relayHubLinkId,
          ),
      buildHeartbeatPayload: _buildHeartbeatPayload,
      onLog: _log,
    );
    _turnGraphRpc = RelayTurnGraphRpcClient(transport: _transport);
    _mirrorStore = RelayMirrorStore(
      agentRegistry: agentRegistry,
      isConnected: () => isConnected,
      findKnownSessionHeader: _transport.findKnownSessionHeader,
      findKnownRemoteAgent: _transport.findKnownRemoteAgent,
      onSendPrompt: sendRemotePrompt,
      onCancelTurn: cancelRemoteTurn,
      onCancelBackgroundTask: cancelRemoteBackgroundTask,
      onDecideApproval: decideRemoteApproval,
      onSetSessionConfig: setRemoteSessionConfig,
      onSwitchProvider: switchRemoteSessionProvider,
      onCompactSession: compactRemoteSession,
      onControlQueue: controlRemoteQueue,
      onRunShellCommand: runRemoteShellCommand,
      onFetchEntriesPage: fetchRemoteSessionEntriesPage,
      onFetchEntryDetail: fetchRemoteSessionEntryDetail,
      onFetchSessionDiffs: fetchRemoteSessionDiffs,
      onFetchEntryAssetBytes: fetchRemoteEntryAssetBytes,
      onResubscribe: subscribeRemoteSession,
      onChanged: _notifyIfAlive,
      onHeaderUpdated: _transport.upsertKnownRemoteSession,
      onLog: _log,
      getLocalNodeId: () => localNodeId,
      getLocalDeviceName: () => localDeviceName,
      onResetMainline: resetRemoteMainline,
      onUndoMainlineReset: undoRemoteMainlineReset,
      onDisposeBranch: disposeRemoteBranch,
      onBroadcastPrompt: broadcastRemoteBranches,
      onForkBranch: forkRemoteBranch,
      onLandBranch: landRemoteBranch,
      onLandBranches: landRemoteBranchesBatch,
      onPruneBranch: pruneRemoteBranch,
      onPeekBranch: peekRemoteBranch,
      onSendBranchPrompt: sendRemoteBranchPrompt,
      onCancelBranch: cancelRemoteBranch,
      onUpdateBranch: updateRemoteBranch,
      onRestoreBranch: restoreRemoteBranch,
    );
    _hostPeerRouter.onInboundEnvelope = _handleDirectPeerInboundEnvelope;
    _hostHandler = RelayHostHandler(
      settingsService: settingsService,
      workspaceService: workspaceService,
      agentRegistry: agentRegistry,
      getSessionManager: getSessionManager,
      localApiService: localApiService,
      shellAssistant: shellAssistant,
      skillsRegistry: skillsRegistry,
      acpdEngineBridge: acpdEngineBridge,
      appVersion: _appVersion,
      isConnected: () => isConnected,
      isRegisteredAsNode: () => isRegisteredAsNode,
      getLocalNodeId: () => localNodeId,
      getLocalDeviceName: () => localDeviceName,
      localEngineNodeId: _localEngineNodeId,
      onLog: _log,
      peerRouter: _hostPeerRouter,
      getLocalPeerPublicKey: () =>
          _peerIdentityStore.cachedIdentity?.publicKeyHex,
      getLocalDirectHints: _resolveLocalDirectHints,
      uploadNodeFileStream:
          ({
            required nodeId,
            required streamId,
            required body,
            required contentType,
            contentLength,
            etag,
          }) => _transport.uploadNodeFileStream(
            nodeId: nodeId,
            streamId: streamId,
            body: body,
            contentType: contentType,
            contentLength: contentLength,
            etag: etag,
          ),
    );
    knowledgeService?.attachHubRelayBridge(
      getLocalNodeId: () => localNodeId,
      sendHubEnvelope: _transport.sendIfOpen,
      isHubConnected: () => isConnected,
    );
    if (directLanServer != null) {
      _directLanServer = directLanServer;
      _ownsDirectLanServer = false;
    } else if (enableDirectLanServer) {
      final isFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
      final effectiveCertStore =
          directLanCertStore ??
          (isFlutterTest
              ? MemoryDirectLanCertStore()
              : FileDirectLanCertStore(
                  directoryPath: AppPaths.resolve().appDataDir,
                ));
      final effectivePort =
          directLanPreferredPort ??
          (isFlutterTest ? 0 : DirectLanServer.defaultPort);
      final effectiveBindAddr =
          directLanBindAddress ??
          (isFlutterTest
              ? InternetAddress.loopbackIPv4
              : InternetAddress.anyIPv4);
      _directLanServer = DirectLanServer(
        identityStore: _peerIdentityStore,
        getTrustCache: () => _peerTrustSync.cache,
        hostPeerRouter: _hostPeerRouter,
        getLocalNodeId: () => localNodeId,
        getLocalDeviceId: () {
          final devId = settingsService.settings.hubRelayDeviceId.trim();
          return devId.isNotEmpty ? devId : localNodeId;
        },
        certStore: effectiveCertStore,
        bindAddress: effectiveBindAddr,
        preferredPort: effectivePort,
        getAllowedFileRoots: _collectAllowedFileStreamRoots,
        resolveEntryAsset: ({
          required sessionId,
          required entryId,
          traceEntryId,
        }) => _hostHandler.catalogBridge.resolveRawEntryForAsset(
          sessionId: sessionId,
          entryId: entryId,
          traceEntryId: traceEntryId,
        ),
        onFileTransferChunk: _handleDirectLanFileTransferChunk,
        onPeerAuthenticated: (linkId, _) {
          _hostHandler.sendNodeInventory(
            includeAgents: true,
            targetLinkId: linkId,
          );
        },
        onUnknownPeerPublicKey: (peerPubKeyHex) {
          _scheduleTrustedPeersRefresh(reason: 'unknown_lan_peer');
        },
        onLog: _log,
      );
      _ownsDirectLanServer = true;
    } else {
      _directLanServer = null;
      _ownsDirectLanServer = false;
    }
    if (directIrohHost != null) {
      _directIrohHost = directIrohHost;
      _ownsDirectIrohHost = false;
    } else if (enableDirectIrohHost) {
      _directIrohHost = DirectIrohHostCoordinator(
        identityStore: _peerIdentityStore,
        getTrustCache: () => _peerTrustSync.cache,
        hostPeerRouter: _hostPeerRouter,
        getLocalNodeId: () => localNodeId,
        backend: irohBackend,
        getAllowedFileRoots: _collectAllowedFileStreamRoots,
        resolveEntryAsset: ({
          required sessionId,
          required entryId,
          traceEntryId,
        }) => _hostHandler.catalogBridge.resolveRawEntryForAsset(
          sessionId: sessionId,
          entryId: entryId,
          traceEntryId: traceEntryId,
        ),
        onFileTransferChunk: _handleDirectLanFileTransferChunk,
        onPeerAuthenticated: (linkId, _) {
          _hostHandler.sendNodeInventory(
            includeAgents: true,
            targetLinkId: linkId,
          );
        },
        onHintsChanged: () {
          if (!_disposed && isConnected && isRegisteredAsNode) {
            _hostHandler.sendNodeInventory();
          }
          _notifyIfAlive();
        },
        onLog: _log,
      );
      _ownsDirectIrohHost = true;
    } else {
      _directIrohHost = null;
      _ownsDirectIrohHost = false;
    }
  }

  static const int maxUploadFileBytes = HubClientTransport.maxUploadFileBytes;
  static const int defaultUploadChunkBytes =
      HubClientTransport.defaultUploadChunkBytes;
  static const int maxUploadChunkBytes = HubClientTransport.maxUploadChunkBytes;
  static const int maxUploadChunkRetries =
      HubClientTransport.maxUploadChunkRetries;
  static const int maxCachedRemoteSkillNodes = 64;

  final SettingsService settingsService;
  final WorkspaceService workspaceService;
  final AgentRegistry agentRegistry;
  final SessionManager Function() getSessionManager;
  final PolyglotLocalApiService? localApiService;
  final ShellAssistantService? shellAssistant;
  final SkillsRegistry? skillsRegistry;
  final LogBuffer? logBuffer;
  final AcpdEngineBridge? acpdEngineBridge;
  final KnowledgeService? knowledgeService;
  final KnowledgeMcpHandler? knowledgeMcpHandler;
  final String _appVersion;
  final String _localEngineNodeId;
  final Duration heartbeatInterval;
  final Duration heartbeatTimeout;
  final Duration initialReconnectDelay;
  final Duration maxReconnectDelay;
  final bool autoReconnect;

  late final HubRelayClient _hubClient;
  late final HubClientTransport _transport;
  late final RelayTurnGraphRpcClient _turnGraphRpc;
  late final RelayMirrorStore _mirrorStore;
  late final RelayHostHandler _hostHandler;
  late final HostPeerRouter _hostPeerRouter;
  late final bool _ownsHostPeerRouter;
  late final DesktopPeerIdentityStore _peerIdentityStore;
  late final DesktopPeerTrustSync _peerTrustSync;
  late final PeerRouteCoordinator _routeCoordinator;
  late final bool _ownsRouteCoordinator;
  late final DirectLanServer? _directLanServer;
  late final bool _ownsDirectLanServer;
  late final DirectIrohHostCoordinator? _directIrohHost;
  late final bool _ownsDirectIrohHost;
  PeerDirectHints? Function()? _directHintsProvider;
  CallbackHubFrameChannel? _managedRelayChannel;
  HubBoundLink? _managedRelayFallbackLink;

  final Map<String, RemoteShellAssistantProvider> _remoteShellAssistants =
      <String, RemoteShellAssistantProvider>{};
  final BoundedMap<String, RemoteNodeSkillsSnapshot> _remoteSkillsCache =
      BoundedMap<String, RemoteNodeSkillsSnapshot>(
        maxEntries: maxCachedRemoteSkillNodes,
      );
  final Map<String, Future<RemoteNodeSkillsSnapshot>> _remoteSkillsInFlight =
      <String, Future<RemoteNodeSkillsSnapshot>>{};
  String? _activeRemoteSessionKey;
  bool _disposed = false;
  DateTime? _lastAutoTrustRefreshAt;
  Future<void>? _autoTrustRefreshInFlight;
  static const Duration _autoTrustRefreshMinInterval = Duration(seconds: 10);

  /// Records the currently focused remote session so multi-session reconnects
  /// schedule its snapshot ahead of background mirrors through the
  /// connection-wide single-flight page scheduler (`ADR 0007 §4.3`).
  void setActiveRemoteSession(String? nodeId, String? sessionId) {
    if (nodeId == null ||
        nodeId.isEmpty ||
        sessionId == null ||
        sessionId.isEmpty) {
      _activeRemoteSessionKey = null;
      return;
    }
    _activeRemoteSessionKey = mirrorKey(nodeId, sessionId);
  }

  @override
  String get memoryParticipantId => 'hub_relay';

  @override
  List<HostMemoryBudget> collectMemoryBudgets() => <HostMemoryBudget>[
    ..._hostHandler.collectMemoryBudgets(),
    HostMemoryBudget(
      metric: 'remoteMirrors',
      current: _mirrorStore.remoteMirrors.length,
    ),
    HostMemoryBudget(
      metric: 'remoteSkillsCache',
      current: _remoteSkillsCache.length,
      maxAllowed: maxCachedRemoteSkillNodes,
      evictions: _remoteSkillsCache.evictionCount,
    ),
    HostMemoryBudget(
      metric: 'remoteShellAssistants',
      current: _remoteShellAssistants.length,
    ),
    HostMemoryBudget(
      metric: 'remoteSkillsInFlight',
      current: _remoteSkillsInFlight.length,
    ),
    HostMemoryBudget(
      metric: 'wakeupGateDispatches',
      current: _hostHandler.wakeupGate.trackedDispatchCount,
      maxAllowed: _hostHandler.wakeupGate.maxTrackedDispatches,
    ),
    HostMemoryBudget(
      metric: 'wakeupGateWatermarks',
      current: _hostHandler.wakeupGate.trackedWatermarkCount,
      maxAllowed: _hostHandler.wakeupGate.maxTrackedWatermarks,
    ),
    if (_directLanServer != null)
      HostMemoryBudget(
        metric: 'directLanActiveConnections',
        current: _directLanServer.activeConnectionCount,
        maxAllowed: _directLanServer.maxConnections,
      ),
    if (_directIrohHost != null)
      HostMemoryBudget(
        metric: 'directIrohActiveConnections',
        current: _directIrohHost.activeConnectionCount,
      ),
  ];

  /// Underlying host-free [HubClientTransport] for inspection or advanced use.
  HubClientTransport get transport => _transport;

  /// Multi-connection Desktop Host frame router isolating the central Relay
  /// Hub uplink from concurrent direct peer links (`PLG-41`).
  HostPeerRouter get hostPeerRouter => _hostPeerRouter;

  /// Pluggable multi-transport client route coordinator pre-wired with the
  /// default [RelayWsHubConnector] and extensible by Wave 2 `PLG-42`/`PLG-43`
  /// direct transport plugins.
  PeerRouteCoordinator get routeCoordinator => _routeCoordinator;

  /// Local Desktop persistent Ed25519 identity store (`PLG-41`).
  DesktopPeerIdentityStore get peerIdentityStore => _peerIdentityStore;

  /// Local Desktop [PeerTrustCache] & Hub peer-key sync coordinator (`PLG-41`).
  DesktopPeerTrustSync get peerTrustSync => _peerTrustSync;

  /// Offline-verifiable peer trust cache anchored by `polyglot-server`.
  PeerTrustCache get peerTrustCache => _peerTrustSync.cache;

  /// Optional standalone Desktop Direct LAN TLS 1.3 server (`PLG-42`).
  DirectLanServer? get directLanServer => _directLanServer;

  /// Optional standalone Desktop Direct iroh QUIC P2P host coordinator (`PLG-43`).
  DirectIrohHostCoordinator? get directIrohHost => _directIrohHost;

  /// Registers a pluggable outbound [HubTransportConnector] (`PLG-42` LAN
  /// Direct, `PLG-43` iroh P2P, or custom Relay connector) onto
  /// [routeCoordinator].
  void registerTransportConnector(HubTransportConnector connector) {
    _routeCoordinator.registerConnector(connector);
  }

  /// Registers or clears the callback supplying local [PeerDirectHints]
  /// (`lanAddrs`, `irohEndpointId`, `certFingerprint`) advertised in
  /// `node.register` and `node.inventory` (`PLG-41` / `PLG-42` / `PLG-43`).
  void setDirectHintsProvider(PeerDirectHints? Function()? provider) {
    _directHintsProvider = provider;
    if (isConnected && isRegisteredAsNode) {
      _hostHandler.sendNodeInventory();
    }
  }

  /// Attaches an authenticated incoming direct peer [HubFrameChannel]
  /// (`PLG-42` LAN / `PLG-43` iroh) into [hostPeerRouter] so it receives full
  /// host RPC, live `session.delta`, and `approval.*` parity alongside the
  /// central Relay Hub uplink.
  void attachDirectPeerChannel(
    HubFrameChannel channel, {
    String? linkId,
    String? peerNodeId,
    String? peerDeviceId,
  }) {
    _hostPeerRouter.attachLink(
      channel,
      linkId: linkId,
      peerNodeId: peerNodeId,
      peerDeviceId: peerDeviceId,
      listenIncoming: true,
    );
  }

  /// Cleanly detaches a previously attached direct peer channel without
  /// disturbing any other active link or host process-level `wireSeq`.
  void detachDirectPeerChannel(String linkId) {
    _hostHandler.handleLinkDisconnected(linkId);
  }

  HubRelayConnectionState get connectionState => _transport.connectionState;
  bool get isConnected => _transport.isConnected;
  bool get isRegisteredAsNode => _transport.isRegisteredAsNode;
  String? get lastError => _transport.lastError;
  HubHealthInfo? get lastHealth => _transport.lastHealth;
  DateTime? get lastHeartbeatAckAt => _transport.lastHeartbeatAckAt;

  /// Effective local Node ID advertised when sharing this desktop.
  String get localNodeId {
    final s = settingsService.settings;
    final relayNodeId = s.hubRelayNodeId.trim();
    if (relayNodeId.isNotEmpty) return relayNodeId;
    final relayDeviceId = s.hubRelayDeviceId.trim();
    if (relayDeviceId.isNotEmpty) return relayDeviceId;
    return '';
  }

  /// Unified local node identity covering both the embedded `acpd-core` engine
  /// ID and the paired Relay Hub device/node ID.
  LocalNodeIdentity get localNodeIdentity => LocalNodeIdentity(
    localEngineNodeId: _localEngineNodeId,
    pairedDeviceId: localNodeId,
  );

  /// Friendly display name of this desktop for cross-device prompt attribution.
  String get localDeviceName {
    final configured = settingsService.settings.hubRelayDeviceName.trim();
    if (configured.isNotEmpty) return configured;
    return _defaultDeviceName();
  }

  /// All online Nodes reported by the Hub (including this desktop when registered).
  List<HubNodeInfo> get allNodes => _transport.allNodes;

  /// Online peer Nodes excluding this desktop's own [localNodeId].
  List<HubNodeInfo> get remoteNodes =>
      _transport.remoteNodes(localNodeId: localNodeId);

  /// Looks up a known online [HubNodeInfo] by [nodeId].
  HubNodeInfo? nodeById(String nodeId) => _transport.nodeById(nodeId);

  /// Active subscribed remote session mirrors keyed by `<nodeId>::<sessionId>`.
  Map<String, RemoteSessionMirror> get remoteMirrors =>
      _mirrorStore.remoteMirrors;

  static String mirrorKey(String nodeId, String sessionId) =>
      RelayMirrorStore.mirrorKey(nodeId, sessionId);

  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _mirrorStore.mirrorFor(nodeId, sessionId);

  /// Returns a cached native [SessionController] mirroring the remote session
  /// `(nodeId, sessionId)` so `TranscriptView`, `ApprovalBar`, and
  /// `ComposerBar` render remote sessions with full native UI parity.
  SessionController mirrorControllerFor(String nodeId, String sessionId) =>
      _mirrorStore.controllerFor(nodeId, sessionId);

  /// Attaches [SessionManager] listeners once composition root finishes wiring.
  void attachSessionManager() => _hostHandler.attachSessionManager();

  /// Connects automatically on startup if Relay Hub is enabled and paired.
  Future<void> startIfEnabled() async {
    attachSessionManager();
    await _peerTrustSync.ensureCacheLoaded();
    try {
      await _peerIdentityStore.loadOrCreate();
    } catch (err) {
      _log('Failed to preload local peer Ed25519 identity: $err');
    }
    await _syncDirectLanServerLifecycle();
    await _syncDirectIrohHostLifecycle();
    final s = settingsService.settings;
    if (s.hubRelayEnabled && s.hasHubRelayPairing) {
      await connect();
    }
  }

  // ---------------------------------------------------------------------------
  // Pairing & WebSocket lifecycle
  // ---------------------------------------------------------------------------

  /// Checks `/v1/health` against [serverUrl] without requiring pairing.
  Future<HubHealthInfo> testConnection(String serverUrl) =>
      _transport.testConnection(serverUrl);

  /// Redeems a short-lived pairing code via `POST /v1/pair`, persists the
  /// revocable device token in [SettingsService], enables Relay Hub, and opens
  /// the outbound WebSocket connection.
  Future<HubPairResponse> pairWithCode({
    required String serverUrl,
    required String pairingCode,
    String? deviceName,
    String role = 'dual',
  }) async {
    final baseUri = parseHubBaseUri(serverUrl);
    final effectiveName = (deviceName != null && deviceName.trim().isNotEmpty)
        ? deviceName.trim()
        : _defaultDeviceName();
    final paired = await _transport.pairWithCode(
      serverUrl: baseUri.toString(),
      pairingCode: pairingCode,
      deviceName: effectiveName,
      role: role,
    );
    await settingsService.setHubRelayConfig(
      enabled: true,
      url: baseUri.toString(),
      token: paired.token,
      deviceId: paired.deviceId,
      deviceName: paired.deviceName,
      nodeId: paired.deviceId,
    );
    _log('Paired with $baseUri as ${paired.deviceName} (${paired.deviceId})');
    await connect();
    return paired;
  }

  /// Opens the outbound authenticated WebSocket to the configured Relay Hub.
  Future<void> connect() async {
    await _syncDirectLanServerLifecycle();
    await _syncDirectIrohHostLifecycle();
    await _transport.connect(preserveMirrors: false, isAutoReconnect: false);
  }

  /// Closes the WebSocket connection cleanly and detaches local streaming hooks.
  Future<void> disconnect({bool clearError = false}) async {
    await _transport.disconnect(clearError: clearError);
    await _syncDirectIrohHostLifecycle();
  }

  /// Disconnects, severs all attached direct peer links, clears coordinator
  /// routes, resets cached peer trust & revocation epoch, and wipes the
  /// persisted device token/node pairing.
  Future<void> unpair() async {
    await _transport.disconnect(clearError: true, clearConfig: true);
    await _directLanServer?.stop(reason: 'unpaired');
    await _directIrohHost?.stop(reason: 'unpaired');
    _detachManagedRelayFallbackLink();
    await _hostPeerRouter.closeAllLinks(
      includeRelayHub: true,
      reason: 'unpaired',
    );
    await _routeCoordinator.clearAllLinks(closeFallbackLink: true);
    await _peerTrustSync.resetAll();
    await settingsService.clearHubRelayPairing();
    _transport.clearLastHealth();
  }

  /// Refreshes the online Nodes snapshot once via `GET /v1/nodes`.
  Future<List<HubNodeInfo>> refreshNodes() => _transport.refreshNodes();

  /// Mints a new single-use pairing code on the Hub so another device can pair
  /// without restarting `polyglot-server`.
  Future<HubPairingCodeResponse> mintPairingCode({
    int ttlSeconds = 600,
    String? label,
  }) => _transport.mintPairingCode(ttlSeconds: ttlSeconds, label: label);

  /// Toggles sharing this desktop as a Node on the currently connected Hub.
  Future<void> setShareLocalNode(bool share) async {
    await settingsService.setHubRelayConfig(shareLocalNode: share);
    await _syncDirectLanServerLifecycle();
    await _syncDirectIrohHostLifecycle();
    if (isConnected) {
      await connect();
    }
  }

  /// Validates and persists the optional self-hosted `https://` `iroh-relay`
  /// URL, reconciles [directIrohHost], and refreshes `node.inventory` so paired
  /// mobile clients immediately receive updated `PeerDirectHints` (`PLG-43`).
  Future<void> setIrohRelayUrl(String url) async {
    await settingsService.setIrohRelayUrl(url);
    await _syncDirectIrohHostLifecycle();
    if (!_disposed && isConnected && isRegisteredAsNode) {
      _hostHandler.sendNodeInventory();
    }
    _notifyIfAlive();
  }

  // ---------------------------------------------------------------------------
  // Outbound Client RPCs (session control, shell L1/L2, skills, file preview)
  // ---------------------------------------------------------------------------

  /// Subscribes to live snapshots, deltas, and approvals for a remote session
  /// through the connection-wide single-flight page scheduler (`ADR 0007 §4.3`).
  void subscribeRemoteSession(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    HubPagePriority? priority,
  }) {
    _transport.requireConnection();
    unawaited(
      subscribeRemoteSessionAsync(
        nodeId,
        sessionId,
        trigger: trigger,
        priority: priority,
      ),
    );
  }

  /// Async variant of [subscribeRemoteSession] completing when the scheduled
  /// `session.snapshot` or `ack` (`up_to_date` / `replayed`) arrives, or
  /// recording a manual-retry error on single-flight deadline expiry.
  Future<void> subscribeRemoteSessionAsync(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    HubPagePriority? priority,
    Duration? deadline,
  }) async {
    _transport.requireConnection();
    final fromSeq = _mirrorStore.markSubscribed(nodeId, sessionId);
    final effectivePriority =
        priority ??
        (trigger == HubSubscribeTrigger.manual
            ? HubPagePriority.activeSnapshot
            : (_activeRemoteSessionKey == mirrorKey(nodeId, sessionId)
                  ? HubPagePriority.activeSnapshot
                  : HubPagePriority.backgroundResync));
    try {
      await _transport.subscribeRemoteSessionScheduled(
        nodeId,
        sessionId,
        trigger: trigger,
        fromSeq: fromSeq,
        priority: effectivePriority,
        deadline: deadline,
      );
    } on HubPageTimeoutException catch (err) {
      _log(
        'Subscribe timed out for $nodeId/$sessionId (${err.deadline.inSeconds}s): ${err.message}',
      );
      _mirrorStore.handleSubscribeFailure(nodeId, sessionId, err.message);
    } on HubPageCancelledException {
      // Cancelled on unsubscribe or disconnect; no retry.
    } catch (err) {
      _log('Subscribe failed for $nodeId/$sessionId: $err');
      _mirrorStore.handleSubscribeFailure(nodeId, sessionId, err.toString());
    }
  }

  /// Unsubscribes from a remote session.
  void unsubscribeRemoteSession(String nodeId, String sessionId) {
    _mirrorStore.removeMirror(nodeId, sessionId);
    _transport.unsubscribeRemoteSession(nodeId, sessionId);
  }

  /// Sends a prompt to a remote session on [nodeId] with a stable
  /// `clientMessageId` for weak-network retry idempotency.
  void sendRemotePrompt({
    required String nodeId,
    required String sessionId,
    required String prompt,
    String dispatchMode = 'normal',
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
    String? workflowModeName,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt = false,
    String? clientMessageId,
    HostTurnMeta? turnMeta,
  }) {
    _transport.sendRemotePrompt(
      nodeId: nodeId,
      sessionId: sessionId,
      prompt: prompt,
      dispatchMode: dispatchMode,
      attachments: attachments.map((a) => a.toJson()).toList(growable: false),
      senderDeviceName: localDeviceName,
      workflowModeName: workflowModeName,
      configOverrides: configOverrides,
      restoreConfigAfterTurn: restoreConfigAfterTurn,
      forceInterrupt: forceInterrupt,
      clientMessageId: clientMessageId,
      turnMeta: turnMeta,
    );
  }

  /// Cancels the active turn on a remote session.
  void cancelRemoteTurn({required String nodeId, required String sessionId}) =>
      _transport.cancelRemoteTurn(nodeId: nodeId, sessionId: sessionId);

  /// Cancels a single detached background task on a remote session without
  /// disturbing the active foreground turn (`TD-002b`).
  Future<void> cancelRemoteBackgroundTask({
    required String nodeId,
    required String sessionId,
    required String taskId,
  }) => _transport.cancelRemoteBackgroundTask(
    nodeId: nodeId,
    sessionId: sessionId,
    taskId: taskId,
  );

  /// Sends a `prompt.queue.control` RPC (`pause`, `resume`, `clear`, `remove`,
  /// `update`) for a remote session on [nodeId].
  Future<void> controlRemoteQueue({
    required String nodeId,
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  }) => _transport.controlRemoteQueue(
    nodeId: nodeId,
    sessionId: sessionId,
    action: action,
    itemId: itemId,
    text: text,
    workflowModeName: workflowModeName,
    pauseReason: pauseReason,
  );

  /// Submits a single-winner decision for a remote pending approval.
  void decideRemoteApproval({
    required String approvalId,
    required HubApprovalOutcome outcome,
    String? nodeId,
    String? sessionId,
  }) => _transport.decideRemoteApproval(
    approvalId: approvalId,
    outcome: outcome,
    nodeId: nodeId,
    sessionId: sessionId,
  );

  /// Sends a cross-device `session.create` request to [nodeId] and awaits the
  /// newly created remote [HubRemoteSession] header.
  Future<HubRemoteSession> createRemoteSession({
    required String nodeId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    String? initialPrompt,
    String? reasoningEffort,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete = false,
    bool select = false,
  }) => _transport.createRemoteSession(
    nodeId: nodeId,
    projectId: projectId,
    workspacePath: workspacePath,
    agentId: agentId,
    title: title,
    modelId: modelId,
    thoughtLevel: thoughtLevel,
    modeId: modeId,
    initialPrompt: initialPrompt,
    reasoningEffort: reasoningEffort,
    parentSessionId: parentSessionId,
    parentNodeId: parentNodeId,
    notifyParentOnComplete: notifyParentOnComplete,
    select: select,
  );

  /// Sends a `session.config.set` request (`model`, `thought_level`, `mode`,
  /// or any ACP config option ID) to a remote session on [nodeId].
  Future<void> setRemoteSessionConfig({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) => _transport.setRemoteSessionConfig(
    nodeId: nodeId,
    sessionId: sessionId,
    configId: configId,
    value: value,
  );

  /// Sends a `session.compact` request to compact a remote session on [nodeId].
  Future<void> compactRemoteSession({
    required String nodeId,
    required String sessionId,
    String? instructions,
    String trigger = 'manual',
  }) => _transport.compactRemoteSession(
    nodeId: nodeId,
    sessionId: sessionId,
    instructions: instructions,
    trigger: trigger,
  );

  /// Generates a unique `xfer_...` transfer identifier for resumable uploads.
  static String generateTransferId() => generateHubTransferId();

  /// Uploads local file/image bytes to a remote peer node via the canonical
  /// `node.file.transfer.*` chunked relay protocol.
  Future<HubFileTransferResultFile> uploadFileToRemoteNode({
    required String nodeId,
    required String filename,
    required List<int> bytes,
    String? mimeType,
    String? sessionId,
    String? workspacePath,
    String? transferId,
    void Function(int percent)? onProgress,
    HubRelayCancellationToken? cancelToken,
  }) => _transport.uploadFileToRemoteNode(
    nodeId: nodeId,
    filename: filename,
    bytes: bytes,
    mimeType: mimeType,
    sessionId: sessionId,
    workspacePath: workspacePath,
    transferId: transferId,
    onProgress: onProgress,
    cancelToken: cancelToken,
  );

  /// Best-effort cancellation notification for an aborted remote file transfer.
  Future<void> abortRemoteFileTransfer({
    required String nodeId,
    required String transferId,
    String? reason,
  }) => _transport.abortRemoteFileTransfer(
    nodeId: nodeId,
    transferId: transferId,
    reason: reason,
  );

  /// Requests an in-thread ACP provider handoff on a remote session on [nodeId].
  Future<HubRemoteSession?> switchRemoteSessionProvider({
    required String nodeId,
    required String sessionId,
    required String targetAgentId,
    String? targetModelId,
    String? targetThoughtLevel,
    String? targetModeId,
    String? summaryNote,
  }) => _transport.switchRemoteSessionProvider(
    nodeId: nodeId,
    sessionId: sessionId,
    targetAgentId: targetAgentId,
    targetModelId: targetModelId,
    targetThoughtLevel: targetThoughtLevel,
    targetModeId: targetModeId,
    summaryNote: summaryNote,
  );

  /// Returns a cached Hub-backed [RemoteShellAssistantProvider] for [nodeId]
  /// enabling L2 remote `!` / `!!` syntax highlighting and `Tab` completion.
  RemoteShellAssistantProvider remoteShellAssistantFor(String nodeId) =>
      _remoteShellAssistants.putIfAbsent(
        nodeId,
        () => RemoteShellAssistantProvider(
          nodeId: nodeId,
          isConnected: () => isConnected,
          onHighlight: highlightRemoteShell,
          onComplete: completeRemoteShell,
        ),
      );

  /// Human-readable remote terminal target label (e.g. `macOS · MacBook Pro` or
  /// `macOS · zsh · MacBook Pro`) shown in the Composer `!` / `!!` pill.
  String remoteShellTargetLabel(String nodeId) {
    final node = nodeById(nodeId);
    final assistant = _remoteShellAssistants[nodeId];
    final platform = _prettyPlatform(
      assistant?.platform ?? node?.platform ?? '',
    );
    final shell = assistant?.shellName;
    final name = node?.name ?? nodeId;
    return <String>[
      if (platform.isNotEmpty) platform,
      if (shell != null && shell.isNotEmpty) shell,
      name,
    ].join(' · ');
  }

  static String _prettyPlatform(String raw) => switch (raw.toLowerCase()) {
    'macos' || 'darwin' => 'macOS',
    'windows' => 'Windows',
    'linux' => 'Linux',
    _ => raw,
  };

  /// Executes an inline `!` / `!!` shell command on remote [nodeId] inside
  /// [sessionId] (L1 remote terminal execution).
  Future<void> runRemoteShellCommand({
    required String nodeId,
    required String sessionId,
    required String command,
    required bool sharedWithAgent,
    String? workspacePath,
  }) => _transport.runRemoteShellCommand(
    nodeId: nodeId,
    sessionId: sessionId,
    command: command,
    sharedWithAgent: sharedWithAgent,
    workspacePath: workspacePath,
  );

  /// Requests L2 syntax-highlight spans from remote [nodeId]'s real shell.
  Future<RemoteShellHighlightResponse> highlightRemoteShell({
    required String nodeId,
    required String command,
    String? workspacePath,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.shellHighlight,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'command': command,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
      },
    );
    final ack = await _transport.sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 4),
      timeoutMessage: 'Timed out highlighting remote shell command.',
    );
    final spans = <ShellHighlightSpan>[];
    final rawSpans = ack['spans'];
    if (rawSpans is List) {
      for (final raw in rawSpans) {
        if (raw is Map) {
          final parsed = ShellHighlightSpan.fromJson(
            raw.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (parsed != null) spans.add(parsed);
        }
      }
    }
    return RemoteShellHighlightResponse(
      spans: List<ShellHighlightSpan>.unmodifiable(spans),
      shellName: ack['shellName'] is String
          ? ack['shellName']! as String
          : null,
      platform: ack['platform'] is String ? ack['platform']! as String : null,
    );
  }

  /// Requests L2 Tab completions from remote [nodeId]'s real shell and remote
  /// filesystem.
  Future<ShellCompletionResult> completeRemoteShell({
    required String nodeId,
    required String command,
    required int cursorOffset,
    String? workspacePath,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.shellComplete,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'command': command,
        'cursorOffset': cursorOffset,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
      },
    );
    final ack = await _transport.sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 5),
      timeoutMessage: 'Timed out completing remote shell command.',
    );
    return ShellCompletionResult.fromJson(ack);
  }

  /// Returns cached remote skills/commands for [nodeId] + [workspacePath] +
  /// [agentId] synchronously if fresh, or `null` if not yet fetched.
  RemoteNodeSkillsSnapshot? cachedRemoteSkills({
    required String nodeId,
    String? workspacePath,
    String? agentId,
  }) => _remoteSkillsCache[_skillsCacheKey(nodeId, workspacePath, agentId)];

  static String _skillsCacheKey(
    String nodeId,
    String? workspacePath,
    String? agentId,
  ) => '$nodeId|${workspacePath?.trim() ?? ''}|${agentId?.trim() ?? ''}';

  /// Fetches lightweight skill & slash-command metadata on demand from remote
  /// [nodeId] (`node.skills.list`). Skill files stay strictly on the remote host.
  Future<RemoteNodeSkillsSnapshot> listRemoteSkills({
    required String nodeId,
    String? workspacePath,
    String? agentId,
    bool forceRefresh = false,
  }) {
    final cacheKey = _skillsCacheKey(nodeId, workspacePath, agentId);
    final cached = _remoteSkillsCache[cacheKey];
    if (!forceRefresh &&
        cached != null &&
        DateTime.now().difference(cached.fetchedAt) <
            const Duration(seconds: 30)) {
      return Future<RemoteNodeSkillsSnapshot>.value(cached);
    }
    final existing = _remoteSkillsInFlight[cacheKey];
    if (!forceRefresh && existing != null) return existing;

    final future = () async {
      try {
        final raw = await _transport.listRemoteSkillsRaw(
          nodeId: nodeId,
          workspacePath: workspacePath,
          agentId: agentId,
        );
        final skills = raw.skills
            .map(
              (s) => PolyglotSkill(
                slug: s.slug,
                name: s.name,
                description: s.description,
                source:
                    SkillSource.fromId(s.sourceId) ?? SkillSource.polyglotHub,
                directoryPath: '',
                skillFilePath: '',
                body: '',
                rawContent: '',
                argumentHint: s.argumentHint,
                requiredMcpHints: s.requiredMcpHints,
                tags: s.tags,
              ),
            )
            .toList(growable: false);
        final commands = raw.commands
            .map(
              (c) => AvailableCommand(
                name: c.name,
                description: c.description,
                inputHint: c.inputHint,
              ),
            )
            .toList(growable: false);
        final snap = RemoteNodeSkillsSnapshot(
          nodeId: nodeId,
          skills: List<PolyglotSkill>.unmodifiable(skills),
          commands: List<AvailableCommand>.unmodifiable(commands),
          fetchedAt: DateTime.now(),
          workspacePath: workspacePath,
          agentId: agentId,
        );
        _remoteSkillsCache[cacheKey] = snap;
        _notifyIfAlive();
        return snap;
      } finally {
        unawaited(_remoteSkillsInFlight.remove(cacheKey));
      }
    }();
    _remoteSkillsInFlight[cacheKey] = future;
    return future;
  }

  /// Reads UTF-8 text content and metadata from remote [nodeId] via `node.file.read`.
  Future<HubRemoteFileReadResult> readRemoteFile({
    required String nodeId,
    required String path,
    String? workspacePath,
    int maxBytes = 6 * 1024 * 1024,
    bool forceRefresh = false,
  }) => _transport.readRemoteFile(
    nodeId: nodeId,
    path: path,
    workspacePath: workspacePath,
    maxBytes: maxBytes,
    forceRefresh: forceRefresh,
  );

  /// Streams raw binary file bytes from remote [nodeId] via
  /// `GET /v1/nodes/{nodeId}/files/raw`.
  Future<HubRemoteFileBytesResult> fetchRemoteFileBytes({
    required String nodeId,
    required String path,
    String? workspacePath,
    int? maxWidth,
    String? ifNoneMatch,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
  }) => _transport.fetchRemoteFileBytes(
    nodeId: nodeId,
    path: path,
    workspacePath: workspacePath,
    maxWidth: maxWidth,
    ifNoneMatch: ifNoneMatch,
    timeout: timeout,
    cancelToken: cancelToken,
  );

  /// Reads a remote artifact into a ready-to-render [FilePreviewPayload],
  /// streaming binary payloads over HTTP `/v1/nodes/{nodeId}/files/raw`
  /// without WebSocket base64 encoding.
  Future<FilePreviewPayload> readRemoteFilePayload({
    required String nodeId,
    required String path,
    String? workspacePath,
    String? mimeTypeOverride,
    String? diffOldTextOverride,
    bool forceRefresh = false,
  }) async {
    if (!isConnected) {
      return FilePreviewPayload(
        descriptor: FilePreviewDescriptor.fromPath(
          path,
          mimeTypeOverride: mimeTypeOverride,
        ),
        error: 'Not connected to Relay Hub to preview remote file.',
      );
    }
    try {
      final remote = await readRemoteFile(
        nodeId: nodeId,
        path: path,
        workspacePath: workspacePath,
        forceRefresh: forceRefresh,
      );
      Uint8List? streamedBytes;
      String? effectiveMime = mimeTypeOverride ?? remote.mimeType;
      String? effectiveError = remote.error;
      final isBinaryAsset =
          remote.exists &&
          (remote.isBinary ||
              (remote.mimeType.startsWith('image/') &&
                  remote.mimeType != 'image/svg+xml'));
      if (isBinaryAsset) {
        final raw = await fetchRemoteFileBytes(
          nodeId: nodeId,
          path: path,
          workspacePath: workspacePath,
        );
        streamedBytes = raw.bytes;
        if (mimeTypeOverride == null && raw.mimeType.isNotEmpty) {
          effectiveMime = raw.mimeType;
        }
        effectiveError = null;
      }
      final baseDesc = FilePreviewDescriptor.fromPath(
        remote.resolvedPath.isNotEmpty ? remote.resolvedPath : path,
        mimeTypeOverride: effectiveMime,
        byteSize: remote.byteSize ?? streamedBytes?.length,
        headerBytes: streamedBytes,
      );
      final desc = FilePreviewDescriptor(
        path: baseDesc.path,
        displayName: baseDesc.displayName,
        extension: baseDesc.extension,
        mimeType: baseDesc.mimeType,
        byteSize: remote.byteSize ?? baseDesc.byteSize,
        isBinary: remote.isBinary,
      );
      final text = remote.text;
      final lineCount = text == null || text.isEmpty
          ? 0
          : '\n'.allMatches(text).length + 1;
      return FilePreviewPayload(
        descriptor: desc,
        text: text,
        bytes: streamedBytes,
        diffBaselineText: diffOldTextOverride ?? remote.diffBaselineText,
        diffBaselineLabel: diffOldTextOverride != null
            ? 'Before edit'
            : 'Remote HEAD',
        lineCount: lineCount,
        truncated: remote.truncated,
        isDeleted: !remote.exists,
        modifiedAt: remote.modifiedAtMs != null
            ? DateTime.fromMillisecondsSinceEpoch(remote.modifiedAtMs!)
            : null,
        error: effectiveError,
      );
    } catch (err) {
      return FilePreviewPayload(
        descriptor: FilePreviewDescriptor.fromPath(
          path,
          mimeTypeOverride: mimeTypeOverride,
        ),
        error: 'Failed to load remote file: $err',
      );
    }
  }

  /// Writes updated UTF-8 text content to a remote file on [nodeId] via
  /// `node.file.write` (used when saving from the Preview Hub editor).
  Future<void> writeRemoteFile({
    required String nodeId,
    required String path,
    required String text,
    String? workspacePath,
  }) => _transport.writeRemoteFile(
    nodeId: nodeId,
    path: path,
    text: text,
    workspacePath: workspacePath,
  );

  /// Builds a concise, agent-friendly snapshot of all online peer nodes and
  /// their projects/sessions for the `polyglot_list_nodes` MCP tool.
  Map<String, Object?> describeNodesForMcp() => <String, Object?>{
    'ok': true,
    'connected': isConnected,
    'localNodeId': localNodeId,
    'localDeviceName': localDeviceName,
    'nodes': <Map<String, Object?>>[
      for (final node in remoteNodes)
        <String, Object?>{
          'nodeId': node.nodeId,
          'name': node.name,
          'platform': node.platform,
          'online': node.online,
          'activeSessionCount': node.activeSessionCount,
          'runningSessionCount': node.runningSessionCount,
          'pendingApprovalCount': node.pendingApprovalCount,
          'projects': <Map<String, Object?>>[
            for (final proj in node.projects)
              <String, Object?>{
                'id': proj.id,
                'name': proj.displayName,
                'rootPath': proj.rootPath,
                'isGitRepo': proj.isGitRepo,
                'workspaces': <Map<String, Object?>>[
                  for (final ws in proj.workspaces)
                    <String, Object?>{
                      'path': ws.path,
                      'kind': ws.kind,
                      'displayLabel': ws.displayLabel,
                      if (ws.branch != null) 'branch': ws.branch,
                    },
                ],
              },
          ],
          'sessions': <Map<String, Object?>>[
            for (final s in node.sessions)
              <String, Object?>{
                'id': s.id,
                'title': s.title,
                'status': s.status,
                'agentId': s.agentId,
                if (s.projectId != null) 'projectId': s.projectId,
                if (s.workspacePath.isNotEmpty)
                  'workspacePath': s.workspacePath,
                'entryCount': s.entryCount,
              },
          ],
        },
    ],
  };

  /// Proxies any `polyglot_*` MCP tool invocation to a remote peer [nodeId]
  /// over the Hub (`node.mcp.call`), returning the remote [LocalApiResponse].
  Future<LocalApiResponse> callRemoteMcpTool({
    required String nodeId,
    required String toolName,
    Map<String, Object?> args = const <String, Object?>{},
    String? callerSessionId,
    List<String> delegationChain = const <String>[],
  }) async {
    if (!isConnected) {
      return LocalApiResponse.error(
        HttpStatus.serviceUnavailable,
        'Not connected to Relay Hub.',
      );
    }
    final nextChain = <String>[
      ...delegationChain,
      if (localNodeId.isNotEmpty && !delegationChain.contains(localNodeId))
        localNodeId,
    ];
    final waitForTurn =
        toolName == 'polyglot_send_to_session' && args['waitForTurn'] == true;
    final cleanCallerSessionId = callerSessionId?.trim();
    final hasCallerSession =
        cleanCallerSessionId != null && cleanCallerSessionId.isNotEmpty;
    final effectiveArgs = Map<String, Object?>.of(args);
    String? dispatchId;
    if (toolName == 'polyglot_send_to_session' && hasCallerSession) {
      final rawDid = effectiveArgs['dispatchId'];
      dispatchId = (rawDid is String && rawDid.trim().isNotEmpty)
          ? rawDid.trim()
          : CrossSessionWakeupGate.generateDispatchId();
      effectiveArgs['dispatchId'] = dispatchId;
      final targetSid =
          (effectiveArgs['sessionId'] ?? effectiveArgs['id']) as String?;
      _hostHandler.wakeupGate.registerDispatch(
        dispatchId: dispatchId,
        parentSessionId: cleanCallerSessionId,
        childNodeId: nodeId,
        childSessionId: targetSid,
        waitForTurn: waitForTurn,
      );
      await acpdEngineBridge?.sendWakeupControl(
        action: 'register',
        parentSessionId: cleanCallerSessionId,
        dispatchId: dispatchId,
        waitForTurn: waitForTurn,
        childNodeId: nodeId,
        childSessionId: targetSid,
      );
    }

    final requestedTimeoutSec = effectiveArgs['timeoutSec'] is num
        ? (effectiveArgs['timeoutSec']! as num).toInt()
        : 120;
    final timeout = waitForTurn
        ? Duration(seconds: (requestedTimeoutSec + 15).clamp(20, 620))
        : const Duration(seconds: 30);

    final env = HubEnvelope(
      type: HubMessageType.nodeMcpCall,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'toolName': toolName,
        'args': effectiveArgs,
        if (localNodeId.isNotEmpty) 'callerNodeId': localNodeId,
        if (hasCallerSession) 'callerSessionId': cleanCallerSessionId,
        if (nextChain.isNotEmpty) 'delegationChain': nextChain,
      },
    );
    var settledRemoteDispatch = false;
    try {
      final ack = await _transport.sendCorrelatedRpc(
        env,
        timeout: timeout,
        timeoutMessage:
            'Timed out invoking remote MCP tool "$toolName" on $nodeId.',
      );
      final statusCode = ack['statusCode'] is num
          ? (ack['statusCode']! as num).toInt()
          : (ack['ok'] == false
                ? HttpStatus.internalServerError
                : HttpStatus.ok);
      final rawBody = ack['body'];
      final body = rawBody is Map
          ? rawBody.map((k, v) => MapEntry(k.toString(), v))
          : Map<String, Object?>.of(ack);
      if (hasCallerSession) {
        settledRemoteDispatch = true;
        await _recordRemoteMcpWakeupOutcome(
          toolName: toolName,
          nodeId: nodeId,
          callerSessionId: cleanCallerSessionId,
          args: effectiveArgs,
          dispatchId: dispatchId,
          waitForTurn: waitForTurn,
          statusCode: statusCode,
          body: body,
        );
      }
      return LocalApiResponse(statusCode: statusCode, body: body);
    } on HubRelayException catch (err) {
      if (waitForTurn && dispatchId != null && hasCallerSession) {
        settledRemoteDispatch = true;
        await _completeRemoteSyncDispatch(
          callerSessionId: cleanCallerSessionId,
          dispatchId: dispatchId,
          nodeId: nodeId,
          completed: false,
        );
      }
      final status = err.code == 'node_offline'
          ? HttpStatus.serviceUnavailable
          : HttpStatus.badGateway;
      return LocalApiResponse.error(status, err.message);
    } finally {
      if (!settledRemoteDispatch &&
          waitForTurn &&
          dispatchId != null &&
          hasCallerSession) {
        await _completeRemoteSyncDispatch(
          callerSessionId: cleanCallerSessionId,
          dispatchId: dispatchId,
          nodeId: nodeId,
          completed: false,
        );
      }
    }
  }

  Future<void> _recordRemoteMcpWakeupOutcome({
    required String toolName,
    required String nodeId,
    required String callerSessionId,
    required Map<String, Object?> args,
    required String? dispatchId,
    required bool waitForTurn,
    required int statusCode,
    required Map<String, Object?> body,
  }) async {
    if (toolName == 'polyglot_send_to_session' && dispatchId != null) {
      final isOk = statusCode >= 200 && statusCode < 300;
      if (!isOk && body['dispatched'] != true) {
        _hostHandler.wakeupGate.cancelPendingDispatch(dispatchId);
        // Also release any `SyncWaiting` slot in local `acpd-core` so a retry
        // with the same caller-supplied `dispatchId` is never parked forever.
        await acpdEngineBridge?.sendWakeupControl(
          action: 'complete_sync',
          parentSessionId: callerSessionId,
          dispatchId: dispatchId,
          completed: false,
          childNodeId: nodeId,
        );
        return;
      }
      if (!waitForTurn) return;
      final completed = isOk && body['completed'] == true;
      final sessionMap = body['session'] is Map
          ? body['session']! as Map
          : null;
      final childSid =
          (body['sessionId'] as String?) ??
          (sessionMap?['id'] as String?) ??
          ((args['sessionId'] ?? args['id']) as String?);
      final rawTurnIdx = body['childTurnIndex'];
      final turnIdx = rawTurnIdx is num ? rawTurnIdx.toInt() : null;
      final rawEpoch =
          body['childMainlineEpoch'] ??
          body['mainlineEpoch'] ??
          sessionMap?['mainlineEpoch'];
      final epoch = rawEpoch is num ? rawEpoch.toInt() : null;
      await _completeRemoteSyncDispatch(
        callerSessionId: callerSessionId,
        dispatchId: dispatchId,
        nodeId: nodeId,
        childSessionId: childSid,
        completed: completed,
        observedMainlineEpoch: completed ? epoch : null,
        observedTurnIndex: completed ? turnIdx : null,
      );
      return;
    }

    if (toolName == 'polyglot_read_session' &&
        statusCode >= 200 &&
        statusCode < 300) {
      final scope = (args['scope'] as String?)?.trim().toLowerCase();
      if (scope != null && scope.isNotEmpty && scope != 'mainline') return;
      // Never advance watermark on paginated/truncated slices where the caller
      // did not receive the latest entries (`PLG-44`).
      if (body['hasMore'] == true) return;
      final sessionMap = body['session'] is Map
          ? body['session']! as Map
          : null;
      final childSid =
          (sessionMap?['id'] as String?) ??
          ((args['id'] ?? args['sessionId']) as String?) ??
          '';
      final rawTotalTurns = body['totalTurns'];
      final totalTurns = rawTotalTurns is num ? rawTotalTurns.toInt() : 0;
      final rawEpoch = body['mainlineEpoch'] ?? sessionMap?['mainlineEpoch'];
      final epoch = rawEpoch is num && rawEpoch.toInt() >= 0
          ? rawEpoch.toInt()
          : 0;
      final status = sessionMap?['status'] as String?;
      final observed = CrossSessionWakeupGate.computeObservedCompletedTurn(
        totalTurns: totalTurns,
        status: status,
      );
      if (childSid.trim().isNotEmpty && observed > 0) {
        _hostHandler.wakeupGate.recordObservation(
          parentSessionId: callerSessionId,
          childNodeId: nodeId,
          childSessionId: childSid,
          observedMainlineEpoch: epoch,
          observedTurnIndex: observed,
        );
        await acpdEngineBridge?.sendWakeupControl(
          action: 'observe',
          parentSessionId: callerSessionId,
          childNodeId: nodeId,
          childSessionId: childSid,
          observedMainlineEpoch: epoch,
          observedTurnIndex: observed,
        );
      }
    }
  }

  Future<void> _completeRemoteSyncDispatch({
    required String callerSessionId,
    required String dispatchId,
    required String nodeId,
    String? childSessionId,
    required bool completed,
    int? observedMainlineEpoch,
    int? observedTurnIndex,
  }) async {
    final parked = _hostHandler.wakeupGate.completeSyncDispatch(
      dispatchId: dispatchId,
      completed: completed,
      childNodeId: nodeId,
      childSessionId: childSessionId,
      observedMainlineEpoch: observedMainlineEpoch,
      observedTurnIndex: observedTurnIndex,
    );
    await acpdEngineBridge?.sendWakeupControl(
      action: 'complete_sync',
      parentSessionId: callerSessionId,
      dispatchId: dispatchId,
      completed: completed,
      childNodeId: nodeId,
      childSessionId: childSessionId,
      observedMainlineEpoch: observedMainlineEpoch,
      observedTurnIndex: observedTurnIndex,
    );
    if (parked != null) {
      await _hostHandler.deliverParkedChildCompleted(parked);
    }
  }

  /// Sends a cross-device `orchestration.send_to_session` request to [targetNodeId]
  /// and awaits its `orchestration.send_to_session.result`.
  Future<Map<String, Object?>> dispatchToRemoteSession({
    required String targetNodeId,
    required String prompt,
    String? callerSessionId,
    String? sessionId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    bool waitForTurn = false,
    int timeoutSec = 30,
    List<String> delegationChain = const <String>[],
    bool notifyParentOnComplete = false,
  }) => _transport.dispatchToRemoteSession(
    targetNodeId: targetNodeId,
    prompt: prompt,
    callerNodeId: localNodeId,
    callerSessionId: callerSessionId,
    sessionId: sessionId,
    projectId: projectId,
    workspacePath: workspacePath,
    agentId: agentId,
    title: title,
    waitForTurn: waitForTurn,
    timeoutSec: timeoutSec,
    delegationChain: delegationChain,
    notifyParentOnComplete: notifyParentOnComplete,
  );

  // ---------------------------------------------------------------------------
  // Catalog Pagination, Detail, Diff & Asset RPCs (ADR 0007)
  // ---------------------------------------------------------------------------

  /// Requests an older reverse-chronological catalog page for a remote session
  /// via `session.entries.page` governed by the single-flight page scheduler
  /// (`ADR 0007 §4.3`).
  Future<SessionEntriesPageResult> fetchRemoteSessionEntriesPage({
    required String nodeId,
    required String sessionId,
    CatalogPageCursor? beforeCursor,
    int? maxEntries = 60,
    HubPagePriority priority = HubPagePriority.activeHistoryPage,
    Duration? deadline,
  }) => _transport.fetchRemoteSessionEntriesPage(
    nodeId: nodeId,
    sessionId: sessionId,
    beforeCursor: beforeCursor,
    maxEntries: maxEntries,
    priority: priority,
    deadline: deadline,
  );

  /// Requests paginated entry or approval detail slices on demand via
  /// `session.entry.detail.get` (`ADR 0007 §4.5, §4.7`).
  Future<SessionEntryDetailResult> fetchRemoteSessionEntryDetail({
    required String nodeId,
    required String sessionId,
    required DetailTarget target,
    List<DetailKind>? kinds,
    DetailPageCursor? cursor,
    String? ifNoneMatchTag,
    HubPagePriority priority = HubPagePriority.activeEntryDetail,
    Duration? deadline,
    HubRelayCancellationToken? cancelToken,
  }) => _transport.fetchRemoteSessionEntryDetail(
    nodeId: nodeId,
    sessionId: sessionId,
    target: target,
    kinds: kinds,
    cursor: cursor,
    ifNoneMatchTag: ifNoneMatchTag,
    priority: priority,
    deadline: deadline,
    cancelToken: cancelToken,
  );

  /// Loads consolidated diffs on demand for a remote session via
  /// `session.diffs.read` (`ADR 0007 §3.2`).
  Future<SessionDiffsResult> fetchRemoteSessionDiffs({
    required String nodeId,
    required String sessionId,
    bool includeContent = true,
    int? maxCharsPerDiff,
  }) => _transport.fetchRemoteSessionDiffs(
    nodeId: nodeId,
    sessionId: sessionId,
    includeContent: includeContent,
    maxCharsPerDiff: maxCharsPerDiff,
  );

  /// Streams raw image/attachment bytes for an expanded `ImageAssetRef` over
  /// the HTTP binary channel (`GET /v1/nodes/{nodeId}/files/raw`).
  Future<HubRemoteFileBytesResult> fetchRemoteEntryAssetBytes({
    required String nodeId,
    required String sessionId,
    required String entryId,
    required String assetId,
    String? traceEntryId,
    int? maxWidth,
    String? ifNoneMatch,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
  }) => _transport.fetchRemoteEntryAssetBytes(
    nodeId: nodeId,
    sessionId: sessionId,
    entryId: entryId,
    assetId: assetId,
    traceEntryId: traceEntryId,
    maxWidth: maxWidth,
    ifNoneMatch: ifNoneMatch,
    timeout: timeout,
    cancelToken: cancelToken,
  );

  // ---------------------------------------------------------------------------
  // Turn Graph & Side-Branch Remote RPCs (ADR 0007)
  // ---------------------------------------------------------------------------

  /// Resets the remote session's linear mainline to [anchorEntryId] via
  /// `session.mainline.reset`.
  Future<MainlineResetOutcome?> resetRemoteMainline({
    required String nodeId,
    required String sessionId,
    required String anchorEntryId,
    bool includeAnchor = false,
    String? reason,
  }) => _turnGraphRpc.resetRemoteMainline(
    nodeId: nodeId,
    sessionId: sessionId,
    anchorEntryId: anchorEntryId,
    includeAnchor: includeAnchor,
    reason: reason,
  );

  /// Reverts the most recent remote mainline reset via `session.mainline.undo_reset`.
  Future<bool> undoRemoteMainlineReset({
    required String nodeId,
    required String sessionId,
  }) => _turnGraphRpc.undoRemoteMainlineReset(
    nodeId: nodeId,
    sessionId: sessionId,
  );

  /// Disposes a remote side branch's upstream ACP session via `session.branch.dispose`.
  Future<void> disposeRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  }) => _turnGraphRpc.disposeRemoteBranch(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
    agentProfileId: agentProfileId,
    reason: reason,
  );

  /// Fans out a prompt across 1–10 target models on a remote node via
  /// `session.branch.broadcast`.
  Future<List<SideBranch>> broadcastRemoteBranches({
    required String nodeId,
    required String sessionId,
    required String prompt,
    required List<BranchTargetSpec> targets,
    String? anchorEntryId,
    bool autoLand = false,
    BranchReturnPolicy? returnPolicy,
    int? maxRounds,
    int fanoutDepth = 0,
    int? directInsertMaxChars,
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
  }) => _turnGraphRpc.broadcastRemoteBranches(
    nodeId: nodeId,
    sessionId: sessionId,
    prompt: prompt,
    targets: targets,
    anchorEntryId: anchorEntryId,
    autoLand: autoLand,
    returnPolicy: returnPolicy,
    maxRounds: maxRounds,
    fanoutDepth: fanoutDepth,
    directInsertMaxChars: directInsertMaxChars,
    attachments: attachments,
  );

  /// Forks a single side branch on a remote node via `session.branch.fork`.
  Future<SideBranch?> forkRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String anchorEntryId,
    required String agentProfileId,
    String? prompt,
    String? title,
    String? worktreePath,
    bool bypassPermissions = false,
    bool autoLand = false,
    BranchReturnPolicy? returnPolicy,
    Map<String, String>? configOverrides,
    int fanoutDepth = 0,
  }) => _turnGraphRpc.forkRemoteBranch(
    nodeId: nodeId,
    sessionId: sessionId,
    anchorEntryId: anchorEntryId,
    agentProfileId: agentProfileId,
    prompt: prompt,
    title: title,
    worktreePath: worktreePath,
    bypassPermissions: bypassPermissions,
    autoLand: autoLand,
    returnPolicy: returnPolicy,
    configOverrides: configOverrides,
    fanoutDepth: fanoutDepth,
  );

  /// Lands a remote side branch onto `main` via `session.branch.land`.
  Future<BranchLandOutcome?> landRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    String? summaryText,
    int? directInsertMaxChars,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String? replaceSummaryEntryId,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization = false,
  }) => _turnGraphRpc.landRemoteBranch(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
    summaryText: summaryText,
    directInsertMaxChars: directInsertMaxChars,
    disposeUpstream: disposeUpstream,
    switchAdopted: switchAdopted,
    replaceSummaryEntryId: replaceSummaryEntryId,
    landedBy: landedBy,
    mergeGroupId: mergeGroupId,
    skipSummarization: skipSummarization,
  );

  /// Atomically lands multiple remote side branches in caller order via
  /// `session.branch.land_batch`.
  Future<BranchLandBatchOutcome?> landRemoteBranchesBatch({
    required String nodeId,
    required String sessionId,
    required List<String> branchIds,
    bool switchAdopted = false,
    Map<String, String>? summaryTexts,
    int? directInsertMaxChars,
    bool disposeUpstream = true,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization = false,
  }) => _turnGraphRpc.landRemoteBranchesBatch(
    nodeId: nodeId,
    sessionId: sessionId,
    branchIds: branchIds,
    switchAdopted: switchAdopted,
    summaryTexts: summaryTexts,
    directInsertMaxChars: directInsertMaxChars,
    disposeUpstream: disposeUpstream,
    landedBy: landedBy,
    mergeGroupId: mergeGroupId,
    skipSummarization: skipSummarization,
  );

  /// Soft-prunes a remote side branch via `session.branch.prune`.
  Future<bool> pruneRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    BranchDisposalReason reason = BranchDisposalReason.pruned,
  }) => _turnGraphRpc.pruneRemoteBranch(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
    reason: reason,
  );

  /// Pulls mainline delta, sibling summaries, and optional peer transcript from
  /// a remote node via `session.branch.peek`.
  Future<BranchPeekResult> peekRemoteBranch({
    required String nodeId,
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) => _turnGraphRpc.peekRemoteBranch(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
    sinceEntryId: sinceEntryId,
    includeSiblingSummaries: includeSiblingSummaries,
    readBranchId: readBranchId,
  );

  /// Sends a multi-turn follow-up prompt inside a remote side branch via
  /// `session.branch.send`.
  Future<bool> sendRemoteBranchPrompt({
    required String nodeId,
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) => _turnGraphRpc.sendRemoteBranchPrompt(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
    prompt: prompt,
    bypassPermissions: bypassPermissions,
  );

  /// Cancels an in-flight turn on a single remote side branch via
  /// `session.branch.cancel`.
  Future<bool> cancelRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) => _turnGraphRpc.cancelRemoteBranch(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
  );

  /// Updates Turn Graph metadata on a remote side branch via `session.branch.update`.
  Future<bool> updateRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    String? title,
    bool? pinned,
    List<String>? tags,
  }) => _turnGraphRpc.updateRemoteBranch(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
    title: title,
    pinned: pinned,
    tags: tags,
  );

  /// Restores a pruned remote side branch via `session.branch.restore`.
  Future<bool> restoreRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) => _turnGraphRpc.restoreRemoteBranch(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
  );

  // ---------------------------------------------------------------------------
  // Desktop Host-Role & Mirror-Store Frame Routing
  // ---------------------------------------------------------------------------

  void _attachRelayHubRouterLink() {
    final prev = _managedRelayChannel;
    if (prev != null) {
      unawaited(prev.markClosed(reason: 'relay_reconnected'));
    }
    final channel = CallbackHubFrameChannel(
      channelId: HostPeerRouter.relayHubLinkId,
      kind: HubTransportKind.relayWs,
      sendEnvelope: _transport.sendIfOpen,
      isOpen: () => !_disposed && isConnected,
    );
    _managedRelayChannel = channel;
    _hostPeerRouter.attachLink(
      channel,
      linkId: HostPeerRouter.relayHubLinkId,
      listenIncoming: false,
    );
    final cfg = _buildConnectionConfig();
    HubBinaryTransferChannel? binaryChannel;
    String? endpointLabel;
    if (cfg.hasPairing) {
      try {
        final baseUri = parseHubBaseUri(cfg.serverUrl);
        endpointLabel = baseUri.authority;
        binaryChannel = RelayWsBinaryTransferChannel(
          client: _hubClient,
          baseUri: baseUri,
          token: cfg.token,
        );
      } on HubRelayException {
        binaryChannel = null;
      }
    }
    final bound = HubBoundLink(
      frameChannel: channel,
      binaryChannel: binaryChannel,
      endpointLabel: endpointLabel,
    );
    _managedRelayFallbackLink = bound;
    _routeCoordinator.setFallbackLink(bound);
  }

  void _detachManagedRelayFallbackLink() {
    final prevChannel = _managedRelayChannel;
    _managedRelayChannel = null;
    _managedRelayFallbackLink = null;
    _routeCoordinator.setFallbackLink(null);
    if (prevChannel != null) {
      unawaited(prevChannel.markClosed(reason: 'relay_disconnected'));
    }
  }

  /// Returns the managed primary [HubClientTransport] Relay link without ever
  /// dialing a duplicate unmanaged WebSocket (`PLG-41`).
  Future<HubBoundLink> _ensureManagedRelayFallbackLink({
    Duration? timeout,
  }) async {
    if (_disposed) {
      throw const HubRelayException('HubRelayService has been disposed.');
    }
    final existing = _managedRelayFallbackLink;
    if (isConnected && existing != null && existing.isOpen) {
      return existing;
    }
    final connectFuture = connect();
    if (timeout != null) {
      await connectFuture.timeout(timeout);
    } else {
      await connectFuture;
    }
    final ready = _managedRelayFallbackLink;
    if (!isConnected || ready == null || !ready.isOpen) {
      throw HubRelayException(
        lastError ?? 'Failed to establish managed Relay Hub fallback link.',
      );
    }
    return ready;
  }

  Future<void> _syncPeerIdentityAndTrustOnConnect({
    required HubClientConnectionConfig config,
    required bool hadCachedPubKeyAtRegister,
  }) async {
    if (_disposed || !config.hasPairing) return;
    final deviceId = settingsService.settings.hubRelayDeviceId.trim().isNotEmpty
        ? settingsService.settings.hubRelayDeviceId.trim()
        : config.localNodeId.trim();
    if (deviceId.isEmpty) return;
    Uri baseUri;
    try {
      baseUri = parseHubBaseUri(config.serverUrl);
    } on HubRelayException {
      return;
    }
    final certFp = _resolveLocalDirectHints()?.certFingerprint;
    final summary = await _peerTrustSync.syncOnConnect(
      baseUri: baseUri,
      token: config.token,
      deviceId: deviceId,
      certFingerprint: certFp,
    );
    if (_disposed) return;
    if (summary.trustedPeersResult.status == TrustedPeersSyncStatus.synced) {
      unawaited(_directLanServer?.disconnectRevokedPeers());
      unawaited(_directIrohHost?.disconnectRevokedPeers());
    }
    await _syncDirectIrohHostLifecycle();
    if (!hadCachedPubKeyAtRegister &&
        summary.publishResult.publicKeyHex != null &&
        isConnected &&
        isRegisteredAsNode) {
      _hostHandler.sendNodeInventory();
    }
  }

  PeerDirectHints? _resolveLocalDirectHints() {
    final custom = _directHintsProvider?.call();
    final lan = _directLanServer?.currentDirectHints;
    final iroh = _directIrohHost?.currentDirectHints;
    if (custom == null && lan == null && iroh == null) return null;
    final merged = PeerDirectHints(
      lanAddrs: (custom != null && custom.lanAddrs.isNotEmpty)
          ? custom.lanAddrs
          : (lan?.lanAddrs ?? const <String>[]),
      irohEndpointId:
          custom?.irohEndpointId ?? iroh?.irohEndpointId ?? lan?.irohEndpointId,
      irohRelayUrl:
          custom?.irohRelayUrl ?? iroh?.irohRelayUrl ?? lan?.irohRelayUrl,
      certFingerprint: custom?.certFingerprint ?? lan?.certFingerprint,
    );
    return merged.isNotEmpty ? merged : null;
  }

  Future<void> _syncDirectIrohHostLifecycle() async {
    final irohHost = _directIrohHost;
    if (_disposed || irohHost == null) return;
    final s = settingsService.settings;
    final shouldRun = s.hubRelayEnabled && s.hubRelayShareLocalNode;
    if (shouldRun &&
        s.hasValidIrohRelayUrl &&
        _peerIdentityStore.cachedIdentity == null) {
      try {
        await _peerIdentityStore.loadOrCreate();
      } catch (err) {
        _log('Failed to load peer identity for Direct iroh host: $err');
      }
    }
    await irohHost.syncLifecycle(
      enabled: shouldRun,
      irohRelayUrl: s.irohRelayUrl,
    );
  }

  Future<void> _syncDirectLanServerLifecycle() async {
    final lanServer = _directLanServer;
    if (_disposed || lanServer == null) return;
    final shouldShare = settingsService.settings.hubRelayShareLocalNode;
    if (shouldShare) {
      if (!lanServer.isRunning) {
        try {
          await lanServer.start();
          if (!_disposed && isConnected && isRegisteredAsNode) {
            _hostHandler.sendNodeInventory();
            _scheduleTrustedPeersRefresh(
              reason: 'lan_server_started',
              bypassThrottle: true,
            );
          }
        } catch (err) {
          _log('Failed to start Direct LAN TLS server: $err');
        }
      }
    } else if (lanServer.isRunning) {
      await lanServer.stop(reason: 'sharing_disabled');
    }
  }

  void _checkForUnknownOnlinePeerKeys() {
    if (_disposed || !isConnected) return;
    final localPub = _peerIdentityStore.cachedIdentity?.publicKeyHex;
    final cache = _peerTrustSync.cache;
    for (final node in allNodes) {
      if (!node.online) continue;
      if (node.nodeId == localNodeId) continue;
      final pub = node.peerPublicKey?.trim() ?? '';
      if (pub.isEmpty || pub == localPub) continue;
      if (!cache.isPublicKeyTrusted(pub)) {
        _scheduleTrustedPeersRefresh(reason: 'unknown_online_peer_key');
        return;
      }
    }
  }

  void _scheduleTrustedPeersRefresh({
    required String reason,
    bool bypassThrottle = false,
  }) {
    if (_disposed || !isConnected) return;
    if (_autoTrustRefreshInFlight != null) return;
    final now = DateTime.now().toUtc();
    if (!bypassThrottle &&
        _lastAutoTrustRefreshAt != null &&
        now.difference(_lastAutoTrustRefreshAt!) <
            _autoTrustRefreshMinInterval) {
      return;
    }
    final config = _buildConnectionConfig();
    if (!config.hasPairing) return;
    _lastAutoTrustRefreshAt = now;
    _log('Scheduling trusted-peers sync ($reason)...');
    final future = _syncPeerIdentityAndTrustOnConnect(
      config: config,
      hadCachedPubKeyAtRegister: _peerIdentityStore.cachedIdentity != null,
    );
    _autoTrustRefreshInFlight = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_autoTrustRefreshInFlight, future)) {
          _autoTrustRefreshInFlight = null;
        }
      }),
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

  Future<HubFileTransferChunkResult> _handleDirectLanFileTransferChunk({
    required String nodeId,
    required String transferId,
    required int offset,
    required Uint8List chunkBytes,
    required bool isLast,
    required String linkId,
  }) async {
    final engine = acpdEngineBridge;
    if (engine == null || !engine.isAvailable) {
      throw const HubRelayException(
        'Embedded Rust ACP engine is unavailable on this host.',
        statusCode: HttpStatus.notImplemented,
        code: 'engine_unavailable',
      );
    }
    final corr = generateHubMessageId();
    final completer = Completer<HubFileTransferChunkResult>();
    late final StreamSubscription<Map<String, Object?>> sub;
    sub = engine.rawEvents.listen((rawEnv) {
      if ((rawEnv['correlationId'] as String?) != corr) return;
      final type = rawEnv['type'] as String? ?? '';
      final rawPayload = rawEnv['payload'];
      final payload = rawPayload is Map
          ? rawPayload.map((k, v) => MapEntry(k.toString(), v))
          : const <String, Object?>{};
      if (type == HubMessageType.ack) {
        if (!completer.isCompleted) {
          final receivedOffset = payload['receivedOffset'] is num
              ? (payload['receivedOffset']! as num).toInt()
              : offset + chunkBytes.length;
          completer.complete(
            HubFileTransferChunkResult(
              transferId:
                  (payload['transferId'] as String?)?.trim().isNotEmpty == true
                  ? (payload['transferId']! as String).trim()
                  : transferId,
              receivedOffset: receivedOffset,
            ),
          );
        }
      } else if (type == HubMessageType.error) {
        if (!completer.isCompleted) {
          completer.completeError(
            HubRelayException(
              (payload['message'] as String?) ??
                  'Direct LAN file chunk transfer failed.',
              statusCode: HttpStatus.badRequest,
              code: payload['code'] as String?,
            ),
          );
        }
      }
    });
    try {
      engine.forwardHubEnvelope(
        HubEnvelope(
          id: corr,
          correlationId: corr,
          type: HubMessageType.nodeFileTransferChunk,
          nodeId: nodeId,
          payload: <String, Object?>{
            'nodeId': nodeId,
            'transferId': transferId,
            'offset': offset,
            'dataBase64': base64Encode(chunkBytes),
            if (isLast) 'isLast': true,
          },
        ),
      );
      return await completer.future.timeout(const Duration(seconds: 15));
    } finally {
      await sub.cancel();
    }
  }

  void _handleDirectPeerInboundEnvelope(String linkId, HubEnvelope env) {
    if (_disposed) return;
    if (env.type == HubMessageType.nodeMcpCall) {
      final mcpToolName = (env.payload['toolName'] as String?)?.trim() ?? '';
      if (knowledgeMcpHandler != null &&
          knowledgeMcpHandler!.handlesTool(mcpToolName)) {
        _hostPeerRouter.recordInboundRequest(linkId, env);
        unawaited(_handleKnowledgeNodeMcpCall(env, mcpToolName, linkId: linkId));
        return;
      }
    }
    _hostHandler.dispatchHostEnvelope(env, linkId: linkId);
  }

  void _handleUnhandledEnvelope(HubEnvelope env) {
    if (_disposed) return;
    switch (env.type) {
      case HubMessageType.nodeMcpCall:
        final mcpToolName = (env.payload['toolName'] as String?)?.trim() ?? '';
        if (knowledgeMcpHandler != null &&
            knowledgeMcpHandler!.handlesTool(mcpToolName)) {
          _hostPeerRouter.recordInboundRequest(
            HostPeerRouter.relayHubLinkId,
            env,
          );
          unawaited(
            _handleKnowledgeNodeMcpCall(
              env,
              mcpToolName,
              linkId: HostPeerRouter.relayHubLinkId,
            ),
          );
        } else {
          _hostHandler.dispatchHostEnvelope(
            env,
            linkId: HostPeerRouter.relayHubLinkId,
          );
        }
      case KnowledgeMessageType.snapshotReq:
      case KnowledgeMessageType.patchesReq:
      case KnowledgeMessageType.patchCommitReq:
        knowledgeService?.handleHubEnvelope(env);
      case HubMessageType.sessionSnapshot:
        _mirrorStore.handleSessionSnapshot(env);
      case HubMessageType.sessionDelta:
        _mirrorStore.handleSessionDelta(env);
      case HubMessageType.approvalRequested ||
          HubMessageType.approvalRequestAlias:
        _mirrorStore.handleApprovalRequested(env);
      case HubMessageType.approvalResolved:
        _mirrorStore.handleApprovalResolved(env);
      default:
        _hostHandler.dispatchHostEnvelope(
          env,
          linkId: HostPeerRouter.relayHubLinkId,
        );
    }
  }

  Future<void> _handleKnowledgeNodeMcpCall(
    HubEnvelope env,
    String toolName, {
    String linkId = HostPeerRouter.relayHubLinkId,
  }) async {
    final corr = env.correlationId ?? env.id;
    try {
      final rawArgs = env.payload['args'];
      final args = rawArgs is Map
          ? rawArgs.map((k, v) => MapEntry(k.toString(), v))
          : const <String, Object?>{};
      final callerSessionId = (env.payload['callerSessionId'] as String?)
          ?.trim();
      final resp = await knowledgeMcpHandler!.handleToolCall(
        toolName: toolName,
        args: args,
        callerSessionId: callerSessionId != null && callerSessionId.isNotEmpty
            ? callerSessionId
            : null,
      );
      if (resp == null) {
        _hostPeerRouter.routeOutbound(
          HubEnvelope(
            type: HubMessageType.error,
            correlationId: corr,
            payload: <String, Object?>{
              'code': 'unknown_tool',
              'message': 'Unknown Polyglot taxonomy MCP tool: $toolName',
            },
          ),
          targetLinkId: linkId,
        );
        return;
      }
      _hostPeerRouter.routeOutbound(
        HubEnvelope(
          type: HubMessageType.ack,
          nodeId: localNodeId.isNotEmpty ? localNodeId : null,
          correlationId: corr,
          payload: <String, Object?>{
            'ok': resp.isSuccess,
            'statusCode': resp.statusCode,
            'body': resp.body,
          },
        ),
        targetLinkId: linkId,
      );
    } catch (error) {
      _hostPeerRouter.routeOutbound(
        HubEnvelope(
          type: HubMessageType.error,
          correlationId: corr,
          payload: <String, Object?>{
            'code': 'internal_error',
            'message': 'Taxonomy MCP tool "$toolName" failed: $error',
          },
        ),
        targetLinkId: linkId,
      );
    }
  }

  HubClientConnectionConfig _buildConnectionConfig() {
    final s = settingsService.settings;
    return HubClientConnectionConfig(
      serverUrl: s.hubRelayUrl,
      token: s.hubRelayToken,
      localNodeId: localNodeId,
      localDeviceName: localDeviceName,
      registerAsNode: s.hubRelayShareLocalNode,
    );
  }

  Map<String, Object?> _buildHeartbeatPayload(String nodeId) {
    var activeCount = 0;
    var runningCount = 0;
    try {
      final sessions = getSessionManager().sessions;
      activeCount = sessions.length;
      runningCount = sessions
          .where((s) => s.state.status.name == 'running')
          .length;
    } catch (_) {
      // Ignore if session manager is not attached yet.
    }
    return <String, Object?>{
      'nodeId': nodeId,
      'status': 'online',
      'activeSessionCount': activeCount,
      'runningSessionCount': runningCount,
    };
  }

  void _resubscribeActiveMirrors() {
    final activeMirrors = _mirrorStore.remoteMirrors.values
        .where((m) => m.isSubscribed)
        .toList(growable: false);
    for (var i = 0; i < activeMirrors.length; i++) {
      final mirror = activeMirrors[i];
      final key = mirrorKey(mirror.nodeId, mirror.sessionId);
      final priority =
          (_activeRemoteSessionKey != null
              ? key == _activeRemoteSessionKey
              : i == 0)
          ? HubPagePriority.activeSnapshot
          : HubPagePriority.backgroundResync;
      try {
        subscribeRemoteSession(
          mirror.nodeId,
          mirror.sessionId,
          trigger: HubSubscribeTrigger.auto,
          priority: priority,
        );
      } catch (err) {
        _log(
          'Failed to resubscribe mirror ${mirror.nodeId}/${mirror.sessionId}: $err',
        );
      }
    }
  }

  String _defaultDeviceName() {
    try {
      final host = Platform.localHostname.trim();
      if (host.isNotEmpty) return host;
    } catch (_) {
      // Ignore platform hostname read errors.
    }
    return 'Polyglot Desktop';
  }

  void _notifyIfAlive() {
    if (!_disposed) notifyListeners();
  }

  void _log(String message) {
    if (_disposed) return;
    logBuffer?.add(LogSource.app, '[RelayHub] $message', tag: 'relay');
  }

  @override
  void dispose() {
    _disposed = true;
    final lanServer = _directLanServer;
    if (lanServer != null) {
      unawaited(
        _ownsDirectLanServer
            ? lanServer.dispose()
            : lanServer.stop(reason: 'hub_relay_disposed'),
      );
    }
    final irohHost = _directIrohHost;
    if (irohHost != null) {
      unawaited(
        _ownsDirectIrohHost
            ? irohHost.dispose()
            : irohHost.stop(reason: 'hub_relay_disposed'),
      );
    }
    _detachManagedRelayFallbackLink();
    _transport.dispose();
    _hostHandler.dispose();
    if (_ownsHostPeerRouter) {
      _hostPeerRouter.dispose();
    }
    if (_ownsRouteCoordinator) {
      unawaited(_routeCoordinator.dispose(closeFallbackLink: true));
    }
    _mirrorStore.dispose();
    for (final a in _remoteShellAssistants.values) {
      a.dispose();
    }
    _remoteShellAssistants.clear();
    _remoteSkillsCache.clear();
    _remoteSkillsInFlight.clear();
    super.dispose();
  }
}

/// Guarded [HubTransportConnector] for [HubTransportKind.relayWs] that reuses
/// [HubRelayService]'s managed [HubClientTransport] WebSocket rather than
/// dialing a duplicate unmanaged socket (`PLG-41`).
final class _ManagedRelayFallbackConnector implements HubTransportConnector {
  const _ManagedRelayFallbackConnector({
    required this._canConnectCheck,
    required this._ensureFallbackLink,
  });

  final bool Function() _canConnectCheck;
  final Future<HubBoundLink> Function({Duration? timeout}) _ensureFallbackLink;

  @override
  HubTransportKind get kind => HubTransportKind.relayWs;

  @override
  bool canConnect(PeerRouteCandidate candidate) => _canConnectCheck();

  @override
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  }) => _ensureFallbackLink(timeout: timeout);
}
