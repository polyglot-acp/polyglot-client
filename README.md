# Polyglot

A native, cross-platform desktop client for **ACP (Agent Client Protocol)** coding agents. Built in Flutter with a pure-Dart ACP protocol layer, WAL-mode SQLite persistence, and a calm Aerospace Flight-Manual UI.

> **Status:** `v1.0.0-rc.7` (**M4 Personal v1.0** + **M4.5 Worktrees & Cross-Session APIs** + **M5 Godot 3D Desktop Pet** + **120Hz Embedded CEF 149 Browser** release candidate).
> See [docs/ROADMAP.md](docs/ROADMAP.md), [docs/architecture.md](docs/architecture.md), and [CHANGELOG.md](CHANGELOG.md).

## Highlights (`v1.0.0-rc.7`)

- **Multi-provider ACP workbench:** First-class support for **Google Antigravity** (`agy acp`, Google Account or custom Gemini API key/endpoint), **OpenAI Codex** (`@agentclientprotocol/codex-acp`), **Grok Build**, and any **Custom ACP** server, with per-agent preference persistence (model, approval level, thinking effort), per-provider session affinity, delta handoffs, universal Bypass permissions mode, and 1-click `Fork & Review`.
- **Preview Plugin Hub, Worktrees & Cross-Session Collaboration:** Inline `Review` + `Preview` tab (`re_editor` + `re_highlight` + `diff_view`, `gpt_markdown` + `mermaid_flutter` + HTML, `photo_zoom` + `flutter_svg` Lightbox), offset-preserving live Markdown composer with Focused Mode (`Ctrl+Shift+E`), Git worktree-aware **Projects** sidebar, `@`-session references, turn **Quote & Comment**, and loopback REST + `polyglot_app` MCP read/search APIs.
- **Non-blocking Prompt Queue, Instant Send & Hot-Swappable Website Chips:** Keep composing while busy (`Enter` queues into a reorderable FIFO tray, `Ctrl+Enter` steers/interrupts), paired with 26 built-in website presets, self-hosted domain aliases, hot-swappable YAML style & action plugins + batch **Import Suite** support with custom SVG icons, and live interactive inline cards.
- **Workflows, Centralized Skills Hub, Search & Export:** Grouped `/` slash picker (`/goal`, `/plan`, `/review`, `/export`, …), dedicated Schedule (`TIMER`/`CRON`) tool cards, federated `~/.polyglot/skills/` Hub with 3-tier Compat Layer, SQLite FTS5 cross-session & `Ctrl+F`/`⌘F` in-thread search, and GFM Markdown transcript export.
- **Floating Quick-Prompt, Unified Settings, Full Localization & Reliability:** Global OS hotkey (`Alt+Space` / `⌥Space`) launching a frameless translucent floating Quick-Prompt window with live turn status, unified left-rail Aerospace Settings, custom shortcut rebinding, drag-and-drop + clipboard image paste, complete `en` / `zh-Hans` localization (1,051+ keys) with CJK IME guards, automatic 1-retry crash recovery, rolling disk logs, and redacted diagnostics bundles.
- **120Hz Embedded CEF 149 Side-Panel Browser & Pluggable Computer Use (Opt-In Loopback MCP):** Zero-copy embedded CEF 149 side-panel `Browser` tab (`CefBrowserEngine` + native CDP + live OSR SSO popups, SwiftPM on macOS) alongside `@playwright/mcp` & `chrome-devtools-mcp`, consented Edge/Chrome profile/bookmarks/history import, and 11-tool `PolyglotBrowserMcpServer`, plus hardened `PolyglotComputerUseMcpServer` with 3 pluggable `stdio` MCP presets (**Terminator**, **Peekaboo**, **CUA**), Windows Tier-2 `uiAccess` & Per-Monitor V2 DPI support, guided Windows/macOS OS permission wizards, foreground denylist, XPIA framing, active-only OS-global kill-switch (`Ctrl+Alt+Shift+Esc` / `⌃⌥⇧Esc`), native click-through active border overlay, and physical mouse-takeover auto-pause.
- **M5 Transparent 3D Godot Desktop Pet (`pet_runtime/`):** Optional separate Godot 4.7 desktop companion synced via bidirectional NDJSON IPC (`PetRuntimeService` & `PetStateAggregator`), supporting `.pet.zip`/VRM packs, companion props & shaders, pluggable `.gd` Status HUDs, spatial Quick-Prompt anchoring, inline approvals, file drop forwarding, 0–200% continuous scaling, and idle physics/FPS throttling.
- **Verified M4-H Performance Budgets:** Bounded LRU Markdown AST & syntax-highlight caches, `O(1)` bottom-anchored 10,000-message transcripts, lazy cold SQLite headers (`< 10 ms`) + incremental `O(Δ)` saves, 16 ms streaming chunk coalescing, and verified `~0%` idle CPU.

## Architecture

- **Pure-Dart ACP package (`packages/acp/`):** NDJSON JSON-RPC 2.0 transport, typed session updates, permissions, auth, and form/URL elicitations with zero Flutter imports.
- **Flutter desktop host (`app/`):** Layered `infra/` → `agents/` → `session/` → `services/` → `ui/` architecture with plain Flutter state (`ChangeNotifier` / `ValueNotifier`). See [docs/architecture.md](docs/architecture.md) and [docs/UI_SPEC.md](docs/UI_SPEC.md).
- **Godot pet runtime (`pet_runtime/`):** Optional separate Godot 4.7 process fed by Polyglot's bidirectional IPC & agent-state aggregator so the core app stays lightweight with ~0% idle CPU.

## Folder Layout

```text
polyglot/
├── packages/acp/     # Pure-Dart ACP JSON-RPC 2.0 transport & protocol models
├── app/              # Flutter desktop app (Windows / macOS / Linux, package: polyglot)
├── docs/             # Architecture, UI spec, roadmap, and ADRs
├── pet_runtime/      # Godot 4.7 transparent 3D desktop pet runtime (M5)
└── scripts/          # Platform setup helper scripts
```

## Toolchain & Prerequisites

| Tool | Version / Notes |
| :--- | :--- |
| **Flutter** | Stable `3.50+` (Dart `3.14+`) |
| **Antigravity CLI (`agy`)** | `1.5+` (optional; auto-detected) |
| **Codex ACP (`npx`)** | `@agentclientprotocol/codex-acp` (optional; browser/device-code OAuth or API key) |
| **Windows** | Enable Windows Developer Mode (needed for Flutter desktop plugins) |
| **macOS** | Pre-release `.dmg` builds are ad-hoc signed with App Sandbox disabled; run `xattr -dr com.apple.quarantine /Applications/polyglot.app` after copying |

## Running & Building

```powershell
# 1. Verify pure-Dart ACP package
cd packages/acp
dart pub get
dart analyze --fatal-infos
dart test

# 2. Run or build the Flutter desktop app
cd ../../app
flutter pub get
flutter analyze
flutter test
flutter run -d windows        # or -d macos
flutter build windows --release
```

## License

Licensed under the [Apache License, Version 2.0](LICENSE).
See [NOTICE](NOTICE) and [THIRD_PARTY_LICENSES.txt](THIRD_PARTY_LICENSES.txt) for bundled third-party font, icon, and runtime attributions as well as trademark disclaimers.
