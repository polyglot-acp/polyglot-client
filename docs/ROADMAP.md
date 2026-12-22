# Polyglot Roadmap

Personal, native desktop client for ACP (Agent Client Protocol) coding agents.
**Order:** solid agent-agnostic core first (chat + agent writes), daily-driver polish & customization next (M4), peripherals & remote later (M5–M6).
UI decisions live in [UI_SPEC.md](UI_SPEC.md). Detailed M4 breakdown lives in [plans/m4-roadmap-map.md](plans/m4-roadmap-map.md).

## Decisions
| Topic | Decision |
| :--- | :--- |
| Scope | Personal use only. Pre-releases and artifacts via GitHub Releases; no store notarization or auto-update. |
| Platforms | Windows + macOS (tier 1). Linux scaffold kept, untested. |
| Agents | Built-in presets: **Antigravity (`agy acp`)** and **Codex (`@agentclientprotocol/codex-acp`)**, plus **Custom ACP** for any other ACP CLI (e.g. Gemini CLI). |
| File writes | Agents write with their own tools; Polyglot shows tool calls, diffs, and permission prompts. Polyglot does not advertise ACP `fs/*` or `terminal/*` client capabilities. |
| CI / builds | GitHub Actions on Windows + macOS (`ci.yml` for PRs/pushes; `release.yml` produces Windows `.zip` and ad-hoc-signed macOS `.dmg` artifacts on `v*` tags). |
| Tracking | This file (checkboxes) + architecture ADRs under `docs/adr/`. |
| UI | Progressive exposure: Linear/Raycast first sight, Zed depth, playful fail-open garnish later. See [UI_SPEC.md](UI_SPEC.md). |
| Architecture | Layered (see [architecture.md](architecture.md)); thin Flutter UI shell + embedded stateless-disk Rust `polyglot-acpd` via FFI (`packages/acp`) + pluggable Rust FFI cores for future heavy compute ([ADR 0006](adr/0006-flutter-thin-ui-and-pluggable-rust-cores.md)); Desktop WAL SQLite (`polyglot.db`). |
| Remote control | M1 spike completed (`agy acp` does not live-sync remote-control). M6: Polyglot-native remote PWA for all agents. |
| Plugins | Start at M5. Internal agent-state event bus is already built and wired. |

## Principles
1. **Agent-agnostic:** standard ACP only; agent-specific `_meta` extras are optional.
2. **Native & fast:** startup < 1 s, ~0% idle CPU, smooth long transcripts.
3. **User in control:** every edit and command is visible and approvable.
4. **Reviewable code:** small files, plain Dart, tests for stable contracts ([ADR 0004](adr/0004-testing-policy.md)), conventional commits.
5. **Plugins are add-ons:** the core never depends on a plugin.

## M0: Foundations
- [x] CI (GitHub Actions): `flutter analyze`, `flutter test`, `flutter build` on Windows + macOS
- [x] Stricter lints in `analysis_options.yaml` (`strict-casts`, `strict-raw-types`, `strict-inference`)
- [x] `docs/architecture.md` + ADRs (`docs/adr/0001-flutter-host-godot-pets.md`, `0002-acp-only.md`, `0003-layering-and-state.md`, `0004-testing-policy.md`)
- [x] Contribution notes for future me (branch per feature, conventional commits)
- [x] Enable Windows Developer Mode (user action; needed for native Flutter plugins)

**Done when:** CI is green on Windows + macOS.

