# ADR 0010: Dart Client Architecture Governance, Automated Layer Guardrails, and UI Decomposition

- **Status:** Accepted
- **Supersession Note (2026-12-31):** The mechanical per-file LOC ratchet (`<= 1,500` LOC / `_legacyMonolithLineCeilings`) has been superseded by org-wide `polyglot_guard` structural gates (`polyglot-acp/.github` `reusable-guard.yml`: no new cross-file import cycles, no new handwritten Dart `part`/`part of`, and non-blocking structural advisories).
- **Date:** 2026-12-20
- **Repositories:** `polyglot` (`app/`, `packages/acp/`)
- **Related:** [ADR 0003](./0003-layering-and-state.md), [ADR 0004](./0004-testing-policy.md), [ADR 0006](./0006-flutter-thin-ui-and-pluggable-rust-cores.md), [docs/architecture.md](../architecture.md), `polyglot-acpd` ADR 0003 & `AGENTS.md`

---

## Context

`app/` has grown rapidly to **162 hand-written Dart files (~175.2K LOC)** excluding generated localizations, alongside 66 test files (~43.6K LOC). Static type discipline remains strong (`strict-casts`, `strict-inference`, and `strict-raw-types` enabled; only 2 `// ignore` comments and 11 `dynamic` occurrences across the codebase; only 1 legacy non-UI import of Flutter widget libraries: `infra/cef_browser_engine.dart -> package:material_ui/material_ui.dart`).

However, rapid feature delivery has accumulated three structural governance gaps that now slow iteration and increase merge-conflict and regression risk:

1. **Monolithic files concentrating unrelated concerns:**
   - **42** hand-written files exceed 1,500 LOC and **11** exceed 3,000 LOC, concentrated in the highest-churn areas of the app:
     - `app/lib/ui/features/composer/composer_bar.dart` (6,554 LOC; `_ComposerBarState` alone is 5,229 LOC / 88 methods)
     - `app/lib/session/session_controller.dart` (5,540 LOC; `SessionController` alone is ~4.7K LOC / 87 methods)
     - `app/lib/ui/features/transcript/transcript_view.dart` (5,150 LOC; 20 top-level classes in one file)
     - `app/lib/ui/shell/app_shell.dart` (4,289 LOC; `_AppShellState` alone is 3,818 LOC)
     - `app/lib/ui/features/graph/turn_graph_tab.dart` (3,467 LOC)
     - `app/lib/services/web_chip_yaml_plugin.dart` (3,427 LOC)
     - `app/lib/ui/design/atmosphere_backdrop.dart` (3,336 LOC)
     - `app/lib/ui/features/settings/settings_dialog.dart` (3,164 LOC)
     - `app/lib/session/transcript_models.dart` (3,110 LOC)
     - `app/lib/ui/shell/sidebar_panel.dart` (3,108 LOC)
     - `app/lib/services/app_settings.dart` (3,076 LOC)
2. **Unenforced layer erosion against ADR 0003:**
   - **12 upward layer imports** violate the downward-only graph (`packages/acp` / `infra` / `agents` -> `session` -> `services` -> `ui`):
     - `agents/` -> `services/` (4): `agent_adapter.dart`, `agent_detector.dart`, `agent_registry.dart` (x2)
     - `infra/` -> `session/` or `services/` (4): `desktop_window.dart`, `diagnostics_bundle.dart`, `polyglot_db.dart` (x2)
     - `session/` -> `services/` (4): `session_controller.dart` (x3), `slash_command_catalog.dart`
   - **5 direct UI -> SQLite imports** bypass `session/` and `services/` by importing `infra/polyglot_db.dart`:
     - `ui/features/palette/command_palette.dart`
     - `ui/features/settings/settings_dialog.dart`
     - `ui/features/transcript/transcript_search_bar.dart`
     - `ui/shell/app_shell.dart`
     - `ui/shell/sidebar_panel.dart`
3. **Asymmetric CI and lint guardrails:**
   - `packages/acp` runs `dart analyze --fatal-infos`, whereas `app/` runs plain `flutter analyze` without `--fatal-infos`, format checks, resource-leak lints, or any automated import-boundary test.

---

## Decision

