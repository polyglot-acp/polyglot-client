# ADR 0015: 7×24 Host Memory Governance, Prompt-Cache-Aligned Reaping, and Lifecycle Invariants

- **Status:** Accepted
- **Date:** 2026-12-26
- **Repositories:** `polyglot` (`app/`), paired with `polyglot-acpd` [ADR 0006](../../../polyglot-acpd/docs/adr/0006-engine-resource-lifecycle-and-backstop-reaper.md)
- **Related:** [ADR 0003](./0003-layering-and-state.md), [ADR 0004](./0004-testing-policy.md), [ADR 0010](./0010-dart-client-governance-and-ui-decomposition.md)

---

## Context

Desktop `polyglot.exe` now operates as an always-on 7×24 control plane and Relay host (serving local desktop sessions, concurrent multi-agent swarms, mobile PDA remote control, local MCP, and native voice transfers). A 5.5-day continuous production uptime audit exposed four concrete memory and process-retention gaps:

1. **Unbounded monotonic Dart heap growth (~1.97 GB private bytes):** `SessionController.disconnectIdleForMemory()` tore down Rust/child state while deliberately keeping `_state.entries` resident in Dart memory. Across 50+ opened tabs (24,000+ transcript entries), zero code paths ever unloaded `entries` back to a cold state (`entriesLoaded: false`).
2. **Incomplete host-side idle reaping coverage:** `SessionManager.reapIdleBackgroundSessions()` (previously 15 min) skipped the active foreground tab forever, only started its sweep timer when `connectedCount >= 2`, and ignored stale `SessionStatus.error` sessions.
3. **Unbounded small caches & uncollected temp transfer files:** Auxiliary caches (`_monoTextCache`, `_originCssCache`) lacked hard entry caps, and `Temp/polyglot-acpd-transfers` accumulated audio/file payloads without retention GC.
4. **No automated Pairing / Reaping / GC-Reachability / Static-Cache CI guardrails:** Regression testing checked point optimizations (`perf_memory_optimizations_test.dart`) rather than enforcing multi-day bounded memory invariants, listener/timer pairing, WeakReference GC reachability, and unbounded static cache bans.

---

## Decision

Adopt a four-layer **Host Memory Governance & Lifecycle Invariant** model where **clean primary code paths** do the heavy lifting, **Reapers act strictly as observable safety-net backstops**, and **deterministic CI invariants** prevent regressions.

### 1. Prompt-Cache-Aligned Subprocess Idle Budgets

Major provider implicit/ephemeral prompt caches expire quickly when idle:

| Provider | Default Implicit / Ephemeral Prompt Cache TTL | Notes |
| :--- | :--- | :--- |
| Anthropic Claude | **5 min** (refreshed on hit) | Optional 1h tier costs 2× cache-write surcharge |
| xAI Grok | **5 min** | Automatic prefix caching |
| Google Gemini | **~5–6 min** (implicit in-memory) | Explicit Context Caching API defaults to 60 min |
| OpenAI | **5–10 min** (standard automatic) | Up to 30 min / 12h on extended tiers |
| DeepSeek | **Hours–days** (disk-backed KV) | Local subprocess exit does not invalidate server cache |

Furthermore, for Tier-1 `session/resume` providers, disconnecting the local ACP subprocess does **not** erase warm server-side prompt cache—it only incurs ~1–2 s process re-spawn on the next prompt. Therefore, Desktop `SessionManager` adopts prompt-cache-aligned budgets:

- **Background idle disconnect (`idleDisconnectTimeout`):** **`8 minutes`** (cleanly past the 5–6 min implicit prompt-cache hot zone while cutting stale child retention nearly in half from 15 min).
- **Active foreground tab idle disconnect (`activeIdleDisconnectTimeout`):** **`12 minutes`** of zero interaction/output. Disconnects only the child ACP process while **keeping the visible UI transcript resident** so reading/scrolling is uninterrupted and the next message transparently Tier-1 resumes.
- **Full coverage:** Sweep timer activates at **`connectedCount >= 1`** (not `>= 2`), and stale **`SessionStatus.error`** sessions without active turns/approvals/goals are also eligible for disconnect.
- **Backstop observability:** Every idle reap increments structured counters on `SessionManager` (`reapedBackgroundCount`, `reapedActiveCount`, `reapedErrorCount`, `coldUnloadedCount`, plus bounded recent reap log) surfaced via `GET /v1/health` so sawtooth intervention patterns can be diagnosed immediately.

### 2. Dart Cold Session Unload (Bounded LRU Hot Window)

`SessionManager` enforces a bounded hot window (`maxHotLoadedSessions = 5` non-active sessions alongside the active tab):

