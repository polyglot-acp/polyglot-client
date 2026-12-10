# Changelog

All notable changes to Polyglot are documented in this file.

## [1.0.0-rc.7] — 2026-12-10

Major release candidate introducing the **120Hz zero-copy embedded CEF 149 browser engine**, the **M5 transparent 3D Godot Desktop Pet runtime & unified companion ecosystem**, **hot-swappable YAML Web Chip plugins & suites**, **M4.5 worktrees & cross-session references**, **per-agent preference persistence**, and **complete Simplified Chinese (`zh-Hans`) & English (`en`) localization** (`#23`–`#56`).

### Added
- **120Hz Zero-Copy Embedded CEF 149 Browser Engine (`#43`, `#45`, `#46`, `#47`, `#55`):**
  - Integrated `webview_cef` (`eicc27/polyglot-webview-cef` @ `v0.6.2-polyglot.8`) with `CefBrowserEngine` and native loopback CDP support for smooth, zero-copy embedded side-panel browsing alongside external CDP attach.
  - Migrated macOS `webview_cef` integration to **Swift Package Manager** and removed CocoaPods (`#55`).
  - Added isolated CEF profiles, `SingletonLock` contention recovery, `CefInitialize` error guards (`#45`), normalized wheel/trackpad scrolling + live OSR popup tabs for SSO flows (`#46`), and subframe `about:blank` filtering (`#47`).
- **M5 Transparent 3D Godot Desktop Pet Runtime & Companion Upgrades (`#34`, `#41`, `#42`, `#44`, `#48`, `#49`, `#50`, `#51`, `#52`, `#53`, `#54`, `#56`):**
  - Added the standalone transparent 3D Godot 4.7 desktop pet runtime (`pet_runtime/`), Flutter–Godot bidirectional NDJSON IPC bridge (`PetRuntimeService`), multi-session `PetStateAggregator`, and pluggable custom `.gd` Status HUD API (`#34`, `#44`, `#48`).
  - Added **Settings → Desktop Pet** (`desktop_pet_settings_tab.dart`) with 0–200% continuous scale slider + custom `%` input, spatial Quick-Prompt anchoring, drag-and-drop file forwarding, auto-sleep, and live hot-swap (`#50`, `#54`).
  - Added prop/companion controller & dissolve/sparkle/spirit-glass shaders, audio controller, VRM support, inline approval actions, task-weight/wake transitions, steady camera with deadzoned anti-clip framing, idle Lite physics downshift, macOS accessory GDExtension (hiding Godot Dock icon), and host-disconnect auto-exit (`#41`, `#42`, `#49`, `#51`, `#52`, `#53`, `#56`).
- **Hot-Swappable YAML Web Chip Plugins, Suites & Custom SVG Icons (`#32`, `#33`, `#35`, `#39`):**
  - Added live-reloading YAML style & action Web Chip plugins (`WebChipYamlPluginManager`), **Settings → Web Chips** editor/starter presets, batch **Import Suite** folder management with `O(1)` host indexing & SPA console query/hash tokens (`#32`, `#33`), custom SVG icons (`iconSvg` / `iconFile` / `preserveIconColors`, `#35`), and inline-code URL promotion to Web Chips (`#39`).
- **M4.5 Projects, Worktrees, Cross-Session References & Turn Quoting (`#25`, `#26`):**
  - Decoupled logical `ProjectRecord` entries from Git worktrees (`GitWorktreeInspector`, `ProjectFolderDialog`, `ProjectWorktreesDialog`, event-driven `<gitCommonDir>/worktrees` watcher).
  - Added `@`-session referencing, read-only cross-session `polyglot_app` MCP/REST APIs (`polyglot_read_session`, `polyglot_search_sessions`, `polyglot_read_session_diffs`), and inline **Quote & Comment** turn/code-block quoting.