## M1: Talk (v0.1)
- [x] App shell: integrated title bar, collapsible sidebar/context-panel frames, light/dark + accent theme, motion baseline
- [x] Empty state: prominent hero composer with `[workspace ▾]` dropdown (recent workspaces + folder picker + No folder)
- [x] First-run / agent auto-detection slim bottom status strip (`agy` detection + sign-in status; expands only on error)
- [x] Connect to the agent in a workspace (`initialize`, `session/new`); auth errors with fix hints
- [x] Document-style transcript: streaming markdown, code highlighting + copy (`agent_message_chunk`)
- [x] Collapsible "Thought for Ns" rows (`agent_thought_chunk`)
- [x] Composer: multiline, CJK IME composing guard, `[agent · model]` + thinking effort (`thought_level`) chips, Stop replaces Send (`session/cancel`) *(full CJK IME + font polish tracked in M4-E)*
- [x] Basic ⌘K / Ctrl+K command palette + default shortcuts
- [x] Log tab (agent stderr / protocol)
- [x] Settings: agent executable path, default workspace, accent color
- [x] Engineering: typed ACP layer in `packages/acp` with fixture tests from recorded agent traffic; **agent profiles** (`id, name, command, args, env`); **agent-state event bus**
- [x] Spike: `agy remote-control` with ACP sessions (confirmed no live sync into open ACP processes; deferred live remote control to M6)

**Done when:** a full day of real work with agy is comfortable.

## M2: Act (v0.2)
- [x] One-line tool summary rows that expand into dense details (`tool_call`, `tool_call_update`)
- [x] Approval bar above the composer with compact diff/command and shortcuts (`session/request_permission`)
- [x] Review tab: full diff viewer (tool-call `diff` content)
- [x] Plan tab + title-bar plan pill (`plan`)
- [x] Changes tab: files touched this session (reveal in folder / open in editor)
- [x] Terminal output inside tool rows (tool-call `terminal` content, ANSI colors)
- [x] Mode chip when the agent offers modes (`current_mode_update`, set mode)
- [x] OS notifications when approval is needed and the window is unfocused

**Done when:** an agent implements a small feature in a real repo and every change is reviewable in the UI.

## M3: Polyglot (v0.3 — Pre-release `v0.3.0-pre.1`)
- [x] Unified `AgentAdapter` + built-in presets (**Antigravity**, **Codex**) + **Custom ACP** profile dialog *(dropped Gemini CLI as a hardcoded default; any ACP CLI works via Custom ACP)*
- [x] Empty state: locally cached per-agent `configOptions`, `commands`, and tier labels in SQLite so Model, Reasoning Effort, Speed, and Mode are selectable before first prompt (`0` idle agent processes)
- [x] Agents detection card + symmetric Settings UI (`Appearance | Agents | Usage | Workspace`)
- [x] Capability-aware UI (hide unsupported options; decoupled provider brand colors & status-safe accent presets)
- [x] Per-agent auth flows: ACP `authenticate`, `logout`, `elicitation/create` (`url` device-code flow + native OS browser launch), and masked API key entry
- [x] Sessions sidebar: grouped by workspace (plus folderless General threads), pinned, live status dots, multi-provider badges, multiple parallel sessions
- [x] History & persistence: WAL-mode SQLite (`polyglot.db`), 3-tier cold restore (`session/resume` → `session/load` with replay dedup → `session/new` + structured handoff), plus **per-provider session affinity** with delta-only handoff on round-trip switches (`Antigravity ↔ Codex`)
- [x] 1-click `Fork & Review` child session dialog with model selector and editable review brief
- [x] `/` slash-command picker (`available_commands_update`, argument hints, first-class `/goal` composer pill + `Goal completed`/`Goal cancelled` badges, HTML comment stripping) and `@` workspace file/folder picker (Catppuccin SVGs + keyboard auto-scroll)
- [x] Attachments strip (`+` attach files/folders/images with `+N more` overflow popover)
- [x] Interactive `QuestionPromptCard` for Antigravity `ask_question`, ACP `elicitation/create` (`form`/`url`), and Codex `genui` multi-select prompts (`Other` inline input + `Decline` / `Cancel`)
- [x] Usage & Quota tracking (`Settings → Usage` and `Context Panel → Usage`, 5-hour & weekly reset bars, SQLite 5-min freshness cache)
- [x] Built-in loopback `PolyglotPlanMcpServer` for live Plan streaming in Codex and HTTP-MCP ACP agents
- [x] Release CI workflow (`release.yml`): Windows `.zip` and ad-hoc-signed macOS `.dmg` (App Sandbox disabled) on `v*` tags

**Done when:** the same multi-turn task runs seamlessly across Antigravity, Codex, and Custom ACP servers with full review, approvals, quotas, and session continuity.