- `SessionController.unloadColdEntriesForMemory()` safely clears `_state.entries` to `const []` with `entriesLoaded: false` (dropping derived diff/transcript object graphs from Dart heap) and calls `database.releaseSessionTrack(sessionId)` so `PolyglotDatabase._persistedTracks` does not retain the unloaded `List<TranscriptEntry>` **only when**:
  - The session is not disposed, is disconnected (`!isConnectedLocally`), has no in-flight hydration (`!_rustBridge.isInitializing`) or guarded pre-RPC operation (`_inFlightOperations == 0`), is in `idle` or `error` status (not `running`, `connecting`, or `needsPermission`), has no active autonomous goal, no pending permission/question/steer, no in-flight compaction, no running side branches or detached background tasks, no running local shell processes, and is not currently active; AND
  - Either `database != null` (durable SQLite backing exists) or `entries` is already empty.
  - Before unloading, any dirty unpersisted state (`_persistDebounceTimer != null` or untracked non-empty entries) is flushed via `_persistNow()` (skipping redundant SQLite+FTS5 writes on unmodified read-only tab switches), exact `persistedEntryCount` is read from SQLite (`database.countSessionEntries`) so sidebar badges and pagination stay exact even after new turns, and `_lastActivityAt` is NOT reset.
  - `SessionRustRuntimeBridge` defensively rehydrates before applying a `session.delta` onto an unloaded snapshot; `AcpdEngineBridge.sendRpc` and `SessionRustRuntimeBridge._resyncRustSession` translate Rust `session_not_found` RPC errors (and direct `session.evicted` events) into `_rustSessionRegistered = false` + `isColdRestored = true` so backstop evictions never wedge embedded sessions even across `engine.lagged`.
- Triggered automatically on:
  1. Background `disconnectIdleForMemory()` (unload cold entries immediately after disconnecting the idle child process).
  2. Tab switch (`selectSession`) and newly selected session creation (`createSession(select: true)`) LRU trim whenever non-active loaded sessions exceed `maxHotLoadedSessions`.
- Switching back to an unloaded session invokes the existing `ensureEntriesLoaded(tailOnly: true)` path to re-hydrate the tail window from SQLite in milliseconds with zero data loss.

### 3. Local API Health Telemetry, Explicit Reap Endpoint & Bounded Auxiliary Caches

- **`GET /v1/health`:** Augments the existing response with a `memory` / `lifecycle` snapshot (`rssBytes`, `sessionCount`, `connectedSessionCount`, `loadedSessionCount`, `totalResidentEntries`, and `reaper` intervention stats).
- **`POST /v1/sessions/reap-idle`:** Safe, non-destructive manual trigger (supports optional `{ "includeActive": bool, "unloadCold": bool, "forceEligibleNow": bool }`, defaulting `forceEligibleNow` to `true` on REST) that reaps eligible idle sessions without touching SQLite history or running turns—removing any need for manual OS `taskkill`.
- **Bounded caches & single-owner temp transfer GC:**
  - Cap `_monoTextCache` in `atmosphere_backdrop.dart` (`maxEntries = 192`), `WebChipLiveService._cache` (`maxEntries = 256` with LRU + TTL sweep), and `_originCssCache` in `web_chip_live_service.dart` (`maxEntries = 256` with LRU + TTL sweep).
  - Transfer staging retention (`Temp/polyglot-acpd-transfers`, 24h `.part` / 7d committed age expiry + 200 MiB oldest-first cap) is owned solely by Rust `FileTransferManager` (`polyglot-acpd` ADR 0006) rather than duplicated in Dart.

### 4. Four-Pillar Deterministic Lifecycle Invariant Guardrails (CI)

1. **Pairing Invariants (`host_memory_governance_test.dart`):** Deterministic `FakeAsync` tests verifying single-session timer arming (`>= 1` live session), zero pending timers after `closeSession` / `closeAll` / `dispose`, and `PolyglotDatabase._persistedTracks` release on unload/close.
2. **Multi-Day Reaping & Memory-Ceiling Invariants (`host_memory_governance_test.dart`):** Deterministic `FakeAsync` 7-day / 100-session simulation asserting `loadedNonActiveSessions <= maxHotLoadedSessions`, `totalResidentEntries <= budget`, prompt-cache-aligned 8m/12m reaping, protection of active turns/side branches/background tasks/compaction, preservation of `_lastActivityAt`, and lossless SQLite reload.
3. **Local API Governance Contract (`projects_and_local_api_test.dart`):** Verifies `GET /v1/health` memory telemetry, `POST /v1/sessions/reap-idle`, and `400 Bad Request` validation on invalid JSON bodies.
4. **Static Unbounded Cache Gate (`architecture_boundary_test.dart`):** Ratchet check (with comment/string stripping and inferred-type detection) forbidding new unbounded mutable `static final Map` / `LinkedHashMap` / `HashMap` / `Set` declarations under `app/lib/` (permitting `const`, bounded caches, or shrink-only allowlisted entries).