- **Interactive Shell Polish, Custom Antigravity API, Schedule Tool Card & One-Click Toolchain Setup (`#27`, `#28`, `#31`):**
  - Added zsh plugin syntax highlighting, Tab completion & history navigation, ANSI shell output cards, `AntigravityConfigDialog` (custom Gemini API key + base URL), and macOS stale TCC permission reset guidance (`#27`).
  - Added dedicated Schedule tool call UI (`TIMER` / `CRON` / `WAKEUP PROMPT` cards) and one-click **Ask Agent** toolchain setup shortcuts in Browser and Computer Use settings (`#31`).
- **Complete `en` / `zh-Hans` Localization (`#37`):**
  - Expanded `app_en.arb` and `app_zh.arb` from 219 to 1,051+ keys with 100% key/placeholder parity across all Settings tabs, dialogs, Docked Browser, Sidebar/Projects, Composer/Prompt Queue, Schedule Tool Call UI, Transcript, and Interactive Web Chip cards, backed by `i18n_completeness_test.dart`.

### Fixed
- **Per-Agent Preference Persistence & Live Draft Sync (`#36`):** Persisted default model, thinking level, and approval mode per agent with smart cross-agent/cross-model clamping (`xhigh` → `high`), SQLite `bypass_permissions` persistence, live `AppShell` draft synchronization, and Settings → Agents **Default Approval & Thinking** controls.
- **Windows Browser Typing, DPI & Shell Encoding (`#23`, `#24`, `#28`, `#29`, `#30`, `#40`):** Fixed Windows docked browser `TextInput` `viewId` attachment and PNG screencast stalls (`#30`), Windows Chromium lockfile/orphan reclamation (`#24`), Per-Monitor V2 DPI awareness & JPEG downscaling for Computer Use (`#29`), UTF-8 vs Windows OEM code-page detection (`#28`), hidden-tab focus reclaim, error-page URL preservation, wrapped card actions, and auth refresh (`#40`).
- **Quick-Prompt & Pet Stability (`#52`, `#56`):** Fixed macOS multi-monitor Quick-Prompt anchoring, `.app` discovery & Retina HUD scaling (`#52`), disabled accidental pet Esc quit, added live turn state indicators in Quick-Prompt, and hardened Esc dismiss (`#56`).
- **Repository Cleanup (`#38`):** Removed unused `extensions/polyglot-browser-bridge/`, completed planning docs, stale placeholders, and legacy `scripts/smoke_acp.dart`.

---

## [1.0.0-rc.6] — 2026-12-07

Persistent sidebar **Projects** folders, unified loopback **Local Control API** (HTTP+JSON REST + built-in `polyglot_app` MCP), and macOS Computer Use polish following `v1.0.0-rc.5`.

### Added
- **Sidebar Projects Folders:** Persistent disk-backed `ProjectFolder` management in `WorkspaceService` & `SidebarPanel` with collapsible per-folder session grouping, optional custom display aliases, pinning, 1-click new session inside any folder, and an **Add or Create Project Folder** dialog (`createIfMissing` disk creation).
- **Unified Local Control API (`PolyglotLocalApiServer`):** Authenticated loopback server (`127.0.0.1:0`) publishing `0600` discovery metadata at `api.json` (`~/Library/Application Support/Polyglot/api.json` on macOS). Exposes `/v1/health`, `/v1/folders` CRUD, and `/v1/sessions` CRUD over HTTP+JSON REST alongside an identical Streamable HTTP MCP endpoint (`/mcp`, server `polyglot_app`) automatically attached to ACP sessions.

### Fixed
- **macOS CJK / Unicode / Multiline `cu_type`:** Pass text via `osascript` `argv` and use clipboard save → UTF-8 `Cmd+V` paste → restore for non-ASCII or multiline strings, preventing ASCII-only `keystroke` from mangling CJK input.
- **macOS Computer Use Overlay & Native AX Bridge:** Set `window.sharingType = .none` on the CU border overlay window so ScreenCaptureKit / window candidate matching ignores it, titled helper windows, and activated native macOS `AXEnhancedUserInterface` + guarded `FlutterEngine` `semanticsEnabled` when Computer Use is enabled.
- **Peekaboo 4.9.10 Screenshot & Coordinate Click Mapping:** Pass `scale: "logical"` and `max_dimension: 1440` on Peekaboo `image(format: "data")` captures and `foreground: true` on raw-coordinate `click` calls when declared by the backend tool schema.

