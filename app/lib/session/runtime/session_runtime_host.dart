import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../../agents/agent_adapter.dart';
import '../../agents/agent_profile.dart';
import '../../agents/agent_registry.dart';
import '../../infra/polyglot_browser_mcp_server.dart';
import '../../infra/polyglot_cu_mcp_server.dart';
import '../../infra/polyglot_local_api_server.dart';
import '../../infra/polyglot_plan_mcp_server.dart';
import '../../infra/process_runner.dart';
import '../agent_state_event.dart';
import '../hooks/session_hook_pipeline.dart';
import '../hub_session_mapper.dart';
import '../session_ports.dart';
import '../skill_models.dart';
import '../transcript_models.dart';
import 'remote_session_delegate.dart';

/// Runtime MCP/system-prompt/proxy overrides collected before Rust session
/// hydration, prompt dispatch, or provider switch.
typedef RustRuntimeOverrides = ({
  List<Map<String, Object?>> mcpServers,
  Object? systemPrompt,
  Map<String, String> envOverrides,
});

/// Branch-safe MCP and proxy overrides collected before side-branch fan-out,
/// fork, or follow-up prompt dispatch.
typedef BranchRuntimeOverrides = ({
  List<Map<String, Object?>> mcpServers,
  Map<String, String> envOverrides,
});

/// Narrow internal host contract implemented by `SessionController` so
/// `session/runtime/*` collaborators operate on explicit typed seams without
/// sharing private library scope (`part`/`part of`).
///
/// Origin: ADR 0010 (Phase 2b) — decouples runtime orchestration from the
/// `SessionController` facade.
abstract interface class SessionRuntimeHost {
  /// Current immutable session snapshot.
  SessionSnapshot get state;

  /// Replaces the raw snapshot directly without updating activity or persisting.
  void setRawState(SessionSnapshot next);

  /// Updates the snapshot, stamps activity, persists when [persist] is true,
  /// and notifies listeners.
  void updateState(SessionSnapshot next, {bool persist = true});

  /// Flushes the current snapshot to SQLite immediately.
  void persistNow();

  /// Schedules a debounced SQLite persist.
  void schedulePersist();

  /// Notifies `ChangeNotifier` listeners when not disposed.
  void notifyStateChanged();

  /// Refreshes the session activity timestamp without mutating snapshot state.
  void touchActivity();

  /// Pins the session against concurrent idle reaping and cold entry unloading
  /// while an async lifecycle/dispatch operation is in flight (`ADR 0015`).
  Future<T> runGuardedOperation<T>(Future<T> Function() action);

  /// Active ACP agent profile for this session.
  AgentProfile get profile;
  set profile(AgentProfile value);

  /// Active executable override for [profile].
  String? get executableOverride;
  set executableOverride(String? value);

  /// Whether the owning controller has been disposed.
  bool get isDisposed;

  /// Whether this session mirrors a remote Relay Hub session.
  bool get isRemoteMirror;

  /// Whether embedded Rust `acpd-ffi` Surface 2 backs this session.
  bool get isRustEngineBacked;

  /// Whether this session is currently registered in Rust `acpd-core`.
  bool get isRustSessionRegistered;

  /// Remote delegate when mirrored, otherwise `null`.
  RemoteSessionDelegate? get remoteDelegate;

  /// Remote owning node ID of `state.parentSessionId`, when delegated across
  /// devices via the Relay Hub (`TD-002a`).
  String? get parentNodeId;

  /// Whether this child session opts in to parent LLM auto-wakeup upon turn
  /// settlement (`TD-002a`).
  bool get notifyParentOnComplete;

  /// Embedded Rust ACP engine bridge port, if available.
  AcpdSessionBridgePort? get acpdEngine;

  /// Process runner used for inline `!cmd` / `!!cmd` local shell commands.
  ProcessRunner get processRunner;

  /// Event bus receiving agent activity transitions.
  AgentStateEventBus get eventBus;

  /// Optional agent registry for profile lookup, capabilities, and settings.
  AgentRegistry? get agentRegistry;

