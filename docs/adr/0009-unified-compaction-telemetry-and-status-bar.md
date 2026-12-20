# ADR 0009: Unified Compaction Controls, Live Telemetry Metrics, and Bottom Status Bar

- **Status:** Accepted
- **Date:** 2026-12-19
- **Repositories:** `polyglot` (primary), paired with `polyglot-acpd` ADR 0004
- **Related:** [ADR 0003](./0003-layering-and-state.md), [ADR 0006](./0006-flutter-thin-ui-and-pluggable-rust-cores.md), `polyglot-acpd` ADR 0004

---

## Context

As Polyglot adds richer session controls and multi-provider telemetry, two UI and ergonomics pressures have converged:

1. **Composer toolbar congestion**:
   - The docked `ComposerBar` bottom row mixes authoring controls (attachments, model, thinking level, permission mode, Markdown preview, focus editor, broadcast, send) with ambient session telemetry (workspace/branch chip and context usage ring).
   - Adding cache hit rate, real-time TPS, compaction state, and future system-level indicators directly inside the composer would crowd the input controls and break narrow-window ergonomics, despite ample canvas margin around the reading column.
2. **Misleading context ring and manual-only compaction**:
   - Standard ACP `usage_update` reports raw model capacity (e.g., `1.0M`), causing the ring to look nearly empty (`4.8%` / `10%`) well after effective performance degrades or approaches an auto-compact budget.
   - Users lacked a unified one-click `Compact` action, transcript compaction markers, and optional deterministic auto-compaction settings.

---

## Decision

### 1. Full-Width Bottom `TelemetryStatusBar` (KDE Panel Slot Model)

Introduce a thin (24px), full-width desktop bottom status bar at the shell root (`app_shell.dart`), structured around three extensible KDE-Panel-style slots (`left`, `center`, `right`):

- **Left slot (Environment & Location)**: Active workspace name / Git worktree branch / remote node uplink status (clickable to switch workspace or target).
- **Center slot (Transient Status)**: Empty at rest to preserve visual calm; surfaces transient operational notices such as `Compacting…` / `Auto-compacting…`.
- **Right slot (Telemetry Tray)**:
  - **Context ring & budget readout**: Renders `used / effectiveCompactLimit` when a compaction budget is active (falling back to `used / contextSize`), with hover tooltip showing both auto-compact budget and raw model capacity. Clicking opens the Right Context Panel `Usage` tab.
  - **Cache hit rate**: Deterministic ratio (`84%` or `--` when unreported by the provider), with hover breakdown of last-turn vs session-cumulative cache hits.
  - **Throughput (TPS)**: Live estimated `~XX tok/s` during streaming generation and settled `XX tok/s` after turn completion (computed in `acpd-core` excluding tool-call waits).
  - **Unified Compact trigger**: One-click button (with confirmation/busy guard) invoking `session.compact` across all providers.
- **Composer decluttering**: Remove the context ring meter (and redundant docked workspace telemetry) from `ComposerBar`'s inline toolbar so the composer focuses strictly on authoring and prompt execution.
- **Visibility toggle**: Expose a user preference (`showTelemetryStatusBar`, default `true`) in Settings so distraction-free workflows can hide the bar cleanly.

### 2. Unified Compaction UX & Dual-Track Auto-Compact Settings

- **Transcript compaction boundary**: Render `TranscriptEntry::Compaction` (`in_progress`, `completed`, `failed`) as a clean inline divider with optional expandable summary and before/after token delta.
- **Settings & Usage integration**:
  - Persist global + optional per-provider compaction policy in `AppSettings`:
    - `autoCompactEnabled` (enables post-turn auto-compact safety net + native provider passthrough)
    - `autoCompactBudgetTokens` / `autoCompactBudgetPercent` (e.g. `200K` or `25%`, forwarded to `acpd-core` via `compactionPolicy` and provider-declared native auto-compact environment overrides)
  - Expose compact status, cumulative cache hit rate, and last-turn settled TPS/TTFT inside `SessionTokenUsageCard` (`Usage` tab) as well as quick access to compaction budget controls.

