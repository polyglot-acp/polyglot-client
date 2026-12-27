# ADR 0018: Open Platform API, Native Render Slots, External Event Bus, and CI Plugin Composition

- **Status:** Accepted
- **Date:** 2026-12-28
- **Repositories:** `polyglot` (`packages/polyglot_plugin_api`, `packages/polyglot_core`, `app/`), `polyglot-mobile`, `polyglot-acpd`, `polyglot-server`, paired with independent external repository **`polyglot-sdk`**
- **Related:** [ADR 0003](./0003-layering-and-state.md), [ADR 0005](./0005-polyglot-server-and-rust-acpd.md), [ADR 0006](./0006-flutter-thin-ui-and-pluggable-rust-cores.md), [ADR 0008](./0008-configurable-lifecycle-event-hooks.md), [ADR 0010](./0010-dart-client-governance-and-ui-decomposition.md), [ADR 0012](./0012-polyglot-mobile-ux-and-governance.md), [ADR 0014](./0014-sky-islands-spatial-design-system.md), [ADR 0016](./0016-unified-knowledge-substrate-taxonomy-and-context-radar.md)

---

## Context

Polyglot has evolved into a four-repository cross-device runtime (`polyglot-acpd`, `polyglot-server`, `polyglot`, `polyglot-mobile`). Real-world engineering workflows—such as structured upfront change review (`tofu plan`), interactive code-review ("CR Swiss-Army Knife") diff auditing powered by `seek-truth`, and deterministic worktree-based DAG multi-agent orchestration—expose three structural tensions if developed inside the core host repositories:

1. **Core repository blast radius & coupling:** Embedding opinionated software-engineering tooling directly into `polyglot` (Desktop) and `polyglot-mobile` forces dual-client lockstep releases for every workflow iteration, bloats host UI codebases against the `<= 1,000 LOC` modular ratchet ([ADR 0010](./0010-dart-client-governance-and-ui-decomposition.md), [ADR 0012](./0012-polyglot-mobile-ux-and-governance.md)), and mixes neutral runtime concerns with domain-specific developer workflows.
2. **Flutter AOT physics vs. native 120 Hz UI freedom:** Release Android (`libapp.so`) and Desktop (`.dll` / `.app`) builds compile Dart Ahead-of-Time (AOT). Flutter cannot dynamically `eval` arbitrary external `.dart` widgets at runtime without fragile interpreters. Conversely, forcing high-frequency transcript cards into WebViews incurs unacceptable memory and scroll jank on mobile (`360×792dp`).
3. **Missing open-platform runtime primitives:** Today, external MCP servers and CLI tools can *imperatively* dispatch commands (`polyglot_create_session`, `polyglot_send_to_session`), but cannot *reactively* subscribe to lifecycle events (`orchestration.child_completed`, `turn_finished`), pause a hook for structured human approval via a custom card, or attach opaque correlation metadata to sessions without polluting host code.

To solve these cleanly, Polyglot must formalize a **Kernel vs. Userland boundary**: the core repositories remain a neutral, zero-awareness runtime kernel, while **`polyglot-sdk`** becomes the first completely decoupled external repository built strictly against Polyglot's open APIs and composed into native binaries at CI build time.

---

## Decision

Establish a **Zero-Awareness Open Platform Architecture** consisting of four core kernel primitives plus one **CI Composition Factory** (`xcaddy` / `generated_plugin_registrant` pattern).

### 1. Kernel vs. Userland Ownership Boundary

| Layer / Repository | Responsibility | Hard Non-Responsibilities |
| :--- | :--- | :--- |
| **`packages/polyglot_plugin_api`** (new pure-Flutter/Dart contract package inside `polyglot`) | SemVer-versioned traits for `PolyglotUiPlugin`, `RenderSlot`, `PluginCardEnvelope`, `PluginActionCallback`, and `PluginHostContext` (theme tokens, viewport class, read-only session metadata). | Zero imports of `polyglot/app`, `polyglot-mobile`, `acpd`, or any concrete plugin (`polyglot-sdk`). |
| **`polyglot` (Desktop) & `polyglot-mobile`** (Host Kernels) | Mount `RenderSlotRegistry`, render registered native Flutter widgets into defined slots with crash/overflow isolation, fall back to a minimal generic declarative card when no native plugin matches `cardType`, expose Local Event Stream & Hook `pause_with_card` bridge. | **Zero awareness of `polyglot-sdk`:** zero `pubspec.yaml` dependencies, zero `import` statements, zero hardcoded `psdk.*` types, and zero plugin commits in host Git history. |
| **`polyglot-acpd` & `polyglot-server`** (Compute & Relay Kernel) | Propagate symmetric `orchestration.child_completed` events and opaque pass-through `metadata` maps across nodes without mutating Single-Writer fields; enforce `#[deny(missing_docs)]` concise SVO field contracts on wire structs. | Zero plugin-specific business logic or custom workflow schemas. |
| **`polyglot-sdk`** (Independent External Repository) | Headless CLI + MCP server + `seek-truth` CR Swiss-Army Knife + Declarative Worktree DAG Orchestrator + optional native Flutter UI package (`polyglot_sdk_ui`) implementing `PolyglotUiPlugin`. | Never patches host source trees; communicates solely through `polyglot_plugin_api`, MCP, Hooks, and the Local Event Stream. |