## M4: Personal v1.0 (Modular & Customizable — see [plans/m4-roadmap-map.md](plans/m4-roadmap-map.md) & [plans/m4-architecture-and-provider-gap.md](plans/m4-architecture-and-provider-gap.md))
- [x] **M4-A Reliability, Crash Recovery & Diagnostics:** unexpected agent exit detection with 1-retry automatic 3-tier reconnect (re-armed on clean turn / manual reconnect) + actionable inline `"Agent exited unexpectedly — Reconnect"` banner, **5 × 2 MB** rolling disk logs under `<appDataDir>/logs/`, deterministic redacted `"Copy diagnostics"` bundle (Settings, Log tab, crash banner, Command Palette), and opt-in live per-agent smoke runner (`scripts/smoke_acp.dart`)
- [x] **M4-B Preview Plugin Hub, Unified Rich Markdown & Live Markdown Composer:** pluggable MIME/extension `PreviewPluginRegistry` (`Code & Diff` via `re_editor` + `re_highlight` + `diff_view`, `Rendered` Markdown via modular `gpt_markdown` + `mermaid_flutter` + `flutter_widget_from_html_core`, `Image / SVG` via `photo_zoom` + `flutter_svg` + centered Lightbox), unified inline `Review` + `Preview` tab with tab management & live disk/deletion tracking, clickable `file://#L10-L20` & `https://` chips with real cached website favicons (`WebsiteFavicon`), offset-preserving live Markdown composer with Focused Composer Mode (`Write | Split | Preview`, `Ctrl+Shift+E`), and configurable external editor presets (`VS Code`, `Cursor`, `Zed`, `System`, `Custom`)
- [x] **M4-C Grouped Slash Picker, Cross-Provider Workflows & Centralized Skills Hub:** grouped fuzzy `/` picker (`Built-in Workflows`, `Polyglot Universal Commands`, `Skills Hub`), 6 borderless composer mode pills, unsupported-command switch banner, near-native cross-provider `/goal` (AIR `_session/goal` RPC + live Pause/Resume/Clear strip) and `/plan <task>` Codex bridge, plus centralized `~/.polyglot/skills/` Hub with 3-tier Compat Layer and `Settings → Skills` management UI
- [x] **M4-D Search & Export:** SQLite FTS5 (`unicode61`) cross-session index with automatic backfill & atomic sync, Sidebar & Command Palette (`⌘K`/`Ctrl+K`) highlighted snippet search, docked `Ctrl+F`/`⌘F` in-thread search with match counter & next/prev entry jump/highlight, and configurable GFM Markdown transcript exporter (`TranscriptExportDialog`, `/export`, `Copy Markdown`, `Save .md…`, safe dynamic fences, collapsible `<details>` for thoughts & tool calls/diffs)
- [x] **M4-E Localization (`en` / `zh-Hans`) & CJK Polish:** Flutter `gen-l10n` (`app_en.arb` / `app_zh.arb`), `Settings → Appearance` language toggle (`System`, `English`, `简体中文`), explicit CJK font fallback (`Microsoft YaHei UI` / `PingFang SC` / `Noto Sans CJK SC`), and CJK IME composition guards across Composer, Focused Composer, Command Palette, In-Thread Search, Question Card, and Quick-Prompt
- [x] **M4-F Shortcut Rebinding & Palette Customization:** persisted custom keybindings in `settings.json`, dedicated `Settings → Shortcuts` key-chord recorder with live conflict warning + 1-click reassign + Reset, bilingual Command Palette alias search, OS file/image drag-and-drop overlay (`nativeapi.DropTarget`), and `Ctrl+V` / `⌘V` clipboard screenshot & file-path paste (`nativeapi.Clipboard`)
- [x] **M4-G Quick-Prompt Floating Window:** thread-safe global OS hotkey (`Alt+Space` / `⌥Space` via `nativeapi.ShortcutManager`, configurable in `Settings → Shortcuts` with live registration status), compact always-on-top Quick-Prompt mode with inline recent-session / new-General switcher and streaming Markdown preview, plus 1-key `Ctrl+Enter` / `⌘↵` expand to main window
- [x] **M4-H Performance Budgets:** bounded LRU `MarkdownDocumentCache` (`plusparse` ASTs rendered directly via `PlusparseRenderer.renderDocument` — 100× warm speedup), `CodeHighlightSpanCache` (`re_highlight` spans + diff syntax lines — 463× warm speedup), `LocalImageProbeCache` + `DataUriImageCache`, cached priority sort & 512-entry LRU in `WebChipPresetRegistry`, bottom-anchored `CustomScrollView(center, anchor: 1.0)` + `_MemoizedMarkdownBody` + O(1) search re-anchoring for 10,000-message transcripts (70× faster mount: 40.4 s → 572 ms debug, locked 60 fps scroll), lazy cold SQLite startup (`loadSessionHeaders` 5.8 ms for 50 sessions / 10k entries) + incremental `O(Δ)` `saveSession` (`0.55 ms`, 1 entry/FTS row written) + WAL `synchronous=NORMAL`, 16 ms leading+trailing chunk coalescing + `Expando` snapshot memoization, and ~0% idle CPU (focus/reduce-motion-gated `StatusDot`, `TickerMode`-gated & listener-detached collapsed `SidebarPanel`/`ContextPanel`, selective `PolyglotTitleBar` bridge) verified by `app/test/perf/m4_h_performance_budgets_test.dart`
- [x] **M4-I (Phase 1) Prompt Queuing, Instant Send & Built-in Website Chips *(PR `#5`)*:** non-blocking composer & Focused Mode queue tray (`Queued (N)` with edit, reorder, remove, promote-to-send, safe `endTurn`-only auto-drain, automatic pause on cancel/error/approval/question with 1-click `Resume queue`, swappable `Enter` / `Ctrl+Enter` busy keybindings, and opt-in SQLite queue persistence), ⚡ Instant Send (pluggable `AgentAdapter.supportsNativeSteer` + `AcpClient.steerPrompt` hook with universal ACP `session/cancel` → bounded settle → `session/prompt` fallback), and pluggable `WebChipPresetRegistry` + `WebChipPresetPlugin` hub (26 built-in site presets, bundled frame-0 SVGs layered over `WebsiteFavicon`, user custom URL rule plugins, and `Settings → Web Chips` live preview & toggle UI)
- [x] **M4-I (Phase 2) Interactive Live Website Chips *(Extended M4-I PR)*:** extended `WebChipPresetPlugin` with pluggable `WebChipLiveService` + `WebChipLiveEnricherPlugin` (`GitHubLiveChipEnricher` via local `gh` CLI / REST API, `PubDevLiveChipEnricher`, `NpmLiveChipEnricher`, `ArxivLiveChipEnricher`, and universal cookie-authenticated `AuthenticatedWebPageEnricher`), 3-minute TTL cache with automatic cookie-sync invalidation, and anchored Aerospace `WebChipInteractiveCard` popovers (live status pills, metrics, auth provenance, 1-click Built-in Browser sign-in, `Copy URL`/`Copy MD`, and `Ask Agent` composer insert)
- [x] **M4-J Built-in Browser & Consented Edge/Chrome Profile Integration *(Extended M4-I PR)*:** native desktop browser (`desktop_webview_window`: Edge WebView2 on Windows, WKWebView on macOS) with persistent `<appDataDir>/browser_profile` & RFC-6265 scoped cookie store, explicit-consent `ChromiumProfileImporter` for Microsoft Edge & Google Chrome (`Local State` profile list, ABE `v20` detection, `Bookmarks` JSON, and read-only SQLite `History` snapshots), sanctioned live auth reuse (`CdpBrowserBridge` for Chrome `chrome://inspect/#remote-debugging` & Edge/Chrome debug profile launchers + bundled MV3 Companion Extension scaffold under `extensions/polyglot-browser-bridge/`), loopback `PolyglotBrowserMcpServer` wired into `SessionController`, and `Settings → Browser` management UI
- [x] **M4-K Cross-Platform Computer Use & Guided OS Permissions *(Extended M4-I PR)*:** hybrid accessibility-first Computer Use engine (`ComputerUseEngine` + `ComputerUseService`: Windows `.NET` UI Automation + Win32 `SendInput` + `System.Drawing` capture + UIPI elevation probes; macOS `AXUIElement` / `System Events` + `screencapture` + live TCC & `codesign` stability checks), loopback `PolyglotComputerUseMcpServer`, `Settings → Computer Use` guided OS permission wizard (Windows Tier 1 instant user-space + Tier 2 auditable `scripts/setup_windows_uiaccess.ps1` locally signed `%ProgramFiles%\Polyglot` `uiAccess="true"` setup; macOS System Settings deep-links & personal Keychain signing guide), sensitive app denylist, read-only live self-test, and emergency kill-switch