### 3. Follow-Up Scope Boundary

Markdown composer input improvements (editing inside preview mode, synced viewport/cursor follow) remain intentionally decoupled into a subsequent PR so this change stays focused on compaction, telemetry, and shell status-bar layout.

---

## Consequences

- **Extensible shell chrome**: Future status indicators (MCP health, scheduled tasks, background subagents, relay latency) plug into `TelemetryStatusBar` slots without revisiting `ComposerBar` layout.
- **Thin Flutter client**: All timing, cache disambiguation, provider env passthrough, and post-turn compaction triggering live in `polyglot-acpd` (ADR 0004); Flutter remains a pure state observer and renderer (ADR 0006).
- **Backward compatibility**: Sessions without telemetry fields render clean `--` placeholders; older Hub servers that do not expose `session.compact` gracefully fall back to sending `/compact`.

---

## v2 Review Amendments (2026-12-20)

Holistic product and layering review refined the Flutter client architecture and UX into four binding invariants:

1. **Single Authority & ADR 0003 / ADR 0006 Boundary Compliance**:
   - `acpd-core` is the sole authority for `SessionUsage` (including `effectiveCompactLimit`, `contextUsagePendingRefresh`, `liveTps`, `lastTurnTps`, and cache hit ratios). Flutter removes local `effectiveCompactLimit` recalculation and speculative mutation.
   - `session/` must not import `services/app_settings.dart` (ADR 0003). `SessionController` reads per-model compaction policies through the injected `AgentRegistry` boundary, and policy updates broadcast to **all** live registered sessions matching `(agentId, modelId)` without eagerly hydrating cold sessions.
   - Provider native auto-compact metadata (`nativeAutoCompactEnvVar`) is read dynamically from `acpd-core`'s `AgentDescriptor` rather than hardcoded in Dart `AgentProviderKind`.
   - `usage_update` deltas set `schedulePersist = true` so post-turn telemetry survives restarts, and SQLite cold restore clears transient `contextUsagePendingRefresh` alongside `compactionInProgress` and `liveTps`.
   - Remote mirrored sessions invoke Hub Protocol v1 `session.compact` and `session.update` RPCs directly; errors surface visibly instead of silently resending raw `/compact` prompts.
2. **Unified Context Readout Across All Surfaces**:
   - `TelemetryStatusBar`, Right Context Panel (`usageBadge`, `OrbitalContextRing`, `SessionTokenUsageCard`), and fallback `ComposerBar` meter share one display-model helper using `effectiveDenominator` and honoring `contextUsagePendingRefresh` (`--` while pending) with mathematically consistent tooltips.
3. **Calm, Always-Present Bottom `TelemetryStatusBar` & Safe Manual Compaction**:
   - Always reserves its 26px dock height (including empty/welcome states) to prevent layout jumps; left slot displays active workspace + Git worktree branch / remote node label; center slot stays empty at rest; right slot hosts context ring, cache hit rate, TPS, and `Compact` trigger with full `en` / `zh-Hans` localization.
   - Clicking `Compact` opens a lightweight confirmation popover with an optional focus-instructions text field; typing `/compact [instructions]` (case-insensitive, single- or multi-line) while busy queues cleanly with visible feedback instead of silently dropping the command.
4. **Centralized Auto-Compact Management (`Settings -> Usage`)**:
   - `Settings -> Usage` owns per-model compaction policy management (view, edit, and clear all saved model budgets) using a single non-destructive `Provider Native / Custom Budget` control that preserves the user's last custom threshold when toggled off.
   - Legacy orphaned global `autoCompact*` fields with no UI are removed from `AppSettings`, and bare `agentId` keys never leak across unrelated models.
   - The Right Context Panel `Usage` tab displays a compact read-only summary of the active session's compaction policy (or remote-node semantics) plus a one-click jump to `Settings -> Usage`.
   - Clicking `Compact` in the status bar during an active `Running` turn is permitted (gated only during `Connecting` and active compaction) and delegates graceful `ToolBoundaryReached` scheduling to `acpd-core`.
   - Unrelated referenced-session title collision checks are decoupled out of this compaction PR.