---

### 2. Native Render Slots & `(data, onAction)` Contract (`polyglot_plugin_api`)

Host apps provide **exact rendering positions (Slots)** and **typed data/action plumbing**—nothing more:

```dart
enum PolyglotRenderSlot {
  /// Compact inline card rendered inside the chat timeline (must fit 360dp width).
  transcriptCard,

  /// Interactive approval or review drawer anchored above the composer.
  composerDrawer,

  /// Full-height workbench pane (desktop sidecar / mobile modal sheet) for rich views.
  workspacePane,
}

typedef PluginActionDispatcher = Future<void> Function(PluginActionEvent event);

abstract interface class PolyglotUiPlugin {
  /// Reverse-DNS plugin identifier (e.g., `dev.polyglot.sdk`).
  String get pluginId;

  /// SemVer range of `polyglot_plugin_api` required by this plugin.
  String get apiConstraint;

  /// Returns true when this plugin renders [envelope.cardType] in [slot].
  bool supports(PolyglotRenderSlot slot, PluginCardEnvelope envelope);

  /// Builds a native Flutter widget for [envelope] inside host-provided [slot].
  Widget build(
    BuildContext context, {
    required PolyglotRenderSlot slot,
    required PluginCardEnvelope envelope,
    required PluginActionDispatcher onAction,
  });
}
```

#### Slot Isolation & Graceful Fallback Invariants
- **Error & Layout Containment:** Every host slot wraps plugin output in an `ErrorWidget` boundary and bounded width constraints (tested at `360×792dp` on mobile) so a buggy plugin widget can never crash the host timeline or break 120 Hz scroll stability.
- **Zero-Plugin Fallback:** If an external MCP tool emits a `PluginCardEnvelope` (`cardType`, `title`, `summaryLines`, `actions`, `payload`) on a stock build where the matching native Flutter plugin is not compiled in, the host renders a clean, minimal generic card displaying `title`, `summaryLines`, and action buttons—guaranteeing basic operability even without CI plugin composition.
- **Data-Only Wire Flow:** Plugins emit `PluginCardEnvelope` JSON via MCP tool results or `ADR 0008` hook responses; user clicks invoke `onAction(PluginActionEvent)` which the host routes back to the originating MCP server / hook callback endpoint.

---

### 3. Build-Time CI Composition Factory (`xcaddy` Pattern)

To deliver **100% native AOT Flutter performance** while preserving **100% source-level zero awareness** in `polyglot` and `polyglot-mobile`:

```mermaid
flowchart LR
    Core["polyglot / polyglot-mobile<br/>(Zero plugin deps in Git)"] --> CI["CI Composition Workflow<br/>(plugins.yaml manifest)"]
    SDK["polyglot-sdk<br/>(polyglot_sdk_ui + CLI/MCP)"] -->|"pinned Git SHA / tag<br/>(repository_dispatch)"| CI
    CI -->|"1. Inject transient pubspec_overrides<br/>2. Generate generated_polyglot_plugins.dart<br/>3. Verify SemVer + flutter analyze/test"| Build["Native AOT Artifact<br/>(Signed ARM64 APK / Windows Installer)"]
```

1. **Declarative Plugin Manifest via Actions Input / Repository Variable:** Passed into `polyglot` / `polyglot-mobile` GitHub Actions workflows via a repository variable (e.g., `POLYGLOT_PLUGIN_MANIFEST`) or `workflow_dispatch` input (YAML/JSON list of `{ pluginId, gitUrl, ref, packagePath }`)—requiring zero extra distribution repositories and keeping core Git history 100% free of plugin references.
2. **Generated Registrant Hook:** Core host apps call one no-op-by-default entry point: `registerComposedPolyglotPlugins(slotRegistry)`. Stock builds compile an empty stub; CI composition overwrites only that generated registrant file in the ephemeral build workspace before `flutter build apk` / `flutter build windows`.
3. **Independent Release Velocity:** Pushing a tagged release in `polyglot-sdk` fires a `repository_dispatch` event to the composition workflow, producing a fresh native APK/Desktop build automatically—leaving **zero plugin commits** in `polyglot` or `polyglot-mobile`.
4. **SemVer Compatibility Gate:** CI fails fast with a clear version mismatch error if a plugin's `apiConstraint` is incompatible with the host's `polyglot_plugin_api` major/minor version.

---

### 4. External Event Stream, Opaque Metadata & Hook `pause_with_card`

To support autonomous event-driven DAG orchestration and interactive CR gates in `polyglot-sdk` with **zero polling**:

1. **Local Event Stream (WS / SSE + Webhook):** Host local API (`polyglot_local_api_server` on Desktop; `pda_mcp_server` on Mobile) exposes an authenticated read-only event stream emitting canonical lifecycle envelopes:
   - `orchestration.child_completed` (symmetric cross-node completion notice)
   - `session.turn_completed` / `session.turn_failed`
   - `plugin.action_invoked` (user button click or gesture inside a rendered plugin card)
