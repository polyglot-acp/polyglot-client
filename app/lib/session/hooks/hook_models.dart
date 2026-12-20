/// Compatibility re-export for lifecycle hook protocol models hosted in
/// `package:polyglot_core` (ADR 0011).
library;

export 'package:polyglot_core/polyglot_core.dart'
    show
        AfterTurnHookContext,
        BaseLifecycleHookRunner,
        HookAction,
        HookBranchScope,
        HookFailurePolicy,
        HookSubscription,
        HostHookInvokePayload,
        HostHookResultPayload,
        LifecycleHookRunner,
        ProtocolHookEvent,
        SessionEndHookContext,
        SessionLifecycleContext,
        SessionLifecycleHookResult,
        ToolCallObservedHookContext,
        clampHookTimeoutMs,
        defaultBeforePromptHookTimeoutMs,
        defaultMaxHookInjectedChars,
        defaultPermissionHookTimeoutMs,
        maxHookTimeoutMs,
        minHookTimeoutMs;
