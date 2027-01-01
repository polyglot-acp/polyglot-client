import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../agents/agent_adapter.dart';
import '../agents/agent_profile.dart';
import '../agents/agent_registry.dart';
import '../agents/composer_attachment.dart';
import '../infra/app_paths.dart';
import '../infra/hub_protocol.dart' show HubRemoteFileBytesResult;
import '../infra/polyglot_browser_mcp_server.dart';
import '../infra/polyglot_cu_mcp_server.dart';
import '../infra/polyglot_local_api_server.dart';
import '../infra/polyglot_plan_mcp_server.dart';
import '../infra/process_runner.dart';
import 'agent_state_event.dart';
import 'hooks/session_hook_pipeline.dart';
import 'hub_session_mapper.dart';
import 'polyglot_db.dart';
import 'runtime/remote_session_delegate.dart';
import 'runtime/session_branch_lifecycle.dart';
import 'runtime/session_branch_orchestrator.dart';
import 'runtime/session_config_coordinator.dart';
import 'runtime/session_local_shell.dart';
import 'runtime/session_mainline_reset.dart';
import 'runtime/session_prompt_dispatcher.dart';
import 'runtime/session_runtime_host.dart';
import 'runtime/session_rust_bridge.dart';
import 'session_ports.dart';
import 'skill_models.dart';
import 'transcript_models.dart';
import 'user_question.dart';

export 'runtime/remote_session_delegate.dart'
    show LiveCapabilitiesCallback, RemoteSessionDelegate;
export 'runtime/session_mainline_reset.dart' show MainlineResetOutcome;
export 'session_manager.dart' show SessionManager;
export 'session_ports.dart'
    show
        PolyglotStorageStats,
        TranscriptSearchHit,
        kSearchHighlightEnd,
        kSearchHighlightStart;

/// Controls a single Polyglot conversation session over Polyglot Node/Hub
/// Protocol v1:
/// - Local Desktop sessions execute strictly in embedded Rust `acpd-ffi`
///   Surface 2 (`acpd_engine_*`), while Flutter owns SQLite (`polyglot.db`),
///   inline local shell (`!cmd`/`!!cmd`), file status probing, and loopback
///   Desktop MCP servers.
/// - Remote mirrored sessions route identically through [RemoteSessionDelegate].
///
/// Origin: ADR 0003 / ADR 0006 / ADR 0010 (Phase 2b) — thin facade composing
/// `session/runtime/*` collaborators over [SessionSnapshot].
final class SessionController extends ChangeNotifier {
  SessionController({
    required String id,
    required AgentProfile profile,
    required String workspacePath,
    required this.eventBus,
    this._acpdEngine,
    this._executableOverride,
    this.autoCancelPermissions = false,
    String? preferredModelId,
    String? preferredThoughtLevel,
    String? preferredModeId,
    this.onPermissionRequested,
    this.onLiveCapabilities,
    this.onMetadataChanged,
    this.database,
    this.planMcpServer,
    this.browserMcpServer,
    this.shouldAttachBrowserMcp,
    this.extraBrowserMcpConfigs,
    this.computerUseMcpServer,
    this.shouldAttachComputerUseMcp,
    this.localApiServer,
    this.shouldAttachLocalApiMcp,
    this.shouldEnableAutonomousBranching,
    this.hookPipeline,
    this.agentRegistry,
    this.executableOverrideFor,
    this.shouldPersistQueue,
    this.defaultSkillsRegistry,
    this.shellAssistant,
    ProcessRunner? processRunner,
    AgentCapabilityProfile? cachedCapabilities,
    String? initialTitle,
    String? parentSessionId,
    String? parentNodeId,
    this.notifyParentOnComplete = false,
    DateTime Function()? clock,
  }) : _profile = profile,
       _remoteDelegate = null,
       _parentNodeId = parentNodeId?.trim().isNotEmpty == true
           ? parentNodeId!.trim()
           : null,
       processRunner = processRunner ?? IoProcessRunner(),
       _clock = clock ?? DateTime.now,
       _lastActivityAt = (clock ?? DateTime.now)(),
       _state = SessionSnapshot(
         id: id,
         agentProfileId: profile.id,
         workspacePath: workspacePath,
         title:
             (initialTitle != null &&
                 !SessionSnapshot.isPlaceholderTitle(initialTitle))
             ? initialTitle.trim()
             : null,
         isTitleCustom:
             initialTitle != null &&
             !SessionSnapshot.isPlaceholderTitle(initialTitle),
         parentSessionId: parentSessionId,
         participatingAgentIds: [profile.id],
         bypassPermissions:
             preferredModeId == SessionSnapshot.bypassPermissionsModeId,
         configOptions: SessionConfigCoordinator.projectInitialConfigOptions(
           cachedCapabilities,
           preferredModelId: preferredModelId,
           preferredThoughtLevel: preferredThoughtLevel,
           preferredModeId: preferredModeId,
         ),
         availableCommands: cachedCapabilities?.commands ?? const [],
         activeTierLabel: cachedCapabilities?.tierLabel,
         createdAt: (clock ?? DateTime.now)(),
         updatedAt: (clock ?? DateTime.now)(),
       ) {
    _initCollaborators(
      preferredModelId: preferredModelId,
      preferredThoughtLevel: preferredThoughtLevel,
      preferredModeId: preferredModeId,
    );
    _rustBridge.attachListener();
  }

