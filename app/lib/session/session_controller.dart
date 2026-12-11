import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../agents/agent_adapter.dart';
import '../agents/agent_connection.dart';
import '../agents/agent_profile.dart';
import '../agents/agent_registry.dart';
import '../agents/composer_attachment.dart';
import '../infra/app_paths.dart';
import '../infra/log_buffer.dart';
import '../infra/platform_browser.dart';
import '../infra/polyglot_browser_mcp_server.dart';
import '../infra/polyglot_cu_mcp_server.dart';
import '../infra/polyglot_db.dart';
import '../infra/polyglot_local_api_server.dart';
import '../infra/polyglot_plan_mcp_server.dart';
import '../infra/process_output_decoder.dart';
import '../infra/process_runner.dart';
import '../services/shell_assistant_service.dart';
import '../services/skills_registry.dart';
import 'agent_state_event.dart';
import 'session_reducer.dart';
import 'slash_command_catalog.dart';
import 'transcript_models.dart';
import 'user_question.dart';

/// Factory hook for establishing an [AgentConnection] (injectable for tests).
typedef AgentConnectionFactory = Future<AgentConnection> Function({
  required AgentProfile profile,
  required String workingDirectory,
  String? executableOverride,
  PermissionRequestHandler? onPermissionRequest,
});

/// Callback notified whenever a session receives fresh live ACP capabilities,
/// `configOptions`, tier metadata, or slash commands (for SQLite caching).
typedef LiveCapabilitiesCallback = void Function({
  required String agentId,
  InitializeResult? initResult,
  SessionNewResult? sessionResult,
  List<ConfigOption>? configOptions,
  List<AvailableCommand>? commands,
});

/// Remote RPC callbacks attached to a mirrored [SessionController] backed by
/// `HubRelayService` so remote sessions reuse the exact native `TranscriptView`,
/// `ApprovalBar`, and `ComposerBar`.
final class RemoteSessionDelegate {
  const RemoteSessionDelegate({
    required this.nodeId,
    required this.remoteSessionId,
    required this.onSendPrompt,
    required this.onCancelTurn,
    required this.onRespondToPermission,
    required this.onSetConfigOption,
    this.onRunShellCommand,
    this.onReconnect,
    this.getLocalNodeId,
    this.getLocalDeviceName,
  });

  final String nodeId;
  final String remoteSessionId;
  final Future<void> Function(String text, {String dispatchMode}) onSendPrompt;
  final VoidCallback onCancelTurn;
  final void Function(PermissionOutcome outcome) onRespondToPermission;
  final Future<bool> Function({
    String? configId,
    String? value,
    String? modelId,
    String? modeId,
  })
  onSetConfigOption;
  final Future<void> Function(String command, {required bool sharedWithAgent})?
  onRunShellCommand;
  final VoidCallback? onReconnect;
  final String? Function()? getLocalNodeId;
  final String? Function()? getLocalDeviceName;
}

/// Controls a single Polyglot conversation session, supporting:
/// - Cold SQLite restoration at 0% idle CPU
/// - 3-tier uniform restart resume (`Cold SQLite → session/resume·load → Handoff`)
/// - In-thread cross-provider relay (`Antigravity ↔ Codex ↔ Custom ACP`)
/// - Multimodal prompts (images + `@` files/folders) and Codex `speed` / `Plan`
final class SessionController extends ChangeNotifier {
  SessionController({
    required String id,
    required AgentProfile profile,
    required String workspacePath,
    required this._eventBus,
    required this._connectAgent,
    this._executableOverride,
    this.autoCancelPermissions = false,
    this._preferredModelId,
    this._preferredThoughtLevel,
    String? preferredModeId,
    this.onPermissionRequested,
    this.onLiveCapabilities,
    this.database,
    this.planMcpServer,
    this.browserMcpServer,
    this.shouldAttachBrowserMcp,
    this.extraBrowserMcpConfigs,
    this.computerUseMcpServer,
    this.shouldAttachComputerUseMcp,
    this.localApiServer,
    this.shouldAttachLocalApiMcp,
    this.shouldPersistQueue,
    this.defaultSkillsRegistry,
    this.shellAssistant,
    ProcessRunner? processRunner,
    AgentCapabilityProfile? cachedCapabilities,
    String? initialTitle,
    String? parentSessionId,
    DateTime Function()? clock,
  }) : _profile = profile,
       _remoteDelegate = null,
       _preferredModeId = preferredModeId,
       _processRunner = processRunner ?? IoProcessRunner(),
       _clock = clock ?? DateTime.now,
       _state = SessionSnapshot(
         id: id,
         agentProfileId: profile.id,
         workspacePath: workspacePath,
         title: initialTitle,
         parentSessionId: parentSessionId,
         participatingAgentIds: [profile.id],
         bypassPermissions:
             preferredModeId == SessionSnapshot.bypassPermissionsModeId,
         configOptions: cachedCapabilities?.configOptions ?? const [],
         availableCommands: cachedCapabilities?.commands ?? const [],
         activeTierLabel: cachedCapabilities?.tierLabel,
         createdAt: (clock ?? DateTime.now)(),
         updatedAt: (clock ?? DateTime.now)(),
       );

  /// Restores a persisted session in cold state without launching any process.
  SessionController.restored({
    required SessionSnapshot snapshot,
    required this._profile,
    required this._eventBus,
    required this._connectAgent,
    this._executableOverride,
    this.autoCancelPermissions = false,
    this.onPermissionRequested,
    this.onLiveCapabilities,
    this.database,
    this.planMcpServer,
    this.browserMcpServer,
    this.shouldAttachBrowserMcp,
    this.extraBrowserMcpConfigs,
    this.computerUseMcpServer,
    this.shouldAttachComputerUseMcp,
    this.localApiServer,
    this.shouldAttachLocalApiMcp,
    this.shouldPersistQueue,
    this.defaultSkillsRegistry,
    this.shellAssistant,
    ProcessRunner? processRunner,
    DateTime Function()? clock,
  }) : _remoteDelegate = null,
       _preferredModelId = snapshot.currentModelId,
       _preferredThoughtLevel = snapshot.thoughtLevelConfigOption?.currentValue,
       _preferredModeId = snapshot.currentModeId,
       _processRunner = processRunner ?? IoProcessRunner(),
       _clock = clock ?? DateTime.now,
       _state = snapshot.copyWith(
         isColdRestored: true,
         configOptions: AgentAdapterFactory.forProfile(
           _profile,
         ).normalizeConfigOptions(snapshot.configOptions),
       ),
       _entryCounter = snapshot.entriesLoaded
           ? snapshot.entries.length
           : snapshot.persistedEntryCount {
    if (_state.entriesLoaded &&
        (_state.touchedFiles.isNotEmpty || _state.allDiffs.isNotEmpty)) {
      unawaited(refreshTouchedFileStatuses());
    }
  }

  /// Constructs a remote-mirrored session controller backed by [remoteDelegate]
  /// (Relay Hub Protocol v1) without launching any local ACP process or
  /// persisting to the local SQLite database.
  SessionController.remote({
    required SessionSnapshot snapshot,
    required this._profile,
    required this._eventBus,
    required this._remoteDelegate,
    DateTime Function()? clock,
  }) : _preferredModelId = snapshot.currentModelId,
       _preferredThoughtLevel = snapshot.thoughtLevelConfigOption?.currentValue,
       _preferredModeId = snapshot.currentModeId,
       autoCancelPermissions = false,
       onPermissionRequested = null,
       onLiveCapabilities = null,
       database = null,
       planMcpServer = null,
       browserMcpServer = null,
       shouldAttachBrowserMcp = null,
       extraBrowserMcpConfigs = null,
       computerUseMcpServer = null,
       shouldAttachComputerUseMcp = null,
       localApiServer = null,
       shouldAttachLocalApiMcp = null,
       shouldPersistQueue = null,
       defaultSkillsRegistry = null,
       shellAssistant = null,
       _connectAgent = _unsupportedRemoteConnect,
       _processRunner = IoProcessRunner(),
       _clock = clock ?? DateTime.now,
       _state = snapshot;

  static Future<AgentConnection> _unsupportedRemoteConnect({
    required AgentProfile profile,
    required String workingDirectory,
    String? executableOverride,
    PermissionRequestHandler? onPermissionRequest,
  }) => Future<AgentConnection>.error(
    StateError('Remote mirror controller does not spawn local agents.'),
  );

  /// Whether this controller mirrors a session hosted on a remote Relay Node.
  bool get isRemoteMirror => _remoteDelegate != null;

  /// Updates the mirrored remote snapshot in place (never writes local SQLite).
  void applyRemoteState(SessionSnapshot snapshot, {AgentProfile? profile}) {
    if (_disposed || _remoteDelegate == null) return;
    if (profile != null) {
      _profile = profile;
    }
    _state = snapshot;
    notifyListeners();
  }

  AgentProfile _profile;
  final RemoteSessionDelegate? _remoteDelegate;
  String? _executableOverride;
  String? _preferredModelId;
  String? _preferredThoughtLevel;
  String? _preferredModeId;
  String? _pendingModelIdForNextTurn;
  String? _pendingThoughtLevelForNextTurn;
  String? _pendingModeIdForNextTurn;
  String? _attachedMcpSignature;
  final bool autoCancelPermissions;
  final ValueChanged<PermissionRequest>? onPermissionRequested;
  final LiveCapabilitiesCallback? onLiveCapabilities;
  final PolyglotDatabase? database;
  final PolyglotPlanMcpServer? planMcpServer;
  final PolyglotBrowserMcpServer? browserMcpServer;
  final bool Function()? shouldAttachBrowserMcp;
  final Future<List<Map<String, Object?>>> Function()? extraBrowserMcpConfigs;
  final PolyglotComputerUseMcpServer? computerUseMcpServer;
  final bool Function()? shouldAttachComputerUseMcp;
  final PolyglotLocalApiServer? localApiServer;
  final bool Function()? shouldAttachLocalApiMcp;
  final bool Function()? shouldPersistQueue;
  final SkillsRegistry? defaultSkillsRegistry;
  final ShellAssistantService? shellAssistant;
  final AgentStateEventBus _eventBus;
  final AgentConnectionFactory _connectAgent;
  final ProcessRunner _processRunner;
  final DateTime Function() _clock;

  SessionSnapshot _state;
  AgentConnection? _connection;
  StreamSubscription<SessionUpdateEvent>? _updateSub;
  StreamSubscription<ElicitationCompleteEvent>? _elicitationCompleteSub;
  StreamSubscription<int>? _unexpectedExitSub;
  Completer<PermissionOutcome>? _permissionCompleter;
  Completer<ElicitationResponse>? _elicitationCompleter;
  Completer<void>? _activeTurnSettled;
  List<String> _activeDelegationChain = const <String>[];
  int _entryCounter = 0;
  int _queueCounter = 0;
  int _turnGeneration = 0;
  bool _disposed = false;
  bool _suppressReplayChunks = false;
  bool _promptRpcInFlight = false;
  bool _handlingUnexpectedExit = false;
  int _consecutiveAutoReconnects = 0;
  bool _isInterruptingForInstantSend = false;
  DateTime? _activeTurnStartedAt;
  DateTime? _autonomousTurnStartedAt;
  Timer? _autonomousTurnSettleTimer;
  Timer? _chunkFlushTimer;
  Timer? _persistDebounceTimer;
  final StringBuffer _pendingChunkBuf = StringBuffer();
  bool? _pendingChunkIsThought;
  String? _pendingChunkMessageId;
  String? _pendingChunkPhase;
  int _fileStatusRefreshSeq = 0;
  final Set<String> _suppressedPlanToolIds = <String>{};
  final Set<String> _suppressedQuestionToolIds = <String>{};

  /// Optional structured handoff context prepended on the very next prompt
  /// (populated after in-thread provider relay or Tier-3 cold restart fallback).
  String? _pendingHandoffContext;

  /// Completed `!cmd` local shell entries buffered to be injected automatically
  /// on the very next outgoing prompt (`!!cmd` entries never enter this list).
  final List<LocalShellEntry> _pendingShellContextEntries = <LocalShellEntry>[];
  final Map<String, ManagedProcess> _runningShellProcesses =
      <String, ManagedProcess>{};
  final Set<String> _cancelledShellEntryIds = <String>{};

  /// Number of completed `!cmd` shell executions queued for the next prompt.
  int get pendingShellContextCount => _pendingShellContextEntries.length;

  /// Requests termination of an in-flight inline `!cmd` / `!!cmd` process.
  bool cancelLocalShellCommand(String entryId) {
    final proc = _runningShellProcesses[entryId];
    if (proc == null) return false;
    _cancelledShellEntryIds.add(entryId);
    proc.kill();
    return true;
  }

  /// Active ACP agent profile for this session.
  AgentProfile get profile => _profile;

  /// Executable override currently bound for [_profile].
  String? get executableOverride => _executableOverride;

  /// Current immutable snapshot of this session.
  SessionSnapshot get state => _state;

  /// Underlying live connection, if established.
  AgentConnection? get connection => _connection;

  /// Active cross-session delegation chain for the currently executing turn
  /// (empty for direct human-authored turns).
  List<String> get activeDelegationChain => _activeDelegationChain;

  /// Future that completes when the currently in-flight prompt turn settles,
  /// or `null` when idle.
  Future<void>? get activeTurnSettled => _activeTurnSettled?.future;

  /// Whether the active connected provider advertises native mid-turn steering
  /// without needing cancel-and-send.
  bool get supportsNativeSteer {
    final conn = _connection;
    if (conn == null || !conn.isConnected) return false;
    return AgentAdapterFactory.forProfile(
      _profile,
    ).supportsNativeSteer(conn.capabilities);
  }

  String _nextEntryId() => '${_state.id}-entry-${++_entryCounter}';
  String _nextQueueId() => '${_state.id}-queue-${++_queueCounter}';

  void _completeActiveTurnSettled() {
    final c = _activeTurnSettled;
    _activeTurnSettled = null;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
  }

  String _resolveEffectiveCwd() {
    if (_state.hasWorkspace) return _state.workspacePath;
    final scratchPath = AppPaths.resolve().scratchWorkspaceDirPath;
    try {
      final dir = Directory(scratchPath);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      return dir.path;
    } catch (_) {
      return Directory.systemTemp.path;
    }
  }

  Future<void> _handleUnexpectedExit(
    AgentConnection exitedConn,
    int exitCode,
  ) async {
    if (_disposed || _handlingUnexpectedExit || _connection != exitedConn) {
      return;
    }
    _handlingUnexpectedExit = true;
    flushPendingChunks();
    _completeActiveTurnSettled();
    _cancelAutonomousTurnTimer();
    try {
      await _updateSub?.cancel();
      _updateSub = null;
      await _elicitationCompleteSub?.cancel();
      _elicitationCompleteSub = null;
      await _unexpectedExitSub?.cancel();
      _unexpectedExitSub = null;
      _connection = null;

      if (_permissionCompleter != null && !_permissionCompleter!.isCompleted) {
        _permissionCompleter!.complete(const PermissionCancelled());
        _permissionCompleter = null;
      }
      if (_elicitationCompleter != null && !_elicitationCompleter!.isCompleted) {
        _elicitationCompleter!.complete(const ElicitationResponse.cancel());
        _elicitationCompleter = null;
      }

      // Mark session cold-restored while preserving `acpSessionId` and
      // `providerSessions` affinity so `connect()` runs 3-tier resume.
      // Also pause any staged prompt queue so queued prompts never fire blindly
      // after an unexpected crash.
      final exitedSnapshot = _state.copyWith(
        isColdRestored: true,
        clearPendingPermission: true,
        clearPendingQuestion: true,
        isQueuePaused: _state.queuedPrompts.isNotEmpty
            ? true
            : _state.isQueuePaused,
        queuePauseReason: _state.queuedPrompts.isNotEmpty
            ? PromptQueuePauseReason.error
            : _state.queuePauseReason,
      );

      if (_consecutiveAutoReconnects < 1) {
        _consecutiveAutoReconnects++;
        _updateState(
          exitedSnapshot.copyWith(
            status: SessionStatus.connecting,
            activityState: AgentActivityState.thinking,
            clearError: true,
            recoveryNotice:
                '${_profile.name} exited unexpectedly (code $exitCode) — reconnecting…',
          ),
          persist: false,
        );
        try {
          await connect();
          return;
        } catch (reconnectErr) {
          if (_disposed) return;
          final base = AgentConnection.classifyError(reconnectErr, _profile);
          _applyReduceResult(
            SessionReducer.fail(
              _state.copyWith(isColdRestored: true),
              error: AgentError(
                message:
                    '${_profile.name} exited unexpectedly (code $exitCode) and automatic reconnect failed: ${base.message}',
                isAuthError: base.isAuthError,
                isUnexpectedExit: true,
                exitCode: exitCode,
                fixHint:
                    'Click Reconnect to retry 3-tier resume, or copy redacted diagnostics.',
                cause: reconnectErr,
              ),
              now: _clock(),
            ),
            errorDetail: base.message,
          );
          _persistNow();
          return;
        }
      }

      _applyReduceResult(
        SessionReducer.fail(
          exitedSnapshot,
          error: AgentError(
            message: '${_profile.name} exited unexpectedly (code $exitCode).',
            isUnexpectedExit: true,
            exitCode: exitCode,
            fixHint:
                'Click Reconnect to resume via 3-tier session recovery, or copy redacted diagnostics.',
          ),
          now: _clock(),
        ),
        errorDetail: '${_profile.name} exited unexpectedly (code $exitCode).',
      );
      _persistNow();
    } finally {
      _handlingUnexpectedExit = false;
    }
  }