Adopt an **incremental, ratchet-enforced governance model** for the Dart/Flutter client: stop new boundary erosion immediately with automated checks, burn down existing layer violations first, and decompose monolithic files using a consistent MVVM / Action-State structure without introducing a third-party state framework.

### 1. State Model: Two Distinct Tiers of State Machines (MVVM / Action-State)

Continue using plain Flutter `ChangeNotifier` / `ValueNotifier` + `ListenableBuilder` (ADR 0003) following unidirectional **Action -> State -> View** data flow. Explicitly separate state machines into **two tiers** so UI-ephemeral state never pollutes headless domain layers:

| Tier | Home Layer | Responsibility & Lifecycle | Examples | Must NOT Own |
| :--- | :--- | :--- | :--- | :--- |
| **Domain / Client-BFF Orchestration** | `session/` and `services/` (plus Rust `polyglot-acpd` core) | Headless, widget-independent business orchestration shared across Desktop UI, Mobile UI, Local API, MCP, and Remote Relay. Survives tab switches and view mounts. | `SessionController` (facade), `SessionBranchOrchestrator`, `SessionRustRuntimeBridge`, `SessionManager`, `HubRelayService`, `WorkspaceService` | `BuildContext`, `FocusNode`, `ScrollController`, `TextEditingController`, `OverlayEntry`, widgets |
| **UI-Local Interaction Coordinator** | `ui/features/<feature>/` | Pure-Dart (or `flutter/foundation` + `widgets` controller-only) state machine owning ephemeral view/input mechanics scoped to one mounted surface. Multiple views of the same session may hold independent instances. | `ComposerPopoverCoordinator` (`/` & `@` filter/selection), `ComposerAttachmentCoordinator` (draft upload state), `TranscriptScrollCoordinator` (auto-follow lock, overshoot clamp), `TranscriptSearchCoordinator` (in-page match cursor) | Direct SQLite queries, raw ACP protocol logic, large `Widget build(...)` trees |

### 2. UI Feature-Folder Conventions & Four-Bucket Decomposition

Every substantial UI feature under `app/lib/ui/features/<feature>/` is organized as a **Feature Folder** whose responsibilities split cleanly into four buckets:

1. **Feature Entry Shell (`<feature>_view.dart` / `<feature>_bar.dart` / `<feature>_tab.dart`)** — Target `300-600` LOC. Wires coordinators, focus/keyboard dispatch, and top-level layout composition.
2. **UI-Local Coordinators (`*_coordinator.dart` / `*_controller.dart`)** — Interaction state machines decoupled from widget tree rendering and unit-testable in isolation.
3. **Transient Sub-Flows (`*_pickers.dart` / `*_menus.dart` / `*_dialogs.dart`)** — Popup menus, overlays, and modal dialogs that accept immutable inputs and emit typed callbacks (`onSelected`, `onDismissed`).
4. **Presentational Sub-Widgets (`*_card.dart` / `*_toolbar.dart` / `*_divider.dart`)** — Focused `StatelessWidget` or tiny local-animation `StatefulWidget` leaves receiving explicit props + callbacks.

**Dart-idiomatic file and directory rules:**

- **No TypeScript-style `index.dart`:** Entry widgets retain descriptive filenames (e.g., `composer_bar.dart`, `transcript_view.dart`) so IDE symbol search and stack traces stay unambiguous. Use a named barrel file (`composer.dart` exporting the public surface) only when a feature intentionally exposes multiple public types to outside callers.
- **Shallow directory depth (max 2 levels inside a feature):** Do not mirror deep widget-tree nesting 1:1 into deep directory trees. Dart's visibility boundary is the library (file), not the folder; deep folders add fragile relative imports without adding encapsulation. Small features (`<= 8` files) stay flat inside `ui/features/<feature>/`; larger features may group into `widgets/` and `controllers/` (or `menus/`) subdirectories.
- **Prefer extracted `Widget` classes over giant `_buildXxx()` methods:** Large private `_buildXxx()` methods inside a `State` class share full private-field access (zero boundary) and widen rebuild blast radius. Extract independent widgets with explicit parameters.
- **Interface sanity heuristic:** If extracting a sub-widget or coordinator requires passing more than ~8-10 loosely related fields/callbacks, stop and reconsider the seam—introduce a cohesive immutable view-model/props object or move the state ownership into a coordinator instead of fragmenting blindly.
- **No `part` / `part of` as a final architecture:** `part` files share a single private library scope and hide coupling rather than removing it. Prefer composed classes (delegates/coordinators/widgets). `part` may be used only as a short-lived transitional scaffold if explicitly tracked for removal.

