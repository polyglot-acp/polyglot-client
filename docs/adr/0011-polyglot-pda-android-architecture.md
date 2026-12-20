# ADR 0011: Polyglot PDA — Android-First Mobile Architecture, Shared Packages, Phone Use, and Daily Context Integration

- **Status:** Accepted
- **Date:** 2026-12-20
- **Repositories:** `polyglot` (`packages/`), `polyglot-mobile` (new repository), `polyglot-server`, `polyglot-acpd`
- **Related:** [ADR 0003](./0003-layering-and-state.md), [ADR 0005](./0005-polyglot-server-and-rust-acpd.md), [ADR 0008](./0008-configurable-lifecycle-event-hooks.md), [ADR 0009](./0009-unified-compaction-telemetry-and-status-bar.md), [ADR 0010](./0010-dart-client-governance-and-ui-decomposition.md), [docs/ROADMAP.md](../ROADMAP.md)

---

## Context

With desktop client governance ([ADR 0010](./0010-dart-client-governance-and-ui-decomposition.md)), unified compaction ([ADR 0009](./0009-unified-compaction-telemetry-and-status-bar.md)), configurable lifecycle hooks ([ADR 0008](./0008-configurable-lifecycle-event-hooks.md)), and the `polyglot-server` + Rust `polyglot-acpd` control plane ([ADR 0005](./0005-polyglot-server-and-rust-acpd.md)) now landed on `main`, the next major frontier is a true **Polyglot PDA**—starting with **Android** (flagship developer-friendly hardware such as Snapdragon 8 Elite / large-RAM devices).

Attempting to compile the existing desktop Flutter app (`app/`) directly for Android fails for structural reasons:

1. **Desktop-only native plugin coupling:** `app/pubspec.yaml` directly depends on `window_manager`, `nativeapi` (tray, global hotkeys, OS drag-and-drop), `desktop_webview_window`, `webview_cef` (270 MB Chromium Embedded Framework binary), and local desktop Rust `acpd_ffi.dll` / `.dylib`.
2. **Heterogeneous native toolchain & release cadence:** Adding Android Kotlin native layers (`AccessibilityService`, `MediaProjection`, `Shizuku`, `NotificationListenerService`, `ForegroundService`, `AppWidget`, Gradle, APK signing) directly into `polyglot-client` would turn the desktop repository into a bloated multi-platform monolith with entangled CI and release tags.
3. **Different interaction ergonomics & OS capabilities:** A desktop client is a keyboard-driven, three-pane IDE companion; a mobile PDA is a thumb-ergonomic, always-present companion capable of both remote/local coding workflows, native **Phone Use** automation, and privacy-respecting daily-life OS integration.

---

## Decision

Adopt an **independent `polyglot-mobile` Android repository consuming shared cross-platform Dart/Flutter packages** (Repository Topology B), delivered in **three progressive stages** that build foundation capabilities first before layering extensions and deep OS integration.

### 1. Repository Topology & Shared Package Strategy

Preserve the runtime-aligned multi-repository architecture (`polyglot-acpd` Rust engine, `polyglot-server` Go control plane, `polyglot-client` Desktop Flutter host, and **`polyglot-mobile`** Android Flutter host):

- **Shared cross-platform packages hosted in `polyglot-client/packages/`:**
  - `packages/acp` (existing): pure-Dart ACP & Hub Protocol v1 types.
  - `packages/polyglot_core` (extracted from `app/lib/`): platform-agnostic Hub WSS client, `fromSeq` catch-up sync, `RelayMirrorStore`, `HubSessionMapper`, transcript/compaction/hook domain models, and storage abstractions. Zero imports of `dart:ffi`, `window_manager`, `nativeapi`, or desktop-only `Process` APIs.
  - `packages/polyglot_ui_kit` (extracted from `app/lib/ui/`): Aerospace design tokens (`PolyglotColors`, `PolyglotTypography`, `PolyglotIcons`, `TokenMakeupColors`), Markdown/code-highlight/diff renderers (`gpt_markdown`, `re_highlight`, `diff_view`, `mermaid_flutter`, `flutter_svg`, `photo_zoom`), and reusable presentational cards (assistant/user turns, tool rows, compaction divider, question card, approval card).
