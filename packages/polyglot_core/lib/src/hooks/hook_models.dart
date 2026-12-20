import 'package:acp/models.dart';

/// Default character ceiling for total context injected by lifecycle hooks
/// across `SessionStart` / `SessionHydrate` (`ADR 0008 §3`).
const int defaultMaxHookInjectedChars = 8192;

/// Minimum permitted wall-clock timeout for a protocol hook invocation (ms).
const int minHookTimeoutMs = 50;

/// Maximum permitted wall-clock timeout for a protocol hook invocation (ms).
const int maxHookTimeoutMs = 30000;

/// Clamps [timeoutMs] into the ADR 0008 valid range `[50, 30000]`.
int clampHookTimeoutMs(int timeoutMs) {
  if (timeoutMs < minHookTimeoutMs) return minHookTimeoutMs;
  if (timeoutMs > maxHookTimeoutMs) return maxHookTimeoutMs;
  return timeoutMs;
}

/// Default wall-clock timeout for `before_prompt` protocol hooks (ms).
const int defaultBeforePromptHookTimeoutMs = 2000;

/// Default wall-clock timeout for `on_permission_request` protocol hooks (ms).
const int defaultPermissionHookTimeoutMs = 5000;

/// Protocol-boundary blocking hook events dispatched from `acpd-core` to the
/// Host over Hub Protocol v1 (`ADR 0008`).
enum ProtocolHookEvent {
  beforePrompt('before_prompt', defaultBeforePromptHookTimeoutMs),
  onPermissionRequest('on_permission_request', defaultPermissionHookTimeoutMs);

  const ProtocolHookEvent(this.wireValue, this.defaultTimeoutMs);

  /// Canonical snake_case wire value matching `hub-protocol-v1.schema.json`.
  final String wireValue;

  /// Default timeout in milliseconds when a subscription omits `timeoutMs`.
  final int defaultTimeoutMs;

  static ProtocolHookEvent? fromWire(String? raw) {
    for (final value in values) {
      if (value.wireValue == raw) return value;
    }
    return null;
  }
}

/// Failure policy evaluated when a hook errors or times out (`ADR 0008`).
enum HookFailurePolicy {
  failOpen('fail_open'),
  failClosed('fail_closed');

  const HookFailurePolicy(this.wireValue);

  final String wireValue;

  static HookFailurePolicy fromWire(String? raw) {
    return raw == failClosed.wireValue ? failClosed : failOpen;
  }
}

/// Branch execution scope attached to hook invocation contexts (`ADR 0007` + `ADR 0008`).
enum HookBranchScope {
  mainline('mainline'),
  sideBranch('side_branch');

  const HookBranchScope(this.wireValue);

  final String wireValue;

  static HookBranchScope fromWire(String? raw) {
    return raw == sideBranch.wireValue ? sideBranch : mainline;
  }
}

/// Decision returned by a Host hook runner for `host.hook.result` (`ADR 0008`).
enum HookAction {
  continueAction('continue'),
  reject('reject'),
  allow('allow'),
  deny('deny'),
  ask('ask');

  const HookAction(this.wireValue);

  final String wireValue;

  static HookAction? tryFromWire(String? raw) {
    for (final value in values) {
      if (value.wireValue == raw) return value;
    }
    return null;
  }

  static HookAction fromWire(String? raw) =>
      tryFromWire(raw) ?? continueAction;
}

/// Opt-in subscription manifest advertised on `session.create` / `session.hydrate`
/// / `session.update` (`ADR 0008 §2`).
final class HookSubscription {
  const HookSubscription({
    required this.event,
    this.timeoutMs,
    this.failurePolicy = HookFailurePolicy.failOpen,
  });

  final ProtocolHookEvent event;
  final int? timeoutMs;
  final HookFailurePolicy failurePolicy;

  /// Effective timeout clamped to `[minHookTimeoutMs, maxHookTimeoutMs]`.
  int get resolvedTimeoutMs {
    final raw = timeoutMs ?? event.defaultTimeoutMs;
    if (raw < minHookTimeoutMs) return minHookTimeoutMs;
    if (raw > maxHookTimeoutMs) return maxHookTimeoutMs;
    return raw;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'event': event.wireValue,
    'timeoutMs': resolvedTimeoutMs,
    'failurePolicy': failurePolicy.wireValue,
  };
}

/// Inbound `host.hook.invoke` payload emitted by `acpd-core` (`ADR 0008 §2`).
final class HostHookInvokePayload {
  const HostHookInvokePayload({
    required this.invocationId,
    required this.event,
    required this.sessionId,
    this.projectId,
    this.workspacePath = '',
    required this.agentId,
    this.branchId,
    this.branchScope = HookBranchScope.mainline,
    this.mainlineEpoch = 0,
    required this.timeoutMs,
    this.failurePolicy = HookFailurePolicy.failOpen,
    this.prompt,
    this.blocks = const <ContentBlock>[],
    this.permission,
  });