---

## [1.0.0-rc.5] — 2026-12-07

Targeted scroll and localized macOS Peekaboo fixes following `v1.0.0-rc.4` testing.

### Fixed
- **Transcript Upward Scroll Lock:** Immediately unpin `TranscriptView` on any upward mouse-wheel (`PointerScrollEvent`), macOS trackpad (`PointerPanZoomUpdateEvent`), drag, or `UserScrollNotification` instead of trapping small upward scroll steps inside a 48px bottom snap band; track `maxScrollExtent` growth in `_onScrollMetricsNotification` so lazy layout of older off-screen messages never snaps the viewport back to the bottom during or after generation.
- **Peekaboo Localized macOS Screenshot Selector:** Omit `app_target` in `ComputerUseToolMapper.mapScreenshot` when an exact integer `windowId` is provided for Peekaboo, avoiding localized-name mismatches on non-English macOS (e.g., `Finder` vs `访达`).

---

## [1.0.0-rc.4] — 2026-12-07

macOS real-machine polish, network proxy settings, mid-turn runtime controls, Peekaboo 4.9+ & native gateway Computer Use MCP parity, and UI rendering fixes following `v1.0.0-rc.3` testing.

### Added
- **Settings → Network (Custom Proxy & Browser Bypass Allowlist):** Configure an explicit proxy URL (`socks5h://`, `socks5://`, `http://`, `https://`, with 1-click shell-env fill), choose independently whether the Built-in Browser routes through the proxy, and maintain a direct bypass domain allowlist (`--proxy-bypass-list`) with 1-click **Restart Browser**.
- **Native Computer Use Backend Tools in MCP Gateway:** When Computer Use is enabled, `PolyglotComputerUseMcpServer` lazily discovers and caches the active external backend's native tools (e.g., `cu_peekaboo_inspect_ui`, `cu_peekaboo_see`, `cu_peekaboo_window`, `cu_peekaboo_click`, etc.) with their original `inputSchema` directly inside `tools/list`, enforcing Polyglot's sensitive-app denylist (including target arguments), emergency kill-switch, read-only vs mutating approval gating, and XPIA untrusted-data framing.
- **Model-Bound Reasoning Effort Options:** Persist and project per-model `thought_level` options dynamically across providers and models (`AgentCapabilityProfile.thoughtLevelByModel`), plus on-demand probing when switching models.

### Fixed
- **macOS Traffic Lights & Orphan Chrome Profile Lock Recovery:** Vertically centered native macOS traffic lights inside the `40px` `PolyglotTitleBar`, and hardened `ManagedCdpBrowserEngine` to recover when Chrome `--headless=new` omits `DevToolsActivePort` or leaves dangling POSIX `SingletonLock` symlinks after exit.
- **Built-in Browser Auth Previews & Smooth Web Chip Transitions:** Hydrate Web Chip live preview requests on demand from the Built-in Browser's `browser_profile` cookies (including private GitHub/GitLab `404` & login-wall retries), and added smooth `SizeTransition` + `FadeTransition` inline card expansion.
- **Mid-Turn Model, Reasoning, Permission & MCP Hot-Apply:** Unlocked model, reasoning effort, and approval-level switching while a turn is running (applying model/effort cleanly on the next turn and permission mode immediately), auto-resynced Settings MCP changes before the next turn via `session/resume` / `session/load` / handoff, and prevented `_MenuSectionHeader` horizontal overflow in narrow popovers.
- **Peekaboo 4.9+ MCP Parity & macOS Accessibility:** Aligned `ComputerUseToolMapper` with Peekaboo 4.9+ (`inspect_ui` with `app_target`/`window_id`, `image` with `format: "data"` for inline PNGs, `window(action: "list", app: ...)`, `drag`, `click`, `press`), fixed macOS `listWindows` AppleScript to return real PIDs and window titles, and enabled macOS `SemanticsBinding.instance.ensureSemantics()` on demand while Computer Use is active.
- **UI Polish, Hover Flicker Guard & Inline Code Overlap:** Replaced hand-drawn approval shield paths with Material Icons, nested child toggles visually under parent switches in Computer Use & Network Settings, refactored reusable Settings buttons/segmented controls to `AnimatedOpacity` hover overlays backed by a static regression test against `AnimatedContainer` + `Colors.transparent`, and removed horizontal `InlineCodeStyle` padding overflow while adding CJK font fallbacks in `PolyglotMarkdownTheme`.

