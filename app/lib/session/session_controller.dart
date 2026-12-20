import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../agents/agent_adapter.dart';
import '../agents/agent_error.dart';
import '../agents/agent_profile.dart';
import '../agents/agent_registry.dart';
import '../agents/composer_attachment.dart';
import '../infra/app_paths.dart';
import '../infra/hub_protocol.dart';
import '../infra/hub_sync.dart';
import '../infra/log_buffer.dart';
import '../infra/platform_browser.dart';
import '../infra/polyglot_browser_mcp_server.dart';
import '../infra/polyglot_cu_mcp_server.dart';
import '../infra/polyglot_local_api_server.dart';
import '../infra/polyglot_plan_mcp_server.dart';
import '../infra/process_output_decoder.dart';
import '../infra/process_runner.dart';
import 'agent_state_event.dart';
import 'hub_session_mapper.dart';
import 'polyglot_db.dart';
import 'session_ports.dart';
import 'skill_models.dart';
import 'slash_command_catalog.dart';
import 'transcript_models.dart';
import 'user_question.dart';

export 'session_ports.dart'
    show
        PolyglotStorageStats,
        TranscriptSearchHit,
        kSearchHighlightEnd,
        kSearchHighlightStart;

/// Summary returned by [SessionController.resetMainline] describing the
/// cascading tombstones applied and the newly advanced `mainlineEpoch`.
final class MainlineResetOutcome {
  const MainlineResetOutcome({
    required this.anchorEntryId,
    required this.previousEpoch,
    required this.mainlineEpoch,
    required this.detachedEntryIds,
    required this.detachedBranchIds,
    this.unlandedBranchIds = const <String>[],
    this.noOp = false,
  });

  final String anchorEntryId;
  final int previousEpoch;
  final int mainlineEpoch;
  final List<String> detachedEntryIds;
  final List<String> detachedBranchIds;

  /// Surviving branches reverted from `landed` -> `active` because their
  /// mainline `summaryEntryId` was detached by this reset (`#14`).
  final List<String> unlandedBranchIds;

  /// `true` when no entries or branches were affected and epoch/undo state
  /// remained untouched (`#15`).
  final bool noOp;
}

typedef _BranchResetBackup = ({
  SideBranchStatus status,
  int? detachedAtEpoch,
  String? summaryEntryId,
  DateTime? landedAt,
  BranchLandedBy? landedBy,
  String? mergeGroupId,
});

final class _MainlineResetUndoRecord {
  const _MainlineResetUndoRecord({
    required this.previousEpoch,
    required this.resetEpoch,
    required this.detachedEntryIds,
    required this.previousBranchStates,
    required this.previousAffinities,
    required this.previousHandles,
    required this.previousAcpSessionId,
  });

  final int previousEpoch;
  final int resetEpoch;
  final Set<String> detachedEntryIds;
  final Map<String, _BranchResetBackup> previousBranchStates;
  final Map<String, ProviderSessionAffinity> previousAffinities;
  final List<BranchHandle> previousHandles;
  final String? previousAcpSessionId;
}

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
    this.onRespondToQuestion,
    required this.onSetConfigOption,
    this.onSwitchProvider,
    this.onCompactSession,
    this.onControlQueue,
    this.onRunShellCommand,
    this.onLoadOlderEntries,
    this.onReconnect,
    this.getLocalNodeId,
    this.getLocalDeviceName,
    this.onResetMainline,
    this.onUndoMainlineReset,
    this.onDisposeBranch,
    this.onBroadcastPrompt,
    this.onForkBranch,
    this.onLandBranch,
    this.onLandBranches,
    this.onPruneBranch,
    this.onPeekBranch,
    this.onSendBranchPrompt,
    this.onCancelBranch,
    this.onUpdateBranch,
    this.onRestoreBranch,
  });

  final String nodeId;
  final String remoteSessionId;
  final Future<void> Function(
    String text, {
    String dispatchMode,
    List<ComposerAttachment> attachments,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt,
  })
  onSendPrompt;
  final VoidCallback onCancelTurn;
  final void Function(PermissionOutcome outcome) onRespondToPermission;
  final void Function(HubApprovalOutcome outcome)? onRespondToQuestion;
  final Future<bool> Function({
    String? configId,
    String? value,
    String? modelId,
    String? modeId,
  })
  onSetConfigOption;
  final Future<void> Function({
    required String targetAgentId,
    String? targetModelId,
    String? targetThoughtLevel,
    String? targetModeId,
  })?
  onSwitchProvider;
  final Future<void> Function({String? instructions})? onCompactSession;
  final Future<void> Function({
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  })?
  onControlQueue;
  final Future<void> Function(String command, {required bool sharedWithAgent})?
  onRunShellCommand;
  final Future<void> Function()? onLoadOlderEntries;
  final VoidCallback? onReconnect;
  final String? Function()? getLocalNodeId;
  final String? Function()? getLocalDeviceName;
  final Future<MainlineResetOutcome?> Function(
    String anchorEntryId, {
    bool includeAnchor,
    String? reason,
  })?
  onResetMainline;
  final Future<bool> Function()? onUndoMainlineReset;
  final Future<void> Function({
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  })?
  onDisposeBranch;
  final Future<List<SideBranch>> Function({
    required String prompt,
    required List<BranchTargetSpec> targets,
    String? anchorEntryId,
    bool autoLand,
    BranchReturnPolicy? returnPolicy,
    int? maxRounds,
    int fanoutDepth,
    int? directInsertMaxChars,
    List<ComposerAttachment> attachments,
  })?
  onBroadcastPrompt;
  final Future<SideBranch?> Function({
    required String anchorEntryId,
    required String agentProfileId,
    String? prompt,
    String? title,
    String? worktreePath,
    bool bypassPermissions,
    bool autoLand,
    BranchReturnPolicy? returnPolicy,
    Map<String, String>? configOverrides,
    int fanoutDepth,
  })?
  onForkBranch;
  final Future<BranchLandOutcome?> Function({
    required String branchId,
    String? summaryText,
    int? directInsertMaxChars,
    bool disposeUpstream,
    bool switchAdopted,
    String? replaceSummaryEntryId,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization,
  })?
  onLandBranch;
  final Future<BranchLandBatchOutcome?> Function({
    required List<String> branchIds,
    bool switchAdopted,
    Map<String, String>? summaryTexts,
    int? directInsertMaxChars,
    bool disposeUpstream,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization,
  })?
  onLandBranches;
  final Future<bool> Function({
    required String branchId,
    BranchDisposalReason reason,
  })?
  onPruneBranch;
  final Future<BranchPeekResult> Function({
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries,
    String? readBranchId,
  })?
  onPeekBranch;
  final Future<bool> Function({
    required String branchId,
    required String prompt,
    bool bypassPermissions,
  })?
  onSendBranchPrompt;
  final Future<bool> Function({required String branchId})? onCancelBranch;
  final Future<bool> Function({
    required String branchId,
    String? title,
    bool? pinned,
    List<String>? tags,
  })?
  onUpdateBranch;
  final Future<bool> Function({required String branchId})? onRestoreBranch;
}

/// Controls a single Polyglot conversation session over Polyglot Node/Hub
/// Protocol v1:
/// - Local Desktop sessions execute strictly in embedded Rust `acpd-ffi`
///   Surface 2 (`acpd_engine_*`), while Flutter owns SQLite (`polyglot.db`),
///   inline local shell (`!cmd`/`!!cmd`), file status probing, and loopback
///   Desktop MCP servers.
/// - Remote mirrored sessions route identically through [RemoteSessionDelegate].
final class SessionController extends ChangeNotifier {
  SessionController({
    required String id,
    required AgentProfile profile,
    required String workspacePath,
    required this._eventBus,
    this._acpdEngine,
    this._executableOverride,
    this.autoCancelPermissions = false,
    this._preferredModelId,
    this._preferredThoughtLevel,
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
    this.agentRegistry,
    this.executableOverrideFor,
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
         configOptions: _projectInitialConfigOptions(
           cachedCapabilities,
           preferredModelId: _preferredModelId,
           preferredThoughtLevel: _preferredThoughtLevel,
           preferredModeId: preferredModeId,
         ),
         availableCommands: cachedCapabilities?.commands ?? const [],
         activeTierLabel: cachedCapabilities?.tierLabel,
         createdAt: (clock ?? DateTime.now)(),
         updatedAt: (clock ?? DateTime.now)(),
       ) {
    if (isRustEngineBacked) {
      _acpdEngine!.registerSessionListener(_state.id, _handleRustEngineEvent);
    }
  }

  /// Restores a persisted session in cold state without launching any process.
  SessionController.restored({
    required SessionSnapshot snapshot,
    required this._profile,
    required this._eventBus,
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
    this.agentRegistry,
    this.executableOverrideFor,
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
       _lastActivityAt =
           snapshot.updatedAt ??
           snapshot.createdAt ??
           (clock ?? DateTime.now)(),
       _state = snapshot.copyWith(
         isColdRestored: true,
         configOptions: AgentAdapterFactory.forProfile(_profile)
             .normalizeConfigOptions(snapshot.configOptions),
       ),
       _entryCounter = snapshot.entriesLoaded
           ? snapshot.entries.length
           : snapshot.persistedEntryCount {
    if (isRustEngineBacked) {
      _acpdEngine!.registerSessionListener(_state.id, _handleRustEngineEvent);
    }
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
  }) : _acpdEngine = null,
       _preferredModelId = snapshot.currentModelId,
       _preferredThoughtLevel = snapshot.thoughtLevelConfigOption?.currentValue,
       _preferredModeId = snapshot.currentModeId,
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
       agentRegistry = null,
       executableOverrideFor = null,
       shouldPersistQueue = null,
       defaultSkillsRegistry = null,
       shellAssistant = null,
       _processRunner = IoProcessRunner(),
       _clock = clock ?? DateTime.now,
       _lastActivityAt = (clock ?? DateTime.now)(),
       _state = snapshot;

  static const Duration _persistDebounceWindow = Duration(milliseconds: 250);

  AgentProfile _profile;
  final RemoteSessionDelegate? _remoteDelegate;
  final AcpdSessionBridgePort? _acpdEngine;
  bool _rustSessionRegistered = false;
  Future<void>? _rustSessionInitFuture;
  final SessionSyncTracker _rustSyncTracker = SessionSyncTracker();
  DateTime _lastActivityAt;
  String? _executableOverride;
  String? _preferredModelId;
  String? _preferredThoughtLevel;
  String? _preferredModeId;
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
  final AgentRegistry? agentRegistry;
  final String? Function(String agentId)? executableOverrideFor;
  final bool Function()? shouldPersistQueue;
  final SkillCatalogPort? defaultSkillsRegistry;
  final ShellAssistantPort? shellAssistant;
  final AgentStateEventBus _eventBus;
  final ProcessRunner _processRunner;
  final DateTime Function() _clock;

  SessionSnapshot _state;
  Completer<void>? _activeTurnSettled;
  List<String> _activeDelegationChain = const <String>[];
  int _entryCounter = 0;
  int _queueCounter = 0;
  bool _disposed = false;
  bool _promptRpcInFlight = false;
  Timer? _persistDebounceTimer;
  int _fileStatusRefreshSeq = 0;
  _MainlineResetUndoRecord? _lastMainlineResetUndo;
  bool _engineCanUndoMainlineReset = false;

  /// Whether a `resetMainline` operation can currently be undone.
  bool get canUndoMainlineReset =>
      _lastMainlineResetUndo != null || _engineCanUndoMainlineReset;

  /// Completed `!cmd` local shell entries buffered to be injected automatically
  /// on the very next outgoing prompt (`!!cmd` entries never enter this list).
  final List<LocalShellEntry> _pendingShellContextEntries = <LocalShellEntry>[];
  final Map<String, ManagedProcess> _runningShellProcesses =
      <String, ManagedProcess>{};
  final Set<String> _cancelledShellEntryIds = <String>{};

  /// Whether this controller mirrors a session hosted on a remote Relay Node.
  bool get isRemoteMirror => _remoteDelegate != null;

  /// Whether this controller executes via embedded Rust `acpd-ffi` Surface 2.
  bool get isRustEngineBacked =>
      _acpdEngine != null && _acpdEngine.isAvailable && _remoteDelegate == null;

  /// Latest Hub Protocol v1 sequence number observed from Rust `AcpdEngine`.
  int get lastRustSeq => _rustSyncTracker.lastSeq;

  /// Timestamp of the most recent state change or user interaction on this session.
  DateTime get lastActivityAt => _lastActivityAt;

  /// Whether this session currently holds a live session inside Rust `acpd-core`.
  bool get isConnectedLocally =>
      _remoteDelegate == null && _rustSessionRegistered;

  /// Whether this session is safe to disconnect during background idle memory
  /// reaping without interrupting an active turn, approval, goal, or shell run.
  bool get isEligibleForIdleReap =>
      !_disposed &&
      isConnectedLocally &&
      _state.status == SessionStatus.idle &&
      !_promptRpcInFlight &&
      _state.pendingPermission == null &&
      _state.pendingQuestion == null &&
      _state.queuedPrompts.isEmpty &&
      _runningShellProcesses.isEmpty &&
      _state.activeGoal?.status != GoalStatus.active;

  /// Number of completed `!cmd` shell executions queued for the next prompt.
  int get pendingShellContextCount => _pendingShellContextEntries.length;

  /// Active ACP agent profile for this session.
  AgentProfile get profile => _profile;

  /// Executable override currently bound for [_profile].
  String? get executableOverride => _executableOverride;

  /// Current immutable snapshot of this session.
  SessionSnapshot get state => _state;

  /// Active cross-session delegation chain for the currently executing turn
  /// (empty for direct human-authored turns).
  List<String> get activeDelegationChain => _activeDelegationChain;

  /// Future that completes when the currently in-flight prompt turn settles,
  /// or `null` when idle.
  Future<void>? get activeTurnSettled => _activeTurnSettled?.future;

  bool? _observedSupportsNativeSteer;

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

  /// Requests termination of an in-flight inline `!cmd` / `!!cmd` process.
  bool cancelLocalShellCommand(String entryId) {
    final proc = _runningShellProcesses[entryId];
    if (proc == null) return false;
    _cancelledShellEntryIds.add(entryId);
    proc.kill();
    return true;
  }

  /// Tears down the live child ACP process and evicts cold Rust in-memory
  /// transcript state while preserving Flutter [state], SQLite history, and
  /// `providerSessions` for transparent Tier-1 `session/resume` on the next prompt.
  Future<bool> disconnectIdleForMemory() async {
    if (!isEligibleForIdleReap) return false;
    if (_acpdEngine != null && _rustSessionRegistered) {
      _rustSessionRegistered = false;
      _rustSyncTracker.applySnapshot(0);
      _acpdEngine.disconnectSession(_state.id, evict: true);
    }
    _updateState(_state.copyWith(isColdRestored: true), persist: false);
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
      _preferredModelId = nextSnapshot.currentModelId;
      _preferredThoughtLevel =
          nextSnapshot.thoughtLevelConfigOption?.currentValue;
      _preferredModeId = nextSnapshot.currentModeId;
    }
    _state = nextSnapshot;
    notifyListeners();
  }

  static const int defaultLocalTailPageLimit = 80;
  static const int olderLocalPageLimit = 60;

  /// Hydrates transcript entries from SQLite on demand when this controller
  /// was cold-restored as a lightweight header summary at startup (`O(1)` no-op
  /// once already loaded).
  ///
  /// When [tailOnly] is `true` (used when opening a session for browsing),
  /// loads only the latest [defaultLocalTailPageLimit] entries via SQLite's
  /// indexed `seq DESC` page query so multi-thousand-entry local sessions open
  /// instantaneously; scrolling up loads earlier pages via [loadOlderEntries].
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
      _state = _state.copyWith(entriesLoaded: true);
      notifyListeners();
      return;
    }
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

  void _schedulePersist() {
    if (_disposed || database == null) return;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = Timer(_persistDebounceWindow, () {
      _persistDebounceTimer = null;
      if (!_disposed) _persistNow();
    });
  }

  void _reportEngineUnavailable() {
    const err = AgentError(
      message: 'Embedded Rust ACP engine (acpd_ffi) is unavailable.',
      fixHint: 'Ensure acpd_ffi is bundled next to the executable and restart Polyglot.',
    );
    _applyRustApplyResult(
      HubSessionMapper.applyError(_state, error: err, now: _clock()),
    );
  }

