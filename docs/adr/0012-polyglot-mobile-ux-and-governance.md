# ADR 0012: Polyglot Mobile UX Overhaul, Governance Ratchet, and Architectural Consolidation

- **Status:** Accepted
- **Date:** 2026-12-22
- **Repositories:** `polyglot-mobile`, `polyglot` (`packages/polyglot_core`, `packages/polyglot_ui_kit`)
- **Related:** [ADR 0003](./0003-layering-and-state.md), [ADR 0004](./0004-testing-policy.md), [ADR 0007](./0007-linear-mainline-side-branches-and-turn-graph.md), [ADR 0008](./0008-configurable-lifecycle-event-hooks.md), [ADR 0009](./0009-unified-compaction-telemetry-and-status-bar.md), [ADR 0010](./0010-dart-client-governance-and-ui-decomposition.md), [ADR 0011](./0011-polyglot-pda-android-architecture.md)

---

## Context

Following [ADR 0011](./0011-polyglot-pda-android-architecture.md), `polyglot-mobile` rapidly delivered Stage 1 remote/local coding, Stage 1.5 on-device ARM64 `acpd-ffi`, and Stage 2 Android Phone Use, reaching **32.7K LOC of Dart and 3.9K LOC of Kotlin**. On **2026-12-22**, a full-stack audit combining live Android Phone Use UI inspection (`360×792dp`, Android SDK 36) with a full Dart/Kotlin/CI code review surfaced four systemic defect clusters that now degrade daily usability, battery/frame performance, security posture, and long-term maintainability:

1. **Monolith concentration without automated guardrails:**
   - **11** files exceed 1,000 LOC and **9** files exceed 1,300 LOC, accounting for **>55% of total repository LOC**:
     - `pda_mcp_server.dart` (3,430 LOC)
     - `local_acpd_service.dart` (2,881 LOC)
     - `chat_screen.dart` (2,726 LOC)
     - `pda_controller.dart` (2,477 LOC)
     - `PolyglotPhoneUseService.kt` (2,379 LOC)
     - `phone_use_service.dart` (2,188 LOC)
     - `settings_sheet.dart` (1,881 LOC)
     - `nodes_sessions_screen.dart` (1,605 LOC)
     - `pda_session_mirror.dart` (1,442 LOC)
     - `pda_relay_host_bridge.dart` (1,330 LOC)
   - Unlike the desktop client ([ADR 0010](./0010-dart-client-governance-and-ui-decomposition.md)), `polyglot-mobile` has no automated import-boundary test, no file-size ratchet, and no manifest hygiene check.
2. **Desktop-first leakage and mobile UX friction:**
   - **Solid black display-cutout status bar:** Running with `targetSdk = 28` without `layoutInDisplayCutoutMode = shortEdges` or explicit edge-to-edge configuration leaves a permanent black letterbox band across the top camera cutout on modern Android devices.
   - **Dead touch feedback:** Inheriting desktop `NoSplash.splashFactory` from shared theme defaults strips tactile ripple feedback across mobile buttons, list rows, and chips.
   - **Composer and chat regressions:** `CodeQuickBar` stays stuck visible when the soft keyboard dismisses while the text field retains focus; a duplicate `Working` status banner truncates to ~50% width in the chat chrome; Markdown rendering omits `onTapLink` handling; and the Chat AppBar opens a redundant Session Configuration sheet duplicating inline composer controls.
   - **Accessibility gaps:** Multiple interactive controls fall below the `48dp` minimum touch-target size and screens ship with zero `Semantics` annotations.
   - **Inverted Settings Information Architecture (IA):** The modal `settings_sheet.dart` places dense low-level engine diagnostics (`acpd-ffi`, `execve`, `OOM 200`, `No-ADB`, `L0-L3`) three full screens above everyday user settings (Theme, Accent, Connection).
3. **State, performance, and protocol sync defects:**
   - **Frozen local session inventory:** `LocalAcpdService._handleRawEngineEvent` never projects live `session.snapshot` / `session.delta` updates back into `_localNode.sessions`, leaving Home and Relay session inventories frozen at `New Session · 0`.
   - **Uncoalesced full-tree rebuilds:** Every streamed token triggers an uncoalesced `notifyListeners()` on coarse root state, rebuilding both the active `ChatScreen` and the backgrounded `NodesSessionsScreen` on every chunk.
   - **Main-isolate synchronous I/O:** `LocalSessionStore` performs synchronous `fsync` on the UI isolate and widget `build()` methods invoke `File.existsSync()`.
   - **Cross-repo reducer drift:** Mobile maintains a forked delta reducer that diverges from `polyglot` on `plan_replace` vs. `plan_update` event handling.