---

## [1.0.0-rc.3] — 2026-12-07

macOS real-machine polish & cross-platform fixes following `v1.0.0-rc.2` testing.

### Fixed
- **macOS Window Traffic Lights:** Re-enabled native macOS close/minimize/zoom buttons (`window.isWindowControlButtonsVisible = true`) after `TitleBarStyle.hidden` in `DesktopWindow.configureInitialWindow`.
- **macOS GUI Login-Shell Environment & Codex Custom Gateway Auth:** Loaded the user's macOS login-shell environment once at startup (`DesktopShellEnvironment`) so Finder/Dock launches inherit `PATH` and custom provider API keys (`CUSTOM_GATEWAY_API_KEY`, etc.), and updated `CodexAgentAdapter` to recognize `~/.codex/config.toml` custom `model_provider` `env_key` credentials.
- **Edge False Positive & Chrome macOS TCC Guidance:** Skipped stray empty browser directories without executables (e.g. `Microsoft Edge/NativeMessagingHosts`), surfaced macOS TCC `Operation not permitted` (`EPERM`) errors explicitly in `Settings → Browser`, and added a 1-click **Open Full Disk Access** action.
- **macOS Accessibility & Screen Recording Registration:** Added an in-process `MacOsPermissionsController` (`polyglot/macos_permissions`) in `MainFlutterWindow.swift` calling `AXIsProcessTrusted`, `CGPreflightScreenCaptureAccess`, `AXIsProcessTrustedWithOptions` (prompt), `CGRequestScreenCaptureAccess`, and Finder reveal (`Reveal App`), paired with explicit `+ /Applications/polyglot.app` guidance in `Settings → Computer Use`.
- **Crisp Side-Panel Browser Rendering:** Switched `ManagedCdpBrowserEngine` screencast/snapshot frames to lossless `png`, launched `--headless=new` with `--force-device-scale-factor=2` on macOS Retina, lowered viewport width clamp to `240px` to avoid narrow-panel downscaling blur, and upgraded `DockedBrowserTab` image filtering to `FilterQuality.high`.
- **SOCKS5 Proxy Compatibility in Dart `HttpClient`:** Added `PolyglotHttpClient` across `BuiltInBrowserService`, `CdpBrowserBridge`, and `WebsiteFavicon` to avoid forwarding unsupported `socks5://` / `socks5h://` env vars as HTTP proxies (fixing self-hosted GitLab & live Web Chip `Could not reach page` failures).
- **True Inline Web Chip Card Expansion:** Added `WebChipInlineCardSlot` right after each `_WebUrlChip` and `_InlineDomainBadge` in `PolyglotMarkdownView` so expanded cards unfold directly beneath the clicked link/bullet instead of collecting at the bottom of the message.
- **Codex ACP Semi-Prewarm & First-Time Startup UX:** Added a one-shot exiting background `npx` cache pre-warm when Codex is detected as signed in (0 idle ACP processes), direct cached `codex-acp` binary launch on subsequent runs, a widened 120s first-time download timeout, and a clear `"Preparing Codex ACP (first-time download, up to 2 min)…"` connecting status message.

---

## [1.0.0-rc.2] — 2026-12-07

Second **M4 Personal v1.0** release candidate completing all v1.0.x M4-J & M4-K follow-up hardening (**Follow-Up PR B** and **Follow-Up PR C**) plus self-hosted Web Chip domain aliases.