  /// Ensures this session is registered/hydrated in embedded Rust `AcpdEngine`.
  ///
  /// Safe to call concurrently; idempotent once created or hydrated. Cold-restored
  /// SQLite sessions hydrate via `session.hydrate` carrying `providerAffinities`,
  /// `entries`, `plan`, `configOptions`, `availableCommands`, and Desktop MCP
  /// URLs without any database logic inside Rust.
  Future<void> ensureRustEngineHydrated({bool forceReconnect = false}) async {
    if (_disposed) return;
    if (!isRustEngineBacked) {
      throw const AgentError(
        message: 'Embedded Rust ACP engine (acpd_ffi) is unavailable.',
        fixHint: 'Ensure acpd_ffi is bundled next to the executable and restart Polyglot.',
      );
    }
    ensureEntriesLoaded();
    if (forceReconnect && _rustSessionRegistered) {
      _acpdEngine!.disconnectSession(_state.id);
    }
    if (_rustSessionRegistered) return;
    final inFlight = _rustSessionInitFuture;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    final completer = Completer<void>();
    _rustSessionInitFuture = completer.future;
    try {
      await _acpdEngine!.ensureProviderProfile(
        _profile,
        executableOverride: _executableOverride,
      );
      final runtime = await _collectRustRuntimeOverrides();
      if (_disposed) return;
      final shouldHydrate =
          _state.isColdRestored ||
          _state.entries.isNotEmpty ||
          _state.providerSessions.isNotEmpty ||
          _state.plan.isNotEmpty;
      if (shouldHydrate) {
        final handoffSummary = _state.entries.isNotEmpty
            ? _state.buildHandoffContext()
            : null;
        await _acpdEngine.hydrateSession(
          _state,
          initialSeq: _rustSyncTracker.lastSeq,
          effectiveWorkspacePath: _resolveEffectiveCwd(),
          handoffSummary: handoffSummary,
          mcpServers: runtime.mcpServers,
          systemPrompt: runtime.systemPrompt,
          envOverrides: runtime.envOverrides,
          compactionPolicy: _resolvedCompactionPolicyJson(),
        );
      } else {
        await _acpdEngine.createSession(
          sessionId: _state.id,
          agentId: _profile.id,
          workspacePath: _resolveEffectiveCwd(),
          title: _state.title,
          mcpServers: runtime.mcpServers,
          systemPrompt: runtime.systemPrompt,
          envOverrides: runtime.envOverrides,
          bypassPermissions: _state.bypassPermissions,
          configOptions: _state.configOptions,
          availableCommands: _state.availableCommands,
          compactionPolicy: _resolvedCompactionPolicyJson(),
        );
      }
      _rustSessionRegistered = true;
      if (!completer.isCompleted) completer.complete();
      if (!shouldHydrate && !_disposed) {
        await _applyPreferredDefaults();
      }
    } catch (error, stackTrace) {
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
      rethrow;
    } finally {
      if (identical(_rustSessionInitFuture, completer.future)) {
        _rustSessionInitFuture = null;
      }
    }
  }

  Future<
    ({
      List<Map<String, Object?>> mcpServers,
      Object? systemPrompt,
      Map<String, String> envOverrides,
    })
  >
  _collectRustRuntimeOverrides() async {
    final mcpBundle = await _collectSessionMcpServers(
      const AgentCapabilities(
        mcpCapabilities: McpCapabilities(http: true),
        sessionCapabilities: SessionCapabilities(systemPrompt: true),
      ),
    );
    final envOverrides = <String, String>{};
    final proxy = DesktopShellEnvironment.activeProxyOverrideUrl?.trim();
    if (proxy != null && proxy.isNotEmpty) {
      envOverrides['HTTP_PROXY'] = proxy;
      envOverrides['HTTPS_PROXY'] = proxy;
      envOverrides['ALL_PROXY'] = proxy;
      envOverrides['http_proxy'] = proxy;
      envOverrides['https_proxy'] = proxy;
      envOverrides['all_proxy'] = proxy;
    }
    return (
      mcpServers: mcpBundle.servers,
      systemPrompt: mcpBundle.systemPrompt,
      envOverrides: envOverrides,
    );
  }

  String _buildMainlineBranchSystemInstruction() {
    final availableIds = <String>[];
    final reg = agentRegistry;
    if (reg != null) {
      for (final adapter in reg.adapters) {
        final id = adapter.profile.id.trim();
        if (id.isNotEmpty && !availableIds.contains(id)) {
          availableIds.add(id);
        }
      }
    }
    if (availableIds.isEmpty) {
      availableIds.add(_profile.id);
    }
    final agentsList = availableIds.join(', ');
    return '''<polyglot_branch_protocol>
You can orchestrate isolated side branches on this session using the Polyglot MCP tools:
- `polyglot_branch_fanout`: spawn 1–$kMaxBroadcastTargets parallel read-only side branches (available agent IDs: $agentsList). Set `returnPolicy` to `"direct"` for single-turn direct return onto `main`, or `"manual"` to keep side branches open where users can compare/adopt and branch agents can call `polyglot_branch_return` when ready. Nested fan-out depth is capped at `max_fanout_depth = 1`.
- `polyglot_branch_peek`: inspect mainline updates since fork and sibling branch summary previews without polluting context.
- `polyglot_branch_return`: land a branch conclusion onto canonical `main` (inside a side branch, `branchId` defaults to your own branch).
</polyglot_branch_protocol>''';
  }

  /// Collects branch-safe MCP server configs and proxy env overrides for side
  /// branches (`session.branch.broadcast`, `session.branch.fork`, `session.branch.send`).
  ///
  /// Side branches ALWAYS receive `polyglot_app` when local API MCP is enabled
  /// (so `acpd-core` can rewrite its URL to `/branches/<branchId>` and filter
  /// per target provider capabilities), NEVER receive `polyglot_plan`, and
  /// omit browser/computer-use MCP servers whenever [readOnly] is `true`.
  Future<
    ({List<Map<String, Object?>> mcpServers, Map<String, String> envOverrides})
  >
  collectBranchRuntimeOverrides({bool readOnly = true}) async {
    final servers = <Map<String, Object?>>[];
    final appApiMcp = localApiServer;
    if (appApiMcp != null && (shouldAttachLocalApiMcp?.call() ?? true)) {
      try {
        await appApiMcp.ensureStarted();
        final cfg = appApiMcp.mcpServerConfigForSession(_state.id);
        if (cfg != null) servers.add(cfg);
      } catch (error) {
        debugPrint('PolyglotLocalApiServer branch MCP setup skipped: $error');
      }
    }
    if (!readOnly) {
      final browserMcp = browserMcpServer;
      final attachBrowser = shouldAttachBrowserMcp?.call() ?? false;
      if (browserMcp != null && attachBrowser) {
        try {
          await browserMcp.ensureStarted();
          final cfg = browserMcp.mcpServerConfig();
          if (cfg != null) servers.add(cfg);
        } catch (error) {
          debugPrint('PolyglotBrowserMcpServer branch setup skipped: $error');
        }
      }
      if (attachBrowser && extraBrowserMcpConfigs != null) {
        try {
          final extra = await extraBrowserMcpConfigs!();
          if (extra.isNotEmpty) servers.addAll(extra);
        } catch (error) {
          debugPrint('Third-party Browser MCP branch setup skipped: $error');
        }
      }
      final cuMcp = computerUseMcpServer;
      if (cuMcp != null && (shouldAttachComputerUseMcp?.call() ?? false)) {
        try {
          await cuMcp.ensureStarted();
          final cfg = cuMcp.mcpServerConfig();
          if (cfg != null) servers.add(cfg);
        } catch (error) {
          debugPrint(
            'PolyglotComputerUseMcpServer branch setup skipped: $error',
          );
        }
      }
    }
    final envOverrides = <String, String>{};
    final proxy = DesktopShellEnvironment.activeProxyOverrideUrl?.trim();
    if (proxy != null && proxy.isNotEmpty) {
      envOverrides['HTTP_PROXY'] = proxy;
      envOverrides['HTTPS_PROXY'] = proxy;
      envOverrides['ALL_PROXY'] = proxy;
      envOverrides['http_proxy'] = proxy;
      envOverrides['https_proxy'] = proxy;
      envOverrides['all_proxy'] = proxy;
    }
    return (mcpServers: servers, envOverrides: envOverrides);
  }

  Future<void> _ensureTargetProfilesRegistered(
    Iterable<String> agentProfileIds,
  ) async {
    final engine = _acpdEngine;
    if (engine == null || !engine.isAvailable) return;
    final seen = <String>{};
    for (final rawId in agentProfileIds) {
      final id = rawId.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      final profile = id == _profile.id
          ? _profile
          : (agentRegistry?.adapterById(id)?.profile ??
                switch (id) {
                  'agy' => AgentPresets.agy(),
                  'codex' => AgentPresets.codex(),
                  'grok' => AgentPresets.grok(),
                  _ => null,
                });
      if (profile == null) continue;
      final execOverride = id == _profile.id
          ? (_executableOverride ?? executableOverrideFor?.call(id))
          : executableOverrideFor?.call(id);
      try {
        await engine.ensureProviderProfile(
          profile,
          executableOverride: execOverride,
        );
      } catch (error) {
        debugPrint(
          'SessionController._ensureTargetProfilesRegistered($id) failed: $error',
        );
      }
    }
  }