**Reference UI Feature Layout (`app/lib/ui/features/composer/`):**

```text
app/lib/ui/features/composer/
├── composer_bar.dart                        # External entry shell (~500-700 LOC)
├── composer_focus_dialog.dart
├── broadcast_config_tray.dart
├── prompt_queue_tray.dart
├── controllers/                             # UI-local state machines (pure Dart, unit-testable)
│   ├── composer_attachment_coordinator.dart
│   ├── composer_popover_coordinator.dart
│   └── markdown_text_controller.dart
└── widgets/                                 # Presentational widgets & popup pickers
    ├── composer_toolbar.dart
    ├── composer_action_button.dart
    ├── composer_pickers.dart
    ├── composer_workspace_menu.dart
    ├── composer_menu_primitives.dart
    └── composer_overlays.dart
```

External callers (`app_shell.dart`) import only `composer_bar.dart`. Small features (`<= 8` files, e.g., `approval/`, `plan/`) remain flat without artificial `controllers/` or `widgets/` subdirectories.

### 3. Domain Subfolder Grouping for BFF & Core Layers (`session/`, `services/`, `infra/`)

Keep ADR 0003's four horizontal layers intact while eliminating flat 20-35 file lists through **1-level domain/responsibility subdirectories**, continuing the precedent already set by `services/relay/`:

- **`app/lib/session/` (3 entry files + 3 semantic buckets):**

```text
app/lib/session/
├── session_controller.dart            # Thin facade owning SessionSnapshot
├── session_manager.dart               # Multi-session registry & lifecycle
├── session_ports.dart                 # Narrow inverted-dependency ports
├── models/                            # Pure immutable data models & domain events
│   ├── transcript_models.dart
│   ├── user_question.dart
│   ├── goal_format.dart
│   └── agent_state_event.dart
├── runtime/                           # Stateful orchestration & side-effect bridges
│   ├── session_rust_bridge.dart       # acpd-ffi hydration, delta apply, MCP collection
│   ├── remote_session_delegate.dart   # Hub remote mirror sync delegate
│   ├── session_branch_orchestrator.dart
│   └── session_mainline_reset.dart
└── projection/                        # Pure mappers, layout, export, and catalogs
    ├── hub_session_mapper.dart
    ├── turn_graph_layout.dart
    ├── slash_command_catalog.dart
    └── transcript_exporter.dart
```

- **`app/lib/services/` & `app/lib/infra/` (incremental "move-on-touch" subdomain grouping):**
  - Target `services/` subdomains: `acpd/`, `relay/` (existing), `web_chips/`, `workspace/`, `pet/`, alongside small top-level singletons (`app_settings.dart`, `skills_registry.dart`, `command_registry.dart`, `local_api_service.dart`, `shell_assistant_service.dart`, `built_in_browser_service.dart`, `computer_use_service.dart`).
  - Target `infra/` subdomains: `storage/`, `browser/`, `computer_use/`, `mcp/`, `hub/`, `quick_prompt/`, `desktop/`.
  - **Anti-conflict rollout rule:** Do NOT execute a single big-bang rename across all 55+ files in `services/` and `infra/` while multiple feature worktrees are active. Land `session/{models,runtime,projection}/` when decomposing `session_controller.dart`, and migrate individual `services/` / `infra/` subdomains opportunistically in isolated PRs when touching or splitting that subdomain (e.g., `web_chips/`).

### 4. Documentation & Engineering Charter Alignment (Relaxed `polyglot-acpd` Standard)

Align `polyglot`'s documentation and engineering charter with `polyglot-acpd/AGENTS.md` so the organization shares one coherent mental model, while **deliberately relaxing UI-layer ceremony** where rapid visual iteration makes strict Rust-SDK rules counterproductive:

| `polyglot-acpd` Standard | `polyglot` Dart Client Rule | Rationale |
| :--- | :--- | :--- |
| **Two-Tier Directory `README.md`** | **Strict on Core/BFF + Major Feature Roots; Exempt on Leaf UI Folders:**<br>- Layer roots (`packages/acp/`, `infra/`, `agents/`, `session/`, `services/`, `ui/`) maintain a concise **Boundary & Admission Gate `README.md`** (scope, explicit must-not rules, upstream callers / downstream callees — never an exhaustive feature list).<br>- Core/BFF subdirectories (`session/models/`, `session/runtime/`, `services/relay/`, etc.) and major multi-file UI feature roots (`ui/features/composer/`, `transcript/`, `graph/`, `review/`) maintain a short **file responsibility index** kept in sync when files change.<br>- Leaf UI subdirectories (`widgets/`, `controllers/`) and small UI features (`<= 8` files) are **exempt** from mandatory READMEs. | Preserves 2-second architectural scannability and prevents scope creep in BFF/core layers without creating stale README churn across fast-moving Flutter widgets. |
| **Entity Provenance & Field Doc Comments** | **Required on Domain/Protocol/State Entities; Lightweight on UI Widgets:**<br>- Require `///` provenance (Origin ADR/requirement + Purpose/invariant) and non-obvious field docs on `packages/acp` DTOs, `session/models/*`, `session_ports.dart`, `infra/hub/*`, `services/relay/*`, `AppSettings` keys, and UI `*_coordinator.dart` state models.<br>- Pure presentational UI widgets (`*Card`, `*Toolbar`, `*Button`, `*Dialog`) only need a brief class summary when non-obvious; skip per-field docs on self-explanatory visual props (`padding`, `color`, `onTap`). | Protects long-lived data/protocol contracts while keeping widget authoring ergonomic. |
| **Upstream / Downstream Callers-Callees** | **Layer `README.md` & Cross-Layer Ports Only:**<br>- Record Callers/Callees in layer `README.md` files and major cross-layer ports (`session_ports.dart`, `AcpdEngineBridge`, `HubRelayService`). Never annotate individual widgets or internal helpers. | Avoids comment rot and pairs cleanly with automated import-boundary tests. |
| **No Magic Constants / Centralized Config** | **Strict on Runtime/Protocol/IO; Relaxed on Visual Styling:**<br>- Timeouts, retry/backoff budgets, debounce/coalescing windows, pagination page sizes, upload chunk sizes, and cache bounds in `infra/`, `session/`, and `services/` MUST be named constants or live in centralized config/policy classes with rationale.<br>- UI visual tokens (colors, typography, radii, elevation, spacing scales) belong in `ui/design/`; local one-off layout tweaks (`SizedBox(width: 8)`, micro-transition durations) do NOT require externalized config structs. | Eliminates hidden timing/protocol magic numbers without turning Flutter layout work into config boilerplate. |
| **Deterministic Testing (No Flaky Sleeps)** | **100% Strict (matches ADR 0004):**<br>- Ban wall-clock `Future.delayed` timing races in tests; use `FakeAsync`, `WidgetTester.pump(duration)`, or deterministic streams/controllers. Focus tests on Hub Protocol v1 golden conformance, `architecture_boundary_test.dart`, pure Coordinator/Orchestrator state invariants, and concrete bug regressions. | Eliminates CI flakiness and keeps test suites fast and refactor-friendly. |

### 5. Automated Governance Guardrails (Shrink-Only Ratchet)

Rather than blocking all feature work until legacy debt reaches zero, enforce immediate **ratchet baselines** in tests and CI:

1. **Automated Architecture Boundary Test (`app/test/architecture_boundary_test.dart`):**
   - Statically parses `import` directives across `app/lib/` (excluding `l10n/generated/`).
   - Enforces:
     - ADR 0003 strict downward-only layer graph (`infra` / `agents` -> `session` -> `services` -> `ui`).
     - Zero `infra` / `agents` / `session` / `services` imports of `package:flutter/widgets.dart`, `material.dart`, `cupertino.dart`, `package:material_ui/*`, or `package:cupertino_ui/*` (with 1 legacy shrink-only entry for `infra/cef_browser_engine.dart`).
     - Zero `ui/` direct imports of `polyglot_db.dart` (`session/polyglot_db.dart`).
   - Seeds an explicit, sorted **shrink-only baseline allowlist** with the current 12 upward violations and 5 UI -> DB imports. CI fails immediately on any new violation, and also fails if a baseline entry has been fixed without removing it from the allowlist (forcing the ratchet strictly downward).
