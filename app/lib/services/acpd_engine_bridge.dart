import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../agents/agent_adapter.dart';
import '../agents/agent_ports.dart';
import '../agents/agent_profile.dart';
import '../agents/agent_registry.dart';
import '../infra/acpd_ffi_service.dart';
import '../infra/host_memory_governance.dart';
import '../infra/hub_protocol.dart';
import '../infra/process_runner.dart';
import '../session/hub_session_mapper.dart';
import '../session/session_ports.dart';
import '../session/transcript_models.dart';

/// Typed Hub Protocol v1 client wrapping embedded Rust `acpd-ffi` Surface 2
/// (`acpd_engine_*`), routing session snapshots, 16 ms coalesced deltas, and
/// interactive approvals to local [SessionController]s and [RelayHostHandler].
final class AcpdEngineBridge
    implements
        AcpdProviderBridgePort,
        AcpdSessionBridgePort,
        HostMemoryParticipant {
  AcpdEngineBridge({
    required AcpdFfiService ffiService,
    this.agentRegistry,
  }) : _isAvailableCheck = (() => ffiService.isAvailable),
       _sendRawEnvelope = ffiService.sendEngineEnvelope,
       localEngineNodeId = ffiService.nodeId {
    if (ffiService.isAvailable) {
      _eventSub = ffiService.engineEvents.listen(_handleEngineEvent);
      if (agentRegistry != null) {
        syncProvidersFromRegistry(agentRegistry!);
        agentRegistry!.addListener(_onRegistryChanged);
      }
    }
  }

  /// Creates a bridge backed by an injectable in-memory Hub Protocol v1
  /// transport (used by deterministic unit/widget tests without native DLLs).
  AcpdEngineBridge.custom({
    required Stream<Map<String, Object?>> events,
    required bool Function(Map<String, Object?> envelope) sendEnvelope,
    bool Function()? isAvailableCheck,
    String localEngineNodeId = kDesktopLocalEngineNodeId,
    this.agentRegistry,
  }) : _isAvailableCheck = isAvailableCheck ?? (() => true),
       _sendRawEnvelope = sendEnvelope,
       localEngineNodeId = localEngineNodeId.trim().isNotEmpty
           ? localEngineNodeId.trim()
           : kDesktopLocalEngineNodeId {
    _eventSub = events.listen(_handleEngineEvent);
    if (agentRegistry != null && isAvailable) {
      syncProvidersFromRegistry(agentRegistry!);
      agentRegistry!.addListener(_onRegistryChanged);
    }
  }

  final bool Function() _isAvailableCheck;
  final bool Function(Map<String, Object?> envelope) _sendRawEnvelope;

  /// Canonical internal `nodeId` configured for the underlying embedded Rust
  /// `acpd-core` engine.
  final String localEngineNodeId;
  final AgentRegistry? agentRegistry;

  StreamSubscription<Map<String, Object?>>? _eventSub;
  final Map<String, Completer<Map<String, Object?>>> _rpcWaiters =
      <String, Completer<Map<String, Object?>>>{};
  final Map<String, void Function(Map<String, Object?> envelope)>
  _sessionListeners = <String, void Function(Map<String, Object?> envelope)>{};
  final Map<String, String> _activeApprovalIdBySession = <String, String>{};
  final Map<String, Map<String, Object?>> _activeApprovalPayloadsById =
      <String, Map<String, Object?>>{};
  final Map<String, bool> _agentNativeSteer = <String, bool>{};
  final Map<String, String?> _agentNativeAutoCompactEnvVar =
      <String, String?>{};
  final StreamController<Map<String, Object?>> _rawEvents =
      StreamController<Map<String, Object?>>.broadcast();
  bool _disposed = false;

  /// Whether the embedded Rust `acpd_engine_*` runtime is live.
  @override
  bool get isAvailable => !_disposed && _isAvailableCheck();

  /// Broadcast stream of all outbound Hub Protocol v1 envelopes emitted by Rust
  /// `AcpdEngine` (consumed by `RelayHostHandler` for zero-diff remote relay).
  Stream<Map<String, Object?>> get rawEvents => _rawEvents.stream;

  /// Latest observed `supportsNativeSteer` capability from Rust `node.inventory`
  /// for [agentId], or `null` if not yet observed.
  @override
  bool? observedNativeSteerFor(String agentId) => _agentNativeSteer[agentId];

  /// Latest observed provider-native auto-compact env var advertised by Rust
  /// `acpd-core` `AgentDescriptor` (`ADR 0004`/`ADR 0009`).
  @override
  String? observedNativeAutoCompactEnvVarFor(String agentId) =>
      _agentNativeAutoCompactEnvVar[agentId];

  /// Latest pending approval ID emitted by Rust for [sessionId], if any.
  @override
  String? activeApprovalIdFor(String sessionId) =>
      _activeApprovalIdBySession[sessionId];

  /// Snapshot of all currently unresolved `approval.requested` payloads emitted
  /// by the embedded Rust engine (used by `RelayHostHandler` to re-announce
  /// active approvals after a Hub reconnect).
  List<Map<String, Object?>> get activeApprovalPayloads =>
      _activeApprovalPayloadsById.values
          .map((p) => Map<String, Object?>.of(p))
          .toList(growable: false);

  @override
  void registerSessionListener(
    String sessionId,
    void Function(Map<String, Object?> envelope) listener,
  ) {
    _sessionListeners[sessionId] = listener;
  }

  @override
  void unregisterSessionListener(String sessionId) {
    _sessionListeners.remove(sessionId);
    final removedAid = _activeApprovalIdBySession.remove(sessionId);
    if (removedAid != null) {
      _activeApprovalPayloadsById.remove(removedAid);
    }
  }

  void _onRegistryChanged() {
    final reg = agentRegistry;
    if (reg == null || !isAvailable) return;
    syncProvidersFromRegistry(reg);
  }

  /// Synchronizes all configured built-in and custom [AgentProfile]s into the
  /// embedded Rust `AcpdEngine` via `providers.upsert`.
  void syncProvidersFromRegistry(AgentRegistry registry) {
    if (!isAvailable) return;
    for (final adapter in registry.adapters) {
      upsertProviderProfile(
        adapter.profile,
        executableOverride: registry.settingsService.settings
            .executableOverrideFor(adapter.id),
      );
    }
  }

  /// Registers or updates one [AgentProfile] inside Rust `AcpdEngine`.
  void upsertProviderProfile(
    AgentProfile profile, {
    String? executableOverride,
  }) {
    if (!isAvailable) return;
    sendFireAndForget(
      'providers.upsert',
      _buildProviderUpsertPayload(
        profile,
        executableOverride: executableOverride,
      ),
    );
  }

  /// Registers or updates one [AgentProfile] inside Rust `AcpdEngine` and
  /// awaits confirmation.
  @override
  Future<void> ensureProviderProfile(
    AgentProfile profile, {
    String? executableOverride,
  }) async {
    if (!isAvailable) return;
    await sendRpc(
      'providers.upsert',
      _buildProviderUpsertPayload(
        profile,
        executableOverride: executableOverride,
      ),
    );
  }

  Map<String, Object?> _buildProviderUpsertPayload(
    AgentProfile profile, {
    String? executableOverride,
  }) {
    final override = executableOverride?.trim();
    var effectiveCommand = (override != null && override.isNotEmpty)
        ? override
        : profile.command;
    var effectiveArgs = profile.args;
    if (profile.providerKind == AgentProviderKind.antigravity &&
        (profile.args.contains(AgentPresets.agyCustomApiAppDataDir) ||
            profile.env.containsKey('GEMINI_API_KEY'))) {
      AntigravityAgentAdapter.ensureCustomApiSettingsFile();
    }
    if ((override == null || override.isEmpty) &&
        profile.providerKind == AgentProviderKind.codex &&
        profile.command == 'npx') {
      final cachedBin = CodexAgentAdapter.findCachedCodexAcpBinary();
      if (cachedBin != null) {
        effectiveCommand = cachedBin;
        effectiveArgs = const <String>[];
      }
    }
    final env = <String, String>{...profile.env};
    final loadedShell = DesktopShellEnvironment.loadedShellEnv;
    if (loadedShell != null) {
      for (final entry in loadedShell.entries) {
        env.putIfAbsent(entry.key, () => entry.value);
      }
    }
    final effectiveEnv = DesktopShellEnvironment.applyProxyOverride(
      env,
      stripSocksProxy: profile.providerKind == AgentProviderKind.codex,
    );
    return <String, Object?>{
      'id': profile.id,
      'name': profile.name,
      'command': effectiveCommand,
      'args': effectiveArgs,
      'env': effectiveEnv,
      'fallbackSearchPaths': profile.fallbackSearchPaths,
      'isBuiltIn': profile.isBuiltIn,
      'providerKind': profile.providerKind.wireValue,
    };
  }

  /// Sends a Hub Protocol v1 envelope into Rust `AcpdEngine` without awaiting a
  /// correlated reply.
  bool sendFireAndForget(
    String type,
    Map<String, Object?> payload, {
    String? id,
    String? correlationId,
  }) {
    if (!isAvailable) return false;
    final envId = id ?? generateHubMessageId();
    return _sendRawEnvelope(<String, Object?>{
      'version': kHubProtocolVersion,
      'id': envId,
      'type': type,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'correlationId': ?correlationId,
      'payload': payload,
    });
  }

  /// Forwards a raw [HubEnvelope] (e.g., from `RelayHostHandler`) directly into
  /// Rust `AcpdEngine`.
  bool forwardHubEnvelope(HubEnvelope envelope) {
    if (!isAvailable) return false;
    return _sendRawEnvelope(envelope.toJson());
  }

  /// Sends a correlated Hub Protocol v1 request to Rust `AcpdEngine` and awaits
  /// the matching `ack`, `*.result`, `session.snapshot`, or `error` payload.
  Future<Map<String, Object?>> sendRpc(
    String type,
    Map<String, Object?> payload, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (!isAvailable) {
      throw StateError('AcpdEngineBridge is unavailable.');
    }
    final id = generateHubMessageId();
    final completer = Completer<Map<String, Object?>>();
    _rpcWaiters[id] = completer;

    final sent = _sendRawEnvelope(<String, Object?>{
      'version': kHubProtocolVersion,
      'id': id,
      'type': type,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'payload': payload,
    });
    if (!sent) {
      _rpcWaiters.remove(id);
      throw StateError('Failed to dispatch "$type" envelope to acpd-ffi.');
    }
    try {
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      _rpcWaiters.remove(id);
      throw TimeoutException(
        'Timed out awaiting Rust acpd response for "$type".',
      );
    } on HubRelayException catch (error) {
      if (error.code == 'session_not_found') {
        final sid = payload['sessionId'];
        if (sid is String && sid.isNotEmpty) {
          _sessionListeners[sid]?.call(<String, Object?>{
            'version': kHubProtocolVersion,
            'id': generateHubMessageId(),
            'type': 'session.evicted',
            'timestamp': DateTime.now().toUtc().toIso8601String(),
            'payload': <String, Object?>{
              'sessionId': sid,
              'reason': 'session_not_found',
            },
          });
        }
      }
      rethrow;
    }
  }

  /// Creates a new live session inside Rust `AcpdEngine`.
  @override
  Future<Map<String, Object?>> createSession({
    required String sessionId,
    required String agentId,
    required String workspacePath,
    String? title,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete = false,
    List<Map<String, Object?>> mcpServers = const [],
    Object? systemPrompt,
    Map<String, String> envOverrides = const {},
    bool bypassPermissions = false,
    List<ConfigOption> configOptions = const [],
    List<AvailableCommand> availableCommands = const [],
    Map<String, Object?>? compactionPolicy,
    List<Map<String, Object?>> hookSubscriptions = const [],
  }) => sendRpc('session.create', <String, Object?>{
    'sessionId': sessionId,
    'agentId': agentId,
    'workspacePath': workspacePath,
    if (title != null && title.isNotEmpty) 'title': title,
    if (parentSessionId != null && parentSessionId.trim().isNotEmpty)
      'parentSessionId': parentSessionId.trim(),
    if (parentNodeId != null && parentNodeId.trim().isNotEmpty)
      'parentNodeId': parentNodeId.trim(),
    if (notifyParentOnComplete) 'notifyParentOnComplete': true,
    if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
    'systemPrompt': ?systemPrompt,
    if (envOverrides.isNotEmpty) 'envOverrides': envOverrides,
    'bypassPermissions': bypassPermissions,
    if (configOptions.isNotEmpty)
      'configOptions': configOptions
          .map((c) => c.toJson())
          .toList(growable: false),
    if (availableCommands.isNotEmpty)
      'availableCommands': availableCommands
          .map((c) => c.toJson())
          .toList(growable: false),
    'compactionPolicy': ?compactionPolicy,
    if (hookSubscriptions.isNotEmpty) 'hookSubscriptions': hookSubscriptions,
  });

  /// Hydrates a cold-restored SQLite [SessionSnapshot] into stateless Rust
  /// `AcpdEngine` with zero DB coupling inside Rust.
  @override
  Future<Map<String, Object?>> hydrateSession(
    SessionSnapshot snapshot, {
    int initialSeq = 0,
    String? effectiveWorkspacePath,
    String? handoffSummary,
    List<Map<String, Object?>> mcpServers = const [],
    Object? systemPrompt,
    Map<String, String> envOverrides = const {},
    Map<String, Object?>? compactionPolicy,
    List<Map<String, Object?>> hookSubscriptions = const [],
  }) {
    final affinities = <String, Object?>{
      for (final entry in snapshot.providerSessions.entries)
        entry.key: <String, Object?>{
          'acpSessionId': entry.value.acpSessionId,
          'syncedEntryCount': entry.value.syncedEntryCount,
          if (entry.value.branchId != null) 'branchId': entry.value.branchId,
          if (entry.value.mainlineEpoch > 0)
            'mainlineEpoch': entry.value.mainlineEpoch,
          if (entry.value.syncedUpToEntryId != null)
            'syncedUpToEntryId': entry.value.syncedUpToEntryId,
          if (entry.value.invalidated) 'invalidated': true,
        },
    };
    if (!affinities.containsKey(snapshot.agentProfileId) &&
        snapshot.acpSessionId != null &&
        snapshot.acpSessionId!.isNotEmpty) {
      affinities[snapshot.agentProfileId] = <String, Object?>{
        'acpSessionId': snapshot.acpSessionId!,
        'syncedEntryCount': snapshot.entries.length,
        if (snapshot.mainlineEpoch > 0) 'mainlineEpoch': snapshot.mainlineEpoch,
      };
    }
    return sendRpc('session.hydrate', <String, Object?>{
      'sessionId': snapshot.id,
      'agentId': snapshot.agentProfileId,
      'workspacePath':
          (effectiveWorkspacePath != null && effectiveWorkspacePath.isNotEmpty)
          ? effectiveWorkspacePath
          : snapshot.workspacePath,
      'title': snapshot.displayTitle,
      if (snapshot.title != null && snapshot.isTitleCustom)
        'customTitle': snapshot.title,
      'pinned': snapshot.pinned,
      'entries': snapshot.entries
          .map(HubSessionMapper.entryToJson)
          .toList(growable: false),
      'plan': snapshot.plan
          .map(
            (p) => <String, Object?>{
              'content': p.content,
              'status': p.status,
              if (p.priority != null) 'priority': p.priority,
            },
          )
          .toList(growable: false),
      'configOptions': snapshot.configOptions
          .map((c) => c.toJson())
          .toList(growable: false),
      'availableCommands': snapshot.availableCommands
          .map((c) => c.toJson())
          .toList(growable: false),
      'providerAffinities': affinities,
      if (snapshot.mainlineEpoch > 0) 'mainlineEpoch': snapshot.mainlineEpoch,
      if (snapshot.sideBranches.isNotEmpty)
        'sideBranches': snapshot.sideBranches
            .map((b) => b.toJson())
            .toList(growable: false),
      if (snapshot.branchHandles.isNotEmpty)
        'branchHandles': snapshot.branchHandles
            .map((h) => h.toJson())
            .toList(growable: false),
      if (snapshot.subagents.isNotEmpty)
        'subagents': snapshot.subagents
            .map((s) => s.toJson())
            .toList(growable: false),
      'initialSeq': initialSeq,
      if (handoffSummary != null && handoffSummary.isNotEmpty)
        'handoffSummary': handoffSummary,
      if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
      'systemPrompt': ?systemPrompt,
      if (envOverrides.isNotEmpty) 'envOverrides': envOverrides,
      if (snapshot.usage.contextSize > 0 ||
          snapshot.usage.contextUsed > 0 ||
          snapshot.usage.effectiveCompactLimit != null)
        'usage': snapshot.usage.toJson(),
      'bypassPermissions': snapshot.bypassPermissions,
      if (snapshot.queuedPrompts.isNotEmpty)
        'queuedPrompts': snapshot.queuedPrompts
            .map(
              (q) => <String, Object?>{
                'id': q.id,
                'text': q.text,
                if (q.attachments.isNotEmpty)
                  'attachments': q.attachments
                      .map(
                        (a) =>
                            PromptAttachmentSummary.fromAttachment(a).toJson(),
                      )
                      .toList(growable: false),
                'workflowModeName': ?q.workflowModeName,
                'sourceSessionId': ?q.sourceSessionId,
                'sourceSessionTitle': ?q.sourceSessionTitle,
                if (q.delegationChain.isNotEmpty)
                  'delegationChain': q.delegationChain,
                if (q.isChildCompletionNotification)
                  'isChildCompletionNotification': true,
                if (q.configOverrides.isNotEmpty)
                  'configOverrides': q.configOverrides,
                if (q.restoreConfigAfterTurn.isNotEmpty)
                  'restoreConfigAfterTurn': q.restoreConfigAfterTurn,
                if (q.turnMeta != null) 'turnMeta': q.turnMeta!.toJson(),
                'createdAt': q.createdAt.toUtc().toIso8601String(),
              },
            )
            .toList(growable: false),
      if (snapshot.isQueuePaused) 'isQueuePaused': true,
      if (snapshot.queuePauseReason != PromptQueuePauseReason.none)
        'queuePauseReason': snapshot.queuePauseReason.name,
      if (snapshot.parentSessionId != null)
        'parentSessionId': snapshot.parentSessionId,
      'participatingAgentIds': snapshot.effectiveParticipatingAgentIds,
      if (snapshot.createdAt != null)
        'createdAt': snapshot.createdAt!.toUtc().toIso8601String(),
      if (snapshot.updatedAt != null)
        'updatedAt': snapshot.updatedAt!.toUtc().toIso8601String(),
      'compactionPolicy': ?compactionPolicy,
      if (hookSubscriptions.isNotEmpty) 'hookSubscriptions': hookSubscriptions,
    });
  }

  /// Sends a prompt (with optional multimodal [ContentBlock]s and per-turn
  /// standard ACP overrides) into Rust `AcpdEngine`.
  @override
  Future<Map<String, Object?>> sendPrompt({
    required String sessionId,
    required String prompt,
    List<ContentBlock> blocks = const [],
    List<PromptAttachmentSummary> attachments = const [],
    String? invokedSkillLabel,
    String? compatNotice,
    String? workflowModeName,
    String dispatchMode = 'normal',
    String? clientMessageId,
    String? senderDeviceName,
    String? sourceNodeId,
    String? sourceSessionId,
    String? sourceSessionTitle,
    int? delegationDepth,
    List<String> delegationChain = const [],
    bool? notifyParentOnComplete,
    String? dispatchId,
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
    bool? bypassPermissions,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt = false,
    HostTurnMeta? turnMeta,
  }) => sendRpc('prompt.send', <String, Object?>{
    'sessionId': sessionId,
    'prompt': prompt,
    if (blocks.isNotEmpty)
      'blocks': blocks.map((b) => b.toJson()).toList(growable: false),
    if (attachments.isNotEmpty)
      'attachments': attachments.map((a) => a.toJson()).toList(growable: false),
    'invokedSkillLabel': ?invokedSkillLabel,
    'compatNotice': ?compatNotice,
    'workflowModeName': ?workflowModeName,
    'dispatchMode': dispatchMode == 'queue' ? 'enqueue' : dispatchMode,
    'clientMessageId': ?clientMessageId,
    'senderDeviceName': ?senderDeviceName,
    if (sourceNodeId != null && sourceNodeId.trim().isNotEmpty)
      'sourceNodeId': sourceNodeId.trim(),
    'sourceSessionId': ?sourceSessionId,
    'sourceSessionTitle': ?sourceSessionTitle,
    'delegationDepth': ?delegationDepth,
    if (delegationChain.isNotEmpty) 'delegationChain': delegationChain,
    'notifyParentOnComplete': ?notifyParentOnComplete,
    if (dispatchId != null && dispatchId.trim().isNotEmpty)
      'dispatchId': dispatchId.trim(),
    'mcpServers': ?mcpServers,
    'systemPrompt': ?systemPrompt,
    'envOverrides': ?envOverrides,
    'bypassPermissions': ?bypassPermissions,
    if (configOverrides != null && configOverrides.isNotEmpty)
      'configOverrides': configOverrides,
    if (restoreConfigAfterTurn != null && restoreConfigAfterTurn.isNotEmpty)
      'restoreConfigAfterTurn': restoreConfigAfterTurn,
    if (forceInterrupt) 'forceInterrupt': true,
    if (turnMeta != null) 'turnMeta': turnMeta.toJson(),
  });

  @override
  void cancelTurn(String sessionId) {
    sendFireAndForget('prompt.cancel', <String, Object?>{
      'sessionId': sessionId,
    });
  }

  @override
  Future<Map<String, Object?>> cancelBackgroundTask({
    required String sessionId,
    required String taskId,
  }) => sendRpc(HubMessageType.sessionBackgroundTaskCancel, <String, Object?>{
    'sessionId': sessionId,
    'taskId': taskId,
  });

  /// Sends a host-local `orchestration.wakeup.control` RPC (`register`,
  /// `complete_sync`, or `observe`) to synchronize First-Wins `dispatchId` and
  /// monotonic child-turn watermarks into embedded `acpd-core` (`PLG-44`).
  ///
  /// Awaits the local engine `ack` (with a short bounded timeout) so `register`
  /// establishes strict happens-before ordering ahead of `prompt.send` /
  /// `node.mcp.call` on `acpd-ffi`'s multi-threaded Tokio runtime, while
  /// gracefully swallowing unsupported/unavailable errors on pre-PLG-44 binaries.
  Future<void> sendWakeupControl({
    required String action,
    required String parentSessionId,
    String? dispatchId,
    bool waitForTurn = false,
    bool completed = false,
    String? childNodeId,
    String? childSessionId,
    int? observedMainlineEpoch,
    int? observedTurnIndex,
  }) async {
    if (!isAvailable) return;
    try {
      await sendRpc(
        HubMessageType.orchestrationWakeupControl,
        <String, Object?>{
          'action': action,
          'parentSessionId': parentSessionId,
          if (dispatchId != null && dispatchId.trim().isNotEmpty)
            'dispatchId': dispatchId.trim(),
          if (waitForTurn) 'waitForTurn': true,
          if (completed) 'completed': true,
          if (childNodeId != null && childNodeId.trim().isNotEmpty)
            'childNodeId': childNodeId.trim(),
          if (childSessionId != null && childSessionId.trim().isNotEmpty)
            'childSessionId': childSessionId.trim(),
          if (observedMainlineEpoch != null && observedMainlineEpoch >= 0)
            'observedMainlineEpoch': observedMainlineEpoch,
          if (observedTurnIndex != null && observedTurnIndex > 0)
            'observedTurnIndex': observedTurnIndex,
        },
        timeout: const Duration(seconds: 2),
      );
    } catch (_) {
      // Best-effort compatibility with pre-PLG-44 acpd-ffi binaries or
      // transiently detached parent sessions.
    }
  }

  @override
  Future<Map<String, Object?>> controlQueue({
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
    List<ContentBlock>? blocks,
    String? workflowModeName,
    String? pauseReason,
  }) => sendRpc('prompt.queue.control', <String, Object?>{
    'sessionId': sessionId,
    'action': action,
    'itemId': ?itemId,
    'text': ?text,
    if (blocks != null)
      'blocks': blocks.map((b) => b.toJson()).toList(growable: false),
    'workflowModeName': ?workflowModeName,
    'pauseReason': ?pauseReason,
  });

  @override
  Future<Map<String, Object?>> setConfigOption({
    required String sessionId,
    required String configId,
    required String value,
  }) => sendRpc('session.config.set', <String, Object?>{
    'sessionId': sessionId,
    'configId': configId,
    'value': value,
  });

  @override
  Future<Map<String, Object?>> controlGoal({
    required String sessionId,
    required String action,
    String? objective,
    int? tokenBudget,
  }) => sendRpc('session.goal.control', <String, Object?>{
    'sessionId': sessionId,
    'action': action,
    'objective': ?objective,
    'tokenBudget': ?tokenBudget,
  });

  @override
  Future<Map<String, Object?>> updateSession({
    required String sessionId,
    String? title,
    bool? pinned,
    String? workspacePath,
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
    bool? bypassPermissions,
    Map<String, Object?>? compactionPolicy,
    List<Map<String, Object?>>? hookSubscriptions,
  }) => sendRpc('session.update', <String, Object?>{
    'sessionId': sessionId,
    'title': ?title,
    'pinned': ?pinned,
    'workspacePath': ?workspacePath,
    'mcpServers': ?mcpServers,
    'systemPrompt': ?systemPrompt,
    'envOverrides': ?envOverrides,
    'bypassPermissions': ?bypassPermissions,
    'compactionPolicy': ?compactionPolicy,
    'hookSubscriptions': ?hookSubscriptions,
  });

  /// Requests unified manual session compaction via `session.compact` (`ADR 0004`).
  @override
  Future<Map<String, Object?>> compactSession({
    required String sessionId,
    String? instructions,
    String trigger = 'manual',
  }) => sendRpc('session.compact', <String, Object?>{
    'sessionId': sessionId,
    if (instructions != null && instructions.trim().isNotEmpty)
      'instructions': instructions.trim(),
    'trigger': trigger,
  });

  @override
  Future<Map<String, Object?>> switchProvider({
    required String sessionId,
    required String targetAgentId,
    String? targetAgentName,
    String? targetModelLabel,
    String? summaryNote,
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
    Map<String, Object?>? compactionPolicy,
  }) => sendRpc('session.switch_provider', <String, Object?>{
    'sessionId': sessionId,
    'targetAgentId': targetAgentId,
    'targetAgentName': ?targetAgentName,
    'targetModelLabel': ?targetModelLabel,
    'summaryNote': ?summaryNote,
    'mcpServers': ?mcpServers,
    'systemPrompt': ?systemPrompt,
    'envOverrides': ?envOverrides,
    'compactionPolicy': ?compactionPolicy,
  });

  /// Resets the session's linear mainline to [anchorEntryId] via
  /// `session.mainline.reset`, cascading `detached` tombstones onto subsequent
  /// entries and derived side branches while incrementing `mainlineEpoch`
  /// (ADR 0007). When [includeAnchor] is `true`, performs a closed-interval
  /// reset `[anchorEntryId, end]` (rejected by `acpd-core` on first turn `U_1`).
  @override
  Future<Map<String, Object?>> resetMainline({
    required String sessionId,
    required String anchorEntryId,
    bool includeAnchor = false,
    String? reason,
  }) => sendRpc('session.mainline.reset', <String, Object?>{
    'sessionId': sessionId,
    'anchorEntryId': anchorEntryId,
    if (includeAnchor) 'includeAnchor': true,
    'reason': ?reason,
  });

  /// Reverts the most recent `session.mainline.reset` operation via
  /// `session.mainline.undo_reset` (ADR 0007).
  @override
  Future<Map<String, Object?>> undoMainlineReset({
    required String sessionId,
  }) => sendRpc('session.mainline.undo_reset', <String, Object?>{
    'sessionId': sessionId,
  });

  /// Invokes `session.branch.dispose` so `acpd-core` closes and (when
  /// advertised via `sessionCapabilities.delete`) deletes the upstream
  /// provider session for a terminal side branch (ADR 0007).
  @override
  Future<Map<String, Object?>> disposeBranch({
    required String sessionId,
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  }) => sendRpc('session.branch.dispose', <String, Object?>{
    'sessionId': sessionId,
    'branchId': branchId,
    'agentProfileId': ?agentProfileId,
    'reason': reason.wireValue,
  });

  /// Fans out a single prompt across one or more target models in parallel via
  /// `session.branch.broadcast` (ADR 0007 M2).
  @override
  Future<Map<String, Object?>> broadcastBranches({
    required String sessionId,
    required String prompt,
    required List<BranchTargetSpec> targets,
    String? anchorEntryId,
    bool autoLand = false,
    BranchReturnPolicy? returnPolicy,
    int? maxRounds,
    int fanoutDepth = 0,
    int? directInsertMaxChars,
    List<Map<String, Object?>>? blocks,
    List<Map<String, Object?>>? attachments,
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
  }) => sendRpc('session.branch.broadcast', <String, Object?>{
    'sessionId': sessionId,
    'prompt': prompt,
    'targets': targets.map((t) => t.toJson()).toList(growable: false),
    'anchorEntryId': ?anchorEntryId,
    if (autoLand) 'autoLand': true,
    if (returnPolicy != null) 'returnPolicy': returnPolicy.wireValue,
    'maxRounds': ?maxRounds,
    if (fanoutDepth > 0) 'fanoutDepth': fanoutDepth,
    'directInsertMaxChars': ?directInsertMaxChars,
    if (blocks != null && blocks.isNotEmpty) 'blocks': blocks,
    if (attachments != null && attachments.isNotEmpty)
      'attachments': attachments,
    'mcpServers': ?mcpServers,
    'systemPrompt': ?systemPrompt,
    'envOverrides': ?envOverrides,
  });

  /// Forks a side branch from [anchorEntryId] via `session.branch.fork` (ADR 0007 M2).
  @override
  Future<Map<String, Object?>> forkBranch({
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
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
  }) => sendRpc('session.branch.fork', <String, Object?>{
    'sessionId': sessionId,
    'anchorEntryId': anchorEntryId,
    'agentProfileId': agentProfileId,
    'prompt': ?prompt,
    'title': ?title,
    'worktreePath': ?worktreePath,
    if (bypassPermissions) 'bypassPermissions': true,
    if (autoLand) 'autoLand': true,
    if (returnPolicy != null) 'returnPolicy': returnPolicy.wireValue,
    if (configOverrides != null && configOverrides.isNotEmpty)
      'configOverrides': configOverrides,
    if (fanoutDepth > 0) 'fanoutDepth': fanoutDepth,
    'mcpServers': ?mcpServers,
    'systemPrompt': ?systemPrompt,
    'envOverrides': ?envOverrides,
  });

  /// Lands a side branch back onto canonical `main` via `session.branch.land` (ADR 0007 M2/M3).
  @override
  Future<Map<String, Object?>> landBranch({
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
  }) => sendRpc('session.branch.land', <String, Object?>{
    'sessionId': sessionId,
    'branchId': branchId,
    'summaryText': ?summaryText,
    'directInsertMaxChars': ?directInsertMaxChars,
    'disposeUpstream': disposeUpstream,
    if (switchAdopted) 'switchAdopted': true,
    'replaceSummaryEntryId': ?replaceSummaryEntryId,
    if (landedBy != null) 'landedBy': landedBy.wireValue,
    if (mergeGroupId != null && mergeGroupId.isNotEmpty)
      'mergeGroupId': mergeGroupId,
    if (skipSummarization) 'skipSummarization': true,
  }, timeout: const Duration(seconds: 45));

  /// Atomically lands multiple side branches in caller order via
  /// `session.branch.land_batch` (ADR 0007).
  @override
  Future<Map<String, Object?>> landBranchesBatch({
    required String sessionId,
    required List<String> branchIds,
    bool switchAdopted = false,
    Map<String, String>? summaryTexts,
    int? directInsertMaxChars,
    bool disposeUpstream = true,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization = false,
  }) => sendRpc('session.branch.land_batch', <String, Object?>{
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
  }, timeout: const Duration(seconds: 60));

  /// Cancels an in-flight turn on a single side branch via `session.branch.cancel`.
  @override
  Future<Map<String, Object?>> cancelBranch({
    required String sessionId,
    required String branchId,
  }) => sendRpc('session.branch.cancel', <String, Object?>{
    'sessionId': sessionId,
    'branchId': branchId,
  });

  /// Soft-prunes a side branch and disposes its upstream handle via `session.branch.prune`.
  @override
  Future<Map<String, Object?>> pruneBranch({
    required String sessionId,
    required String branchId,
    BranchDisposalReason reason = BranchDisposalReason.pruned,
  }) => sendRpc('session.branch.prune', <String, Object?>{
    'sessionId': sessionId,
    'branchId': branchId,
    'reason': reason.wireValue,
  });

  /// Pulls active mainline delta entries, sibling summary indices, and optional
  /// sibling peer entries on demand via `session.branch.peek` (ADR 0007 M2/M3).
  @override
  Future<Map<String, Object?>> peekBranch({
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) => sendRpc('session.branch.peek', <String, Object?>{
    'sessionId': sessionId,
    'branchId': ?branchId,
    'sinceEntryId': ?sinceEntryId,
    'includeSiblingSummaries': includeSiblingSummaries,
    'readBranchId': ?readBranchId,
  });

  /// Sends an interactive multi-turn follow-up prompt inside an existing side
  /// branch via `session.branch.send` (ADR 0007 M3).
  @override
  Future<Map<String, Object?>> sendBranchPrompt({
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
    List<Map<String, Object?>>? mcpServers,
    Object? systemPrompt,
    Map<String, String>? envOverrides,
  }) => sendRpc('session.branch.send', <String, Object?>{
    'sessionId': sessionId,
    'branchId': branchId,
    'prompt': prompt,
    if (bypassPermissions) 'bypassPermissions': true,
    'mcpServers': ?mcpServers,
    'systemPrompt': ?systemPrompt,
    'envOverrides': ?envOverrides,
  });

  /// Updates curated Turn Graph metadata (title, pinned, tags) on a side branch
  /// via `session.branch.update` (ADR 0007 M3).
  @override
  Future<Map<String, Object?>> updateBranch({
    required String sessionId,
    required String branchId,
    String? title,
    bool? pinned,
    List<String>? tags,
  }) => sendRpc('session.branch.update', <String, Object?>{
    'sessionId': sessionId,
    'branchId': branchId,
    'title': ?title,
    'pinned': ?pinned,
    'tags': ?tags,
  });

  /// Restores a previously pruned (`detached`) side branch via
  /// `session.branch.restore` (Undo prune, ADR 0007 M3).
  @override
  Future<Map<String, Object?>> restoreBranch({
    required String sessionId,
    required String branchId,
  }) => sendRpc('session.branch.restore', <String, Object?>{
    'sessionId': sessionId,
    'branchId': branchId,
  });

  @override
  Future<Map<String, Object?>> appendHostEntry({
    required String sessionId,
    required TranscriptEntry entry,
    bool upsert = false,
  }) => sendRpc('session.entry.append', <String, Object?>{
    'sessionId': sessionId,
    'entry': HubSessionMapper.entryToJson(entry),
    'upsert': upsert,
  });

  @override
  Future<Map<String, Object?>> decideApproval({
    required String approvalId,
    required String sessionId,
    required Map<String, Object?> outcome,
    String? decidedByDeviceId,
  }) => sendRpc('approval.decide', <String, Object?>{
    'approvalId': approvalId,
    'sessionId': sessionId,
    'outcome': outcome,
    'decidedByDeviceId': ?decidedByDeviceId,
  });

  @override
  Future<Map<String, Object?>> respondHostHook({
    required Map<String, Object?> resultPayload,
  }) => sendRpc('host.hook.result', resultPayload);

  @override
  Future<Map<String, Object?>> subscribeSession(
    String sessionId, {
    int? fromSeq,
  }) => sendRpc('session.subscribe', <String, Object?>{
    'sessionId': sessionId,
    'fromSeq': ?fromSeq,
  });

  /// Searches in-memory session transcripts inside `acpd-core` (`session.search`).
  Future<Map<String, Object?>> searchSessions({
    required String query,
    String? sessionId,
    String? scope,
    String? branchId,
    int? limit,
  }) => sendRpc('session.search', <String, Object?>{
    'query': query,
    'sessionId': ?sessionId,
    'scope': ?scope,
    'branchId': ?branchId,
    'limit': ?limit,
  });

  /// Bounded wait for `session.disconnect` / `session.delete` RPC
  /// acknowledgment (aliased from [AcpdSessionBridgePort]).
  static const Duration defaultTeardownRpcTimeout =
      AcpdSessionBridgePort.defaultTeardownRpcTimeout;

  @override
  Future<void> disconnectSession(
    String sessionId, {
    bool evict = false,
    Duration? timeout,
  }) => _sendTeardownRpc(
    'session.disconnect',
    sessionId,
    <String, Object?>{'sessionId': sessionId, if (evict) 'evict': true},
    timeout: timeout ?? defaultTeardownRpcTimeout,
  );

  @override
  Future<void> deleteSession(String sessionId, {Duration? timeout}) =>
      _sendTeardownRpc(
        'session.delete',
        sessionId,
        <String, Object?>{'sessionId': sessionId},
        timeout: timeout ?? defaultTeardownRpcTimeout,
      );

  Future<void> _sendTeardownRpc(
    String type,
    String sessionId,
    Map<String, Object?> payload, {
    required Duration timeout,
  }) async {
    if (!isAvailable) return;
    try {
      await sendRpc(type, payload, timeout: timeout);
    } on TimeoutException catch (error) {
      debugPrint('$type timed out for $sessionId: $error');
    } on StateError {
      // Engine/bridge became unavailable or disposed during shutdown.
    } on HubRelayException catch (error) {
      debugPrint('$type failed for $sessionId: $error');
    }
  }

  /// Probes a registered provider via Rust `acpd-core` (`provider.probe`),
  /// returning `protocolVersion`, `agentInfo`, `agentCapabilities`,
  /// `authMethods`, and (when [includeSessionProbe] is `true`) `configOptions`,
  /// `tierName`, `commands`, and optional per-model `modelConfigOptions`.
  @override
  Future<Map<String, Object?>> probeProvider({
    required String providerId,
    String? workingDirectory,
    bool includeSessionProbe = true,
    bool includeModelConfigProbe = false,
    Map<String, String> envOverrides = const {},
    Duration timeout = const Duration(seconds: 25),
  }) => sendRpc('provider.probe', <String, Object?>{
    'providerId': providerId,
    if (workingDirectory != null && workingDirectory.isNotEmpty)
      'workingDirectory': workingDirectory,
    'includeSessionProbe': includeSessionProbe,
    if (includeModelConfigProbe) 'includeModelConfigProbe': true,
    if (envOverrides.isNotEmpty) 'envOverrides': envOverrides,
  }, timeout: timeout);

  /// Runs ACP `authenticate` on a registered provider inside Rust `acpd-core`
  /// (`provider.auth`), forwarding live stderr lines and URL/form elicitations.
  @override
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
  }) async {
    final authSessionId = 'provider_auth:$providerId';
    StreamSubscription<Map<String, Object?>>? sub;
    if (onStderrLine != null || onElicitationRequest != null) {
      sub = rawEvents.listen((env) {
        final type = env['type'] as String? ?? '';
        final rawPayload = env['payload'];
        if (rawPayload is! Map) return;
        final payload = rawPayload.map((k, v) => MapEntry(k.toString(), v));
        if (type == 'provider.auth.stderr' &&
            payload['providerId'] == providerId) {
          final line = payload['line'] as String?;
          if (line != null) onStderrLine?.call(line);
        } else if (type == 'approval.requested' &&
            payload['sessionId'] == authSessionId &&
            onElicitationRequest != null) {
          final approvalId = payload['approvalId'] as String?;
          final rawQuestion = payload['question'];
          if (approvalId == null || rawQuestion is! Map) return;
          final request = ElicitationRequest.fromJson(
            rawQuestion.map((k, v) => MapEntry(k.toString(), v)),
          );
          unawaited(() async {
            ElicitationResponse response;
            try {
              response = await onElicitationRequest(request);
            } catch (_) {
              response = const ElicitationResponse.cancel();
            }
            final outcome = switch (response.action) {
              ElicitationAction.accept => <String, Object?>{
                'type': 'elicitation_accept',
                if (response.content != null) 'content': response.content,
              },
              ElicitationAction.decline => const <String, Object?>{
                'type': 'elicitation_decline',
              },
              ElicitationAction.cancel => const <String, Object?>{
                'type': 'elicitation_cancel',
              },
            };
            try {
              await decideApproval(
                approvalId: approvalId,
                sessionId: authSessionId,
                outcome: outcome,
              );
            } catch (_) {}
          }());
        }
      });
    }
    try {
      return await sendRpc('provider.auth', <String, Object?>{
        'providerId': providerId,
        'methodId': methodId,
        if (workingDirectory != null && workingDirectory.isNotEmpty)
          'workingDirectory': workingDirectory,
        'meta': ?meta,
        if (logoutFirst) 'logoutFirst': true,
      }, timeout: timeout);
    } finally {
      await sub?.cancel();
    }
  }

  /// Aborts an in-flight `provider.auth` flow for [providerId].
  @override
  void cancelProviderAuth(String providerId) {
    sendFireAndForget('provider.auth.cancel', <String, Object?>{
      'providerId': providerId,
    });
  }

  /// Runs ACP `logout` on a registered provider inside Rust `acpd-core`
  /// (`provider.logout`).
  @override
  Future<Map<String, Object?>> logoutProvider({
    required String providerId,
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 25),
  }) => sendRpc('provider.logout', <String, Object?>{
    'providerId': providerId,
    if (workingDirectory != null && workingDirectory.isNotEmpty)
      'workingDirectory': workingDirectory,
  }, timeout: timeout);

  /// Runs a short-lived ACP provider query (`provider.query`) such as Grok
  /// billing extension RPCs or Codex one-shot `/status` prompt inspection.
  @override
  Future<Map<String, Object?>> queryProvider({
    required String providerId,
    String? workingDirectory,
    List<String> extensionMethods = const [],
    List<String> optionalExtensionMethods = const [],
    String? promptText,
    Duration timeout = const Duration(seconds: 35),
  }) => sendRpc('provider.query', <String, Object?>{
    'providerId': providerId,
    if (workingDirectory != null && workingDirectory.isNotEmpty)
      'workingDirectory': workingDirectory,
    if (extensionMethods.isNotEmpty) 'extensionMethods': extensionMethods,
    if (optionalExtensionMethods.isNotEmpty)
      'optionalExtensionMethods': optionalExtensionMethods,
    if (promptText != null && promptText.isNotEmpty) 'promptText': promptText,
  }, timeout: timeout);

  void _handleEngineEvent(Map<String, Object?> env) {
    if (_disposed) return;
    if (!_rawEvents.isClosed) {
      _rawEvents.add(env);
    }

    final type = env['type'] as String? ?? '';
    final corrId = env['correlationId'] as String?;
    final rawPayload = env['payload'];
    final payload = rawPayload is Map
        ? rawPayload.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};

    if (type == 'node.inventory' || type == 'node.register') {
      final rawAgents = payload['agents'];
      if (rawAgents is List) {
        for (final rawAgent in rawAgents) {
          if (rawAgent is! Map) continue;
          final aid = rawAgent['id'] as String?;
          if (aid == null || aid.isEmpty) continue;
          final nativeSteer = rawAgent['supportsNativeSteer'];
          if (nativeSteer is bool) {
            _agentNativeSteer[aid] = nativeSteer;
          }
          final envVar = (rawAgent['nativeAutoCompactEnvVar'] as String?)
              ?.trim();
          _agentNativeAutoCompactEnvVar[aid] =
              (envVar != null && envVar.isNotEmpty) ? envVar : null;
        }
      }
    }

    // Track active approval IDs and payloads per session for local UI replies
    // and Hub reconnect re-announcement.
    if (type == 'approval.requested') {
      final sid = payload['sessionId'] as String?;
      final aid = payload['approvalId'] as String?;
      if (sid != null && sid.isNotEmpty && aid != null && aid.isNotEmpty) {
        _activeApprovalIdBySession[sid] = aid;
        _activeApprovalPayloadsById[aid] = Map<String, Object?>.of(payload);
      }
    } else if (type == 'approval.resolved') {
      final sid = payload['sessionId'] as String?;
      final aid = payload['approvalId'] as String?;
      if (aid != null && aid.isNotEmpty) {
        _activeApprovalPayloadsById.remove(aid);
      }
      if (sid != null) {
        if (aid == null || _activeApprovalIdBySession[sid] == aid) {
          _activeApprovalIdBySession.remove(sid);
        }
      }
    }

    // Complete correlated RPC waiters.
    if (corrId != null && corrId.isNotEmpty) {
      final waiter = _rpcWaiters.remove(corrId);
      if (waiter != null && !waiter.isCompleted) {
        if (type == 'error') {
          final msg = (payload['message'] as String?) ?? 'Rust acpd error';
          final code = payload['code'] as String?;
          waiter.completeError(HubRelayException(msg, code: code));
        } else {
          waiter.complete(payload);
        }
      }
    }

    // Broadcast FFI lagged notifications so every live session triggers a
    // contiguous `fromSeq` catch-up or authoritative snapshot resync.
    if (type == 'engine.lagged') {
      for (final listener in List<void Function(Map<String, Object?>)>.of(
        _sessionListeners.values,
      )) {
        listener(env);
      }
      return;
    }

    // Route session-scoped events to registered local SessionControllers.
    final targetSessionId =
        (payload['sessionId'] as String?) ??
        ((payload['header'] is Map)
            ? (payload['header']! as Map)['id'] as String?
            : null);
    if (targetSessionId != null && targetSessionId.isNotEmpty) {
      _sessionListeners[targetSessionId]?.call(env);
    }
  }

  @override
  String get memoryParticipantId => 'acpd_engine_bridge';

  @override
  List<HostMemoryBudget> collectMemoryBudgets() => <HostMemoryBudget>[
    HostMemoryBudget(
      metric: 'sessionListeners',
      current: _sessionListeners.length,
    ),
    HostMemoryBudget(
      metric: 'pendingRpcWaiters',
      current: _rpcWaiters.length,
    ),
    HostMemoryBudget(
      metric: 'activeApprovals',
      current: _activeApprovalPayloadsById.length,
    ),
  ];

  @mustCallSuper
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    agentRegistry?.removeListener(_onRegistryChanged);
    unawaited(_eventSub?.cancel());
    _eventSub = null;
    for (final waiter in _rpcWaiters.values) {
      if (!waiter.isCompleted) {
        waiter.completeError(StateError('AcpdEngineBridge disposed.'));
      }
    }
    _rpcWaiters.clear();
    _sessionListeners.clear();
    _activeApprovalIdBySession.clear();
    _activeApprovalPayloadsById.clear();
    if (!_rawEvents.isClosed) {
      unawaited(_rawEvents.close());
    }
  }
}