4. **Native Android, security, and CI hygiene gaps:**
   - **Workspace symlink escape:** `PdaRelayHostBridge._resolveSafeWorkspacePath` checks lexical paths without canonical symlink resolution, permitting symlink traversal outside the workspace boundary.
   - **Plaintext secrets:** Relay auth tokens and provider API keys are persisted in plaintext preferences instead of Android Keystore-backed encrypted storage.
   - **Loopback MCP hardening gaps:** `PdaMcpServer` lacks `Host` / `Origin` header validation and HTTP request body-size caps.
   - **Android 15+ Foreground Service compliance:** `LocalKeepAliveService` does not override `onTimeout()`, risking crash/ANR termination when Android 15+ FGS time budgets expire.
   - **Native Phone Use stability and memory leaks:** `PolyglotPhoneUseService.kt` encodes screenshots on the main thread, `MainActivity` retains a static listener leak, and screenshot capture reuses a 6-slot non-atomic ring that can overwrite active captures mid-read.
   - **Unpinned CI & stale agent docs:** `.github/workflows/build-apk.yml` clones `polyglot-acpd` `main` unpinned (non-reproducible builds), and `polyglot-mobile/AGENTS.md` still describes an obsolete Termux-only local engine that contradicts the live ARM64 `acpd-ffi` runtime.

---

## Decision

Consolidate `polyglot-mobile` around four binding architectural decisions: extend [ADR 0010](./0010-dart-client-governance-and-ui-decomposition.md)'s shrink-only governance ratchet to mobile, formally amend [ADR 0011](./0011-polyglot-pda-android-architecture.md) for the live ARM64 `acpd-ffi` + `targetSdk = 28` edge-to-edge contract, establish mobile-native user-first UX/IA standards, and enforce cross-repo protocol consolidation alongside Android security/native baselines.

### 1. Extend ADR 0010 Governance to `polyglot-mobile` (Shrink-Only Ratchet)

Retain plain Flutter `ChangeNotifier` / `ValueNotifier` + `ListenableBuilder` ([ADR 0003](./0003-layering-and-state.md)) with strict two-tier state separation and automated guardrails:

| Tier | Home Layer | Responsibility & Lifecycle | Must NOT Own |
| :--- | :--- | :--- | :--- |
| **Domain / Client-BFF State** | `lib/state/`, `lib/services/`, `packages/polyglot_core` | Headless session mirrors, local `acpd-ffi` engine bridge, relay transport, Phone Use orchestration, MCP server, persistence. Exposes granular `ValueListenable` / slice notifiers per concern (node inventory, active transcript, streaming delta, connection health). | Flutter widget imports (`widgets.dart`, `material.dart`, `cupertino.dart`), `BuildContext`, `FocusNode`, `ScrollController`, `TextEditingController` |
| **UI-Local Interaction Coordinators** | `lib/ui/features/<feature>/` | Scoped view-model and input mechanics (`ComposerQuickBarCoordinator`, `TranscriptScrollCoordinator`, `HomeSearchCoordinator`). Unit-testable in isolation. | Direct filesystem/SQLite I/O, raw ACP/Hub wire parsing, giant monolithic `Widget build(...)` trees |

- **Granular listening & frame coalescing:** Split coarse root notifications into per-slice listenables so background routes (`NodesSessionsScreen`) never rebuild on active transcript chunks, and coalesce high-frequency streaming deltas into a **16–32 ms** frame window matching desktop M4-H budgets. Eliminate synchronous `fsync` and `File.existsSync()` from UI-isolate hot paths.
- **File-size governance:** Target **`< 800` LOC** (soft review ceiling **`1,000` LOC**) for all new and decomposed Dart/Kotlin modules. Track all legacy files `>= 1,000` LOC under shrink-only ceilings that may only ratchet downward.
- **Automated `test/architecture_boundary_test.dart`:** Mirror `polyglot`'s automated guardrail test in `polyglot-mobile`:
  - Zero Flutter widget/Material/Cupertino imports in `lib/state/` (and headless domain layers).
  - Explicit allowlist for `package:flutter/services.dart` restricted solely to platform-channel adapter files.
  - Shrink-only line ceilings for every legacy monolith (failing CI both when a ceiling is exceeded and when a cleared file is not removed from the allowlist).
  - Automated `AndroidManifest.xml` cleartext guard banning global `android:usesCleartextTraffic="true"` outside explicitly scoped loopback/debug network security configs.