### Added
- **M4-J — Unified Multi-Tab Side-Panel Browser & Seamless Browser Use MCP (PR `#15`):**
  - Added `ManagedCdpBrowserEngine` (`app/lib/infra/managed_cdp_browser.dart`) lazily launching the user's installed Chromium browser (Chrome, Edge, Brave, Chromium, Arc) in `--headless=new` with persistent `<appDataDir>/browser_profile` and loopback CDP, or attaching directly to a consented external CDP endpoint.
  - Added the lazy inline multi-tab **`Browser`** tab inside `ContextPanel` (`app/lib/ui/features/browser/docked_browser_tab.dart`) with interactive `Page.startScreencast` viewport (auto-paused when hidden for `~0%` idle CPU/GPU), multi-tab strip, bookmarks/history URL autocomplete, mouse/keyboard/clipboard/IME forwarding, **Pop out**, and **Open in system browser**.
  - Wired `@playwright/mcp` and `chrome-devtools-mcp` over ACP stdio directly onto Polyglot's shared loopback CDP endpoint (no standalone Chrome popups), expanded `PolyglotBrowserMcpServer` to 11 tools (adding `browser_tabs`), and reorganized `Settings → Browser` into 3 outcome-focused cards.
- **M4-K — Pluggable 3-Preset CU `stdio` MCP Proxy & Control-Plane Hardening (PR `#14`, `#16`):**
  - Added lazy `StdioMcpProxyBackend` (`app/lib/infra/cu_stdio_mcp_proxy.dart`) and 3 first-class built-in presets (`app/lib/infra/cu_backend_presets.dart`): **Terminator** (Windows UIA), **Peekaboo** (macOS `AXUIElement` + `ScreenCaptureKit`), and **CUA** (cross-platform Sandbox & Direct modes), alongside **Auto**, **Built-in Fallback**, and **Custom `stdio` MCP**, with idle shutdown and immediate `emergencyStop()` hard-kill.
  - Hardened Polyglot's CU control plane (`PolyglotComputerUseMcpServer` + `ComputerUseService`) with foreground-window denylist enforcement across every action, wired approval gating, XPIA untrusted-text framing, inline MCP image screenshots, and expanded normalized tools (`cu_hotkey`, `cu_scroll`, `cu_focus_window`).
  - Added universal **Bypass permissions** approval level in `SessionController` / composer, attached HTTP Computer Use & Browser MCP servers to Antigravity ACP, and reorganized `Settings → Computer Use` around user outcomes.
- **Self-Hosted Domain Aliases for Built-in Web Chip Presets (PR `#17`):**
  - Added Settings & 4-layer preset alias routing (inline chips + icons, site-native card themes, hot-path quick actions, and live API enrichment) allowing custom/enterprise domains (including ports and wildcards) to bind to built-in **GitLab**, **GitHub Enterprise**, **Bitbucket Server**, **Codeberg / Forgejo / Gitea**, and **Jira** presets.

### Fixed
- **Computer Use Overlay & Settings Stability (PR `#16`):** Held the active control overlay steadily across chained actions, improved fallback on Windows helper `errno 740`, deferred Settings `initState` refreshes to post-frame callbacks, and eliminated Settings highlight blinking and redundant root theme rebuilds.
- **CDP Cookie Sync (PR `#15`):** Hardened `CdpBrowserBridge.fetchCookies()` to prefer browser-level `Storage.getCookies` across all tabs and origins.

---

## [1.0.0-rc.1] — 2026-12-07

First **M4 Personal v1.0** release candidate completing all M4 tracks (**M4-A** through **M4-K**), Follow-Up PR A Computer Use safety/elevation hardening, and native **Grok Build** ACP integration.

