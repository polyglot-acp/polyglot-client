import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../agents/agent_profile.dart';
import '../agents/agent_registry.dart';
import '../infra/diagnostics_bundle.dart';
import '../infra/hub_protocol.dart';
import '../infra/log_buffer.dart';
import '../session/agent_state_event.dart';
import '../session/session_controller.dart';
import '../session/transcript_models.dart';
import 'app_settings.dart';
import 'local_api_service.dart';
import 'workspace_service.dart';

/// Connection lifecycle state of [HubRelayService].
enum HubRelayConnectionState {
  disconnected,
  connecting,
  connected,
  error,
}

/// Live client-side mirror of a subscribed session running on a remote peer Node.
@immutable
final class RemoteSessionMirror {
  const RemoteSessionMirror({
    required this.nodeId,
    required this.sessionId,
    this.header,
    this.entries = const <HubRemoteTranscriptEntry>[],
    this.configOptions = const <HubRemoteConfigOption>[],
    this.pendingApprovals = const <HubRemoteApprovalRequest>[],
    this.lastSeq = 0,
    this.isSubscribed = false,
  });

  final String nodeId;
  final String sessionId;
  final HubRemoteSession? header;
  final List<HubRemoteTranscriptEntry> entries;
  final List<HubRemoteConfigOption> configOptions;
  final List<HubRemoteApprovalRequest> pendingApprovals;
  final int lastSeq;
  final bool isSubscribed;

  String get status => header?.status ?? 'idle';

  RemoteSessionMirror copyWith({
    HubRemoteSession? header,
    List<HubRemoteTranscriptEntry>? entries,
    List<HubRemoteConfigOption>? configOptions,
    List<HubRemoteApprovalRequest>? pendingApprovals,
    int? lastSeq,
    bool? isSubscribed,
  }) => RemoteSessionMirror(
    nodeId: nodeId,
    sessionId: sessionId,
    header: header ?? this.header,
    entries: entries ?? this.entries,
    configOptions: configOptions ?? this.configOptions,
    pendingApprovals: pendingApprovals ?? this.pendingApprovals,
    lastSeq: lastSeq ?? this.lastSeq,
    isSubscribed: isSubscribed ?? this.isSubscribed,
  );
}

final class _LocalSessionStreamTracker {
  _LocalSessionStreamTracker({
    required this.controller,
    required this.listener,
    required this.lastEntryIds,
    required this.lastEntryTexts,
    required this.lastEntryStreaming,
    required this.lastStatus,
    required this.lastActivityState,
  });

  final SessionController controller;
  final VoidCallback listener;
  List<String> lastEntryIds;
  Map<String, String> lastEntryTexts;
  Map<String, bool> lastEntryStreaming;
  SessionStatus lastStatus;
  String lastActivityState;
  int seq = 0;
  String? activeApprovalId;
  DateTime? activeApprovalReceivedAt;
  Timer? coalesceTimer;
  final List<Map<String, Object?>> pendingOps = <Map<String, Object?>>[];
}

/// Event-driven M6.1 C2C Relay Hub connector bridging this Polyglot desktop
/// instance with a self-hosted `polyglot-server` over Polyglot Node/Hub Protocol v1.
///
/// Operates in dual mode on one outbound WebSocket connection:
/// - **Node role:** registers local projects/worktrees/sessions, streams
///   16 ms coalesced `session.delta` updates & `approval.requested` prompts to
///   subscribed remote clients, and executes incoming `prompt.send`,
///   `prompt.cancel`, `approval.decide`, and `orchestration.send_to_session`.
/// - **Client role:** discovers online peer Nodes, subscribes to remote
///   sessions, renders live mirrored transcripts, sends remote prompts/cancels,
///   and resolves single-winner remote approvals.
final class HubRelayService extends ChangeNotifier {
  HubRelayService({
    required this.settingsService,
    required this.workspaceService,
    required this.agentRegistry,
    required this.getSessionManager,
    this.localApiService,
    this.logBuffer,
    HubRelayClient? client,
    String? appVersionOverride,
  }) : _client = client ?? const HubRelayClient(),
       _appVersion = appVersionOverride ?? DiagnosticsBundleBuilder.appVersion {
    workspaceService.addListener(_onLocalInventorySourceChanged);
  }