  Future<({List<Map<String, Object?>> servers, Object? systemPrompt})>
  _collectSessionMcpServers(AgentCapabilities caps) async {
    final canAttachHttpMcp = AgentAdapterFactory.forProfile(_profile)
        .supportsHttpMcp(caps);
    final sessionMcpServers = <Map<String, Object?>>[];
    final systemPromptBlocks = <Map<String, Object?>>[];
    final mcp = planMcpServer;
    if (mcp != null && caps.mcpCapabilities.http) {
      try {
        await mcp.ensureStarted();
        mcp.registerSession(_state.id, applyExternalPlan);
        final cfg = mcp.mcpServerConfigForSession(_state.id);
        if (cfg != null) {
          sessionMcpServers.add(cfg);
          if (caps.sessionCapabilities.systemPrompt) {
            systemPromptBlocks.add(<String, Object?>{
              'type': 'text',
              'text': PolyglotPlanMcpServer.planProtocolInstruction,
            });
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
        if (cfg != null) {
          sessionMcpServers.add(cfg);
          if (caps.sessionCapabilities.systemPrompt &&
              (shouldEnableAutonomousBranching?.call() ?? true)) {
            systemPromptBlocks.add(<String, Object?>{
              'type': 'text',
              'text': _buildMainlineBranchSystemInstruction(),
            });
          }
        }
      } catch (error) {
        debugPrint('PolyglotLocalApiServer MCP setup skipped: $error');
      }
    }
    final Object? sessionSystemPrompt = systemPromptBlocks.isEmpty
        ? null
        : <String, Object?>{'mode': 'append', 'content': systemPromptBlocks};
    return (servers: sessionMcpServers, systemPrompt: sessionSystemPrompt);
  }

  void _handleRustEngineEvent(Map<String, Object?> env) {
    if (_disposed) return;
    final type = env['type'] as String? ?? '';
    final rawPayload = env['payload'];
    final payload = rawPayload is Map
        ? rawPayload.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};

    final seqRaw = payload['seq'];

    switch (type) {
      case 'engine.lagged':
        if (_rustSessionRegistered && _acpdEngine != null) {
          final fromSeq = _rustSyncTracker.beginReconnectResync();
          unawaited(_resyncRustSession(fromSeq: fromSeq));
        }
      case 'session.snapshot':
        if (seqRaw is num) {
          _rustSyncTracker.applySnapshot(seqRaw.toInt());
        }
        final snapHeader = payload['header'];
        final incomingAgentId = snapHeader is Map
            ? (snapHeader['agentId'] as String?)?.trim()
            : null;
        if (incomingAgentId != null &&
            incomingAgentId.isNotEmpty &&
            incomingAgentId != _profile.id) {
          // Ignore stale in-flight snapshot emitted for a previous provider
          // before a provider switch completed (#7).
          return;
        }
        final res = HubSessionMapper.applySnapshot(
          _state,
          payload,
          profile: _profile,
        );
        _applyRustApplyResult(res);
      case 'session.delta':
        if (seqRaw is num) {
          final ingest = _rustSyncTracker.ingestDelta(seqRaw.toInt());
          switch (ingest.kind) {
            case DeltaIngestKind.ignoreDuplicate:
            case DeltaIngestKind.awaitingResync:
              return;
            case DeltaIngestKind.requestResync:
              unawaited(
                _resyncRustSession(
                  fromSeq: ingest.fromSeq ?? _rustSyncTracker.lastSeq,
                ),
              );
              return;
            case DeltaIngestKind.apply:
              break;
          }
        }
        final rawOps = payload['ops'];
        if (rawOps is! List) return;
        final res = HubSessionMapper.applyDeltaOps(
          _state,
          rawOps,
          profile: _profile,
          now: _clock(),
        );
        _applyRustApplyResult(res);
        var turnSettled = false;
        for (final rawOp in rawOps) {
          if (rawOp is Map && rawOp['op'] == 'status_update') {
            final st = rawOp['status'] as String?;
            if (st == 'idle' || st == 'error') {
              turnSettled = true;
            }
          }
        }
        if (turnSettled) {
          _promptRpcInFlight = false;
          _activeDelegationChain = const <String>[];
          _completeActiveTurnSettled();
        }
      case 'approval.requested':
        final res = HubSessionMapper.applyApprovalRequested(_state, payload);
        _applyRustApplyResult(res);
        final aid = payload['approvalId'] as String?;
        final perm = _state.pendingPermission;
        if (perm != null) {
          if (autoCancelPermissions) {
            if (aid != null && aid.isNotEmpty) {
              unawaited(
                _acpdEngine!.decideApproval(
                  approvalId: aid,
                  sessionId: _state.id,
                  outcome: const <String, Object?>{
                    'kind': 'permission_cancelled',
                  },
                ),
              );
            }
          } else if (_state.bypassPermissions ||
              _shouldAutoApproveForMode(_preferredModeId, perm.request)) {
            final allow = _pickBypassAllowOption(perm.request.options);
            if (allow != null && aid != null && aid.isNotEmpty) {
              unawaited(
                _acpdEngine!.decideApproval(
                  approvalId: aid,
                  sessionId: _state.id,
                  outcome: <String, Object?>{
                    'kind': 'permission_selected',
                    'optionId': allow.optionId,
                  },
                ),
              );
            }
          } else {
            onPermissionRequested?.call(perm.request);
          }
        } else if (_state.pendingQuestion != null && autoCancelPermissions) {
          if (aid != null && aid.isNotEmpty) {
            unawaited(
              _acpdEngine!.decideApproval(
                approvalId: aid,
                sessionId: _state.id,
                outcome: const <String, Object?>{'kind': 'elicitation_cancel'},
              ),
            );
          }
        }
      case 'approval.resolved':
        final res = HubSessionMapper.applyApprovalResolved(_state);
        _applyRustApplyResult(res);
      case 'session.branch.disposed':
        final branchId = payload['branchId'] as String?;
        final acpSessionId = payload['acpSessionId'] as String?;
        final agentProfileId = payload['agentProfileId'] as String?;
        if (branchId != null && branchId.isNotEmpty) {
          var changed = false;
          final updatedHandles = _state.branchHandles
              .map((h) {
                final matchesBranch = h.branchId == branchId;
                final matchesAgent =
                    agentProfileId == null ||
                    agentProfileId.isEmpty ||
                    h.agentProfileId == agentProfileId;
                final matchesAcp =
                    acpSessionId == null ||
                    acpSessionId.isEmpty ||
                    h.acpSessionId == acpSessionId;
                if (matchesBranch &&
                    matchesAgent &&
                    matchesAcp &&
                    h.status != BranchHandleStatus.disposed) {
                  changed = true;
                  return h.copyWith(status: BranchHandleStatus.disposed);
                }
                return h;
              })
              .toList(growable: false);
          if (changed) {
            _updateState(
              _state.copyWith(
                branchHandles: List<BranchHandle>.unmodifiable(updatedHandles),
                updatedAt: _clock(),
              ),
            );
          }
        }
    }
  }

  Future<void> _resyncRustSession({required int fromSeq}) async {
    final engine = _acpdEngine;
    if (_disposed || engine == null || !_rustSessionRegistered) return;
    try {
      final reply = await engine.subscribeSession(_state.id, fromSeq: fromSeq);
      if (!_disposed && reply['detail'] == 'up_to_date') {
        _rustSyncTracker.markUpToDate();
      }
    } catch (_) {
      if (!_disposed) {
        _rustSyncTracker.markUpToDate();
      }
    }
  }

  void _applyRustApplyResult(HubSessionApplyResult res) {
    if (_disposed) return;
    final prevAgentId = _state.agentProfileId;
    final prevModelId =
        _state.modelConfigOption?.currentValue ?? _state.models?.currentModelId;
    _updateState(res.state, persist: false);
    final nextAgentId = _state.agentProfileId;
    final nextModelId =
        _state.modelConfigOption?.currentValue ?? _state.models?.currentModelId;
    if (_remoteDelegate == null &&
        nextModelId != null &&
        nextModelId.isNotEmpty &&
        (nextModelId != prevModelId || nextAgentId != prevAgentId)) {
      unawaited(syncActiveCompactionPolicy(modelIdOverride: nextModelId));
    }
    if (res.activityTransition != null) {
      _eventBus.publish(
        AgentStateEvent(
          sessionId: _state.id,
          agentId: _profile.id,
          state: res.activityTransition!,
          timestamp: _clock(),
          detail: res.errorDetail,
        ),
      );
    }
    final effectiveAgentId = res.agentId ?? _state.agentProfileId;
    if ((res.configOptionsUpdated || res.commandsUpdated) &&
        effectiveAgentId == _profile.id) {
      onLiveCapabilities?.call(
        agentId: effectiveAgentId,
        configOptions: res.configOptionsUpdated ? _state.configOptions : null,
        commands: res.commandsUpdated ? _state.availableCommands : null,
      );
    }
    if (res.shouldPersistNow) {
      _persistNow();
    } else if (res.shouldSchedulePersist) {
      _schedulePersist();
    }
    if (res.touchedFilesMayHaveChanged) {
      unawaited(refreshTouchedFileStatuses());
    }
  }

  /// Registers or hydrates this session inside embedded Rust `AcpdEngine`
  /// (or triggers remote reconnect for mirrored sessions).
  Future<void> connect({bool manualRetry = false}) async {
    if (_disposed) return;
    final remote = _remoteDelegate;
    if (remote != null) {
      remote.onReconnect?.call();
      return;
    }
    if (!isRustEngineBacked) {
      _reportEngineUnavailable();
      return;
    }
    try {
      await ensureRustEngineHydrated(forceReconnect: manualRetry);
      if (_state.error != null) {
        _updateState(_state.copyWith(clearError: true), persist: false);
      }
    } catch (error) {
      final classified = classifyAgentError(error, _profile);
      _applyRustApplyResult(
        HubSessionMapper.applyError(_state, error: classified, now: _clock()),
      );
      rethrow;
    }
  }

  /// Probes the local filesystem for every unique file path referenced by
  /// [SessionSnapshot.touchedFiles] and [SessionSnapshot.allDiffs], updating
  /// [SessionSnapshot.deletedFilePaths] with canonical keys that no longer
  /// exist on disk.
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
        final next = HubSessionMapper.setDeletedFilePaths(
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
    final next = HubSessionMapper.setDeletedFilePaths(_state, deletedKeys);
    if (!identical(next, _state)) {
      _updateState(next, persist: false);
    }
  }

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

  /// Splits attachments for a remote Hub prompt so cross-node session
  /// references get client-side `nodeId` rewriting while structured attachments
  /// (`quote`, `image`, `file`, `folder`) are forwarded once for host-side
  /// expansion without duplicating `<polyglot_quote>` blocks into `prompt`.
  ({String prompt, List<ComposerAttachment> attachments})
  _prepareRemotePromptPayload(
    String trimmed,
    List<ComposerAttachment> attachments,
    RemoteSessionDelegate remote,
  ) {
    if (attachments.isEmpty) {
      return (prompt: trimmed, attachments: const <ComposerAttachment>[]);
    }
    final sessionAtts = attachments
        .where((a) => a.kind == ComposerAttachmentKind.session)
        .toList(growable: false);
    final structuredAtts = attachments
        .where((a) => a.kind != ComposerAttachmentKind.session)
        .toList(growable: false);
    final wirePrompt = sessionAtts.isEmpty
        ? trimmed
        : AgentAdapter.formatRemoteContextAttachments(
            trimmed,
            sessionAtts,
            targetNodeId: remote.nodeId,
            localNodeId: remote.getLocalNodeId?.call(),
            localDeviceName: remote.getLocalDeviceName?.call(),
          );
    return (prompt: wirePrompt, attachments: structuredAtts);
  }

  /// Sends a user prompt (plus optional image/`@` file/folder attachments) via
  /// embedded Rust `AcpdEngine` (or [RemoteSessionDelegate] when mirrored).
  Future<void> sendPrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    String? systemPrefix,
    SkillCatalogPort? skillsRegistry,
    bool isSteered = false,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String> delegationChain = const [],
    String? senderDeviceName,
  }) async {
    final effectiveSkills = skillsRegistry ?? defaultSkillsRegistry;
    final trimmed = text.trim();
    if ((trimmed.isEmpty && attachments.isEmpty) || _disposed) return;

    // Route bare `/compact [instructions]` (case-insensitive, single- or multi-line)
    // through `session.compact` when idle across both local and remote sessions.
    // When busy, fall through to FIFO enqueueing with visible queue feedback.
    final compactMatch =
        (attachments.isEmpty && systemPrefix == null && sourceSessionId == null)
        ? RegExp(
            r'^/compact(?:\s+([\s\S]*))?$',
            caseSensitive: false,
          ).firstMatch(trimmed)
        : null;
    if (compactMatch != null &&
        !_state.isBusy &&
        !_state.usage.compactionInProgress) {
      final rawInstructions = compactMatch.group(1)?.trim() ?? '';
      await compactSession(
        instructions: rawInstructions.isEmpty ? null : rawInstructions,
      );
      return;
    }

    final remote = _remoteDelegate;
    if (remote != null) {
      final prepared = _prepareRemotePromptPayload(
        trimmed,
        attachments,
        remote,
      );
      if (prepared.prompt.trim().isEmpty && prepared.attachments.isEmpty) {
        return;
      }
      await remote.onSendPrompt(
        prepared.prompt,
        dispatchMode: compactMatch != null
            ? 'enqueue'
            : (isSteered ? 'steer' : 'normal'),
        attachments: prepared.attachments,
      );
      return;
    }

    ensureEntriesLoaded();
    if (!isRustEngineBacked) {
      _reportEngineUnavailable();
      return;
    }

    await _sendPromptViaRustEngine(
      trimmed,
      attachments: attachments,
      systemPrefix: systemPrefix,
      skillsRegistry: effectiveSkills,
      dispatchMode: compactMatch != null
          ? 'enqueue'
          : (isSteered ? 'steer' : 'normal'),
      sourceSessionId: sourceSessionId,
      sourceSessionTitle: sourceSessionTitle,
      delegationChain: delegationChain,
      senderDeviceName: senderDeviceName,
    );
  }

  Future<void> _sendPromptViaRustEngine(
    String trimmed, {
    List<ComposerAttachment> attachments = const [],
    String? systemPrefix,
    SkillCatalogPort? skillsRegistry,
    String dispatchMode = 'normal',
    String? workflowModeName,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String> delegationChain = const [],
    String? senderDeviceName,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt = false,
  }) async {
    if (_disposed || !isRustEngineBacked) return;
    await ensureRustEngineHydrated();
    if (_disposed) return;

    var displayText = trimmed.isNotEmpty
        ? trimmed
        : (attachments.isNotEmpty
              ? 'Inspect attached context (${attachments.length})'
              : '');
    var wireText = trimmed;
    var effectiveSystemPrefix = systemPrefix;
    String? invokedSkillLabel;
    String? compatNotice;
    var restoreCollabPlanAfterTurn = false;
    String? restoreModeAfterTurn;
    final itemConfigOverrides = <String, String>{...?configOverrides};
    final itemRestoreConfig = <String, String>{...?restoreConfigAfterTurn};
    final isDeferredDispatch =
        dispatchMode == 'enqueue' || dispatchMode == 'steer';

    final parsedSlash = SlashCommandCatalog.parseLeadingSlash(trimmed);
    if (parsedSlash != null) {
      final cmdName = parsedSlash.command.toLowerCase();
      final args = parsedSlash.args;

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
          if (isDeferredDispatch) {
            // Bare `/plan` toggles session config directly (deferred cleanly while busy).
          }
          if (hasCollabPlan) {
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
          return;
        }
        if (hasCollabPlan) {
          if (!_state.isCollaborationPlanEnabled) {
            if (isDeferredDispatch) {
              final collabOpt = _state.collaborationModeConfigOption!;
              final planChoice = collabOpt.options
                  .where((o) => o.value.toLowerCase().contains('plan'))
                  .firstOrNull;
              if (planChoice != null) {
                itemConfigOverrides[collabOpt.id] = planChoice.value;
                itemRestoreConfig[collabOpt.id] = collabOpt.currentValue;
              }
            } else {
              await setCollaborationPlanMode(true);
              restoreCollabPlanAfterTurn = true;
            }
          }
          wireText = args;
        } else if (planModeValue != null) {
          final previousModeId = _state.currentModeId;
          final wasInPlan =
              previousModeId != null &&
              (previousModeId.toLowerCase() == planModeValue.toLowerCase() ||
                  previousModeId.toLowerCase().contains('plan'));
          if (!wasInPlan) {
            final restoreVal =
                (previousModeId != null && previousModeId.isNotEmpty)
                ? previousModeId
                : nonPlanFallbackMode;
            if (isDeferredDispatch) {
              final modeIdKey = modeOpt?.id ?? 'mode';
              itemConfigOverrides[modeIdKey] = planModeValue;
              if (restoreVal != null && restoreVal.isNotEmpty) {
                itemRestoreConfig[modeIdKey] = restoreVal;
              }
            } else {
              await selectMode(planModeValue);
              restoreModeAfterTurn = restoreVal;
            }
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
      } else if (cmdName != 'goal') {
        final skill = skillsRegistry?.bySlug(parsedSlash.command);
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
    final normalizedDelegationChain = List<String>.unmodifiable(
      delegationChain.map((s) => s.trim()).where((s) => s.isNotEmpty),
    );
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

    final isPureForceInterrupt =
        forceInterrupt &&
        wireText.trim().isEmpty &&
        attachments.isEmpty &&
        effectiveSourceId == null &&
        effectiveSourceTitle == null;

    final pendingShells = isPureForceInterrupt
        ? const <LocalShellEntry>[]
        : List<LocalShellEntry>.of(_pendingShellContextEntries);
    if (pendingShells.isNotEmpty) {
      _pendingShellContextEntries.clear();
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
      for (final sh in pendingShells) {
        unawaited(
          _acpdEngine!.appendHostEntry(
            sessionId: _state.id,
            entry: sh.copyWith(contextDelivered: true),
            upsert: true,
          ),
        );
      }
    }

    final List<ContentBlock> blocks;
    if (isPureForceInterrupt) {
      blocks = const <ContentBlock>[];
    } else {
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
      if (pendingShells.isNotEmpty) {
        promptBody.writeln('<polyglot_local_shell_context>');
        for (final sh in pendingShells) {
          promptBody.writeln(sh.formatForAgentContext());
        }
        promptBody.writeln('</polyglot_local_shell_context>');
        promptBody.writeln();
      }
      promptBody.write(wireText);

      final adapter = AgentAdapterFactory.forProfile(_profile);
      blocks = await adapter.buildPromptBlocks(
        text: promptBody.toString().trim(),
        attachments: attachments,
        capabilities: const PromptCapabilities(
          image: true,
          audio: true,
          embeddedContext: true,
        ),
      );
    }
    final runtime = await _collectRustRuntimeOverrides();
    if (_disposed) return;

    final shouldAwaitTurn = dispatchMode == 'normal';
    Completer<void>? turnCompleter;
    if (shouldAwaitTurn) {
      turnCompleter = Completer<void>();
      _activeTurnSettled = turnCompleter;
      _promptRpcInFlight = true;
      _activeDelegationChain = normalizedDelegationChain;
    }

    try {
      final ack = await _acpdEngine!.sendPrompt(
        sessionId: _state.id,
        prompt: displayText,
        blocks: blocks,
        attachments: attSummaries,
        invokedSkillLabel: invokedSkillLabel,
        compatNotice: compatNotice,
        workflowModeName: workflowModeName,
        dispatchMode: dispatchMode,
        senderDeviceName: senderDeviceName?.trim().isNotEmpty == true
            ? senderDeviceName!.trim()
            : null,
        sourceSessionId: effectiveSourceId,
        sourceSessionTitle: effectiveSourceTitle,
        delegationDepth: effectiveDelegationDepth,
        delegationChain: normalizedDelegationChain,
        mcpServers: runtime.mcpServers,
        systemPrompt: runtime.systemPrompt,
        envOverrides: runtime.envOverrides,
        bypassPermissions: _state.bypassPermissions,
        configOverrides: itemConfigOverrides.isNotEmpty
            ? itemConfigOverrides
            : null,
        restoreConfigAfterTurn: itemRestoreConfig.isNotEmpty
            ? itemRestoreConfig
            : null,
        forceInterrupt: forceInterrupt,
      );
      final detail = ack['detail'] as String?;
      if (shouldAwaitTurn && turnCompleter != null) {
        if (detail == 'accepted') {
          await turnCompleter.future;
        } else {
          _promptRpcInFlight = false;
          _activeDelegationChain = const <String>[];
          if (identical(_activeTurnSettled, turnCompleter)) {
            _completeActiveTurnSettled();
          }
        }
      }
    } catch (error) {
      if (pendingShells.isNotEmpty) {
        _pendingShellContextEntries.insertAll(0, pendingShells);
      }
      if (turnCompleter != null) {
        _promptRpcInFlight = false;
        _activeDelegationChain = const <String>[];
        if (identical(_activeTurnSettled, turnCompleter)) {
          _completeActiveTurnSettled();
        }
      }
      if (!_disposed) {
        final classified = classifyAgentError(error, _profile);
        _applyRustApplyResult(
          HubSessionMapper.applyError(_state, error: classified, now: _clock()),
        );
      }
    } finally {
      if (!_disposed && shouldAwaitTurn) {
        if (restoreCollabPlanAfterTurn) {
          await setCollaborationPlanMode(false);
        } else if (restoreModeAfterTurn != null) {
          await selectMode(restoreModeAfterTurn);
        }
      }
    }
  }

  /// Appends a prompt into this session's non-blocking FIFO queue inside Rust
  /// `AcpdEngine` (or forwards `dispatchMode: 'queue'` for remote sessions).
  QueuedPromptItem? enqueuePrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    String? workflowModeName,
    SkillCatalogPort? skillsRegistry,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String> delegationChain = const [],
  }) {
    if (_disposed) return null;
    final trimmed = text.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return null;

    final remote = _remoteDelegate;
    if (remote != null) {
      final prepared = _prepareRemotePromptPayload(
        trimmed,
        attachments,
        remote,
      );
      if (prepared.prompt.trim().isNotEmpty ||
          prepared.attachments.isNotEmpty) {
        unawaited(
          remote.onSendPrompt(
            prepared.prompt,
            dispatchMode: 'enqueue',
            attachments: prepared.attachments,
          ),
        );
      }
      return null;
    }

    if (!isRustEngineBacked) {
      _reportEngineUnavailable();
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
    unawaited(
      _sendPromptViaRustEngine(
        trimmed,
        attachments: attachments,
        skillsRegistry: skillsRegistry ?? defaultSkillsRegistry,
        dispatchMode: 'enqueue',
        workflowModeName: item.workflowModeName,
        sourceSessionId: item.sourceSessionId,
        sourceSessionTitle: item.sourceSessionTitle,
        delegationChain: item.delegationChain,
      ),
    );
    return item;
  }

  Future<void> _sendQueueControl({
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  }) async {
    if (_disposed) return;
    final remote = _remoteDelegate;
    if (remote != null) {
      try {
        await remote.onControlQueue?.call(
          action: action,
          itemId: itemId,
          text: text,
          workflowModeName: workflowModeName,
          pauseReason: pauseReason,
        );
      } catch (err) {
        debugPrint('Remote prompt.queue.control ($action) failed: $err');
      }
      return;
    }
    if (!isRustEngineBacked) return;
    if (!_rustSessionRegistered) {
      await ensureRustEngineHydrated();
      if (_disposed) return;
    }
    await _acpdEngine!.controlQueue(
      sessionId: _state.id,
      action: action,
      itemId: itemId,
      text: text,
      workflowModeName: workflowModeName,
      pauseReason: pauseReason,
    );
  }

  /// Updates an existing queued prompt in place.
  void updateQueuedPrompt(
    String id, {
    required String text,
    List<ComposerAttachment>? attachments,
    String? workflowModeName,
    bool clearWorkflowMode = false,
  }) {
    unawaited(
      _sendQueueControl(
        action: 'update',
        itemId: id,
        text: text.trim(),
        workflowModeName: clearWorkflowMode ? '' : workflowModeName,
      ),
    );
  }

  /// Removes a single queued prompt by [id].
  void removeQueuedPrompt(String id) {
    unawaited(_sendQueueControl(action: 'remove', itemId: id));
  }

  /// Clears all queued prompts for this session.
  void clearQueuedPrompts() {
    unawaited(_sendQueueControl(action: 'clear'));
  }

  /// Manually pauses auto-draining of queued prompts.
  void pauseQueue([
    PromptQueuePauseReason reason = PromptQueuePauseReason.manual,
  ]) {
    if (_disposed || _state.queuedPrompts.isEmpty) return;
    unawaited(_sendQueueControl(action: 'pause', pauseReason: reason.name));
  }

  /// Resumes a paused prompt queue inside Rust `AcpdEngine` (or on the owning
  /// remote Node for mirrored sessions).
  Future<void> resumeQueue({SkillCatalogPort? skillsRegistry}) =>
      _sendQueueControl(action: 'resume');

  /// Runs a local shell command directly from the composer (`!cmd` or `!!cmd`)
  /// without triggering an immediate ACP agent turn.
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

    final nextTitle = (_state.title == null || _state.title!.trim().isEmpty)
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
    if (isRustEngineBacked && _rustSessionRegistered) {
      unawaited(
        _acpdEngine!.appendHostEntry(
          sessionId: _state.id,
          entry: runningEntry,
          upsert: true,
        ),
      );
    }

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
          ? shellAssistant!.wrapZshRcCommand(command)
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
    if (isRustEngineBacked && _rustSessionRegistered) {
      unawaited(
        _acpdEngine!.appendHostEntry(
          sessionId: _state.id,
          entry: completedEntry,
          upsert: true,
        ),
      );
    }
    return completedEntry;
  }

  /// Dispatches a prompt immediately even while a turn is running (delegating
  /// Tier-1 `_session/steering` or Tier-2 tool-boundary interrupt + manual hard
  /// interrupt escalation to Rust `AcpdEngine`, ADR-0002).
  Future<void> instantSendPrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    SkillCatalogPort? skillsRegistry,
    Duration cancelSettleTimeout = const Duration(seconds: 4),
    String? senderDeviceName,
    bool forceInterrupt = false,
  }) async {
    final trimmed = text.trim();
    final effectiveForce =
        forceInterrupt || _state.steerPhase == SteerPhase.awaitingToolBoundary;
    if ((trimmed.isEmpty && attachments.isEmpty && !effectiveForce) ||
        _disposed) {
      return;
    }
    final remote = _remoteDelegate;
    if (remote != null) {
      final prepared = _prepareRemotePromptPayload(
        trimmed,
        attachments,
        remote,
      );
      if (prepared.prompt.trim().isEmpty &&
          prepared.attachments.isEmpty &&
          !effectiveForce) {
        return;
      }
      await remote.onSendPrompt(
        prepared.prompt,
        dispatchMode: 'steer',
        attachments: prepared.attachments,
        forceInterrupt: effectiveForce,
      );
      return;
    }
    final effectiveSkills = skillsRegistry ?? defaultSkillsRegistry;

    if (!_state.isBusy) {
      if (trimmed.isEmpty && attachments.isEmpty) return;
      await sendPrompt(
        trimmed,
        attachments: attachments,
        skillsRegistry: effectiveSkills,
        senderDeviceName: senderDeviceName,
      );
      return;
    }

    if (!isRustEngineBacked) {
      _reportEngineUnavailable();
      return;
    }

    await _sendPromptViaRustEngine(
      trimmed,
      attachments: attachments,
      skillsRegistry: effectiveSkills,
      dispatchMode: 'steer',
      senderDeviceName: senderDeviceName,
      forceInterrupt: effectiveForce,
    );
  }

  /// Escalates a buffered Tier-2 tool-boundary steer into an immediate hard
  /// interrupt (`forceInterrupt: true`).
  Future<void> forceInterruptSteer() =>
      instantSendPrompt('', forceInterrupt: true);

  /// Sends a live autonomous goal control command (`pause`, `resume`, `clear`,
  /// `set`) via Rust `AcpdEngine`, falling back to `/goal <action>` if needed.
  Future<void> controlGoal(
    String action, {
    String? objective,
    int? tokenBudget,
  }) async {
    if (_disposed || !isRustEngineBacked) return;
    final norm = action.trim().toLowerCase();
    await ensureRustEngineHydrated();
    if (_disposed) return;
    try {
      await _acpdEngine!.controlGoal(
        sessionId: _state.id,
        action: norm,
        objective: objective,
        tokenBudget: tokenBudget,
      );
      return;
    } catch (_) {
      // Fall back to slash dispatch if provider lacks native AIR goal RPC.
    }

    if (norm == 'clear') {
      final wasBusy = _state.isBusy;
      if (wasBusy) cancelTurn();
      _updateState(_state.copyWith(clearActiveGoal: true));
      if (!wasBusy &&
          _state.availableCommands.any((c) => c.name.toLowerCase() == 'goal') &&
          _profile.providerKind != AgentProviderKind.antigravity) {
        unawaited(sendPrompt('/goal clear'));
      }
      return;
    }
    if (norm == 'pause') {
      final wasBusy = _state.isBusy;
      if (wasBusy) cancelTurn();
      _updateState(
        _state.copyWith(
          activeGoal:
              (_state.activeGoal ??
                      const GoalSnapshot(status: GoalStatus.paused))
                  .copyWith(status: GoalStatus.paused),
        ),
      );
      if (!wasBusy && _profile.providerKind != AgentProviderKind.antigravity) {
        unawaited(sendPrompt('/goal pause'));
      }
      return;
    }
    if (norm == 'resume') {
      _updateState(
        _state.copyWith(
          activeGoal:
              (_state.activeGoal ??
                      const GoalSnapshot(status: GoalStatus.active))
                  .copyWith(status: GoalStatus.active),
        ),
      );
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
    final remote = _remoteDelegate;
    if (remote != null) {
      final switcher = remote.onSwitchProvider;
      if (switcher == null) return;
      await switcher(
        targetAgentId: targetProfile.id,
        targetModelId: targetModelId,
        targetThoughtLevel: targetThoughtLevel,
        targetModeId: targetModeId,
      );
      return;
    }
    if (!isRustEngineBacked) {
      _reportEngineUnavailable();
      return;
    }

    // Hydrate while `_profile` still points to the previous provider so any
    // snapshot emitted during `session.hydrate` never poisons `targetProfile`'s
    // capabilities cache (#7).
    await ensureRustEngineHydrated();
    if (_disposed) return;
    await _acpdEngine!.ensureProviderProfile(
      targetProfile,
      executableOverride: executableOverride,
    );
    final runtime = await _collectRustRuntimeOverrides();
    if (_disposed) return;

    final validCaps =
        (cachedCapabilities != null &&
            cachedCapabilities.agentId == targetProfile.id)
        ? cachedCapabilities
        : null;
    final rawBaseOptions = validCaps != null
        ? validCaps.configOptionsForModel(targetModelId)
        : const <ConfigOption>[];
    final baseOptions = rawBaseOptions.isNotEmpty
        ? AgentAdapterFactory.forProfile(targetProfile)
              .normalizeConfigOptions(rawBaseOptions)
        : const <ConfigOption>[];
    final resolvedModelLabel = baseOptions.isNotEmpty
        ? AgentAdapter.findOptionForSlot(
            baseOptions,
            AgentConfigSlot.model,
          )?.currentLabel
        : null;

    final prevProfile = _profile;
    final prevExecutableOverride = _executableOverride;
    final prevModelId = _preferredModelId;
    final prevThoughtLevel = _preferredThoughtLevel;
    final prevModeId = _preferredModeId;

    _profile = targetProfile;
    _executableOverride = executableOverride;
    _preferredModelId = targetModelId;
    final desiredThought = targetThoughtLevel ?? _preferredThoughtLevel;
    final desiredMode = _state.bypassPermissions
        ? SessionSnapshot.bypassPermissionsModeId
        : (targetModeId ?? _preferredModeId);
    _preferredThoughtLevel = desiredThought;
    _preferredModeId = desiredMode;

    final resolvedTargetModelId =
        targetModelId ??
        AgentAdapter.findOptionForSlot(
          baseOptions,
          AgentConfigSlot.model,
        )?.currentValue;
    try {
      await _acpdEngine.switchProvider(
        sessionId: _state.id,
        targetAgentId: targetProfile.id,
        targetAgentName: targetProfile.name,
        targetModelLabel: resolvedModelLabel,
        mcpServers: runtime.mcpServers,
        systemPrompt: runtime.systemPrompt,
        envOverrides: runtime.envOverrides,
        compactionPolicy: _resolvedCompactionPolicyJson(
          modelIdOverride: resolvedTargetModelId,
          allowFallbackToState: false,
        ),
      );
    } catch (_) {
      _profile = prevProfile;
      _executableOverride = prevExecutableOverride;
      _preferredModelId = prevModelId;
      _preferredThoughtLevel = prevThoughtLevel;
      _preferredModeId = prevModeId;
      rethrow;
    }
    if (_disposed) return;
    final rawAffinity = _state.providerSessions[targetProfile.id];
    final targetAffinity =
        (rawAffinity != null &&
            rawAffinity.isValidForEpoch(_state.mainlineEpoch))
        ? rawAffinity
        : null;
    final nextParticipants =
        _state.participatingAgentIds.contains(targetProfile.id)
        ? _state.participatingAgentIds
        : List<String>.unmodifiable([
            ..._state.participatingAgentIds,
            targetProfile.id,
          ]);
    // Only retain `_state.configOptions` if a fresh snapshot for `targetProfile`
    // already populated them during `switchProvider`; never carry over stale
    // options from `prevProfile` (#7).
    final hasFreshTargetConfig =
        _state.agentProfileId == targetProfile.id &&
        _state.configOptions.isNotEmpty;
    final resolvedConfigOptions = baseOptions.isNotEmpty
        ? baseOptions
        : (hasFreshTargetConfig
              ? _state.configOptions
              : const <ConfigOption>[]);
    final resolvedCommands = validCaps != null && validCaps.commands.isNotEmpty
        ? validCaps.commands
        : (_state.agentProfileId == targetProfile.id
              ? _state.availableCommands
              : const <AvailableCommand>[]);
    final resolvedTierLabel =
        validCaps?.tierLabel ??
        (_state.agentProfileId == targetProfile.id
            ? _state.activeTierLabel
            : null);
    _updateState(
      _state.copyWith(
        agentProfileId: targetProfile.id,
        acpSessionId: targetAffinity?.acpSessionId,
        clearAcpSessionId: targetAffinity == null,
        isColdRestored: targetAffinity != null,
        participatingAgentIds: nextParticipants,
        clearModels: true,
        clearModes: true,
        configOptions: List<ConfigOption>.unmodifiable(resolvedConfigOptions),
        availableCommands: List<AvailableCommand>.unmodifiable(
          resolvedCommands,
        ),
        activeTierLabel: resolvedTierLabel,
        clearActiveTierLabel: resolvedTierLabel == null,
      ),
    );
  }

  /// Resets the session's linear mainline to [anchorEntryId] (ADR 0007).
  ///
  /// When [includeAnchor] is `false` (default), detaches every mainline entry
  /// strictly after [anchorEntryId]. When [includeAnchor] is `true` (`#16`),
  /// detaches the closed interval `[anchorEntryId, end]` and rejects resetting
  /// the first active mainline turn (`cannot_reset_first_turn`) so a session
  /// never becomes empty.
  ///
  /// Surviving landed branches whose `summaryEntryId` is detached revert to
  /// `SideBranchStatus.active` (`#14`), and tail no-op resets return cleanly
  /// with `noOp: true` without incrementing `mainlineEpoch` or clobbering the
  /// previous undo snapshot (`#15`).
  Future<MainlineResetOutcome?> resetMainline(
    String anchorEntryId, {
    bool includeAnchor = false,
    String? reason,
  }) async {
    if (_disposed) return null;
    final remote = _remoteDelegate;
    if (remote != null) {
      final outcome = await remote.onResetMainline?.call(
        anchorEntryId,
        includeAnchor: includeAnchor,
        reason: reason,
      );
      if (outcome != null && !outcome.noOp) {
        _engineCanUndoMainlineReset = true;
        notifyListeners();
      }
      return outcome;
    }
    ensureEntriesLoaded();

    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) return null;
      final res = await _acpdEngine!.resetMainline(
        sessionId: _state.id,
        anchorEntryId: anchorEntryId,
        includeAnchor: includeAnchor,
        reason: reason,
      );
      if (res.isEmpty) return null;
      final noOp = res['noOp'] == true;
      if (!noOp) {
        _engineCanUndoMainlineReset = true;
        notifyListeners();
      }
      return MainlineResetOutcome(
        anchorEntryId: (res['anchorEntryId'] as String?) ?? anchorEntryId,
        previousEpoch:
            (res['previousEpoch'] as num?)?.toInt() ??
            (noOp
                ? _state.mainlineEpoch
                : (_state.mainlineEpoch > 0 ? _state.mainlineEpoch - 1 : 0)),
        mainlineEpoch:
            (res['mainlineEpoch'] as num?)?.toInt() ?? _state.mainlineEpoch,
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
        noOp: noOp,
      );
    }

    final anchorIdx = _state.entries.indexWhere(
      (e) => e.id == anchorEntryId && e.branchId == null && !e.detached,
    );
    if (anchorIdx < 0) return null;

    if (includeAnchor) {
      final hasPriorMainline = _state.entries
          .take(anchorIdx)
          .any((e) => e.branchId == null && !e.detached);
      if (!hasPriorMainline) {
        throw StateError(
          'cannot_reset_first_turn: cannot reset the first mainline turn inclusively.',
        );
      }
    }

    final previousEpoch = _state.mainlineEpoch;
    final nextEpoch = previousEpoch + 1;

    final startIdx = includeAnchor ? anchorIdx : anchorIdx + 1;
    final detachedMainlineIds = <String>{};
    for (var i = startIdx; i < _state.entries.length; i++) {
      final entry = _state.entries[i];
      if (entry.branchId == null && !entry.detached) {
        detachedMainlineIds.add(entry.id);
      }
    }

    final detachedBranchIds = <String>{};
    for (final branch in _state.sideBranches) {
      if (branch.status != SideBranchStatus.detached &&
          detachedMainlineIds.contains(branch.anchorEntryId)) {
        detachedBranchIds.add(branch.branchId);
      }
    }

    final detachedEntryIds = <String>[];
    final detachedEntrySet = <String>{};
    for (final entry in _state.entries) {
      final shouldDetach =
          !entry.detached &&
          (detachedMainlineIds.contains(entry.id) ||
              (entry.branchId != null &&
                  detachedBranchIds.contains(entry.branchId)));
      if (shouldDetach) {
        detachedEntryIds.add(entry.id);
        detachedEntrySet.add(entry.id);
      }
    }

    // Surviving non-detached landed branches whose summary entry falls inside
    // `detachedEntrySet` must revert to `active` so no dangling pointers remain (#14).
    final unlandedBranchIds = <String>[];
    final unlandedBranchSet = <String>{};
    for (final branch in _state.sideBranches) {
      if (!detachedBranchIds.contains(branch.branchId) &&
          branch.status == SideBranchStatus.landed &&
          branch.summaryEntryId != null &&
          detachedEntrySet.contains(branch.summaryEntryId)) {
        unlandedBranchIds.add(branch.branchId);
        unlandedBranchSet.add(branch.branchId);
      }
    }

    // No-op guard (#15): do not bump epoch, invalidate handles, or overwrite undo!
    if (detachedEntryIds.isEmpty &&
        detachedBranchIds.isEmpty &&
        unlandedBranchIds.isEmpty) {
      return MainlineResetOutcome(
        anchorEntryId: anchorEntryId,
        previousEpoch: previousEpoch,
        mainlineEpoch: previousEpoch,
        detachedEntryIds: const <String>[],
        detachedBranchIds: const <String>[],
        unlandedBranchIds: const <String>[],
        noOp: true,
      );
    }

    final previousBranchStates = <String, _BranchResetBackup>{};
    final updatedBranches = <SideBranch>[];
    for (final branch in _state.sideBranches) {
      if (detachedBranchIds.contains(branch.branchId)) {
        previousBranchStates[branch.branchId] = (
          status: branch.status,
          detachedAtEpoch: branch.detachedAtEpoch,
          summaryEntryId: branch.summaryEntryId,
          landedAt: branch.landedAt,
          landedBy: branch.landedBy,
          mergeGroupId: branch.mergeGroupId,
        );
        updatedBranches.add(
          branch.copyWith(
            status: SideBranchStatus.detached,
            detachedAtEpoch: nextEpoch,
          ),
        );
      } else if (unlandedBranchSet.contains(branch.branchId)) {
        previousBranchStates[branch.branchId] = (
          status: branch.status,
          detachedAtEpoch: branch.detachedAtEpoch,
          summaryEntryId: branch.summaryEntryId,
          landedAt: branch.landedAt,
          landedBy: branch.landedBy,
          mergeGroupId: branch.mergeGroupId,
        );
        updatedBranches.add(
          branch.copyWith(
            status: SideBranchStatus.active,
            clearSummaryEntryId: true,
            clearLandedAt: true,
            clearLandedBy: true,
            clearMergeGroupId: true,
          ),
        );
      } else {
        updatedBranches.add(branch);
      }
    }

    final updatedEntries = <TranscriptEntry>[
      for (final entry in _state.entries)
        if (detachedEntrySet.contains(entry.id))
          entry.withDetached(true, atEpoch: nextEpoch)
        else
          entry,
    ];

    final invalidatedAffinities = <String, ProviderSessionAffinity>{
      for (final kv in _state.providerSessions.entries)
        kv.key: kv.value.mainlineEpoch <= previousEpoch
            ? kv.value.copyWith(invalidated: true)
            : kv.value,
    };
    final invalidatedHandles = _state.branchHandles
        .map(
          (h) =>
              (h.mainlineEpoch <= previousEpoch &&
                  h.status == BranchHandleStatus.active)
              ? h.copyWith(status: BranchHandleStatus.invalidated)
              : h,
        )
        .toList(growable: false);

    _lastMainlineResetUndo = _MainlineResetUndoRecord(
      previousEpoch: previousEpoch,
      resetEpoch: nextEpoch,
      detachedEntryIds: detachedEntrySet,
      previousBranchStates: previousBranchStates,
      previousAffinities: Map<String, ProviderSessionAffinity>.of(
        _state.providerSessions,
      ),
      previousHandles: List<BranchHandle>.of(_state.branchHandles),
      previousAcpSessionId: _state.acpSessionId,
    );

    _updateState(
      _state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
        mainlineEpoch: nextEpoch,
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        branchHandles: List<BranchHandle>.unmodifiable(invalidatedHandles),
        providerSessions: Map<String, ProviderSessionAffinity>.unmodifiable(
          invalidatedAffinities,
        ),
        clearAcpSessionId: true,
        updatedAt: _clock(),
      ),
    );

    return MainlineResetOutcome(
      anchorEntryId: anchorEntryId,
      previousEpoch: previousEpoch,
      mainlineEpoch: nextEpoch,
      detachedEntryIds: List<String>.unmodifiable(detachedEntryIds),
      detachedBranchIds: List<String>.unmodifiable(detachedBranchIds),
      unlandedBranchIds: List<String>.unmodifiable(unlandedBranchIds),
      noOp: false,
    );
  }

  /// Reverts the most recent [resetMainline] tombstone cascade (ADR 0007).
  Future<bool> undoLastMainlineReset() async {
    if (_disposed) return false;
    final remote = _remoteDelegate;
    if (remote != null) {
      final ok = await remote.onUndoMainlineReset?.call() ?? false;
      if (ok) {
        _engineCanUndoMainlineReset = false;
        notifyListeners();
      }
      return ok;
    }

    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) return false;
      await _acpdEngine!.undoMainlineReset(sessionId: _state.id);
      _engineCanUndoMainlineReset = false;
      _lastMainlineResetUndo = null;
      notifyListeners();
      return true;
    }

    final undo = _lastMainlineResetUndo;
    if (undo == null || _state.mainlineEpoch != undo.resetEpoch) return false;

    final restoredEntries = _state.entries
        .map(
          (e) => (undo.detachedEntryIds.contains(e.id) && e.detached)
              ? e.withDetached(false)
              : e,
        )
        .toList(growable: false);
    final restoredBranches = _state.sideBranches
        .map((b) {
          final prev = undo.previousBranchStates[b.branchId];
          if (prev == null) return b;
          return b.copyWith(
            status: prev.status,
            detachedAtEpoch: prev.detachedAtEpoch,
            clearDetachedAtEpoch: prev.detachedAtEpoch == null,
            summaryEntryId: prev.summaryEntryId,
            clearSummaryEntryId: prev.summaryEntryId == null,
            landedAt: prev.landedAt,
            clearLandedAt: prev.landedAt == null,
            landedBy: prev.landedBy,
            clearLandedBy: prev.landedBy == null,
            mergeGroupId: prev.mergeGroupId,
            clearMergeGroupId: prev.mergeGroupId == null,
          );
        })
        .toList(growable: false);

    _lastMainlineResetUndo = null;
    _updateState(
      _state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(restoredEntries),
        mainlineEpoch: undo.previousEpoch,
        sideBranches: List<SideBranch>.unmodifiable(restoredBranches),
        branchHandles: List<BranchHandle>.unmodifiable(undo.previousHandles),
        providerSessions: Map<String, ProviderSessionAffinity>.unmodifiable(
          undo.previousAffinities,
        ),
        acpSessionId: undo.previousAcpSessionId,
        clearAcpSessionId: undo.previousAcpSessionId == null,
        updatedAt: _clock(),
      ),
    );

    return true;
  }

  /// Triggers terminal upstream disposal (`session/close` + capability-gated
  /// `session/delete`) for a side branch via `acpd-core` and marks matching
  /// [BranchHandle] records as [BranchHandleStatus.disposed] (ADR 0007).
  Future<void> disposeBranch({
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  }) async {
    if (_disposed) return;
    final remote = _remoteDelegate;
    if (remote != null) {
      await remote.onDisposeBranch?.call(
        branchId: branchId,
        agentProfileId: agentProfileId,
        reason: reason,
      );
      return;
    }
    if (isRustEngineBacked) {
      try {
        await ensureRustEngineHydrated();
        if (_disposed) return;
        await _acpdEngine!.disposeBranch(
          sessionId: _state.id,
          branchId: branchId,
          agentProfileId: agentProfileId,
          reason: reason,
        );
      } catch (error) {
        debugPrint(
          'SessionController(Rust).disposeBranch($branchId) failed: $error',
        );
      }
    }

    var changed = false;
    final updatedHandles = _state.branchHandles
        .map((h) {
          final matches =
              h.branchId == branchId &&
              (agentProfileId == null || h.agentProfileId == agentProfileId);
          if (matches && h.status != BranchHandleStatus.disposed) {
            changed = true;
            return h.copyWith(status: BranchHandleStatus.disposed);
          }
          return h;
        })
        .toList(growable: false);
    if (changed) {
      _updateState(
        _state.copyWith(
          branchHandles: List<BranchHandle>.unmodifiable(updatedHandles),
          updatedAt: _clock(),
        ),
      );
    }
  }

  /// Fans out a single prompt across one or more target models in parallel as
  /// isolated attached side branches (`session.branch.broadcast`, ADR 0007 M2).
  ///
  /// Enforces `max_fanout_depth = 1`, `1 <= targets.length <= 10`, and requires
  /// `bypassPermissions == true` when any target binds a `worktreePath`.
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
  }) async {
    if (_disposed) return const <SideBranch>[];
    if (fanoutDepth >= 1) {
      throw StateError(
        'max_fanout_depth_exceeded: nested fan-out beyond depth 1 is disallowed.',
      );
    }
    if (targets.isEmpty) {
      throw ArgumentError('broadcastPrompt requires at least one target.');
    }
    if (targets.length > kMaxBroadcastTargets) {
      throw StateError(
        'max_fanout_targets_exceeded: at most $kMaxBroadcastTargets targets may be broadcast per turn.',
      );
    }
    for (final target in targets) {
      if (target.worktreePath != null &&
          target.worktreePath!.trim().isNotEmpty &&
          !target.bypassPermissions) {
        throw StateError(
          'bypass_permissions_required: worktree-bound side branch for "${target.agentProfileId}" requires bypassPermissions=true.',
        );
      }
    }

    final effectivePolicy =
        returnPolicy ??
        (autoLand ? BranchReturnPolicy.direct : BranchReturnPolicy.manual);
    final effectiveAutoLand =
        autoLand || effectivePolicy == BranchReturnPolicy.direct;

    final remote = _remoteDelegate;
    if (remote != null) {
      return await remote.onBroadcastPrompt?.call(
            prompt: prompt,
            targets: targets,
            anchorEntryId: anchorEntryId,
            autoLand: effectiveAutoLand,
            returnPolicy: effectivePolicy,
            maxRounds: maxRounds,
            fanoutDepth: fanoutDepth,
            directInsertMaxChars: directInsertMaxChars,
            attachments: attachments,
          ) ??
          const <SideBranch>[];
    }

    ensureEntriesLoaded();
    final attSummaries = attachments
        .map(PromptAttachmentSummary.fromAttachment)
        .toList(growable: false);

    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) return const <SideBranch>[];
      await _ensureTargetProfilesRegistered(
        targets.map((t) => t.agentProfileId),
      );
      final allReadOnly = targets.every(
        (t) =>
            !(t.worktreePath != null &&
                t.worktreePath!.trim().isNotEmpty &&
                t.bypassPermissions),
      );
      final runtime = await collectBranchRuntimeOverrides(
        readOnly: allReadOnly,
      );
      if (_disposed) return const <SideBranch>[];
      List<Map<String, Object?>>? encodedBlocks;
      if (attachments.isNotEmpty) {
        final adapter = AgentAdapterFactory.forProfile(_profile);
        final built = await adapter.buildPromptBlocks(
          text: prompt.trim(),
          attachments: attachments,
          capabilities: const PromptCapabilities(
            image: true,
            audio: true,
            embeddedContext: true,
          ),
        );
        encodedBlocks = built.map((b) => b.toJson()).toList(growable: false);
      }
      final res = await _acpdEngine!.broadcastBranches(
        sessionId: _state.id,
        prompt: prompt,
        targets: targets,
        anchorEntryId: anchorEntryId,
        autoLand: effectiveAutoLand,
        returnPolicy: effectivePolicy,
        maxRounds: maxRounds,
        fanoutDepth: fanoutDepth,
        directInsertMaxChars: directInsertMaxChars,
        blocks: encodedBlocks,
        attachments: attSummaries.isNotEmpty
            ? attSummaries.map((a) => a.toJson()).toList(growable: false)
            : null,
        mcpServers: runtime.mcpServers,
        envOverrides: runtime.envOverrides,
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

    // Local / offline fallback (also exercised by contract tests without FFI):
    final now = _clock();
    final nextEntries = List<TranscriptEntry>.of(_state.entries);
    String resolvedAnchor;
    if (anchorEntryId != null && anchorEntryId.trim().isNotEmpty) {
      final exists = nextEntries.any(
        (e) => e.id == anchorEntryId && e.branchId == null && !e.detached,
      );
      if (!exists) {
        throw StateError(
          'Anchor entry "$anchorEntryId" not found on mainline.',
        );
      }
      resolvedAnchor = anchorEntryId;
    } else {
      final promptEntry = UserPromptEntry(
        id: _nextEntryId(),
        timestamp: now,
        text: prompt,
        attachments: attSummaries,
      );
      nextEntries.add(promptEntry);
      resolvedAnchor = promptEntry.id;
    }

    final created = <SideBranch>[];
    for (var i = 0; i < targets.length; i++) {
      final target = targets[i];
      final branchId =
          'br_${target.agentProfileId}_${now.microsecondsSinceEpoch}_$i';
      created.add(
        SideBranch(
          branchId: branchId,
          anchorEntryId: resolvedAnchor,
          agentProfileId: target.agentProfileId,
          status: SideBranchStatus.active,
          mainlineEpoch: _state.mainlineEpoch,
          title: target.title,
          worktreePath: target.worktreePath,
          returnPolicy: effectivePolicy,
          createdAt: now,
          updatedAt: now,
        ),
      );
    }

    _updateState(
      _state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(nextEntries),
        sideBranches: List<SideBranch>.unmodifiable([
          ..._state.sideBranches,
          ...created,
        ]),
        updatedAt: now,
      ),
    );
    return List<SideBranch>.unmodifiable(created);
  }

  /// Forks a single attached side branch from [anchorEntryId] (`session.branch.fork`).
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
  }) async {
    if (_disposed) return null;
    if (fanoutDepth >= 1) {
      throw StateError(
        'max_fanout_depth_exceeded: nested fan-out beyond depth 1 is disallowed.',
      );
    }
    if (worktreePath != null &&
        worktreePath.trim().isNotEmpty &&
        !bypassPermissions) {
      throw StateError(
        'bypass_permissions_required: worktree-bound side branch for "$agentProfileId" requires bypassPermissions=true.',
      );
    }
    final trimmedPrompt = prompt?.trim();
    final effectivePrompt = (trimmedPrompt != null && trimmedPrompt.isNotEmpty)
        ? trimmedPrompt
        : null;
    final effectivePolicy =
        returnPolicy ??
        (autoLand ? BranchReturnPolicy.direct : BranchReturnPolicy.manual);
    final effectiveAutoLand =
        autoLand || effectivePolicy == BranchReturnPolicy.direct;

    final remote = _remoteDelegate;
    if (remote != null) {
      return remote.onForkBranch?.call(
        anchorEntryId: anchorEntryId,
        agentProfileId: agentProfileId,
        prompt: effectivePrompt,
        title: title,
        worktreePath: worktreePath,
        bypassPermissions: bypassPermissions,
        autoLand: effectiveAutoLand,
        returnPolicy: effectivePolicy,
        configOverrides: configOverrides,
        fanoutDepth: fanoutDepth,
      );
    }

    ensureEntriesLoaded();
    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) return null;
      await _ensureTargetProfilesRegistered(<String>[agentProfileId]);
      final isReadOnly =
          !(worktreePath != null &&
              worktreePath.trim().isNotEmpty &&
              bypassPermissions);
      final runtime = await collectBranchRuntimeOverrides(readOnly: isReadOnly);
      if (_disposed) return null;
      final res = await _acpdEngine!.forkBranch(
        sessionId: _state.id,
        anchorEntryId: anchorEntryId,
        agentProfileId: agentProfileId,
        prompt: effectivePrompt,
        title: title,
        worktreePath: worktreePath,
        bypassPermissions: bypassPermissions,
        autoLand: effectiveAutoLand,
        returnPolicy: effectivePolicy,
        configOverrides: configOverrides,
        fanoutDepth: fanoutDepth,
        mcpServers: runtime.mcpServers,
        envOverrides: runtime.envOverrides,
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

    // Local / offline fallback:
    final anchorExists = _state.entries.any(
      (e) => e.id == anchorEntryId && e.branchId == null && !e.detached,
    );
    if (!anchorExists) {
      throw StateError('Anchor entry "$anchorEntryId" not found on mainline.');
    }
    final now = _clock();
    final branchId = 'br_${agentProfileId}_${now.microsecondsSinceEpoch}_0';
    final branch = SideBranch(
      branchId: branchId,
      anchorEntryId: anchorEntryId,
      agentProfileId: agentProfileId,
      status: SideBranchStatus.active,
      mainlineEpoch: _state.mainlineEpoch,
      title: title,
      worktreePath: worktreePath,
      returnPolicy: effectivePolicy,
      createdAt: now,
      updatedAt: now,
    );
    final nextEntries = List<TranscriptEntry>.of(_state.entries);
    if (effectivePrompt != null) {
      nextEntries.add(
        UserPromptEntry(
          id: _nextEntryId(),
          timestamp: now,
          text: effectivePrompt,
          branchId: branchId,
        ),
      );
    }
    _updateState(
      _state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(nextEntries),
        sideBranches: List<SideBranch>.unmodifiable([
          ..._state.sideBranches,
          branch,
        ]),
        updatedAt: now,
      ),
    );
    return branch;
  }

  /// Resolves the direct-insert character threshold per ADR 0007 §3.2
  /// (`POLYGLOT_BRANCH_INLINE_MAX_CHARS`, default 2000, compatibility fallback
  /// `POLYGLOT_BRANCH_DIRECT_INSERT_MAX_CHARS`).
  static int resolveDirectInsertMaxChars(int? override) {
    final envPrimary = int.tryParse(
      Platform.environment['POLYGLOT_BRANCH_INLINE_MAX_CHARS'] ?? '',
    );
    final envCompat = int.tryParse(
      Platform.environment['POLYGLOT_BRANCH_DIRECT_INSERT_MAX_CHARS'] ?? '',
    );
    return (override ?? envPrimary ?? envCompat ?? 2000).clamp(1, 100000);
  }

  /// Lands an active side branch back onto canonical `main` (`session.branch.land`).
  ///
  /// Uses direct insertion when a single-turn branch reply is within
  /// [directInsertMaxChars] (or `POLYGLOT_BRANCH_INLINE_MAX_CHARS`, default
  /// 2000 chars); otherwise lands the concise return summary linked via
  /// `summaryOfBranchId`. Defaults to additive landing (`switchAdopted: false`).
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
  }) async {
    if (_disposed) return null;
    final remote = _remoteDelegate;
    if (remote != null) {
      return remote.onLandBranch?.call(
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
    }
    ensureEntriesLoaded();

    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) return null;
      final res = await _acpdEngine!.landBranch(
        sessionId: _state.id,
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

    final idx = _state.sideBranches.indexWhere(
      (b) => b.branchId == branchId && b.status != SideBranchStatus.detached,
    );
    if (idx < 0) return null;
    final branch = _state.sideBranches[idx];

    final branchReplies = _state.entries
        .whereType<AssistantMessageEntry>()
        .where((e) => e.branchId == branchId && !e.detached)
        .toList(growable: false);
    final threshold = resolveDirectInsertMaxChars(directInsertMaxChars);

    final trimmedExplicit = summaryText?.trim();
    late final String landedText;
    late final bool directInserted;
    if (trimmedExplicit != null && trimmedExplicit.isNotEmpty) {
      landedText = trimmedExplicit;
      directInserted = false;
    } else {
      final latest = branchReplies.isNotEmpty
          ? branchReplies.last.text.trim()
          : '';
      if (latest.isEmpty) {
        return null;
      }
      if (branchReplies.length <= 1 && latest.length <= threshold) {
        landedText = latest;
        directInserted = true;
      } else {
        landedText = latest.length > threshold
            ? '${latest.substring(0, threshold)}…'
            : latest;
        directInserted = false;
      }
    }

    final effectiveLandedBy = landedBy ?? BranchLandedBy.user;
    final landedSiblings = _state.sideBranches
        .where(
          (b) =>
              b.branchId != branchId &&
              b.anchorEntryId == branch.anchorEntryId &&
              b.status == SideBranchStatus.landed,
        )
        .toList(growable: false);
    final supersededSiblingSummaryIds = <String>[];
    if (switchAdopted) {
      for (final b in landedSiblings) {
        if (b.summaryEntryId != null && b.summaryEntryId!.isNotEmpty) {
          supersededSiblingSummaryIds.add(b.summaryEntryId!);
        }
      }
    }
    final now = _clock();
    final explicitMergeGroup = mergeGroupId?.trim();
    String? resolvedMergeGroupId;
    if (explicitMergeGroup != null && explicitMergeGroup.isNotEmpty) {
      resolvedMergeGroupId = explicitMergeGroup;
    } else if (!switchAdopted && landedSiblings.isNotEmpty) {
      String? existingGroup;
      for (final sibling in landedSiblings) {
        if (sibling.mergeGroupId != null &&
            sibling.mergeGroupId!.trim().isNotEmpty) {
          existingGroup = sibling.mergeGroupId!.trim();
          break;
        }
      }
      resolvedMergeGroupId =
          existingGroup ?? 'mg_${now.microsecondsSinceEpoch}';
    } else if (!switchAdopted &&
        branch.mergeGroupId != null &&
        branch.mergeGroupId!.trim().isNotEmpty) {
      resolvedMergeGroupId = branch.mergeGroupId!.trim();
    }

    final firstSiblingReplaceId = supersededSiblingSummaryIds.isNotEmpty
        ? supersededSiblingSummaryIds.first
        : null;
    final targetReplaceId =
        replaceSummaryEntryId ?? branch.summaryEntryId ?? firstSiblingReplaceId;
    final existingIdx = targetReplaceId != null
        ? _state.entries.indexWhere(
            (e) => e.id == targetReplaceId && !e.detached,
          )
        : -1;

    final updatedEntries = List<TranscriptEntry>.of(_state.entries);
    late final AssistantMessageEntry summaryEntry;
    late final bool replacedExisting;
    if (existingIdx >= 0) {
      summaryEntry = AssistantMessageEntry(
        id: updatedEntries[existingIdx].id,
        timestamp: now,
        text: landedText,
        isStreaming: false,
        agentId: branch.agentProfileId,
        summaryOfBranchId: branchId,
        landedBy: effectiveLandedBy,
        mergeGroupId: resolvedMergeGroupId,
      );
      updatedEntries[existingIdx] = summaryEntry;
      replacedExisting = true;
    } else {
      summaryEntry = AssistantMessageEntry(
        id: _nextEntryId(),
        timestamp: now,
        text: landedText,
        isStreaming: false,
        agentId: branch.agentProfileId,
        summaryOfBranchId: branchId,
        landedBy: effectiveLandedBy,
        mergeGroupId: resolvedMergeGroupId,
      );
      updatedEntries.add(summaryEntry);
      replacedExisting = false;
    }

    // Backfill shared `mergeGroupId` onto already-landed sibling mainline
    // entries when additive landing converges 2+ siblings at the same anchor (#1).
    if (!switchAdopted &&
        resolvedMergeGroupId != null &&
        landedSiblings.isNotEmpty) {
      final siblingSummaryIds = <String>{
        for (final s in landedSiblings)
          if (s.summaryEntryId != null && s.summaryEntryId!.isNotEmpty)
            s.summaryEntryId!,
      };
      for (var i = 0; i < updatedEntries.length; i++) {
        final e = updatedEntries[i];
        if (e is AssistantMessageEntry &&
            !e.detached &&
            e.branchId == null &&
            siblingSummaryIds.contains(e.id) &&
            e.mergeGroupId != resolvedMergeGroupId) {
          updatedEntries[i] = e.copyWith(mergeGroupId: resolvedMergeGroupId);
        }
      }
    }

    // Detach any remaining superseded sibling summary entries so multi-sibling
    // `switchAdopted: true` never leaves orphaned ghost messages on `main`.
    final extraDetachSummaryIds = <String>{
      for (final sid in supersededSiblingSummaryIds)
        if (sid != summaryEntry.id) sid,
    };
    final shouldBumpEpoch =
        replacedExisting || extraDetachSummaryIds.isNotEmpty;
    final nextEpoch = shouldBumpEpoch
        ? _state.mainlineEpoch + 1
        : _state.mainlineEpoch;
    if (extraDetachSummaryIds.isNotEmpty) {
      for (var i = 0; i < updatedEntries.length; i++) {
        final e = updatedEntries[i];
        if (extraDetachSummaryIds.contains(e.id) && !e.detached) {
          updatedEntries[i] = e.withDetached(true, atEpoch: nextEpoch);
        }
      }
    }

    final updatedBranches = List<SideBranch>.of(_state.sideBranches);
    if (switchAdopted) {
      for (var i = 0; i < updatedBranches.length; i++) {
        final sibling = updatedBranches[i];
        if (sibling.branchId != branchId &&
            sibling.anchorEntryId == branch.anchorEntryId &&
            sibling.status == SideBranchStatus.landed) {
          updatedBranches[i] = sibling.copyWith(
            status: SideBranchStatus.active,
            clearSummaryEntryId: true,
            clearLandedAt: true,
            clearLandedBy: true,
            clearMergeGroupId: true,
            updatedAt: now,
          );
        }
      }
    } else if (resolvedMergeGroupId != null && landedSiblings.isNotEmpty) {
      for (var i = 0; i < updatedBranches.length; i++) {
        final sibling = updatedBranches[i];
        if (sibling.branchId != branchId &&
            sibling.anchorEntryId == branch.anchorEntryId &&
            sibling.status == SideBranchStatus.landed &&
            sibling.mergeGroupId != resolvedMergeGroupId) {
          updatedBranches[i] = sibling.copyWith(
            mergeGroupId: resolvedMergeGroupId,
            updatedAt: now,
          );
        }
      }
    }
    updatedBranches[idx] = branch.copyWith(
      status: SideBranchStatus.landed,
      summaryEntryId: summaryEntry.id,
      mergeGroupId: resolvedMergeGroupId,
      clearMergeGroupId: resolvedMergeGroupId == null,
      landedAt: now,
      landedBy: effectiveLandedBy,
      hasUnlandedUpdates: false,
      updatedAt: now,
    );

    final nextAffinities = shouldBumpEpoch
        ? Map<String, ProviderSessionAffinity>.unmodifiable(
            <String, ProviderSessionAffinity>{
              for (final kv in _state.providerSessions.entries)
                kv.key: kv.value.mainlineEpoch < nextEpoch
                    ? kv.value.copyWith(invalidated: true)
                    : kv.value,
            },
          )
        : _state.providerSessions;
    final nextHandles = shouldBumpEpoch
        ? List<BranchHandle>.unmodifiable(
            _state.branchHandles.map(
              (h) =>
                  h.branchId == 'main' &&
                      h.mainlineEpoch < nextEpoch &&
                      h.status == BranchHandleStatus.active
                  ? h.copyWith(status: BranchHandleStatus.invalidated)
                  : h,
            ),
          )
        : _state.branchHandles;

    _updateState(
      _state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
        mainlineEpoch: nextEpoch,
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        providerSessions: nextAffinities,
        branchHandles: nextHandles,
        clearAcpSessionId: shouldBumpEpoch,
        updatedAt: now,
      ),
    );

    if (disposeUpstream) {
      await disposeBranch(
        branchId: branchId,
        agentProfileId: branch.agentProfileId,
        reason: BranchDisposalReason.landed,
      );
    }

    return BranchLandOutcome(
      branchId: branchId,
      summaryEntryId: summaryEntry.id,
      directInserted: directInserted,
      disposedUpstream: disposeUpstream,
      replacedExisting: replacedExisting,
      mainlineEpoch: nextEpoch,
      mergeGroupId: resolvedMergeGroupId,
    );
  }

  /// Atomically lands multiple side branches onto `main` in exact caller order
  /// via `session.branch.land_batch`, with graceful sequential fallback.
  Future<BranchLandBatchOutcome?> landBranches({
    required List<String> branchIds,
    bool switchAdopted = false,
    Map<String, String>? summaryTexts,
    int? directInsertMaxChars,
    bool disposeUpstream = true,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization = false,
  }) async {
    if (_disposed) return null;
    final orderedIds = <String>[];
    final seen = <String>{};
    for (final raw in branchIds) {
      final clean = raw.trim();
      if (clean.isNotEmpty && seen.add(clean)) {
        orderedIds.add(clean);
      }
    }
    if (orderedIds.isEmpty) return null;

    final remote = _remoteDelegate;
    if (remote != null) {
      if (remote.onLandBranches != null) {
        return remote.onLandBranches!(
          branchIds: orderedIds,
          switchAdopted: switchAdopted,
          summaryTexts: summaryTexts,
          directInsertMaxChars: directInsertMaxChars,
          disposeUpstream: disposeUpstream,
          landedBy: landedBy,
          mergeGroupId: mergeGroupId,
          skipSummarization: skipSummarization,
        );
      }
      final items = <BranchLandOutcome>[];
      for (var i = 0; i < orderedIds.length; i++) {
        final bid = orderedIds[i];
        final outcome = await landBranch(
          branchId: bid,
          summaryText: summaryTexts?[bid],
          directInsertMaxChars: directInsertMaxChars,
          disposeUpstream: disposeUpstream,
          switchAdopted: switchAdopted && i == 0,
          landedBy: landedBy,
          mergeGroupId: mergeGroupId,
          skipSummarization: skipSummarization,
        );
        if (outcome != null) items.add(outcome);
      }
      final resolvedGroup =
          mergeGroupId ??
          items.where((i) => i.mergeGroupId != null).firstOrNull?.mergeGroupId;
      return BranchLandBatchOutcome(
        mainlineEpoch: _state.mainlineEpoch,
        items: List<BranchLandOutcome>.unmodifiable(items),
        mergeGroupId: resolvedGroup,
      );
    }

    ensureEntriesLoaded();
    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) return null;
      try {
        final res = await _acpdEngine!.landBranchesBatch(
          sessionId: _state.id,
          branchIds: orderedIds,
          switchAdopted: switchAdopted,
          summaryTexts: summaryTexts,
          directInsertMaxChars: directInsertMaxChars,
          disposeUpstream: disposeUpstream,
          landedBy: landedBy,
          mergeGroupId: mergeGroupId,
          skipSummarization: skipSummarization,
        );
        final rawBatchMg = (res['mergeGroupId'] as String?)?.trim();
        final batchMg = rawBatchMg != null && rawBatchMg.isNotEmpty
            ? rawBatchMg
            : null;
        final rawItems = res['items'];
        final items = rawItems is List
            ? rawItems
                  .whereType<Map<Object?, Object?>>()
                  .map((m) {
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
                  })
                  .toList(growable: false)
            : const <BranchLandOutcome>[];
        return BranchLandBatchOutcome(
          mainlineEpoch:
              (res['mainlineEpoch'] as num?)?.toInt() ?? _state.mainlineEpoch,
          items: List<BranchLandOutcome>.unmodifiable(items),
          mergeGroupId: batchMg,
        );
      } catch (err) {
        final msg = err.toString().toLowerCase();
        if (!msg.contains('unknown') &&
            !msg.contains('unsupported') &&
            !msg.contains('not found')) {
          rethrow;
        }
        // Older `acpd` binary without `session.branch.land_batch`: fall back cleanly.
      }
    }

    final explicitMg = mergeGroupId?.trim();
    final batchMg = (explicitMg != null && explicitMg.isNotEmpty)
        ? explicitMg
        : (orderedIds.length >= 2
              ? 'mg_${_clock().microsecondsSinceEpoch}'
              : null);
    final items = <BranchLandOutcome>[];
    for (var i = 0; i < orderedIds.length; i++) {
      final bid = orderedIds[i];
      final outcome = await landBranch(
        branchId: bid,
        summaryText: summaryTexts?[bid],
        directInsertMaxChars: directInsertMaxChars,
        disposeUpstream: disposeUpstream,
        switchAdopted: switchAdopted && i == 0,
        landedBy: landedBy,
        mergeGroupId: batchMg,
        skipSummarization: skipSummarization,
      );
      if (outcome != null) items.add(outcome);
    }
    final resolvedGroup =
        batchMg ??
        items.where((i) => i.mergeGroupId != null).firstOrNull?.mergeGroupId;
    return BranchLandBatchOutcome(
      mainlineEpoch: _state.mainlineEpoch,
      items: List<BranchLandOutcome>.unmodifiable(items),
      mergeGroupId: resolvedGroup,
    );
  }

  /// Cancels an in-flight turn on a single side branch without interrupting `main`
  /// (`session.branch.cancel`).
  Future<bool> cancelBranch({required String branchId}) async {
    if (_disposed) return false;
    final remote = _remoteDelegate;
    if (remote != null) {
      return await remote.onCancelBranch?.call(branchId: branchId) ?? false;
    }
    ensureEntriesLoaded();
    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) return false;
      await _acpdEngine!.cancelBranch(sessionId: _state.id, branchId: branchId);
      return true;
    }

    final idx = _state.sideBranches.indexWhere((b) => b.branchId == branchId);
    if (idx < 0) return false;
    final now = _clock();
    final updatedEntries = _state.entries
        .map((entry) {
          if (entry.branchId != branchId) return entry;
          if (entry is AssistantMessageEntry && entry.isStreaming) {
            return entry.copyWith(isStreaming: false);
          }
          if (entry is ThoughtEntry && !entry.isCompleted) {
            return entry.copyWith(completedAt: now);
          }
          if (entry is ToolCallEntry &&
              (entry.status == ToolCallStatus.pending ||
                  entry.status == ToolCallStatus.inProgress)) {
            return entry.copyWith(status: ToolCallStatus.failed);
          }
          return entry;
        })
        .toList(growable: false);
    final updatedBranches = List<SideBranch>.of(_state.sideBranches);
    updatedBranches[idx] = updatedBranches[idx].copyWith(
      turnStatus: BranchTurnStatus.idle,
      updatedAt: now,
    );
    _updateState(
      _state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        updatedAt: now,
      ),
    );
    return true;
  }

  /// Soft-prunes a side branch (`status = detached` + entry tombstones) and
  /// triggers terminal upstream disposal (`session.branch.prune`).
  Future<bool> pruneBranch({
    required String branchId,
    BranchDisposalReason reason = BranchDisposalReason.pruned,
  }) async {
    if (_disposed) return false;
    final remote = _remoteDelegate;
    if (remote != null) {
      return await remote.onPruneBranch?.call(
            branchId: branchId,
            reason: reason,
          ) ??
          false;
    }
    ensureEntriesLoaded();

    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) return false;
      await _acpdEngine!.pruneBranch(
        sessionId: _state.id,
        branchId: branchId,
        reason: reason,
      );
      return true;
    }

    final idx = _state.sideBranches.indexWhere((b) => b.branchId == branchId);
    if (idx < 0) return false;
    final branch = _state.sideBranches[idx];
    final now = _clock();
    final epoch = _state.mainlineEpoch;

    final updatedBranches = List<SideBranch>.of(_state.sideBranches);
    updatedBranches[idx] = branch.copyWith(
      status: SideBranchStatus.detached,
      detachedAtEpoch: epoch,
      updatedAt: now,
    );
    final updatedEntries = _state.entries
        .map(
          (e) => (e.branchId == branchId && !e.detached)
              ? e.withDetached(true, atEpoch: epoch)
              : e,
        )
        .toList(growable: false);

    _updateState(
      _state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        updatedAt: now,
      ),
    );

    await disposeBranch(
      branchId: branchId,
      agentProfileId: branch.agentProfileId,
      reason: reason,
    );
    return true;
  }

  /// Pull-on-demand mainline delta, sibling summary index, and optional sibling
  /// peer-awareness transcript read (`session.branch.peek`, ADR 0007 M2/M3).
  Future<BranchPeekResult> peekBranch({
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) async {
    final remote = _remoteDelegate;
    if (remote != null && remote.onPeekBranch != null) {
      return remote.onPeekBranch!(
        branchId: branchId,
        sinceEntryId: sinceEntryId,
        includeSiblingSummaries: includeSiblingSummaries,
        readBranchId: readBranchId,
      );
    }
    ensureEntriesLoaded();
    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) {
        return BranchPeekResult(
          mainlineEpoch: _state.mainlineEpoch,
          mainlineDelta: const <TranscriptEntry>[],
          siblingSummaries: const <SideBranchSummaryIndex>[],
        );
      }
      final res = await _acpdEngine!.peekBranch(
        sessionId: _state.id,
        branchId: branchId,
        sinceEntryId: sinceEntryId,
        includeSiblingSummaries: includeSiblingSummaries,
        readBranchId: readBranchId,
      );
      final rawDelta = res['mainlineDelta'];
      final rawSiblings = res['siblingSummaries'];
      final rawPeers = res['peerEntries'];
      return BranchPeekResult(
        mainlineEpoch:
            (res['mainlineEpoch'] as num?)?.toInt() ?? _state.mainlineEpoch,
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

    final effectiveSince =
        sinceEntryId ??
        (branchId != null
            ? _state.sideBranches
                  .where((b) => b.branchId == branchId)
                  .map((b) => b.anchorEntryId)
                  .firstOrNull
            : null);

    final activeMain = _state.activeMainlineEntries;
    List<TranscriptEntry> delta;
    if (effectiveSince != null) {
      final pos = activeMain.indexWhere((e) => e.id == effectiveSince);
      delta = pos >= 0
          ? activeMain.sublist(pos + 1)
          : List<TranscriptEntry>.of(activeMain);
    } else {
      delta = List<TranscriptEntry>.of(activeMain);
    }

    final siblings = <SideBranchSummaryIndex>[];
    if (includeSiblingSummaries) {
      for (final b in _state.sideBranches) {
        if (b.status == SideBranchStatus.detached) continue;
        if (branchId != null && b.branchId == branchId) continue;
        final branchEntries = _state.entries
            .where((e) => !e.detached && e.branchId == b.branchId)
            .toList(growable: false);
        String? preview;
        if (b.summaryEntryId != null) {
          final summaryEntry = _state.entries
              .where((e) => e.id == b.summaryEntryId)
              .firstOrNull;
          if (summaryEntry is AssistantMessageEntry) {
            final t = summaryEntry.text.trim();
            if (t.isNotEmpty) {
              preview = t.length > 240 ? '${t.substring(0, 240)}…' : t;
            }
          }
        }
        if (preview == null) {
          for (var i = branchEntries.length - 1; i >= 0; i--) {
            final e = branchEntries[i];
            if (e is AssistantMessageEntry && e.text.trim().isNotEmpty) {
              final t = e.text.trim();
              preview = t.length > 240 ? '${t.substring(0, 240)}…' : t;
              break;
            }
          }
        }
        final isStreaming = branchEntries.any(
          (e) =>
              (e is AssistantMessageEntry && e.isStreaming) ||
              (e is ThoughtEntry && !e.isCompleted),
        );
        final effectiveTurnStatus =
            b.turnStatus ??
            (isStreaming ? BranchTurnStatus.running : BranchTurnStatus.idle);
        siblings.add(
          SideBranchSummaryIndex(
            branchId: b.branchId,
            agentProfileId: b.agentProfileId,
            status: b.status,
            anchorEntryId: b.anchorEntryId,
            summaryEntryId: b.summaryEntryId,
            summaryPreview: preview,
            turnStatus: effectiveTurnStatus,
            messageCount: branchEntries.length,
          ),
        );
      }
    }

    final peerEntries = (readBranchId != null && readBranchId.trim().isNotEmpty)
        ? _state.entries
              .where((e) => !e.detached && e.branchId == readBranchId)
              .toList(growable: false)
        : const <TranscriptEntry>[];

    return BranchPeekResult(
      mainlineEpoch: _state.mainlineEpoch,
      mainlineDelta: List<TranscriptEntry>.unmodifiable(delta),
      siblingSummaries: List<SideBranchSummaryIndex>.unmodifiable(siblings),
      peerEntries: List<TranscriptEntry>.unmodifiable(peerEntries),
    );
  }

  /// Sends an interactive multi-turn follow-up prompt inside an existing side
  /// branch (`session.branch.send`, ADR 0007 M3).
  Future<bool> sendBranchPrompt({
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) async {
    if (_disposed) return false;
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return false;
    final remote = _remoteDelegate;
    if (remote != null) {
      return await remote.onSendBranchPrompt?.call(
            branchId: branchId,
            prompt: trimmed,
            bypassPermissions: bypassPermissions,
          ) ??
          false;
    }
    ensureEntriesLoaded();

    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) return false;
      final existingBranch = _state.sideBranches
          .where((b) => b.branchId == branchId)
          .firstOrNull;
      if (existingBranch != null) {
        await _ensureTargetProfilesRegistered(<String>[
          existingBranch.agentProfileId,
        ]);
      }
      final isReadOnly =
          !(existingBranch?.worktreePath != null &&
              existingBranch!.worktreePath!.trim().isNotEmpty &&
              bypassPermissions);
      final runtime = await collectBranchRuntimeOverrides(readOnly: isReadOnly);
      if (_disposed) return false;
      await _acpdEngine!.sendBranchPrompt(
        sessionId: _state.id,
        branchId: branchId,
        prompt: trimmed,
        bypassPermissions: bypassPermissions,
        mcpServers: runtime.mcpServers,
        envOverrides: runtime.envOverrides,
      );
      return true;
    }

    final idx = _state.sideBranches.indexWhere(
      (b) => b.branchId == branchId && b.status != SideBranchStatus.detached,
    );
    if (idx < 0) return false;

    final now = _clock();
    final followupEntry = UserPromptEntry(
      id: _nextEntryId(),
      timestamp: now,
      text: trimmed,
      branchId: branchId,
    );
    final updatedBranches = List<SideBranch>.of(_state.sideBranches);
    if (updatedBranches[idx].status == SideBranchStatus.landed) {
      updatedBranches[idx] = updatedBranches[idx].copyWith(
        status: SideBranchStatus.active,
        hasUnlandedUpdates: true,
        updatedAt: now,
      );
    }

    _updateState(
      _state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable([
          ..._state.entries,
          followupEntry,
        ]),
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        updatedAt: now,
      ),
    );
    return true;
  }

  /// Updates Turn Graph curation metadata (title, pinned, tags) on a side branch
  /// (`session.branch.update`, ADR 0007 M3).
  Future<bool> updateBranch({
    required String branchId,
    String? title,
    bool? pinned,
    List<String>? tags,
  }) async {
    if (_disposed) return false;
    final remote = _remoteDelegate;
    if (remote != null) {
      return await remote.onUpdateBranch?.call(
            branchId: branchId,
            title: title,
            pinned: pinned,
            tags: tags,
          ) ??
          false;
    }
    ensureEntriesLoaded();

    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) return false;
      await _acpdEngine!.updateBranch(
        sessionId: _state.id,
        branchId: branchId,
        title: title,
        pinned: pinned,
        tags: tags,
      );
      return true;
    }

    final idx = _state.sideBranches.indexWhere((b) => b.branchId == branchId);
    if (idx < 0) return false;
    final current = _state.sideBranches[idx];
    final cleanTags = tags
        ?.map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toSet()
        .toList(growable: false);
    final trimmedTitle = title?.trim();
    final updatedBranches = List<SideBranch>.of(_state.sideBranches);
    updatedBranches[idx] = current.copyWith(
      title: trimmedTitle != null && trimmedTitle.isNotEmpty
          ? trimmedTitle
          : null,
      clearTitle: trimmedTitle != null && trimmedTitle.isEmpty,
      pinned: pinned,
      tags: cleanTags,
      updatedAt: _clock(),
    );

    _updateState(
      _state.copyWith(
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        updatedAt: _clock(),
      ),
    );
    return true;
  }

  /// Restores a previously pruned (`detached`) side branch and its entries
  /// (`session.branch.restore`, Undo prune, ADR 0007 M3).
  Future<bool> restoreBranch({required String branchId}) async {
    if (_disposed) return false;
    final remote = _remoteDelegate;
    if (remote != null) {
      return await remote.onRestoreBranch?.call(branchId: branchId) ?? false;
    }
    ensureEntriesLoaded();

    if (isRustEngineBacked) {
      await ensureRustEngineHydrated();
      if (_disposed) return false;
      await _acpdEngine!.restoreBranch(
        sessionId: _state.id,
        branchId: branchId,
      );
      return true;
    }

    final idx = _state.sideBranches.indexWhere(
      (b) => b.branchId == branchId && b.status == SideBranchStatus.detached,
    );
    if (idx < 0) return false;
    final now = _clock();
    final updatedBranches = List<SideBranch>.of(_state.sideBranches);
    final wasLanded =
        updatedBranches[idx].summaryEntryId != null &&
        updatedBranches[idx].summaryEntryId!.isNotEmpty;
    updatedBranches[idx] = updatedBranches[idx].copyWith(
      status: wasLanded ? SideBranchStatus.landed : SideBranchStatus.active,
      clearDetachedAtEpoch: true,
      updatedAt: now,
    );
    final updatedEntries = _state.entries
        .map(
          (e) => (e.branchId == branchId && e.detached)
              ? e.withDetached(false)
              : e,
        )
        .toList(growable: false);

    _updateState(
      _state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        updatedAt: now,
      ),
    );
    return true;
  }

  /// Cancels the currently running turn via `prompt.cancel`.
  void cancelTurn() {
    final remote = _remoteDelegate;
    if (remote != null) {
      remote.onCancelTurn();
      return;
    }
    if (isRustEngineBacked) {
      _acpdEngine!.cancelTurn(_state.id);
    }
  }

  /// Triggers unified session compaction (`session.compact` on Rust `acpd-core`
  /// or Hub Relay for remote mirrored sessions) (`ADR 0004`, `ADR 0009 v2`).
  Future<void> compactSession({String? instructions}) async {
    if (_disposed) return;
    if (_state.status == SessionStatus.connecting ||
        _state.usage.compactionInProgress) {
      return;
    }
    final remote = _remoteDelegate;
    if (remote != null) {
      if (remote.onCompactSession == null) {
        _applyRustApplyResult(
          HubSessionMapper.applyError(
            _state,
            error: const AgentError(
              message:
                  'This remote relay session does not support session.compact.',
              fixHint:
                  'Upgrade the remote host node to a release with Hub Protocol v1 compaction support.',
            ),
            now: _clock(),
          ),
        );
        return;
      }
      try {
        await remote.onCompactSession!(instructions: instructions);
      } catch (error) {
        debugPrint('SessionController(Remote).compactSession failed: $error');
        final errText = error.toString();
        final isNonFatalBusyReject =
            _state.isBusy ||
            errText.contains('already_compacting') ||
            errText.contains('session_busy');
        if (!_disposed && !isNonFatalBusyReject) {
          final classified = classifyAgentError(error, _profile);
          _applyRustApplyResult(
            HubSessionMapper.applyError(
              _state,
              error: classified,
              now: _clock(),
            ),
          );
        }
      }
      return;
    }
    if (!isRustEngineBacked) {
      _reportEngineUnavailable();
      return;
    }
    try {
      await ensureRustEngineHydrated();
      if (_disposed) return;
      await _acpdEngine!.compactSession(
        sessionId: _state.id,
        instructions: instructions,
      );
    } catch (error) {
      debugPrint('SessionController(Rust).compactSession failed: $error');
      final errText = error.toString();
      final isNonFatalBusyReject =
          _state.isBusy ||
          errText.contains('already_compacting') ||
          errText.contains('session_busy');
      if (!_disposed && !isNonFatalBusyReject) {
        final classified = classifyAgentError(error, _profile);
        _applyRustApplyResult(
          HubSessionMapper.applyError(_state, error: classified, now: _clock()),
        );
      }
    }
  }

  /// Resolves the per-model compaction policy JSON for the currently active
  /// provider and model (`ADR 0004`, `ADR 0009 v2`).
  Map<String, Object?>? _resolvedCompactionPolicyJson({
    String? modelIdOverride,
    bool allowFallbackToState = true,
  }) {
    final settings = agentRegistry?.settingsService.settings;
    if (settings == null) return null;
    final activeModelId =
        modelIdOverride ??
        (allowFallbackToState
            ? (_state.modelConfigOption?.currentValue ??
                  _state.models?.currentModelId)
            : null) ??
        _preferredModelId;
    return settings.toCompactionPolicyJson(
      agentId: _profile.id,
      modelId: activeModelId,
    );
  }

  /// Syncs the active model's compaction policy into Rust `acpd-core` (the sole
  /// authority for `SessionUsage.effectiveCompactLimit`, `ADR 0009 v2`).
  ///
  /// By default (`allowColdHydrate: false`), only pushes to sessions already
  /// registered in `acpd-core` so browsing or editing settings never eagerly
  /// hydrates cold historical sessions or defeats `tailOnly: true` lazy loading.
  Future<void> syncActiveCompactionPolicy({
    String? modelIdOverride,
    bool allowColdHydrate = false,
  }) async {
    if (_disposed || _remoteDelegate != null || !isRustEngineBacked) return;
    final policyJson = _resolvedCompactionPolicyJson(
      modelIdOverride: modelIdOverride,
    );
    if (policyJson == null) return;
    if (!_rustSessionRegistered) {
      if (!allowColdHydrate) return;
      if (_state.usage.contextSize > 0 || _state.usage.contextUsed > 0) {
        try {
          await ensureRustEngineHydrated();
        } catch (error) {
          debugPrint(
            'SessionController(Rust).syncActiveCompactionPolicy hydrate failed: $error',
          );
          return;
        }
        // `ensureRustEngineHydrated()` already hydrated with the latest policy
        // unless a specific `modelIdOverride` was requested.
        if (modelIdOverride == null) return;
      } else {
        return;
      }
    }
    await syncCompactionPolicy(policyJson);
  }

  /// Pushes updated dual-track compaction policy into live Rust `acpd-core` (`ADR 0004`).
  Future<void> syncCompactionPolicy(Map<String, Object?> policyJson) async {
    if (_disposed || !isRustEngineBacked || !_rustSessionRegistered) return;
    try {
      await _acpdEngine!.updateSession(
        sessionId: _state.id,
        compactionPolicy: policyJson,
      );
    } catch (error) {
      debugPrint('SessionController(Rust).syncCompactionPolicy failed: $error');
    }
  }

  /// Updates an ACP session configuration option (`model`, `thought_level`,
  /// `speed`, `mode`, `collaboration_mode`).
  Future<bool> setConfigOption(
    String configId,
    String value, {
    AgentCapabilityProfile? cachedCapabilities,
  }) async {
    final remote = _remoteDelegate;
    if (remote != null) {
      return remote.onSetConfigOption(configId: configId, value: value);
    }
    if (_disposed) return false;
    final isModel =
        configId == _state.modelConfigOption?.id || configId == 'model';
    _applyLocalConfigChoice(
      configId,
      value,
      cachedCapabilities: cachedCapabilities,
    );
    if (isRustEngineBacked && _rustSessionRegistered) {
      try {
        await _acpdEngine!.setConfigOption(
          sessionId: _state.id,
          configId: configId,
          value: value,
        );
        if (isModel) {
          await syncActiveCompactionPolicy(modelIdOverride: value);
        }
        return true;
      } catch (error) {
        debugPrint(
          'SessionController(Rust).setConfigOption($configId=$value) failed: $error',
        );
        return false;
      }
    }
    if (isModel) {
      unawaited(syncActiveCompactionPolicy(modelIdOverride: value));
    }
    return true;
  }

  void _applyLocalConfigChoice(
    String configId,
    String value, {
    AgentCapabilityProfile? cachedCapabilities,
  }) {
    final isModel = configId == _state.modelConfigOption?.id;
    var updated = _state.configOptions
        .map(
          (opt) => opt.id == configId ? opt.copyWith(currentValue: value) : opt,
        )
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
      nextState = HubSessionMapper.updatePendingHandoffModel(
        nextState,
        modelLabel: nextState.currentModelLabel,
      );
      if (isRustEngineBacked &&
          _rustSessionRegistered &&
          nextState.entries.isNotEmpty &&
          nextState.entries.last is ProviderHandoffEntry &&
          !identical(nextState.entries, _state.entries)) {
        unawaited(
          _acpdEngine!.appendHostEntry(
            sessionId: _state.id,
            entry: nextState.entries.last,
            upsert: true,
          ),
        );
      }
    }
    _updateState(nextState);
    onMetadataChanged?.call();
  }

  static List<ConfigOption> _projectInitialConfigOptions(
    AgentCapabilityProfile? cachedCapabilities, {
    String? preferredModelId,
    String? preferredThoughtLevel,
    String? preferredModeId,
  }) {
    if (cachedCapabilities == null ||
        cachedCapabilities.configOptions.isEmpty) {
      return const <ConfigOption>[];
    }
    var opts = cachedCapabilities.configOptionsForModel(preferredModelId);
    final hasThoughtPref =
        preferredThoughtLevel != null && preferredThoughtLevel.isNotEmpty;
    final hasModePref =
        preferredModeId != null &&
        preferredModeId.isNotEmpty &&
        preferredModeId != SessionSnapshot.bypassPermissionsModeId;
    if (!hasThoughtPref && !hasModePref) {
      return opts;
    }
    final thoughtOpt = AgentAdapter.findOptionForSlot(
      opts,
      AgentConfigSlot.thoughtLevel,
    );
    final modeOpt = AgentAdapter.findOptionForSlot(opts, AgentConfigSlot.mode);
    opts = opts
        .map((opt) {
          if (hasThoughtPref &&
              thoughtOpt != null &&
              opt.id == thoughtOpt.id &&
              opt.options.any((c) => c.value == preferredThoughtLevel)) {
            return opt.copyWith(currentValue: preferredThoughtLevel);
          }
          if (hasModePref &&
              modeOpt != null &&
              opt.id == modeOpt.id &&
              opt.options.any((c) => c.value == preferredModeId)) {
            return opt.copyWith(currentValue: preferredModeId);
          }
          return opt;
        })
        .toList(growable: false);
    return List<ConfigOption>.unmodifiable(opts);
  }

  /// Switches the active model. When a turn is busy, `acpd-core` stages the
  /// update cleanly for subsequent queued/steered prompts and defers the live
  /// ACP RPC to the next turn boundary (ADR-0002).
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
    final prevThought = _preferredThoughtLevel;
    final modelOption = _state.modelConfigOption;
    if (modelOption == null && _state.models != null) {
      _updateState(
        _state.copyWith(
          models: _state.models!.copyWith(currentModelId: modelId),
        ),
      );
    }
    await setConfigOption(
      modelOption?.id ?? 'model',
      modelId,
      cachedCapabilities: cachedCapabilities,
    );
    final boundThoughtOpt = _state.thoughtLevelConfigOption;
    final nextThought = _preferredThoughtLevel;
    if (boundThoughtOpt != null &&
        nextThought != null &&
        nextThought != prevThought) {
      await setConfigOption(boundThoughtOpt.id, nextThought);
    }
  }

  /// Switches the active model's thinking effort (`low`, `medium`, `high`, ...).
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

  /// Switches the active execution mode (`default`, `accept-edits`, `auto`,
  /// `bypass-permissions`, `plan`, `read-only`, `auto-review`, `full-access`, ...).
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

    if (modeId == SessionSnapshot.bypassPermissionsModeId) {
      if (!_state.bypassPermissions) {
        _updateState(_state.copyWith(bypassPermissions: true));
        onMetadataChanged?.call();
      }
      final pending = _state.pendingPermission;
      if (pending != null) {
        final allow = _pickBypassAllowOption(pending.request.options);
        if (allow != null) {
          respondToPermission(PermissionSelected(allow.optionId));
        }
      }
      if (isRustEngineBacked && _rustSessionRegistered) {
        await _acpdEngine!.setConfigOption(
          sessionId: _state.id,
          configId: 'mode',
          value: SessionSnapshot.bypassPermissionsModeId,
        );
      }
      return;
    }

    if (_state.bypassPermissions) {
      _updateState(_state.copyWith(bypassPermissions: false));
      onMetadataChanged?.call();
    }

    final pending = _state.pendingPermission;
    if (pending != null && _shouldAutoApproveForMode(modeId, pending.request)) {
      final allow = _pickBypassAllowOption(pending.request.options);
      if (allow != null) {
        respondToPermission(PermissionSelected(allow.optionId));
      }
    }

    await setConfigOption(_state.modeConfigOption?.id ?? 'mode', modeId);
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

  /// Pins or unpins this session in the sidebar & SQLite.
  void setPinned(bool pinned) {
    if (_state.pinned == pinned || _disposed) return;
    _updateState(_state.copyWith(pinned: pinned), persist: false);
    onMetadataChanged?.call();
    database?.setSessionPinned(_state.id, pinned);
    if (isRustEngineBacked && _rustSessionRegistered) {
      unawaited(
        _acpdEngine!.updateSession(sessionId: _state.id, pinned: pinned),
      );
    }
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
        isTitleCustom: trimmed.isNotEmpty,
        updatedAt: now,
      ),
      persist: false,
    );
    onMetadataChanged?.call();
    database?.setSessionTitle(
      _state.id,
      trimmed,
      updatedAtMs: now.millisecondsSinceEpoch,
    );
    if (isRustEngineBacked && _rustSessionRegistered && trimmed.isNotEmpty) {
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
    if (isRustEngineBacked && _rustSessionRegistered) {
      unawaited(
        _acpdEngine!.updateSession(
          sessionId: _state.id,
          workspacePath: normalized,
        ),
      );
    }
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
    if (!isRustEngineBacked) return;
    final aid = _acpdEngine!.activeApprovalIdFor(_state.id);
    _applyRustApplyResult(HubSessionMapper.applyApprovalResolved(_state));
    if (aid != null && aid.isNotEmpty) {
      final wireOutcome = switch (outcome) {
        PermissionSelected(:final optionId) => <String, Object?>{
          'kind': 'permission_selected',
          'optionId': optionId,
        },
        PermissionCancelled() => const <String, Object?>{
          'kind': 'permission_cancelled',
        },
      };
      unawaited(
        _acpdEngine.decideApproval(
          approvalId: aid,
          sessionId: _state.id,
          outcome: wireOutcome,
        ),
      );
    }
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
        _applyRustApplyResult(HubSessionMapper.applyApprovalResolved(_state));
        if (formatted.isNotEmpty) {
          await sendPrompt(formatted);
        }
      case QuestionReplyMode.elicitationForm:
        final content = pending.buildElicitationContent(answers);
        final remote = _remoteDelegate;
        if (remote != null) {
          remote.onRespondToQuestion?.call(
            HubApprovalOutcome.elicitationAccept(content),
          );
          return;
        }
        final aid = _acpdEngine?.activeApprovalIdFor(_state.id);
        _applyRustApplyResult(HubSessionMapper.applyApprovalResolved(_state));
        if (isRustEngineBacked && aid != null && aid.isNotEmpty) {
          await _acpdEngine!.decideApproval(
            approvalId: aid,
            sessionId: _state.id,
            outcome: <String, Object?>{
              'kind': 'elicitation_accept',
              'content': content,
            },
          );
        }
      case QuestionReplyMode.elicitationUrl:
        final url = pending.url;
        if (url != null && url.trim().isNotEmpty) {
          await PlatformBrowser.openUrl(url);
        }
        final remote = _remoteDelegate;
        if (remote != null) {
          remote.onRespondToQuestion?.call(
            HubApprovalOutcome.elicitationAccept(),
          );
          return;
        }
        final aid = _acpdEngine?.activeApprovalIdFor(_state.id);
        _applyRustApplyResult(HubSessionMapper.applyApprovalResolved(_state));
        if (isRustEngineBacked && aid != null && aid.isNotEmpty) {
          await _acpdEngine!.decideApproval(
            approvalId: aid,
            sessionId: _state.id,
            outcome: const <String, Object?>{'kind': 'elicitation_accept'},
          );
        }
    }
  }

  /// Dismisses (`decline: false`) or explicitly declines (`decline: true`) the
  /// active [SessionSnapshot.pendingQuestion].
  void dismissPendingQuestion({bool decline = false}) {
    final pending = _state.pendingQuestion;
    if (pending == null) return;
    final remote = _remoteDelegate;
    if (pending.mode != QuestionReplyMode.followUpPrompt) {
      if (remote != null) {
        remote.onRespondToQuestion?.call(
          decline
              ? HubApprovalOutcome.elicitationDecline()
              : HubApprovalOutcome.elicitationCancel(),
        );
        return;
      }
      final aid = _acpdEngine?.activeApprovalIdFor(_state.id);
      _applyRustApplyResult(HubSessionMapper.applyApprovalResolved(_state));
      if (isRustEngineBacked && aid != null && aid.isNotEmpty) {
        unawaited(
          _acpdEngine!.decideApproval(
            approvalId: aid,
            sessionId: _state.id,
            outcome: <String, Object?>{
              'kind': decline ? 'elicitation_decline' : 'elicitation_cancel',
            },
          ),
        );
      }
      return;
    }
    _applyRustApplyResult(HubSessionMapper.applyApprovalResolved(_state));
    if (decline && !_disposed) {
      unawaited(sendPrompt('I prefer not to answer — please continue.'));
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

  /// Disconnects the Rust session and cleans up subscriptions and local shell processes.
  Future<void> close() async {
    if (_disposed) return;
    if (_persistDebounceTimer != null) {
      _persistNow();
    }
    _disposed = true;
    for (final proc in _runningShellProcesses.values) {
      proc.kill();
    }
    _runningShellProcesses.clear();
    _cancelledShellEntryIds.clear();
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    _completeActiveTurnSettled();
    planMcpServer?.unregisterSession(_state.id);
    if (_acpdEngine != null) {
      _acpdEngine.unregisterSessionListener(_state.id);
      if (_rustSessionRegistered) {
        _rustSessionRegistered = false;
        _acpdEngine.disconnectSession(_state.id, evict: true);
      }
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
    this.shouldEnableAutonomousBranching,
    this.executableOverrideFor,
    this.shouldPersistQueue,
    this.defaultSkillsRegistry,
    this.shellAssistant,
    this.acpdEngineBridge,
    this.idleDisconnectTimeout = const Duration(minutes: 15),
    this.idleReapCheckInterval = const Duration(minutes: 1),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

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
  final bool Function()? shouldEnableAutonomousBranching;
  final String? Function(String agentId)? executableOverrideFor;
  final bool Function()? shouldPersistQueue;
  final SkillCatalogPort? defaultSkillsRegistry;
  final ShellAssistantPort? shellAssistant;
  final AcpdSessionBridgePort? acpdEngineBridge;

  /// Background non-active sessions idle longer than this duration have their
  /// child ACP process disconnected (and Rust RAM evicted) to reclaim 150–400 MB
  /// per idle background session while preserving instant Tier-1 resume.
  /// Set to [Duration.zero] to disable automatic idle reaping.
  final Duration idleDisconnectTimeout;
  final Duration idleReapCheckInterval;
  final DateTime Function() _clock;
  Timer? _idleReapTimer;

  final List<SessionController> _sessions = <SessionController>[];
  final List<VoidCallback> _metadataListeners = <VoidCallback>[];
  String? _activeSessionId;
  int _sessionCounter = 0;

  /// Registers a callback invoked strictly on discrete session metadata changes
  /// (model/effort/mode/pin/title) without firing on streaming text deltas.
  void addMetadataListener(VoidCallback listener) {
    if (!_metadataListeners.contains(listener)) {
      _metadataListeners.add(listener);
    }
  }

  /// Unregisters a previously added metadata listener.
  void removeMetadataListener(VoidCallback listener) {
    _metadataListeners.remove(listener);
  }

  void _notifyMetadataListeners() {
    if (_metadataListeners.isEmpty) return;
    for (final listener in List<VoidCallback>.of(_metadataListeners)) {
      listener();
    }
  }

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
        acpdEngine: acpdEngineBridge,
        executableOverride: executableOverrideFor?.call(profile.id),
        onPermissionRequested: onPermissionRequested,
        onLiveCapabilities: agentRegistry?.recordLiveCapabilities,
        onMetadataChanged: _notifyMetadataListeners,
        database: db,
        planMcpServer: planMcpServer,
        browserMcpServer: browserMcpServer,
        shouldAttachBrowserMcp: shouldAttachBrowserMcp,
        extraBrowserMcpConfigs: extraBrowserMcpConfigs,
        computerUseMcpServer: computerUseMcpServer,
        shouldAttachComputerUseMcp: shouldAttachComputerUseMcp,
        localApiServer: localApiServer,
        shouldAttachLocalApiMcp: shouldAttachLocalApiMcp,
        shouldEnableAutonomousBranching:
            shouldEnableAutonomousBranching ??
            () =>
                agentRegistry
                    ?.settingsService
                    .settings
                    .agentAutonomousBranchingEnabled ??
                true,
        agentRegistry: agentRegistry,
        executableOverrideFor:
            executableOverrideFor ??
            this.executableOverrideFor ??
            (String agentId) => agentRegistry?.settingsService.settings
                .executableOverrideFor(agentId),
        shouldPersistQueue: shouldPersistQueue,
        defaultSkillsRegistry: defaultSkillsRegistry,
        shellAssistant: shellAssistant,
        processRunner: processRunner,
        clock: _clock,
      );
      controller.addListener(_ensureIdleReapTimer);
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
      acpdEngine: acpdEngineBridge,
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
      onMetadataChanged: _notifyMetadataListeners,
      database: database,
      planMcpServer: planMcpServer,
      browserMcpServer: browserMcpServer,
      shouldAttachBrowserMcp: shouldAttachBrowserMcp,
      extraBrowserMcpConfigs: extraBrowserMcpConfigs,
      computerUseMcpServer: computerUseMcpServer,
      shouldAttachComputerUseMcp: shouldAttachComputerUseMcp,
      localApiServer: localApiServer,
      shouldAttachLocalApiMcp: shouldAttachLocalApiMcp,
      shouldEnableAutonomousBranching:
          shouldEnableAutonomousBranching ??
          () =>
              agentRegistry
                  ?.settingsService
                  .settings
                  .agentAutonomousBranchingEnabled ??
              true,
      agentRegistry: agentRegistry,
      executableOverrideFor:
          executableOverrideFor ??
          (String agentId) => agentRegistry?.settingsService.settings
              .executableOverrideFor(agentId),
      shouldPersistQueue: shouldPersistQueue,
      defaultSkillsRegistry: defaultSkillsRegistry,
      shellAssistant: shellAssistant,
      processRunner: processRunner,
      clock: _clock,
    );
    controller.addListener(_ensureIdleReapTimer);
    _sessions.insert(0, controller);
    _sortSessions();
    if (select) {
      _activeSessionId = id;
    }
    database?.saveSession(controller.state);
    _ensureIdleReapTimer();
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
  List<TranscriptSearchHit> searchSessions(
    String rawQuery, {
    int limit = 30,
    String scope = 'mainline',
    String? branchId,
  }) {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) return const [];
    final normalizedScope = scope.trim().toLowerCase();
    final cleanBranchId = branchId?.trim();

    final hits = <TranscriptSearchHit>[];
    final seenSessionIds = <String>{};

    final db = database;
    if (db != null) {
      for (final hit in db.searchTranscripts(
        trimmed,
        limit: limit,
        scope: normalizedScope,
        branchId: cleanBranchId,
      )) {
        if (seenSessionIds.add(hit.sessionId)) {
          hits.add(hit);
        }
      }
    }

    final needle = trimmed.toLowerCase();
    for (final controller in _sessions) {
      final st = controller.state;
      if (seenSessionIds.contains(st.id)) continue;
      final title = st.displayTitle;
      if (normalizedScope != 'branch' && title.toLowerCase().contains(needle)) {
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
        if (entry.detached) continue;
        if (normalizedScope == 'mainline' && entry.branchId != null) {
          continue;
        }
        if (normalizedScope == 'branch') {
          if (cleanBranchId != null && cleanBranchId.isNotEmpty) {
            if (entry.branchId != cleanBranchId) continue;
          } else if (entry.branchId == null) {
            continue;
          }
        }
        final (String? text, String kind) = switch (entry) {
          final UserPromptEntry u => (u.text, 'user'),
          final AssistantMessageEntry a => (a.text, 'assistant'),
          final CompactionEntry c => (
            '${c.summary?.trim() ?? ''} ${c.error?.trim() ?? ''}'.trim(),
            'compaction',
          ),
          _ => (null, ''),
        };
        if (text == null || text.isEmpty) continue;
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
              snippet: _highlightExcerpt(text, trimmed),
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

  static String _highlightExcerpt(String text, String query) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final idx = flat.toLowerCase().indexOf(query.toLowerCase());
    if (idx < 0) return flat.length > 90 ? '${flat.substring(0, 90)}…' : flat;
    final start = (idx - 32).clamp(0, flat.length);
    final end = (idx + query.length + 52).clamp(0, flat.length);
    final prefix = start > 0 ? '…' : '';
    final suffix = end < flat.length ? '…' : '';
    final before = flat.substring(start, idx);
    final matched = flat.substring(
      idx,
      (idx + query.length).clamp(0, flat.length),
    );
    final after = flat.substring(
      (idx + query.length).clamp(0, flat.length),
      end,
    );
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
  bool selectSession(String? sessionId) {
    if (sessionId != null && !_sessions.any((s) => s.state.id == sessionId)) {
      return false;
    }
    if (_activeSessionId == sessionId) return true;
    _activeSessionId = sessionId;
    final selected = activeSession;
    if (selected != null) {
      selected.touchActivity();
      selected.ensureEntriesLoaded(tailOnly: true);
      unawaited(selected.syncActiveCompactionPolicy());
      if (selected.state.touchedFiles.isNotEmpty ||
          selected.state.allDiffs.isNotEmpty) {
        unawaited(selected.refreshTouchedFileStatuses());
      }
    }
    _ensureIdleReapTimer();
    notifyListeners();
    return true;
  }

  /// Broadcasts updated per-model compaction policies across all live local
  /// sessions so background tabs stay synchronized (`ADR 0009 v2`).
  void syncCompactionPoliciesForAllSessions() {
    for (final session in List<SessionController>.of(_sessions)) {
      unawaited(session.syncActiveCompactionPolicy());
    }
  }

  /// Disconnects non-active background sessions that have remained idle longer
  /// than [idleDisconnectTimeout], reclaiming child ACP process RAM while
  /// keeping transcript history and provider affinities intact for Tier-1 resume.
  Future<int> reapIdleBackgroundSessions() async {
    if (idleDisconnectTimeout <= Duration.zero) return 0;
    final now = _clock();
    var reaped = 0;
    for (final session in List<SessionController>.of(_sessions)) {
      if (session.state.id == _activeSessionId) continue;
      if (!session.isEligibleForIdleReap) continue;
      if (now.difference(session.lastActivityAt) < idleDisconnectTimeout) {
        continue;
      }
      if (await session.disconnectIdleForMemory()) {
        reaped += 1;
      }
    }
    _ensureIdleReapTimer();
    return reaped;
  }

  void _ensureIdleReapTimer() {
    if (idleDisconnectTimeout <= Duration.zero ||
        idleReapCheckInterval <= Duration.zero) {
      _idleReapTimer?.cancel();
      _idleReapTimer = null;
      return;
    }
    var connectedCount = 0;
    for (final session in _sessions) {
      if (session.isConnectedLocally) {
        connectedCount += 1;
        if (connectedCount >= 2) break;
      }
    }
    if (connectedCount >= 2) {
      _idleReapTimer ??= Timer.periodic(
        idleReapCheckInterval,
        (_) => unawaited(reapIdleBackgroundSessions()),
      );
    } else if (_idleReapTimer != null) {
      _idleReapTimer!.cancel();
      _idleReapTimer = null;
    }
  }

  /// Closes and removes a session by [sessionId] (optionally deleting from SQLite).
  Future<void> closeSession(
    String sessionId, {
    bool deleteFromHistory = true,
  }) async {
    final index = _sessions.indexWhere((s) => s.state.id == sessionId);
    if (index < 0) return;
    final removed = _sessions.removeAt(index);
    removed.removeListener(_ensureIdleReapTimer);
    if (_activeSessionId == sessionId) {
      _activeSessionId = _sessions.isNotEmpty ? _sessions.first.state.id : null;
    }
    if (deleteFromHistory) {
      database?.deleteSession(sessionId);
      if (acpdEngineBridge != null && acpdEngineBridge!.isAvailable) {
        acpdEngineBridge!.deleteSession(sessionId);
      }
    }
    _ensureIdleReapTimer();
    notifyListeners();
    await removed.close();
  }

  /// Closes all open child agent processes cleanly on shutdown (preserving SQLite history).
  Future<void> closeAll() async {
    _idleReapTimer?.cancel();
    _idleReapTimer = null;
    final toClose = List<SessionController>.of(_sessions);
    _sessions.clear();
    _activeSessionId = null;
    notifyListeners();
    for (final session in toClose) {
      session.removeListener(_ensureIdleReapTimer);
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