### 5. Default-Coverage Governance & All-Entrypoint Enforcement (2026-12-27 Follow-up)

Allowlist-style tests leave blind spots whenever new non-UI entrypoints (Local API, MCP, Relay) or new long-lived host services are added. To shift memory governance from opt-in spot checks to **default full coverage**, the host adds four structural guarantees:

1. **Bounded-by-Construction Primitives & Unified Registry (`infra/host_memory_governance.dart`):**
   - `BoundedSet<E>` and `BoundedMap<K, V>` enforce hard `maxEntries` ceilings at construction time and expose deterministic `evictionCount` telemetry.
   - `HostMemoryParticipant` (`memoryParticipantId` + `collectMemoryBudgets()`) and `HostMemoryRegistry` aggregate live gauges and hard ceilings from all 7×24 Composition-Root host services (`LogBuffer`, `AcpdEngineBridge`, `BuiltInBrowserService`, `WebChipLiveService`, `SessionManager`, `HubRelayService` / `RelayHostHandler`) and publish `participants` + `budgetViolations` on `GET /v1/health`.
2. **All-Entrypoint Cold-Read Isolation & Automatic Hot-Window Enforcement:**
   - Read-only Local API / MCP inspection (`readSession`, `readSessionDiffs`) reads directly from SQLite and immediately releases any temporary `PolyglotDatabase._persistedTracks` entry when the session was not already tracked, leaving `SessionController._state.entries` cold (`entriesLoaded: false`) and `_persistedTracks` unpolluted.
   - `SessionController.ensureEntriesLoaded()` refreshes `touchActivity()` and `SessionManager` enforces `enforceHotLoadedSessionLimit(protectSessionId: ...)` automatically whenever any non-active controller transitions to `entriesLoaded: true`, closing non-`selectSession` hot-window bypasses.
   - `RelayHostHandler` replaces unbounded trackers with `BoundedSet` / `BoundedMap` (`maxTrackedCorrelationIds = 512`, `maxRelayedSessions = 256`), clears correlation IDs upon `session.snapshot`, and prunes closed session IDs on inventory sync; `HubRelayService` bounds `_remoteSkillsCache` (`maxCachedRemoteSkillNodes = 64`); `SessionRustRuntimeBridge` clears `_observedTerminalToolCallIds` on idle disconnect, eviction, and close (re-seeded cleanly from the next reconnect snapshot without replaying hooks).
3. **Default-Deny CI Architecture Gates (`architecture_boundary_test.dart`):**
   - Every `HostMemoryParticipant` field wired in the Composition Root (`app/lib/app.dart`) must be registered in `_hostMemoryRegistry` and passed into `PolyglotLocalApiService`.
   - New `.ensureEntriesLoaded(` call sites outside `session/` are denied by default unless present in the shrink-only write-bridge baseline.
4. **Full-Host 7×24 Soak Backbone (`host_memory_governance_test.dart` Pillars 4–7):**
   - Deterministic tests verify zero-pollution Local API cold reads, bypass hot-window bounds, bounded Relay trackers & dead-session pruning, bridge observer reset without hook replay, `BoundedSet`/`BoundedMap` eviction contracts, and a full-host soak assembling all Composition-Root participants in `HostMemoryRegistry` and asserting `findBudgetViolations()` stays empty throughout mixed workloads.

---

## Consequences

- **Flat long-horizon Dart heap:** Opening hundreds of sessions over weeks stays bounded by the hot LRU window (`1 active + 5 recent`) instead of growing monotonically toward multi-GB RSS.
- **Prompt-cache-friendly aggressiveness:** Background tabs release ~450 MB child trees after 8 min and forgotten active tabs after 12 min—strictly beyond major providers' 5–10 min implicit prompt cache cliff.
- **Engine + Host defense-in-depth:** Paired with `polyglot-acpd` ADR 0006, clean primary paths handle normal lifecycle while the Rust backstop reaper catches any missed host disconnect and reports sawtooth anomalies via telemetry.
- **Default-coverage accountability:** Any newly introduced long-lived `HostMemoryParticipant` or external `ensureEntriesLoaded()` bypass is caught automatically by CI architecture gates and full-host soak assertions rather than waiting for multi-day production leaks.