  /// Optional per-agent executable override lookup.
  String? Function(String agentId)? get executableOverrideFor;

  /// Optional default skills catalog for slash-command resolution.
  SkillCatalogPort? get defaultSkillsRegistry;

  /// Optional shell assistant for zsh rc-wrapping on POSIX.
  ShellAssistantPort? get shellAssistant;

  /// Optional Host-side lifecycle hook pipeline (`ADR 0008`).
  SessionHookPipeline? get hookPipeline;

  /// Optional loopback MCP servers and feature-flag callbacks.
  PolyglotPlanMcpServer? get planMcpServer;
  PolyglotBrowserMcpServer? get browserMcpServer;
  bool Function()? get shouldAttachBrowserMcp;
  Future<List<Map<String, Object?>>> Function()? get extraBrowserMcpConfigs;
  PolyglotComputerUseMcpServer? get computerUseMcpServer;
  bool Function()? get shouldAttachComputerUseMcp;
  PolyglotLocalApiServer? get localApiServer;
  bool Function()? get shouldAttachLocalApiMcp;
  bool Function()? get shouldEnableAutonomousBranching;

  /// Permission / capability / metadata callbacks.
  bool get autoCancelPermissions;
  ValueChanged<PermissionRequest>? get onPermissionRequested;
  LiveCapabilitiesCallback? get onLiveCapabilities;
  VoidCallback? get onMetadataChanged;

  /// Preferred user-selected config values owned by `SessionConfigCoordinator`.
  String? get preferredModelId;
  set preferredModelId(String? value);
  String? get preferredThoughtLevel;
  set preferredThoughtLevel(String? value);
  String? get preferredModeId;
  set preferredModeId(String? value);

  /// Clock and monotonic ID generators.
  DateTime now();
  String nextEntryId();
  String nextQueueId();
  String resolveEffectiveCwd();

  /// Cross-collaborator lifecycle hooks.
  void ensureEntriesLoaded({bool tailOnly = false});
  Future<void> ensureRustEngineHydrated({bool forceReconnect = false});
  Future<RustRuntimeOverrides> collectRustRuntimeOverrides();
  Future<BranchRuntimeOverrides> collectBranchRuntimeOverrides({
    bool readOnly = true,
  });
  String buildMainlineBranchSystemInstruction();
  Future<void> ensureTargetProfilesRegistered(Iterable<String> agentProfileIds);
  void reportEngineUnavailable();
  void applyRustApplyResult(HubSessionApplyResult res);
  void applyExternalPlan(List<PlanEntry> entries);
  Future<void> refreshTouchedFileStatuses();
  void onTurnSettledFromRust();

  /// Config and compaction coordination hooks.
  Map<String, Object?>? resolvedCompactionPolicyJson({
    String? modelIdOverride,
    bool allowFallbackToState = true,
  });
  Future<void> syncActiveCompactionPolicy({
    String? modelIdOverride,
    bool allowColdHydrate = false,
  });
  Future<void> applyPreferredDefaults();
  Future<void> selectModel(
    String modelId, {
    AgentCapabilityProfile? cachedCapabilities,
  });
  Future<void> selectMode(String modeId);
  Future<void> setCollaborationPlanMode(bool enabled);
  void respondToPermission(PermissionOutcome outcome);

  /// Local shell context handoff hooks used during prompt dispatch.
  List<LocalShellEntry> takePendingShellContext();
  void restorePendingShellContext(List<LocalShellEntry> entries);

  /// Consumes any one-shot first-prompt lifecycle hook fallback context header
  /// generated when a provider lacks `sessionCapabilities.systemPrompt` (`ADR 0008 §3`).
  String? takePendingFirstPromptHookPrefix();

  /// Restores the one-shot first-prompt lifecycle hook fallback prefix if the
  /// first `sendPrompt` dispatch throws before reaching `acpd-core`.
  void restorePendingFirstPromptHookPrefix(String prefix);

  /// Branch disposal hook shared between `SessionBranchOrchestrator` and
  /// `SessionBranchLifecycle`.
  Future<void> disposeBranch({
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  });
}
