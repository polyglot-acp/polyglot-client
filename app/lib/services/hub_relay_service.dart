import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../agents/agent_registry.dart';
import '../agents/composer_attachment.dart';
import '../infra/diagnostics_bundle.dart';
import '../infra/file_preview_loader.dart';
import '../infra/hub_protocol.dart';
import '../infra/hub_sync.dart';
import '../infra/log_buffer.dart';
import '../infra/polyglot_local_api_server.dart';
import '../session/hub_session_mapper.dart';
import '../session/session_controller.dart';
import '../session/transcript_models.dart';
import 'acpd_engine_bridge.dart';
import 'app_settings.dart';
import 'local_api_service.dart';
import 'relay/relay_host_handler.dart';
import 'relay/relay_mirror_store.dart';
import 'relay/relay_models.dart';
import 'shell_assistant_service.dart';
import 'skills_registry.dart';
import 'workspace_service.dart';

export 'relay/relay_models.dart';

/// Event-driven M6.1 C2C Relay Hub connector bridging this Polyglot desktop
/// instance with a self-hosted `polyglot-server` over Polyglot Node/Hub Protocol v1.
///
/// Coordinates connection lifecycle, peer Node presence, and outbound client
/// RPCs while delegating host-side (Node role) streaming & RPC execution to
/// [RelayHostHandler] and client-side session mirroring to [RelayMirrorStore].
final class HubRelayService extends ChangeNotifier {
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
    HubRelayClient? client,
    String? appVersionOverride,
    this.heartbeatInterval = const Duration(seconds: 25),
    this.heartbeatTimeout = const Duration(seconds: 12),
    this.initialReconnectDelay = const Duration(seconds: 2),
    this.maxReconnectDelay = const Duration(seconds: 30),
    this.autoReconnect = true,
  }) : _client = client ?? const HubRelayClient(),
       _appVersion = appVersionOverride ?? DiagnosticsBundleBuilder.appVersion {
    _mirrorStore = RelayMirrorStore(
      agentRegistry: agentRegistry,
      isConnected: () => isConnected,
      findKnownSessionHeader: _findKnownSessionHeader,
      findKnownRemoteAgent: _findKnownRemoteAgent,
      onSendPrompt: sendRemotePrompt,
      onCancelTurn: cancelRemoteTurn,
      onDecideApproval: decideRemoteApproval,
      onSetSessionConfig: setRemoteSessionConfig,
      onSwitchProvider: switchRemoteSessionProvider,
      onCompactSession: compactRemoteSession,
      onControlQueue: controlRemoteQueue,
      onRunShellCommand: runRemoteShellCommand,
      onFetchEntriesPage: fetchRemoteSessionEntriesPage,
      onResubscribe: subscribeRemoteSession,
      onChanged: _notifyIfAlive,
      onHeaderUpdated: _upsertKnownRemoteSession,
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
      isRegisteredAsNode: () => _isRegisteredAsNode,
      getLocalNodeId: () => localNodeId,
      getLocalDeviceName: () => localDeviceName,
      sendEnvelope: _sendIfOpen,
    );
  }

  final SettingsService settingsService;
  final WorkspaceService workspaceService;
  final AgentRegistry agentRegistry;
  final SessionManager Function() getSessionManager;
  final PolyglotLocalApiService? localApiService;
  final ShellAssistantService? shellAssistant;
  final SkillsRegistry? skillsRegistry;
  final LogBuffer? logBuffer;
  final AcpdEngineBridge? acpdEngineBridge;
  final HubRelayClient _client;
  final String _appVersion;
  final Duration heartbeatInterval;
  final Duration heartbeatTimeout;
  final Duration initialReconnectDelay;
  final Duration maxReconnectDelay;
  final bool autoReconnect;

  static const int _kMaxRemoteFileCacheEntries = 24;

  late final RelayMirrorStore _mirrorStore;
  late final RelayHostHandler _hostHandler;
  final PromptIdempotencyTracker _promptIdempotency =
      PromptIdempotencyTracker();

  final Map<String, RemoteShellAssistantProvider> _remoteShellAssistants =
      <String, RemoteShellAssistantProvider>{};
  final Map<String, RemoteNodeSkillsSnapshot> _remoteSkillsCache =
      <String, RemoteNodeSkillsSnapshot>{};
  final Map<String, Future<RemoteNodeSkillsSnapshot>> _remoteSkillsInFlight =
      <String, Future<RemoteNodeSkillsSnapshot>>{};
  final LinkedHashMap<String, HubRemoteFileReadResult> _remoteFileCache =
      LinkedHashMap<String, HubRemoteFileReadResult>();

  HubRelayConnectionState _connectionState =
      HubRelayConnectionState.disconnected;
  String? _lastError;
  HubHealthInfo? _lastHealth;
  HubWebSocketConnection? _connection;
  StreamSubscription<HubEnvelope>? _incomingSub;
  Timer? _heartbeatTimer;
  Timer? _heartbeatWatchdogTimer;
  Timer? _reconnectTimer;
  String? _pendingHeartbeatId;
  DateTime? _lastHeartbeatAckAt;
  int _reconnectAttempts = 0;
  bool _connectInFlight = false;
  bool _isRegisteredAsNode = false;
  bool _disposed = false;
  bool _intentionalDisconnect = false;

  List<HubNodeInfo> _nodes = const <HubNodeInfo>[];
  final Map<String, Completer<Map<String, Object?>>> _dispatchWaiters =
      <String, Completer<Map<String, Object?>>>{};
  final Map<String, Completer<Map<String, Object?>>> _ackWaiters =
      <String, Completer<Map<String, Object?>>>{};

  HubRelayConnectionState get connectionState => _connectionState;
  bool get isConnected =>
      _connectionState == HubRelayConnectionState.connected &&
      _connection != null &&
      !_connection!.isClosed;
  bool get isRegisteredAsNode => _isRegisteredAsNode;
  String? get lastError => _lastError;
  HubHealthInfo? get lastHealth => _lastHealth;
  DateTime? get lastHeartbeatAckAt => _lastHeartbeatAckAt;

  /// Effective local Node ID advertised when sharing this desktop.
  String get localNodeId {
    final s = settingsService.settings;
    if (s.hubRelayNodeId.isNotEmpty) return s.hubRelayNodeId;
    if (s.hubRelayDeviceId.isNotEmpty) return s.hubRelayDeviceId;
    return '';
  }

  /// Friendly display name of this desktop for cross-device prompt attribution.
  String get localDeviceName {
    final configured = settingsService.settings.hubRelayDeviceName.trim();
    if (configured.isNotEmpty) return configured;
    return _defaultDeviceName();
  }

  /// All online Nodes reported by the Hub (including this desktop when registered).
  List<HubNodeInfo> get allNodes => _nodes;

  /// Online peer Nodes excluding this desktop's own [localNodeId].
  List<HubNodeInfo> get remoteNodes {
    final selfId = localNodeId;
    if (selfId.isEmpty) return _nodes;
    return _nodes.where((n) => n.nodeId != selfId).toList(growable: false);
  }

  /// Looks up a known online [HubNodeInfo] by [nodeId].
  HubNodeInfo? nodeById(String nodeId) {
    for (final node in _nodes) {
      if (node.nodeId == nodeId) return node;
    }
    return null;
  }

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
    final s = settingsService.settings;
    if (s.hubRelayEnabled && s.hasHubRelayPairing) {
      await connect();
    }
  }

  // ---------------------------------------------------------------------------
  // Pairing & WebSocket lifecycle
  // ---------------------------------------------------------------------------

  /// Checks `/v1/health` against [serverUrl] without requiring pairing.
  Future<HubHealthInfo> testConnection(String serverUrl) async {
    final baseUri = parseHubBaseUri(serverUrl);
    final health = await _client.checkHealth(baseUri);
    _lastHealth = health;
    _lastError = null;
    _notifyIfAlive();
    return health;
  }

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
    final trimmedCode = pairingCode.trim();
    if (trimmedCode.isEmpty) {
      throw const HubRelayException('Pairing code cannot be empty.');
    }
    final effectiveName = (deviceName != null && deviceName.trim().isNotEmpty)
        ? deviceName.trim()
        : _defaultDeviceName();

    _setError(null);
    final paired = await _client.pair(
      baseUri,
      pairingCode: trimmedCode,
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
  Future<void> connect() =>
      _connectInternal(preserveMirrors: false, isAutoReconnect: false);

  Future<void> _connectInternal({
    required bool preserveMirrors,
    required bool isAutoReconnect,
  }) async {
    if (_disposed) return;
    if (isAutoReconnect && (_intentionalDisconnect || _connectInFlight)) return;
    attachSessionManager();

    final s = settingsService.settings;
    if (!s.hasHubRelayPairing) {
      _setState(
        HubRelayConnectionState.error,
        error: 'Relay Hub is not paired yet.',
      );
      return;
    }

    _connectInFlight = true;
    _cancelReconnectTimer();
    try {
      await _teardownTransport(
        intentional: false,
        clearError: !isAutoReconnect,
        preserveMirrors: preserveMirrors,
      );
      if (_disposed) return;

      Uri baseUri;
      try {
        baseUri = parseHubBaseUri(s.hubRelayUrl);
      } on HubRelayException catch (err) {
        _setState(HubRelayConnectionState.error, error: err.message);
        return;
      }

      _intentionalDisconnect = false;
      _setState(HubRelayConnectionState.connecting, error: null);

      try {
        final conn = await _client.connectWebSocket(
          baseUri,
          token: s.hubRelayToken,
        );
        if (_disposed || _intentionalDisconnect) {
          await conn.close();
          return;
        }
        _connection = conn;
        _reconnectAttempts = 0;
        _incomingSub = conn.incoming.listen(
          _handleIncomingEnvelope,
          onError: (Object err) {
            _log('WebSocket frame error: $err');
          },
          onDone: () => _handleSocketClosed(conn),
        );

        _setState(HubRelayConnectionState.connected, error: null);
        _log(
          isAutoReconnect
              ? 'Reconnected to Relay Hub at $baseUri'
              : 'Connected to Relay Hub at $baseUri',
        );

        if (s.hubRelayShareLocalNode) {
          _hostHandler.sendNodeRegister();
          _isRegisteredAsNode = true;
          _startHeartbeatLoop();
        }
        await refreshNodes();
        if (preserveMirrors && isConnected) {
          _resubscribeActiveMirrors();
        }
      } on HubRelayException catch (err) {
        _log('Relay Hub connection failed: ${err.message}');
        _setState(HubRelayConnectionState.error, error: err.message);
        final isAuthFailure =
            err.statusCode == HttpStatus.unauthorized ||
            err.statusCode == HttpStatus.forbidden;
        if (!isAuthFailure) {
          _scheduleReconnect();
        }
      } catch (err) {
        _log('Relay Hub connection failed: $err');
        _setState(HubRelayConnectionState.error, error: err.toString());
        _scheduleReconnect();
      }
    } finally {
      _connectInFlight = false;
    }
  }

  /// Closes the WebSocket connection cleanly and detaches local streaming hooks.
  Future<void> disconnect({bool clearError = false}) async {
    _intentionalDisconnect = true;
    _reconnectAttempts = 0;
    _cancelReconnectTimer();
    await _teardownTransport(
      intentional: true,
      clearError: clearError,
      preserveMirrors: false,
    );
  }

  Future<void> _teardownTransport({
    required bool intentional,
    required bool clearError,
    required bool preserveMirrors,
  }) async {
    _stopHeartbeatTimers();
    _hostHandler.clearTrackers();
    _isRegisteredAsNode = false;

    final sub = _incomingSub;
    _incomingSub = null;
    await sub?.cancel();

    final conn = _connection;
    _connection = null;
    await conn?.close();

    if (!preserveMirrors) {
      _nodes = const <HubNodeInfo>[];
      _mirrorStore.clearMirrors();
      _promptIdempotency.clear();
    }
    _failPendingDispatches('Disconnected from Relay Hub.');

    if (intentional && !_disposed) {
      _setState(
        HubRelayConnectionState.disconnected,
        error: clearError ? null : _lastError,
      );
    }
  }

  /// Disconnects and wipes the persisted device token/node pairing.
  Future<void> unpair() async {
    await disconnect(clearError: true);
    await settingsService.clearHubRelayPairing();
    _lastHealth = null;
    _notifyIfAlive();
  }

  /// Refreshes the online Nodes snapshot once via `GET /v1/nodes`.
  Future<List<HubNodeInfo>> refreshNodes() async {
    final s = settingsService.settings;
    if (!s.hasHubRelayPairing) return const <HubNodeInfo>[];
    try {
      final baseUri = parseHubBaseUri(s.hubRelayUrl);
      final fetched = await _client.listNodes(baseUri, token: s.hubRelayToken);
      if (_disposed) return const <HubNodeInfo>[];
      _nodes = List<HubNodeInfo>.unmodifiable(fetched);
      _notifyIfAlive();
      return _nodes;
    } catch (err) {
      _log('Failed to refresh nodes: $err');
      return _nodes;
    }
  }

  /// Mints a new single-use pairing code on the Hub so another device can pair
  /// without restarting `polyglot-server`.
  Future<HubPairingCodeResponse> mintPairingCode({
    int ttlSeconds = 600,
    String? label,
  }) async {
    final s = settingsService.settings;
    if (!s.hasHubRelayPairing) {
      throw const HubRelayException('Relay Hub is not paired yet.');
    }
    final baseUri = parseHubBaseUri(s.hubRelayUrl);
    final resp = await _client.mintPairingCode(
      baseUri,
      token: s.hubRelayToken,
      ttlSeconds: ttlSeconds,
      label: label,
    );
    _log('Minted pairing code for another device (expires ${resp.expiresAt})');
    return resp;
  }

  /// Toggles sharing this desktop as a Node on the currently connected Hub.
  Future<void> setShareLocalNode(bool share) async {
    await settingsService.setHubRelayConfig(shareLocalNode: share);
    if (isConnected) {
      await connect();
    }
  }

  // ---------------------------------------------------------------------------
  // Outbound Client RPCs (session control, shell L1/L2, skills, file preview)
  // ---------------------------------------------------------------------------

  /// Subscribes to live snapshots, deltas, and approvals for a remote session.
  void subscribeRemoteSession(String nodeId, String sessionId) {
    final conn = _requireConnection();
    final fromSeq = _mirrorStore.markSubscribed(nodeId, sessionId);
    conn.send(
      HubEnvelope(
        type: HubMessageType.sessionSubscribe,
        nodeId: nodeId,
        payload: <String, Object?>{
          'nodeId': nodeId,
          'sessionId': sessionId,
          'fromSeq': ?fromSeq,
        },
      ),
    );
  }

  /// Unsubscribes from a remote session.
  void unsubscribeRemoteSession(String nodeId, String sessionId) {
    _mirrorStore.removeMirror(nodeId, sessionId);
    _sendIfOpen(
      HubEnvelope(
        type: HubMessageType.sessionUnsubscribe,
        nodeId: nodeId,
        payload: <String, Object?>{'nodeId': nodeId, 'sessionId': sessionId},
      ),
    );
  }

  /// Sends a prompt to a remote session on [nodeId] with a stable
  /// `clientMessageId` for weak-network retry idempotency.
  void sendRemotePrompt({
    required String nodeId,
    required String sessionId,
    required String prompt,
    String dispatchMode = 'normal',
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt = false,
    String? clientMessageId,
  }) {
    final conn = _requireConnection();
    final trimmed = prompt.trim();
    if (trimmed.isEmpty && attachments.isEmpty && !forceInterrupt) return;
    final pending = _promptIdempotency.register(
      nodeId: nodeId,
      sessionId: sessionId,
      prompt: trimmed,
      dispatchMode: dispatchMode,
      explicitClientMessageId: clientMessageId,
    );
    conn.send(
      HubEnvelope(
        type: HubMessageType.promptSend,
        nodeId: nodeId,
        payload: <String, Object?>{
          'nodeId': nodeId,
          'sessionId': sessionId,
          'prompt': trimmed,
          if (attachments.isNotEmpty)
            'attachments': attachments
                .map((a) => a.toJson())
                .toList(growable: false),
          'dispatchMode': dispatchMode,
          'clientMessageId': pending.clientMessageId,
          'senderDeviceName': localDeviceName,
          if (configOverrides != null && configOverrides.isNotEmpty)
            'configOverrides': configOverrides,
          if (restoreConfigAfterTurn != null &&
              restoreConfigAfterTurn.isNotEmpty)
            'restoreConfigAfterTurn': restoreConfigAfterTurn,
          if (forceInterrupt) 'forceInterrupt': true,
        },
      ),
    );
  }

  /// Cancels the active turn on a remote session.
  void cancelRemoteTurn({required String nodeId, required String sessionId}) {
    _sendIfOpen(
      HubEnvelope(
        type: HubMessageType.promptCancel,
        nodeId: nodeId,
        payload: <String, Object?>{'nodeId': nodeId, 'sessionId': sessionId},
      ),
    );
  }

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
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.promptQueueControl,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'action': action,
        if (itemId != null && itemId.isNotEmpty) 'itemId': itemId,
        'text': ?text,
        'workflowModeName': ?workflowModeName,
        if (pauseReason != null && pauseReason.isNotEmpty)
          'pauseReason': pauseReason,
      },
    );
    await _sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out updating remote prompt queue.',
    );
  }

  /// Submits a single-winner decision for a remote pending approval.
  void decideRemoteApproval({
    required String approvalId,
    required HubApprovalOutcome outcome,
    String? nodeId,
    String? sessionId,
  }) {
    final conn = _requireConnection();
    conn.send(
      HubEnvelope(
        type: HubMessageType.approvalDecide,
        nodeId: nodeId,
        payload: <String, Object?>{
          'approvalId': approvalId,
          if (nodeId != null && nodeId.isNotEmpty) 'nodeId': nodeId,
          if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
          'outcome': outcome.toJson(),
        },
      ),
    );
  }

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
    bool select = false,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionCreate,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
        if (agentId != null && agentId.isNotEmpty) 'agentId': agentId,
        if (title != null && title.isNotEmpty) 'title': title,
        if (modelId != null && modelId.isNotEmpty) 'modelId': modelId,
        if (thoughtLevel != null && thoughtLevel.isNotEmpty)
          'thoughtLevel': thoughtLevel,
        if (modeId != null && modeId.isNotEmpty) 'modeId': modeId,
        'select': select,
      },
    );
    final ackPayload = await _sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out creating remote session.',
    );
    final rawSession = ackPayload['session'];
    if (rawSession is! Map) {
      throw const HubRelayException(
        'Remote node did not return created session metadata.',
      );
    }
    final created = HubRemoteSession.fromJson(
      rawSession.map((k, v) => MapEntry(k.toString(), v)),
      fallbackNodeId: nodeId,
    );
    _upsertKnownRemoteSession(nodeId, created);
    return created;
  }

  /// Sends a `session.config.set` request (`model`, `thought_level`, `mode`,
  /// or any ACP config option ID) to a remote session on [nodeId].
  Future<void> setRemoteSessionConfig({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionConfigSet,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'configId': configId,
        'value': value,
      },
    );
    await _sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out updating remote session config.',
    );
  }

  /// Sends a `session.compact` request to compact a remote session on [nodeId].
  Future<void> compactRemoteSession({
    required String nodeId,
    required String sessionId,
    String? instructions,
    String trigger = 'manual',
  }) async {
    final trimmed = instructions?.trim();
    final env = HubEnvelope(
      type: HubMessageType.sessionCompact,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        if (trimmed != null && trimmed.isNotEmpty) 'instructions': trimmed,
        'trigger': trigger,
      },
    );
    await _sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out starting remote session compaction.',
    );
  }

  /// Requests an older reverse-chronological page of transcript entries for a
  /// remote session via `session.entries.page`.
  Future<RemoteSessionEntriesPage> fetchRemoteSessionEntriesPage({
    required String nodeId,
    required String sessionId,
    int? beforeSeq,
    int limit = 60,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionEntriesPage,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'beforeSeq': ?beforeSeq,
        'limit': limit.clamp(1, 200),
      },
    );
    final ackPayload = await _sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out loading earlier remote messages.',
    );
    final rawList = ackPayload['entries'];
    final rawEntries = <Map<String, Object?>>[];
    final parsedEntries = <HubRemoteTranscriptEntry>[];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map) {
          final map = item.map((k, v) => MapEntry(k.toString(), v));
          rawEntries.add(map);
          parsedEntries.add(HubRemoteTranscriptEntry.fromJson(map));
        }
      }
    }
    final oldestSeq = ackPayload['oldestSeq'] is num
        ? (ackPayload['oldestSeq']! as num).toInt()
        : null;
    final totalEntryCount = ackPayload['totalEntryCount'] is num
        ? (ackPayload['totalEntryCount']! as num).toInt()
        : null;
    return RemoteSessionEntriesPage(
      entries: List<HubRemoteTranscriptEntry>.unmodifiable(parsedEntries),
      rawEntries: List<Map<String, Object?>>.unmodifiable(rawEntries),
      hasMoreBefore: ackPayload['hasMoreBefore'] == true,
      oldestSeq: oldestSeq,
      totalEntryCount: totalEntryCount,
    );
  }

  static const int maxUploadFileBytes = 50 * 1024 * 1024;
  static const int defaultUploadChunkBytes = 512 * 1024;
  static const int maxUploadChunkBytes = 2 * 1024 * 1024;
  static const int maxUploadChunkRetries = 2;

  static bool _isRetryableTransferError(Object err) {
    if (err is HubRelayCancelledException) return false;
    if (err is HubRelayException) {
      final code = err.statusCode;
      return code == 408 ||
          code == 429 ||
          code == 502 ||
          code == 503 ||
          code == 504;
    }
    return false;
  }

  /// Generates a unique `xfer_...` transfer identifier for resumable uploads.
  static String generateTransferId() => generateHubTransferId();

  /// Uploads local file/image bytes to a remote peer node via the canonical
  /// `node.file.transfer.*` chunked relay protocol (`init` → HTTP `PUT chunks`
  /// with quadratic retry & resume → `commit`), returning the staged remote
  /// file metadata.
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
  }) async {
    if (bytes.length > maxUploadFileBytes) {
      final mb = (maxUploadFileBytes / (1024 * 1024)).toStringAsFixed(0);
      throw HubRelayException(
        'File "$filename" exceeds the $mb MB upload limit.',
      );
    }
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }
    _requireConnection();
    final s = settingsService.settings;
    if (!s.hasHubRelayPairing) {
      throw const HubRelayException('Relay Hub is not paired yet.');
    }
    final baseUri = parseHubBaseUri(s.hubRelayUrl);
    final token = s.hubRelayToken;

    final effectiveTransferId =
        (transferId != null && transferId.trim().isNotEmpty)
        ? transferId.trim()
        : generateTransferId();
    onProgress?.call(0);

    final initPayload = await _sendCorrelatedRpc(
      HubEnvelope(
        type: HubMessageType.nodeFileTransferInit,
        nodeId: nodeId,
        payload: <String, Object?>{
          'nodeId': nodeId,
          'transferId': effectiveTransferId,
          'filename': filename.trim().isEmpty ? 'attachment.bin' : filename,
          'byteSize': bytes.length,
          if (mimeType != null && mimeType.trim().isNotEmpty)
            'mimeType': mimeType.trim(),
          if (sessionId != null && sessionId.trim().isNotEmpty)
            'sessionId': sessionId.trim(),
          if (workspacePath != null && workspacePath.trim().isNotEmpty)
            'workspacePath': workspacePath.trim(),
          'targetScope': 'staging',
          'preferredTransport': 'relay_chunked',
        },
      ),
      timeoutMessage: 'Timed out initializing remote file transfer.',
    );
    final init = HubFileTransferInitResult.fromJson(initPayload);
    if (init.alreadyCommitted && init.file != null) {
      onProgress?.call(100);
      return init.file!;
    }
    if (bytes.length > init.maxBytes) {
      final mb = (init.maxBytes / (1024 * 1024)).toStringAsFixed(0);
      throw HubRelayException(
        'File "$filename" exceeds remote node limit ($mb MB).',
      );
    }

    final chunkSize =
        (init.chunkSize > 0 ? init.chunkSize : defaultUploadChunkBytes).clamp(
          16 * 1024,
          maxUploadChunkBytes,
        );
    var offset = init.resumeOffset.clamp(0, bytes.length);
    if (bytes.isNotEmpty && offset > 0) {
      onProgress?.call(((offset * 100) ~/ bytes.length).clamp(0, 99));
    }

    while (offset < bytes.length) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      final end = (offset + chunkSize).clamp(offset, bytes.length);
      final slice = bytes.sublist(offset, end);
      final isLast = end >= bytes.length;

      var attempt = 0;
      late HubFileTransferChunkResult chunkAck;
      while (true) {
        try {
          chunkAck = await _client.uploadFileTransferChunk(
            baseUri: baseUri,
            token: token,
            nodeId: nodeId,
            transferId: effectiveTransferId,
            offset: offset,
            chunkBytes: slice,
            isLast: isLast,
            cancelToken: cancelToken,
          );
          break;
        } catch (err) {
          if (attempt >= maxUploadChunkRetries ||
              !_isRetryableTransferError(err)) {
            rethrow;
          }
          attempt += 1;
          final delayMs = 300 * attempt * attempt;
          await Future<void>.delayed(Duration(milliseconds: delayMs));
          if (cancelToken?.isCancelled == true) {
            throw const HubRelayCancelledException();
          }
        }
      }
      offset = chunkAck.receivedOffset > end ? chunkAck.receivedOffset : end;
      onProgress?.call(((offset * 100) ~/ bytes.length).clamp(0, 99));
    }

    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }

    final commitPayload = await _sendCorrelatedRpc(
      HubEnvelope(
        type: HubMessageType.nodeFileTransferCommit,
        nodeId: nodeId,
        payload: <String, Object?>{
          'nodeId': nodeId,
          'transferId': effectiveTransferId,
        },
      ),
      timeoutMessage: 'Timed out committing remote file transfer.',
    );
    final rawFile = commitPayload['file'];
    if (rawFile is! Map) {
      throw const HubRelayException(
        'Remote node did not return staged file metadata on commit.',
      );
    }
    onProgress?.call(100);
    return HubFileTransferResultFile.fromJson(
      rawFile.map((k, v) => MapEntry(k.toString(), v)),
    );
  }

  /// Best-effort cancellation notification for an aborted remote file transfer.
  Future<void> abortRemoteFileTransfer({
    required String nodeId,
    required String transferId,
    String? reason,
  }) async {
    if (!isConnected || transferId.trim().isEmpty) return;
    try {
      await _sendCorrelatedRpc(
        HubEnvelope(
          type: HubMessageType.nodeFileTransferAbort,
          nodeId: nodeId,
          payload: <String, Object?>{
            'nodeId': nodeId,
            'transferId': transferId.trim(),
            if (reason != null && reason.trim().isNotEmpty)
              'reason': reason.trim(),
          },
        ),
        timeoutMessage: 'Timed out aborting remote file transfer.',
      );
    } catch (_) {
      // Best-effort cleanup.
    }
  }
  /// Requests an in-thread ACP provider handoff on a remote session on [nodeId].
  Future<HubRemoteSession?> switchRemoteSessionProvider({
    required String nodeId,
    required String sessionId,
    required String targetAgentId,
    String? targetModelId,
    String? targetThoughtLevel,
    String? targetModeId,
    String? summaryNote,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionSwitchProvider,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'targetAgentId': targetAgentId,
        if (targetModelId != null && targetModelId.trim().isNotEmpty)
          'targetModelId': targetModelId.trim(),
        if (targetThoughtLevel != null && targetThoughtLevel.trim().isNotEmpty)
          'targetThoughtLevel': targetThoughtLevel.trim(),
        if (targetModeId != null && targetModeId.trim().isNotEmpty)
          'targetModeId': targetModeId.trim(),
        if (summaryNote != null && summaryNote.trim().isNotEmpty)
          'summaryNote': summaryNote.trim(),
      },
    );
    final ackPayload = await _sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out switching remote session provider.',
    );
    final rawSession = ackPayload['session'];
    if (rawSession is Map) {
      final updated = HubRemoteSession.fromJson(
        rawSession.map((k, v) => MapEntry(k.toString(), v)),
        fallbackNodeId: nodeId,
      );
      _upsertKnownRemoteSession(nodeId, updated);
      return updated;
    }
    return null;
  }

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
  }) async {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return;
    final env = HubEnvelope(
      type: HubMessageType.sessionShell,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'command': trimmed,
        'sharedWithAgent': sharedWithAgent,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
      },
    );
    await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 70),
      timeoutMessage: 'Timed out waiting for remote shell command.',
    );
  }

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
    final ack = await _sendCorrelatedRpc(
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
    final ack = await _sendCorrelatedRpc(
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
        final env = HubEnvelope(
          type: HubMessageType.nodeSkillsList,
          nodeId: nodeId,
          payload: <String, Object?>{
            'nodeId': nodeId,
            if (workspacePath != null && workspacePath.isNotEmpty)
              'workspacePath': workspacePath,
            if (agentId != null && agentId.isNotEmpty) 'agentId': agentId,
          },
        );
        final ack = await _sendCorrelatedRpc(
          env,
          timeout: const Duration(seconds: 10),
          timeoutMessage: 'Timed out loading remote skills.',
        );
        final skills = <PolyglotSkill>[];
        final rawSkills = ack['skills'];
        if (rawSkills is List) {
          for (final raw in rawSkills) {
            if (raw is Map) {
              final s = HubRemoteSkillSummary.fromJson(
                raw.map((k, v) => MapEntry(k.toString(), v)),
              );
              if (s.slug.isEmpty) continue;
              skills.add(
                PolyglotSkill(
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
              );
            }
          }
        }
        final commands = <AvailableCommand>[];
        final rawCommands = ack['commands'];
        if (rawCommands is List) {
          for (final raw in rawCommands) {
            if (raw is Map) {
              final c = HubRemoteCommandSummary.fromJson(
                raw.map((k, v) => MapEntry(k.toString(), v)),
              );
              if (c.name.isEmpty) continue;
              commands.add(
                AvailableCommand(
                  name: c.name,
                  description: c.description,
                  inputHint: c.inputHint,
                ),
              );
            }
          }
        }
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

  static String _fileCacheKey(
    String nodeId,
    String path,
    String? workspacePath,
  ) => '$nodeId|${workspacePath?.trim() ?? ''}|${path.trim()}';

  /// Reads a raw previewable artifact from remote [nodeId] via `node.file.read`.
  Future<HubRemoteFileReadResult> readRemoteFile({
    required String nodeId,
    required String path,
    String? workspacePath,
    int maxBytes = 6 * 1024 * 1024,
    bool forceRefresh = false,
  }) async {
    final cacheKey = _fileCacheKey(nodeId, path, workspacePath);
    if (!forceRefresh) {
      final cached = _remoteFileCache.remove(cacheKey);
      if (cached != null) {
        _remoteFileCache[cacheKey] = cached;
        return cached;
      }
    }
    final env = HubEnvelope(
      type: HubMessageType.nodeFileRead,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'path': path,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
        'maxBytes': maxBytes.clamp(
          1024,
          RelayHostHandler.hardMaxRemoteFileReadBytes,
        ),
      },
    );
    final ack = await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 20),
      timeoutMessage: 'Timed out reading remote file: $path',
    );
    final rawFile = ack['file'];
    if (rawFile is! Map) {
      throw const HubRelayException(
        'Remote node returned an invalid file payload.',
      );
    }
    final result = HubRemoteFileReadResult.fromJson(
      rawFile.map((k, v) => MapEntry(k.toString(), v)),
    );
    if (result.exists && result.error == null) {
      _remoteFileCache.remove(cacheKey);
      _remoteFileCache[cacheKey] = result;
      while (_remoteFileCache.length > _kMaxRemoteFileCacheEntries) {
        _remoteFileCache.remove(_remoteFileCache.keys.first);
      }
    }
    return result;
  }

  /// Reads a remote artifact and decodes it directly into a ready-to-render
  /// [FilePreviewPayload] so preview widgets stay completely agnostic to
  /// Hub wire models and base64 decoding.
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
      Uint8List? decodedBytes;
      if (remote.base64Bytes != null && remote.base64Bytes!.isNotEmpty) {
        decodedBytes = base64Decode(remote.base64Bytes!);
      }
      final baseDesc = FilePreviewDescriptor.fromPath(
        remote.resolvedPath.isNotEmpty ? remote.resolvedPath : path,
        mimeTypeOverride: mimeTypeOverride ?? remote.mimeType,
        byteSize: remote.byteSize ?? decodedBytes?.length,
        headerBytes: decodedBytes,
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
        bytes: decodedBytes,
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
        error: remote.error,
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
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.nodeFileWrite,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'path': path,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
        'text': text,
      },
    );
    await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 15),
      timeoutMessage: 'Timed out saving remote file: $path',
    );
    _remoteFileCache.remove(_fileCacheKey(nodeId, path, workspacePath));
  }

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
    final requestedTimeoutSec = args['timeoutSec'] is num
        ? (args['timeoutSec']! as num).toInt()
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
        'args': args,
        if (localNodeId.isNotEmpty) 'callerNodeId': localNodeId,
        if (callerSessionId != null && callerSessionId.isNotEmpty)
          'callerSessionId': callerSessionId,
        if (nextChain.isNotEmpty) 'delegationChain': nextChain,
      },
    );
    try {
      final ack = await _sendCorrelatedRpc(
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
      return LocalApiResponse(statusCode: statusCode, body: body);
    } on HubRelayException catch (err) {
      final status = err.code == 'node_offline'
          ? HttpStatus.serviceUnavailable
          : HttpStatus.badGateway;
      return LocalApiResponse.error(status, err.message);
    }
  }

  /// Resets the remote session's linear mainline to [anchorEntryId] via
  /// `session.mainline.reset`.
  Future<MainlineResetOutcome?> resetRemoteMainline({
    required String nodeId,
    required String sessionId,
    required String anchorEntryId,
    bool includeAnchor = false,
    String? reason,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionMainlineReset,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'anchorEntryId': anchorEntryId,
        if (includeAnchor) 'includeAnchor': true,
        if (reason != null && reason.isNotEmpty) 'reason': reason,
      },
    );
    final res = await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 20),
      timeoutMessage: 'Timed out resetting remote mainline.',
    );
    return MainlineResetOutcome(
      anchorEntryId: (res['anchorEntryId'] as String?) ?? anchorEntryId,
      previousEpoch: (res['previousEpoch'] as num?)?.toInt() ?? 0,
      mainlineEpoch: (res['mainlineEpoch'] as num?)?.toInt() ?? 0,
      detachedEntryIds: res['detachedEntryIds'] is List
          ? List<String>.unmodifiable(
              (res['detachedEntryIds']! as List).whereType<String>(),
            )
          : const <String>[],
      detachedBranchIds: res['detachedBranchIds'] is List
          ? List<String>.unmodifiable(
              (res['detachedBranchIds']! as List).whereType<String>(),
            )
          : const <String>[],
      unlandedBranchIds: res['unlandedBranchIds'] is List
          ? List<String>.unmodifiable(
              (res['unlandedBranchIds']! as List).whereType<String>(),
            )
          : const <String>[],
      noOp: res['noOp'] == true,
    );
  }

  /// Reverts the most recent remote mainline reset via `session.mainline.undo_reset`.
  Future<bool> undoRemoteMainlineReset({
    required String nodeId,
    required String sessionId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionMainlineUndoReset,
      nodeId: nodeId,
      payload: <String, Object?>{'nodeId': nodeId, 'sessionId': sessionId},
    );
    await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 20),
      timeoutMessage: 'Timed out undoing remote mainline reset.',
    );
    return true;
  }

  /// Disposes a remote side branch's upstream ACP session via `session.branch.dispose`.
  Future<void> disposeRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchDispose,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        if (agentProfileId != null && agentProfileId.isNotEmpty)
          'agentProfileId': agentProfileId,
        'reason': reason.wireValue,
      },
    );
    await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 20),
      timeoutMessage: 'Timed out disposing remote branch.',
    );
  }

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
  }) async {
    final attSummaries = attachments
        .map((a) => PromptAttachmentSummary.fromAttachment(a).toJson())
        .toList(growable: false);
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchBroadcast,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'prompt': prompt,
        'targets': targets.map((t) => t.toJson()).toList(growable: false),
        if (anchorEntryId != null && anchorEntryId.isNotEmpty)
          'anchorEntryId': anchorEntryId,
        if (autoLand) 'autoLand': true,
        if (returnPolicy != null) 'returnPolicy': returnPolicy.wireValue,
        'maxRounds': ?maxRounds,
        if (fanoutDepth > 0) 'fanoutDepth': fanoutDepth,
        'directInsertMaxChars': ?directInsertMaxChars,
        if (attSummaries.isNotEmpty) 'attachments': attSummaries,
      },
    );
    final res = await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 30),
      timeoutMessage: 'Timed out broadcasting remote branches.',
    );
    final rawBranches = res['branches'];
    if (rawBranches is List) {
      return rawBranches
          .whereType<Map<Object?, Object?>>()
          .map(SideBranch.fromJson)
          .toList(growable: false);
    }
    return const <SideBranch>[];
  }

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
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchFork,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'anchorEntryId': anchorEntryId,
        'agentProfileId': agentProfileId,
        if (prompt != null && prompt.isNotEmpty) 'prompt': prompt,
        if (title != null && title.isNotEmpty) 'title': title,
        if (worktreePath != null && worktreePath.isNotEmpty)
          'worktreePath': worktreePath,
        if (bypassPermissions) 'bypassPermissions': true,
        if (autoLand) 'autoLand': true,
        if (returnPolicy != null) 'returnPolicy': returnPolicy.wireValue,
        if (configOverrides != null && configOverrides.isNotEmpty)
          'configOverrides': configOverrides,
        if (fanoutDepth > 0) 'fanoutDepth': fanoutDepth,
      },
    );
    final res = await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 30),
      timeoutMessage: 'Timed out forking remote branch.',
    );
    final rawBranch = res['branch'];
    if (rawBranch is Map<Object?, Object?>) {
      return SideBranch.fromJson(rawBranch);
    }
    final rawBranches = res['branches'];
    if (rawBranches is List && rawBranches.isNotEmpty) {
      final first = rawBranches.first;
      if (first is Map<Object?, Object?>) return SideBranch.fromJson(first);
    }
    return null;
  }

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
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchLand,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'summaryText': ?summaryText,
        'directInsertMaxChars': ?directInsertMaxChars,
        'disposeUpstream': disposeUpstream,
        if (switchAdopted) 'switchAdopted': true,
        if (replaceSummaryEntryId != null && replaceSummaryEntryId.isNotEmpty)
          'replaceSummaryEntryId': replaceSummaryEntryId,
        if (landedBy != null) 'landedBy': landedBy.wireValue,
        if (mergeGroupId != null && mergeGroupId.isNotEmpty)
          'mergeGroupId': mergeGroupId,
        if (skipSummarization) 'skipSummarization': true,
      },
    );
    final res = await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 45),
      timeoutMessage: 'Timed out landing remote branch.',
    );
    final rawMg = (res['mergeGroupId'] as String?)?.trim();
    return BranchLandOutcome(
      branchId: (res['branchId'] as String?) ?? branchId,
      summaryEntryId: (res['summaryEntryId'] as String?) ?? '',
      directInserted: res['directInserted'] == true,
      disposedUpstream: res['disposedUpstream'] == true,
      disposalDeferred: res['disposalDeferred'] == true,
      replacedExisting: res['replacedExisting'] == true,
      mainlineEpoch: (res['mainlineEpoch'] as num?)?.toInt(),
      mergeGroupId: rawMg != null && rawMg.isNotEmpty ? rawMg : null,
      summarized: res['summarized'] == true,
    );
  }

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
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchLandBatch,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchIds': branchIds,
        if (switchAdopted) 'switchAdopted': true,
        if (summaryTexts != null && summaryTexts.isNotEmpty)
          'summaryTexts': summaryTexts,
        'directInsertMaxChars': ?directInsertMaxChars,
        'disposeUpstream': disposeUpstream,
        if (landedBy != null) 'landedBy': landedBy.wireValue,
        if (mergeGroupId != null && mergeGroupId.isNotEmpty)
          'mergeGroupId': mergeGroupId,
        if (skipSummarization) 'skipSummarization': true,
      },
    );
    final res = await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 60),
      timeoutMessage: 'Timed out batch-landing remote branches.',
    );
    final rawBatchMg = (res['mergeGroupId'] as String?)?.trim();
    final batchMg =
        rawBatchMg != null && rawBatchMg.isNotEmpty ? rawBatchMg : null;
    final rawItems = res['items'];
    final items = rawItems is List
        ? rawItems
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) {
                  final itemMg = (m['mergeGroupId'] as String?)?.trim();
                  return BranchLandOutcome(
                    branchId: (m['branchId'] as String?) ?? '',
                    summaryEntryId: (m['summaryEntryId'] as String?) ?? '',
                    directInserted: m['directInserted'] == true,
                    disposedUpstream: m['disposedUpstream'] == true,
                    disposalDeferred: m['disposalDeferred'] == true,
                    replacedExisting: m['replacedExisting'] == true,
                    mainlineEpoch: (res['mainlineEpoch'] as num?)?.toInt(),
                    mergeGroupId: itemMg != null && itemMg.isNotEmpty
                        ? itemMg
                        : batchMg,
                    summarized: m['summarized'] == true,
                  );
                },
              )
              .toList(growable: false)
        : const <BranchLandOutcome>[];
    return BranchLandBatchOutcome(
      mainlineEpoch: (res['mainlineEpoch'] as num?)?.toInt() ?? 0,
      items: List<BranchLandOutcome>.unmodifiable(items),
      mergeGroupId: batchMg,
    );
  }

  /// Soft-prunes a remote side branch via `session.branch.prune`.
  Future<bool> pruneRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    BranchDisposalReason reason = BranchDisposalReason.pruned,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchPrune,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'reason': reason.wireValue,
      },
    );
    await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 20),
      timeoutMessage: 'Timed out pruning remote branch.',
    );
    return true;
  }

  /// Pulls mainline delta, sibling summaries, and optional peer transcript from
  /// a remote node via `session.branch.peek`.
  Future<BranchPeekResult> peekRemoteBranch({
    required String nodeId,
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchPeek,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        if (branchId != null && branchId.isNotEmpty) 'branchId': branchId,
        if (sinceEntryId != null && sinceEntryId.isNotEmpty)
          'sinceEntryId': sinceEntryId,
        'includeSiblingSummaries': includeSiblingSummaries,
        if (readBranchId != null && readBranchId.isNotEmpty)
          'readBranchId': readBranchId,
      },
    );
    final res = await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 20),
      timeoutMessage: 'Timed out peeking remote branch.',
    );
    final rawDelta = res['mainlineDelta'];
    final rawSiblings = res['siblingSummaries'];
    final rawPeers = res['peerEntries'];
    return BranchPeekResult(
      mainlineEpoch: (res['mainlineEpoch'] as num?)?.toInt() ?? 0,
      mainlineDelta: rawDelta is List
          ? rawDelta
                .whereType<Map<Object?, Object?>>()
                .map(
                  (m) => HubSessionMapper.entryFromJson(
                    m.map((k, v) => MapEntry(k.toString(), v)),
                  ),
                )
                .toList(growable: false)
          : const <TranscriptEntry>[],
      siblingSummaries: rawSiblings is List
          ? rawSiblings
                .whereType<Map<Object?, Object?>>()
                .map(SideBranchSummaryIndex.fromJson)
                .toList(growable: false)
          : const <SideBranchSummaryIndex>[],
      peerEntries: rawPeers is List
          ? rawPeers
                .whereType<Map<Object?, Object?>>()
                .map(
                  (m) => HubSessionMapper.entryFromJson(
                    m.map((k, v) => MapEntry(k.toString(), v)),
                  ),
                )
                .toList(growable: false)
          : const <TranscriptEntry>[],
    );
  }

  /// Sends a multi-turn follow-up prompt inside a remote side branch via
  /// `session.branch.send`.
  Future<bool> sendRemoteBranchPrompt({
    required String nodeId,
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchSend,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'prompt': prompt,
        if (bypassPermissions) 'bypassPermissions': true,
      },
    );
    await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 25),
      timeoutMessage: 'Timed out sending remote branch follow-up.',
    );
    return true;
  }

  /// Cancels an in-flight turn on a single remote side branch via
  /// `session.branch.cancel`.
  Future<bool> cancelRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchCancel,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
      },
    );
    await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 15),
      timeoutMessage: 'Timed out cancelling remote branch.',
    );
    return true;
  }

  /// Updates Turn Graph metadata on a remote side branch via `session.branch.update`.
  Future<bool> updateRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    String? title,
    bool? pinned,
    List<String>? tags,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchUpdate,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'title': ?title,
        'pinned': ?pinned,
        'tags': ?tags,
      },
    );
    await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 15),
      timeoutMessage: 'Timed out updating remote branch.',
    );
    return true;
  }

  /// Restores a pruned remote side branch via `session.branch.restore`.
  Future<bool> restoreRemoteBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchRestore,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
      },
    );
    await _sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 15),
      timeoutMessage: 'Timed out restoring remote branch.',
    );
    return true;
  }

  /// Sends a cross-device `orchestration.send_to_session` request to [targetNodeId]
  /// and awaits its `orchestration.send_to_session.result`.
  Future<Map<String, Object?>> dispatchToRemoteSession({
    required String targetNodeId,
    required String prompt,
    String? sessionId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    bool waitForTurn = false,
    int timeoutSec = 30,
    List<String> delegationChain = const <String>[],
  }) async {
    final conn = _requireConnection();
    final env = HubEnvelope(
      type: HubMessageType.sendToSession,
      nodeId: targetNodeId,
      payload: <String, Object?>{
        if (localNodeId.isNotEmpty) 'callerNodeId': localNodeId,
        'targetNodeId': targetNodeId,
        if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
        if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
        if (agentId != null && agentId.isNotEmpty) 'agentId': agentId,
        if (title != null && title.isNotEmpty) 'title': title,
        'prompt': prompt,
        'waitForTurn': waitForTurn,
        'timeoutSec': timeoutSec,
        if (delegationChain.isNotEmpty) 'delegationChain': delegationChain,
      },
    );
    final completer = Completer<Map<String, Object?>>();
    _dispatchWaiters[env.id] = completer;
    conn.send(env);
    try {
      return await completer.future.timeout(
        Duration(seconds: (timeoutSec + 10).clamp(15, 300)),
      );
    } on TimeoutException {
      _dispatchWaiters.remove(env.id);
      throw const HubRelayException(
        'Timed out waiting for remote dispatch result.',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Incoming WebSocket frame routing
  // ---------------------------------------------------------------------------

  void _handleIncomingEnvelope(HubEnvelope env) {
    if (_disposed) return;
    switch (env.type) {
      case HubMessageType.ack:
        final detail = env.payload['detail'];
        if (detail == 'registered') {
          _isRegisteredAsNode = true;
          _notifyIfAlive();
        } else if (detail == 'up_to_date') {
          final ackNodeId =
              (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
          final ackSessionId = (env.payload['sessionId'] as String?) ?? '';
          _mirrorStore.handleSubscribeUpToDate(ackNodeId, ackSessionId);
        }
        final ackCmid = env.payload['clientMessageId'];
        if (ackCmid is String && ackCmid.isNotEmpty) {
          _promptIdempotency.acknowledge(ackCmid);
        }
        if (env.correlationId != null) {
          final waiter = _ackWaiters.remove(env.correlationId);
          if (waiter != null && !waiter.isCompleted) {
            waiter.complete(env.payload);
          }
        }
      case HubMessageType.error:
        final msg = (env.payload['message'] as String?) ?? 'Hub protocol error';
        final code = env.payload['code'] as String?;
        _log('Hub error${code != null ? ' [$code]' : ''}: $msg');
        if (env.correlationId != null) {
          final dispatchWaiter = _dispatchWaiters.remove(env.correlationId);
          if (dispatchWaiter != null && !dispatchWaiter.isCompleted) {
            dispatchWaiter.completeError(HubRelayException(msg, code: code));
          }
          final ackWaiter = _ackWaiters.remove(env.correlationId);
          if (ackWaiter != null && !ackWaiter.isCompleted) {
            ackWaiter.completeError(HubRelayException(msg, code: code));
          }
        }
      case HubMessageType.nodeHeartbeat:
        _handleNodeHeartbeatAck(env);
      case HubMessageType.nodePresence:
        _handleNodePresence(env);
      case HubMessageType.nodeInventory:
        _handleNodeInventory(env);
      case HubMessageType.sessionCreate:
        unawaited(_hostHandler.handleSessionCreate(env));
      case HubMessageType.sessionUpdate:
        unawaited(_hostHandler.handleSessionUpdate(env));
      case HubMessageType.sessionConfigSet:
        unawaited(_hostHandler.handleSessionConfigSet(env));
      case HubMessageType.sessionSwitchProvider:
        unawaited(_hostHandler.handleSessionSwitchProvider(env));
      case HubMessageType.sessionCompact:
        unawaited(_hostHandler.handleSessionCompact(env));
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
        unawaited(_hostHandler.handleSessionBranchOrMainlineRpc(env));
      case HubMessageType.sessionMainlineResetResult:
      case HubMessageType.sessionBranchBroadcastResult:
      case HubMessageType.sessionBranchLandResult:
      case HubMessageType.sessionBranchLandBatchResult:
      case HubMessageType.sessionBranchPeekResult:
        if (env.correlationId != null) {
          final waiter = _ackWaiters.remove(env.correlationId);
          if (waiter != null && !waiter.isCompleted) {
            waiter.complete(env.payload);
          }
        }
      case HubMessageType.sessionBranchDisposed:
        if (env.correlationId != null) {
          final waiter = _ackWaiters.remove(env.correlationId);
          if (waiter != null && !waiter.isCompleted) {
            waiter.complete(env.payload);
          }
        }
        _mirrorStore.handleBranchDisposed(env);
      case HubMessageType.sessionShell:
        unawaited(_hostHandler.handleSessionShell(env));
      case HubMessageType.shellHighlight:
        unawaited(_hostHandler.handleShellHighlight(env));
      case HubMessageType.shellComplete:
        unawaited(_hostHandler.handleShellComplete(env));
      case HubMessageType.nodeSkillsList:
        unawaited(_hostHandler.handleNodeSkillsList(env));
      case HubMessageType.nodeSessionsList:
        unawaited(_hostHandler.handleNodeSessionsList(env));
      case HubMessageType.nodeFileRead:
        unawaited(_hostHandler.handleNodeFileRead(env));
      case HubMessageType.nodeFileWrite:
        unawaited(_hostHandler.handleNodeFileWrite(env));
      case HubMessageType.nodeFileTransferInit:
      case HubMessageType.nodeFileTransferChunk:
      case HubMessageType.nodeFileTransferCommit:
      case HubMessageType.nodeFileTransferAbort:
        _hostHandler.handleNodeFileTransfer(env);
      case HubMessageType.nodeMcpCall:
        unawaited(_hostHandler.handleNodeMcpCall(env));
      case HubMessageType.sessionSubscribe:
        unawaited(_hostHandler.handleSessionSubscribe(env));
      case HubMessageType.sessionUnsubscribe:
        _hostHandler.handleSessionUnsubscribe(env);
      case HubMessageType.sessionEntriesPage:
        unawaited(_hostHandler.handleSessionEntriesPage(env));
      case HubMessageType.promptSend || HubMessageType.sessionPromptAlias:
        unawaited(_hostHandler.handlePromptSend(env));
      case HubMessageType.promptCancel:
        _hostHandler.handlePromptCancel(env);
      case HubMessageType.promptQueueControl:
        unawaited(_hostHandler.handlePromptQueueControl(env));
      case HubMessageType.approvalDecide ||
          HubMessageType.approvalDecisionAlias:
        _hostHandler.handleApprovalDecide(env);
      case HubMessageType.sendToSession || HubMessageType.sessionDispatchAlias:
        unawaited(_hostHandler.handleSendToSession(env));
      case HubMessageType.sessionSnapshot:
        _mirrorStore.handleSessionSnapshot(env);
      case HubMessageType.sessionDelta:
        _mirrorStore.handleSessionDelta(env);
      case HubMessageType.approvalRequested ||
          HubMessageType.approvalRequestAlias:
        _mirrorStore.handleApprovalRequested(env);
      case HubMessageType.approvalResolved:
        _mirrorStore.handleApprovalResolved(env);
      case HubMessageType.sendToSessionResult:
        _handleIncomingSendToSessionResult(env);
      default:
        break;
    }
  }

  void _handleNodePresence(HubEnvelope env) {
    final rawNodes = env.payload['nodes'];
    if (rawNodes is! List) return;
    final byId = <String, HubNodeInfo>{
      for (final node in _nodes) node.nodeId: node,
    };
    var sawUnknownNode = false;
    final updated = <HubNodeInfo>[];
    for (final raw in rawNodes) {
      if (raw is! Map) continue;
      final map = raw.map((k, v) => MapEntry(k.toString(), v));
      final nodeId = (map['nodeId'] as String?) ?? '';
      if (nodeId.isEmpty) continue;
      final existing = byId[nodeId];
      if (existing == null) {
        sawUnknownNode = true;
        updated.add(HubNodeInfo.fromJson(map));
      } else {
        updated.add(
          existing.copyWith(
            name: map['name'] as String?,
            platform: map['platform'] as String?,
            online: map['online'] is bool ? map['online']! as bool : true,
            activeSessionCount: map['activeSessionCount'] is num
                ? (map['activeSessionCount']! as num).toInt()
                : existing.activeSessionCount,
            runningSessionCount: map['runningSessionCount'] is num
                ? (map['runningSessionCount']! as num).toInt()
                : existing.runningSessionCount,
            pendingApprovalCount: map['pendingApprovalCount'] is num
                ? (map['pendingApprovalCount']! as num).toInt()
                : existing.pendingApprovalCount,
          ),
        );
      }
    }
    _nodes = List<HubNodeInfo>.unmodifiable(updated);
    _notifyIfAlive();
    if (sawUnknownNode) {
      unawaited(refreshNodes());
    }
  }

  void _handleNodeInventory(HubEnvelope env) {
    final nodeId = (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
    if (nodeId.isEmpty) return;

    final rawProjects = env.payload['projects'];
    final projects = rawProjects is List
        ? rawProjects
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteProject.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : null;

    final rawSessions = env.payload['sessions'];
    final sessions = rawSessions is List
        ? rawSessions
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteSession.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                  fallbackNodeId: nodeId,
                ),
              )
              .toList(growable: false)
        : null;

    final rawAgents = env.payload['agents'];
    final agents = rawAgents is List
        ? rawAgents
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteAgent.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .where((a) => a.id.isNotEmpty)
              .toList(growable: false)
        : null;

    var found = false;
    final next = <HubNodeInfo>[];
    for (final node in _nodes) {
      if (node.nodeId == nodeId) {
        found = true;
        final nextSessions = sessions ?? node.sessions;
        final runningCount = nextSessions
            .where(
              (s) =>
                  s.status == 'running' ||
                  s.status == 'connecting' ||
                  s.status == 'needsPermission' ||
                  s.status == 'needs_permission',
            )
            .length;
        next.add(
          node.copyWith(
            agents: agents ?? node.agents,
            projects: projects ?? node.projects,
            sessions: nextSessions,
            activeSessionCount: nextSessions.length,
            runningSessionCount: runningCount,
            lastSeenAt: DateTime.now().toUtc(),
          ),
        );
      } else {
        next.add(node);
      }
    }
    if (!found) {
      next.add(
        HubNodeInfo(
          nodeId: nodeId,
          name: nodeId,
          kind: 'desktop',
          agents: agents ?? const <HubRemoteAgent>[],
          projects: projects ?? const <HubRemoteProject>[],
          sessions: sessions ?? const <HubRemoteSession>[],
          activeSessionCount: sessions?.length ?? 0,
        ),
      );
    }
    _nodes = List<HubNodeInfo>.unmodifiable(next);
    if (sessions != null) {
      _mirrorStore.syncHeadersFromInventory(nodeId, sessions);
    }
    _notifyIfAlive();
  }

  void _handleIncomingSendToSessionResult(HubEnvelope env) {
    final corr = env.correlationId;
    if (corr == null || corr.isEmpty) return;
    final waiter = _dispatchWaiters.remove(corr);
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete(env.payload);
    }
  }

  void _startHeartbeatLoop() {
    _stopHeartbeatTimers();
    if (_disposed || heartbeatInterval <= Duration.zero) return;
    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      _sendNodeHeartbeat();
    });
  }

  void _stopHeartbeatTimers() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _heartbeatWatchdogTimer?.cancel();
    _heartbeatWatchdogTimer = null;
    _pendingHeartbeatId = null;
  }

  void _sendNodeHeartbeat() {
    if (_disposed || !isConnected || !_isRegisteredAsNode) return;
    final nodeId = localNodeId;
    if (nodeId.isEmpty) return;

    final conn = _connection;
    if (conn == null || conn.isClosed) return;

    // Never cancel or reset an already-armed watchdog when a prior heartbeat
    // has not been acknowledged yet; let the timeout trip and reconnect.
    if (_pendingHeartbeatId != null) return;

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

    final env = HubEnvelope(
      type: HubMessageType.nodeHeartbeat,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'status': 'online',
        'activeSessionCount': activeCount,
        'runningSessionCount': runningCount,
      },
    );

    _pendingHeartbeatId = env.id;
    _heartbeatWatchdogTimer?.cancel();
    if (heartbeatTimeout > Duration.zero) {
      _heartbeatWatchdogTimer = Timer(heartbeatTimeout, () {
        _handleHeartbeatTimeout(conn, env.id);
      });
    }
    try {
      conn.send(env);
    } catch (_) {
      _handleSocketClosed(conn);
    }
  }

  void _handleNodeHeartbeatAck(HubEnvelope env) {
    _lastHeartbeatAckAt = DateTime.now().toUtc();
    if (_pendingHeartbeatId == null ||
        env.correlationId == null ||
        env.correlationId == _pendingHeartbeatId) {
      _pendingHeartbeatId = null;
      _heartbeatWatchdogTimer?.cancel();
      _heartbeatWatchdogTimer = null;
    }
  }

  void _handleHeartbeatTimeout(
    HubWebSocketConnection timedOutConn,
    String expectedId,
  ) {
    if (_disposed ||
        _intentionalDisconnect ||
        !identical(_connection, timedOutConn) ||
        _pendingHeartbeatId != expectedId) {
      return;
    }
    _log(
      'Relay Hub heartbeat timed out after ${heartbeatTimeout.inMilliseconds}ms; reconnecting.',
    );
    unawaited(
      timedOutConn.close(WebSocketStatus.goingAway, 'heartbeat timeout'),
    );
    _handleSocketClosed(timedOutConn);
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  void _scheduleReconnect() {
    if (_disposed || _intentionalDisconnect || !autoReconnect) return;
    final s = settingsService.settings;
    if (!s.hubRelayEnabled || !s.hasHubRelayPairing) return;

    _cancelReconnectTimer();
    final shift = _reconnectAttempts.clamp(0, 6);
    final rawMs = initialReconnectDelay.inMilliseconds * (1 << shift);
    final cappedMs = rawMs > maxReconnectDelay.inMilliseconds
        ? maxReconnectDelay.inMilliseconds
        : rawMs;
    final delay = Duration(milliseconds: cappedMs < 1 ? 1 : cappedMs);
    _reconnectAttempts++;

    _log(
      'Scheduling Relay Hub reconnect attempt #$_reconnectAttempts in ${delay.inMilliseconds}ms.',
    );
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      unawaited(_connectInternal(preserveMirrors: true, isAutoReconnect: true));
    });
  }

  void _resubscribeActiveMirrors() {
    final activeMirrors = _mirrorStore.remoteMirrors.values
        .where((m) => m.isSubscribed)
        .toList(growable: false);
    for (final mirror in activeMirrors) {
      try {
        subscribeRemoteSession(mirror.nodeId, mirror.sessionId);
      } catch (err) {
        _log(
          'Failed to resubscribe mirror ${mirror.nodeId}/${mirror.sessionId}: $err',
        );
      }
    }
  }

  void _handleSocketClosed(HubWebSocketConnection closedConn) {
    if (_disposed) return;
    if (!identical(_connection, closedConn)) return;

    _stopHeartbeatTimers();
    _hostHandler.clearTrackers();
    _isRegisteredAsNode = false;
    _connection = null;
    final sub = _incomingSub;
    _incomingSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    _failPendingDispatches('Relay Hub WebSocket closed.');
    if (_intentionalDisconnect) {
      _setState(HubRelayConnectionState.disconnected, error: _lastError);
    } else {
      _mirrorStore.beginReconnectResyncAll();
      _log('Relay Hub connection closed unexpectedly.');
      _setState(
        HubRelayConnectionState.error,
        error: 'Connection closed by Relay Hub.',
      );
      _scheduleReconnect();
    }
  }

  // ---------------------------------------------------------------------------
  // Internal transport & state helpers
  // ---------------------------------------------------------------------------

  HubWebSocketConnection _requireConnection() {
    final conn = _connection;
    if (conn == null || conn.isClosed) {
      throw const HubRelayException('Not connected to Relay Hub.');
    }
    return conn;
  }

  void _sendIfOpen(HubEnvelope env) {
    final conn = _connection;
    if (conn == null || conn.isClosed) return;
    conn.send(env);
  }

  Future<Map<String, Object?>> _sendCorrelatedRpc(
    HubEnvelope env, {
    Duration timeout = const Duration(seconds: 15),
    required String timeoutMessage,
  }) async {
    final conn = _requireConnection();
    final completer = Completer<Map<String, Object?>>();
    _ackWaiters[env.id] = completer;
    conn.send(env);
    try {
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      _ackWaiters.remove(env.id);
      throw HubRelayException(timeoutMessage);
    }
  }

  HubRemoteSession? _findKnownSessionHeader(String nodeId, String sessionId) {
    for (final node in _nodes) {
      if (node.nodeId != nodeId) continue;
      for (final session in node.sessions) {
        if (session.id == sessionId) return session;
      }
    }
    return null;
  }

  HubRemoteAgent? _findKnownRemoteAgent(String nodeId, String agentId) {
    for (final node in _nodes) {
      if (node.nodeId != nodeId) continue;
      for (final agent in node.agents) {
        if (agent.id == agentId) return agent;
      }
    }
    return null;
  }

  void _upsertKnownRemoteSession(String nodeId, HubRemoteSession session) {
    final next = <HubNodeInfo>[];
    for (final node in _nodes) {
      if (node.nodeId == nodeId) {
        final filtered = node.sessions
            .where((s) => s.id != session.id)
            .toList();
        filtered.insert(0, session);
        next.add(
          node.copyWith(
            sessions: List<HubRemoteSession>.unmodifiable(filtered),
            activeSessionCount: filtered.length,
          ),
        );
      } else {
        next.add(node);
      }
    }
    _nodes = List<HubNodeInfo>.unmodifiable(next);
    _notifyIfAlive();
  }

  void _failPendingDispatches(String reason) {
    final pending = Map<String, Completer<Map<String, Object?>>>.of(
      _dispatchWaiters,
    );
    _dispatchWaiters.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(HubRelayException(reason));
      }
    }
    final pendingAcks = Map<String, Completer<Map<String, Object?>>>.of(
      _ackWaiters,
    );
    _ackWaiters.clear();
    for (final completer in pendingAcks.values) {
      if (!completer.isCompleted) {
        completer.completeError(HubRelayException(reason));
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

  void _setState(HubRelayConnectionState next, {String? error}) {
    _connectionState = next;
    _lastError = error;
    _notifyIfAlive();
  }

  void _setError(String? error) {
    _lastError = error;
    _notifyIfAlive();
  }

  void _log(String message) {
    if (_disposed) return;
    logBuffer?.add(LogSource.app, '[RelayHub] $message', tag: 'relay');
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelReconnectTimer();
    _stopHeartbeatTimers();
    _hostHandler.dispose();
    _mirrorStore.dispose();
    _promptIdempotency.clear();
    for (final a in _remoteShellAssistants.values) {
      a.dispose();
    }
    _remoteShellAssistants.clear();
    _remoteSkillsCache.clear();
    _remoteSkillsInFlight.clear();
    _remoteFileCache.clear();
    unawaited(_incomingSub?.cancel());
    unawaited(_connection?.close());
    _failPendingDispatches('HubRelayService disposed.');
    super.dispose();
  }
}
