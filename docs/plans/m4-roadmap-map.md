# Polyglot M4 (`Personal v1.0`) Detailed Map

> **Purpose:** Break M4 down into independent, reviewable tracks with clear **Frontend vs. Backend/Platform** ownership, touched modules, dependencies, and **customization decisions** to resolve before building each track.
>
> **Deep-Dive Blueprints:**
> - [m4-architecture-and-provider-gap.md](m4-architecture-and-provider-gap.md) — **Preview Plugin Hub**, unified Markdown/Composer engine, provider capability gap matrix (`agy` vs `codex-acp` vs `grok`), **Centralized Skills Hub**, and **M4-I Phase 1**.
> - [m4-browser-interactive-chips-and-computer-use.md](m4-browser-interactive-chips-and-computer-use.md) — Feasibility evaluation & architecture blueprint for **M4-I Phase 2 (Interactive Chips)**, **M4-J (Built-in Browser & Edge/Chrome Consent Integration)**, and **M4-K (Cross-Platform Computer Use & Guided OS Permissions)**.

---

## Executive Summary

M4 turns Polyglot from a capable multi-provider workbench (`v0.3.0-pre.1`) into a **rock-solid, customizable daily driver** on Windows and macOS.

- **Overall split:** ~**60% Frontend / UI** · ~**40% Backend / Infra / Native Platform** (after pulling Built-in File Previews and Rich Slash Commands into M4 alongside the original M4 roadmap items).
- **Planned delivery order:** **B+C** *(Done in PR `#2`)* → **A+D** *(Done in PR `#3`)* → **E+F+G** *(Done in PR `#4`)* → **I Phase 1** *(Done in PR `#5`: Prompt Queue, Instant Send & Static Pluggable Website Chips)* → **H** *(Done in PR `#8`: 10k-message Performance Budgets & Benchmarks)* → **J** *(Built-in Browser & Consented Edge/Chrome Integration)* → **I Phase 2** *(Interactive Live Website Chips)* → **K** *(Cross-Platform Computer Use & Guided OS Permissions)*.

```mermaid
flowchart LR
    A["M4-A Reliability & Diagnostics (Done)"] --> B["M4-B Built-in File Previews (Done)"]
    A --> C["M4-C Rich Slash Commands (Done)"]
    A --> D["M4-D Search & Export (Done)"]
    B --> E["M4-E Localization & CJK (Done)"]
    C --> F["M4-F Shortcut Rebinding (Done)"]
    D --> F
    F --> G["M4-G Quick-Prompt Window (Done)"]
    B --> H["M4-H Performance Budgets (Done)"]
    B --> I1["M4-I Ph1 Queue & Static Chips (Done)"]
    C --> I1
    B --> J["M4-J Built-in Browser (Edge/Chrome)"]
    I1 --> I2["M4-I Ph2 Interactive Live Chips"]
    J --> I2
    J --> K["M4-K Computer Use & Guided OS Perms"]
```

---

## Track-by-Track Breakdown

### M4-A — Reliability, Crash Recovery & Diagnostics *(Implemented in PR `#3`)*
**Split:** `80% Backend / Infra` · `20% Frontend`

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| Detect unexpected ACP subprocess exit (`exitCode` listener) & trigger seamless auto-reconnect via 3-tier resume + per-provider affinity | Backend | `app/lib/agents/agent_connection.dart`, `app/lib/session/session_controller.dart` |
| Rolling local log files on disk (size-capped rotation under app data dir) | Infra | `app/lib/infra/log_buffer.dart`, `app/lib/infra/app_paths.dart` |
| Redacted **"Copy diagnostics"** bundle (app version, OS, agent versions, capabilities, sanitized recent stderr/protocol events) | Infra + UI | `app/lib/infra/diagnostics_bundle.dart`, `app/lib/ui/features/settings/settings_dialog.dart`, `app/lib/ui/shell/context_panel.dart` |
| Automated live per-agent smoke-test script (connect → prompt → tool call → permission → resume) | Tooling | `scripts/smoke_acp.dart` (opt-in local runner) |

**Customization decisions:**
- Auto-reconnect immediately on crash vs. show an inline *"Agent exited unexpectedly — Reconnect"* bar with optional auto-retry?
- Log retention limit (e.g. 5 × 2 MB rolling files)?

