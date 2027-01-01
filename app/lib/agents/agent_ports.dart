import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../infra/storage_models.dart';
import 'agent_capability_profile.dart';
import 'agent_profile.dart';
import 'agent_quota.dart';

export '../infra/storage_models.dart' show PolyglotStorageStats;

/// Narrow read-only settings projection required by `AgentRegistry` and `SessionController`.
///
/// Origin: ADR 0010 (Phase 1) — decouples `agents/` and `session/` from `services/app_settings.dart`.
/// Callers: `agents/agent_registry.dart`, `session/session_controller.dart`.
/// Callees (implementations): `AppSettings` in `services/app_settings.dart`.
abstract interface class AgentSettingsSnapshot {
  String get defaultAgentId;
  bool get agyUseCustomApi;
  String get agyApiKey;
  String get agyBaseUrl;
  bool get agentAutonomousBranchingEnabled;
  bool get enableRecentSessionDigestHook;
  String? executableOverrideFor(String agentId);
  Map<String, Object?> toCompactionPolicyJson({
    String? agentId,
    String? modelId,
  });
}

/// Narrow settings port required by `AgentRegistry` to observe API overrides
/// and reset the default agent when a custom profile is deleted.
///
/// Origin: ADR 0010 (Phase 1).
/// Callers: `agents/agent_registry.dart`.
/// Callees (implementations): `SettingsService` in `services/app_settings.dart`.
abstract interface class AgentSettingsPort implements Listenable {
  AgentSettingsSnapshot get settings;
  Future<void> setDefaultAgentId(String agentId);
}

/// Narrow provider-operations port into the embedded Rust `acpd-core` bridge.
///
/// Origin: ADR 0010 (Phase 1) — breaks the `agents/ <-> services/` cycle around
/// `AcpdEngineBridge`.
/// Callers: `agents/agent_adapter.dart`, `agents/agent_registry.dart`.
/// Callees (implementations): `AcpdEngineBridge` in `services/acpd_engine_bridge.dart`.
abstract interface class AcpdProviderBridgePort {
  bool get isAvailable;

  Future<void> ensureProviderProfile(
    AgentProfile profile, {
    String? executableOverride,
  });

  Future<Map<String, Object?>> probeProvider({
    required String providerId,
    String? workingDirectory,
    bool includeSessionProbe = true,
    bool includeModelConfigProbe = false,
    Map<String, String> envOverrides = const {},
    Duration timeout = const Duration(seconds: 25),
  });

  Future<Map<String, Object?>> authenticateProvider({
    required String providerId,
    required String methodId,
    String? workingDirectory,
    Map<String, Object?>? meta,
    bool logoutFirst = false,
    void Function(String line)? onStderrLine,
    Future<ElicitationResponse> Function(ElicitationRequest request)?
    onElicitationRequest,
    Duration timeout = const Duration(minutes: 3),
  });

  void cancelProviderAuth(String providerId);

  Future<Map<String, Object?>> logoutProvider({
    required String providerId,
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 25),
  });

  Future<Map<String, Object?>> queryProvider({
    required String providerId,
    String? workingDirectory,
    List<String> extensionMethods = const [],
    List<String> optionalExtensionMethods = const [],
    String? promptText,
    Duration timeout = const Duration(seconds: 35),
  });
}

/// Narrow persistence port used by `AgentRegistry` for custom provider profiles,
/// cached capability schemas, quota snapshots, and storage telemetry.
///
/// Origin: ADR 0010 (Phase 1) — decouples `agents/` from `session/polyglot_db.dart`.
/// Callers: `agents/agent_registry.dart`.
/// Callees (implementations): `PolyglotDatabase` in `session/polyglot_db.dart`.
abstract interface class AgentCatalogStore {
  void saveCustomAgentProfile(AgentProfile profile);
  void deleteCustomAgentProfile(String id);
  List<AgentProfile> loadCustomAgentProfiles();
  void saveCapabilityProfile(AgentCapabilityProfile profile);
  Map<String, AgentCapabilityProfile> loadAllCapabilityProfiles();
  void saveQuotaSnapshot(AgentQuotaSnapshot snapshot);
  Map<String, AgentQuotaSnapshot> loadAllQuotaSnapshots();
  PolyglotStorageStats readStorageStats({required int totalAgentCount});
}
