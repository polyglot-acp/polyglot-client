# ADR 0007: Linear Mainline, Side-Branch Orchestration, and Turn Graph Control Plane

- **Status:** Accepted (2026-12-16)
- **Related:** [ADR 0002](0002-acp-only.md), [ADR 0003](0003-layering-and-state.md), [ADR 0005](0005-polyglot-server-and-rust-acpd.md), [ADR 0006](0006-flutter-thin-ui-and-pluggable-rust-cores.md)

## Decision

Unify multi-agent broadcast, historical fork/retry, and cross-provider agent fan-out under a single **Linear Mainline + Attached Side Branches (`squash-and-land`)** orchestration model, backed by a golden-standard incremental protocol across `polyglot-acpd` / `polyglot-server` and exposed through an interactive **Turn Graph** control plane (D3 on Web, hybrid `CustomPainter` rail + native rows on Flutter).

Conceptually, a Polyglot Side Branch is a **cross-provider, visual, human-in-the-loop first-class subagent**: single-vendor CLI agents keep using their own internal subagents for lightweight homogenous subtasks, while cross-vendor comparison, broadcast, and human-inspectable parallel exploration all converge onto one shared `Branch` primitive.

## Why

- **Cognitive anchor without DAG bloat:** Multi-agent collaboration breaks down when readers lose track of the canonical conversation state. Adopting the Monorepo linear-history mental model (one canonical `main` spine + short-lived side branches that squash-land back onto `main`) captures the ergonomics of branching and parallel review while avoiding general multi-parent DAG complexity (LCA deduplication, topological reordering, and cross-device DAG sync hazards).
- **Interactive ACP reality:** Unlike stateless completion APIs, ACP agents stream tool calls, emit permission requests, invoke `ask_question`, mutate files, and push `update_plan` updates. Isolating parallel runs into attached side branches with explicit execution boundaries prevents focus contention and shared-state corruption.
- **Zero-waste orchestration:** Pulling mainline deltas strictly on demand and letting agents land results via a lightweight tool call avoids per-turn context inflation and unnecessary secondary summarization round-trips.
- **1 Protocol SoT across Desktop and Web:** Defining branch state, tombstones, and summary indices once in `polyglot-acpd` (`spec/` + golden fixtures) and `polyglot-server` lets both Flutter Desktop and Web clients share bidirectional incremental sync and deterministic Git-rail layout semantics from day one.

## Architectural Contract

### 1. Data Model: Canonical Mainline, Side Branches, and Mainline Reset

1. **Canonical Mainline (`main`):**
   - Every session maintains exactly one linear mainline timeline. Standard single-agent turns append directly to `main` with zero extra workflow friction.
   - Default transcript rendering, SQLite FTS5 search, Relay sync baselines, and default handoff context all anchor on `main`.
2. **Attached Side Branches (`side_branch`):**
   - Parallel broadcast, historical fork/edit, and agent-initiated fan-out attach isolated side branches to an anchor entry (`branchId`, `anchorEntryId`, `agentProfileId`, `status: active | landed | detached`, optional `worktreePath`).
   - Upstream `ProviderSessionAffinity` refines from session scope `(sessionId, agentProfileId)` to branch scope `(branchId, agentProfileId)` so sibling branches never collide on linear upstream ACP sessions.
3. **Reset Mainline + Append-Only Tombstones:**
   - Arbitrary mid-history deletion is disallowed to prevent broken ancestry and orphaned context. Destructive rollback converges onto a single **`Reset Mainline`** operation at a target mainline anchor.
   - Resetting `main` cascades `detached` tombstones across all subsequent mainline entries and their derived side branches. Detached records are excluded from default views, FTS5 queries, and handoff deltas while remaining in storage for Undo and deterministic Relay reconciliation.
   - **Upstream Session Invalidation:** Because upstream remote provider sessions cannot roll back server-side history, any `ProviderSessionAffinity` that has observed a `detached` or replaced mainline entry MUST be invalidated immediately and lazily re-created from the clean mainline on next invocation.