  final SettingsService settingsService;
  final WorkspaceService workspaceService;
  final AgentRegistry agentRegistry;
  final SessionManager Function() getSessionManager;
  final PolyglotLocalApiService? localApiService;
  final LogBuffer? logBuffer;
  final HubRelayClient _client;
  final String _appVersion;

  HubRelayConnectionState _connectionState =
      HubRelayConnectionState.disconnected;
  String? _lastError;
  HubHealthInfo? _lastHealth;
  HubWebSocketConnection? _connection;
  StreamSubscription<HubEnvelope>? _incomingSub;
  bool _sessionManagerAttached = false;
  bool _isRegisteredAsNode = false;
  bool _disposed = false;
  bool _intentionalDisconnect = false;

  Timer? _inventoryDebounce;
  List<HubNodeInfo> _nodes = const <HubNodeInfo>[];
  final Map<String, RemoteSessionMirror> _remoteMirrors =
      <String, RemoteSessionMirror>{};
  final Map<String, SessionController> _mirrorControllers =
      <String, SessionController>{};
  final AgentStateEventBus _remoteEventBus = AgentStateEventBus();
  final Map<String, _LocalSessionStreamTracker> _localTrackers =
      <String, _LocalSessionStreamTracker>{};
  final Map<String, ({String sessionId, SessionController controller})>
  _localApprovalsById =
      <String, ({String sessionId, SessionController controller})>{};
  final Map<String, Completer<Map<String, Object?>>> _dispatchWaiters =
      <String, Completer<Map<String, Object?>>>{};
  final Map<String, Completer<Map<String, Object?>>> _ackWaiters =
      <String, Completer<Map<String, Object?>>>{};
  int _approvalCounter = 0;

  HubRelayConnectionState get connectionState => _connectionState;
  bool get isConnected =>
      _connectionState == HubRelayConnectionState.connected &&
      _connection != null &&
      !_connection!.isClosed;
  bool get isRegisteredAsNode => _isRegisteredAsNode;
  String? get lastError => _lastError;
  HubHealthInfo? get lastHealth => _lastHealth;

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
      Map<String, RemoteSessionMirror>.unmodifiable(_remoteMirrors);

  static String mirrorKey(String nodeId, String sessionId) =>
      '$nodeId::$sessionId';

  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _remoteMirrors[mirrorKey(nodeId, sessionId)];

  /// Returns a cached native [SessionController] mirroring the remote session
  /// `(nodeId, sessionId)` so `TranscriptView`, `ApprovalBar`, and
  /// `ComposerBar` render remote sessions with 100% native UI parity.
  SessionController mirrorControllerFor(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    final existing = _mirrorControllers[key];
    if (existing != null) return existing;

    final mirror =
        _remoteMirrors[key] ??
        RemoteSessionMirror(
          nodeId: nodeId,
          sessionId: sessionId,
          header: _findKnownSessionHeader(nodeId, sessionId),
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
          sendRemotePrompt(
            nodeId: nodeId,
            sessionId: sessionId,
            prompt: text,
            dispatchMode: dispatchMode,
          );
        },
        onCancelTurn: () {
          cancelRemoteTurn(nodeId: nodeId, sessionId: sessionId);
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
          decideRemoteApproval(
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
          await setRemoteSessionConfig(
            nodeId: nodeId,
            sessionId: sessionId,
            configId: resolvedConfigId,
            value: resolvedValue,
          );
          return true;
        },
        onReconnect: () {
          if (isConnected) {
            subscribeRemoteSession(nodeId, sessionId);
          }
        },
      ),
    );
    _mirrorControllers[key] = controller;
    return controller;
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
      acpSessionId: isConnected ? mirror.sessionId : null,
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
        content: entry.output != null && entry.output!.isNotEmpty
            ? <ToolCallContent>[
                ToolCallBlockContent(TextContent(entry.output!)),
              ]
            : const <ToolCallContent>[],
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

