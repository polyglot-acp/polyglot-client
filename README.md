# Polyglot

A native, cross-platform desktop client for **ACP (Agent Client Protocol)** coding agents. Built in Flutter with a pure-Dart ACP protocol layer, WAL-mode SQLite persistence, and a calm Aerospace Flight-Manual UI.

> **Status:** `v1.0.0-rc.6` (**M4 Personal v1.0** release candidate — `M4-A` through `M4-K` plus Projects folders, Local Control REST+MCP API, and macOS polish complete).
> See [docs/ROADMAP.md](docs/ROADMAP.md), [docs/plans/m4-roadmap-map.md](docs/plans/m4-roadmap-map.md), [docs/plans/m4-jk-hardening-and-followups.md](docs/plans/m4-jk-hardening-and-followups.md), and [CHANGELOG.md](CHANGELOG.md).

## Highlights (`v1.0.0-rc.6`)

- **Multi-provider ACP workbench:** First-class support for **Google Antigravity** (`agy acp`), **OpenAI Codex** (`@agentclientprotocol/codex-acp`), **Grok Build**, and any **Custom ACP** server, with per-provider session affinity, delta handoffs, universal Bypass permissions mode, and 1-click `Fork & Review`.
- **Preview Plugin Hub & Unified Rich Markdown:** Inline `Review` + `Preview` tab (`re_editor` + `re_highlight` + `diff_view`, `gpt_markdown` + `mermaid_flutter` + HTML, `photo_zoom` + `flutter_svg` Lightbox), offset-preserving live Markdown composer with Focused Mode (`Ctrl+Shift+E`), and external editor presets.
- **Non-blocking Prompt Queue, Instant Send & Interactive Website Chips:** Keep composing while busy (`Enter` queues into a reorderable FIFO tray, `Ctrl+Enter` steers/interrupts), paired with 26 pluggable website presets, self-hosted domain aliases (`GitLab`, `GitHub Enterprise`, `Bitbucket Server`, `Codeberg/Forgejo/Gitea`, `Jira`), bundled frame-0 brand SVGs, and live interactive popover cards (`GitHub`, `pub.dev`, `npm`, `arXiv`, cookie-authenticated pages).
- **Workflows, Centralized Skills Hub, Search & Export:** Grouped `/` slash picker (`/goal`, `/plan`, `/review`, `/export`, …), federated `~/.polyglot/skills/` Hub with 3-tier Compat Layer, SQLite FTS5 cross-session & `Ctrl+F`/`⌘F` in-thread search, and GFM Markdown transcript export.
- **Floating Quick-Prompt, Unified Settings, Localization & Reliability:** Global OS hotkey (`Alt+Space` / `⌥Space`) launching a redesigned frameless translucent floating Quick-Prompt window (isolated child process on Windows, non-activating transparent `NSPanel` on macOS), unified left-rail Aerospace Settings, custom shortcut rebinding, drag-and-drop + clipboard image paste, `en` / `zh-Hans` localization with CJK IME guards, automatic 1-retry crash recovery, rolling disk logs, and redacted diagnostics bundles.
- **Unified Side-Panel Browser & Pluggable Computer Use (Opt-In Loopback MCP):** Docked multi-tab Chromium CDP side-panel `Browser` tab (`ManagedCdpBrowserEngine`, `Page.startScreencast`, `@playwright/mcp` & `chrome-devtools-mcp` zero-popup sharing, consented Edge/Chrome profile/bookmarks/history import, and 11-tool `PolyglotBrowserMcpServer`), plus hardened `PolyglotComputerUseMcpServer` with 3 pluggable `stdio` MCP presets (**Terminator**, **Peekaboo**, **CUA**), Windows Tier-2 `uiAccess` `SendInput` auto-dispatch, guided Windows/macOS OS permission wizards, foreground denylist, XPIA framing, active-only OS-global kill-switch (`Ctrl+Alt+Shift+Esc` / `⌃⌥⇧Esc`), native click-through active border overlay, and physical mouse-takeover auto-pause.
- **Verified M4-H Performance Budgets:** Bounded LRU Markdown AST & syntax-highlight caches, `O(1)` bottom-anchored 10,000-message transcripts, lazy cold SQLite headers (`< 10 ms`) + incremental `O(Δ)` saves, 16 ms streaming chunk coalescing, and verified `~0%` idle CPU.

## Architecture

- **Pure-Dart ACP package (`packages/acp/`):** NDJSON JSON-RPC 2.0 transport, typed session updates, permissions, auth, and form/URL elicitations with zero Flutter imports.
- **Flutter desktop host (`app/`):** Layered `infra/` → `agents/` → `session/` → `services/` → `ui/` architecture with plain Flutter state (`ChangeNotifier` / `ValueNotifier`). See [docs/architecture.md](docs/architecture.md) and [docs/UI_SPEC.md](docs/UI_SPEC.md).
- **Godot pet runtime (`pet_runtime/`):** Optional separate process (planned for **M5**) fed by Polyglot's internal agent-state event bus so the core app stays lightweight with ~0% idle CPU.

## Folder Layout

```text
polyglot/
├── packages/acp/     # Pure-Dart ACP JSON-RPC 2.0 transport & protocol models
├── app/              # Flutter desktop app (Windows / macOS / Linux, package: polyglot)
├── docs/             # Architecture, UI spec, roadmap, ADRs, and milestone plans
├── pet_runtime/      # Minimal Godot 4 scaffold for M5 optional pet runtime
└── plugins/          # Future M5 data-only plugin bundles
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