2. **Opaque Pass-Through Session Metadata:** `session.create` and `orchestration.send_to_session` accept an optional bounded `metadata: Map<String, String>` (e.g., `dagRunId`, `nodeId`, `worktreeBranch`, max 16 keys / 2 KB). Host persistence owns and preserves `metadata` across cold hydrates; `acpd-core` echoes it verbatim in `orchestration.child_completed` without interpreting its keys.
3. **ADR 0008 Hook Extension (`pause_with_card`):** Blocking protocol hooks (`before_prompt`, `on_permission_request`, or custom tool pre-hooks) may return:
   - `action: "pause_with_card"` accompanied by a `PluginCardEnvelope` (e.g., a 6-line `tofu plan` card rendered in `composerDrawer`).
   - The host pauses dispatch, renders the card in the target slot, and resumes/cancels strictly upon receiving the user's `PluginActionEvent` (`approve` / `revise` / `reject`).

---

### 5. Permanent Open-Platform Governance Invariants

Every API exposed across the kernel boundary MUST obey four hard engineering guardrails:

1. **Single-Writer Field Ownership:** Every persisted or projected field has one unambiguous writer per lifecycle phase (cold/user metadata flows strictly `Persistence -> Engine`; live execution deltas flow strictly `Engine -> Persistence`). No control-plane update or inventory echo may overwrite business activity timestamps.
2. **No Manual Enumeration by Default:** Host registries, slot dispatchers, and CI tests must rely on structural invariants, positive trigger sources, or compiler checks—never hand-maintained lists of plugin names, field keys, or event denylists.
3. **Mandatory Brief SVO Wire Documentation:** Every non-obvious public wire field in `polyglot-acpd` (`#[deny(missing_docs)]`) and `polyglot_plugin_api` must carry a concise Subject-Verb-Object doc comment stating who writes it, when it mutates, and who treats it as read-only.
4. **Compact Upfront `tofu plan`:** Changes touching `polyglot_plugin_api`, wire contracts, persistence ownership, or CI composition workflows require a concise upfront change plan (`<= 10` lines, single-screen mobile legible) before apply.

---

## Reference Consumer Mapping: `polyglot-sdk` (3-Stage Rollout)

`polyglot-sdk` validates this architecture across three progressive, independently valuable stages:

1. **Stage 1 — `tofu plan` Approval Card & `polyglot_plugin_api` Spine:**
   - Land `packages/polyglot_plugin_api` + `RenderSlotRegistry` + fallback generic card in `polyglot` & `polyglot-mobile` + CI composition workflow.
   - Launch `polyglot-sdk` with headless `psdk plan` MCP/CLI + native `polyglot_sdk_ui` compact 6-line `tofu plan` card (`composerDrawer` / `transcriptCard`).
2. **Stage 2 — `seek-truth` CR Swiss-Army Knife:**
   - Integrate `seek-truth guard check` and `review pack` into `polyglot-sdk`, rendering structured invariant-grouped Diff & Scar Audit cards in `workspacePane` with one-tap approve/reject callbacks.
3. **Stage 3 — Event-Driven Worktree DAG Orchestrator:**
   - Subscribe `polyglot-sdk` to the Host Local Event Stream (`orchestration.child_completed` + opaque `metadata`), statically verify disjoint Git worktree write-sets, dispatch waves via atomic `polyglot_create_session(initialPrompt)`, and auto-advance or pause on CI gates with zero polling timers.

---

## Alternatives Considered

1. **Direct dependency inside `polyglot` / `polyglot-mobile`:** Rejected. Couples release cycles, pollutes host repos with domain-specific developer tooling, and breaks open-platform neutrality.
2. **Runtime Dart scripting (`dart_eval` / custom bytecode VM):** Rejected. Brittle across Flutter SDK upgrades, poor debugging ergonomics, incomplete Dart language/widget coverage, and high maintenance cost.
3. **WebView-only plugins (including Flutter Web bundles inside WebViews):** Rejected as the sole mechanism for timeline cards. While viable as an optional future `workspacePane` web adapter, embedding WebViews inside mobile chat lists breaks memory budgets and 120 Hz scrolling; CI composition delivers true native AOT widgets with zero runtime overhead.

---

## Risks & Mitigations

- **API Drift Breaking CI Composition:** Mitigated by strict SemVer on `polyglot_plugin_api`, automated compatibility checks in the composition workflow, and a nightly canary build against `polyglot-sdk@main`.
- **Plugin Widget Regression Crashing Host Chat:** Mitigated by mandatory slot `ErrorWidget` isolation, strict layout box constraints (`360×792dp` test harness), and graceful degradation to the built-in generic card if a plugin fails to build.
- **Unbounded Hook Pauses / Orphaned Approvals:** Mitigated by reusing ADR 0008 timeout/cancel semantics and persisting pending `pause_with_card` state cleanly across app restarts without mutating session `updatedAt`.