- **Strict refactor hygiene:** Keep behavioral/UX/bugfix PRs strictly separated from mechanical file-decomposition PRs so diffs stay reviewable and existing contract tests serve as an unambiguous regression shield.

### 2. Amend ADR 0011 Stage 1.5 On-Device Engine & Android Edge-to-Edge Contract

- **Formalize the live ARM64 `acpd-ffi` runtime profile:** This ADR amends [ADR 0011](./0011-polyglot-pda-android-architecture.md) Stage 1.5. The approved on-device local coding architecture is the embedded Android ARM64 native shared library **`libacpd_ffi.so`** loaded through `package:acp`'s `AcpdFfiRuntime` under a **`targetSdk = 28` sideload runtime profile** (required to permit on-device child-process `execve` of local CLI toolchains without Google Play Store W^X restriction). This formally supersedes the earlier Termux-only Stage 1.5 loopback sketch. Update `polyglot-mobile/AGENTS.md` to match the live runtime and remove all contradictory documentation.
- **Mandatory edge-to-edge contract under `targetSdk = 28`:** Because `targetSdk = 28` opts out of Android 15's automatic edge-to-edge enforcement, `polyglot-mobile` MUST explicitly opt into full display-cutout edge-to-edge rendering across all four layers:
  1. `android/app/src/main/res/values-v28/styles.xml`: declare `<item name="android:windowLayoutInDisplayCutoutMode">shortEdges</item>`.
  2. `MainActivity.kt`: invoke `WindowCompat.setDecorFitsSystemWindows(window, false)` before content rendering.
  3. Flutter bootstrap: configure `SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)` and transparent system bars.
  4. Theme layer: set luminance-matched `AppBarTheme.systemOverlayStyle` (and `AnnotatedRegion<SystemUiOverlayStyle>` on custom headers) so status-bar and navigation-bar icons remain legible in both Light and Dark themes without black cutout letterboxing.
- **Reproducible native builds:** Pin `polyglot-acpd` to an explicit Git commit SHA (never floating `main`) in `.github/workflows/build-apk.yml`, updated intentionally alongside `packages/acp` protocol bumps.

### 3. Mobile-Native UX & Information Architecture Principles

Adopt a **user-first Information Architecture** that separates daily mobile workflows from engineering diagnostics and restores native Android ergonomics:

- **Home (`NodesSessionsScreen`):**
  - Prioritize **`This Phone (Local)`** and active/recent conversation threads at the top of the visual hierarchy.
  - Use calm, neutral status dots for idle sessions (reserving high-contrast semantic dots strictly for active turns, pending approvals, or errors).
  - Support first-class **search, rename, and delete** actions directly from Home, backed by live projected session metadata (fixing `New Session · 0`).
- **Full-Screen `SettingsScreen` (replacing modal `settings_sheet.dart`):**
  - Promote Settings from an overloaded bottom sheet to a dedicated full-screen route ordered strictly by daily user relevance:
    1. **Appearance** (Theme mode, Accent color, typography/density)
    2. **Connection** (Relay server pairing, account/auth state, online nodes)
    3. **AI & Automation** (Human-readable labels for local/remote agents, Phone Use permissions, hooks, and safety toggles—no raw `execve` / `OOM 200` / `L0-L3` jargon on primary rows)
    4. **About** (App version, pinned engine build info, licenses)
    5. **Developer & Diagnostics** (Nested sub-screen housing `acpd-ffi` telemetry, `OOM` thresholds, `No-ADB` / `L0-L3` probes, raw logs, and diagnostic bundle export)
- **Chat (`ChatScreen`) & Composer ergonomics:**
  - Replace the redundant Session Configuration sheet behind the Chat AppBar menu with true **Session Actions & Info** (rename, export/copy transcript, compact, view session metadata/diffs, delete).
  - Consolidate turn-progress indicators into a single unclipped status pill/banner (removing the duplicate 50%-truncated `Working` banner).
  - Bind `CodeQuickBar` visibility to actual soft-keyboard inset (`MediaQuery.viewInsetsOf(context).bottom > 0`) plus explicit focus state so dismissing the keyboard immediately dismisses the quick bar.
  - Wire Markdown `onTapLink` to safe external/in-app URI handling.