- **Independent `polyglot-mobile` repository:**
  - Owns Android Flutter UI shells, Kotlin platform channels, Gradle build configuration, AndroidManifest permission matrices, and independent APK CI/release workflows.
  - **Dependency workflow:** CI and releases pin exact commits via Flutter's native Git subdirectory dependency (`git: { url: https://github.com/polyglot-acp/polyglot-client.git, ref: <sha>, path: packages/... }`). Local co-development uses a gitignored `pubspec_overrides.yaml` pointing to `../polyglot/packages/*` for zero-latency hot reload.
  - **Future escape hatch:** Once `polyglot_core` and `polyglot_ui_kit` stabilize (or if an iOS/Web Dart target is added), they may be split cleanly into a dedicated `polyglot-kit` repository without altering `polyglot-mobile` imports.

### 2. State & Persistence Source of Truth

- **`polyglot-server` is the single cloud Source of Truth** for sessions, transcripts, approvals, and cross-device continuity (`hub-protocol-v1` + `fromSeq` delta sync).
- **Mobile SQLite** (`sqlite3`) acts strictly as an **offline read-through cache, unsent draft store, and local PDA preference/context store**. Mobile and desktop never perform offline bidirectional SQLite conflict merging.
- **Background reliability (Android / ColorOS):** Active agent turns and approval subscriptions run under an explicit Android `ForegroundService` (with ongoing status notification and quick actions) paired with `fromSeq` resumable delta sync on reconnect.

---

## Three-Stage Roadmap

### Stage 1: Agent-Native Compatibility (Coding & Core Control Foundation)

Build a rock-solid mobile Agent foundation that directly solves the hardest mobile friction point—reviewing, approving, and driving real coding work from a phone:

1. **Shared package extraction & thin `polyglot-mobile` shell:**
   - Extract `packages/polyglot_core` and `packages/polyglot_ui_kit` while keeping `app/test/architecture_boundary_test.dart` green.
   - Deliver core mobile navigation (Session list + full-screen Transcript + bottom Composer + Approval/Question sheets + Server pairing/auth settings).
2. **Remote-first dual-track coding (Stage 1 default):**
   - Connect directly to `polyglot-server` C2S cloud sandboxes and online home desktop C2C nodes.
   - Full support for streaming Markdown/thoughts/tool calls, unified Diff viewing, line-level `Quote & Comment` back into Composer, model/mode/thinking controls, `/compact`, and thumb-ergonomic approval bars.
   - Add a slim **Code Quick-Bar** docked above the soft keyboard (`/`, `@`, `!`, common symbols, voice-to-text) to eliminate touch-typing friction.
3. **Optional offline local coding (Stage 1.5):**
   - Cross-compile `polyglot-acpd` for `aarch64-linux-android` and bridge over local loopback to an on-device **Termux** toolchain (`git`, `python`, `node`, `rust`, ACP CLIs), respecting Android 10+ `W^X` executable constraints (Termux private exec paths or `jniLibs` packaging).
   - Provides offline/lightweight local repo capability without bloating Stage 1 delivery.

### Stage 2: Extension-Native Compatibility (CU → PU & Lightweight Native Browser)

Bring Polyglot's desktop extension capabilities to Android cleanly without heavyweight desktop ports:

1. **CU → PU (Cross-Platform Device Use / Phone Use):**
   - Evolve the `polyglot_computer_use` MCP contract into a platform-agnostic Device Use interface (`ui_tree`, `screenshot`, `click`, `type`, `swipe`, `open_app`, `back`/`home`) so agents interact symmetrically across desktop and phone.
   - **Two-tier rootless Android backend hierarchy:**
     - **Tier 1 (Standard user-space):** Kotlin `AccessibilityService` (`AccessibilityNodeInfo` tree + `dispatchGesture`) + `MediaProjection` screenshots (one-time Android 13+ "Allow restricted settings" enablement).
     - **Tier 2 (Optional power-user boost, rootless):** **Shizuku / Wireless ADB** shell bridge (`uiautomator`, `input`, `am`, `screencap`) for apps that restrict accessibility or aggressive background throttling.
   - **Mandatory mobile safety guardrails:**
     - Hardcoded default `sensitiveAppDenylist` covering banking, payment apps, password managers, SMS OTP views, and system permission dialogs (reinforced by Android `FLAG_SECURE`).
     - Persistent floating status pill during active Phone Use sessions with an instant **Kill-Switch** (also bindable to hardware volume keys).
     - Semantic high-risk actions (pay, transfer, checkout, send, delete) enforce explicit `on_permission_request` human approval.
