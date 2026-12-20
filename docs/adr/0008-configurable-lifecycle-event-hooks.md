# ADR 0008: Configurable Lifecycle Event Hooks across Polyglot Host and `acpd`

- **Status:** Accepted (2026-12-20)
- **Related:** [ADR 0002](0002-acp-only.md), [ADR 0003](0003-layering-and-state.md), [ADR 0005](0005-polyglot-server-and-rust-acpd.md), [ADR 0007](0007-linear-mainline-side-branches-and-turn-graph.md)

## Decision

Introduce a unified, provider-agnostic **Lifecycle Event Hook** architecture split cleanly along [ADR 0005](0005-polyglot-server-and-rust-acpd.md)'s Compute vs. Storage boundary with **zero unnecessary round-trips**:

1. **Host / Control Plane (`polyglot-client` Desktop host and `polyglot-server` Go Hub) owns direct lifecycle hooks, storage access, and runner execution:**
   - **Host-direct events** (`SessionStart`, `SessionHydrate`, `AfterTurn`, `SessionEnd`) run directly inside the Host's `HookPipeline` right before `session.create` / `session.hydrate` and upon terminal turn/session transitions—avoiding redundant `Host → acpd → Host → acpd` hops while having sub-millisecond access to `polyglot.db` / `db.Store`.
   - The Host evaluates scoping filters and executes configured runners—**Built-in Host Plugins** (in-process), **Declarative Local Command Hooks** (`hooks.json` with a strict JSON stdin/stdout contract on trusted local hosts, M3), and **HTTP Webhooks** (for self-hosted and cloud-sandbox deployments, M3)—and feeds resulting mutations (`systemPrompt` append blocks, first-prompt fallback, `envOverrides`) into `session.create` / `session.hydrate` or direct-track runs.
2. **`polyglot-acpd` (`acpd-core`) owns protocol-boundary interception points (`BeforePrompt`, `OnPermissionRequest`):**
   - For protocol-boundary blocking events that must enforce uniform policy regardless of which client/device/track submits a prompt or triggers a permission request, `acpd-core` accepts an opt-in `hookSubscriptions` manifest on `session.create` / `session.hydrate`.
   - When subscribed, `acpd-core` emits a typed `host.hook.invoke` envelope over the existing bidirectional Hub Protocol v1 stream (zero C-ABI signature change) and awaits a correlated `host.hook.result` envelope with strict per-hook timeouts and explicit `fail_open` / `fail_closed` policies—without embedding local SQLite or spawning arbitrary user shell scripts inside the stateless compute core.
   - Non-blocking tool observation (`OnToolCallObserved`) consumes the existing normalized `session.delta` stream with zero additional wire frames.

## Why