### 2. Concurrency, Permissions, and Resource Isolation (No Global GIL)

Parallel branches avoid a global execution lock (GIL) by partitioning resources by mutability:

1. **Read & Peer Awareness (Lock-Free):** Side branches concurrently inspect workspace files and read sibling branch indices / mainline deltas via read-only tools.
2. **Auto-Approval Gate for Branches:**
   - Opening parallel side branches requires auto-approval (skipping interactive permission prompts) to avoid cross-branch prompt focus contention; interactive step-by-step approval stays on standard single-mainline execution.
   - **Read-only branches** enforce host-level blocking of mutating tools, workspace writes, global `update_plan` overrides, and exclusive host peripherals (independent of model compliance).
   - **Write-enabled auto-approved branches** MUST bind to an isolated **Git Worktree**, isolating file mutations spatially rather than serializing conversations behind a global lock.
   - **Indivisible host peripherals** (e.g., Computer Use desktop input, a single docked browser tab) use fine-grained resource leases instead of locking entire agent turns.
3. **Interactive Clarifications (`ask_question`):** Branch system guidance encourages autonomous completion with open questions listed at the end; if a branch blocks on user input, it badges the branch slot silently rather than hijacking mainline focus.

### 3. Progressive Disclosure & Natural Return to Mainline

