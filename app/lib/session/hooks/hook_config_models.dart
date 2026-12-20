/// Compatibility re-export for declarative hook config models hosted in
/// `package:polyglot_core` (ADR 0011).
library;

export 'package:polyglot_core/polyglot_core.dart'
    show
        HookConfigDocument,
        HookEventKind,
        HookExecutionOutcome,
        HookExecutionRecord,
        HookRuleConfig,
        HookRuleMatcher,
        HookRuleSource,
        HookRuleType,
        WorkspaceHookTrustEntry,
        hookConfigSchemaVersion;
