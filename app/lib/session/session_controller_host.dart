part of 'session_controller.dart';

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