- **Touch ergonomics & Accessibility:**
  - Override desktop `NoSplash.splashFactory` in the mobile theme wrapper with Material **`InkRipple.splashFactory`** so every tappable surface delivers immediate Android touch feedback.
  - Enforce **`>= 44–48dp`** minimum interactive hit targets (`MaterialTapTargetSize.padded` / explicit `BoxConstraints`) across toolbars, chips, and icon buttons.
  - Add descriptive `Semantics` labels, live-region hints, and button/header roles across Home, Chat, Composer, Approval/Question prompts, and Settings.

### 4. Cross-Repo Consolidation, Security & Android Native Baselines

- **Single Source of Truth in `polyglot/packages/polyglot_core`:**
  - Upstream duplicated Hub Protocol v1 models, compaction policies ([ADR 0009](./0009-unified-compaction-telemetry-and-status-bar.md)), and transcript/plan delta reducers from `polyglot-mobile` into `packages/polyglot_core`, eliminating the `plan_replace` vs. `plan_update` reducer divergence once and for all.
  - Keep `packages/polyglot_ui_kit` platform-adaptable (e.g., parameterizing splash factory and density tokens rather than hardcoding desktop `NoSplash`).
- **Workspace & Transport Security Baselines:**
  - **Canonical symlink boundary:** `PdaRelayHostBridge._resolveSafeWorkspacePath` MUST resolve canonical paths via `resolveSymbolicLinks()` (and verify ancestor canonicalization for non-existent target files) before enforcing workspace prefix containment, rejecting symlink escapes.
  - **Encrypted secret storage:** Migrate Relay auth tokens and provider API keys out of plaintext preferences into **Android Keystore**-backed encrypted storage (with one-time transparent migration and plaintext scrubbing).
  - **Loopback MCP server hardening:** `PdaMcpServer` MUST validate `Host` (`127.0.0.1` / `localhost` / `[::1]` only) and reject cross-origin browser `Origin` headers (DNS-rebinding / CSRF protection) and enforce a bounded HTTP request body-size cap returning `413 Payload Too Large`.
- **Android Native Reliability Baselines:**
  - **Android 15+ FGS lifecycle:** Implement `LocalKeepAliveService.onTimeout(startId, fgsType)` to gracefully downgrade/persist active state and call `stopSelf()` before the OS raises `RemoteServiceException`.
  - **Off-main-thread Phone Use capture & retry:** Move `PolyglotPhoneUseService.kt` screenshot encoding and UI-tree serialization off the main thread onto a dedicated background dispatcher/executor, with bounded retry on transient sparse accessibility trees (`< threshold` nodes during window transitions).
  - **Leak-free Activity bridging:** Replace `MainActivity`'s static listener reference with lifecycle-bound registration/teardown (`WeakReference` or explicit unregister in `onDestroy`).
  - **Atomic screenshot cache:** Replace the 6-slot non-atomic ring overwrite with timestamped atomic write-then-rename files (`<ts>.tmp` -> `<ts>.png`) and bounded LRU eviction so concurrent readers never observe torn or overwritten captures.

---

## Four-Wave Execution Plan

Execution is staged into four strictly scoped waves that separate urgent user-facing/CI stabilization from structural refactoring:

| Wave | Scope & Deliverables | Exit Criteria |
| :--- | :--- | :--- |
| **Wave 0: ADR 0012, Governance Ratchet & CI Pin** | Land this ADR (`docs/adr/0012-polyglot-mobile-ux-and-governance.md`); update `polyglot-mobile/AGENTS.md` to reflect ARM64 `acpd-ffi`; pin `polyglot-acpd` SHA in `build-apk.yml`; add `test/architecture_boundary_test.dart` (widget-import ban in `lib/state/`, `flutter/services.dart` allowlist, shrink-only monolith ceilings, manifest cleartext guard). | CI green with pinned `polyglot-acpd` SHA and active shrink-only ratchet baseline. |
| **Wave 1: P0 Visual, Sync & UX Stabilization** | Fix `targetSdk = 28` edge-to-edge (`values-v28/styles.xml` `shortEdges`, `WindowCompat`, `SystemUiMode.edgeToEdge`, `AppBarTheme.systemOverlayStyle`); restore `InkRipple`; fix `LocalAcpdService._handleRawEngineEvent` projection into `_localNode.sessions`; fix stuck `CodeQuickBar`, duplicate `Working` banner, and missing Markdown `onTapLink`; move sync `fsync` / `File.existsSync()` off UI isolate. | Zero black cutout bar on SDK 36; Home & Relay reflect live session titles/counts; no stuck quick-bar or UI-thread disk stalls. |
| **Wave 2: Streaming Perf & Mobile IA Redesign** | Introduce granular listenable slices + 16–32 ms delta coalescing (eliminating background `NodesSessionsScreen` rebuilds); redesign Home (`This Phone (Local)` priority, neutral idle dots, search/rename/delete); promote `SettingsScreen` with user-first IA + nested Developer & Diagnostics; repurpose Chat AppBar menu into Session Actions & Info; enforce `>= 44–48dp` targets and `Semantics`. | Smooth streaming frame times without background route rebuilds; full-screen Settings IA and Semantics verified via live Phone Use + widget tests. |
| **Wave 3: Security, Native Hardening & Mechanical Decomposition** | Enforce `resolveSymbolicLinks()` workspace checks, Android Keystore secret migration, MCP `Host`/`Origin` + body cap, Android 15 `onTimeout()`, off-main-thread PU capture + sparse-tree retry, atomic timestamped screenshot cache, and `MainActivity` leak fix. Upstream shared models/compaction/delta reducers into `packages/polyglot_core` (resolving `plan_replace` vs. `plan_update`). Execute **purely mechanical** peel-the-onion PRs decomposing the 10 legacy monoliths (`< 800–1,000` LOC targets) and ratcheting ceilings down. | Security & Android 15 contract tests green; single shared reducer in `polyglot_core`; monolith ceilings ratcheted downward with zero behavioral drift in mechanical PRs. |

---

## Consequences

### Positive
- **Immediate regression containment:** Wave 0 stops monolith growth, layer leakage, manifest regressions, and floating CI drift before any feature work lands.
- **Native-feeling mobile daily driver:** Eliminating the black cutout bar, dead `NoSplash` feedback, frozen session lists, and inverted Settings IA turns `polyglot-mobile` from a shrunk desktop diagnostic harness into a cohesive Android PDA.
- **Measurable runtime and battery wins:** Granular listenables, 16–32 ms delta coalescing, off-main-thread PU encoding, and async persistence directly cut frame drops and background wakeups.
- **Unified cross-repo contracts:** Upstreaming reducers and models to `packages/polyglot_core` guarantees protocol parity between `polyglot` desktop and `polyglot-mobile`.

### Trade-offs & Mitigations
- **Maintaining `targetSdk = 28` for sideload `execve` requires manual modern-Android compliance:** Mitigated by codifying explicit edge-to-edge (`shortEdges` + `WindowCompat`) and Android 15 FGS `onTimeout()` contracts in Wave 1 and Wave 3 rather than relying on platform defaults.
- **Cross-repo coordination for `packages/polyglot_core` upstreaming:** Updating shared packages requires pinning the new `polyglot` commit ref in `polyglot-mobile/pubspec.yaml` (mitigated during local development via gitignored `pubspec_overrides.yaml`, per [ADR 0011](./0011-polyglot-pda-android-architecture.md)).
- **Separate mechanical vs. behavioral PRs increase PR count:** Mitigated by keeping each wave focused and strictly non-overlapping so reviews remain fast and rollbacks stay surgical.

---

## Rejected Alternatives

- **Raising `targetSdk` to 35+ immediately:** Breaks Android 10+ W^X `execve` for on-device CLI toolchains invoked under the ARM64 `acpd-ffi` sideload runtime profile. Retaining `targetSdk = 28` with explicit edge-to-edge and Android 15 FGS handlers delivers modern visual/lifecycle compliance without breaking local coding.
- **Reverting Stage 1.5 back to a Termux-only loopback bridge:** Adds external app setup fragility and IPC overhead when embedded ARM64 `libacpd_ffi.so` is already live and proven on physical devices.
- **Introducing Riverpod / BLoC in `polyglot-mobile`:** Breaks state-model parity with desktop [ADR 0003](./0003-layering-and-state.md) / [ADR 0010](./0010-dart-client-governance-and-ui-decomposition.md) and adds framework churn; granular `ValueNotifier` slices plus 16–32 ms coalescing solve the rebuild problem directly.
- **Big-bang rewrite of `polyglot-mobile` or combining UX redesigns with file splits:** Maximizes regression surface and makes git history unreviewable compared to Wave 0–3's shrink-only ratchet and isolated mechanical decomposition PRs.
- **Keeping forked protocol reducers in `polyglot-mobile`:** Already caused `plan_replace` vs. `plan_update` drift; continuing to fork guarantees recurring parity bugs across future Hub Protocol revisions.