2. **File-Size Governance Policy:**
   - **Target ceiling for new files and newly decomposed modules:** `< 800` LOC (soft review threshold `1,000` LOC).
   - **Existing monoliths (`>= 1,500` LOC):** tracked with a shrink-only LOC ceiling (small margin only if justified) so giant files are peeled down rather than continuing to grow.
3. **Tighter Static Analysis & CI Hygiene:**
   - Upgrade `app/` CI step in `.github/workflows/ci.yml` from `flutter analyze` to `flutter analyze --fatal-infos` (matching `packages/acp`).
   - Incrementally enable high-signal hygiene and leak-prevention lints in `app/analysis_options.yaml` (`cancel_subscriptions`, `close_sinks`, `discarded_futures`, `directives_ordering`, `avoid_print`).
   - Add `dart format --output=none --set-exit-if-changed` verification once an isolated formatting baseline commit is landed (never mixed into functional PRs).

### 6. Phased Execution Plan

#### Phase 0: Guardrails, Charter & Ratchet Baselines (Completed — PR #18)
- Land `app/test/architecture_boundary_test.dart` with the 12 + 5 shrink-only baseline.
- Enable `flutter analyze --fatal-infos` and leak-prevention lints in `app/analysis_options.yaml` + `.github/workflows/ci.yml`.
- Add top-level layer boundary `README.md` files (`infra/`, `agents/`, `session/`, `services/`, `ui/`) and align `AGENTS.md`, `docs/architecture.md`, and `CONTRIBUTING.md` with the relaxed `polyglot-acpd` charter.

#### Phase 1: Zero Out Layer Violations (Completed — PR #18)
- **Relocate mislayered foundational/persistence modules & decouple `infra/`:**
  - Move `acpd_ffi_service.dart` from `services/` down to `infra/` (pure native FFI bootstrap depending only on `packages/acp` and `infra/log_buffer.dart`).
  - Move `polyglot_db.dart` from `infra/` into `session/` so SQLite persistence can directly serialize `session/` and `agents/` domain entities without maintaining duplicate 2,400-LOC storage-row DTO layers; extract shared read-model DTOs (`PolyglotStorageStats`, `TranscriptSearchHit`) into `infra/storage_models.dart` and expose `AgentCatalogStore` in `agents/agent_ports.dart`.
  - Decouple `diagnostics_bundle.dart` and `desktop_window.dart` via injected data/callbacks from `services/` / `app.dart`.
- **Decouple `agents/` from `services/`:** Invert `acpd_engine_bridge`, `acpd_ffi_service`, and `app_settings` dependencies via narrow abstract interfaces (`agent_ports.dart`) or constructor parameters passed from `services/`.
- **Decouple `session/` from `services/`:** Invert `acpd_engine_bridge`, `shell_assistant_service`, and `skills_registry` via narrow delegate/port interfaces (`session_ports.dart`) and pure `skill_models.dart` defined in `session/`, implemented/wired in `services/` + `app.dart`.
- **Remove 5 UI -> `polyglot_db.dart` imports:** Route transcript search, palette queries, sidebar metadata, and settings DB utilities through `SessionManager` / `services/` and `infra/storage_models.dart`.
- Delete every cleared entry from the boundary test allowlist until the baseline reaches **0**.

#### Phase 2: Peel-the-Onion Decomposition of Core Monoliths (Completed — PRs #19–#22)
Follow strict refactoring hygiene: **every decomposition PR is purely mechanical (zero intentional behavior changes)** so existing unit/widget tests act as a regression shield, and proceed from outer leaves inward (independent sub-widgets -> menus/pickers -> pure presentation -> coordinators):