  /// Hydrates transcript entries from SQLite on demand when this controller
  /// was cold-restored as a lightweight header summary at startup (`O(1)` no-op
  /// once already loaded).
  void ensureEntriesLoaded() {
    if (_disposed || _state.entriesLoaded) return;
    final loaded = database?.loadSessionEntries(_state.id) ?? const [];
    _entryCounter = loaded.length;
    _state = _state.copyWith(
      entries: loaded,
      entriesLoaded: true,
      persistedEntryCount: loaded.length,
    );
    notifyListeners();
    if (_state.touchedFiles.isNotEmpty || _state.allDiffs.isNotEmpty) {
      unawaited(refreshTouchedFileStatuses());
    }
  }

  /// Flushes any buffered frame-coalesced streaming chunks immediately into
  /// [state] so turn completion, tool calls, or tests observe complete text.
  void flushPendingChunks() {
    _chunkFlushTimer?.cancel();
    _chunkFlushTimer = null;
    if (_pendingChunkBuf.isEmpty || _pendingChunkIsThought == null) {
      _pendingChunkBuf.clear();
      _pendingChunkIsThought = null;
      _pendingChunkMessageId = null;
      _pendingChunkPhase = null;
      return;
    }
    final bufferedText = _pendingChunkBuf.toString();
    final isThought = _pendingChunkIsThought!;
    final messageId = _pendingChunkMessageId;
    final phase = _pendingChunkPhase;
    _pendingChunkBuf.clear();
    _pendingChunkIsThought = null;
    _pendingChunkMessageId = null;
    _pendingChunkPhase = null;
    if (_disposed) return;

    final SessionUpdate synthetic = isThought
        ? AgentThoughtChunkUpdate(content: TextContent(bufferedText))
        : AgentMessageChunkUpdate(
            content: TextContent(bufferedText),
            messageId: messageId,
            phase: phase,
          );
    final reduced = SessionReducer.reduceUpdate(
      _state,
      synthetic,
      now: _clock(),
      nextEntryId: _nextEntryId,
    );
    _applyReduceResult(reduced);
    if (!_promptRpcInFlight) {
      _trackAutonomousTurnUpdate(synthetic);
    }
  }

  static const Duration _chunkCoalesceWindow = Duration(milliseconds: 16);
  static const Duration _persistDebounceWindow = Duration(milliseconds: 250);

  void _scheduleChunkCooldown() {
    _chunkFlushTimer?.cancel();
    _chunkFlushTimer = Timer(_chunkCoalesceWindow, () {
      _chunkFlushTimer = null;
      if (!_disposed && _pendingChunkBuf.isNotEmpty) {
        flushPendingChunks();
        // Keep trailing bursts paced at <= 60 fps.
        _chunkFlushTimer = Timer(_chunkCoalesceWindow, () {
          _chunkFlushTimer = null;
          if (!_disposed && _pendingChunkBuf.isNotEmpty) {
            flushPendingChunks();
          }
        });
      }
    });
  }

  void _schedulePersist() {
    if (_disposed || database == null) return;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = Timer(_persistDebounceWindow, () {
      _persistDebounceTimer = null;
      if (!_disposed) _persistNow();
    });
  }

  /// Launches the agent (if not yet connected) and attaches via 3-tier resume:
  /// 1. Native `session/resume` (if cold-restored & supported)
  /// 2. Native `session/load` (if cold-restored & supported, deduplicating replay)
  /// 3. Fresh `session/new` + SQLite handoff context fallback if prior turns exist
  Future<void> connect({bool manualRetry = false}) async {
    if (_disposed) return;
    final remote = _remoteDelegate;
    if (remote != null) {
      remote.onReconnect?.call();
      return;
    }
    ensureEntriesLoaded();
    if (manualRetry) {
      _consecutiveAutoReconnects = 0;
    }
    if (_connection != null && _connection!.isConnected && _state.isConnected) {
      return;
    }

    final wasCold = _state.isColdRestored;
    final previousAcpId = _state.acpSessionId;
    final hadPriorHistory = _state.entries.isNotEmpty;
    final effectiveCwd = _resolveEffectiveCwd();

    final isCodexColdStart =
        _profile.providerKind == AgentProviderKind.codex &&
        (_executableOverride == null || _executableOverride!.trim().isEmpty) &&
        CodexAgentAdapter.needsFirstTimeDownload(
          environment: DesktopShellEnvironment.effectiveEnvironment,
        );
    _updateState(
      _state.copyWith(
        status: SessionStatus.connecting,
        clearError: true,
        recoveryNotice: isCodexColdStart
            ? 'Preparing Codex ACP (first-time download, up to 2 min)…'
            : null,
      ),
      persist: false,
    );

    try {
      final conn = await _connectAgent(
        profile: _profile,
        workingDirectory: effectiveCwd,
        executableOverride: _executableOverride,
        onPermissionRequest: _handlePermissionRequest,
      );
      if (_disposed) {
        await conn.disconnect();
        return;
      }

      _connection = conn;

      // Subscribe before session/load so non-replay updates (commands, options)
      // are captured while duplicate replayed history chunks are suppressed.
      await _updateSub?.cancel();
      await _elicitationCompleteSub?.cancel();
      await _unexpectedExitSub?.cancel();
      conn.client.onElicitationRequest = _handleElicitationRequest;
      _updateSub = conn.client.updates.listen(_handleSessionUpdate);
      _elicitationCompleteSub = conn.client.elicitationCompletions.listen((ev) {
        if (_disposed) return;
        if (_state.pendingQuestion?.id == ev.elicitationId) {
          _applyReduceResult(SessionReducer.clearPendingQuestion(_state));
        }
      });
      _unexpectedExitSub = conn.onUnexpectedExit.listen((code) {
        if (_disposed || _connection != conn) return;
        unawaited(_handleUnexpectedExit(conn, code));
      });

      // Attach Polyglot's built-in local loopback Plan/Browser/Computer Use MCP
      // servers whenever enabled in Settings and supported by the agent.
      final caps = conn.capabilities;
      final mcpBundle = await _collectSessionMcpServers(caps);
      final sessionMcpServers = mcpBundle.servers;
      final sessionSystemPrompt = mcpBundle.systemPrompt;

      SessionNewResult created;
      var usedNativeResume = false;

      if (wasCold && previousAcpId != null && previousAcpId.isNotEmpty) {
        if (caps.sessionCapabilities.resume) {
          try {
            created = await conn.client.resumeSession(
              sessionId: previousAcpId,
              cwd: effectiveCwd,
              mcpServers: sessionMcpServers,
              systemPrompt: sessionSystemPrompt,
            );
            usedNativeResume = true;
          } catch (_) {
            final loaded = await _tryLoadOrNew(
              conn,
              previousAcpId,
              caps,
              cwd: effectiveCwd,
              mcpServers: sessionMcpServers,
              systemPrompt: sessionSystemPrompt,
            );
            created = loaded.result;
            usedNativeResume = loaded.resumed;
          }
        } else if (caps.loadSession || caps.sessionCapabilities.load) {
          final loaded = await _tryLoadOrNew(
            conn,
            previousAcpId,
            caps,
            cwd: effectiveCwd,
            mcpServers: sessionMcpServers,
            systemPrompt: sessionSystemPrompt,
          );
          created = loaded.result;
          usedNativeResume = loaded.resumed;
        } else {
          created = await _newSessionWithFallback(
            conn,
            cwd: effectiveCwd,
            mcpServers: sessionMcpServers,
            systemPrompt: sessionSystemPrompt,
          );
        }

        // Tier 3 fallback: if native resume/load failed or expired, upgrade any
        // queued delta (or missing context) to a FULL structured handoff so the
        // fresh session remembers everything from entry 0.
        if (!usedNativeResume && hadPriorHistory) {
          final summary = _state.buildHandoffContext();
          if (summary.isNotEmpty) {
            _pendingHandoffContext = summary;
          }
        } else if (usedNativeResume &&
            _pendingHandoffContext == null &&
            hadPriorHistory) {
          // Cold restore after app restart right after a provider switch:
          // replay only the delta turns added since this provider's last turn.
          final affinity = _state.providerSessions[_profile.id];
          if (affinity != null &&
              affinity.acpSessionId == created.sessionId &&
              affinity.syncedEntryCount < _state.entries.length) {
            final delta = _state.buildHandoffContext(
              fromEntryIndex: affinity.syncedEntryCount,
              isDelta: true,
            );
            if (delta.isNotEmpty) {
              _pendingHandoffContext = delta;
            }
          }
        }
      } else {
        created = await _newSessionWithFallback(
          conn,
          cwd: effectiveCwd,
          mcpServers: sessionMcpServers,
          systemPrompt: sessionSystemPrompt,
        );
      }

      if (_disposed) {
        await conn.disconnect();
        return;
      }
      _attachedMcpSignature = mcpBundle.signature;

      final adapter = AgentAdapterFactory.forProfile(_profile);
      final tierLabel = adapter.extractTierLabel(
        initResult: conn.initializeResult,
        sessionResult: created,
      );
      final extractedConfig = adapter.extractConfigOptions(
        initResult: conn.initializeResult,
        sessionResult: created,
      );
      final effectiveCreated = extractedConfig.isNotEmpty
          ? SessionNewResult(
              sessionId: created.sessionId,
              models: created.models,
              modes: created.modes,
              configOptions: extractedConfig,
              meta: created.meta,
            )
          : created;
      final extractedCommands = adapter.extractCommands(
        initResult: conn.initializeResult,
        sessionResult: effectiveCreated,
      );

      _applyReduceResult(
        SessionReducer.applySessionCreated(
          _state,
          effectiveCreated,
          now: _clock(),
          tierLabel: tierLabel,
          usedNativeResume: usedNativeResume,
        ),
      );
      if (_state.availableCommands.isEmpty && extractedCommands.isNotEmpty) {
        _applyReduceResult(
          SessionReducer.reduceUpdate(
            _state,
            AvailableCommandsUpdate(commands: extractedCommands),
            now: _clock(),
            nextEntryId: _nextEntryId,
          ),
        );
      }
      onLiveCapabilities?.call(
        agentId: _profile.id,
        initResult: conn.initializeResult,
        sessionResult: effectiveCreated,
        configOptions: effectiveCreated.configOptions,
        commands: extractedCommands.isNotEmpty ? extractedCommands : null,
      );
      await _applyPreferredDefaults();
      _persistNow();
    } catch (error) {
      final classified = AgentConnection.classifyError(error, _profile);
      _applyReduceResult(
        SessionReducer.fail(_state, error: classified, now: _clock()),
        errorDetail: classified.message,
      );
      rethrow;
    }
  }

  Future<SessionNewResult> _newSessionWithFallback(
    AgentConnection conn, {
    required String cwd,
    List<Map<String, Object?>> mcpServers = const [],
    Object? systemPrompt,
  }) async {
    try {
      return await conn.client.newSession(
        cwd: cwd,
        mcpServers: mcpServers,
        systemPrompt: systemPrompt,
      );
    } on AcpRpcException {
      if (systemPrompt != null) {
        // Retry gracefully if a custom agent advertises systemPrompt with a
        // non-standard schema.
        return conn.client.newSession(
          cwd: cwd,
          mcpServers: mcpServers,
        );
      }
      rethrow;
    }
  }

  Future<({SessionNewResult result, bool resumed})> _tryLoadOrNew(
    AgentConnection conn,
    String previousAcpId,
    AgentCapabilities caps, {
    required String cwd,
    List<Map<String, Object?>> mcpServers = const [],
    Object? systemPrompt,
  }) async {
    if (caps.loadSession || caps.sessionCapabilities.load) {
      _suppressReplayChunks = true;
      try {
        final loaded = await conn.client.loadSession(
          sessionId: previousAcpId,
          cwd: cwd,
          mcpServers: mcpServers,
          systemPrompt: systemPrompt,
        );
        return (result: loaded, resumed: true);
      } catch (_) {
        // Session expired or not recognized by agent; fall back cleanly.
      } finally {
        _suppressReplayChunks = false;
      }
    }
    final created = await _newSessionWithFallback(
      conn,
      cwd: cwd,
      mcpServers: mcpServers,
      systemPrompt: systemPrompt,
    );
    return (result: created, resumed: false);
  }

  Future<
    ({
      List<Map<String, Object?>> servers,
      Object? systemPrompt,
      String signature,
    })
  >
  _collectSessionMcpServers(AgentCapabilities caps) async {
    final canAttachHttpMcp = AgentAdapterFactory.forProfile(
      _profile,
    ).supportsHttpMcp(caps);
    final sessionMcpServers = <Map<String, Object?>>[];
    Object? sessionSystemPrompt;
    final mcp = planMcpServer;
    if (mcp != null && caps.mcpCapabilities.http) {
      try {
        await mcp.ensureStarted();
        mcp.registerSession(_state.id, applyExternalPlan);
        final cfg = mcp.mcpServerConfigForSession(_state.id);
        if (cfg != null) {
          sessionMcpServers.add(cfg);
          if (caps.sessionCapabilities.systemPrompt) {
            sessionSystemPrompt = PolyglotPlanMcpServer.systemPromptAppend;
          }
        }
      } catch (error) {
        debugPrint('PolyglotPlanMcpServer setup skipped: $error');
      }
    }
    final browserMcp = browserMcpServer;
    final attachBrowser = shouldAttachBrowserMcp?.call() ?? false;
    if (browserMcp != null && canAttachHttpMcp && attachBrowser) {
      try {
        await browserMcp.ensureStarted();
        final cfg = browserMcp.mcpServerConfig();
        if (cfg != null) sessionMcpServers.add(cfg);
      } catch (error) {
        debugPrint('PolyglotBrowserMcpServer setup skipped: $error');
      }
    }
    if (attachBrowser && extraBrowserMcpConfigs != null) {
      try {
        final extra = await extraBrowserMcpConfigs!();
        if (extra.isNotEmpty) {
          sessionMcpServers.addAll(extra);
        }
      } catch (error) {
        debugPrint('Third-party Browser MCP setup skipped: $error');
      }
    }
    final cuMcp = computerUseMcpServer;
    if (cuMcp != null &&
        canAttachHttpMcp &&
        (shouldAttachComputerUseMcp?.call() ?? false)) {
      try {
        await cuMcp.ensureStarted();
        final cfg = cuMcp.mcpServerConfig();
        if (cfg != null) sessionMcpServers.add(cfg);
      } catch (error) {
        debugPrint('PolyglotComputerUseMcpServer setup skipped: $error');
      }
    }
    final appApiMcp = localApiServer;
    if (appApiMcp != null &&
        canAttachHttpMcp &&
        (shouldAttachLocalApiMcp?.call() ?? true)) {
      try {
        await appApiMcp.ensureStarted();
        final cfg = appApiMcp.mcpServerConfigForSession(_state.id);
        if (cfg != null) sessionMcpServers.add(cfg);
      } catch (error) {
        debugPrint('PolyglotLocalApiServer MCP setup skipped: $error');
      }
    }
    final signature = jsonEncode(sessionMcpServers);
    return (
      servers: sessionMcpServers,
      systemPrompt: sessionSystemPrompt,
      signature: signature,
    );
  }