  final String invocationId;
  final ProtocolHookEvent event;
  final String sessionId;
  final String? projectId;
  final String workspacePath;
  final String agentId;
  final String? branchId;
  final HookBranchScope branchScope;
  final int mainlineEpoch;
  final int timeoutMs;
  final HookFailurePolicy failurePolicy;
  final String? prompt;
  final List<ContentBlock> blocks;
  final Map<String, Object?>? permission;

  HostHookInvokePayload copyWith({
    String? prompt,
    List<ContentBlock>? blocks,
    int? timeoutMs,
  }) {
    return HostHookInvokePayload(
      invocationId: invocationId,
      event: event,
      sessionId: sessionId,
      projectId: projectId,
      workspacePath: workspacePath,
      agentId: agentId,
      branchId: branchId,
      branchScope: branchScope,
      mainlineEpoch: mainlineEpoch,
      timeoutMs: timeoutMs ?? this.timeoutMs,
      failurePolicy: failurePolicy,
      prompt: prompt ?? this.prompt,
      blocks: blocks ?? this.blocks,
      permission: permission,
    );
  }

  static HostHookInvokePayload? tryFromJson(Map<String, Object?> json) {
    final invocationId = (json['invocationId'] as String?)?.trim() ?? '';
    final sessionId = (json['sessionId'] as String?)?.trim() ?? '';
    final agentId = (json['agentId'] as String?)?.trim() ?? '';
    final event = ProtocolHookEvent.fromWire(json['event'] as String?);
    if (invocationId.isEmpty || sessionId.isEmpty || event == null) {
      return null;
    }
    final rawBlocks = json['blocks'];
    final blocks = <ContentBlock>[];
    if (rawBlocks is List) {
      for (final item in rawBlocks) {
        if (item is Map) {
          final map = item.map((k, v) => MapEntry(k.toString(), v));
          blocks.add(ContentBlock.fromJson(map));
        }
      }
    }
    final rawPerm = json['permission'];
    final permission = rawPerm is Map
        ? rawPerm.map((k, v) => MapEntry(k.toString(), v))
        : null;
    final timeoutRaw = json['timeoutMs'];
    final epochRaw = json['mainlineEpoch'];
    return HostHookInvokePayload(
      invocationId: invocationId,
      event: event,
      sessionId: sessionId,
      projectId: json['projectId'] as String?,
      workspacePath: (json['workspacePath'] as String?) ?? '',
      agentId: agentId.isEmpty ? 'unknown' : agentId,
      branchId: json['branchId'] as String?,
      branchScope: HookBranchScope.fromWire(json['branchScope'] as String?),
      mainlineEpoch: epochRaw is num ? epochRaw.toInt() : 0,
      timeoutMs: timeoutRaw is num
          ? timeoutRaw.toInt()
          : event.defaultTimeoutMs,
      failurePolicy: HookFailurePolicy.fromWire(
        json['failurePolicy'] as String?,
      ),
      prompt: json['prompt'] as String?,
      blocks: List<ContentBlock>.unmodifiable(blocks),
      permission: permission,
    );
  }
}

/// Outbound `host.hook.result` payload replied from Host to `acpd-core` (`ADR 0008 §2`).
final class HostHookResultPayload {
  const HostHookResultPayload({
    required this.invocationId,
    required this.sessionId,
    required this.action,
    this.reason,
    this.prompt,
    this.blocks,
    this.permissionOptionId,
    this.error,
  });

  final String invocationId;
  final String sessionId;
  final HookAction action;
  final String? reason;
  final String? prompt;
  final List<ContentBlock>? blocks;
  final String? permissionOptionId;
  final String? error;

  Map<String, Object?> toJson() => <String, Object?>{
    'invocationId': invocationId,
    'sessionId': sessionId,
    'action': action.wireValue,
    if (reason != null && reason!.isNotEmpty) 'reason': reason,
    if (prompt != null) 'prompt': prompt,
    if (blocks != null)
      'blocks': blocks!.map((b) => b.toJson()).toList(growable: false),
    if (permissionOptionId != null && permissionOptionId!.isNotEmpty)
      'permissionOptionId': permissionOptionId,
    if (error != null && error!.isNotEmpty) 'error': error,
  };
}

/// Host-direct context supplied to `SessionStart` and `SessionHydrate` runners (`ADR 0008`).
final class SessionLifecycleContext {
  const SessionLifecycleContext({
    required this.sessionId,
    required this.agentId,
    required this.workspacePath,
    this.projectId,
    this.branchScope = HookBranchScope.mainline,
    this.supportsSystemPrompt = true,
  });