## M4.5: Projects, Worktrees & Agent ↔ Polyglot Interaction (see [plans/agent-polyglot-interaction-and-projects.md](plans/agent-polyglot-interaction-and-projects.md))
- [x] **Phase 1 — Project ↔ Workspace/Worktree Decoupling & Local Control API Base:** decouple logical `ProjectRecord` from concrete workspace/worktree directories (`GitWorktreeInspector` auto-discovers Git worktrees via `gitCommonDir` & `git worktree list --porcelain`), group all project worktree sessions under one collapsible sidebar **PROJECTS** entry with per-session worktree/branch badges, calm Aerospace tonal `ProjectFolderDialog`, searchable `ProjectWorktreesDialog`, and unified loopback `PolyglotLocalApiServer` (`127.0.0.1:0` + `0600` `api.json`, REST `/v1/projects`, `/v1/projects/{id}/worktrees`, `/v1/sessions` + built-in `polyglot_app` MCP)
- [x] **Phase 2 — Cross-Session References, Cross-Session Reading, Turn Quoting & Event-Driven Worktree Watch:** `@`-reference sessions in composer (`ComposerAttachmentKind.session`) + sidebar quick-reference action, read-only cross-session MCP/REST (`polyglot_read_session`, `polyglot_search_sessions`, `polyglot_read_session_diffs` / `/v1/sessions/{id}/transcript`, `/v1/sessions/search`, `/v1/sessions/{id}/diffs`), inline selection **`Quote & Comment`** / turn & code-block quoting (`ComposerAttachmentKind.quote`) with clickable jump-back provenance, and zero-polling OS filesystem watching on `<gitCommonDir>/worktrees` for live external/agent worktree updates
- [x] **Phase 3 — Guarded Agent ↔ Session Orchestration:** `polyglot_send_to_session` / `POST /v1/sessions/{id}/messages` (create/drive sibling sessions over `polyglot_app` MCP/REST) with explicit approval policy (`Always ask` / `Same project` / `Allow all`), cycle & recursion depth limits, and clickable `From session` UI attribution

