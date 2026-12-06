# Polyglot M4 (`Personal v1.0`) Detailed Map

> **Purpose:** Break M4 down into independent, reviewable tracks with clear **Frontend vs. Backend/Platform** ownership, touched modules, dependencies, and **customization decisions** to resolve before building each track.
>
> **Deep-Dive Blueprint:** See [m4-architecture-and-provider-gap.md](m4-architecture-and-provider-gap.md) for the approved **Preview Plugin Hub**, researched package stack, unified Markdown/Composer engine, empirical provider capability gap matrix (`agy` vs `codex-acp` vs `grok`), and **Centralized Skills Hub**.

---

## Executive Summary

M4 turns Polyglot from a capable multi-provider workbench (`v0.3.0-pre.1`) into a **rock-solid, customizable daily driver** on Windows and macOS.

- **Overall split:** ~**60% Frontend / UI** · ~**40% Backend / Infra / Native Platform** (after pulling Built-in File Previews and Rich Slash Commands into M4 alongside the original M4 roadmap items).
- **Planned delivery order:** **B+C** *(Done in PR `#2`)* → **A+D** *(Done in PR `#3`: Reliability, Crash Recovery, Diagnostics + FTS5 Search & Export)* → **E+F+G+I** *(Localization/CJK, Shortcuts/Clipboard Paste, Quick-Prompt Window, Prompt Queue/Instant Send & Website Chips)* → **H** *(10k-message Performance Budgets & AST caching)*.

```mermaid
flowchart LR
    A["M4-A Reliability & Diagnostics (Done)"] --> B["M4-B Built-in File Previews (Done)"]
    A --> C["M4-C Rich Slash Commands (Done)"]
    A --> D["M4-D Search & Export (Done)"]
    B --> E["M4-E Localization & CJK"]
    C --> F["M4-F Shortcut Rebinding & Palette"]
    D --> F
    F --> G["M4-G Quick-Prompt Window"]
    B --> H["M4-H Performance Budgets"]
    B --> I["M4-I Prompt Queue & Website Chips"]
    C --> I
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

### M4-H — Performance Budgets & Benchmarks
**Split:** `60% Frontend` · `40% Infra / Testing`

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| Cache parsed Markdown ASTs & highlighted code `TextSpan`s per immutable `AssistantMessageEntry` (only re-parse the active streaming tail) | Frontend | `app/lib/ui/features/transcript/markdown_view.dart` |
| Measure & enforce 10k-message transcript scroll at 60 fps (`ListView.builder` item stability, `RepaintBoundary` per entry), startup < 1 s, idle CPU ≈ 0% | Frontend + Tests | `app/lib/ui/features/transcript/transcript_view.dart`, `app/test/perf/` *(new)* |

---

### M4-I — Prompt Queuing, Instant Send & Built-in Website Chips *(Planned — Build Later)*
**Split:** `60% Frontend` · `40% Session / ACP`

| Scope | Layer | Target Files |
| :--- | :--- | :--- |
| **Prompt Queuing (`Enter` while busy):** keep Composer & Focused Composer Mode fully editable during active turns (including `@` mentions, attachments, and `/` commands); enqueue into a per-session in-memory FIFO queue with a docked tray (`Queued (N)`) supporting edit, reorder, remove, and promote-to-send | Session + Frontend | `app/lib/session/session_controller.dart`, `app/lib/session/session_reducer.dart`, `app/lib/ui/features/composer/composer_bar.dart`, `app/lib/ui/features/composer/composer_focus_dialog.dart` |
| **Safe auto-drain rules:** dequeue automatically only on clean `StopReason.endTurn`; pause queue on `cancelled` / error / pending approval or question so queued prompts never fire blindly into a broken turn, with a 1-click `Resume queue` action | Session | `app/lib/session/session_controller.dart` |
| **Instant Prompt Sending (`Ctrl+Enter` / ⚡ Steer & Send):** probe provider capabilities for native mid-turn steer RPC (`supportsNativeSteer` adapter hook), with universal ACP fallback (`session/cancel` → await active turn settle with timeout guard → immediate `session/prompt` preserving partial transcript/tool context) | ACP + Session + Frontend | `packages/acp/lib/src/acp_client.dart`, `app/lib/agents/agent_adapter.dart`, `app/lib/session/session_controller.dart`, `app/lib/ui/features/composer/composer_bar.dart` |
| **Built-in Website Chip Preset Registry (`WebChipPresetRegistry`):** pure local URI matcher registry layered on top of `WebsiteFavicon` for zero-latency semantic labels & badges — **Code Hosting** (GitHub PR/Issue/Commit/Blob+lines, GitLab, Bitbucket, Codeberg, Hugging Face), **Registries & Docs** (pub.dev, npm, PyPI, crates.io, pkg.go.dev, MDN, Flutter/Dart docs, RFC/IETF), **Research & Q&A** (arXiv, Stack Overflow/SE, Wikipedia, Hacker News), **Social & Media** (X/Twitter `@handle · Post`, Reddit `r/sub`, YouTube + `@timestamp`), **Design & PM** (Figma Design/FigJam/Slides, Linear/Jira ticket pills, Notion UUID-stripped titles, Google Docs/Sheets/Slides), and **Major News** slug cleanup | Frontend | `app/lib/ui/design/web_chip_presets.dart` *(new)*, `app/lib/ui/features/transcript/markdown_view.dart`, `app/lib/ui/features/transcript/tool_call_row.dart` |

**Customization decisions:**
- Confirm default busy-state keybindings (`Enter` = Queue vs `Ctrl+Enter` = Interrupt & Send, or swappable in `Settings → Workspace`).
- Decide whether queued items should remain strictly ephemeral in-memory per live session or also persist across restarts in SQLite.
- Pick which top websites get bundled crisp monochrome/brand SVGs for frame-0 offline paint vs relying purely on cached `WebsiteFavicon`.

---

## Suggested Customization Workflow After `v0.3.0-pre.1`

Once `v0.3.0-pre.1` is published, we can run `/grill-me` on the tracks you want first (for example: **M4-B File Previews + M4-C Rich Slash Commands** together, or **M4-A Reliability** first) to lock down all the personal preference choices above before writing code.
