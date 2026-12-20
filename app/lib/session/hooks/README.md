# Session Lifecycle Hooks (`session/hooks/`)

Host-side Lifecycle Event Hook pipeline and built-in plugins implementing [ADR 0008](../../../../docs/adr/0008-configurable-lifecycle-event-hooks.md) (M1 + M2).

## Boundary & Responsibilities

- **Depends on:** `packages/acp`, `session/polyglot_db.dart`, `session/transcript_models.dart`.
- **Forbidden:** Never import `services/` or `ui/` widgets (`ADR 0003` downward-only rule).

| File | Responsibility |
| :--- | :--- |
| `hook_models.dart` | Typed Hub Protocol v1 hook contracts (`HookSubscription`, `HostHookInvokePayload`, `HostHookResultPayload`), Host-direct lifecycle contexts, and `LifecycleHookRunner` interface. |
| `session_hook_pipeline.dart` | Ordered `SessionHookPipeline` with `8 KB` injected-context cap, `fail_open`/`fail_closed` evaluation, subscription deduplication, and first-prompt capability fallback formatting. |
| `recent_session_digest_hook.dart` | Built-in `recent-session-digest` plugin reading workspace-scoped recent sessions from `polyglot.db` on `SessionStart`. |