---

### M4-B — Built-in File Previews & Interactive Links *(Implemented in PR `#2`)*
**Split:** `75% Frontend` · `25% Backend / Infra`

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| Clickable `<a>` links in Markdown (`https://` → native OS browser; `file://...#L10-L20` → built-in previewer scrolled to target lines) | Frontend | `app/lib/ui/features/transcript/markdown_view.dart`, `app/lib/infra/platform_browser.dart` |
| Built-in **File Preview** viewer (side pane tab/drawer or modal sheet): syntax-highlighted code with line numbers + target-line highlight, rendered Markdown docs, image viewer with zoom/fit, metadata bar (`Open in editor`, `Reveal in folder`, `Copy path`) | Frontend | `app/lib/ui/features/preview/file_preview_pane.dart` *(new)*, `app/lib/ui/shell/context_panel.dart` |
| Image thumbnail previews on Composer attachments & Transcript prompt cards + 1-click lightbox | Frontend | `app/lib/ui/features/composer/composer_overlays.dart`, `app/lib/ui/features/transcript/transcript_view.dart` |
| Safe async file reader with size cap, binary detection, UTF-8 decoding, and line-range slicing | Infra | `app/lib/infra/file_preview_loader.dart` *(new)* |
| Wire `Changes` tab rows & tool-call file paths to open directly in built-in File Preview (keeping external editor as secondary action) | Frontend | `app/lib/ui/shell/context_panel.dart`, `app/lib/ui/features/transcript/tool_call_row.dart` |

*(Heavy/3D formats like `glTF`/3D remain in **M5 Preview Plugins**.)*

**Customization decisions:**
- Where should clicking a file link open by default: **Right Context Panel (`Preview` view)**, a **resizable overlay drawer**, or a **centered modal sheet**?
- Which file types get rich previews in M4 beyond Code + Markdown + Images (e.g. JSON/YAML formatted view, SVG, PDF external open)?
- Preferred default external editor command override (e.g. `code --goto file:line`, `zed`, system default)?

---

### M4-C — Rich Slash Commands & Workflows *(Implemented in PR `#2`)*
**Split:** `65% Frontend` · `35% Session / Agents`

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| Categorized & fuzzy-ranked `SlashCommandPopover` (**Built-in Commands** vs. **Skills** vs. **Provider Tools**), keyboard category jump, live parameter/usage preview footer | Frontend | `app/lib/ui/features/composer/composer_overlays.dart`, `app/lib/ui/features/composer/composer_bar.dart` |
| First-class composer pills & schemas for key built-ins beyond `/goal`: `/plan`, `/schedule`, `/browser`, `/compact`, `/review`, `/status`, `/mcp`, `/skills`, `/grill-me`, `/teamwork`, `/boost` | Session + Frontend | `app/lib/session/slash_command_catalog.dart` *(new)*, `app/lib/ui/features/composer/composer_bar.dart` |
| Client-side smart routing where helpful (e.g. `/status` opening or echoing live Usage/Session status, `/review` launching `Fork & Review` if desired, `/plan` toggling Plan mode consistently across Antigravity & Codex) | Session + UI | `app/lib/session/session_controller.dart`, `app/lib/ui/shell/app_shell.dart` |
| Clear inline feedback when a slash command is unsupported by the currently active provider (with 1-click suggestion to switch to a provider that supports it) | Frontend | `app/lib/ui/features/composer/composer_bar.dart` |

**Customization decisions:**
- Which commands should behave as **composer mode pills** (like `Goal mode` today) vs. **instant actions** (like `/compact`, `/status`) vs. **dialogs** (like `/review` → `Fork & Review`)?
- Should Polyglot define **client-side universal aliases** (e.g. `/clear`, `/export`, `/fork`, `/switch`) that work identically across Antigravity, Codex, and Custom ACP?

---