  /// Attaches [SessionManager] listeners once composition root finishes wiring.
  void attachSessionManager() {
    if (_sessionManagerAttached || _disposed) return;
    getSessionManager().addListener(_onLocalInventorySourceChanged);
    _sessionManagerAttached = true;
  }

  /// Connects automatically on startup if Relay Hub is enabled and paired.
  Future<void> startIfEnabled() async {
    attachSessionManager();
    final s = settingsService.settings;
    if (s.hubRelayEnabled && s.hasHubRelayPairing) {
      await connect();
    }
  }

  /// Checks `/v1/health` against [serverUrl] without requiring pairing.
  Future<HubHealthInfo> testConnection(String serverUrl) async {
    final baseUri = parseHubBaseUri(serverUrl);
    final health = await _client.checkHealth(baseUri);
    _lastHealth = health;
    _lastError = null;
    notifyListeners();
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
    final effectiveName =
        (deviceName != null && deviceName.trim().isNotEmpty)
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
  Future<void> connect() async {
    if (_disposed) return;
    attachSessionManager();

    final s = settingsService.settings;
    if (!s.hasHubRelayPairing) {
      _setState(
        HubRelayConnectionState.error,
        error: 'Relay Hub is not paired yet.',
      );
      return;
    }

    await disconnect(clearError: true);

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
      _incomingSub = conn.incoming.listen(
        _handleIncomingEnvelope,
        onError: (Object err) {
          _log('WebSocket frame error: $err');
        },
        onDone: _handleSocketClosed,
      );

      _setState(HubRelayConnectionState.connected, error: null);
      _log('Connected to Relay Hub at $baseUri');

      if (s.hubRelayShareLocalNode) {
        _sendNodeRegister();
      }
      await refreshNodes();
    } on HubRelayException catch (err) {
      _log('Relay Hub connection failed: ${err.message}');
      _setState(HubRelayConnectionState.error, error: err.message);
    } catch (err) {
      _log('Relay Hub connection failed: $err');
      _setState(HubRelayConnectionState.error, error: err.toString());
    }
  }

  /// Closes the WebSocket connection cleanly and detaches local streaming hooks.
  Future<void> disconnect({bool clearError = false}) async {
    _intentionalDisconnect = true;
    _inventoryDebounce?.cancel();
    _inventoryDebounce = null;
    _clearLocalTrackers();
    _isRegisteredAsNode = false;

    final sub = _incomingSub;
    _incomingSub = null;
    await sub?.cancel();

    final conn = _connection;
    _connection = null;
    await conn?.close();

    _nodes = const <HubNodeInfo>[];
    _remoteMirrors.clear();
    _failPendingDispatches('Disconnected from Relay Hub.');

    if (!_disposed) {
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
    notifyListeners();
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
      notifyListeners();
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
      // Reconnect cleanly so server registers or unregisters our Node role.
      await connect();
    }
  }