  /// Restores a persisted session in cold state without launching any process.
  SessionController.restored({
    required SessionSnapshot snapshot,
    required this._profile,
    required this.eventBus,
    this._acpdEngine,
    this._executableOverride,
    this.autoCancelPermissions = false,
    this.onPermissionRequested,
    this.onLiveCapabilities,
    this.onMetadataChanged,
    this.database,
    this.planMcpServer,
    this.browserMcpServer,
    this.shouldAttachBrowserMcp,
    this.extraBrowserMcpConfigs,
    this.computerUseMcpServer,
    this.shouldAttachComputerUseMcp,
    this.localApiServer,
    this.shouldAttachLocalApiMcp,
    this.shouldEnableAutonomousBranching,
    this.hookPipeline,
    this.agentRegistry,
    this.executableOverrideFor,
    this.shouldPersistQueue,
    this.defaultSkillsRegistry,
    this.shellAssistant,
    ProcessRunner? processRunner,
    DateTime Function()? clock,
  }) : _remoteDelegate = null,
       _parentNodeId = null,
       notifyParentOnComplete = false,
       processRunner = processRunner ?? IoProcessRunner(),
       _clock = clock ?? DateTime.now,
       _lastActivityAt =
           snapshot.updatedAt ??
           snapshot.createdAt ??
           (clock ?? DateTime.now)(),
       _state = snapshot.copyWith(
         isColdRestored: true,
         configOptions: AgentAdapterFactory.forProfile(
           _profile,
         ).normalizeConfigOptions(snapshot.configOptions),
       ),
       _entryCounter = snapshot.entriesLoaded
           ? snapshot.entries.length
           : snapshot.persistedEntryCount {
    _initCollaborators(
      preferredModelId: snapshot.currentModelId,
      preferredThoughtLevel: snapshot.thoughtLevelConfigOption?.currentValue,
      preferredModeId: snapshot.currentModeId,
    );
    _rustBridge.attachListener();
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
    required this.eventBus,
    required this._remoteDelegate,
    DateTime Function()? clock,
  }) : _acpdEngine = null,
       _parentNodeId = null,
       notifyParentOnComplete = false,
       autoCancelPermissions = false,
       onPermissionRequested = null,
       onLiveCapabilities = null,
       onMetadataChanged = null,
       database = null,
       planMcpServer = null,
       browserMcpServer = null,
       shouldAttachBrowserMcp = null,
       extraBrowserMcpConfigs = null,
       computerUseMcpServer = null,
       shouldAttachComputerUseMcp = null,
       localApiServer = null,
       shouldAttachLocalApiMcp = null,
       shouldEnableAutonomousBranching = null,
       hookPipeline = null,
       agentRegistry = null,
       executableOverrideFor = null,
       shouldPersistQueue = null,
       defaultSkillsRegistry = null,
       shellAssistant = null,
       processRunner = IoProcessRunner(),
       _clock = clock ?? DateTime.now,
       _lastActivityAt = (clock ?? DateTime.now)(),
       _state = snapshot {
    _initCollaborators(
      preferredModelId: snapshot.currentModelId,
      preferredThoughtLevel: snapshot.thoughtLevelConfigOption?.currentValue,
      preferredModeId: snapshot.currentModeId,
    );
  }

  void _initCollaborators({
    required String? preferredModelId,
    required String? preferredThoughtLevel,
    required String? preferredModeId,
  }) {
    final host = _SessionControllerHost(this);
    _configCoordinator = SessionConfigCoordinator(
      host,
      preferredModelId: preferredModelId,
      preferredThoughtLevel: preferredThoughtLevel,
      preferredModeId: preferredModeId,
    );
    _localShell = SessionLocalShellRunner(host);
    _mainlineReset = SessionMainlineResetHelper(host);
    _branchOrchestrator = SessionBranchOrchestrator(host);
    _branchLifecycle = SessionBranchLifecycle(host);
    _rustBridge = SessionRustRuntimeBridge(host);
    _promptDispatcher = SessionPromptDispatcher(host);
  }

  /// Coalescing window before flushing rapid streaming deltas to SQLite.
  static const Duration _persistDebounceWindow = Duration(milliseconds: 250);

  /// Initial page size loaded when lazily browsing a persisted local session.
  static const int defaultLocalTailPageLimit = 80;

  /// Page size loaded per upward scroll trigger (`loadOlderEntries`).
  static const int olderLocalPageLimit = 60;

  /// Resolves the direct-insert character threshold per ADR 0007 §3.2
  /// (`POLYGLOT_BRANCH_INLINE_MAX_CHARS`, default 2000, compatibility fallback
  /// `POLYGLOT_BRANCH_DIRECT_INSERT_MAX_CHARS`).
  static int resolveDirectInsertMaxChars(int? override) =>
      SessionBranchOrchestrator.resolveDirectInsertMaxChars(override);

  AgentProfile _profile;
  final RemoteSessionDelegate? _remoteDelegate;
  final AcpdSessionBridgePort? _acpdEngine;
  final String? _parentNodeId;
  final bool notifyParentOnComplete;
  DateTime _lastActivityAt;
  String? _executableOverride;

  final bool autoCancelPermissions;
  final ValueChanged<PermissionRequest>? onPermissionRequested;
  final LiveCapabilitiesCallback? onLiveCapabilities;
  final VoidCallback? onMetadataChanged;
  final PolyglotDatabase? database;
  final PolyglotPlanMcpServer? planMcpServer;
  final PolyglotBrowserMcpServer? browserMcpServer;
  final bool Function()? shouldAttachBrowserMcp;
  final Future<List<Map<String, Object?>>> Function()? extraBrowserMcpConfigs;
  final PolyglotComputerUseMcpServer? computerUseMcpServer;
  final bool Function()? shouldAttachComputerUseMcp;
  final PolyglotLocalApiServer? localApiServer;
  final bool Function()? shouldAttachLocalApiMcp;
  final bool Function()? shouldEnableAutonomousBranching;
  final SessionHookPipeline? hookPipeline;
  final AgentRegistry? agentRegistry;
  final String? Function(String agentId)? executableOverrideFor;
  final bool Function()? shouldPersistQueue;
  final SkillCatalogPort? defaultSkillsRegistry;
  final ShellAssistantPort? shellAssistant;
  final AgentStateEventBus eventBus;
  final ProcessRunner processRunner;
  final DateTime Function() _clock;

  late final SessionConfigCoordinator _configCoordinator;
  late final SessionLocalShellRunner _localShell;
  late final SessionMainlineResetHelper _mainlineReset;
  late final SessionBranchOrchestrator _branchOrchestrator;
  late final SessionBranchLifecycle _branchLifecycle;
  late final SessionRustRuntimeBridge _rustBridge;
  late final SessionPromptDispatcher _promptDispatcher;

  SessionSnapshot _state;
  int _entryCounter = 0;
  int _queueCounter = 0;
  int _inFlightOperations = 0;
  bool _disposed = false;
  Future<void>? _closeFuture;
  Timer? _persistDebounceTimer;
  bool? _observedSupportsNativeSteer;

  // ── Public state getters ──────────────────────────────────────────────────

  /// Whether a `resetMainline` operation can currently be undone.
  bool get canUndoMainlineReset => _mainlineReset.canUndoMainlineReset;

  /// Whether this controller mirrors a session hosted on a remote Relay Node.
  bool get isRemoteMirror => _remoteDelegate != null;

  /// Whether this controller executes via embedded Rust `acpd-ffi` Surface 2.
  bool get isRustEngineBacked =>
      _acpdEngine != null && _acpdEngine.isAvailable && _remoteDelegate == null;

  /// Latest Hub Protocol v1 sequence number observed from Rust `AcpdEngine`.
  int get lastRustSeq => _rustBridge.lastRustSeq;

  /// Timestamp of the most recent state change or user interaction on this session.
  DateTime get lastActivityAt => _lastActivityAt;

  /// Whether this session currently holds a live session inside Rust `acpd-core`.
  bool get isConnectedLocally =>
      _remoteDelegate == null && _rustBridge.isRegistered;

  bool get _hasActiveAuxiliaryWork =>
      _state.usage.compactionInProgress ||
      _state.hasPendingSteer ||
      _state.activeBackgroundTasks.isNotEmpty ||
      _state.activeSubagents.isNotEmpty ||
      _state.sideBranches.any((b) => b.turnStatus == BranchTurnStatus.running);

  /// Whether this session is safe to disconnect during idle memory reaping
  /// without interrupting an active turn, approval, goal, side branch,
  /// background task, compaction, steer, or shell run (`ADR 0015`: includes
  /// both quiescent `idle` and stale `error` sessions).
  bool get isEligibleForIdleReap =>
      !_disposed &&
      isConnectedLocally &&
      !_rustBridge.isInitializing &&
      _inFlightOperations == 0 &&
      (_state.status == SessionStatus.idle ||
          _state.status == SessionStatus.error) &&
      !_promptDispatcher.isPromptRpcInFlight &&
      _state.pendingPermission == null &&
      _state.pendingQuestion == null &&
      _state.queuedPrompts.isEmpty &&
      !_hasActiveAuxiliaryWork &&
      !_localShell.hasRunningProcesses &&
      _state.activeGoal?.status != GoalStatus.active;

  /// Whether in-memory transcript entries can be unloaded to a cold header
  /// summary (`entriesLoaded: false`) backed by SQLite (`ADR 0015`).
  bool get isEligibleForColdUnload =>
      !_disposed &&
      _remoteDelegate == null &&
      !isConnectedLocally &&
      !_rustBridge.isInitializing &&
      _inFlightOperations == 0 &&
      _state.entriesLoaded &&
      (_state.status == SessionStatus.idle ||
          _state.status == SessionStatus.error) &&
      !_promptDispatcher.isPromptRpcInFlight &&
      _state.pendingPermission == null &&
      _state.pendingQuestion == null &&
      !_hasActiveAuxiliaryWork &&
      !_localShell.hasRunningProcesses &&
      _state.activeGoal?.status != GoalStatus.active &&
      (database != null || _state.entries.isEmpty);

  /// Number of completed `!cmd` shell executions queued for the next prompt.
  int get pendingShellContextCount => _localShell.pendingShellContextCount;

  /// Active ACP agent profile for this session.
  AgentProfile get profile => _profile;

  /// Executable override currently bound for [profile].
  String? get executableOverride => _executableOverride;

  /// Current immutable snapshot of this session.
  SessionSnapshot get state => _state;

  /// Active cross-session delegation chain for the currently executing turn
  /// (empty for direct human-authored turns).
  List<String> get activeDelegationChain =>
      _promptDispatcher.activeDelegationChain;

  /// Future that completes when the currently in-flight prompt turn settles,
  /// or `null` when idle.
  Future<void>? get activeTurnSettled => _promptDispatcher.activeTurnSettled;

  /// Whether the active connected provider supports native mid-turn steering
  /// (`_session/steering`, ADR-0002).
  bool get supportsNativeSteer =>
      _observedSupportsNativeSteer ??
      _acpdEngine?.observedNativeSteerFor(_profile.id) ??
      (isRustEngineBacked && _profile.providerKind == AgentProviderKind.codex);

  /// Updates the dynamically observed native steering capability from ACP
  /// `initialize` / `node.inventory`.
  void setObservedSupportsNativeSteer(bool supported) {
    if (_observedSupportsNativeSteer == supported) return;
    _observedSupportsNativeSteer = supported;
    notifyListeners();
  }

  /// Updates the activity timestamp (e.g., when the user switches to this tab).
  void touchActivity() {
    _lastActivityAt = _clock();
  }

  Future<T> _runGuardedOperation<T>(Future<T> Function() action) async {
    touchActivity();
    _inFlightOperations++;
    try {
      return await action();
    } finally {
      _inFlightOperations--;
    }
  }

  /// Unloads in-memory entries to a cold header (`entriesLoaded: false`),
  /// flushing dirty state and releasing `PolyglotDatabase._persistedTracks`
  /// without mutating `_lastActivityAt` (`ADR 0015`).
  bool unloadColdEntriesForMemory() {
    if (!isEligibleForColdUnload) return false;
    final db = database;
    if (db != null) {
      if (_persistDebounceTimer != null ||
          (_state.entries.isNotEmpty && !db.hasPersistedTrack(_state.id))) {
        _persistNow();
      }
      db.releaseSessionTrack(_state.id);
    }
    final persistedCount = db != null
        ? db.countSessionEntries(_state.id)
        : _state.entries.length;
    _setRawState(
      _state.copyWith(
        entries: const <TranscriptEntry>[],
        entriesLoaded: false,
        persistedEntryCount: persistedCount,
        totalEntryCount: persistedCount,
        hasMoreBefore: persistedCount > 0,
        clearOldestLoadedSeq: true,
        loadingMoreBefore: false,
        clearLoadMoreError: true,
        isColdRestored: true,
      ),
    );
    _notifyStateChanged();
    return true;
  }

  /// Disconnects the child ACP process and evicts Rust state while preserving
  /// SQLite history and `providerSessions` for Tier-1 `session/resume` (`ADR 0015`).
  Future<bool> disconnectIdleForMemory({bool unloadColdEntries = false}) async {
    if (!isEligibleForIdleReap) return false;
    final disconnectFuture = _rustBridge.disconnectForIdle();
    if (unloadColdEntries && isEligibleForColdUnload) {
      unloadColdEntriesForMemory();
    } else {
      _setRawState(_state.copyWith(isColdRestored: true));
      _notifyStateChanged();
    }
    await disconnectFuture;
    return true;
  }

  /// Updates the mirrored remote snapshot in place (never writes local SQLite).
  void applyRemoteState(SessionSnapshot snapshot, {AgentProfile? profile}) {
    if (_disposed || _remoteDelegate == null) return;
    final prevAgentId = _state.agentProfileId;
    var nextSnapshot = snapshot;
    if (profile != null) {
      _profile = profile;
      if (nextSnapshot.agentProfileId != profile.id) {
        nextSnapshot = nextSnapshot.copyWith(
          agentProfileId: profile.id,
          configOptions: const <ConfigOption>[],
          clearModels: true,
          clearModes: true,
          clearActiveTierLabel: true,
        );
      }
    }
    if (nextSnapshot.agentProfileId != prevAgentId) {
      _configCoordinator.preferredModelId = nextSnapshot.currentModelId;
      _configCoordinator.preferredThoughtLevel =
          nextSnapshot.thoughtLevelConfigOption?.currentValue;
      _configCoordinator.preferredModeId = nextSnapshot.currentModeId;
    }
    _state = nextSnapshot;
    notifyListeners();
  }

  // ── Transcript loading & pagination ───────────────────────────────────────

  /// Hydrates transcript entries from SQLite on demand when this controller
  /// was cold-restored as a lightweight header summary at startup (`O(1)` no-op
  /// once already loaded).
  void ensureEntriesLoaded({bool tailOnly = false}) {
    if (_disposed) return;
    if (_state.entriesLoaded) {
      if (!tailOnly && _state.hasMoreBefore) {
        ensureAllEntriesLoaded();
      }
      return;
    }
    final db = database;
    if (db == null) {
      touchActivity();
      _state = _state.copyWith(entriesLoaded: true);
      notifyListeners();
      return;
    }
    touchActivity();
    if (tailOnly) {
      final page = db.loadSessionEntriesPage(
        _state.id,
        limit: defaultLocalTailPageLimit,
      );
      _entryCounter = page.totalEntryCount;
      _state = _state.copyWith(
        entries: page.entries,
        entriesLoaded: true,
        persistedEntryCount: page.totalEntryCount,
        hasMoreBefore: page.hasMoreBefore,
        oldestLoadedSeq: page.oldestSeq,
        clearOldestLoadedSeq: page.oldestSeq == null,
        totalEntryCount: page.totalEntryCount,
        loadingMoreBefore: false,
        clearLoadMoreError: true,
      );
    } else {
      final loaded = db.loadSessionEntries(_state.id);
      _entryCounter = loaded.length;
      _state = _state.copyWith(
        entries: loaded,
        entriesLoaded: true,
        persistedEntryCount: loaded.length,
        hasMoreBefore: false,
        clearOldestLoadedSeq: true,
        totalEntryCount: loaded.length,
        loadingMoreBefore: false,
        clearLoadMoreError: true,
      );
    }
    notifyListeners();
    if (_state.touchedFiles.isNotEmpty || _state.allDiffs.isNotEmpty) {
      unawaited(refreshTouchedFileStatuses());
    }
  }

  /// Ensures the entire persisted transcript is hydrated in memory before a
  /// write, Rust engine hydration, in-thread search, or export.
  void ensureAllEntriesLoaded() {
    if (_disposed || isRemoteMirror) return;
    if (_state.entriesLoaded && !_state.hasMoreBefore) return;
    final db = database;
    if (db == null) {
      _state = _state.copyWith(
        entriesLoaded: true,
        hasMoreBefore: false,
        clearOldestLoadedSeq: true,
      );
      notifyListeners();
      return;
    }
    final loaded = db.loadSessionEntries(_state.id);
    _entryCounter = loaded.length;
    _state = _state.copyWith(
      entries: loaded,
      entriesLoaded: true,
      persistedEntryCount: loaded.length,
      hasMoreBefore: false,
      clearOldestLoadedSeq: true,
      totalEntryCount: loaded.length,
      loadingMoreBefore: false,
      clearLoadMoreError: true,
    );
    notifyListeners();
    if (_state.touchedFiles.isNotEmpty || _state.allDiffs.isNotEmpty) {
      unawaited(refreshTouchedFileStatuses());
    }
  }

  /// Loads the next older page of transcript entries (from local SQLite for
  /// local sessions, or via `session.entries.page` for remote mirrored
  /// sessions) and prepends them to `state.entries`.
  Future<void> loadOlderEntries({int limit = olderLocalPageLimit}) async {
    if (_disposed || !_state.hasMoreBefore || _state.loadingMoreBefore) return;
    final remote = _remoteDelegate;
    if (remote != null) {
      await remote.onLoadOlderEntries?.call();
      return;
    }
    final db = database;
    if (db == null) return;
    _state = _state.copyWith(loadingMoreBefore: true, clearLoadMoreError: true);
    notifyListeners();
    try {
      final page = db.loadSessionEntriesPage(
        _state.id,
        beforeSeq: _state.oldestLoadedSeq,
        limit: limit,
      );
      if (_disposed) return;
      final existingIds = <String>{
        for (final e in _state.entries)
          if (e.id.isNotEmpty) e.id,
      };
      final prepended = <TranscriptEntry>[
        for (final e in page.entries)
          if (e.id.isEmpty || !existingIds.contains(e.id)) e,
      ];
      final merged = List<TranscriptEntry>.unmodifiable([
        ...prepended,
        ..._state.entries,
      ]);
      _state = _state.copyWith(
        entries: merged,
        hasMoreBefore: page.hasMoreBefore,
        oldestLoadedSeq: page.oldestSeq,
        clearOldestLoadedSeq: page.oldestSeq == null,
        totalEntryCount: page.totalEntryCount,
        persistedEntryCount: page.totalEntryCount,
        loadingMoreBefore: false,
        clearLoadMoreError: true,
      );
      notifyListeners();
    } catch (err) {
      if (_disposed) return;
      _state = _state.copyWith(
        loadingMoreBefore: false,
        loadMoreError: err.toString(),
      );
      notifyListeners();
    }
  }

  /// Requests on-demand detail parts for an expanded remote catalog card
  /// (`ToolCallRow`, `PolyglotThoughtRow`, `LocalShellCard`, or `landedTrace`
  /// item) via `session.entry.detail.get` (`ADR 0007 §4.5`).
  Future<void> requestRemoteEntryDetail(
    String entryId, {
    String? traceEntryId,
    bool forceRetry = false,
  }) async {
    final remote = _remoteDelegate;
    if (_disposed || remote == null) return;
    await remote.onRequestEntryDetail?.call(
      entryId,
      traceEntryId: traceEntryId,
      forceRetry: forceRetry,
    );
  }

  /// Collapses an expanded remote catalog card, immediately stopping any
  /// running-entry detail pull without discarding cached detail bodies.
  void collapseRemoteEntryDetail(String entryId, {String? traceEntryId}) {
    final remote = _remoteDelegate;
    if (_disposed || remote == null) return;
    remote.onCollapseEntryDetail?.call(entryId, traceEntryId: traceEntryId);
  }

  /// Loads the next detail page for an oversized pending remote approval
  /// (`ADR 0007 §4.7`).
  Future<void> loadMoreRemoteApprovalDetail(String approvalId) async {
    final remote = _remoteDelegate;
    if (_disposed || remote == null) return;
    await remote.onLoadMoreApprovalDetail?.call(approvalId);
  }

  /// Fetches consolidated diffs on demand for a remote mirrored session via
  /// `session.diffs.read` when the Review panel is opened (`ADR 0007 §3.2`).
  Future<void> loadRemoteSessionDiffs({bool includeContent = true}) async {
    final remote = _remoteDelegate;
    if (_disposed || remote == null) return;
    await remote.onLoadSessionDiffs?.call(includeContent: includeContent);
  }

  /// Streams raw image bytes for an expanded remote `ImageAssetRef` via the
  /// HTTP binary channel (`GET /v1/nodes/{nodeId}/files/raw`).
  Future<HubRemoteFileBytesResult?> fetchRemoteEntryAssetBytes({
    required String entryId,
    required String assetId,
    String? traceEntryId,
    int? maxWidth,
  }) async {
    final remote = _remoteDelegate;
    if (_disposed || remote == null || remote.onFetchEntryAssetBytes == null) {
      return null;
    }
    return remote.onFetchEntryAssetBytes!(
      entryId: entryId,
      assetId: assetId,
      traceEntryId: traceEntryId,
      maxWidth: maxWidth,
    );
  }

  // ── Internal state & persistence primitives ───────────────────────────────

  String _nextEntryId() => '${_state.id}-entry-${++_entryCounter}';

  String _nextQueueId() => '${_state.id}-queue-${++_queueCounter}';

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

  void _setRawState(SessionSnapshot next) {
    _state = next;
  }

  void _notifyStateChanged() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _updateState(SessionSnapshot next, {bool persist = true}) {
    _state = next;
    _lastActivityAt = _clock();
    if (persist) _persistNow();
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _schedulePersist() {
    if (_disposed || database == null) return;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = Timer(_persistDebounceWindow, () {
      _persistDebounceTimer = null;
      if (!_disposed) _persistNow();
    });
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

  // ── Metadata mutations ────────────────────────────────────────────────────

  /// Applies a live execution plan update pushed directly from Polyglot's
  /// built-in loopback MCP `polyglot_plan:update_plan` tool.
  void applyExternalPlan(List<PlanEntry> entries) {
    if (_disposed || entries.isEmpty) return;
    _updateState(
      _state.copyWith(
        plan: List<PlanEntry>.unmodifiable(entries),
        updatedAt: _clock(),
      ),
    );
  }

  /// Pins or unpins this session in the sidebar & SQLite.
  void setPinned(bool pinned) {
    if (_state.pinned == pinned || _disposed) return;
    _updateState(_state.copyWith(pinned: pinned), persist: false);
    onMetadataChanged?.call();
    database?.setSessionPinned(_state.id, pinned);
    if (isRustEngineBacked && _rustBridge.isRegistered) {
      unawaited(
        _acpdEngine!.updateSession(sessionId: _state.id, pinned: pinned),
      );
    }
  }

  /// Renames this session's display title in memory & SQLite.
  void rename(String title) {
    if (_disposed) return;
    final trimmed = title.trim();
    final currentNow = _clock();
    _updateState(
      _state.copyWith(
        title: trimmed.isEmpty ? null : trimmed,
        clearTitle: trimmed.isEmpty,
        isTitleCustom: trimmed.isNotEmpty,
        updatedAt: currentNow,
      ),
      persist: false,
    );
    onMetadataChanged?.call();
    database?.setSessionTitle(
      _state.id,
      trimmed,
      updatedAtMs: currentNow.millisecondsSinceEpoch,
    );
    if (isRustEngineBacked && _rustBridge.isRegistered && trimmed.isNotEmpty) {
      unawaited(
        _acpdEngine!.updateSession(sessionId: _state.id, title: trimmed),
      );
    }
  }

  /// Associates this session with [workspacePath] (empty string clears folder).
  void setWorkspacePath(String workspacePath) {
    if (_disposed) return;
    final normalized = workspacePath.trim();
    if (_state.workspacePath == normalized) return;
    final currentNow = _clock();
    _updateState(
      _state.copyWith(workspacePath: normalized, updatedAt: currentNow),
      persist: false,
    );
    database?.setSessionWorkspacePath(
      _state.id,
      normalized,
      updatedAtMs: currentNow.millisecondsSinceEpoch,
    );
    if (isRustEngineBacked && _rustBridge.isRegistered) {
      unawaited(
        _acpdEngine!.updateSession(
          sessionId: _state.id,
          workspacePath: normalized,
        ),
      );
    }
  }

  // ── Delegated Rust bridge & local shell operations ────────────────────────

  /// Ensures this session is registered/hydrated in embedded Rust `AcpdEngine`.
  Future<void> ensureRustEngineHydrated({bool forceReconnect = false}) =>
      _rustBridge.ensureHydrated(forceReconnect: forceReconnect);

  /// Registers or hydrates this session inside embedded Rust `AcpdEngine`
  /// (or triggers remote reconnect for mirrored sessions).
  Future<void> connect({bool manualRetry = false}) =>
      _rustBridge.connect(manualRetry: manualRetry);

  /// Requests termination of an in-flight inline `!cmd` / `!!cmd` process.
  bool cancelLocalShellCommand(String entryId) =>
      _localShell.cancelLocalShellCommand(entryId);

  /// Probes the local filesystem for every unique file path referenced by
  /// [SessionSnapshot.touchedFiles] and [SessionSnapshot.allDiffs].
  Future<void> refreshTouchedFileStatuses() =>
      _localShell.refreshTouchedFileStatuses();

  /// Runs a local shell command directly from the composer (`!cmd` or `!!cmd`)
  /// without triggering an immediate ACP agent turn.
  Future<LocalShellEntry?> runLocalShellCommand(
    String rawCommand, {
    required bool sharedWithAgent,
    Duration timeout = SessionLocalShellRunner.defaultShellTimeout,
  }) => _localShell.runLocalShellCommand(
    rawCommand,
    sharedWithAgent: sharedWithAgent,
    timeout: timeout,
  );

  // ── Delegated prompt, queue, steer, goal, switch, compaction, approvals ───

  /// Sends a user prompt (plus optional image/`@` file/folder attachments) via
  /// embedded Rust `AcpdEngine` (or [RemoteSessionDelegate] when mirrored).
  Future<void> sendPrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    String? systemPrefix,
    SkillCatalogPort? skillsRegistry,
    bool isSteered = false,
    String? sourceNodeId,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String> delegationChain = const [],
    bool? notifyParentOnComplete,
    String? dispatchId,
    String? senderDeviceName,
    HostTurnMeta? turnMeta,
  }) => _promptDispatcher.sendPrompt(
    text,
    attachments: attachments,
    systemPrefix: systemPrefix,
    skillsRegistry: skillsRegistry,
    isSteered: isSteered,
    sourceNodeId: sourceNodeId,
    sourceSessionId: sourceSessionId,
    sourceSessionTitle: sourceSessionTitle,
    delegationChain: delegationChain,
    notifyParentOnComplete: notifyParentOnComplete,
    dispatchId: dispatchId,
    senderDeviceName: senderDeviceName,
    turnMeta: turnMeta,
  );

  /// Appends a prompt into this session's non-blocking FIFO queue inside Rust
  /// `AcpdEngine` (or forwards `dispatchMode: 'enqueue'` for remote sessions).
  QueuedPromptItem? enqueuePrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    String? workflowModeName,
    SkillCatalogPort? skillsRegistry,
    String? sourceNodeId,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String> delegationChain = const [],
    bool? notifyParentOnComplete,
    String? dispatchId,
  }) => _promptDispatcher.enqueuePrompt(
    text,
    attachments: attachments,
    workflowModeName: workflowModeName,
    skillsRegistry: skillsRegistry,
    sourceNodeId: sourceNodeId,
    sourceSessionId: sourceSessionId,
    sourceSessionTitle: sourceSessionTitle,
    delegationChain: delegationChain,
    notifyParentOnComplete: notifyParentOnComplete,
    dispatchId: dispatchId,
  );

  /// Updates an existing queued prompt in place.
  void updateQueuedPrompt(
    String id, {
    required String text,
    List<ComposerAttachment>? attachments,
    String? workflowModeName,
    bool clearWorkflowMode = false,
  }) => _promptDispatcher.updateQueuedPrompt(
    id,
    text: text,
    attachments: attachments,
    workflowModeName: workflowModeName,
    clearWorkflowMode: clearWorkflowMode,
  );

  /// Removes a single queued prompt by [id].
  void removeQueuedPrompt(String id) =>
      _promptDispatcher.removeQueuedPrompt(id);

  /// Clears all queued prompts for this session.
  void clearQueuedPrompts() => _promptDispatcher.clearQueuedPrompts();

  /// Manually pauses auto-draining of queued prompts.
  void pauseQueue([
    PromptQueuePauseReason reason = PromptQueuePauseReason.manual,
  ]) => _promptDispatcher.pauseQueue(reason);

  /// Resumes a paused prompt queue inside Rust `AcpdEngine` (or remote Node).
  Future<void> resumeQueue({SkillCatalogPort? skillsRegistry}) =>
      _promptDispatcher.resumeQueue(skillsRegistry: skillsRegistry);

  /// Dispatches a prompt immediately even while a turn is running (ADR-0002).
  Future<void> instantSendPrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    SkillCatalogPort? skillsRegistry,
    Duration cancelSettleTimeout =
        SessionPromptDispatcher.defaultCancelSettleTimeout,
    String? senderDeviceName,
    bool forceInterrupt = false,
  }) => _promptDispatcher.instantSendPrompt(
    text,
    attachments: attachments,
    skillsRegistry: skillsRegistry,
    cancelSettleTimeout: cancelSettleTimeout,
    senderDeviceName: senderDeviceName,
    forceInterrupt: forceInterrupt,
  );

  /// Escalates a buffered Tier-2 tool-boundary steer into an immediate hard
  /// interrupt (`forceInterrupt: true`).
  Future<void> forceInterruptSteer() => _promptDispatcher.forceInterruptSteer();

  /// Sends a live autonomous goal control command (`pause`, `resume`, `clear`,
  /// `set`) via Rust `AcpdEngine`.
  Future<void> controlGoal(
    String action, {
    String? objective,
    int? tokenBudget,
  }) => _promptDispatcher.controlGoal(
    action,
    objective: objective,
    tokenBudget: tokenBudget,
  );

  /// Switches this conversation to another ACP provider mid-thread.
  Future<void> switchProvider({
    required AgentProfile targetProfile,
    String? targetModelId,
    String? targetThoughtLevel,
    String? targetModeId,
    String? executableOverride,
    AgentCapabilityProfile? cachedCapabilities,
  }) => _promptDispatcher.switchProvider(
    targetProfile: targetProfile,
    targetModelId: targetModelId,
    targetThoughtLevel: targetThoughtLevel,
    targetModeId: targetModeId,
    executableOverride: executableOverride,
    cachedCapabilities: cachedCapabilities,
  );

  /// Cancels the currently running turn via `prompt.cancel`.
  void cancelTurn() => _promptDispatcher.cancelTurn();

  /// Cancels a single detached background task via `session.background_task.cancel`
  /// without disturbing the active foreground turn (`TD-002b`).
  Future<void> cancelBackgroundTask(String taskId) =>
      _promptDispatcher.cancelBackgroundTask(taskId);

  /// Triggers unified session compaction (`session.compact`, `ADR 0009 v2`).
  Future<void> compactSession({String? instructions}) =>
      _promptDispatcher.compactSession(instructions: instructions);

  /// Resolves an active `session/request_permission` prompt.
  void respondToPermission(PermissionOutcome outcome) =>
      _promptDispatcher.respondToPermission(outcome);

  /// Submits answers for the active [SessionSnapshot.pendingQuestion].
  Future<void> submitQuestionAnswers(
    Map<String, UserQuestionAnswer> answers,
  ) => _promptDispatcher.submitQuestionAnswers(answers);

  /// Dismisses (`decline: false`) or declines (`decline: true`) the active
  /// [SessionSnapshot.pendingQuestion].
  void dismissPendingQuestion({bool decline = false}) =>
      _promptDispatcher.dismissPendingQuestion(decline: decline);

  // ── Delegated mainline reset & ADR 0007 side-branch orchestration ─────────

  /// Resets the session's linear mainline to [anchorEntryId] (ADR 0007).
  Future<MainlineResetOutcome?> resetMainline(
    String anchorEntryId, {
    bool includeAnchor = false,
    String? reason,
  }) => _mainlineReset.resetMainline(
    anchorEntryId,
    includeAnchor: includeAnchor,
    reason: reason,
  );

  /// Reverts the most recent [resetMainline] tombstone cascade (ADR 0007).
  Future<bool> undoLastMainlineReset() =>
      _mainlineReset.undoLastMainlineReset();

  /// Collects branch-safe MCP server configs and proxy env overrides.
  Future<BranchRuntimeOverrides> collectBranchRuntimeOverrides({
    bool readOnly = true,
  }) => _branchOrchestrator.collectBranchRuntimeOverrides(readOnly: readOnly);

  /// Triggers terminal upstream disposal for a side branch (ADR 0007).
  Future<void> disposeBranch({
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  }) => _branchLifecycle.disposeBranch(
    branchId: branchId,
    agentProfileId: agentProfileId,
    reason: reason,
  );

  /// Fans out a single prompt across one or more target models in parallel.
  Future<List<SideBranch>> broadcastPrompt({
    required String prompt,
    required List<BranchTargetSpec> targets,
    String? anchorEntryId,
    bool autoLand = false,
    BranchReturnPolicy? returnPolicy,
    int? maxRounds,
    int fanoutDepth = 0,
    int? directInsertMaxChars,
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
  }) => _branchOrchestrator.broadcastPrompt(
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

  /// Forks a single attached side branch from [anchorEntryId].
  Future<SideBranch?> forkBranch({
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
  }) => _branchOrchestrator.forkBranch(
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

  /// Lands an active side branch back onto canonical `main`.
  Future<BranchLandOutcome?> landBranch({
    required String branchId,
    String? summaryText,
    int? directInsertMaxChars,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String? replaceSummaryEntryId,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization = false,
  }) => _branchOrchestrator.landBranch(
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

  /// Atomically lands multiple side branches onto `main` in caller order.
  Future<BranchLandBatchOutcome?> landBranches({
    required List<String> branchIds,
    bool switchAdopted = false,
    Map<String, String>? summaryTexts,
    int? directInsertMaxChars,
    bool disposeUpstream = true,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization = false,
  }) => _branchOrchestrator.landBranches(
    branchIds: branchIds,
    switchAdopted: switchAdopted,
    summaryTexts: summaryTexts,
    directInsertMaxChars: directInsertMaxChars,
    disposeUpstream: disposeUpstream,
    landedBy: landedBy,
    mergeGroupId: mergeGroupId,
    skipSummarization: skipSummarization,
  );

  /// Cancels an in-flight turn on a single side branch without interrupting `main`.
  Future<bool> cancelBranch({required String branchId}) =>
      _branchLifecycle.cancelBranch(branchId: branchId);

  /// Soft-prunes a side branch and triggers terminal upstream disposal.
  Future<bool> pruneBranch({
    required String branchId,
    BranchDisposalReason reason = BranchDisposalReason.pruned,
  }) => _branchLifecycle.pruneBranch(branchId: branchId, reason: reason);

  /// Pull-on-demand mainline delta, sibling summaries, and optional peer read.
  Future<BranchPeekResult> peekBranch({
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) => _branchLifecycle.peekBranch(
    branchId: branchId,
    sinceEntryId: sinceEntryId,
    includeSiblingSummaries: includeSiblingSummaries,
    readBranchId: readBranchId,
  );

  /// Sends an interactive multi-turn follow-up prompt inside a side branch.
  Future<bool> sendBranchPrompt({
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) => _branchLifecycle.sendBranchPrompt(
    branchId: branchId,
    prompt: prompt,
    bypassPermissions: bypassPermissions,
  );

  /// Updates Turn Graph curation metadata (title, pinned, tags) on a side branch.
  Future<bool> updateBranch({
    required String branchId,
    String? title,
    bool? pinned,
    List<String>? tags,
  }) => _branchLifecycle.updateBranch(
    branchId: branchId,
    title: title,
    pinned: pinned,
    tags: tags,
  );

  /// Restores a previously pruned (`detached`) side branch and its entries.
  Future<bool> restoreBranch({required String branchId}) =>
      _branchLifecycle.restoreBranch(branchId: branchId);

  // ── Delegated config & compaction policy coordination ─────────────────────

  /// Syncs the active model's compaction policy into Rust `acpd-core` (`ADR 0009 v2`).
  Future<void> syncActiveCompactionPolicy({
    String? modelIdOverride,
    bool allowColdHydrate = false,
  }) => _configCoordinator.syncActiveCompactionPolicy(
    modelIdOverride: modelIdOverride,
    allowColdHydrate: allowColdHydrate,
  );

  /// Pushes updated dual-track compaction policy into live Rust `acpd-core`.
  Future<void> syncCompactionPolicy(Map<String, Object?> policyJson) =>
      _configCoordinator.syncCompactionPolicy(policyJson);

  /// Pushes updated opt-in protocol `hookSubscriptions` into live Rust
  /// `acpd-core` when user/workspace `hooks.json` changes (`ADR 0008 M3`).
  Future<void> syncHookSubscriptions() => _rustBridge.syncHookSubscriptions();

  /// Updates an ACP session configuration option (`model`, `thought_level`,
  /// `speed`, `mode`, `collaboration_mode`).
  Future<bool> setConfigOption(
    String configId,
    String value, {
    AgentCapabilityProfile? cachedCapabilities,
  }) => _configCoordinator.setConfigOption(
    configId,
    value,
    cachedCapabilities: cachedCapabilities,
  );

  /// Switches the active model.
  Future<void> selectModel(
    String modelId, {
    AgentCapabilityProfile? cachedCapabilities,
  }) => _configCoordinator.selectModel(
    modelId,
    cachedCapabilities: cachedCapabilities,
  );

  /// Switches the active model's thinking effort (`low`, `medium`, `high`, ...).
  Future<void> selectThoughtLevel(String level) =>
      _configCoordinator.selectThoughtLevel(level);

  /// Toggles fast / priority speed mode when advertised.
  Future<void> setFastMode(bool enabled) =>
      _configCoordinator.setFastMode(enabled);

  /// Toggles Codex's separate `collaboration_mode` (`Default` vs `Plan`).
  Future<void> setCollaborationPlanMode(bool enabled) =>
      _configCoordinator.setCollaborationPlanMode(enabled);

  /// Switches the active execution mode (`default`, `accept-edits`,
  /// `bypass-permissions`, `plan`, ...).
  Future<void> selectMode(String modeId) =>
      _configCoordinator.selectMode(modeId);

  // ── Teardown ──────────────────────────────────────────────────────────────

  /// Disconnects (or deletes) the Rust session and cleans up subscriptions and local shell processes.
  ///
  /// Idempotent: concurrent or repeated callers share the same teardown future
  /// and await bounded Rust `session.disconnect` / `session.delete` completion
  /// before returning.
  Future<void> close({bool deleteInEngine = false}) {
    final existing = _closeFuture;
    if (existing != null) return existing;
    if (_persistDebounceTimer != null) {
      _persistNow();
    }
    _disposed = true;
    _localShell.dispose();
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    _promptDispatcher.completeActiveTurnSettled();
    planMcpServer?.unregisterSession(_state.id);
    database?.releaseSessionTrack(_state.id);
    eventBus.removeSession(_state.id);
    final future = _rustBridge.close(deleteInEngine: deleteInEngine);
    _closeFuture = future;
    return future;
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}

/// Private adapter exposing [SessionRuntimeHost] to `session/runtime/*`
/// collaborators without widening [SessionController]'s public API.
final class _SessionControllerHost implements SessionRuntimeHost {
  _SessionControllerHost(this._c);

  final SessionController _c;

  @override
  SessionSnapshot get state => _c._state;

  @override
  void setRawState(SessionSnapshot next) => _c._setRawState(next);

  @override
  void updateState(SessionSnapshot next, {bool persist = true}) =>
      _c._updateState(next, persist: persist);

  @override
  void persistNow() => _c._persistNow();

  @override
  void schedulePersist() => _c._schedulePersist();

  @override
  void notifyStateChanged() => _c._notifyStateChanged();

  @override
  void touchActivity() => _c.touchActivity();

  @override
  Future<T> runGuardedOperation<T>(Future<T> Function() action) =>
      _c._runGuardedOperation(action);

  @override
  AgentProfile get profile => _c._profile;
  @override
  set profile(AgentProfile value) => _c._profile = value;

  @override
  String? get executableOverride => _c._executableOverride;
  @override
  set executableOverride(String? value) => _c._executableOverride = value;

  @override
  bool get isDisposed => _c._disposed;

  @override
  bool get isRemoteMirror => _c.isRemoteMirror;

  @override
  bool get isRustEngineBacked => _c.isRustEngineBacked;

  @override
  bool get isRustSessionRegistered => _c._rustBridge.isRegistered;

  @override
  RemoteSessionDelegate? get remoteDelegate => _c._remoteDelegate;

  @override
  String? get parentNodeId => _c._parentNodeId;

  @override
  bool get notifyParentOnComplete => _c.notifyParentOnComplete;

  @override
  AcpdSessionBridgePort? get acpdEngine => _c._acpdEngine;

  @override
  ProcessRunner get processRunner => _c.processRunner;

  @override
  AgentStateEventBus get eventBus => _c.eventBus;

  @override
  AgentRegistry? get agentRegistry => _c.agentRegistry;

  @override
  String? Function(String agentId)? get executableOverrideFor =>
      _c.executableOverrideFor;

  @override
  SkillCatalogPort? get defaultSkillsRegistry => _c.defaultSkillsRegistry;

  @override
  ShellAssistantPort? get shellAssistant => _c.shellAssistant;

  @override
  PolyglotPlanMcpServer? get planMcpServer => _c.planMcpServer;

  @override
  PolyglotBrowserMcpServer? get browserMcpServer => _c.browserMcpServer;

  @override
  bool Function()? get shouldAttachBrowserMcp => _c.shouldAttachBrowserMcp;

  @override
  Future<List<Map<String, Object?>>> Function()? get extraBrowserMcpConfigs =>
      _c.extraBrowserMcpConfigs;

  @override
  PolyglotComputerUseMcpServer? get computerUseMcpServer =>
      _c.computerUseMcpServer;

  @override
  bool Function()? get shouldAttachComputerUseMcp =>
      _c.shouldAttachComputerUseMcp;

  @override
  PolyglotLocalApiServer? get localApiServer => _c.localApiServer;

  @override
  bool Function()? get shouldAttachLocalApiMcp => _c.shouldAttachLocalApiMcp;

  @override
  bool Function()? get shouldEnableAutonomousBranching =>
      _c.shouldEnableAutonomousBranching;

  @override
  SessionHookPipeline? get hookPipeline => _c.hookPipeline;

  @override
  bool get autoCancelPermissions => _c.autoCancelPermissions;

  @override
  ValueChanged<PermissionRequest>? get onPermissionRequested =>
      _c.onPermissionRequested;

  @override
  LiveCapabilitiesCallback? get onLiveCapabilities => _c.onLiveCapabilities;

  @override
  VoidCallback? get onMetadataChanged => _c.onMetadataChanged;

  @override
  String? get preferredModelId => _c._configCoordinator.preferredModelId;
  @override
  set preferredModelId(String? value) =>
      _c._configCoordinator.preferredModelId = value;

  @override
  String? get preferredThoughtLevel =>
      _c._configCoordinator.preferredThoughtLevel;
  @override
  set preferredThoughtLevel(String? value) =>
      _c._configCoordinator.preferredThoughtLevel = value;

  @override
  String? get preferredModeId => _c._configCoordinator.preferredModeId;
  @override
  set preferredModeId(String? value) =>
      _c._configCoordinator.preferredModeId = value;

  @override
  DateTime now() => _c._clock();

  @override
  String nextEntryId() => _c._nextEntryId();

  @override
  String nextQueueId() => _c._nextQueueId();

  @override
  String resolveEffectiveCwd() => _c._resolveEffectiveCwd();

  @override
  void ensureEntriesLoaded({bool tailOnly = false}) =>
      _c.ensureEntriesLoaded(tailOnly: tailOnly);

  @override
  Future<void> ensureRustEngineHydrated({bool forceReconnect = false}) =>
      _c.ensureRustEngineHydrated(forceReconnect: forceReconnect);

  @override
  Future<RustRuntimeOverrides> collectRustRuntimeOverrides() =>
      _c._rustBridge.collectRustRuntimeOverrides();

  @override
  Future<BranchRuntimeOverrides> collectBranchRuntimeOverrides({
    bool readOnly = true,
  }) => _c.collectBranchRuntimeOverrides(readOnly: readOnly);

  @override
  String buildMainlineBranchSystemInstruction() =>
      _c._branchOrchestrator.buildMainlineBranchSystemInstruction();

  @override
  Future<void> ensureTargetProfilesRegistered(
    Iterable<String> agentProfileIds,
  ) => _c._branchOrchestrator.ensureTargetProfilesRegistered(agentProfileIds);

  @override
  void reportEngineUnavailable() => _c._rustBridge.reportEngineUnavailable();

  @override
  void applyRustApplyResult(HubSessionApplyResult res) =>
      _c._rustBridge.applyRustApplyResult(res);

  @override
  void applyExternalPlan(List<PlanEntry> entries) =>
      _c.applyExternalPlan(entries);

  @override
  Future<void> refreshTouchedFileStatuses() => _c.refreshTouchedFileStatuses();

  @override
  void onTurnSettledFromRust() => _c._promptDispatcher.onTurnSettledFromRust();

  @override
  Map<String, Object?>? resolvedCompactionPolicyJson({
    String? modelIdOverride,
    bool allowFallbackToState = true,
  }) => _c._configCoordinator.resolvedCompactionPolicyJson(
    modelIdOverride: modelIdOverride,
    allowFallbackToState: allowFallbackToState,
  );

  @override
  Future<void> syncActiveCompactionPolicy({
    String? modelIdOverride,
    bool allowColdHydrate = false,
  }) => _c.syncActiveCompactionPolicy(
    modelIdOverride: modelIdOverride,
    allowColdHydrate: allowColdHydrate,
  );

  @override
  Future<void> applyPreferredDefaults() =>
      _c._configCoordinator.applyPreferredDefaults();

  @override
  Future<void> selectModel(
    String modelId, {
    AgentCapabilityProfile? cachedCapabilities,
  }) => _c.selectModel(modelId, cachedCapabilities: cachedCapabilities);

  @override
  Future<void> selectMode(String modeId) => _c.selectMode(modeId);

  @override
  Future<void> setCollaborationPlanMode(bool enabled) =>
      _c.setCollaborationPlanMode(enabled);

  @override
  void respondToPermission(PermissionOutcome outcome) =>
      _c.respondToPermission(outcome);

  @override
  List<LocalShellEntry> takePendingShellContext() =>
      _c._localShell.takePendingShellContext();

  @override
  void restorePendingShellContext(List<LocalShellEntry> entries) =>
      _c._localShell.restorePendingShellContext(entries);

  @override
  String? takePendingFirstPromptHookPrefix() =>
      _c._rustBridge.takePendingFirstPromptHookPrefix();

  @override
  void restorePendingFirstPromptHookPrefix(String prefix) =>
      _c._rustBridge.restorePendingFirstPromptHookPrefix(prefix);

  @override
  Future<void> disposeBranch({
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  }) => _c.disposeBranch(
    branchId: branchId,
    agentProfileId: agentProfileId,
    reason: reason,
  );
}