### M4-D — Search & Markdown Export *(Implemented in PR `#3`)*
**Split:** `50% Backend (SQLite FTS5)` · `50% Frontend`

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| SQLite `FTS5` virtual table indexing session titles + user/assistant transcript text with automatic sync triggers | Backend / Infra | `app/lib/infra/polyglot_db.dart` |
| In-thread `Ctrl+F` / `⌘F` search bar docked at top of transcript with match counter (`3 / 12`), next/prev jump, and highlight | Frontend | `app/lib/ui/features/transcript/transcript_view.dart`, `app/lib/ui/features/transcript/transcript_search_bar.dart` *(new)* |
| Cross-session search in Sidebar filter & Command Palette (`⌘K` / `Ctrl+K`) returning highlighted snippet matches | Frontend + Services | `app/lib/ui/shell/sidebar.dart`, `app/lib/ui/features/palette/command_palette.dart` |
| Clean Markdown transcript exporter (`.md` file save dialog + "Copy thread as Markdown", optional toggle for thoughts/tool calls/diffs) | Session + Frontend | `app/lib/session/transcript_exporter.dart` *(new)*, `app/lib/ui/shell/app_shell.dart` |

**Customization decisions:**
- Should exported Markdown include collapsed `<details>` blocks for thoughts & tool outputs by default, or clean prose-only with an optional checkbox?

---

### M4-E — Localization (`en` / `zh-Hans`) & CJK Polish *(Implemented)*
**Split:** `85% Frontend` · `15% Services`

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| Enable Flutter `gen-l10n` (`l10n.yaml`, `app_en.arb`, `app_zh.arb`) and extract hardcoded UI copy across shell, composer, settings, approvals, questions, and usage | Frontend | `app/pubspec.yaml`, `app/l10n.yaml`, `app/lib/l10n/*`, `app/lib/ui/**` |
| Language selector in `Settings → Appearance` (`System`, `English`, `简体中文`) persisted in `settings.json` | Services + UI | `app/lib/services/app_settings.dart`, `app/lib/ui/features/settings/settings_dialog.dart` |
| CJK typography & live IME QA (Windows Microsoft Pinyin / macOS Pinyin: Enter commit while composing, Esc cancel candidate list without closing popovers, crisp `Microsoft YaHei UI` / `PingFang SC` fallback metrics) | Frontend | `app/lib/ui/design/polyglot_theme.dart`, `app/lib/ui/features/composer/composer_bar.dart` |

**Customization decisions:**
- Keep technical ACP/provider terms in English inside Chinese UI (e.g. `Review`, `Diff`, `Plan`, `Goal mode`, `Token`) or localize them into Chinese (`审查`, `差异`, `计划`, `目标模式`)?

---

### M4-F — Shortcut Rebinding, Palette & Input Polish *(Implemented)*
**Split:** `70% Frontend` · `30% Services`

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| Persisted custom keybindings map (`commandId → ShortcutDescriptor`) in `settings.json` with conflict detection and Reset-to-default | Services | `app/lib/services/command_registry.dart`, `app/lib/services/app_settings.dart` |
| Keybinding recorder UI in `Settings` (click to record key chord, shows conflict warning) | Frontend | `app/lib/ui/features/settings/settings_dialog.dart` |
| Drag-and-drop files/images onto Composer + clipboard image paste (`Ctrl+V` / `⌘V` screenshots straight into attachment strip) | Frontend + Platform | `app/lib/ui/features/composer/composer_bar.dart`, `app/lib/infra/clipboard_image.dart` *(new)* |

**Customization decisions:**
- Want a dedicated `Shortcuts` tab in Settings or a section inside `Workspace` / `General`?
- Any custom keybinding presets (e.g. VS Code-like vs. Zed-like vs. current Linear/Raycast defaults)?

---

### M4-G — Quick-Prompt Floating Window *(Implemented)*
**Split:** `45% Native Platform` · `55% Frontend`

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| Global OS hotkey registration (`hotkey_manager` or native Win32/macOS channel) + focus-safe show/hide | Platform / Infra | `app/pubspec.yaml`, `app/lib/infra/quick_prompt_hotkey.dart` *(new)* |
| Compact floating Quick-Prompt window / mode targeting the most recent session (or quick workspace/agent picker), streaming inline response, with `Enter`/`Ctrl+Enter` **"Expand to main window"** | Frontend | `app/lib/ui/features/quick_prompt/quick_prompt_window.dart` *(new)* |
| Configurable hotkey & enable toggle in Settings | Services + UI | `app/lib/services/app_settings.dart`, `app/lib/ui/features/settings/settings_dialog.dart` |