### Added
- **Native Grok Build ACP Provider (PR `#1`):** Built-in Grok adapter alongside Antigravity, Codex, and Custom ACP, with local auth detection, in-app sign-in, quota/billing telemetry, subagent tracking, and normalized reasoning-effort options.
- **M4-A — Reliability, Crash Recovery & Diagnostics (PR `#3`):** Unexpected ACP subprocess exit detection with 1-retry automatic 3-tier reconnect (re-armed on clean turn / manual reconnect), inline `"Agent exited unexpectedly — Reconnect"` banner, **5 × 2 MB** rolling disk logs (`<appDataDir>/logs/`), deterministic redacted `"Copy diagnostics"` bundle across Settings, Log tab, crash banner, and Command Palette, plus opt-in `scripts/smoke_acp.dart`.
- **M4-B — Preview Plugin Hub, Unified Rich Markdown & Live Composer (PR `#2`):**
  - Pluggable MIME/extension `PreviewPluginRegistry` (`Code & Diff` via `re_editor` + `re_highlight` + `diff_view`, `Rendered` Markdown via `gpt_markdown` + `mermaid_flutter` + `flutter_widget_from_html_core`, `Image / SVG` via `photo_zoom` + `flutter_svg` + centered Lightbox).
  - Unified inline `Review` + `Preview` tab with tab management, `#Lstart-Lend` gutter highlight, live disk/deletion tracking, and configurable external editor presets (`VS Code`, `Cursor`, `Zed`, `System`, `Custom`).
  - Offset-preserving 1:1 `MarkdownTextEditingController`, Focused Composer Mode (`Write | Split | Preview`, `Ctrl+Shift+E`), and clickable `file://#L` & `https://` chips with cached favicons.
- **M4-C — Grouped Slash Picker, Cross-Provider Workflows & Skills Hub (PR `#2`):** Fuzzy-ranked grouped `/` picker (`Built-in Workflows`, `Polyglot Universal Commands`, `Skills Hub`), 6 borderless workflow mode pills, unsupported-command provider switch banner, Codex `/plan <task>` `collaboration_mode` bridge, AIR `_session/goal` Pause/Resume/Clear strip, and centralized `~/.polyglot/skills/` Hub with 3-tier Compat Layer and `Settings → Skills` UI.
- **M4-D — SQLite FTS5 Search & Markdown Export (PR `#3`):** `unicode61` FTS5 cross-session index with automatic backfill & atomic sync, Sidebar & Command Palette (`⌘K` / `Ctrl+K`) highlighted snippet search, docked `Ctrl+F` / `⌘F` in-thread search with match counter & next/prev entry jump, and configurable GFM Markdown transcript exporter (`/export`, `Copy Markdown`, `Save .md…`).
- **M4-E — Localization (`en` / `zh-Hans`) & CJK Polish (PR `#4`):** Flutter `gen-l10n` (`app_en.arb` / `app_zh.arb`), `Settings → Appearance` language toggle (`System`, `English`, `简体中文`), explicit CJK font fallback metrics, and IME composition guards across all inputs and popovers.
- **M4-F — Shortcut Rebinding, Drag-Drop & Clipboard Paste (PR `#4`):** Persisted custom keybindings in `settings.json`, `Settings → Shortcuts` key-chord recorder with live conflict warnings & Reset, bilingual Command Palette aliases, OS file/image drag-and-drop overlay, and `Ctrl+V` / `⌘V` screenshot & file-path paste.
- **M4-G — Dedicated Floating Quick-Prompt Window (PR `#4`, `#9`, `#10`, `#12`):** Global OS hotkey (`Alt+Space` / `⌥Space`) summoning a redesigned frameless translucent floating Quick-Prompt window — isolated in its own child process (`polyglot.exe --quick-prompt-panel`) over authenticated loopback TCP IPC on Windows and a hardened non-activating transparent `NSPanel` on macOS — with recent-session / new-General switching, inline streaming Markdown, and 1-key `Ctrl+Enter` / `⌘↵` expand to main window.
- **M4-H — Full-Stack Performance Budgets & Benchmarks (PR `#8`):**
  - Bounded LRU `MarkdownDocumentCache` (`plusparse` ASTs rendered directly via `PlusparseRenderer.renderDocument` — 100× warm speedup), `CodeHighlightSpanCache` (463× warm speedup + per-line diff syntax cache), `LocalImageProbeCache`, `DataUriImageCache`, and cached priority sort + 512-entry LRU in `WebChipPresetRegistry`.
  - Bottom-anchored `CustomScrollView(center, anchor: 1.0)` + `_MemoizedMarkdownBody` + `O(1)` search re-anchoring cutting 10,000-message transcript mount time **70×** (`40.4 s → 572 ms` debug).
  - Lazy cold SQLite header loading (`5.8 ms` for 50 sessions / 10k entries), incremental `O(Δ)` `saveSession` (`0.55 ms`, 1 entry/FTS row written) + WAL `synchronous=NORMAL`, 16 ms leading+trailing chunk coalescing, `Expando` snapshot memoization, and verified `0`-frame idle CPU across unfocused/reduce-motion `StatusDot` and collapsed panels.