  final String sessionId;
  final String agentId;
  final String workspacePath;
  final String? projectId;
  final HookBranchScope branchScope;
  final bool supportsSystemPrompt;
}

/// Aggregated mutations returned by `SessionStart` / `SessionHydrate` hooks (`ADR 0008 §3`).
final class SessionLifecycleHookResult {
  const SessionLifecycleHookResult({
    this.systemPromptBlocks = const <String>[],
    this.envOverrides = const <String, String>{},
  });

  static const SessionLifecycleHookResult empty = SessionLifecycleHookResult();

  /// Text blocks appended to `systemPrompt` (`mode: "append"`) or first-prompt fallback.
  final List<String> systemPromptBlocks;

  /// Optional scoped environment overrides forwarded to `session.create` / `session.hydrate`.
  final Map<String, String> envOverrides;

  bool get isEmpty => systemPromptBlocks.isEmpty && envOverrides.isEmpty;
}

/// Host-direct async observer context fired after a turn settles (`ADR 0008`).
final class AfterTurnHookContext {
  const AfterTurnHookContext({
    required this.sessionId,
    required this.agentId,
    required this.workspacePath,
    required this.status,
    required this.entryCount,
    this.projectId,
    this.branchScope = HookBranchScope.mainline,
  });

  final String sessionId;
  final String agentId;
  final String workspacePath;
  final String status;
  final int entryCount;
  final String? projectId;
  final HookBranchScope branchScope;
}

/// Host-direct async observer context fired when an observed tool call
/// reaches a terminal state (`completed` / `failed` / `cancelled`) (`ADR 0008`).
final class ToolCallObservedHookContext {
  const ToolCallObservedHookContext({
    required this.sessionId,
    required this.agentId,
    required this.workspacePath,
    required this.toolCallId,
    required this.title,
    required this.status,
    this.kind,
    this.projectId,
    this.branchScope = HookBranchScope.mainline,
  });

  final String sessionId;
  final String agentId;
  final String workspacePath;
  final String toolCallId;
  final String title;
  final String status;
  final String? kind;
  final String? projectId;
  final HookBranchScope branchScope;
}

/// Host-direct async observer context fired when a session ends or is deleted (`ADR 0008`).
final class SessionEndHookContext {
  const SessionEndHookContext({
    required this.sessionId,
    required this.agentId,
    required this.workspacePath,
    this.projectId,
    this.branchScope = HookBranchScope.mainline,
  });

  final String sessionId;
  final String agentId;
  final String workspacePath;
  final String? projectId;
  final HookBranchScope branchScope;
}

/// Uniform interface for built-in in-process plugins (M1/M2) and declarative
/// command/HTTP runners (M3) (`ADR 0008 §4`).
abstract interface class LifecycleHookRunner {
  /// Stable runner identifier for diagnostics and settings toggles.
  String get id;

  /// Whether this runner is currently active.
  bool get enabled;

  /// Whether this runner emits its own structured [HookExecutionRecord] events
  /// so [SessionHookPipeline] does not duplicate diagnostic entries.
  bool get emitsOwnDiagnostics;

  /// Opt-in `acpd-core` protocol hook subscriptions declared by this runner.
  List<HookSubscription> get protocolSubscriptions;

  Future<SessionLifecycleHookResult?> onSessionStart(
    SessionLifecycleContext context,
  );

  Future<SessionLifecycleHookResult?> onSessionHydrate(
    SessionLifecycleContext context,
  );

  Future<HostHookResultPayload?> onProtocolHook(HostHookInvokePayload invoke);

  Future<void> onToolCallObserved(ToolCallObservedHookContext context);

  Future<void> onAfterTurn(AfterTurnHookContext context);

  Future<void> onSessionEnd(SessionEndHookContext context);
}

/// Convenience base class providing no-op defaults for optional hook events.
abstract base class BaseLifecycleHookRunner implements LifecycleHookRunner {
  @override
  bool get enabled => true;

  @override
  bool get emitsOwnDiagnostics => false;

  @override
  List<HookSubscription> get protocolSubscriptions => const <HookSubscription>[];

  @override
  Future<SessionLifecycleHookResult?> onSessionStart(
    SessionLifecycleContext context,
  ) async => null;

  @override
  Future<SessionLifecycleHookResult?> onSessionHydrate(
    SessionLifecycleContext context,
  ) async => null;

  @override
  Future<HostHookResultPayload?> onProtocolHook(
    HostHookInvokePayload invoke,
  ) async => null;

  @override
  Future<void> onToolCallObserved(ToolCallObservedHookContext context) async {}

  @override
  Future<void> onAfterTurn(AfterTurnHookContext context) async {}

  @override
  Future<void> onSessionEnd(SessionEndHookContext context) async {}
}