  /// Re-syncs the ACP session's `mcpServers` before the next user turn whenever
  /// MCP settings (Computer Use, Browser MCP, or browser provider mode) changed
  /// since the session was created/resumed, preserving conversation context via
  /// native `session/resume` or `session/load` (or handoff fallback).
  Future<void> _syncMcpServersBeforeNextTurnIfNeeded() async {
    final conn = _connection;
    final acpSessionId = _state.acpSessionId;
    if (conn == null ||
        acpSessionId == null ||
        !_state.isConnected ||
        _promptRpcInFlight ||
        _disposed) {
      return;
    }

    final caps = conn.capabilities;
    final desired = await _collectSessionMcpServers(caps);
    if (_disposed || _connection != conn) return;
    if (desired.signature == _attachedMcpSignature) return;

    final effectiveCwd = _resolveEffectiveCwd();

    SessionNewResult? refreshed;
    var usedNativeResume = false;
    try {
      if (caps.sessionCapabilities.resume) {
        try {
          refreshed = await conn.client.resumeSession(
            sessionId: acpSessionId,
            cwd: effectiveCwd,
            mcpServers: desired.servers,
            systemPrompt: desired.systemPrompt,
          );
          usedNativeResume = true;
        } catch (_) {
          final loaded = await _tryLoadOrNew(
            conn,
            acpSessionId,
            caps,
            cwd: effectiveCwd,
            mcpServers: desired.servers,
            systemPrompt: desired.systemPrompt,
          );
          refreshed = loaded.result;
          usedNativeResume = loaded.resumed;
        }
      } else if (caps.loadSession || caps.sessionCapabilities.load) {
        final loaded = await _tryLoadOrNew(
          conn,
          acpSessionId,
          caps,
          cwd: effectiveCwd,
          mcpServers: desired.servers,
          systemPrompt: desired.systemPrompt,
        );
        refreshed = loaded.result;
        usedNativeResume = loaded.resumed;
      } else {
        refreshed = await _newSessionWithFallback(
          conn,
          cwd: effectiveCwd,
          mcpServers: desired.servers,
          systemPrompt: desired.systemPrompt,
        );
      }
    } catch (error) {
      debugPrint('SessionController MCP re-sync skipped: $error');
      return;
    }

    if (_disposed || _connection != conn) return;
    _attachedMcpSignature = desired.signature;

    if (!usedNativeResume &&
        _state.entries.isNotEmpty &&
        _pendingHandoffContext == null) {
      final summary = _state.buildHandoffContext();
      if (summary.isNotEmpty) {
        _pendingHandoffContext = summary;
      }
    }

    final adapter = AgentAdapterFactory.forProfile(_profile);
    final extractedConfig = adapter.extractConfigOptions(
      initResult: conn.initializeResult,
      sessionResult: refreshed,
    );
    var nextState = _state.copyWith(
      acpSessionId: refreshed.sessionId,
      models: refreshed.models ?? _state.models,
      modes: refreshed.modes ?? _state.modes,
      configOptions: extractedConfig.isNotEmpty
          ? extractedConfig
          : (refreshed.configOptions.isNotEmpty
                ? refreshed.configOptions
                : _state.configOptions),
    );
    if (refreshed.sessionId != acpSessionId) {
      final updatedAffinity = Map<String, ProviderSessionAffinity>.of(
        nextState.providerSessions,
      );
      updatedAffinity[_profile.id] = ProviderSessionAffinity(
        acpSessionId: refreshed.sessionId,
        syncedEntryCount: nextState.entries.length,
      );
      nextState = nextState.copyWith(providerSessions: updatedAffinity);
    }
    _updateState(nextState);
    await _applyPreferredDefaults();
  }

  /// Flushes any model, reasoning effort, or permission mode choices that were
  /// changed by the user while a turn was running so they take effect cleanly
  /// before the next prompt.
  Future<void> _flushPendingTurnConfigChanges() async {
    if (_disposed ||
        _promptRpcInFlight ||
        _state.isBusy ||
        _connection == null ||
        !_state.isConnected) {
      return;
    }

    final pendingModel = _pendingModelIdForNextTurn;
    final pendingThought = _pendingThoughtLevelForNextTurn;
    final pendingMode = _pendingModeIdForNextTurn;

    if (pendingModel != null) {
      _pendingModelIdForNextTurn = null;
      await selectModel(pendingModel);
    }
    if (_disposed || _promptRpcInFlight) return;

    if (pendingThought != null) {
      _pendingThoughtLevelForNextTurn = null;
      final thoughtOpt = _state.thoughtLevelConfigOption;
      if (thoughtOpt != null &&
          thoughtOpt.options.any((c) => c.value == pendingThought)) {
        await selectThoughtLevel(pendingThought);
      }
    }
    if (_disposed || _promptRpcInFlight) return;

    if (pendingMode != null) {
      _pendingModeIdForNextTurn = null;
      await _sendUnderlyingModeToAgent(pendingMode);
    }
  }

  /// Probes the local filesystem for every unique file path referenced by
  /// [SessionSnapshot.touchedFiles] and [SessionSnapshot.allDiffs], updating
  /// [SessionSnapshot.deletedFilePaths] with canonical keys that no longer
  /// exist on disk.
  ///
  /// Only checks disk existence when the session workspace directory exists on
  /// disk or the target file's parent directory exists on disk, so synthetic
  /// test paths (e.g. `/repo/...`) are never falsely flagged as deleted.
  Future<void> refreshTouchedFileStatuses() async {
    if (_disposed) return;
    final seq = ++_fileStatusRefreshSeq;
    final snapshot = _state;
    final candidatePaths = <String>{
      for (final file in snapshot.touchedFiles) file.path,
      for (final diff in snapshot.allDiffs) diff.path,
    };
    if (candidatePaths.isEmpty) {
      if (snapshot.deletedFilePaths.isNotEmpty) {
        final next = SessionReducer.setDeletedFilePaths(
          _state,
          const <String>{},
        );
        if (!identical(next, _state)) {
          _updateState(next, persist: false);
        }
      }
      return;
    }

    final workspacePath = snapshot.workspacePath.trim();
    final workspaceExists =
        snapshot.hasWorkspace && Directory(workspacePath).existsSync();

    final deletedKeys = <String>{};
    for (final rawPath in candidatePaths) {
      if (_disposed || seq != _fileStatusRefreshSeq) return;
      final norm = normalizeAcpPath(rawPath);
      if (norm.isEmpty) continue;
      final isAbs =
          p.isAbsolute(norm) ||
          norm.startsWith('/') ||
          RegExp(r'^[A-Za-z]:/').hasMatch(norm);
      final String resolved;
      if (isAbs) {
        resolved = norm;
      } else if (snapshot.hasWorkspace) {
        resolved = p.normalize(p.join(workspacePath, norm));
      } else {
        continue;
      }

      final file = File(resolved);
      var canVerify = workspaceExists;
      if (!canVerify) {
        try {
          canVerify = await file.parent.exists();
        } catch (_) {
          canVerify = false;
        }
      }
      if (!canVerify) continue;

      try {
        final exists = await file.exists();
        if (!exists) {
          deletedKeys.add(canonicalFileKey(norm));
          deletedKeys.add(canonicalFileKey(resolved));
        }
      } catch (_) {
        // Ignore transient filesystem errors when probing existence.
      }
    }

    if (_disposed || seq != _fileStatusRefreshSeq) return;
    final next = SessionReducer.setDeletedFilePaths(_state, deletedKeys);
    if (!identical(next, _state)) {
      _updateState(next, persist: false);
    }
  }

  /// Applies a live execution plan update pushed directly from Polyglot's
  /// built-in loopback MCP `polyglot_plan:update_plan` tool.
  void applyExternalPlan(List<PlanEntry> entries) {
    if (_disposed || entries.isEmpty) return;
    _applyReduceResult(
      SessionReducer.reduceUpdate(
        _state,
        PlanUpdate(entries: entries),
        now: _clock(),
        nextEntryId: _nextEntryId,
      ),
    );
    _persistNow();
  }

  void _handleSessionUpdate(SessionUpdateEvent event) {
    if (_disposed) return;
    if (_state.acpSessionId != null && event.sessionId != _state.acpSessionId) {
      return;
    }
    final update = event.update;
    if (_suppressReplayChunks &&
        (update is UserMessageChunkUpdate ||
            update is AgentMessageChunkUpdate ||
            update is AgentThoughtChunkUpdate ||
            update is ToolCallStartUpdate ||
            update is ToolCallPatchUpdate)) {
      return;
    }

    // Track internal plan checklist / Guardian Review & ask_question tool calls
    // so follow-up status patches never create phantom "Tool call" rows.
    if (update is ToolCallStartUpdate &&
        SessionReducer.isInternalPlanToolCall(update)) {
      _suppressedPlanToolIds.add(update.toolCallId);
    } else if (update is ToolCallStartUpdate &&
        PendingQuestionPrompt.isAskQuestionTool(update.name, update.title)) {
      _suppressedQuestionToolIds.add(update.toolCallId);
    } else if (update is ToolCallPatchUpdate &&
        (_suppressedPlanToolIds.contains(update.toolCallId) ||
            update.toolCallId.startsWith('plan-review:'))) {
      return;
    } else if (update is ToolCallPatchUpdate &&
        _suppressedQuestionToolIds.contains(update.toolCallId) &&
        !update.hasRawInput) {
      return;
    }

    final effectiveUpdate = update is ConfigOptionUpdate
        ? ConfigOptionUpdate(
            configOptions: AgentAdapterFactory.forProfile(
              _profile,
            ).normalizeConfigOptions(update.configOptions),
          )
        : update;

    // Leading+trailing 16ms frame-rate coalescing for high-frequency token
    // chunks: the first chunk applies immediately (0 ms TTFT), while rapid
    // subsequent chunks within 16ms merge in a StringBuffer to cap rebuilds
    // and list copies to <= 60 fps.
    if (effectiveUpdate is AgentMessageChunkUpdate &&
        effectiveUpdate.content is TextContent) {
      final chunkText = (effectiveUpdate.content as TextContent).text;
      if (chunkText.isEmpty) return;
      if (_chunkFlushTimer != null) {
        if (_pendingChunkBuf.isNotEmpty &&
            (_pendingChunkIsThought != false ||
                _pendingChunkMessageId != effectiveUpdate.messageId ||
                _pendingChunkPhase != effectiveUpdate.phase)) {
          flushPendingChunks();
        }
        _pendingChunkIsThought = false;
        _pendingChunkMessageId = effectiveUpdate.messageId;
        _pendingChunkPhase = effectiveUpdate.phase;
        _pendingChunkBuf.write(chunkText);
        if (_chunkFlushTimer == null) {
          _scheduleChunkCooldown();
        }
        return;
      }
      final reduced = SessionReducer.reduceUpdate(
        _state,
        effectiveUpdate,
        now: _clock(),
        nextEntryId: _nextEntryId,
      );
      _applyReduceResult(reduced);
      if (!_promptRpcInFlight) {
        _trackAutonomousTurnUpdate(effectiveUpdate);
      }
      _scheduleChunkCooldown();
      return;
    }

    if (effectiveUpdate is AgentThoughtChunkUpdate &&
        effectiveUpdate.content is TextContent) {
      final chunkText = (effectiveUpdate.content as TextContent).text;
      if (chunkText.isEmpty) return;
      if (_chunkFlushTimer != null) {
        if (_pendingChunkBuf.isNotEmpty && _pendingChunkIsThought != true) {
          flushPendingChunks();
        }
        _pendingChunkIsThought = true;
        _pendingChunkMessageId = null;
        _pendingChunkPhase = null;
        _pendingChunkBuf.write(chunkText);
        if (_chunkFlushTimer == null) {
          _scheduleChunkCooldown();
        }
        return;
      }
      final reduced = SessionReducer.reduceUpdate(
        _state,
        effectiveUpdate,
        now: _clock(),
        nextEntryId: _nextEntryId,
      );
      _applyReduceResult(reduced);
      if (!_promptRpcInFlight) {
        _trackAutonomousTurnUpdate(effectiveUpdate);
      }
      _scheduleChunkCooldown();
      return;
    }

    // Flush any pending text chunks before applying non-chunk updates so
    // chronological ordering (text -> tool call -> usage -> completion) is exact.
    if (_pendingChunkBuf.isNotEmpty) {
      flushPendingChunks();
    }

    final reduced = SessionReducer.reduceUpdate(
      _state,
      effectiveUpdate,
      now: _clock(),
      nextEntryId: _nextEntryId,
    );
    _applyReduceResult(reduced);

    if (update is AvailableCommandsUpdate) {
      onLiveCapabilities?.call(
        agentId: _profile.id,
        commands: _state.availableCommands,
      );
    } else if (update is ConfigOptionUpdate) {
      onLiveCapabilities?.call(
        agentId: _profile.id,
        configOptions: _state.configOptions,
      );
    }
    if (update is TurnCompletedUpdate) {
      _persistNow();
    } else if (update is PlanUpdate ||
        update is SessionInfoUpdate ||
        update is ToolCallPatchUpdate ||
        update is GoalUpdate) {
      _schedulePersist();
    }
    if (!_promptRpcInFlight) {
      _trackAutonomousTurnUpdate(update);
    }
    if ((update is ToolCallPatchUpdate &&
            update.status == ToolCallStatus.completed) ||
        (update is ToolCallStartUpdate &&
            update.status == ToolCallStatus.completed)) {
      final tcId = update is ToolCallPatchUpdate
          ? update.toolCallId
          : (update as ToolCallStartUpdate).toolCallId;
      ToolCallEntry? matchedTool;
      for (var i = _state.entries.length - 1; i >= 0; i--) {
        final entry = _state.entries[i];
        if (entry is ToolCallEntry && entry.toolCallId == tcId) {
          matchedTool = entry;
          break;
        }
      }
      if (matchedTool != null &&
          (matchedTool.isEditKind || matchedTool.isExecuteKind)) {
        unawaited(refreshTouchedFileStatuses());
      }
    }
  }