**Customization decisions:**
- Preferred default global hotkey (`Alt+Space` on Windows / `⌥Space` on macOS, or `Ctrl+Shift+Space` to avoid PowerToys/Spotlight collisions)?
- Should Quick-Prompt be a **true separate frameless mini-window** (multi-window / native tray) or a **compact always-on-top mode** of the main window when minimized to tray?
- Default target session: **most recent active session**, **new folderless General chat**, or **toggleable in the mini bar**?

---

### M4-H — Performance Budgets & Benchmarks *(Implemented in PR `#8`)*
**Split:** `55% Frontend` · `45% Infra / Session / Testing`

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| Bounded LRU `MarkdownDocumentCache` (`plusparse` ASTs rendered directly via `PlusparseRenderer.renderDocument`), `CodeHighlightSpanCache` (`re_highlight` spans + per-line diff syntax cache), `LocalImageProbeCache` (5 s TTL eliminating sync disk I/O in `build()`), `DataUriImageCache`, and precompiled regexes | Frontend | `app/lib/ui/features/markdown/markdown_perf_cache.dart` *(new)*, `app/lib/ui/features/transcript/markdown_view.dart`, `app/lib/ui/features/preview/code_highlight_bridge.dart` |
| Cached plugin priority sort + 512-entry LRU (including negative misses) + monotonic `revision` in `WebChipPresetRegistry` | Frontend | `app/lib/ui/design/web_chip_presets.dart` |
| Bottom-anchored `CustomScrollView(center, anchor: 1.0)` with O(1) search re-anchoring, `_MemoizedMarkdownBody` row caching, O(1) reveal watermark, search-only `GlobalKey`s, and lazy `_TurnStatsFooter` copy text for 10,000-message transcripts | Frontend | `app/lib/ui/features/transcript/transcript_view.dart` |
| Lazy startup headers (`loadSessionHeaders` + on-demand `loadSessionEntries`), incremental `O(Δ)` `saveSession` + FTS5 delta sync + `PRAGMA synchronous = NORMAL`, leading+trailing 16 ms streaming chunk coalescing, 250 ms mid-turn persist debounce, single-copy `UnmodifiableListView` reducer helpers, and `Expando` snapshot memoization with `O(1)` carry-forward | Infra + Session | `app/lib/infra/polyglot_db.dart`, `app/lib/session/session_controller.dart`, `app/lib/session/session_reducer.dart`, `app/lib/session/transcript_models.dart`, `app/lib/ui/shell/app_shell.dart` |
| ~0% idle CPU: focus + reduce-motion gated `StatusDot`, `TickerMode`-gated & listener-detached collapsed `SidebarPanel`/`ContextPanel` (with lazy first-open mount), and selective `_SessionTitleBarBridge` | Frontend | `app/lib/ui/design/primitives.dart`, `app/lib/ui/shell/sidebar_panel.dart`, `app/lib/ui/shell/context_panel.dart`, `app/lib/ui/shell/app_shell.dart` |
| Automated M4-H performance budget & benchmark suite (`--dart-define=PERF_REPORT=true` telemetry) | Tests | `app/test/perf/m4_h_performance_budgets_test.dart` *(new)* |

---