**Done when:** Polyglot is my daily driver on both Windows and macOS with customizable workflows.

## M5: Peripherals (v1.x)
- [ ] Independent deep-space atmosphere & custom icon layer (self-rendering, fail-open, isolated behind UI; customizable starfield/supernova backgrounds + swappable icon packs; static at idle to keep ~0% idle CPU)
- [ ] Playful fail-open layer (toggleable character/motion garnish)
- [ ] Plugin spec v1: data-only plugins (`manifest.json` + assets), versioned localhost event protocol
- [ ] Godot pet runtime: transparent desktop pet reacting to agent state (sample Fox)
- [ ] Preview plugins: extensible viewers & `glTF`/3D previews
- [ ] Pluggable Rust FFI editor / diff / search cores ([ADR 0006](adr/0006-flutter-thin-ui-and-pluggable-rust-cores.md)):
  - [ ] Phase 1 (Read-only & Search): Rust `ropey` + `tree-sitter` + `imara-diff` virtualized large-file Code/Diff `PreviewPlugin` & `ignore`/`grep-searcher` SIMD workspace search over flat binary FFI
  - [ ] Phase 2 (Optional heavy editor): Extend the same Rust text core with cursor/selection/undo + thin Flutter `RenderBox` / `DeltaTextInputClient` viewport shell (preserving native CJK IME & Impeller rendering)