2. **Lightweight Native Browser Integration:**
   - Do **not** bundle CEF on Android.
   - Use Android System WebView (`webview_flutter`) for embedded page previews, Web Chips interactive cards, and bounded DOM inspection/actions.
   - Use **Chrome Custom Tabs** when leveraging existing mobile browser sign-in sessions or Passkey/biometric auth; degrade `polyglot_browser` MCP capabilities cleanly based on declared mobile transport support.

### Stage 3: Phone-Native Compatibility (True Polyglot PDA)

Integrate seamlessly into daily life under four strict design principles: **zero-friction passive entry, restrained proactive behavior, local-first privacy filtering, and hard work/personal context isolation**.

1. **Zero-Friction System Entry Points:**
   - **Android Share Sheet target:** Share URLs, text snippets, screenshots, or photos from any app directly into the active or selected Polyglot session (reusing Web Chips enrichment).
   - **Actionable Notifications:** Approve/deny permission requests or send quick replies directly from the notification shade (backed initially by `polyglot-server` ADR 0008 M3 HTTP webhook pushes such as Bark/ntfy, evolving to FCM/UnifiedPush).
   - **OS Quick Surfaces:** Quick Settings Tile, Home Screen `AppWidget` (live agent status, one-tap approval, one-tap voice capture), and push-to-talk voice + camera multimodal capture for walking/commuting/outdoor use.
2. **Opt-In Daily Context & OS Tool Plugins (Wired via ADR 0008 Hooks):**
   - **`NotificationListenerService`:** Strictly allowlist-filtered on-device (flights/trains, deliveries, calendar reminders, CI alerts); raw unfiltered notifications never leave the device.
   - **OS Tool Bridge:** Calendar events, system alarms/timers, clipboard, camera/gallery media, and opt-in read-only weather/location/Health Connect context.
3. **Work vs. Personal Context Isolation:**
   - Leverage [ADR 0008](./0008-configurable-lifecycle-event-hooks.md) `match` scoping (`workspaceGlobs`, `projectIds`, `agentIds`) so personal daily-life context hooks inject **only** into personal/General threads and never leak into work repository sessions.

---

## Guardrails & Non-Goals

- **No desktop-plugin leaks into shared packages:** Automated boundary tests in `polyglot-client` must verify that `packages/polyglot_core` and `packages/polyglot_ui_kit` remain 100% free of desktop-only dependencies (`window_manager`, `nativeapi`, `webview_cef`, `desktop_webview_window`, `dart:ffi`).
- **No silent background surveillance:** Every Stage 2/3 Android permission (`AccessibilityService`, `MediaProjection`, `NotificationListenerService`, location, Health Connect) is opt-in with an explicit per-capability toggle, visible active indicator, and one-tap kill/revoke control.
- **No iOS scope creep in Stage 1:** Keep architecture cross-platform at the Dart package layer (`packages/`), while executing Android-first to avoid Apple signing/provisioning drag during rapid PDA iteration.

---

## Consequences

- **Positive:**
  - `polyglot-client` remains a clean desktop host while becoming the verified source of shared Dart/Flutter packages.
  - `polyglot-mobile` gains independent Kotlin/Gradle tooling, fast APK iteration on physical Android hardware, and clean release cadence.
  - Existing `polyglot-server` (C2S/C2C) and `ADR 0008` Hook investments immediately power mobile coding, push notifications, and scoped daily-life context.
- **Trade-offs:**
  - Cross-repo changes touching `packages/polyglot_core` or `packages/polyglot_ui_kit` require pinning the updated commit ref in `polyglot-mobile/pubspec.yaml` before CI/release (mitigated locally by `pubspec_overrides.yaml`).
  - Extracting `polyglot_core` and `polyglot_ui_kit` from `app/lib/` requires a disciplined mechanical prep wave before `polyglot-mobile` scaffolding begins.