### M4-I — Prompt Queuing, Instant Send & Website Chips *(Phase 1 Merged in PR `#5`; Phase 2 Implemented in Extended M4-I PR)*
**Split:** `60% Frontend` · `40% Session / ACP`

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| **Phase 1 (Done in PR `#5`) — Prompt Queuing (`Enter` while busy):** keep Composer & Focused Composer Mode fully editable during active turns (including `@` mentions, attachments, and `/` commands); enqueue into a per-session FIFO queue with docked `PromptQueueTray` (`Queued (N)`) supporting edit, reorder, remove, and promote-to-send | Session + Frontend | `app/lib/session/session_controller.dart`, `app/lib/session/session_reducer.dart`, `app/lib/session/transcript_models.dart`, `app/lib/ui/features/composer/prompt_queue_tray.dart`, `app/lib/ui/features/composer/composer_bar.dart`, `app/lib/ui/features/composer/composer_focus_dialog.dart` |
| **Phase 1 (Done in PR `#5`) — Safe auto-drain & opt-in persistence:** dequeue automatically only on clean `StopReason.endTurn`; pause queue on `cancelled` / error / pending approval or question with 1-click `Resume queue`, plus opt-in SQLite queue persistence (`queued_prompts_json`, restored paused) | Session + Infra | `app/lib/session/session_controller.dart`, `app/lib/session/session_reducer.dart`, `app/lib/infra/polyglot_db.dart` |
| **Phase 1 (Done in PR `#5`) — Instant Prompt Sending (`Ctrl+Enter` / ⚡ Steer & Send):** pluggable `SessionCapabilities.steer` + `AcpClient.steerPrompt` + `AgentAdapter.supportsNativeSteer`/`tryNativeSteer` hook, with universal ACP fallback (`session/cancel` → bounded settle guard with turn-generation protection → immediate `session/prompt` preserving partial transcript/tool context) | ACP + Agents + Session + Frontend | `packages/acp/lib/src/protocol_types.dart`, `packages/acp/lib/src/acp_client.dart`, `app/lib/agents/agent_adapter.dart`, `app/lib/session/session_controller.dart`, `app/lib/ui/features/composer/composer_bar.dart` |
| **Phase 1 (Done in PR `#5`) — Pluggable Static Website Chip Hub (`WebChipPresetRegistry`):** plugin-like `WebChipPresetPlugin` registry (`register`/`unregister`, priority ordering, per-plugin toggles, user custom URL pattern rule plugins) layered over `WebsiteFavicon` with bundled crisp brand SVGs (`WebChipBrandIcons`), 26 built-in presets, plus `Settings → Web Chips` live preview & custom rule UI | Frontend + Services | `app/lib/ui/design/web_chip_presets.dart`, `app/lib/ui/design/web_chip_brand_icons.dart`, `app/lib/ui/features/settings/web_chips_settings_tab.dart`, `app/lib/ui/features/transcript/markdown_view.dart`, `app/lib/ui/features/transcript/tool_call_row.dart`, `app/lib/services/app_settings.dart` |
| **Phase 2 (Implemented — Extended M4-I PR) — Interactive Live Website Chips & Rich Cards:** pluggable `WebChipLiveService` + `WebChipLiveEnricherPlugin` (`GitHubLiveChipEnricher`, `PubDevLiveChipEnricher`, `NpmLiveChipEnricher`, `ArxivLiveChipEnricher`, `AuthenticatedWebPageEnricher`) + anchored `WebChipInteractiveCard` popover (live status pills, metrics, auth provenance, 1-click Built-in Browser sign-in, `Copy URL`/`Copy MD`, `Ask Agent`) | Services + Frontend | `app/lib/services/web_chip_live_service.dart`, `app/lib/ui/features/transcript/web_chip_interactive_card.dart`, `app/lib/ui/features/transcript/markdown_view.dart`, `app/lib/ui/features/transcript/tool_call_row.dart` |

**Resolved Phase-1 customization architecture:**
- Busy-state submit keybinding defaults to `Enter` = Queue / `Ctrl+Enter` (`⌘+Enter`) = Interrupt & Send and is swappable in `Settings → Workspace`.
- Prompt queues default to ephemeral in-memory per live session, with an opt-in `Persist` toggle in `Settings → Workspace` backed by SQLite (restored safely paused).
- 25+ top developer/research/design/media sites ship with bundled crisp SVGs (`WebChipBrandIcons`) layered with `WebsiteFavicon` (`Live + Bundled` default, switchable to `Bundled SVGs` or `Monochrome`), per-plugin toggles, and user custom URL rules in `Settings → Web Chips`.

---