- [ ] Plugin manager UI (enable/disable, settings)
- [ ] Later: scripted/sandboxed plugins

## M6: Remote & Self-Hosted Server (v1.x — see [ADR 0005](adr/0005-polyglot-server-and-rust-acpd.md) & [plans/polyglot-server-and-acpd-plan.md](plans/polyglot-server-and-acpd-plan.md))
Split across two dedicated repositories (`polyglot-acp/polyglot-server` in Go + `polyglot-acp/polyglot-acpd` in Rust & static specs) with one stateless-disk ACP Source of Truth and Control-Plane storage ownership:
- [x] **M6.1 (C2C — Client ↔ Server ↔ Client):** `polyglot-server` (Go) outbound-WSS Hub & Relay + `hub-protocol-v1` static spec so Polyglot desktop clients talk to each other across devices (mirror sessions, stream deltas, arbitrate approvals, send prompts, remote shell/skills/file-preview/MCP RPCs, cross-device `send_to_session`)
- [ ] **M6.2 (C2S & Sync Protocol):** Stateless-disk `polyglot-acpd` (Rust) static specs/presets + `AF_UNIX` UDS/WS daemon plugged into `polyglot-server`, application-layer Sync Protocol (`fromSeq` + `clientMessageId`), and pluggable Go `Store` interface (SQLite / PostgreSQL)
- [ ] **M6.3 (Desktop Rust FFI Unification & Embedded Web Client):** Seamless cutover of Desktop Flutter local sessions onto embedded Rust `acpd-ffi` over Hub Protocol v1 (retiring Dart ACP/reducer/relay-diff duplicates while preserving `polyglot.db`) + phone-friendly Web/PWA companion embedded inside `polyglot-server` (`//go:embed`)
- [ ] **M6.4 (Polyglot PDA — Android-First Mobile App, see [ADR 0011](adr/0011-polyglot-pda-android-architecture.md) & [ADR 0012](adr/0012-polyglot-mobile-ux-and-governance.md)):** Independent `polyglot-mobile` repository consuming shared `packages/polyglot_core` & `packages/polyglot_ui_kit` in three stages: Stage 1 (Agent-native mobile coding over `polyglot-server` C2S/C2C + optional Stage 1.5 Termux/`acpd` offline track + ForegroundService sync), Stage 2 (Android Phone Use via `AccessibilityService`/Shizuku with strict safety guardrails + lightweight System WebView/Custom Tabs), Stage 3 (Share Sheet, actionable notifications, AppWidget/Tile, voice/camera, and ADR 0008-scoped daily-life context)

## Out of scope
Hosting models, being a full code editor, multi-tenant public cloud SaaS, public app-store distribution.

## Risks
| Risk | Mitigation |
| :--- | :--- |
| ACP spec changes | Pin protocol version, isolated `packages/acp` layer, per-agent smoke tests |
| Agent quirks/extensions | Capability-aware UI; `_meta` optional; clean adapter normalization |
| Long transcripts slow | Virtualized list, incremental/cached Markdown (M4-H), perf benchmarks |
| macOS GUI apps lack shell PATH | Auto-detect agent paths + settings override + App Sandbox disabled |
| Native plugin packages need Windows Developer Mode | Enabled once (M0) |
| Remote control exposure | Private network only, pairing code, no public endpoints |
| Flaky network (CN) | Mirrors, clear error messages, device-code OAuth fallback |
| Edge/Chrome App-Bound Encryption (`v20`) | Never attempt raw disk cookie decryption (blocked by Windows ABE & AV); use embedded WebView2/WKWebView sessions, consented CDP `--autoConnect`, and optional per-domain MV3 Companion Extension (`M4-J`) |
| Computer Use OS permission friction (UIPI / TCC) | Guided 2-tier setup wizard (`M4-K`): instant non-admin mode + 1-click locally signed `uiAccess` helper on Windows; live TCC verifier + stable personal signing guide on macOS; mandatory kill-switch & app denylist |