- **M4-I — Prompt Queue, Instant Send & Interactive Website Chips (PR `#5`, `#7`, `#12`):**
  - Non-blocking composer & Focused Mode FIFO queue (`Queued (N)` tray with edit, reorder, remove, promote-to-send, `endTurn`-only auto-drain, auto-pause on cancel/error/approval/question, swappable `Enter` / `Ctrl+Enter` busy keybindings, opt-in SQLite queue persistence) and ⚡ Instant Send (`session/steer` with universal `session/cancel → settle → session/prompt` fallback).
  - Pluggable `WebChipPresetRegistry` (26 built-in presets, bundled frame-0 brand SVGs, custom URL rules) + `WebChipLiveService` enrichers (`GitHub`, `pub.dev`, `npm`, `arXiv`, cookie-authenticated OpenGraph), inline progressive-disclosure web chips, titled link taps, and anchored `WebChipInteractiveCard` popovers with 1-click `Ask Agent` and Built-in Browser sign-in.
- **M4-J — Built-in Desktop Browser & Consented Edge/Chrome Integration (PR `#7`, `#12`):** Native WebView2 / WKWebView desktop browser (`BuiltInBrowserService`) with persistent `<appDataDir>/browser_profile` & RFC-6265 cookie store, explicit-consent Edge & Chrome profile/bookmarks/read-only SQLite history importer (respecting Windows ABE `v20`), `CdpBrowserBridge` (`--autoConnect` & isolated debug-profile launchers), loopback `PolyglotBrowserMcpServer` wired into `SessionController`, `Settings → Browser` UI, and experimental `v1.1` MV3 extension scaffold (`extensions/polyglot-browser-bridge/`).
- **M4-K — Cross-Platform Computer Use, Tier-2 Dispatch & OS Safety Guards (PR `#7`, `#12`):** Hybrid accessibility + vision `ComputerUseEngine` & `ComputerUseService`, loopback `PolyglotComputerUseMcpServer` (`cu_status`, `cu_list_windows`, `cu_ui_tree`, `cu_screenshot`, `cu_click`, `cu_drag`, `cu_type`), full Win32 `SendInput` Tier-2 `uiAccess` helper (`--version`, `--cursor`, `--click`, `--drag`, `--type-b64` via `KEYEVENTF_UNICODE`) with automatic dispatch when installed, active-only OS-global kill-switch (`Ctrl+Alt+Shift+Esc` / `⌃⌥⇧Esc`), zero-idle-CPU native click-through screen border overlays (Win32 layered topmost window & macOS click-through `NSWindow`), physical mouse-takeover auto-pause, `Settings → Computer Use` guided Windows/macOS permission wizard, sensitive app denylist, and read-only live self-test.
- **Unified Settings UI Overhaul (PR `#12`):** Shared Aerospace Settings design primitives (`settings_primitives.dart`), unified left navigation rail, and redesigned Browser, Computer Use, Web Chips, Shortcuts, and Skills settings panels.