  /// Subscribes to live snapshots, deltas, and approvals for a remote session.
  void subscribeRemoteSession(String nodeId, String sessionId) {
    final conn = _connection;
    if (conn == null || conn.isClosed) {
      throw const HubRelayException('Not connected to Relay Hub.');
    }
    final key = mirrorKey(nodeId, sessionId);
    final existing = _remoteMirrors[key];
    final knownHeader = _findKnownSessionHeader(nodeId, sessionId);
    _remoteMirrors[key] = (existing ??
            RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
        .copyWith(header: existing?.header ?? knownHeader, isSubscribed: true);
    _syncMirrorController(key);
    notifyListeners();

    conn.send(
      HubEnvelope(
        type: HubMessageType.sessionSubscribe,
        nodeId: nodeId,
        payload: <String, Object?>{
          'nodeId': nodeId,
          'sessionId': sessionId,
          if (existing != null && existing.lastSeq > 0)
            'fromSeq': existing.lastSeq,
        },
      ),
    );
  }

  /// Unsubscribes from a remote session.
  void unsubscribeRemoteSession(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    _remoteMirrors.remove(key);
    _mirrorControllers.remove(key)?.dispose();
    notifyListeners();

    final conn = _connection;
    if (conn == null || conn.isClosed) return;
    conn.send(
      HubEnvelope(
        type: HubMessageType.sessionUnsubscribe,
        nodeId: nodeId,
        payload: <String, Object?>{
          'nodeId': nodeId,
          'sessionId': sessionId,
        },
      ),
    );
  }

  /// Sends a prompt to a remote session on [nodeId].
  void sendRemotePrompt({
    required String nodeId,
    required String sessionId,
    required String prompt,
    String dispatchMode = 'normal',
  }) {
    final conn = _connection;
    if (conn == null || conn.isClosed) {
      throw const HubRelayException('Not connected to Relay Hub.');
    }
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return;
    conn.send(
      HubEnvelope(
        type: HubMessageType.promptSend,
        nodeId: nodeId,
        payload: <String, Object?>{
          'nodeId': nodeId,
          'sessionId': sessionId,
          'prompt': trimmed,
          'dispatchMode': dispatchMode,
          'senderDeviceName': localDeviceName,
        },
      ),
    );
  }

  /// Cancels the active turn on a remote session.
  void cancelRemoteTurn({
    required String nodeId,
    required String sessionId,
  }) {
    final conn = _connection;
    if (conn == null || conn.isClosed) return;
    conn.send(
      HubEnvelope(
        type: HubMessageType.promptCancel,
        nodeId: nodeId,
        payload: <String, Object?>{
          'nodeId': nodeId,
          'sessionId': sessionId,
        },
      ),
    );
  }

  /// Submits a single-winner decision for a remote pending approval.
  void decideRemoteApproval({
    required String approvalId,
    required HubApprovalOutcome outcome,
    String? nodeId,
    String? sessionId,
  }) {
    final conn = _connection;
    if (conn == null || conn.isClosed) {
      throw const HubRelayException('Not connected to Relay Hub.');
    }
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
    bool select = false,
  }) async {
    final conn = _connection;
    if (conn == null || conn.isClosed) {
      throw const HubRelayException('Not connected to Relay Hub.');
    }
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
        'select': select,
      },
    );
    final completer = Completer<Map<String, Object?>>();
    _ackWaiters[env.id] = completer;
    conn.send(env);
    try {
      final ackPayload = await completer.future.timeout(
        const Duration(seconds: 15),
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
    } on TimeoutException {
      _ackWaiters.remove(env.id);
      throw const HubRelayException('Timed out creating remote session.');
    }
  }

  /// Sends a `session.config.set` request (`model`, `thought_level`, `mode`,
  /// or any ACP config option ID) to a remote session on [nodeId].
  Future<void> setRemoteSessionConfig({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) async {
    final conn = _connection;
    if (conn == null || conn.isClosed) {
      throw const HubRelayException('Not connected to Relay Hub.');
    }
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
    final completer = Completer<Map<String, Object?>>();
    _ackWaiters[env.id] = completer;
    conn.send(env);
    try {
      await completer.future.timeout(const Duration(seconds: 15));
    } on TimeoutException {
      _ackWaiters.remove(env.id);
      throw const HubRelayException('Timed out updating remote session config.');
    }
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
    final conn = _connection;
    if (conn == null || conn.isClosed) {
      throw const HubRelayException('Not connected to Relay Hub.');
    }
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
      throw const HubRelayException('Timed out waiting for remote dispatch result.');
    }
  }

  // ---------------------------------------------------------------------------
  // Outbound Node publishing (reactive, zero polling)
  // ---------------------------------------------------------------------------

  void _sendNodeRegister() {
    final conn = _connection;
    if (conn == null || conn.isClosed) return;
    final s = settingsService.settings;
    final sessions = _serializeLocalSessions();
    final projects = _serializeLocalProjects();
    final agents = _serializeLocalAgents();
    final mgr = getSessionManager();

    conn.send(
      HubEnvelope(
        type: HubMessageType.nodeRegister,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        payload: <String, Object?>{
          if (localNodeId.isNotEmpty) 'nodeId': localNodeId,
          'name': s.hubRelayDeviceName.isNotEmpty
              ? s.hubRelayDeviceName
              : _defaultDeviceName(),
          'kind': 'desktop',
          'platform': _wirePlatform(),
          'appVersion': _appVersion,
          'capabilities': <String, Object?>{
            'supportsWorktrees': true,
            'supportsLocalShell': true,
            'supportsCrossSession': s.crossSessionSendEnabled,
            'supportsFtsSearch': true,
          },
          'agents': agents,
          if (workspaceService.activeWorkspacePath != null &&
              workspaceService.activeWorkspacePath!.isNotEmpty)
            'activeWorkspacePath': workspaceService.activeWorkspacePath,
          if (mgr.activeSessionId != null)
            'activeSessionId': mgr.activeSessionId,
          'projects': projects,
          'sessions': sessions,
        },
      ),
    );
    _isRegisteredAsNode = true;
  }

  void _onLocalInventorySourceChanged() {
    if (_disposed || !isConnected || !_isRegisteredAsNode) return;
    _inventoryDebounce?.cancel();
    _inventoryDebounce = Timer(const Duration(milliseconds: 150), () {
      _inventoryDebounce = null;
      _sendNodeInventory();
    });
  }

  void _sendNodeInventory() {
    final conn = _connection;
    if (conn == null || conn.isClosed || !_isRegisteredAsNode) return;
    final mgr = getSessionManager();
    conn.send(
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
  // Incoming WebSocket frame routing
  // ---------------------------------------------------------------------------

  void _handleIncomingEnvelope(HubEnvelope env) {
    if (_disposed) return;
    switch (env.type) {
      case HubMessageType.ack:
        final detail = env.payload['detail'];
        if (detail == 'registered') {
          _isRegisteredAsNode = true;
          notifyListeners();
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
      case HubMessageType.nodePresence:
        _handleNodePresence(env);
      case HubMessageType.nodeInventory:
        _handleNodeInventory(env);
      case HubMessageType.sessionCreate:
        unawaited(_handleIncomingSessionCreate(env));
      case HubMessageType.sessionConfigSet:
        unawaited(_handleIncomingSessionConfigSet(env));
      case HubMessageType.sessionSubscribe:
        _handleIncomingSessionSubscribe(env);
      case HubMessageType.sessionUnsubscribe:
        _handleIncomingSessionUnsubscribe(env);
      case HubMessageType.sessionSnapshot:
        _handleIncomingSessionSnapshot(env);
      case HubMessageType.sessionDelta:
        _handleIncomingSessionDelta(env);
      case HubMessageType.promptSend || HubMessageType.sessionPromptAlias:
        unawaited(_handleIncomingPromptSend(env));
      case HubMessageType.promptCancel:
        _handleIncomingPromptCancel(env);
      case HubMessageType.approvalRequested ||
          HubMessageType.approvalRequestAlias:
        _handleIncomingApprovalRequested(env);
      case HubMessageType.approvalDecide ||
          HubMessageType.approvalDecisionAlias:
        _handleIncomingApprovalDecide(env);
      case HubMessageType.approvalResolved:
        _handleIncomingApprovalResolved(env);
      case HubMessageType.sendToSession || HubMessageType.sessionDispatchAlias:
        unawaited(_handleIncomingSendToSession(env));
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
    notifyListeners();
    if (sawUnknownNode) {
      unawaited(refreshNodes());
    }
  }

  void _handleNodeInventory(HubEnvelope env) {
    final nodeId =
        (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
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
          projects: projects ?? const <HubRemoteProject>[],
          sessions: sessions ?? const <HubRemoteSession>[],
          activeSessionCount: sessions?.length ?? 0,
        ),
      );
    }
    _nodes = List<HubNodeInfo>.unmodifiable(next);
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Node-side handlers (incoming commands from remote clients via Hub)
  // ---------------------------------------------------------------------------

  Future<void> _handleIncomingSessionCreate(HubEnvelope env) async {
    final conn = _connection;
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
          conn?.send(
            HubEnvelope(
              type: HubMessageType.error,
              nodeId: localNodeId.isNotEmpty ? localNodeId : null,
              correlationId: corr,
              payload: <String, Object?>{
                'code': 'session_create_failed',
                'message': errMsg,
              },
            ),
          );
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
        conn?.send(
          HubEnvelope(
            type: HubMessageType.error,
            nodeId: localNodeId.isNotEmpty ? localNodeId : null,
            correlationId: corr,
            payload: const <String, Object?>{
              'code': 'session_create_failed',
              'message': 'Created session could not be resolved.',
            },
          ),
        );
        return;
      }

      final serialized = _serializeSession(
        createdController,
        activeSessionId: getSessionManager().activeSessionId,
      );
      _sendNodeInventory();
      conn?.send(
        HubEnvelope(
          type: HubMessageType.ack,
          nodeId: localNodeId.isNotEmpty ? localNodeId : null,
          correlationId: corr,
          payload: <String, Object?>{
            'ok': true,
            'detail': 'session_created',
            'session': serialized,
          },
        ),
      );
    } catch (err) {
      conn?.send(
        HubEnvelope(
          type: HubMessageType.error,
          nodeId: localNodeId.isNotEmpty ? localNodeId : null,
          correlationId: corr,
          payload: <String, Object?>{
            'code': 'session_create_failed',
            'message': err.toString(),
          },
        ),
      );
    }
  }

  Future<void> _handleIncomingSessionConfigSet(HubEnvelope env) async {
    final conn = _connection;
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final configId = (env.payload['configId'] as String?)?.trim() ?? '';
    final value = (env.payload['value'] as String?) ?? '';
    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) {
      conn?.send(
        HubEnvelope(
          type: HubMessageType.error,
          nodeId: localNodeId.isNotEmpty ? localNodeId : null,
          correlationId: corr,
          payload: <String, Object?>{
            'code': 'session_not_found',
            'message': 'Session not found: $sessionId',
          },
        ),
      );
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
      _sendNodeInventory();
      conn?.send(
        HubEnvelope(
          type: HubMessageType.ack,
          nodeId: localNodeId.isNotEmpty ? localNodeId : null,
          correlationId: corr,
          payload: const <String, Object?>{
            'ok': true,
            'detail': 'config_updated',
          },
        ),
      );
    } catch (err) {
      conn?.send(
        HubEnvelope(
          type: HubMessageType.error,
          nodeId: localNodeId.isNotEmpty ? localNodeId : null,
          correlationId: corr,
          payload: <String, Object?>{
            'code': 'config_update_failed',
            'message': err.toString(),
          },
        ),
      );
    }
  }

  void _handleIncomingSessionSubscribe(HubEnvelope env) {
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

  void _handleIncomingSessionUnsubscribe(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    _detachLocalTracker(sessionId);
  }

  Future<void> _handleIncomingPromptSend(HubEnvelope env) async {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final prompt = (env.payload['prompt'] as String?) ?? '';
    final dispatchMode =
        (env.payload['dispatchMode'] as String?)?.trim() ?? 'normal';
    final senderDeviceName =
        (env.payload['senderDeviceName'] as String?)?.trim();
    if (sessionId.isEmpty || prompt.trim().isEmpty) return;

    final controller = getSessionManager().sessionById(sessionId);
    if (controller == null) return;
    controller.ensureEntriesLoaded();

    if (dispatchMode == 'steer' && controller.state.isBusy) {
      await controller.instantSendPrompt(
        prompt,
        senderDeviceName: senderDeviceName,
      );
    } else {
      await controller.sendPrompt(
        prompt,
        senderDeviceName: senderDeviceName,
      );
    }
  }

  void _handleIncomingPromptCancel(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final controller = getSessionManager().sessionById(sessionId);
    controller?.cancelTurn();
  }

  void _handleIncomingApprovalDecide(HubEnvelope env) {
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

  Future<void> _handleIncomingSendToSession(HubEnvelope env) async {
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

    final conn = _connection;
    if (conn == null || conn.isClosed || callerNodeId.isEmpty) return;
    conn.send(
      HubEnvelope(
        type: HubMessageType.sendToSessionResult,
        nodeId: callerNodeId,
        correlationId: correlationId,
        payload: resultBody,
      ),
    );
  }

  void _handleIncomingSendToSessionResult(HubEnvelope env) {
    final corr = env.correlationId;
    if (corr == null || corr.isEmpty) return;
    final waiter = _dispatchWaiters.remove(corr);
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete(env.payload);
    }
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

  void _clearLocalTrackers() {
    for (final tracker in _localTrackers.values) {
      tracker.coalesceTimer?.cancel();
      tracker.controller.removeListener(tracker.listener);
    }
    _localTrackers.clear();
    _localApprovalsById.clear();
  }

  void _diffAndQueueLocalSession(_LocalSessionStreamTracker tracker) {
    if (_disposed || !isConnected) return;
    final st = tracker.controller.state;
    final ops = <Map<String, Object?>>[];

    // 1. Detect appended or updated transcript entries.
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

        if (nextText.length > prevText.length &&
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

    // 2. Detect status/activity transitions.
    if (st.status != tracker.lastStatus ||
        st.activityState.name != tracker.lastActivityState) {
      ops.add(<String, Object?>{
        'op': 'status_update',
        'status': st.status.name,
        'activityState': st.activityState.name,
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

    if (ops.isNotEmpty) {
      tracker.pendingOps.addAll(ops);
      tracker.coalesceTimer ??= Timer(
        const Duration(milliseconds: 16),
        () => _flushLocalSessionDelta(tracker),
      );
    }

    // 3. Detect pending permission changes.
    final pendingPerm = st.pendingPermission;
    if (pendingPerm != null &&
        tracker.activeApprovalReceivedAt != pendingPerm.receivedAt) {
      _publishLocalPermissionApproval(tracker, pendingPerm);
    } else if (pendingPerm == null && tracker.activeApprovalId != null) {
      // Resolved locally on this machine: clear on remote clients via Hub.
      final clearedId = tracker.activeApprovalId!;
      tracker.activeApprovalId = null;
      tracker.activeApprovalReceivedAt = null;
      _localApprovalsById.remove(clearedId);
      final conn = _connection;
      if (conn != null && !conn.isClosed) {
        conn.send(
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
    if (_disposed || !isConnected || tracker.pendingOps.isEmpty) return;
    final ops = List<Map<String, Object?>>.of(tracker.pendingOps);
    tracker.pendingOps.clear();
    tracker.seq += 1;

    _connection?.send(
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
    final conn = _connection;
    if (conn == null || conn.isClosed) return;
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
    conn.send(
      HubEnvelope(
        type: HubMessageType.approvalRequested,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        payload: payload.toJson(),
      ),
    );
  }

  void _sendSessionSnapshot(SessionController controller, {required int seq}) {
    final conn = _connection;
    if (conn == null || conn.isClosed) return;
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

    conn.send(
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
  // Client-side handlers (mirroring remote sessions & approvals)
  // ---------------------------------------------------------------------------

  void _handleIncomingSessionSnapshot(HubEnvelope env) {
    final headerRaw = env.payload['header'];
    final headerMap = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final nodeId =
        env.nodeId ?? (headerMap['nodeId'] as String?) ?? '';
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

    _remoteMirrors[key] = (existing ??
            RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
        .copyWith(
          header: header,
          entries: entries,
          configOptions: configOptions,
          lastSeq: seq,
          isSubscribed: true,
        );
    _syncMirrorController(key);
    notifyListeners();
  }

  void _handleIncomingSessionDelta(HubEnvelope env) {
    final nodeId =
        (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
    final sessionId = (env.payload['sessionId'] as String?) ?? '';
    if (nodeId.isEmpty || sessionId.isEmpty) return;

    final key = mirrorKey(nodeId, sessionId);
    final existing =
        _remoteMirrors[key] ??
        RemoteSessionMirror(
          nodeId: nodeId,
          sessionId: sessionId,
          header: _findKnownSessionHeader(nodeId, sessionId),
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
        case 'status_update':
          final nextStatus = op['status'] as String?;
          if (nextStatus != null && nextStatus.isNotEmpty && header != null) {
            header = header.copyWith(
              status: nextStatus,
              entryCount: entries.length,
              updatedAt: DateTime.now().toUtc(),
            );
          }
      }
    }

    if (header != null && header.entryCount != entries.length) {
      header = header.copyWith(entryCount: entries.length);
    }

    _remoteMirrors[key] = existing.copyWith(
      header: header,
      entries: List<HubRemoteTranscriptEntry>.unmodifiable(entries),
      lastSeq: seq > existing.lastSeq ? seq : existing.lastSeq,
    );
    _syncMirrorController(key);
    notifyListeners();
  }

  void _handleIncomingApprovalRequested(HubEnvelope env) {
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
          header: _findKnownSessionHeader(req.nodeId, req.sessionId),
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
    notifyListeners();
  }

  void _handleIncomingApprovalResolved(HubEnvelope env) {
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
      notifyListeners();
    }
  }

  void _handleSocketClosed() {
    if (_disposed) return;
    _clearLocalTrackers();
    _isRegisteredAsNode = false;
    _connection = null;
    _incomingSub = null;
    _failPendingDispatches('Relay Hub WebSocket closed.');
    if (_intentionalDisconnect) {
      _setState(HubRelayConnectionState.disconnected, error: _lastError);
    } else {
      _log('Relay Hub connection closed unexpectedly.');
      _setState(
        HubRelayConnectionState.error,
        error: 'Connection closed by Relay Hub.',
      );
    }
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
      'entryCount': st.entriesLoaded ? st.entries.length : st.persistedEntryCount,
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
            : localDeviceName,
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
        if (entry.exitCode != null) 'exitCode': entry.exitCode,
        'sharedWithAgent': entry.sharedWithAgent,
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
        if (entry.outputText != null && entry.outputText!.isNotEmpty)
          'output': entry.outputText,
      },
    };
  }

  static String _entryText(TranscriptEntry entry) => switch (entry) {
    UserPromptEntry(:final text) => text,
    AssistantMessageEntry(:final text) => text,
    ThoughtEntry(:final text) => text,
    ToolCallEntry(:final title, :final outputText) =>
      outputText == null ? title : '$title\n$outputText',
    LocalShellEntry(:final command, :final combinedOutput) =>
      '$command\n$combinedOutput',
    ProviderHandoffEntry(:final summaryNote) => summaryNote ?? '',
  };

  static bool _entryStreaming(TranscriptEntry entry) => switch (entry) {
    AssistantMessageEntry(:final isStreaming) => isStreaming,
    _ => false,
  };

  HubRemoteSession? _findKnownSessionHeader(String nodeId, String sessionId) {
    for (final node in _nodes) {
      if (node.nodeId != nodeId) continue;
      for (final session in node.sessions) {
        if (session.id == sessionId) return session;
      }
    }
    return null;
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

  String _wirePlatform() {
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    return 'linux';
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
    notifyListeners();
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

  void _setState(HubRelayConnectionState next, {String? error}) {
    _connectionState = next;
    _lastError = error;
    notifyListeners();
  }

  void _setError(String? error) {
    _lastError = error;
    notifyListeners();
  }

  void _log(String message) {
    if (_disposed) return;
    logBuffer?.add(LogSource.app, '[RelayHub] $message', tag: 'relay');
  }

  @override
  void dispose() {
    _disposed = true;
    _inventoryDebounce?.cancel();
    workspaceService.removeListener(_onLocalInventorySourceChanged);
    if (_sessionManagerAttached) {
      getSessionManager().removeListener(_onLocalInventorySourceChanged);
    }
    _clearLocalTrackers();
    for (final c in _mirrorControllers.values) {
      c.dispose();
    }
    _mirrorControllers.clear();
    unawaited(_remoteEventBus.dispose());
    unawaited(_incomingSub?.cancel());
    unawaited(_connection?.close());
    _failPendingDispatches('HubRelayService disposed.');
    super.dispose();
  }
}