- **Eliminate per-provider hook fragmentation:** Upstream ACP CLIs expose incompatible hook schemas, event taxonomies, and injection semantics—or none at all. A Polyglot-owned hook layer lets cross-provider capabilities (cross-session continuity digest injection, unified permission guardrails, audit logging, external notifications, and post-turn memory consolidation) be configured once and applied consistently across all providers.
- **Preserve ADR 0005 Compute vs. Storage and cloud readiness:** Keeping hook execution and storage reads on the Host / Control Plane preserves `acpd-core` as a stateless-disk, multi-replica-ready Rust engine. Hooks that depend on historical state (e.g., querying recent sessions from `polyglot.db` or `polyglot-server`'s `Store`) run directly against the canonical history SoT with sub-millisecond latency and work identically across Desktop FFI, C2S daemon mode, and future cloud sandboxes.
- **Keep ACP protocol scope explicit:** `acpd` wraps the ACP boundary rather than replacing each agent CLI's private internal reasoning loop. Scoping Polyglot hooks to Session, Turn, Permission, and observed Tool Call boundaries delivers high-leverage cross-provider automation without coupling to undocumented upstream internals.
- **Zero-cost when unsubscribed:** Advertising active hook subscriptions via a `hookSubscriptions` manifest on `session.create` / `session.hydrate` guarantees zero extra RPC round-trips or latency on the hot path for sessions without hooks.

## Architectural Contract

### 1. Lifecycle Event Taxonomy & Capabilities

| Event | Owner / Trigger Point | Mode | Default Failure Policy | Permitted Mutations / Effects |
| :--- | :--- | :--- | :--- | :--- |
| `SessionStart` | **Host-direct** before `session.create` / direct start | Blocking (local) | `fail_open` | Append `systemPrompt` blocks (with first-prompt fallback), attach scoped env/metadata hints |
| `SessionHydrate` | **Host-direct** before `session.hydrate` | Blocking (local) | `fail_open` | Augment handoff summary or `systemPrompt` append blocks |
| `BeforePrompt` (`before_prompt`) | **`acpd-core` RPC** before ACP `session/prompt` (skips internal compaction continuations) | Blocking (`host.hook.invoke` ↔ `host.hook.result`) | `fail_open` (configurable `fail_closed`) | `continue` (optionally rewriting `prompt` / `blocks`) or `reject` dispatch with user-visible reason |
| `OnPermissionRequest` (`on_permission_request`) | **`acpd-core` RPC** on ACP `session/request_permission` (after `bypassPermissions`, before `approval.requested`) | Blocking (`host.hook.invoke` ↔ `host.hook.result`) | `fail_open` (falls through to interactive UI; optional `fail_closed` deny) | Return deterministic `allow`, `deny`, or `ask` (with optional `permissionOptionId` and audit `reason`) |
| `OnToolCallObserved` | **Host observer** on normalized `session.delta` terminal tool transitions | Async (observer) | `fail_open` | Audit logging, metrics, external telemetry/webhooks (non-mutating) |
| `AfterTurn` | **Host observer** after turn reaches terminal state (`end_turn`, `cancelled`, `error`) | Async (observer) | `fail_open` | Notifications, webhook dispatch, cross-session digest/memory indexing |
| `SessionEnd` | **Host observer** on session close / terminal disposal ([ADR 0007](0007-linear-mainline-side-branches-and-turn-graph.md)) | Async (observer) | `fail_open` | Final archival, external cleanup, summary persistence |

**Explicit ACP Boundary Note:** Agent-internal multi-step loop mechanics (such as injecting hidden system messages between internal tool turns inside an upstream CLI, or rewriting arguments/outputs of unprompted internal tool executions) remain the responsibility of each agent runtime's native hook system. Polyglot hooks operate strictly at the unified ACP orchestration boundary.

### 2. `acpd-core` ↔ Host Hook Protocol Contract

1. **Opt-In Subscription Manifest:** `session.create` and `session.hydrate` accept an optional `hookSubscriptions` array (`[{ event, timeoutMs?, failurePolicy? }]`) listing only the blocking protocol events active for that session (`before_prompt`, `on_permission_request`). Unlisted events bypass hook dispatch completely with zero overhead.
2. **Typed Blocking RPC (`host.hook.invoke` ↔ `host.hook.result`):**
   - `acpd-core` emits `host.hook.invoke` carrying `invocationId`, `event`, `sessionId`, `projectId`, `workspacePath`, `agentId`, `branchId`, `branchScope` (`mainline | side_branch`), `mainlineEpoch`, `timeoutMs`, `failurePolicy`, and event-specific fields (`prompt`, `blocks`, or `permission`).
   - Host replies with `host.hook.result` carrying `invocationId`, `sessionId`, `action` (`continue | reject | allow | deny | ask`), optional `reason`, `prompt`, `blocks`, `permissionOptionId`, and `error`.
   - Enforces a per-hook wall-clock timeout (default `2000 ms` for `before_prompt`, `5000 ms` for `on_permission_request`, clamped to `[50 ms, 30000 ms]`).
   - Responses are strictly schema-validated; malformed outputs, errors, or timeouts obey the hook's declared `failurePolicy` (`fail_open` by default, `fail_closed` for explicit security/compliance gates) and emit structured diagnostics.
   - `host.hook.result` is explicitly allowlisted in `acpd-core`'s compaction lock gate so in-flight hook invocations can never deadlock.
   - In `polyglot-server`, `internal/hub` intercepts `host.hook.invoke` emitted by a Node peer, dispatches it to the Server's `HookHandler`, and routes `host.hook.result` directly back to the originating Node peer without broadcasting it to client subscribers.
3. **Zero Hot-Path Delta Blocking:** Streaming `agent_message_chunk` and `agent_thought_chunk` deltas are never hook-intercepted synchronously, preserving the 16 ms coalescer and 60/120 fps UI frame budgets.

### 3. Cross-Provider Context Injection & Capability Fallback

For `SessionStart` and `SessionHydrate` hooks returning injected context blocks (e.g., a bounded cross-session recent-history digest):
- **Primary path:** Append blocks to the ACP `session/new` `systemPrompt` (`mode: "append"`) payload already wired in `SessionController` when `caps.sessionCapabilities.systemPrompt == true`.
- **Fallback path:** When a provider does not advertise `sessionCapabilities.systemPrompt`, the Host deterministically prepends a bounded, clearly delimited context header to the first user prompt (`ContentBlock[]`), keeping behavior consistent across providers.
- **Size guardrails:** Enforce a configurable byte/character cap on total injected hook context (e.g., default `8 KB`) to prevent runaway token inflation.

### 4. Host Runners & Scoping Rules

The Host / Control Plane supports three runner types behind one uniform `HookRunner` interface:

1. **Built-in Host Plugins (`type: "builtin"`):** In-process Dart (Desktop) or Go (`polyglot-server`) handlers with direct read/write access to `polyglot.db` / `Store` (e.g., `recent-session-digest`, `audit-logger`, `branch-guard`). Sub-millisecond latency, zero subprocess overhead.
2. **Local Command Hooks (`type: "command"`):** External scripts configured via user-level or trusted workspace `hooks.json`, communicating via camelCase JSON on `stdin`/`stdout`, supervised with strict timeouts and process-group / Win32 Job Object cleanup. Disabled in untrusted workspaces until explicitly trusted by the user, and disabled by default in multi-tenant cloud runtimes.
3. **HTTP Webhooks (`type: "http"`):** Outbound `POST` requests (e.g., `https://hooks.example.com/polyglot/events`) with HMAC signatures, strict timeout caps, and configurable egress allowlists—serving as the primary extension point for `polyglot-server` and cloud-sandbox deployments.

**Scoping & Privacy Isolation:** Every hook rule supports declarative matchers (`projectIds`, `workspaceGlobs`, `agentIds`, `branchScopes`, `modes`) so cross-session memory or personal automation hooks never leak across unrelated repositories or work/personal boundaries. By default, `SessionStart` and `AfterTurn` hooks target `branchScope: "mainline"` unless explicitly opted in for ADR 0007 `side_branch` runs.

## Phased Delivery Plan

| Milestone | Scope | Exit Criteria |
| :--- | :--- | :--- |
| **M1 · Host-Side `SessionStart` & `AfterTurn` Extension Point** | Extract a clean `SessionHookPipeline` in `polyglot-client` reusing the existing `systemPromptBlocks` (`mode: "append"`) + first-prompt fallback path; ship the first built-in hook plugin (scoped cross-session recent-digest provider backed by `polyglot.db`) without changing `acpd-ffi` ABI. | New sessions across all providers optionally receive bounded, workspace/scope-filtered recent context with zero extra agent tool calls and `< 5 ms` startup overhead. |
| **M2 · `acpd-core` Protocol Hook RPCs (`BeforePrompt`, `OnPermissionRequest`, `OnToolCallObserved`)** | Add `hookSubscriptions` and `host.hook.invoke` to `polyglot-acpd` (`spec/` + golden fixtures + Rust runtime) and `polyglot-server` Hub Protocol v1; wire blocking permission policy and prompt-enrichment hooks across Desktop FFI and C2S daemon mode. | Unsubscribed sessions measure zero RPC overhead; timeout and `fail_open`/`fail_closed` contracts pass deterministic fixture tests across FFI and daemon transports. |
| **M3 · Declarative User Config, Webhooks & Settings UI** | Add user/trusted-workspace `hooks.json` loader (`command` + `http` webhook runners), workspace trust prompt, Settings management UI, and redacted hook execution diagnostics in the Log tab. | Users can configure, test, enable/disable, and audit custom hooks end-to-end across Desktop and `polyglot-server` without modifying application code. |

## Revisit Trigger

Re-evaluate running an embedded hook runner directly inside `acpd-daemon` only if standalone headless `acpd-daemon` deployments (completely decoupled from `polyglot-server` and `polyglot-client`) become a primary distribution target requiring self-contained local scripting without an external Host control plane.

## Rejected

- **Embedding a shell-command runner and SQLite reader inside `acpd-core`:** Violates [ADR 0005](0005-polyglot-server-and-rust-acpd.md)'s stateless-disk Compute vs. Storage boundary, complicates multi-tenant cloud sandbox hardening, and duplicates `polyglot.db` / `Store` access paths.
- **Relying exclusively on vendor-native CLI hooks (`~/.gemini/config/hooks.json`, etc.):** Fragments configuration per provider, cannot access Polyglot's cross-provider session database, and breaks parity when switching models mid-workflow.
- **Synchronous hooks on streaming token deltas:** Threatens 16 ms coalescing latency and UI smoothness for negligible orchestration value.
- **Auto-executing untrusted repository-local command hooks:** Creates an immediate arbitrary code execution vector when opening third-party repositories; workspace command hooks must require explicit user trust approval.