1. **Pilot — `ui/features/transcript/transcript_view.dart` (5,168 -> 1,399 LOC, PR #19):**
   - Step 1 (outer peel): Move the 10 already-independent bottom-of-file widgets (~2,370 LOC) into focused files (`user_prompt_card.dart`, `error_banner.dart`, `local_shell_card.dart`, `compaction_divider.dart`, `transcript_entry_primitives.dart`).
   - Step 2: Extract `merged_branch_group_card.dart` and `assistant_message_card.dart`.
   - Step 3: Extract `TranscriptScrollCoordinator` and `TranscriptSearchCoordinator`.
2. **Domain Hub — `session/session_controller.dart` (5,715 -> 1,384 LOC, PR #20):**
   - Step 1: Move `SessionManager` and `RemoteSessionDelegate` to their own files.
   - Step 2: Compose `SessionController` (thin facade holding `SessionSnapshot`) over domain delegates: `SessionBranchOrchestrator` (ADR 0007 side-branch ops), `SessionRustRuntimeBridge` (hydration/event reduction/MCP collection), `SessionMainlineResetHelper`, and persistence/pagination coordinator.
3. **Authoring Surface — `ui/features/composer/composer_bar.dart` (6,595 -> 1,486 LOC, PR #21):**
   - Step 1: Extract trailing widgets (`_SearchableWorkspaceMenuBody`, `_GhostInlineTrigger`, menu primitives).
   - Step 2: Extract `composer_pickers.dart` (`_showModelMenu`, `_showModeMenu`, `_showAttachMenu`, `_showThoughtLevelMenu`).
   - Step 3: Extract `ComposerAttachmentCoordinator`, `ComposerPopoverCoordinator`, and presentational toolbar/action-button widgets.
4. **Root Shell — `ui/shell/app_shell.dart` (4,374 -> 1,450 LOC, PR #22):**
   - Extract shell layout/resize chrome, Quick-Prompt coordination, global shortcut bindings, session/preview actions, and feature-pane builders into dedicated coordinators/widgets.

#### Phase 3: Touch-Driven Long-Tail Retirement (Ongoing — Boy Scout Rule)
- Do **not** launch speculative sweeps of unrelated files in `_legacyMonolithLineCeilings`; the CI ratchet guarantees they cannot grow past their ceilings.
- Whenever a feature or bugfix substantially touches a secondary large file (`turn_graph_tab.dart`, `settings_dialog.dart`, `sidebar_panel.dart`, `app_settings.dart`, `web_chip_yaml_plugin.dart`, etc.) or approaches its ceiling, decompose it below `1,500` LOC along natural boundaries (keeping `README.md` indexes accurate) and remove it from `_legacyMonolithLineCeilings` in the same PR.
- Keep heavy preview/diff/search viewports (`code_diff_preview_plugin.dart`, `diff_view.dart`) behind clean abstract interfaces so future Rust FFI engine plugins (ADR 0006) drop in cleanly.

---

## Consequences

### Positive
- **Immediate stop-the-bleeding:** New upward imports, UI -> DB shortcuts, and lint regressions are blocked automatically in CI from Phase 0 onward.
- **Testable interaction logic:** Moving popover, upload, scroll, and search state machines out of giant `State` classes enables fast headless Dart unit tests without heavy widget harnesses.
- **Reduced merge conflicts and cognitive load:** High-churn features break into 200-600 LOC cohesive units with explicit interfaces.
- **Clean multi-platform / BFF reuse:** Domain orchestration stays strictly headless in `session/` + `services/`, ready for Mobile, Local API, and Remote Relay consumers.

### Trade-offs & Mitigations
- **More files to navigate inside feature folders:** Mitigated by keeping feature directories shallow (`<= 2` levels) and banning ambiguous `index.dart` names.
- **Short-term boilerplate when inverting the 12 upward imports:** Mitigated by introducing only minimal narrow port interfaces where genuinely needed (no speculative abstraction layers).

---

## Rejected Alternatives

- **Adopting a third-party state-management framework (Riverpod / BLoC / GetX):** Violates ADR 0003's plain-Flutter decision and introduces high migration churn without solving file-level monoliths.
- **Moving UI-ephemeral state machines into `session/` or `services/`:** Contaminates headless domain/BFF layers with `ScrollController` / `FocusNode` / `Overlay` lifecycle concerns and breaks independent state across simultaneous views (e.g., Main Window vs. QuickPrompt vs. Mobile).
- **TypeScript-style `index.dart` barrels and deep widget-mirror directory trees:** Degrades IDE file search, stack trace readability, and relative import ergonomics in Dart without providing folder-level encapsulation.
- **Using `part` / `part of` as the primary splitting mechanism:** Only splits files physically while preserving shared private-field coupling.
- **Stop-the-world rewrite:** High regression risk compared to shrink-only ratchets and isolated mechanical refactor PRs.