### M4-J — Built-in Browser & Consented Edge/Chrome Integration *(Implemented — Extended M4-I PR)*
**Split:** `45% Frontend` · `55% Infra / Platform / MCP`  
**Deep-Dive Spec:** [m4-browser-interactive-chips-and-computer-use.md](m4-browser-interactive-chips-and-computer-use.md)

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| Embedded native desktop browser pane (`flutter_inappwebview`: WebView2 on Windows, WKWebView on macOS) docked in Right Context Panel (`Preview` / `Browser`) with persistent profile (`<appDataDir>/browser_profile/`), tab strip, and `CookieManager` | Frontend + Infra | `app/lib/ui/features/browser/browser_pane.dart` *(new)*, `app/lib/services/browser_session_service.dart` *(new)*, `app/lib/ui/shell/context_panel.dart` |
| Explicit-consent **Microsoft Edge & Google Chrome Profile Importer** (`Local State` profile picker, `Bookmarks` JSON, read-only SQLite snapshot copy of `History` to handle active file locks — zero raw disk cookie decryption due to Windows App-Bound Encryption) | Infra + UI | `app/lib/infra/chromium_profile_importer.dart` *(new)*, `app/lib/ui/features/settings/browser_settings_tab.dart` *(new)* |
| Sanctioned live session auth reuse: **(a)** Chrome `chrome://inspect/#remote-debugging` (`--autoConnect`) & Edge CDP debug-profile launcher; **(b)** optional per-domain open-source MV3 Companion Extension over Native Messaging (`stdio`) | Infra + Extension | `app/lib/infra/cdp_browser_bridge.dart` *(new)*, `extensions/polyglot-browser-bridge/` *(new)* |
| Loopback **`PolyglotBrowserMcpServer`** (`127.0.0.1:0` + Bearer token) equipping Antigravity, Codex, Grok & Custom ACP agents with gated browser navigation, DOM/accessibility snapshots, and screenshots | Infra + Session | `app/lib/infra/polyglot_browser_mcp_server.dart` *(new)*, `app/lib/session/session_controller.dart` |

---

### M4-K — Cross-Platform Computer Use & Guided OS Permissions *(Baseline in PR `#7`, Safety/Tier-2 Hardening in PR `#12`, Backend Pivot in Follow-Up PR C)*
**Split:** `35% Frontend / Onboarding` · `65% Infra / Gateway / Native Overlays / MCP`  
**Deep-Dive Specs:** [m4-browser-interactive-chips-and-computer-use.md](m4-browser-interactive-chips-and-computer-use.md) · [m4-jk-hardening-and-followups.md](m4-jk-hardening-and-followups.md)

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| **Hybrid Accessibility + Vision Engine & 3 First-Class Third-Party CU Presets:** zero-install built-in `ComputerUseEngine` baseline (shipped in PR `#7`/`#12`) evolving in **Follow-Up PR C** into a shared lazy `stdio`-MCP proxy with 3 first-class built-in presets (**`Terminator`** on Windows, **`Peekaboo`** on macOS, **`CUA`** cross-platform background/sandbox) plus Custom `stdio` MCP — avoiding bespoke Rust/Swift accessibility daemons | Infra + Platform | `app/lib/infra/computer_use_engine.dart`, `app/lib/infra/cu_stdio_mcp_proxy.dart`, `app/lib/infra/cu_backend_presets.dart`, `app/lib/services/computer_use_service.dart` |
| **Guided OS Permission & Elevated Access Wizard:** live OS readiness probes; **Windows Tier 1** (instant, zero-UAC non-admin apps) + **Tier 2** (auditable script installing locally signed `%ProgramFiles%\Polyglot\polyglot-cu-helper.exe` with `uiAccess="true"` to cross UIPI cleanly, auto-dispatched in PR `#12`); **macOS** TCC deep-links (`Accessibility`, `Screen Recording`), stale ad-hoc signature detector, and personal Keychain signing guide | Platform + Frontend | `app/lib/ui/features/settings/computer_use_settings_tab.dart`, `scripts/setup_windows_uiaccess.ps1` |
| **Loopback `PolyglotComputerUseMcpServer` & Safety Controls:** normalized Computer Use MCP gateway for all ACP agents, native click-through active-screen border overlay (Win32 layered window / macOS `NSWindow`), per-app denylist, approval/XPIA controls, active-only OS-global kill-switch (`Ctrl+Alt+Shift+Esc` / `⌃⌥⇧Esc`), and physical mouse-move auto-pause | Infra + Native + UI | `app/lib/infra/polyglot_cu_mcp_server.dart`, `app/lib/infra/computer_use_safety.dart`, `app/windows/runner/flutter_window.cpp`, `app/macos/Runner/MainFlutterWindow.swift` |

---

## Suggested Customization Workflow After `v0.3.0-pre.1`

Once `v0.3.0-pre.1` is published, we can run `/grill-me` on the tracks you want first (for example: **M4-B File Previews + M4-C Rich Slash Commands** together, or **M4-A Reliability** first) to lock down all the personal preference choices above before writing code.