1. **Direct Return Default:** Launching a side branch defaults to single-turn direct return onto `main` (zero friction for both multi-model code review and multi-agent chat). Multi-turn branches remain open until returned explicitly via agent tool call or user action.
2. **Low-Overhead Inline vs. Summary Threshold:**
   - Single-turn branch responses below an internal environment-configurable character threshold (e.g., `POLYGLOT_BRANCH_INLINE_MAX_CHARS`, default `2000`, not exposed as mandatory end-user settings clutter) land verbatim onto `main` with zero extra latency.
   - Multi-turn or oversized branches land a concise, natural return message (1–2 sentences in the agent's own tone—no rigid corporate template) paired with a preserved session index pointing to the full side-branch transcript for on-demand expansion or agent lookup.
3. **Per-Branch Independence:** Each branch lands its own response or summary independently, avoiding cross-model secondary summarization drift.
4. **Fork-Based Summarization & Fallback:** When standalone compression is invoked (e.g., manual squash or re-summarize), prefer native ACP `session/fork` when the provider advertises `sessionCapabilities.fork == true` (reusing upstream KV cache and closing the forked summary session immediately to leave the branch unpolluted). Providers without `fork` support fall back to an ephemeral session seeded with the branch transcript. Summarization errors or timeouts degrade cleanly to folded verbatim landing.

### 4. Minimal Agent MCP API Surface (Pull-on-Demand)

To avoid per-turn token inflation, Polyglot does not push mainline deltas into active side branches on every turn. When `main` advances after a branch's `anchorEntryId`, the host attaches only a minimal staleness indicator (e.g., `[mainline +2 turns since fork]`), and agents pull context strictly on demand.

| MCP Tool | Caller Scope | Responsibility |
|---|---|---|
| `polyglot_branch_fanout` | Mainline (default) | Spawn `1..N` sibling side branches targeting specified configured `agentId`s with shared or per-target prompts. |
| `polyglot_branch_return` | Side Branch | Allow the branch agent to decide when to land onto `main` (optional natural return text; short replies may reuse the turn output directly without an extra LLM round-trip; full branch transcript stays indexed). |
| `polyglot_branch_peek` | Mainline / Side Branch | Read-only on-demand pull of `mainline_delta` since `anchorEntryId`, or sibling branch status and transcript index. |

**Mandatory Fan-Out Guardrails:**
- **`max_fanout_depth = 1` by default:** First-level side branches cannot recursively call `polyglot_branch_fanout`, eliminating cyclic agent-to-agent fan-out loops at the protocol layer.
- **Bounded fan-out & allowlist:** Cap per-turn fan-out concurrency (e.g., `<= 4`), validate targets against configured `agentId`s, and strictly inherit read-only / Git Worktree isolation rules.

### 5. Canonical History Sovereignty, `mainlineEpoch` Addressing, and Terminal Disposal

Because upstream ACP providers maintain strictly linear, isolated session stores, Polyglot treats provider-side sessions as **ephemeral compute caches** and owns the sole **Canonical History SoT**:

1. **`mainlineEpoch` Addressing & Canonical Hydration:**
   - Replace simple `(sessionId, agentProfileId)` affinity with an epoch-scoped handle table:
     `(logicalSessionId, branchId, agentProfileId, mainlineEpoch) -> { providerSessionId, syncedUpToEntryId, status }`.
   - `mainlineEpoch` increments monotonically on every `Reset Mainline` or adopted-reply switch.
   - **Hot resume:** Matching active tuple reuses `providerSessionId` (preserving upstream KV cache and opaque reasoning state) and appends only the delta after `syncedUpToEntryId`.
   - **Cold resume / epoch mismatch:** Never search or recover from provider-native linear history lists. Compute the unique linear path `root -> anchor -> branchTip` from Polyglot storage and re-hydrate a clean upstream session via `session.hydrate` (or exact `session/fork` when parent anchor matches `mainlineEpoch` and `sessionCapabilities.fork == true`).
2. **Graph-Aware Search & Read:**
   - Both user FTS5 search and agent MCP reads (`polyglot_search_sessions`, `polyglot_read_session`, `polyglot_branch_peek`) query Polyglot's logical view with explicit `scope: "mainline" | "branch" | "all_active"`, filtering `detached` tombstones by default.
3. **Terminal Disposal Primitive (`acpd` Lifecycle Hook — `session/close` + `session/delete`):**
   - Active mainline and active side branches retain their upstream `providerSessionId` for KV-cache efficiency and reasoning-state continuity.
   - Once a side branch enters a **terminal state** (landed/merged into Polyglot storage and handed over to Polyglot custody, `pruned`, `detached` by `Reset Mainline`, or ephemeral summary completed), `acpd` emits a terminal disposal lifecycle transition executing capability-driven cleanup:
     1. Send ACP `session/close` when `sessionCapabilities.close == true` to release active runtime resources.
     2. Send stabilized ACP `session/delete` when `sessionCapabilities.delete == true` so Polyglot assumes sole long-term storage custody without polluting native CLI/app history lists.
     3. Never directly `rm` or mutate third-party CLI private SQLite databases or state directories outside official protocol methods (avoids cross-process SQLite corruption and undocumented schema coupling).
   - **Capability Reality & Known Upstream Limitation (2026-12-16 live probe):**
     - `codex-acp` (`2.16.1`): advertises `close`, `delete`, `fork` (immediate full disposal support).
     - `agy` (`1.5.32`): advertises `close`, `fork`; does not yet advertise `delete`.
     - `dsh` (`0.0.1`): advertises `close`, `list`, `resume`; does not yet advertise `delete` or `fork`.
     - Providers lacking `sessionCapabilities.delete` (and `ephemeral: true` / `store: false`) retain residual native history fragments until upstream adds standard ACP `session/delete` or ephemeral session flags; minimizing unnecessary session spawning (in-turn `polyglot_branch_return` and inline short replies) is the primary universal mitigation. Long term, stateless API-backed runtimes (`store: false`) eliminate provider-side storage pollution completely.

### 6. Turn Graph Control Plane & Cross-Client Rendering

1. **Single Source of Truth (Pure Projection):** Turn Graph supports full lifecycle CRUD—**Create** (`Fork`, `Broadcast`, `Land/Adopt`), **Read** (hover ancestry highlight, click-to-jump, checkout side branch, provider/mainline filters), **Update** (edit prompt to fork, switch adopted reply, tag/rename/pin nodes), and **Delete** (`Prune` side branch, `Reset Mainline` with Undo). All mutations execute through the core session mutation API (`acpd` / SQLite / Hub sync), and the graph UI renders purely from recomputed state.
2. **Shared Deterministic Lane Layout:** Both clients consume the same deterministic `(row, lane, edges)` Git-rail specification: Lane 0 is always `main`; side branches occupy Lanes `1..k` with cubic Bézier fork and squash-return arcs.
3. **Client Renderers:**
   - **Web (`polyglot-server` embedded UI):** **D3** SVG renderer with `enter`/`update`/`exit` transitions driven directly by the deterministic lane coordinates.
   - **Flutter (`polyglot` Desktop / Mobile):** Zero-dependency hybrid widget—left `CustomPainter` rail for virtualized 120 fps track/arc rendering paired with right native `ListView.builder` rows hosting all CRUD controls (context menus, hover action bars, inline rename inputs, keyboard focus, and accessibility).

## Phased Delivery Plan

| Milestone | Scope | Exit Criteria |
|---|---|---|
| **M1 · Golden Protocol & State Foundation** | Define `main` + `side_branch` + `detached` tombstones + `mainlineEpoch` handle registry + summary index schema and incremental sync events in `polyglot-acpd` (`spec/` + fixtures), `polyglot-server`, and Desktop SQLite; implement `Reset Mainline` with automatic upstream invalidation and `acpd` terminal disposal (`session/close` + `session/delete`); wire `sessionCapabilities.delete` / `session/delete` and `session/fork` (+ ephemeral fallback) across `polyglot-acpd` and `packages/acp`. | Mainline reset & Undo preserve data integrity, invalidated upstream sessions never leak rolled-back turns, terminal disposal invokes `session/delete` on capable providers, and cross-client incremental sync tests pass. |
| **M2 · Broadcast, Landing & Turn Graph V1** | Implement user multi-agent broadcast and `polyglot_branch_fanout` / `polyglot_branch_return` / `polyglot_branch_peek` with `max_fanout_depth = 1`; enforce read-only vs. Worktree-bound auto-approval guards; implement direct-insert threshold + natural return message + transcript index; ship Turn Graph V1 on Web (D3) and Flutter (`CustomPainter` rail + native rows) with `Fork`, `Adopt`, `Prune`, and `Reset`. | Parallel 3-agent runs stream cleanly without focus or file contention, short turns land with zero extra latency, and Desktop/Web graphs stay in sync. |
| **M3 · Deep Side Branches & Full Graph CRUD** | Enable multi-turn interactive follow-ups inside any side branch with on-demand re-landing and switch-adopted mainline updates; expose sibling branch peer-awareness reads; add Turn Graph tagging, renaming, filtering, and Undo polish. | Users can explore arbitrarily deep side branches, switch adopted replies, and curate session trees end-to-end across Desktop and Web. |

## Revisit Trigger

Re-evaluate general multi-parent DAG merges only if Polyglot introduces visual workflow authoring where users explicitly compose arbitrary multi-input graphs across divergent long-lived histories rather than anchoring around a primary conversational timeline.

## Rejected

- **General multi-parent Git DAG for chat history:** High cognitive overhead and complex LCA/reordering/sync semantics with minimal practical benefit over Linear Mainline + Squash-Land + Quotes.
- **Global execution GIL across concurrent branches:** Serializes parallel agent work, degrades responsiveness, and breaks multi-model collaboration flow.
- **Per-turn mainline context push into every side branch:** Burns tokens unnecessarily on intermediate turns when mainline has not changed or is irrelevant to in-flight branch work.
- **Rigid corporate summary templates for branch return:** Breaks conversational naturalness across heterogeneous workflows (casual chat vs. code review vs. debugging).
- **Physical deletion of rolled-back turns or heavy node-editor libraries for Flutter Git-rail views:** Physical deletion breaks Undo and cross-device sync reconciliation; heavy infinite-canvas libraries fight strict Lane-0 Git-rail layout and native list virtualization.
- **Deleting upstream sessions mid-conversation or directly mutating third-party CLI storage files:** Premature deletion invalidates upstream KV cache and opaque reasoning signatures; direct filesystem/SQLite deletion outside official ACP `session/delete` risks corrupting active CLI databases and couples Polyglot to undocumented schemas.