  /// Sends a user prompt (plus optional image/`@` file/folder attachments),
  /// connecting or resuming first if necessary.
  ///
  /// Automatically applies cross-provider workflow bridges:
  /// - `/plan <task>`: toggles Codex `collaboration_mode=plan` first (avoiding
  ///   Codex's no-arg `/plan` error) or Antigravity `mode=plan`, then sends `<task>`.
  /// - `/goal <task>`: activates live goal tracking across Antigravity, Codex,
  ///   and Grok.
  /// - Skills Hub `/<slug>`: Tier-1 native pass-through or Tier-3 embedded
  ///   `SKILL.md` compatibility injection via [skillsRegistry].
  Future<void> sendPrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    String? systemPrefix,
    SkillsRegistry? skillsRegistry,
    bool isSteered = false,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String> delegationChain = const [],
    String? senderDeviceName,
  }) async {
    final effectiveSkills = skillsRegistry ?? defaultSkillsRegistry;
    final trimmed = text.trim();
    if ((trimmed.isEmpty && attachments.isEmpty) || _disposed) return;

    final remote = _remoteDelegate;
    if (remote != null) {
      final wirePrompt = AgentAdapter.formatRemoteContextAttachments(
        trimmed,
        attachments,
        targetNodeId: remote.nodeId,
        localNodeId: remote.getLocalNodeId?.call(),
        localDeviceName: remote.getLocalDeviceName?.call(),
      );
      if (wirePrompt.trim().isEmpty) return;
      await remote.onSendPrompt(
        wirePrompt,
        dispatchMode: isSteered ? 'steer' : 'normal',
      );
      return;
    }

    ensureEntriesLoaded();

    if (!_state.isConnected ||
        _connection == null ||
        !_connection!.isConnected) {
      await connect();
    } else {
      await _syncMcpServersBeforeNextTurnIfNeeded();
      await _flushPendingTurnConfigChanges();
    }
    final conn = _connection;
    final acpSessionId = _state.acpSessionId;
    if (conn == null || acpSessionId == null || _disposed) return;

    var displayText = trimmed.isNotEmpty
        ? trimmed
        : 'Inspect attached context (${attachments.length})';
    var wireText = trimmed;
    var effectiveSystemPrefix = systemPrefix;
    String? invokedSkillLabel;
    String? compatNotice;
    GoalSnapshot? optimisticGoal;
    var restoreCollabPlanAfterTurn = false;
    String? restoreModeAfterTurn;

    final parsedSlash = SlashCommandCatalog.parseLeadingSlash(trimmed);
    if (parsedSlash != null) {
      final cmdName = parsedSlash.command.toLowerCase();
      final args = parsedSlash.args;

      // 1. Cross-provider `/plan [<task>]` bridge
      if (cmdName == 'plan') {
        final hasCollabPlan = _state.collaborationModeConfigOption != null;
        final modeOpt = _state.modeConfigOption;
        String? planModeValue;
        String? nonPlanFallbackMode;
        if (modeOpt != null) {
          for (final choice in modeOpt.options) {
            final lower = choice.value.toLowerCase();
            if (planModeValue == null && lower.contains('plan')) {
              planModeValue = choice.value;
            }
            if (lower == 'default') {
              nonPlanFallbackMode = choice.value;
            }
          }
          nonPlanFallbackMode ??= modeOpt.options
              .where((c) => !c.value.toLowerCase().contains('plan'))
              .firstOrNull
              ?.value;
        }
        if (args.isEmpty) {
          if (hasCollabPlan) {
            // Bare `/plan` on Codex toggles Plan collaboration mode ON/OFF.
            await setCollaborationPlanMode(!_state.isCollaborationPlanEnabled);
            return;
          }
          if (planModeValue != null) {
            final currentMode = (_state.currentModeId ?? '').toLowerCase();
            final isCurrentlyPlan =
                currentMode == planModeValue.toLowerCase() ||
                currentMode.contains('plan');
            if (isCurrentlyPlan) {
              if (nonPlanFallbackMode != null) {
                await selectMode(nonPlanFallbackMode);
              }
            } else {
              await selectMode(planModeValue);
            }
            return;
          }
          // Providers without a native plan mode (e.g. Grok/custom): no-op
          // instead of sending literal `"/plan"` over the wire.
          return;
        }

        if (hasCollabPlan) {
          final wasInPlan = _state.isCollaborationPlanEnabled;
          if (!wasInPlan) {
            await setCollaborationPlanMode(true);
            restoreCollabPlanAfterTurn = true;
          }
          // Codex rejects `/plan <args>`; send the task directly in Plan mode!
          wireText = args;
        } else if (planModeValue != null) {
          final previousModeId = _state.currentModeId;
          final wasInPlan =
              previousModeId != null &&
              (previousModeId.toLowerCase() == planModeValue.toLowerCase() ||
                  previousModeId.toLowerCase().contains('plan'));
          if (!wasInPlan) {
            await selectMode(planModeValue);
            restoreModeAfterTurn =
                (previousModeId != null && previousModeId.isNotEmpty)
                ? previousModeId
                : nonPlanFallbackMode;
          }
          final nativelyAdvertisesPlan = _state.availableCommands.any(
            (c) => c.name.toLowerCase() == 'plan',
          );
          wireText = nativelyAdvertisesPlan ? '/plan $args' : args;
        } else {
          effectiveSystemPrefix = [
            if (effectiveSystemPrefix != null &&
                effectiveSystemPrefix.trim().isNotEmpty)
              effectiveSystemPrefix.trim(),
            'Plan mode: draft a clear step-by-step plan and ask for confirmation before modifying files.',
          ].join('\n\n');
          wireText = args;
        }
      }
      // 2. Cross-provider `/goal` lifecycle tracking
      else if (cmdName == 'goal') {
        final sub = args.toLowerCase();
        if (sub == 'clear' || sub == 'cancel' || sub == 'stop') {
          _applyReduceResult(SessionReducer.setActiveGoal(_state, null));
        } else if (sub == 'pause') {
          optimisticGoal =
              (_state.activeGoal ?? const GoalSnapshot(status: GoalStatus.paused))
                  .copyWith(status: GoalStatus.paused);
        } else if (sub == 'resume') {
          optimisticGoal =
              (_state.activeGoal ?? const GoalSnapshot(status: GoalStatus.active))
                  .copyWith(status: GoalStatus.active);
        } else if (args.isNotEmpty) {
          optimisticGoal = GoalSnapshot(
            status: GoalStatus.active,
            objective: args,
          );
        }
      }
      // 3. Centralized Cross-Provider Skills Hub (Tier 1 native vs Tier 3 compat)
      else {
        final skill = effectiveSkills?.bySlug(parsedSlash.command);
        if (skill != null) {
          final plan = SkillCompatibilityBridge.buildInvocation(
            skill: skill,
            userArgs: args,
            providerKind: _profile.providerKind,
            advertisedCommands: _state.availableCommands,
          );
          wireText = plan.wirePrompt;
          displayText = plan.displayPrompt;
          invokedSkillLabel = skill.slug;
          compatNotice = plan.compatNotice;
        } else {
          final nativeCmd = SkillCompatibilityBridge.findNativeCommandName(
            parsedSlash.command,
            _state.availableCommands,
          );
          if (nativeCmd != null &&
              nativeCmd.toLowerCase() != parsedSlash.command.toLowerCase()) {
            wireText = args.isEmpty ? '/$nativeCmd' : '/$nativeCmd $args';
          }
        }
      }
    }

    final attSummaries = attachments
        .map(PromptAttachmentSummary.fromAttachment)
        .toList(growable: false);

    _cancelAutonomousTurnTimer();
    final turnStartedAt = _clock();
    final myGeneration = ++_turnGeneration;
    _activeTurnStartedAt = turnStartedAt;
    _promptRpcInFlight = true;
    final normalizedDelegationChain = List<String>.unmodifiable(
      delegationChain.map((s) => s.trim()).where((s) => s.isNotEmpty),
    );
    _activeDelegationChain = normalizedDelegationChain;
    final trimmedSourceId = sourceSessionId?.trim();
    final effectiveSourceId =
        (trimmedSourceId != null && trimmedSourceId.isNotEmpty)
        ? trimmedSourceId
        : null;
    final trimmedSourceTitle = sourceSessionTitle?.trim();
    final effectiveSourceTitle =
        (trimmedSourceTitle != null && trimmedSourceTitle.isNotEmpty)
        ? trimmedSourceTitle
        : null;
    final effectiveDelegationDepth = normalizedDelegationChain.isNotEmpty
        ? normalizedDelegationChain.length
        : (effectiveSourceId != null || effectiveSourceTitle != null
              ? 1
              : null);
    final turnCompleter = Completer<void>();
    _activeTurnSettled = turnCompleter;
    var cleanEndTurn = false;
    _applyReduceResult(
      SessionReducer.startPrompt(
        _state,
        text: displayText,
        entryId: _nextEntryId(),
        now: turnStartedAt,
        attachments: attSummaries,
        invokedSkillLabel: invokedSkillLabel,
        compatNotice: compatNotice,
        activeGoal: optimisticGoal,
        isSteered: isSteered,
        sourceSessionId: effectiveSourceId,
        sourceSessionTitle: effectiveSourceTitle,
        delegationDepth: effectiveDelegationDepth,
        senderDeviceName: senderDeviceName?.trim().isNotEmpty == true
            ? senderDeviceName!.trim()
            : null,
      ),
    );
    _persistNow();

    final handoff = _pendingHandoffContext;
    _pendingHandoffContext = null;

    final pendingShells = List<LocalShellEntry>.of(_pendingShellContextEntries);
    _pendingShellContextEntries.clear();
    if (pendingShells.isNotEmpty) {
      final deliveredIds = pendingShells.map((e) => e.id).toSet();
      _state = _state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(
          _state.entries.map(
            (e) => e is LocalShellEntry && deliveredIds.contains(e.id)
                ? e.copyWith(contextDelivered: true)
                : e,
          ),
        ),
      );
      notifyListeners();
      _persistNow();
    }

    final promptBody = StringBuffer();
    if (effectiveSourceId != null || effectiveSourceTitle != null) {
      final attrParts = <String>[
        if (effectiveSourceId != null)
          'from_session_id="${effectiveSourceId.replaceAll('"', "'")}"',
        if (effectiveSourceTitle != null)
          'from_session_title="${effectiveSourceTitle.replaceAll('"', "'")}"',
        if (effectiveDelegationDepth != null)
          'depth="$effectiveDelegationDepth"',
      ].join(' ');
      promptBody.writeln(
        '<polyglot_cross_session_message $attrParts>\n'
        'This message was dispatched from another Polyglot session. '
        'You can inspect the originating session with `polyglot_read_session` if needed.\n'
        '</polyglot_cross_session_message>',
      );
      promptBody.writeln();
    }
    if (effectiveSystemPrefix != null &&
        effectiveSystemPrefix.trim().isNotEmpty) {
      promptBody.writeln(effectiveSystemPrefix.trim());
      promptBody.writeln();
    }
    if (handoff != null && handoff.isNotEmpty) {
      promptBody.writeln(
        '<polyglot_handoff_context>\n$handoff\n</polyglot_handoff_context>',
      );
      promptBody.writeln();
    }
    if (pendingShells.isNotEmpty) {
      promptBody.writeln('<polyglot_local_shell_context>');
      for (final sh in pendingShells) {
        promptBody.writeln(sh.formatForAgentContext());
      }
      promptBody.writeln('</polyglot_local_shell_context>');
      promptBody.writeln();
    }
    promptBody.write(wireText);

    try {
      final adapter = AgentAdapterFactory.forProfile(_profile);
      final blocks = await adapter.buildPromptBlocks(
        text: promptBody.toString().trim(),
        attachments: attachments,
        capabilities: conn.capabilities.promptCapabilities,
      );
      final result = await conn.client.prompt(
        sessionId: acpSessionId,
        prompt: blocks,
      );
      if (_disposed || myGeneration != _turnGeneration) {
        return;
      }
      flushPendingChunks();
      final finishedAt = _clock();
      final startedAt = _activeTurnStartedAt;
      _activeTurnStartedAt = null;
      final turnDurationMs = startedAt != null
          ? finishedAt.difference(startedAt).inMilliseconds
          : null;
      cleanEndTurn = result.stopReason == StopReason.endTurn;
      _applyReduceResult(
        SessionReducer.finishPrompt(
          _state,
          result: result,
          now: finishedAt,
          turnDurationMs: turnDurationMs,
          preserveQueueOnCancel: _isInterruptingForInstantSend,
        ),
      );
      _consecutiveAutoReconnects = 0;
      _persistNow();
      unawaited(refreshTouchedFileStatuses());
    } catch (error) {
      if (_disposed || myGeneration != _turnGeneration) return;
      _activeTurnStartedAt = null;
      // Preserve unsent handoff & shell context if the turn failed before completion.
      if (handoff != null && handoff.isNotEmpty && _pendingHandoffContext == null) {
        _pendingHandoffContext = handoff;
      }
      if (pendingShells.isNotEmpty) {
        _pendingShellContextEntries.insertAll(0, pendingShells);
        final restoredIds = pendingShells.map((e) => e.id).toSet();
        _state = _state.copyWith(
          entries: List<TranscriptEntry>.unmodifiable(
            _state.entries.map(
              (e) => e is LocalShellEntry && restoredIds.contains(e.id)
                  ? e.copyWith(contextDelivered: false)
                  : e,
            ),
          ),
        );
      }
      // If unexpected-exit crash recovery is already running or replaced the
      // dead connection, don't overwrite the recovery state with a stale error.
      if (_handlingUnexpectedExit || _connection != conn) return;
      final classified = AgentConnection.classifyError(error, _profile);
      _applyReduceResult(
        SessionReducer.fail(_state, error: classified, now: _clock()),
        errorDetail: classified.message,
      );
      _persistNow();
    } finally {
      if (myGeneration == _turnGeneration) {
        _promptRpcInFlight = false;
        _activeTurnStartedAt = null;
        _activeDelegationChain = const <String>[];
      }
      if (identical(_activeTurnSettled, turnCompleter)) {
        _completeActiveTurnSettled();
      } else if (!turnCompleter.isCompleted) {
        turnCompleter.complete();
      }
      if (!_disposed && myGeneration == _turnGeneration) {
        if (restoreCollabPlanAfterTurn) {
          await setCollaborationPlanMode(false);
        } else if (restoreModeAfterTurn != null) {
          await selectMode(restoreModeAfterTurn);
        }
        await _flushPendingTurnConfigChanges();
        if (cleanEndTurn && !_isInterruptingForInstantSend) {
          _scheduleAutoDrainIfReady(skillsRegistry: effectiveSkills);
        }
      }
    }
  }

  /// Appends a prompt into this session's non-blocking FIFO queue while the
  /// agent is busy. If the session is already idle and unblocked, auto-drains
  /// cleanly instead of stranding the prompt.
  QueuedPromptItem? enqueuePrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    String? workflowModeName,
    SkillsRegistry? skillsRegistry,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String> delegationChain = const [],
  }) {
    if (_disposed) return null;
    final trimmed = text.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return null;

    final remote = _remoteDelegate;
    if (remote != null) {
      if (trimmed.isNotEmpty) {
        unawaited(remote.onSendPrompt(trimmed, dispatchMode: 'queue'));
      }
      return null;
    }

    final item = QueuedPromptItem(
      id: _nextQueueId(),
      text: trimmed,
      attachments: List<ComposerAttachment>.unmodifiable(attachments),
      workflowModeName: workflowModeName?.trim().isNotEmpty == true
          ? workflowModeName!.trim()
          : null,
      createdAt: _clock(),
      sourceSessionId: sourceSessionId?.trim().isNotEmpty == true
          ? sourceSessionId!.trim()
          : null,
      sourceSessionTitle: sourceSessionTitle?.trim().isNotEmpty == true
          ? sourceSessionTitle!.trim()
          : null,
      delegationChain: List<String>.unmodifiable(
        delegationChain.map((s) => s.trim()).where((s) => s.isNotEmpty),
      ),
    );
    _updateState(
      SessionReducer.enqueuePrompt(_state, item),
      persist: shouldPersistQueue?.call() ?? false,
    );
    if (!_state.isBusy &&
        !_state.isQueuePaused &&
        _state.pendingPermission == null &&
        _state.pendingQuestion == null &&
        _state.error == null) {
      _scheduleAutoDrainIfReady(
        skillsRegistry: skillsRegistry ?? defaultSkillsRegistry,
      );
    }
    return item;
  }

  /// Updates an existing queued prompt in place.
  void updateQueuedPrompt(
    String id, {
    required String text,
    List<ComposerAttachment>? attachments,
    String? workflowModeName,
    bool clearWorkflowMode = false,
  }) {
    if (_disposed) return;
    final next = SessionReducer.updateQueuedPrompt(
      _state,
      id: id,
      text: text.trim(),
      attachments: attachments,
      workflowModeName: workflowModeName,
      clearWorkflowMode: clearWorkflowMode,
    );
    if (!identical(next, _state)) {
      _updateState(next, persist: shouldPersistQueue?.call() ?? false);
    }
  }

  /// Removes a single queued prompt by [id].
  void removeQueuedPrompt(String id) {
    if (_disposed) return;
    final next = SessionReducer.removeQueuedPrompt(_state, id);
    if (!identical(next, _state)) {
      _updateState(next, persist: shouldPersistQueue?.call() ?? false);
    }
  }

  /// Reorders a queued prompt from [oldIndex] to [newIndex].
  void reorderQueuedPrompt(int oldIndex, int newIndex) {
    if (_disposed) return;
    final next = SessionReducer.reorderQueuedPrompt(
      _state,
      oldIndex: oldIndex,
      newIndex: newIndex,
    );
    if (!identical(next, _state)) {
      _updateState(next, persist: shouldPersistQueue?.call() ?? false);
    }
  }

  /// Clears all queued prompts for this session.
  void clearQueuedPrompts() {
    if (_disposed) return;
    final next = SessionReducer.clearQueuedPrompts(_state);
    if (!identical(next, _state)) {
      _updateState(next, persist: shouldPersistQueue?.call() ?? false);
    }
  }

  /// Manually pauses auto-draining of queued prompts.
  void pauseQueue([PromptQueuePauseReason reason = PromptQueuePauseReason.manual]) {
    if (_disposed || _state.queuedPrompts.isEmpty) return;
    final next = SessionReducer.pauseQueue(_state, reason);
    if (!identical(next, _state)) {
      _updateState(next, persist: false);
    }
  }

  /// Resumes a paused prompt queue and drains the head item immediately if the
  /// session is idle and free of pending approvals/questions.
  Future<void> resumeQueue({SkillsRegistry? skillsRegistry}) async {
    if (_disposed) return;
    final next = SessionReducer.resumeQueue(_state);
    if (!identical(next, _state)) {
      _updateState(next, persist: false);
    }
    if (!_state.isBusy &&
        _state.pendingPermission == null &&
        _state.pendingQuestion == null &&
        _state.queuedPrompts.isNotEmpty) {
      await _drainHeadNow(
        skillsRegistry: skillsRegistry ?? defaultSkillsRegistry,
      );
    }
  }

  /// Promotes a queued prompt out of the queue and dispatches it immediately
  /// (using [instantSendPrompt] if busy or [sendPrompt] if idle).
  Future<void> promoteQueuedPromptToSendNow(
    String id, {
    SkillsRegistry? skillsRegistry,
  }) async {
    if (_disposed) return;
    QueuedPromptItem? target;
    for (final q in _state.queuedPrompts) {
      if (q.id == id) {
        target = q;
        break;
      }
    }
    if (target == null) return;
    removeQueuedPrompt(id);
    await instantSendPrompt(
      target.effectiveWireText,
      attachments: target.attachments,
      skillsRegistry: skillsRegistry ?? defaultSkillsRegistry,
    );
  }

  /// Runs a local shell command directly from the composer (`!cmd` or `!!cmd`)
  /// without triggering an immediate ACP agent turn.
  ///
  /// When [sharedWithAgent] is `true` (`!cmd`), the command and its output are
  /// buffered into [_pendingShellContextEntries] and automatically injected
  /// into the very next outgoing prompt. When `false` (`!!cmd`), execution is
  /// strictly local/private and never enters agent context.
  Future<LocalShellEntry?> runLocalShellCommand(
    String rawCommand, {
    required bool sharedWithAgent,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final command = rawCommand.trim();
    if (command.isEmpty || _disposed) return null;
    final remote = _remoteDelegate;
    if (remote != null) {
      await remote.onRunShellCommand?.call(
        command,
        sharedWithAgent: sharedWithAgent,
      );
      return null;
    }

    ensureEntriesLoaded();
    final startedAt = _clock();
    final rawWorkspace = _state.workspacePath.trim();
    final cwd =
        (rawWorkspace.isNotEmpty && Directory(rawWorkspace).existsSync())
        ? rawWorkspace
        : (Platform.environment['HOME'] ??
              Platform.environment['USERPROFILE'] ??
              Directory.current.path);

    final entryId = _nextEntryId();
    final runningEntry = LocalShellEntry(
      id: entryId,
      timestamp: startedAt,
      command: command,
      workingDirectory: cwd,
      isRunning: true,
      sharedWithAgent: sharedWithAgent,
    );

    final nextTitle =
        (_state.title == null || _state.title!.trim().isEmpty)
        ? (command.length > 48 ? '${command.substring(0, 48)}…' : command)
        : null;
    _state = _state.copyWith(
      title: nextTitle,
      entries: List<TranscriptEntry>.unmodifiable([
        ..._state.entries,
        runningEntry,
      ]),
      updatedAt: startedAt,
    );
    notifyListeners();
    _persistNow();

    final String executable;
    final List<String> args;
    if (Platform.isWindows) {
      executable = Platform.environment['COMSPEC'] ?? 'cmd.exe';
      args = <String>['/c', command];
    } else {
      final envShell =
          (DesktopShellEnvironment.loadedShellEnv?['SHELL'] ??
                  Platform.environment['SHELL'])
              ?.trim();
      executable = (envShell != null && envShell.isNotEmpty)
          ? envShell
          : '/bin/sh';
      final isZsh = p.basename(executable).toLowerCase() == 'zsh';
      var useRc = false;
      if (isZsh && shellAssistant != null) {
        await shellAssistant!.ensureReady().timeout(
          const Duration(seconds: 4),
          onTimeout: () {},
        );
        useRc = shellAssistant!.needsRcForCommand(command);
      }
      final effectiveCommand = useRc
          ? ShellAssistantService.buildZshRcCommand(command)
          : command;
      args = <String>['-c', effectiveCommand];
    }

    const nonInteractiveEnv = <String, String>{
      'PAGER': 'cat',
      'GIT_PAGER': 'cat',
      'GIT_TERMINAL_PROMPT': '0',
      'DEBIAN_FRONTEND': 'noninteractive',
    };

    String out = '';
    String err = '';
    int exitCode = -1;
    var timedOut = false;

    try {
      final proc = await _processRunner.start(
        executable,
        args,
        workingDirectory: cwd,
        environment: nonInteractiveEnv,
      );
      _runningShellProcesses[entryId] = proc;
      // Close stdin immediately (EOF) so interactive REPLs / stdin readers
      // (`python3`, `node`, `cat`, `read`) exit cleanly instead of hanging.
      unawaited(proc.stdin.close().catchError((_) {}));

      final outDecoder = IncrementalProcessOutputDecoder();
      final errDecoder = IncrementalProcessOutputDecoder();
      Timer? streamFlushTimer;

      void flushLiveOutput() {
        streamFlushTimer?.cancel();
        streamFlushTimer = null;
        if (_disposed) return;
        _state = _state.copyWith(
          entries: List<TranscriptEntry>.unmodifiable(
            _state.entries.map(
              (e) => e is LocalShellEntry && e.id == entryId
                  ? e.copyWith(
                      stdout: outDecoder.snapshot(),
                      stderr: errDecoder.snapshot(),
                    )
                  : e,
            ),
          ),
        );
        notifyListeners();
      }

      void scheduleLiveFlush() {
        streamFlushTimer ??= Timer(
          const Duration(milliseconds: 50),
          flushLiveOutput,
        );
      }

      final outDone = Completer<void>();
      final errDone = Completer<void>();
      final outSub = proc.stdout.listen(
        (chunk) {
          outDecoder.add(chunk);
          scheduleLiveFlush();
        },
        onDone: () {
          if (!outDone.isCompleted) outDone.complete();
        },
        onError: (_) {
          if (!outDone.isCompleted) outDone.complete();
        },
      );
      final errSub = proc.stderr.listen(
        (chunk) {
          errDecoder.add(chunk);
          scheduleLiveFlush();
        },
        onDone: () {
          if (!errDone.isCompleted) errDone.complete();
        },
        onError: (_) {
          if (!errDone.isCompleted) errDone.complete();
        },
      );

      try {
        exitCode = await proc.exitCode.timeout(
          timeout,
          onTimeout: () {
            timedOut = true;
            proc.kill();
            return -1;
          },
        );
      } finally {
        streamFlushTimer?.cancel();
        _runningShellProcesses.remove(entryId);
      }

      final wasCancelled = _cancelledShellEntryIds.remove(entryId);
      if (wasCancelled || timedOut) {
        unawaited(outSub.cancel());
        unawaited(errSub.cancel());
      } else {
        await Future.wait(<Future<void>>[
          outDone.future.timeout(
            const Duration(milliseconds: 300),
            onTimeout: () {},
          ),
          errDone.future.timeout(
            const Duration(milliseconds: 300),
            onTimeout: () {},
          ),
        ]);
        await outSub.cancel();
        await errSub.cancel();
      }

      out = outDecoder.finish();
      err = errDecoder.finish();
      if (timedOut) {
        final note = '[Timed out after ${timeout.inSeconds}s]';
        err = err.trim().isEmpty ? note : '${err.trimRight()}\n$note';
      } else if (wasCancelled) {
        const note = '[Stopped by user]';
        err = err.trim().isEmpty ? note : '${err.trimRight()}\n$note';
      }
    } on UnimplementedError {
      // Fallback for test doubles that only implement ProcessRunner.run.
      try {
        final result = await _processRunner.run(
          executable,
          args,
          workingDirectory: cwd,
          environment: nonInteractiveEnv,
          timeout: timeout,
        );
        out = result.stdout;
        err = result.stderr;
        exitCode = result.exitCode;
      } catch (e) {
        err = e.toString();
        exitCode = -1;
      }
    } catch (e) {
      _runningShellProcesses.remove(entryId);
      _cancelledShellEntryIds.remove(entryId);
      err = e.toString();
      exitCode = -1;
    }

    if (_disposed) return null;
    final finishedAt = _clock();
    final elapsedMs = finishedAt.difference(startedAt).inMilliseconds;
    final completedEntry = runningEntry.copyWith(
      stdout: out,
      stderr: err,
      exitCode: exitCode,
      isRunning: false,
      durationMs: elapsedMs < 0 ? 0 : elapsedMs,
    );

    _state = _state.copyWith(
      entries: List<TranscriptEntry>.unmodifiable(
        _state.entries.map((e) => e.id == entryId ? completedEntry : e),
      ),
      updatedAt: finishedAt,
    );
    if (sharedWithAgent) {
      _pendingShellContextEntries.add(completedEntry);
    }
    notifyListeners();
    _persistNow();
    return completedEntry;
  }

  /// Dispatches a prompt immediately even while a turn is running:
  /// 1. If the connected provider advertises native mid-turn steer RPC
  ///    (`AgentAdapter.supportsNativeSteer`), calls `tryNativeSteer` directly.
  /// 2. Otherwise performs the universal ACP **Cancel-and-Send** fallback:
  ///    `session/cancel` -> await active turn settle (with [cancelSettleTimeout]
  ///    guard) -> immediate `session/prompt`, preserving partial transcript and
  ///    completed tool calls in context.
  Future<void> instantSendPrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    SkillsRegistry? skillsRegistry,
    Duration cancelSettleTimeout = const Duration(seconds: 4),
    String? senderDeviceName,
  }) async {
    final trimmed = text.trim();
    if ((trimmed.isEmpty && attachments.isEmpty) || _disposed) return;
    final remote = _remoteDelegate;
    if (remote != null) {
      if (trimmed.isEmpty) return;
      await remote.onSendPrompt(trimmed, dispatchMode: 'steer');
      return;
    }
    final effectiveSkills = skillsRegistry ?? defaultSkillsRegistry;

    if (!_state.isBusy) {
      await sendPrompt(
        trimmed,
        attachments: attachments,
        skillsRegistry: effectiveSkills,
        senderDeviceName: senderDeviceName,
      );
      return;
    }

    final conn = _connection;
    final acpSessionId = _state.acpSessionId;
    if (conn != null &&
        conn.isConnected &&
        acpSessionId != null &&
        _state.pendingPermission == null &&
        _state.pendingQuestion == null) {
      final adapter = AgentAdapterFactory.forProfile(_profile);
      if (adapter.supportsNativeSteer(conn.capabilities)) {
        try {
          final blocks = await adapter.buildPromptBlocks(
            text: trimmed,
            attachments: attachments,
            capabilities: conn.capabilities.promptCapabilities,
          );
          final accepted = await adapter.tryNativeSteer(
            client: conn.client,
            sessionId: acpSessionId,
            blocks: blocks,
            capabilities: conn.capabilities,
          );
          if (_disposed) return;
          if (accepted) {
            final attSummaries = attachments
                .map(PromptAttachmentSummary.fromAttachment)
                .toList(growable: false);
            _applyReduceResult(
              SessionReducer.appendSteeredPrompt(
                _state,
                text: trimmed.isNotEmpty
                    ? trimmed
                    : 'Inspect attached context (${attachments.length})',
                entryId: _nextEntryId(),
                now: _clock(),
                attachments: attSummaries,
                senderDeviceName: senderDeviceName?.trim().isNotEmpty == true
                    ? senderDeviceName!.trim()
                    : null,
              ),
            );
            _persistNow();
            return;
          }
        } catch (error) {
          debugPrint(
            'Native mid-turn steer failed; falling back to cancel-and-send: $error',
          );
        }
      }
    }

    // Universal ACP Cancel-and-Send fallback.
    _isInterruptingForInstantSend = true;
    try {
      final settleFuture = _activeTurnSettled?.future;
      cancelTurn();
      if (settleFuture != null) {
        await settleFuture.timeout(cancelSettleTimeout, onTimeout: () {});
      }
      if (_disposed) return;
      if (_state.isBusy) {
        // Bounded timeout elapsed without server resolving `session/prompt`;
        // advance generation so any late reply from the abandoned turn is
        // ignored cleanly, and finalize local streaming tail before dispatch.
        _turnGeneration++;
        _promptRpcInFlight = false;
        _activeTurnStartedAt = null;
        _applyReduceResult(
          SessionReducer.finishAutonomousTurn(
            _state,
            now: _clock(),
            stopReason: StopReason.cancelled,
            preserveQueueOnCancel: true,
          ),
        );
        _persistNow();
      }
    } finally {
      _isInterruptingForInstantSend = false;
    }

    if (_disposed) return;
    await sendPrompt(
      trimmed,
      attachments: attachments,
      skillsRegistry: effectiveSkills,
      isSteered: true,
    );
  }

  void _scheduleAutoDrainIfReady({SkillsRegistry? skillsRegistry}) {
    if (!_canAutoDrainNow()) return;
    scheduleMicrotask(() {
      if (!_canAutoDrainNow()) return;
      unawaited(
        _drainHeadNow(
          skillsRegistry: skillsRegistry ?? defaultSkillsRegistry,
        ),
      );
    });
  }

  bool _canAutoDrainNow() =>
      !_disposed &&
      !_promptRpcInFlight &&
      !_isInterruptingForInstantSend &&
      !_state.isBusy &&
      !_state.isQueuePaused &&
      _state.pendingPermission == null &&
      _state.pendingQuestion == null &&
      _state.error == null &&
      _state.queuedPrompts.isNotEmpty;

  Future<void> _drainHeadNow({SkillsRegistry? skillsRegistry}) async {
    if (_disposed ||
        _promptRpcInFlight ||
        _state.isBusy ||
        _state.isQueuePaused ||
        _state.pendingPermission != null ||
        _state.pendingQuestion != null ||
        _state.queuedPrompts.isEmpty) {
      return;
    }
    final popped = SessionReducer.popNextQueuedPrompt(_state);
    final next = popped.next;
    if (next == null) return;
    _updateState(
      popped.state,
      persist: shouldPersistQueue?.call() ?? false,
    );
    await sendPrompt(
      next.effectiveWireText,
      attachments: next.attachments,
      skillsRegistry: skillsRegistry ?? defaultSkillsRegistry,
      sourceSessionId: next.sourceSessionId,
      sourceSessionTitle: next.sourceSessionTitle,
      delegationChain: next.delegationChain,
    );
  }

  /// Sends a live autonomous goal control command (`pause`, `resume`, `clear`,
  /// `set`) via AIR `_session/goal` RPC when supported, falling back cleanly to
  /// `/goal <action>` slash dispatch or local state update.
  Future<void> controlGoal(
    String action, {
    String? objective,
    int? tokenBudget,
  }) async {
    if (_disposed) return;
    final norm = action.trim().toLowerCase();
    final conn = _connection;
    final acpSessionId = _state.acpSessionId;

    if (conn != null && acpSessionId != null && _state.isConnected) {
      try {
        final res = await conn.client.controlGoal(
          sessionId: acpSessionId,
          action: norm,
          objective: objective,
          tokenBudget: tokenBudget,
        );
        if (_disposed) return;
        if (res.accepted) {
          if (res.snapshot != null) {
            _applyReduceResult(
              SessionReducer.setActiveGoal(_state, res.snapshot),
            );
          } else if (norm == 'clear' || norm == 'cancel' || norm == 'stop') {
            _applyReduceResult(SessionReducer.setActiveGoal(_state, null));
          } else if (norm == 'pause') {
            _applyReduceResult(
              SessionReducer.setActiveGoal(
                _state,
                (_state.activeGoal ??
                        const GoalSnapshot(status: GoalStatus.paused))
                    .copyWith(status: GoalStatus.paused),
              ),
            );
          } else if (norm == 'resume') {
            _applyReduceResult(
              SessionReducer.setActiveGoal(
                _state,
                (_state.activeGoal ??
                        const GoalSnapshot(status: GoalStatus.active))
                    .copyWith(status: GoalStatus.active),
              ),
            );
          } else if (norm == 'set' &&
              objective != null &&
              objective.trim().isNotEmpty) {
            _applyReduceResult(
              SessionReducer.setActiveGoal(
                _state,
                GoalSnapshot(
                  status: GoalStatus.active,
                  objective: objective.trim(),
                  tokenBudget: tokenBudget,
                ),
              ),
            );
          }
          _persistNow();
          return;
        }
      } catch (_) {
        // Provider does not expose AIR `_session/goal`; fall back gracefully.
      }
    }

    if (norm == 'clear') {
      final wasBusy = _state.isBusy;
      if (wasBusy) {
        cancelTurn();
      }
      _applyReduceResult(SessionReducer.setActiveGoal(_state, null));
      _persistNow();
      if (!wasBusy &&
          _state.availableCommands.any(
            (c) => c.name.toLowerCase() == 'goal',
          ) &&
          _profile.providerKind != AgentProviderKind.antigravity) {
        unawaited(sendPrompt('/goal clear'));
      }
      return;
    }

    if (norm == 'pause') {
      final wasBusy = _state.isBusy;
      if (wasBusy) {
        cancelTurn();
      }
      _applyReduceResult(
        SessionReducer.setActiveGoal(
          _state,
          (_state.activeGoal ?? const GoalSnapshot(status: GoalStatus.paused))
              .copyWith(status: GoalStatus.paused),
        ),
      );
      _persistNow();
      if (!wasBusy &&
          _profile.providerKind != AgentProviderKind.antigravity) {
        unawaited(sendPrompt('/goal pause'));
      }
      return;
    }

    if (norm == 'resume') {
      _applyReduceResult(
        SessionReducer.setActiveGoal(
          _state,
          (_state.activeGoal ?? const GoalSnapshot(status: GoalStatus.active))
              .copyWith(status: GoalStatus.active),
        ),
      );
      _persistNow();
      if (!_state.isBusy) {
        final goalPrompt =
            _profile.providerKind == AgentProviderKind.antigravity
            ? '/goal Continue working on: ${_state.activeGoal?.objective ?? 'the active goal'}'
            : '/goal resume';
        unawaited(sendPrompt(goalPrompt));
      }
    }
  }

  /// Switches this conversation to another ACP provider mid-thread (in-thread
  /// cross-provider relay) while preserving transcript, diffs, and SQLite state.
  Future<void> switchProvider({
    required AgentProfile targetProfile,
    String? targetModelId,
    String? targetThoughtLevel,
    String? targetModeId,
    String? executableOverride,
    AgentCapabilityProfile? cachedCapabilities,
  }) async {
    if (_disposed || _state.isBusy) return;
    ensureEntriesLoaded();
    if (targetProfile.id == _profile.id) {
      if (targetModelId != null && targetModelId.isNotEmpty) {
        await selectModel(targetModelId);
      }
      return;
    }

    final pendingTail =
        _state.entries.isNotEmpty && _state.entries.last is ProviderHandoffEntry
        ? _state.entries.last as ProviderHandoffEntry
        : null;
    final revertingToOrigin =
        pendingTail != null && pendingTail.fromAgentId == targetProfile.id;

    // Look up whether [targetProfile] already has a native ACP session affinity
    // in this thread. If yes, we natively resume that session on next connect()
    // and only queue a DELTA handoff of turns/diffs created since its last turn.
    final targetAffinity = _state.providerSessions[targetProfile.id];
    final restoredAcpId = targetAffinity?.acpSessionId;

    String? handoff;
    if (_state.entries.isNotEmpty) {
      if (targetAffinity != null && targetAffinity.acpSessionId.isNotEmpty) {
        final effectiveEntryCount = pendingTail != null
            ? _state.entries.length - 1
            : _state.entries.length;
        if (!revertingToOrigin ||
            targetAffinity.syncedEntryCount < effectiveEntryCount) {
          final delta = _state.buildHandoffContext(
            fromEntryIndex: targetAffinity.syncedEntryCount,
            isDelta: true,
          );
          if (delta.isNotEmpty) {
            handoff = delta;
          }
        }
      } else if (!revertingToOrigin) {
        final full = _state.buildHandoffContext();
        if (full.isNotEmpty) {
          handoff = full;
        }
      }
    }

    // Tear down old agent connection cleanly (without marking controller disposed).
    if (_elicitationCompleter != null && !_elicitationCompleter!.isCompleted) {
      _elicitationCompleter!.complete(const ElicitationResponse.cancel());
      _elicitationCompleter = null;
    }
    await _updateSub?.cancel();
    _updateSub = null;
    await _elicitationCompleteSub?.cancel();
    _elicitationCompleteSub = null;
    await _unexpectedExitSub?.cancel();
    _unexpectedExitSub = null;
    _consecutiveAutoReconnects = 0;
    _attachedMcpSignature = null;
    _pendingModelIdForNextTurn = null;
    _pendingThoughtLevelForNextTurn = null;
    _pendingModeIdForNextTurn = null;
    final oldConn = _connection;
    _connection = null;
    if (oldConn != null) {
      await oldConn.disconnect();
    }

    _profile = targetProfile;
    _executableOverride = executableOverride;
    _preferredModelId = targetModelId;
    final desiredThought = targetThoughtLevel ?? _preferredThoughtLevel;
    final desiredMode = _state.bypassPermissions
        ? SessionSnapshot.bypassPermissionsModeId
        : (targetModeId ?? _preferredModeId);
    _preferredThoughtLevel = desiredThought;
    _preferredModeId = desiredMode;
    _pendingHandoffContext = handoff;

    // Pre-select desired model, reasoning scale, and approval mode in cached
    // configOptions for instant UI display.
    final baseOptions = cachedCapabilities != null
        ? cachedCapabilities.configOptionsForModel(targetModelId)
        : const <ConfigOption>[];
    var cachedOptions = baseOptions;
    String? resolvedModelLabel;
    if (cachedOptions.isNotEmpty) {
      resolvedModelLabel = AgentAdapter.findOptionForSlot(
        cachedOptions,
        AgentConfigSlot.model,
      )?.currentLabel;
      final boundThought = AgentAdapter.findOptionForSlot(
        cachedOptions,
        AgentConfigSlot.thoughtLevel,
      );
      if (boundThought != null) {
        final resolvedThought = AgentAdapter.resolvePreferredThoughtLevel(
          boundThought,
          desiredThought,
        );
        if (resolvedThought != null) {
          cachedOptions = cachedOptions
              .map(
                (opt) => opt.id == boundThought.id
                    ? opt.copyWith(currentValue: resolvedThought)
                    : opt,
              )
              .toList(growable: false);
        }
      }
      final boundMode = AgentAdapter.findOptionForSlot(
        cachedOptions,
        AgentConfigSlot.mode,
      );
      if (boundMode != null &&
          desiredMode != null &&
          desiredMode != SessionSnapshot.bypassPermissionsModeId) {
        final resolvedMode = AgentAdapter.resolvePreferredModeId(
          boundMode,
          desiredMode,
        );
        if (resolvedMode != null) {
          cachedOptions = cachedOptions
              .map(
                (opt) => opt.id == boundMode.id
                    ? opt.copyWith(currentValue: resolvedMode)
                    : opt,
              )
              .toList(growable: false);
        }
      }
    }

    _applyReduceResult(
      SessionReducer.applyProviderSwitch(
        _state,
        toAgentId: targetProfile.id,
        toAgentName: targetProfile.name,
        toModelLabel: resolvedModelLabel,
        entryId: _nextEntryId(),
        now: _clock(),
        cachedConfigOptions: cachedOptions,
        cachedCommands: cachedCapabilities?.commands ?? const [],
        tierLabel: cachedCapabilities?.tierLabel,
        restoredAcpSessionId: restoredAcpId,
      ),
    );
    _persistNow();
  }

  void _cancelAutonomousTurnTimer() {
    _autonomousTurnSettleTimer?.cancel();
    _autonomousTurnSettleTimer = null;
    _autonomousTurnStartedAt = null;
  }

  void _trackAutonomousTurnUpdate(SessionUpdate update) {
    final isContentStream =
        update is AgentMessageChunkUpdate ||
        update is AgentThoughtChunkUpdate ||
        update is ToolCallStartUpdate;

    if (isContentStream) {
      _autonomousTurnStartedAt ??= _clock();
    }

    if (update is TurnCompletedUpdate) {
      if (_state.status == SessionStatus.running ||
          _hasOpenStreamingTail(_state.entries)) {
        _finalizeAutonomousTurn(
          stopReason: update.stopReason,
          usage: update.usage,
          durationMs: update.elapsedMs,
        );
      }
      return;
    }

    final goalStatus = _state.activeGoal?.status;
    final goalIsTerminalOrStopped =
        goalStatus == null || goalStatus != GoalStatus.active;
    final hasStreamingWork =
        _state.status == SessionStatus.running ||
        _hasOpenStreamingTail(_state.entries);

    if (update is SessionInfoUpdate && update.threadStatus != null) {
      if (update.threadStatus == 'active') {
        _autonomousTurnSettleTimer?.cancel();
        _autonomousTurnSettleTimer = null;
        _autonomousTurnStartedAt ??= _clock();
      } else if (update.threadStatus == 'idle') {
        if (_state.status == SessionStatus.running ||
            _hasOpenStreamingTail(_state.entries)) {
          _finalizeAutonomousTurn();
        }
      }
      return;
    }

    if (update is GoalUpdate ||
        (update is SessionInfoUpdate && update.hasGoalMeta)) {
      if (goalIsTerminalOrStopped && hasStreamingWork) {
        // Give providers like Codex a short window to stream the final
        // "Goal complete: ..." message right after `tools.update_goal`.
        _scheduleAutonomousTurnSettle(const Duration(milliseconds: 900));
      }
      return;
    }

    if (isContentStream && hasStreamingWork) {
      if (goalIsTerminalOrStopped ||
          (update is AgentMessageChunkUpdate &&
              update.phase == 'final_answer')) {
        _scheduleAutonomousTurnSettle(const Duration(milliseconds: 700));
      } else if (_autonomousTurnSettleTimer != null) {
        // Active goal is still streaming new chunks — cancel any pending settle.
        _autonomousTurnSettleTimer?.cancel();
        _autonomousTurnSettleTimer = null;
      }
      return;
    }

    if (update is UsageUpdate &&
        hasStreamingWork &&
        goalIsTerminalOrStopped) {
      _scheduleAutonomousTurnSettle(const Duration(milliseconds: 450));
    }
  }

  static bool _hasOpenStreamingTail(List<TranscriptEntry> entries) {
    if (entries.isEmpty) return false;
    final last = entries.last;
    return (last is AssistantMessageEntry && last.isStreaming) ||
        (last is ThoughtEntry && !last.isCompleted);
  }

  void _scheduleAutonomousTurnSettle(Duration delay) {
    _autonomousTurnSettleTimer?.cancel();
    _autonomousTurnSettleTimer = Timer(delay, () {
      if (_disposed || _promptRpcInFlight) return;
      _finalizeAutonomousTurn();
    });
  }

  void _finalizeAutonomousTurn({
    StopReason stopReason = StopReason.endTurn,
    TokenUsage? usage,
    int? durationMs,
  }) {
    flushPendingChunks();
    _autonomousTurnSettleTimer?.cancel();
    _autonomousTurnSettleTimer = null;
    final now = _clock();
    final startedAt = _autonomousTurnStartedAt;
    _autonomousTurnStartedAt = null;
    final computedDurationMs =
        durationMs ??
        (startedAt != null ? now.difference(startedAt).inMilliseconds : null);
    _applyReduceResult(
      SessionReducer.finishAutonomousTurn(
        _state,
        now: now,
        stopReason: stopReason,
        usage: usage,
        turnDurationMs: computedDurationMs,
        preserveQueueOnCancel: _isInterruptingForInstantSend,
      ),
    );
    _completeActiveTurnSettled();
    _persistNow();
    unawaited(refreshTouchedFileStatuses());
    if (stopReason == StopReason.endTurn && !_isInterruptingForInstantSend) {
      _scheduleAutoDrainIfReady();
    }
  }

  /// Cancels the currently running turn via `session/cancel`.
  void cancelTurn() {
    final remote = _remoteDelegate;
    if (remote != null) {
      remote.onCancelTurn();
      return;
    }
    _activeTurnStartedAt = null;
    final wasAutonomousRunning =
        !_promptRpcInFlight &&
        (_state.status == SessionStatus.running ||
            _hasOpenStreamingTail(_state.entries));
    _autonomousTurnSettleTimer?.cancel();
    _autonomousTurnSettleTimer = null;
    if (!_isInterruptingForInstantSend && _state.queuedPrompts.isNotEmpty) {
      final paused = SessionReducer.pauseQueue(
        _state,
        PromptQueuePauseReason.cancelled,
      );
      if (!identical(paused, _state)) {
        _updateState(paused, persist: false);
      }
    }
    if (_elicitationCompleter != null && !_elicitationCompleter!.isCompleted) {
      _elicitationCompleter!.complete(const ElicitationResponse.cancel());
      _elicitationCompleter = null;
      _applyReduceResult(SessionReducer.clearPendingQuestion(_state));
    }
    final conn = _connection;
    final acpSessionId = _state.acpSessionId;
    if (conn == null || acpSessionId == null || !_state.isBusy) return;

    if (_permissionCompleter != null && !_permissionCompleter!.isCompleted) {
      _permissionCompleter!.complete(const PermissionCancelled());
      _permissionCompleter = null;
    }

    conn.client.cancel(sessionId: acpSessionId);
    if (wasAutonomousRunning) {
      _finalizeAutonomousTurn(stopReason: StopReason.cancelled);
    }
  }

  /// Updates an ACP session configuration option (`model`, `thought_level`,
  /// `speed`, `mode`, `collaboration_mode`).
  ///
  /// Returns `true` when applied (locally while cold or accepted by the agent),
  /// or `false` if the agent rejected `session/set_config_option` so callers
  /// can fall back to `session/set_model` or `session/set_mode`.
  Future<bool> setConfigOption(
    String configId,
    String value, {
    AgentCapabilityProfile? cachedCapabilities,
  }) async {
    final remote = _remoteDelegate;
    if (remote != null) {
      return remote.onSetConfigOption(configId: configId, value: value);
    }
    // Allow updating cached local selection immediately even when cold/disconnected
    // so the next connect() applies the user's chosen option automatically.
    final conn = _connection;
    final acpSessionId = _state.acpSessionId;
    if (conn == null || acpSessionId == null || !_state.isConnected || _disposed) {
      _applyLocalConfigChoice(
        configId,
        value,
        cachedCapabilities: cachedCapabilities,
      );
      return true;
    }

    try {
      final result = await conn.client.setConfigOption(
        sessionId: acpSessionId,
        configId: configId,
        value: value,
      );
      if (_disposed) return true;
      if (result.configOptions.isNotEmpty) {
        final normalizedOptions = AgentAdapterFactory.forProfile(
          _profile,
        ).normalizeConfigOptions(result.configOptions);
        var nextState = _state.copyWith(configOptions: normalizedOptions);
        final modelOpt = nextState.modelConfigOption;
        if (modelOpt != null) {
          _preferredModelId = modelOpt.currentValue;
        }
        _preferredThoughtLevel = nextState.thoughtLevelConfigOption?.currentValue;
        final modeOpt = nextState.modeConfigOption;
        if (modeOpt != null && nextState.modes != null) {
          nextState = nextState.copyWith(
            modes: nextState.modes!.copyWith(
              currentModeId: modeOpt.currentValue,
            ),
          );
        }
        nextState = SessionReducer.updatePendingHandoffModel(
          nextState,
          modelLabel: nextState.currentModelLabel,
        );
        _updateState(nextState);
        onLiveCapabilities?.call(
          agentId: _profile.id,
          configOptions: normalizedOptions,
        );
      } else {
        _applyLocalConfigChoice(
          configId,
          value,
          cachedCapabilities: cachedCapabilities,
        );
      }
      return true;
    } catch (error) {
      debugPrint(
        'SessionController.setConfigOption($configId=$value) failed: $error',
      );
      return false;
    }
  }

  void _applyLocalConfigChoice(
    String configId,
    String value, {
    AgentCapabilityProfile? cachedCapabilities,
  }) {
    final isModel = configId == _state.modelConfigOption?.id;
    var updated = _state.configOptions
        .map((opt) => opt.id == configId ? opt.copyWith(currentValue: value) : opt)
        .toList(growable: false);
    if (isModel) {
      _preferredModelId = value;
      if (cachedCapabilities != null &&
          cachedCapabilities.hasThoughtLevelMetadataForModel(value)) {
        final boundThought = cachedCapabilities.thoughtLevelForModel(value);
        final existingThought = _state.thoughtLevelConfigOption;
        final next = <ConfigOption>[];
        var replaced = false;
        for (final opt in updated) {
          if (existingThought != null && opt.id == existingThought.id) {
            if (boundThought != null) {
              final nextLevel =
                  (_preferredThoughtLevel != null &&
                      boundThought.options.any(
                        (c) => c.value == _preferredThoughtLevel,
                      ))
                  ? _preferredThoughtLevel!
                  : boundThought.currentValue;
              next.add(boundThought.copyWith(currentValue: nextLevel));
              _preferredThoughtLevel = nextLevel;
              replaced = true;
            } else {
              _preferredThoughtLevel = null;
            }
          } else {
            next.add(opt);
          }
        }
        if (!replaced && boundThought != null) {
          final nextLevel =
              (_preferredThoughtLevel != null &&
                  boundThought.options.any(
                    (c) => c.value == _preferredThoughtLevel,
                  ))
              ? _preferredThoughtLevel!
              : boundThought.currentValue;
          final modelIdx = next.indexWhere((o) => o.id == configId);
          final toInsert = boundThought.copyWith(currentValue: nextLevel);
          if (modelIdx >= 0) {
            next.insert(modelIdx + 1, toInsert);
          } else {
            next.add(toInsert);
          }
          _preferredThoughtLevel = nextLevel;
        }
        updated = List<ConfigOption>.unmodifiable(next);
      }
    }
    if (configId == _state.thoughtLevelConfigOption?.id) {
      _preferredThoughtLevel = value;
    }
    if (configId == _state.modeConfigOption?.id && !_state.bypassPermissions) {
      _preferredModeId = value;
    }
    var nextState = _state.copyWith(configOptions: updated);
    if (isModel) {
      nextState = SessionReducer.updatePendingHandoffModel(
        nextState,
        modelLabel: nextState.currentModelLabel,
      );
    }
    _updateState(nextState);
  }

  /// Switches the active model, preferring `session/set_config_option` and
  /// falling back to `session/set_model` for agents without configOptions.
  ///
  /// When called mid-turn while the agent is busy, updates local UI state
  /// immediately and queues the RPC to apply automatically before the next turn.
  Future<void> selectModel(
    String modelId, {
    AgentCapabilityProfile? cachedCapabilities,
  }) async {
    final remote = _remoteDelegate;
    if (remote != null) {
      await remote.onSetConfigOption(
        configId: _state.modelConfigOption?.id ?? 'model',
        value: modelId,
        modelId: modelId,
      );
      return;
    }
    _preferredModelId = modelId;
    final modelOption = _state.modelConfigOption;
    if (_promptRpcInFlight || _state.isBusy) {
      _pendingModelIdForNextTurn = modelId;
      if (modelOption != null) {
        _applyLocalConfigChoice(
          modelOption.id,
          modelId,
          cachedCapabilities: cachedCapabilities,
        );
      } else if (_state.models != null) {
        _updateState(
          _state.copyWith(
            models: _state.models!.copyWith(currentModelId: modelId),
          ),
        );
      }
      _pendingThoughtLevelForNextTurn = _preferredThoughtLevel;
      return;
    }
    _pendingModelIdForNextTurn = null;
    if (modelOption != null &&
        modelOption.options.any((choice) => choice.value == modelId)) {
      final applied = await setConfigOption(
        modelOption.id,
        modelId,
        cachedCapabilities: cachedCapabilities,
      );
      if (applied) return;
    }

    final conn = _connection;
    final acpSessionId = _state.acpSessionId;
    if (conn == null || acpSessionId == null || !_state.isConnected || _disposed) {
      return;
    }

    try {
      await conn.client.setModel(sessionId: acpSessionId, modelId: modelId);
      if (_disposed) return;
      var nextState = _state;
      if (nextState.models != null) {
        nextState = nextState.copyWith(
          models: nextState.models!.copyWith(currentModelId: modelId),
        );
      }
      if (modelOption != null) {
        if (cachedCapabilities != null &&
            cachedCapabilities.hasThoughtLevelMetadataForModel(modelId)) {
          _applyLocalConfigChoice(
            modelOption.id,
            modelId,
            cachedCapabilities: cachedCapabilities,
          );
          if (nextState.models != null) {
            _updateState(_state.copyWith(models: nextState.models));
          }
          return;
        }
        final updated = nextState.configOptions
            .map(
              (opt) => opt.id == modelOption.id
                  ? opt.copyWith(currentValue: modelId)
                  : opt,
            )
            .toList(growable: false);
        nextState = nextState.copyWith(configOptions: updated);
      }
      nextState = SessionReducer.updatePendingHandoffModel(
        nextState,
        modelLabel: nextState.currentModelLabel,
      );
      _updateState(nextState);
    } catch (error) {
      debugPrint('SessionController.selectModel($modelId) failed: $error');
    }
  }

  /// Switches the active model's thinking effort (`low`, `medium`, `high`,
  /// `xhigh`, `max`, `ultra`, ...).
  ///
  /// When called mid-turn while the agent is busy, updates local UI state
  /// immediately and queues the RPC to apply automatically before the next turn.
  Future<void> selectThoughtLevel(String level) async {
    final remote = _remoteDelegate;
    if (remote != null) {
      await remote.onSetConfigOption(
        configId: _state.thoughtLevelConfigOption?.id ?? 'thought_level',
        value: level,
      );
      return;
    }
    _preferredThoughtLevel = level;
    final thoughtOption = _state.thoughtLevelConfigOption;
    if (thoughtOption == null || _disposed) return;
    if (!thoughtOption.options.any((choice) => choice.value == level)) return;
    if (_promptRpcInFlight || _state.isBusy) {
      _pendingThoughtLevelForNextTurn = level;
      _applyLocalConfigChoice(thoughtOption.id, level);
      return;
    }
    _pendingThoughtLevelForNextTurn = null;
    await setConfigOption(thoughtOption.id, level);
  }

  /// Toggles fast / priority speed mode when advertised (e.g. Codex `fast-mode`).
  Future<void> setFastMode(bool enabled) async {
    final speedOpt = _state.speedConfigOption;
    if (speedOpt == null || _disposed) return;
    String? match;
    for (final choice in speedOpt.options) {
      final v = choice.value.toLowerCase().trim();
      final isOnVal = v == 'on' || v == 'true' || v == 'fast' || v == 'enabled';
      if (isOnVal == enabled) {
        match = choice.value;
        break;
      }
    }
    if (match != null) {
      await setConfigOption(speedOpt.id, match);
    }
  }

  /// Toggles Codex's separate `collaboration_mode` (`Default` vs `Plan`).
  Future<void> setCollaborationPlanMode(bool enabled) async {
    final collabOpt = _state.collaborationModeConfigOption;
    if (collabOpt == null || _disposed) return;
    String? match;
    for (final choice in collabOpt.options) {
      final isPlan = choice.value.toLowerCase().contains('plan');
      if (isPlan == enabled) {
        match = choice.value;
        break;
      }
    }
    if (match != null) {
      await setConfigOption(collabOpt.id, match);
    }
  }

  static PermissionOption? _pickBypassAllowOption(
    List<PermissionOption> options,
  ) {
    for (final opt in options) {
      if (opt.kind == 'allow_always') return opt;
    }
    for (final opt in options) {
      if (opt.kind == 'allow_once') return opt;
    }
    for (final opt in options) {
      final id = opt.optionId.toLowerCase();
      final name = opt.name.toLowerCase();
      if ((id.contains('allow') ||
              id.contains('approve') ||
              name.contains('allow') ||
              name.contains('approve')) &&
          !id.contains('reject') &&
          !id.contains('deny')) {
        return opt;
      }
    }
    return null;
  }

  String? _mostPermissiveAgentModeId() {
    final ids = <String>[
      for (final m in _state.availableModes) m.id,
    ];
    if (ids.isEmpty) return null;
    const priorityTokens = <String>[
      'full-access',
      'full_access',
      'yolo',
      'bypass',
      'auto',
      'accept-edits',
      'acceptedits',
    ];
    for (final token in priorityTokens) {
      for (final id in ids) {
        final lower = id.toLowerCase();
        if (lower == token || lower.contains(token)) {
          return id;
        }
      }
    }
    return null;
  }

  /// Switches the active execution mode (`default`, `accept-edits`, `auto`,
  /// `bypass-permissions`, `plan`, `read-only`, `auto-review`, `full-access`, ...).
  ///
  /// Can be changed while a turn is running: client-side permission policy
  /// (including `bypass-permissions` and `accept-edits`) takes effect on the
  /// very next permission decision, while the underlying ACP mode RPC is sent
  /// immediately (with automatic turn-end fallback if the server is busy).
  Future<void> selectMode(String modeId) async {
    final remote = _remoteDelegate;
    if (remote != null) {
      await remote.onSetConfigOption(
        configId: _state.modeConfigOption?.id ?? 'mode',
        value: modeId,
        modeId: modeId,
      );
      return;
    }
    _preferredModeId = modeId;
    final isMidTurn = _promptRpcInFlight || _state.isBusy;

    if (modeId == SessionSnapshot.bypassPermissionsModeId) {
      if (!_state.bypassPermissions) {
        _updateState(_state.copyWith(bypassPermissions: true));
        _persistNow();
      }
      final pending = _state.pendingPermission;
      if (pending != null) {
        final allow = _pickBypassAllowOption(pending.request.options);
        if (allow != null) {
          respondToPermission(PermissionSelected(allow.optionId));
        }
      }
      final agentMode = _mostPermissiveAgentModeId();
      if (agentMode != null) {
        await _syncModeToAgent(agentMode, isMidTurn: isMidTurn);
      }
      return;
    }

    if (_state.bypassPermissions) {
      _updateState(_state.copyWith(bypassPermissions: false));
      _persistNow();
    }

    // If switching to accept-edits while an edit permission prompt is already
    // waiting on screen, approve it immediately.
    final pending = _state.pendingPermission;
    if (pending != null && _shouldAutoApproveForMode(modeId, pending.request)) {
      final allow = _pickBypassAllowOption(pending.request.options);
      if (allow != null) {
        respondToPermission(PermissionSelected(allow.optionId));
      }
    }

    await _syncModeToAgent(modeId, isMidTurn: isMidTurn);
  }

  static bool _shouldAutoApproveForMode(
    String? modeId,
    PermissionRequest request,
  ) {
    final lower = (modeId ?? '').trim().toLowerCase();
    if (lower.isEmpty) return false;
    final kind = (request.toolCall['kind'] as String?)?.toLowerCase() ?? '';
    if (lower == 'accept-edits' ||
        lower == 'acceptedits' ||
        lower == 'workspace-write') {
      return kind == 'edit';
    }
    return false;
  }

  Future<void> _syncModeToAgent(
    String modeId, {
    required bool isMidTurn,
  }) async {
    if (!isMidTurn) {
      _pendingModeIdForNextTurn = null;
      await _sendUnderlyingModeToAgent(modeId);
      return;
    }

    // Reflect the selected mode in UI immediately and guarantee turn-end sync
    // even if a single-threaded ACP server rejects or delays mid-turn RPCs.
    final modeOption = _state.modeConfigOption;
    if (modeOption != null &&
        modeOption.options.any((choice) => choice.value == modeId)) {
      _applyLocalConfigChoice(modeOption.id, modeId);
    } else if (_state.modes != null) {
      _updateState(
        _state.copyWith(modes: _state.modes!.copyWith(currentModeId: modeId)),
        persist: false,
      );
    }
    _pendingModeIdForNextTurn = modeId;

    final applied = await _sendUnderlyingModeToAgent(
      modeId,
      timeout: const Duration(seconds: 2),
    );
    if (applied && _pendingModeIdForNextTurn == modeId) {
      _pendingModeIdForNextTurn = null;
    }
  }

  Future<bool> _sendUnderlyingModeToAgent(
    String modeId, {
    Duration? timeout,
  }) async {
    final modeOption = _state.modeConfigOption;
    if (modeOption != null &&
        modeOption.options.any((choice) => choice.value == modeId)) {
      try {
        final future = setConfigOption(modeOption.id, modeId);
        final applied = timeout != null
            ? await future.timeout(timeout)
            : await future;
        if (applied) return true;
      } catch (_) {
        return false;
      }
    }

    final conn = _connection;
    final acpSessionId = _state.acpSessionId;
    if (conn == null ||
        acpSessionId == null ||
        !_state.isConnected ||
        _disposed) {
      return false;
    }

    try {
      final future = conn.client.setMode(
        sessionId: acpSessionId,
        modeId: modeId,
      );
      if (timeout != null) {
        await future.timeout(timeout);
      } else {
        await future;
      }
      if (_disposed) return false;
      _applyReduceResult(
        SessionReducer.reduceUpdate(
          _state,
          CurrentModeUpdate(currentModeId: modeId),
          now: _clock(),
          nextEntryId: _nextEntryId,
        ),
      );
      return true;
    } catch (error) {
      debugPrint('SessionController.selectMode($modeId) failed: $error');
      return false;
    }
  }

  /// Pins or unpins this session in the sidebar & SQLite.
  void setPinned(bool pinned) {
    if (_state.pinned == pinned || _disposed) return;
    _updateState(_state.copyWith(pinned: pinned), persist: false);
    database?.setSessionPinned(_state.id, pinned);
  }

  /// Renames this session's display title in memory & SQLite.
  void rename(String title) {
    if (_disposed) return;
    final trimmed = title.trim();
    final now = _clock();
    _updateState(
      _state.copyWith(
        title: trimmed.isEmpty ? null : trimmed,
        clearTitle: trimmed.isEmpty,
        updatedAt: now,
      ),
      persist: false,
    );
    database?.setSessionTitle(
      _state.id,
      trimmed,
      updatedAtMs: now.millisecondsSinceEpoch,
    );
  }

  /// Associates this session with [workspacePath] (empty string clears folder).
  void setWorkspacePath(String workspacePath) {
    if (_disposed) return;
    final normalized = workspacePath.trim();
    if (_state.workspacePath == normalized) return;
    final now = _clock();
    _updateState(
      _state.copyWith(workspacePath: normalized, updatedAt: now),
      persist: false,
    );
    database?.setSessionWorkspacePath(
      _state.id,
      normalized,
      updatedAtMs: now.millisecondsSinceEpoch,
    );
  }

  Future<void> _applyPreferredDefaults() async {
    final prefModel = _preferredModelId;
    if (prefModel != null && prefModel.isNotEmpty) {
      final modelOpt = _state.modelConfigOption;
      if (modelOpt != null &&
          modelOpt.currentValue != prefModel &&
          modelOpt.options.any((o) => o.value == prefModel)) {
        await selectModel(prefModel);
      }
    }
    final prefThought = _preferredThoughtLevel;
    if (prefThought != null && prefThought.isNotEmpty) {
      final thoughtOpt = _state.thoughtLevelConfigOption;
      final resolvedThought = AgentAdapter.resolvePreferredThoughtLevel(
        thoughtOpt,
        prefThought,
      );
      if (thoughtOpt != null &&
          resolvedThought != null &&
          thoughtOpt.currentValue != resolvedThought) {
        await selectThoughtLevel(resolvedThought);
      }
    }
    final prefMode = _preferredModeId;
    if (prefMode == SessionSnapshot.bypassPermissionsModeId) {
      await selectMode(SessionSnapshot.bypassPermissionsModeId);
    } else if (prefMode != null && prefMode.isNotEmpty) {
      final modeOpt = _state.modeConfigOption;
      final resolvedMode = AgentAdapter.resolvePreferredModeId(
        modeOpt,
        prefMode,
      );
      if (modeOpt != null &&
          resolvedMode != null &&
          modeOpt.currentValue != resolvedMode) {
        await selectMode(resolvedMode);
      }
    }
  }

  /// Resolves an active `session/request_permission` prompt.
  void respondToPermission(PermissionOutcome outcome) {
    final remote = _remoteDelegate;
    if (remote != null) {
      remote.onRespondToPermission(outcome);
      return;
    }
    final completer = _permissionCompleter;
    if (completer == null || completer.isCompleted) return;
    _permissionCompleter = null;
    _applyReduceResult(SessionReducer.clearPendingPermission(_state));
    completer.complete(outcome);
  }

  Future<PermissionOutcome> _handlePermissionRequest(
    PermissionRequest request,
  ) async {
    if (_disposed || autoCancelPermissions) {
      return const PermissionCancelled();
    }
    if (_state.bypassPermissions ||
        _shouldAutoApproveForMode(_preferredModeId, request)) {
      final allow = _pickBypassAllowOption(request.options);
      if (allow != null) {
        return PermissionSelected(allow.optionId);
      }
    }
    final completer = Completer<PermissionOutcome>();
    _permissionCompleter = completer;
    _applyReduceResult(
      SessionReducer.setPendingPermission(
        _state,
        request: request,
        now: _clock(),
      ),
      errorDetail: request.title,
    );
    onPermissionRequested?.call(request);
    return completer.future;
  }

  /// Submits answers for the active [SessionSnapshot.pendingQuestion], whether
  /// it originated from Antigravity's turn-based `ask_question` tool or a live
  /// ACP `elicitation/create` (`form` / `url`) request.
  Future<void> submitQuestionAnswers(
    Map<String, UserQuestionAnswer> answers,
  ) async {
    final pending = _state.pendingQuestion;
    if (pending == null || _disposed) return;

    switch (pending.mode) {
      case QuestionReplyMode.followUpPrompt:
        final formatted = pending.formatFollowUpPrompt(answers).trim();
        _applyReduceResult(SessionReducer.clearPendingQuestion(_state));
        if (formatted.isNotEmpty) {
          await sendPrompt(formatted);
        }
      case QuestionReplyMode.elicitationForm:
        final completer = _elicitationCompleter;
        _elicitationCompleter = null;
        final content = pending.buildElicitationContent(answers);
        _applyReduceResult(SessionReducer.clearPendingQuestion(_state));
        if (completer != null && !completer.isCompleted) {
          completer.complete(ElicitationResponse.accept(content));
        }
      case QuestionReplyMode.elicitationUrl:
        final url = pending.url;
        if (url != null && url.trim().isNotEmpty) {
          await PlatformBrowser.openUrl(url);
        }
        final completer = _elicitationCompleter;
        _elicitationCompleter = null;
        _applyReduceResult(SessionReducer.clearPendingQuestion(_state));
        if (completer != null && !completer.isCompleted) {
          completer.complete(const ElicitationResponse.accept());
        }
    }
  }

  /// Dismisses (`decline: false`) or explicitly declines (`decline: true`) the
  /// active [SessionSnapshot.pendingQuestion].
  void dismissPendingQuestion({bool decline = false}) {
    final pending = _state.pendingQuestion;
    final completer = _elicitationCompleter;
    _elicitationCompleter = null;
    if (pending != null) {
      _applyReduceResult(SessionReducer.clearPendingQuestion(_state));
    }
    if (completer != null && !completer.isCompleted) {
      completer.complete(
        decline
            ? const ElicitationResponse.decline()
            : const ElicitationResponse.cancel(),
      );
      return;
    }
    if (decline &&
        pending != null &&
        pending.mode == QuestionReplyMode.followUpPrompt &&
        !_disposed) {
      unawaited(sendPrompt('I prefer not to answer — please continue.'));
    }
  }

  Future<ElicitationResponse> _handleElicitationRequest(
    ElicitationRequest request,
  ) async {
    if (_disposed || autoCancelPermissions) {
      return const ElicitationResponse.cancel();
    }
    final prompt = PendingQuestionPrompt.fromElicitationRequest(
      request,
      now: _clock(),
    );
    final completer = Completer<ElicitationResponse>();
    _elicitationCompleter = completer;
    _applyReduceResult(
      SessionReducer.setPendingQuestion(
        _state,
        prompt: prompt,
        now: _clock(),
      ),
      errorDetail: prompt.questions.firstOrNull?.question ?? prompt.message,
    );
    return completer.future;
  }

  void _applyReduceResult(SessionReduceResult result, {String? errorDetail}) {
    _updateState(result.state, persist: false);
    final transition = result.activityTransition;
    if (transition != null) {
      _eventBus.publish(
        AgentStateEvent(
          sessionId: _state.id,
          agentId: _profile.id,
          state: transition,
          timestamp: _clock(),
          detail: errorDetail,
        ),
      );
    }
  }

  void _updateState(SessionSnapshot next, {bool persist = true}) {
    _state = next;
    if (persist) _persistNow();
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _persistNow() {
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    try {
      database?.saveSession(
        _state,
        persistQueue: shouldPersistQueue?.call() ?? false,
      );
    } catch (error) {
      debugPrint('PolyglotDatabase.saveSession failed: $error');
    }
  }

  /// Disconnects the agent process and cleans up subscriptions.
  Future<void> close() async {
    if (_disposed) return;
    flushPendingChunks();
    if (_persistDebounceTimer != null) {
      _persistNow();
    }
    _disposed = true;
    for (final proc in _runningShellProcesses.values) {
      proc.kill();
    }
    _runningShellProcesses.clear();
    _cancelledShellEntryIds.clear();
    _chunkFlushTimer?.cancel();
    _chunkFlushTimer = null;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    _activeTurnStartedAt = null;
    _completeActiveTurnSettled();
    _cancelAutonomousTurnTimer();
    planMcpServer?.unregisterSession(_state.id);
    if (_permissionCompleter != null && !_permissionCompleter!.isCompleted) {
      _permissionCompleter!.complete(const PermissionCancelled());
      _permissionCompleter = null;
    }
    if (_elicitationCompleter != null && !_elicitationCompleter!.isCompleted) {
      _elicitationCompleter!.complete(const ElicitationResponse.cancel());
      _elicitationCompleter = null;
    }
    await _updateSub?.cancel();
    _updateSub = null;
    await _elicitationCompleteSub?.cancel();
    _elicitationCompleteSub = null;
    await _unexpectedExitSub?.cancel();
    _unexpectedExitSub = null;
    final conn = _connection;
    _connection = null;
    if (conn != null) {
      await conn.disconnect();
    }
    _eventBus.removeSession(_state.id);
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}

/// Manages live and cold-restored [SessionController] instances across workspaces.
final class SessionManager extends ChangeNotifier {
  SessionManager({
    required this.processRunner,
    required this.eventBus,
    this.logBuffer,
    this.database,
    this.agentRegistry,
    this.planMcpServer,
    this.browserMcpServer,
    this.shouldAttachBrowserMcp,
    this.extraBrowserMcpConfigs,
    this.computerUseMcpServer,
    this.shouldAttachComputerUseMcp,
    this.localApiServer,
    this.shouldAttachLocalApiMcp,
    this.shouldPersistQueue,
    this.defaultSkillsRegistry,
    this.shellAssistant,
    AgentConnectionFactory? connectionFactory,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       _connectionFactory =
           connectionFactory ??
           (({
             required profile,
             required workingDirectory,
             executableOverride,
             onPermissionRequest,
           }) => AgentAdapterFactory.forProfile(profile).connect(
             processRunner,
             workingDirectory: workingDirectory,
             executableOverride: executableOverride,
             logBuffer: logBuffer,
             onPermissionRequest: onPermissionRequest,
           ));

  final ProcessRunner processRunner;
  final AgentStateEventBus eventBus;
  final LogBuffer? logBuffer;
  final PolyglotDatabase? database;
  final AgentRegistry? agentRegistry;
  final PolyglotPlanMcpServer? planMcpServer;
  final PolyglotBrowserMcpServer? browserMcpServer;
  final bool Function()? shouldAttachBrowserMcp;
  final Future<List<Map<String, Object?>>> Function()? extraBrowserMcpConfigs;
  final PolyglotComputerUseMcpServer? computerUseMcpServer;
  final bool Function()? shouldAttachComputerUseMcp;
  final PolyglotLocalApiServer? localApiServer;
  final bool Function()? shouldAttachLocalApiMcp;
  final bool Function()? shouldPersistQueue;
  final SkillsRegistry? defaultSkillsRegistry;
  final ShellAssistantService? shellAssistant;
  final AgentConnectionFactory _connectionFactory;
  final DateTime Function() _clock;

  final List<SessionController> _sessions = <SessionController>[];
  String? _activeSessionId;
  int _sessionCounter = 0;

  /// All open and cold-restored sessions (pinned first, newest first).
  List<SessionController> get sessions =>
      List<SessionController>.unmodifiable(_sessions);

  /// Currently selected session ID, or `null` in empty state.
  String? get activeSessionId => _activeSessionId;

  /// Currently active [SessionController], if any.
  SessionController? get activeSession {
    final id = _activeSessionId;
    if (id == null) return null;
    for (final session in _sessions) {
      if (session.state.id == id) return session;
    }
    return null;
  }

  /// Restores persisted sessions from SQLite into cold controllers (0% idle CPU).
  ///
  /// When [lazyLoadEntries] is `true`, only lightweight session headers are
  /// loaded at startup (skipping JSON decoding of historical transcripts until
  /// a session is opened via [selectSession] or [SessionController.connect]).
  void restoreFromDatabase({
    String? Function(String agentId)? executableOverrideFor,
    ValueChanged<PermissionRequest>? onPermissionRequested,
    bool lazyLoadEntries = false,
  }) {
    final db = database;
    if (db == null) return;
    final snapshots = lazyLoadEntries
        ? db.loadSessionHeaders()
        : db.loadAllSessions();
    if (snapshots.isEmpty) return;

    for (final snap in snapshots) {
      if (_sessions.any((s) => s.state.id == snap.id)) continue;
      final profile =
          agentRegistry?.adapterById(snap.agentProfileId)?.profile ??
          switch (snap.agentProfileId) {
            'codex' => AgentPresets.codex(),
            'grok' => AgentPresets.grok(),
            _ => AgentPresets.agy(),
          };
      final controller = SessionController.restored(
        snapshot: snap,
        profile: profile,
        eventBus: eventBus,
        connectAgent: _connectionFactory,
        executableOverride: executableOverrideFor?.call(profile.id),
        onPermissionRequested: onPermissionRequested,
        onLiveCapabilities: agentRegistry?.recordLiveCapabilities,
        database: db,
        planMcpServer: planMcpServer,
        browserMcpServer: browserMcpServer,
        shouldAttachBrowserMcp: shouldAttachBrowserMcp,
        extraBrowserMcpConfigs: extraBrowserMcpConfigs,
        computerUseMcpServer: computerUseMcpServer,
        shouldAttachComputerUseMcp: shouldAttachComputerUseMcp,
        localApiServer: localApiServer,
        shouldAttachLocalApiMcp: shouldAttachLocalApiMcp,
        shouldPersistQueue: shouldPersistQueue,
        defaultSkillsRegistry: defaultSkillsRegistry,
        shellAssistant: shellAssistant,
        processRunner: processRunner,
        clock: _clock,
      );
      _sessions.add(controller);
    }
    _sortSessions();
    notifyListeners();
  }

  /// Creates and optionally selects a new session for [profile] in [workspacePath].
  SessionController createSession({
    required AgentProfile profile,
    required String workspacePath,
    String? executableOverride,
    bool autoCancelPermissions = false,
    String? preferredModelId,
    String? preferredThoughtLevel,
    String? preferredModeId,
    String? initialTitle,
    String? parentSessionId,
    bool select = true,
    ValueChanged<PermissionRequest>? onPermissionRequested,
  }) {
    final nowMs = _clock().millisecondsSinceEpoch;
    final id = 'session-$nowMs-${++_sessionCounter}';
    final cachedCaps = agentRegistry?.capabilitiesFor(profile.id);
    final controller = SessionController(
      id: id,
      profile: profile,
      workspacePath: workspacePath,
      eventBus: eventBus,
      connectAgent: _connectionFactory,
      executableOverride: executableOverride,
      autoCancelPermissions: autoCancelPermissions,
      preferredModelId: preferredModelId,
      preferredThoughtLevel: preferredThoughtLevel,
      preferredModeId: preferredModeId,
      initialTitle: initialTitle,
      parentSessionId: parentSessionId,
      cachedCapabilities: cachedCaps,
      onPermissionRequested: onPermissionRequested,
      onLiveCapabilities: agentRegistry?.recordLiveCapabilities,
      database: database,
      planMcpServer: planMcpServer,
      browserMcpServer: browserMcpServer,
      shouldAttachBrowserMcp: shouldAttachBrowserMcp,
      extraBrowserMcpConfigs: extraBrowserMcpConfigs,
      computerUseMcpServer: computerUseMcpServer,
      shouldAttachComputerUseMcp: shouldAttachComputerUseMcp,
      localApiServer: localApiServer,
      shouldAttachLocalApiMcp: shouldAttachLocalApiMcp,
      shouldPersistQueue: shouldPersistQueue,
      defaultSkillsRegistry: defaultSkillsRegistry,
      shellAssistant: shellAssistant,
      processRunner: processRunner,
      clock: _clock,
    );
    _sessions.insert(0, controller);
    _sortSessions();
    if (select) {
      _activeSessionId = id;
    }
    database?.saveSession(controller.state);
    notifyListeners();
    return controller;
  }

  /// Spawns a linked cross-provider review session pre-seeded with summary and
  /// diffs from [source], targeting the chosen [reviewerProfile] + specific model.
  Future<SessionController> forkForReview({
    required SessionController source,
    required AgentProfile reviewerProfile,
    String? executableOverride,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    String? customPrompt,
    bool includeSummary = true,
    bool includeDiffs = true,
    bool includeTerminalOutput = false,
    ValueChanged<PermissionRequest>? onPermissionRequested,
  }) async {
    source.ensureEntriesLoaded();
    final srcState = source.state;
    final baseTitle = (srcState.title != null && srcState.title!.isNotEmpty)
        ? srcState.title!
        : 'Session';
    final reviewController = createSession(
      profile: reviewerProfile,
      workspacePath: srcState.workspacePath,
      executableOverride: executableOverride,
      preferredModelId: modelId,
      preferredThoughtLevel: thoughtLevel,
      preferredModeId: modeId,
      initialTitle: 'Review: $baseTitle',
      parentSessionId: srcState.id,
      onPermissionRequested: onPermissionRequested,
    );

    final handoff = srcState.buildHandoffContext(
      includeSummary: includeSummary,
      includeDiffs: includeDiffs,
      includeTerminalOutput: includeTerminalOutput,
    );
    final trimmedPrompt = customPrompt?.trim();
    final userVisiblePrompt =
        (trimmedPrompt != null && trimmedPrompt.isNotEmpty)
        ? trimmedPrompt
        : 'Review the work from "$baseTitle" for correctness, edge cases, regressions, and architectural clarity.';

    unawaited(
      reviewController.sendPrompt(
        userVisiblePrompt,
        systemPrefix: handoff.isNotEmpty
            ? '<polyglot_review_handoff>\n$handoff\n</polyglot_review_handoff>'
            : null,
      ),
    );
    return reviewController;
  }

  /// Searches across persisted and live in-memory sessions using SQLite FTS5
  /// (falling back to live in-memory substring matching when no DB is attached).
  List<TranscriptSearchHit> searchSessions(String rawQuery, {int limit = 30}) {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) return const [];

    final hits = <TranscriptSearchHit>[];
    final seenSessionIds = <String>{};

    final db = database;
    if (db != null) {
      for (final hit in db.searchTranscripts(trimmed, limit: limit)) {
        if (seenSessionIds.add(hit.sessionId)) {
          hits.add(hit);
        }
      }
    }

    // Also include any live in-memory sessions not yet persisted or matching
    // recent unsaved streaming text.
    final needle = trimmed.toLowerCase();
    for (final controller in _sessions) {
      final st = controller.state;
      if (seenSessionIds.contains(st.id)) continue;
      final title = st.displayTitle;
      if (title.toLowerCase().contains(needle)) {
        seenSessionIds.add(st.id);
        hits.add(
          TranscriptSearchHit(
            sessionId: st.id,
            sessionTitle: title,
            workspacePath: st.workspacePath,
            activeAgentId: st.agentProfileId,
            entryKind: 'title',
            snippet: _highlightExcerpt(title, trimmed),
            updatedAtMs: (st.updatedAt ?? st.createdAt ?? _clock())
                .millisecondsSinceEpoch,
          ),
        );
        continue;
      }
      for (final entry in st.entries) {
        final (String? text, String kind) = switch (entry) {
          final UserPromptEntry u => (u.text, 'user'),
          final AssistantMessageEntry a => (a.text, 'assistant'),
          _ => (null, ''),
        };
        if (text == null) continue;
        final idx = text.toLowerCase().indexOf(needle);
        if (idx >= 0) {
          seenSessionIds.add(st.id);
          hits.add(
            TranscriptSearchHit(
              sessionId: st.id,
              sessionTitle: title,
              workspacePath: st.workspacePath,
              activeAgentId: st.agentProfileId,
              entryId: entry.id,
              entryKind: kind,
              snippet: _highlightExcerpt(text, trimmed, matchIndex: idx),
              updatedAtMs: (st.updatedAt ?? st.createdAt ?? _clock())
                  .millisecondsSinceEpoch,
            ),
          );
          break;
        }
      }
      if (hits.length >= limit) break;
    }

    return List<TranscriptSearchHit>.unmodifiable(hits);
  }

  static String _highlightExcerpt(
    String text,
    String query, {
    int? matchIndex,
  }) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final idx = matchIndex != null
        ? flat.toLowerCase().indexOf(query.toLowerCase())
        : flat.toLowerCase().indexOf(query.toLowerCase());
    if (idx < 0) return flat.length > 90 ? '${flat.substring(0, 90)}…' : flat;
    final start = (idx - 32).clamp(0, flat.length);
    final end = (idx + query.length + 52).clamp(0, flat.length);
    final prefix = start > 0 ? '…' : '';
    final suffix = end < flat.length ? '…' : '';
    final before = flat.substring(start, idx);
    final matched = flat.substring(idx, (idx + query.length).clamp(0, flat.length));
    final after = flat.substring((idx + query.length).clamp(0, flat.length), end);
    return '$prefix$before$kSearchHighlightStart$matched$kSearchHighlightEnd$after$suffix';
  }

  /// Finds an open or cold-restored [SessionController] by [sessionId].
  SessionController? sessionById(String sessionId) {
    for (final session in _sessions) {
      if (session.state.id == sessionId) return session;
    }
    return null;
  }

  /// Toggles the pinned status of [sessionId] and re-sorts the sidebar list.
  void togglePinSession(String sessionId) {
    final session = sessionById(sessionId);
    if (session == null) return;
    setSessionPinned(sessionId, !session.state.pinned);
  }

  /// Explicitly sets the pinned status of [sessionId] and re-sorts the sidebar.
  bool setSessionPinned(String sessionId, bool pinned) {
    final session = sessionById(sessionId);
    if (session == null) return false;
    session.setPinned(pinned);
    _sortSessions();
    notifyListeners();
    return true;
  }

  /// Updates the display title of [sessionId].
  bool renameSession(String sessionId, String title) {
    final session = sessionById(sessionId);
    if (session == null) return false;
    session.rename(title);
    _sortSessions();
    notifyListeners();
    return true;
  }

  /// Moves [sessionId] to [workspacePath] (empty string makes it folderless).
  bool moveSessionToWorkspace(String sessionId, String workspacePath) {
    final session = sessionById(sessionId);
    if (session == null) return false;
    session.setWorkspacePath(workspacePath);
    _sortSessions();
    notifyListeners();
    return true;
  }

  /// Switches the active session by [sessionId].
  ///
  /// Passing `null` returns to the empty hero view. Passing a non-null
  /// [sessionId] that no longer exists (for example, a deleted referenced
  /// session) returns `false` without altering [_activeSessionId].
  bool selectSession(String? sessionId) {
    if (sessionId != null && !_sessions.any((s) => s.state.id == sessionId)) {
      return false;
    }
    if (_activeSessionId == sessionId) return true;
    _activeSessionId = sessionId;
    final selected = activeSession;
    if (selected != null) {
      selected.ensureEntriesLoaded();
      if (selected.state.touchedFiles.isNotEmpty ||
          selected.state.allDiffs.isNotEmpty) {
        unawaited(selected.refreshTouchedFileStatuses());
      }
    }
    notifyListeners();
    return true;
  }

  /// Closes and removes a session by [sessionId] (optionally deleting from SQLite).
  Future<void> closeSession(String sessionId, {bool deleteFromHistory = true}) async {
    final index = _sessions.indexWhere((s) => s.state.id == sessionId);
    if (index < 0) return;
    final removed = _sessions.removeAt(index);
    if (_activeSessionId == sessionId) {
      _activeSessionId = _sessions.isNotEmpty ? _sessions.first.state.id : null;
    }
    if (deleteFromHistory) {
      database?.deleteSession(sessionId);
    }
    notifyListeners();
    await removed.close();
  }

  /// Closes all open child agent processes cleanly on shutdown (preserving SQLite history).
  Future<void> closeAll() async {
    final toClose = List<SessionController>.of(_sessions);
    _sessions.clear();
    _activeSessionId = null;
    notifyListeners();
    for (final session in toClose) {
      await session.close();
    }
  }

  void _sortSessions() {
    _sessions.sort((a, b) {
      final pinCmp = (b.state.pinned ? 1 : 0) - (a.state.pinned ? 1 : 0);
      if (pinCmp != 0) return pinCmp;
      final aMs = a.state.updatedAt?.millisecondsSinceEpoch ?? 0;
      final bMs = b.state.updatedAt?.millisecondsSinceEpoch ?? 0;
      return bMs.compareTo(aMs);
    });
  }

  @override
  void dispose() {
    unawaited(closeAll());
    super.dispose();
  }
}
