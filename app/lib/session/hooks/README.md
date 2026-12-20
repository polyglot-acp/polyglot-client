# Session Lifecycle Hooks (`session/hooks/`)

Host-side Lifecycle Event Hook pipeline, declarative `hooks.json` runners, and built-in plugins implementing [ADR 0008](../../../../docs/adr/0008-configurable-lifecycle-event-hooks.md) (M1–M3).

## Boundary & Responsibilities

- **Depends on:** `packages/acp`, `session/polyglot_db.dart`, `session/transcript_models.dart`.
- **Forbidden:** Never import `services/` or `ui/` widgets (`ADR 0003` downward-only rule).

| File | Responsibility |
| :--- | :--- |
| `hook_models.dart` | Typed Hub Protocol v1 hook contracts (`HookSubscription`, `HostHookInvokePayload`, `HostHookResultPayload`), Host-direct lifecycle contexts (`SessionLifecycleContext`, `ToolCallObservedHookContext`, `AfterTurnHookContext`, `SessionEndHookContext`), and `LifecycleHookRunner` interface. |
| `hook_config_models.dart` | Declarative `hooks.json` schema (`schemaVersion: 1`), glob/scope matcher (`HookRuleMatcher`), persisted workspace trust entry model, and redacted `HookExecutionRecord`. |
| `hook_hmac.dart` | Pure-Dart SHA-256 and RFC 2104 HMAC-SHA256 helpers for webhook signatures (`X-Polyglot-Signature`) and workspace `hooks.json` content fingerprinting. |
| `declarative_hook_runner.dart` | `DeclarativeHookRunner` executing local `command` hooks (stdin/stdout JSON, timeout + process-tree termination, workspace trust gate) and outbound `http` webhooks (HMAC-SHA256 signing, egress allowlist/SSRF guard, 256 KiB response cap). |
| `session_hook_pipeline.dart` | Ordered `SessionHookPipeline` with `8 KB` injected-context cap, `fail_open`/`fail_closed` evaluation, subscription deduplication, redacted diagnostics sink, dynamic runner reload, and first-prompt capability fallback formatting. |
| `recent_session_digest_hook.dart` | Built-in `recent-session-digest` plugin reading workspace-scoped recent sessions from `polyglot.db` on `SessionStart`. |