### Fixed
- **Skills Hub Isolate Crash (PR `#6`):** Hoisted `SkillsRegistry.refresh()` `Isolate.run` call into a static helper so `ChangeNotifier` listeners are never captured in the isolate closure.
- **Windows Dual-Engine Crash (PR `#10`):** Eliminated `flutter_windows.dll` `0xc0000005` startup crash by moving the Windows floating Quick-Prompt window into a lazy isolated child process and removing eager 900 ms startup prewarming.
- **Interactive Web Chips & Diff Bar Clamp (PR `#12`):** Fixed GitHub diff bar clamping in interactive cards and improved titled link tap behavior in Markdown transcripts.

### Known Follow-Up Hardening (Targeted for `v1.0.x` / `v1.1`)
See [docs/plans/m4-jk-hardening-and-followups.md](docs/plans/m4-jk-hardening-and-followups.md) for the remaining optional follow-up PRs after PR `#12` completed Follow-Up PR A: optional inline docked `ContextPanel` browser tab (`PR B`), persistent low-latency CU native helpers (`PR C`), and `v1.1` MV3 Native Messaging host (`PR D`).

---

## [0.3.0-pre.1] — 2026-12-06

First multi-provider pre-release completing **M0–M3** (Foundations, Talk, Act, and Polyglot).

### Added
- **Multi-provider ACP Workbench:** Unified `AgentAdapter` supporting **Google Antigravity** (`agy acp`), **OpenAI Codex** (`@agentclientprotocol/codex-acp`), and **Custom ACP** servers with locally cached `configOptions`, slash commands, and tier badges.
- **Per-Provider Session Affinity & In-Thread Relay:** Switch between providers mid-conversation (`Antigravity ↔ Codex`) while preserving each provider's native ACP session in SQLite (`session_provider_sessions`). Returning to a provider natively resumes its original ACP session (`session/resume` / `session/load`) and replays only delta updates from other providers (upgrading automatically to a full summary if native resume fails).
- **1-Click `Fork & Review`:** Branch a linked child review session onto another provider/model with an editable review prompt and current workspace diffs.
- **WAL SQLite Persistence & Folderless Sessions:** Cold-restored session history (`0` background agent processes at startup), workspace grouping, pinning, and folderless general-chat sessions with isolated scratch cwd.
- **Interactive Approvals & Questions:** Docked `ApprovalBar` (`session/request_permission`) and `QuestionPromptCard` supporting Antigravity `ask_question`, ACP `elicitation/create` (`form` and `url`), and Codex inline `genui` multi-select prompts with inline `Other` free-text input and explicit `Decline` / `Cancel` actions.
- **First-Class `/goal` Mode & Enhanced Composer:** Active `Goal mode` composer pill (preventing empty `/goal` runs), `GOAL` prompt badges, hidden HTML comment stripping (`<!-- GOAL_COMPLETE -->` / `<!-- GOAL_CANCELLED -->` rendered as clean status pills), slash-command argument hints, Catppuccin `@` workspace picker, and keyboard auto-scroll + key-repeat on all popovers and Command Palette.
- **Usage & Quotas:** Zero-token 5-hour and weekly quota bars in both `Settings → Usage` and `Right Context Panel → Usage` (`Ctrl+4`) with 5-minute SQLite caching.
- **Loopback Plan MCP Server:** Built-in local HTTP MCP server (`PolyglotPlanMcpServer`) so Codex and other HTTP-MCP ACP agents stream live checklist updates into the Plan tab and title-bar pill.
- **Per-Agent Authentication:** ACP `authenticate`, `logout`, Codex browser/device-code OAuth (`url` elicitation with native OS browser launch), and masked API key entry.
- **Aerospace Theme & Brand Polish:** Light (*Flight Manual*) and Dark (*Deep Field*) themes with 5 status-safe accent presets (`Supernova`, `Kapton Gold`, `NASA Orbit`, `Ion Cyan`, `Nebula Violet`) and fixed-brand provider icons.
- **Cross-Platform Release Packaging:** GitHub Actions release workflow producing Windows x64 `.zip` and ad-hoc-signed macOS `.dmg` (App Sandbox disabled) pre-release artifacts.
