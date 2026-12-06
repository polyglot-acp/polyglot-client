# Polyglot M4 Architecture & Provider Capability Gap Spec

> **Status:** Phase 1 & Phase 2 Implemented (PR `#2`); Phase 3 (`M4-I` Phase 1) Completed (PR `#5`); Phase 4 (`M4-I` Phase 2, `M4-J`, `M4-K`) Planned in [m4-browser-interactive-chips-and-computer-use.md](m4-browser-interactive-chips-and-computer-use.md)  
> **Figma Reference:** [M4-B & M4-C Visual Specs](https://www.figma.com/design/5rMMUrca0jIubdhIAQBF2Z?node-id=85-150)  
> **Empirical Baselines Audited:** `agy 1.5.25`, `@agentclientprotocol/codex-acp 2.13.0`, `grok 1.0.104`

---

## 1. Pluggable File Preview Hub (`PreviewPluginRegistry`)

### 1.1 Architecture
Instead of hardcoding format checks inside `ContextPanel`, Polyglot routes all file previews, clickable `file://` links, tool-call outputs, and attachment clicks through a central plugin registry:

```
File / Link / Diff / Attachment
        │
        ▼
FilePreviewDescriptor (path, mimeType, extension, bytes/text, lineRange, diffBase)
        │
        ▼
PreviewPluginRegistry.resolve(descriptor)
  ├── Primary Plugin (highest priority or user override in Settings)
  └── Alternate Plugins (exposed automatically as a segmented switcher pill in the Preview header)
```

- **Contract (`FilePreviewPlugin`):**
  - `id`: stable identifier (`code-editor`, `markdown`, `image-media`, future: `pdf`, `json-tree`, `csv-table`, `notebook`).
  - `displayName` & `icon`: shown in the Preview header switcher and Settings → Workspace defaults.
  - `defaultSurface`: `sidePane` (code, markdown, SVG, diffs) vs `lightboxModal` (images) vs `both`.
  - `matchPriority(FilePreviewDescriptor)`: returns `0` (unsupported) or priority `1..100` based on MIME type, file extension, and magic-byte sniffing.
  - `supportsEdit` / `supportsDiff`: advertises optional write-back (`Ctrl/Cmd+S`, revert) and diff sub-views.
- **Multi-Plugin Switching:**
  - `.md` matches `Markdown` (priority 100) + `Code & Diff` (priority 50) → header renders `Rendered | Code | Diff`.
  - `.svg` matches `Image / SVG` (priority 100) + `Code & Diff` (priority 50) → header renders `Visual | Code | Diff`.
  - Code/text files match `Code & Diff` (priority 90) → header renders `Code | Diff` (when a baseline diff exists or git HEAD differs).

### 1.2 Phase-1 Plugin Stack (Researched, Pure Dart/Flutter, Windows & macOS CI Safe)

| Plugin | Packages | Capabilities | Replaces Hand-Rolled Code |
|---|---|---|---|
| **Code Viewer / Editor + Diff** | `re_editor ^0.10.0` + `re_highlight ^0.0.3` + `diff_view ^0.4.0` *(evaluating `diffine ^1.0.0` for editable diff)* | 180+ highlight.js languages, custom line-number gutters, `#Lstart-Lend` focus band & jump, read-only & full editing with undo/redo/save/find-replace, JetBrains-style side-by-side & unified diff with ribbons, synced scroll, unchanged folding, intraline word highlights | Replaces hand-rolled `app/lib/ui/features/review/diff_view.dart` (676 LOC basic LCS without syntax highlighting or side-by-side) across **Preview**, **Review**, and **Changes** |
| **Rich Markdown Viewer** | `gpt_markdown ^1.4.1` + `mermaid_flutter ^0.8.0` + `flutter_widget_from_html_core ^0.17.4` + `re_highlight ^0.0.3` | Streaming-safe GFM (tables, alerts, footnotes, task lists), inline & display **LaTeX math**, **28 native Mermaid & process graph types** (flowchart, sequence, state, class, ER, Gantt, timeline, C4, architecture, Kanban, XY/Sankey via pure-Dart `CustomPainter`, zero WebView), safe **HTML rendering** (`<details>`, `<summary>`, `<table>`, `<kbd>`, inline styles), clickable `file://#L` & `https://` links | Replaces hand-rolled `app/lib/ui/features/transcript/markdown_view.dart` (518 LOC basic parser lacking links, syntax highlighting, LaTeX, Mermaid, and HTML) |
| **Picture & Vector Viewer** | `photo_zoom ^1.2.4` *(or `extended_image ^10.1.0`)* + `flutter_svg ^2.0.17` | Cursor-anchored desktop mouse-wheel zoom, drag pan, rotate, `Fit` / `100%` / `±`, animated GIF/WebP, SVG dark/light/checkerboard background toggle, file metadata (dimensions/size), multi-attachment filmstrip gallery in centered Lightbox modal & side pane | New first-class media pipeline replacing filename-only attachment pills |

### 1.3 External Editor & Link Handling
- Clickable links in `PolyglotMarkdownRenderer`:
  - `file://...` (with optional `#L234` or `#L234-L246`) → resolves workspace-relative or absolute path and opens in the Preview Plugin Hub (or external editor if configured in `Settings → Workspace`).
  - `https://` / `http://` → opens safely in system browser.
- Configurable External Editor in `Settings → Workspace`:
  - Presets: **VS Code** (`code --goto "{file}:{line}"`), **Cursor** (`cursor --goto "{file}:{line}"`), **Zed** (`zed "{file}:{line}"`), **System default**, and **Custom command template**.

---

## 2. Unified Markdown Engine Across Output, Preview & Composer

One shared **`PolyglotMarkdownRenderer`** widget powers four surfaces with Polyglot's Aerospace typography (`Newsreader` headings, `Inter` prose, `JetBrainsMono` code):

1. **Agent Transcript Output** (live token streaming, hidden HTML protocol comments `<!-- GOAL_* -->`, clickable `file://` chips, LaTeX, Mermaid, HTML, highlighted code fences).
2. **User Prompt Bubbles** (clean rendered Markdown for formatted prompts, lists, and code snippets).
3. **Markdown Preview Plugin** (full workspace `.md` rendering + `Rendered | Code | Diff` plugin switching).
4. **Composer Input (`ComposerBar`)**:
   - Uses an offset-preserving **`MarkdownTextEditingController`** (1:1 character index mapping so desktop selection, undo, CJK IME composition, `/` slash triggers, and `@` mention offsets never desync).
   - Styles `# headings`, `**bold**`, `*italic*`, `` `inline code` ``, ` ```code fences``` `, `> quotes`, `- lists`, `$math$`, `[links](url)`, `/commands`, and `@mentions` live while typing.
   - Desktop shortcuts: `Ctrl/Cmd+B` (bold), `Ctrl/Cmd+I` (italic), `Ctrl/Cmd+E` (inline code), `Ctrl/Cmd+K` (insert link / paste URL onto selection), smart list continuation on `Shift+Enter`, auto-closing backtick/fence pairs.
   - Compact **`Write | Preview`** toggle rendering the draft through `PolyglotMarkdownRenderer` before sending.

---

## 3. Empirical Provider Capability Gap Matrix

Directly verified from live `agent_capabilities_cache` snapshots and installed binaries (`agy 1.5.25`, `@agentclientprotocol/codex-acp 2.13.0`, `grok 1.0.104`):

| Feature / Workflow | Antigravity (`agy 1.5.25`) | Codex (`codex-acp 2.13.0`) | Grok (`1.0.104`) | Polyglot Unified Rewiring |
|---|---|---|---|---|
| **Autonomous `/goal`** | Native `/goal <task>` + `<!-- GOAL_COMPLETE \| GOAL_CANCELLED -->` sentinels | **Native `/goal [<objective>\|clear\|pause\|resume]`** + AIR `_session/goal` control RPC + `ThreadGoalSnapshot` (`active`, `paused`, `blocked`, `complete`, `limited`, `tokenBudget`, `tokensUsed`, `timeUsedSeconds`) | **Native `/goal <objective> [--budget <tokens>] \| status \| pause \| resume \| clear`** | **Near-native across all 3:** unify `Goal mode` composer pill across every provider advertising `goal`; add Codex AIR `_session/goal` RPC support in `packages/acp` + live Goal control strip (`Pause / Resume / Clear` + budget/elapsed telemetry) |
| **Planning `/plan`** | Native mode `plan` + `/plan` | Native `collaboration_mode=plan` + `/plan` (**strictly no arguments** — `/plan <task>` errors with usage message!) | `/design` + `/execute-plan` | **Cross-provider `/plan <task>` bridge:** on Codex, set `collaboration_mode=plan` first then submit `<task>` as the turn prompt; on Antigravity set `mode=plan`; on Grok/custom prepend structured plan instruction |
| **Code Review `/review`** | `_meta.antigravity.autoReview` (no native `/review`) | Native `/review [instructions]`, `/review-branch <branch>`, `/review-commit <sha>` | Native `/review [--main\|--local\|--branch\|--pr]` + `/code-review` | Native pass-through on Codex/Grok; route to Fork & Review / diff review on Antigravity |
| **Context `/compact`** | Native `/compact` | Native `/compact` | Native `/compact` | Universal built-in workflow |
| **Browser `/browser`** | Native `/browser` | Not supported | Not supported | Show calm provider-switch hint (`Switch to Antigravity →`) when invoked on non-supporting providers |
| **Scheduled `/schedule` / `/loop`** | Native `/schedule` | Local `~/.codex/automations` only (not ACP slash) | Native `/loop [interval] <prompt>` | Map `/schedule` ↔ `/loop` transparently where supported; show switch hint otherwise |
| **Session `systemPrompt`** | `_meta.antigravity.systemPrompt.append: true` | `sessionCapabilities.systemPrompt: {}` (native ACP parameter) | `x.ai/hooks` (`additionalContext`) | Shared hook for skill discovery & cross-provider workflow hints |
| **MCP Transports** | Configured via `~/.gemini` (`mcpCapabilities: false`) | `http: true`, **`acp: true` (MCP-over-ACP)** | `http: true`, `sse: true` | Allows Polyglot to host client-side tools cleanly over ACP on Codex |
| **Skills Syntax & Stores** | `/<skill>` from `~/.gemini/antigravity/skills`, `~/.gemini/config/plugins/*/skills`, `.agents/skills` | `/$<skill>` or `/$<plugin>:<skill>` from `~/.codex/skills`, `~/.agents/skills`, `.agents/skills` | `/<skill>` from `~/.grok/skills`, `.agents/skills` | Unified by **Centralized Skills Hub + 3-Tier Compat Layer** (§4) |

---

## 4. Centralized Cross-Provider Skills Hub & Compatibility Layer

All target providers share the **`SKILL.md` (YAML frontmatter + Markdown instructions + optional `references/`, `scripts/`, `assets/`)** format, differing only in storage folders and slash invocation syntax.

### 4.1 Centralized Registry (`PolyglotSkillsRegistry`)
- **Canonical Hub:** `~/.polyglot/skills/` (user-wide) + `<workspace>/.agents/skills/` (repo-scoped).
- **Opt-In Federated Discovery:** Scans existing provider directories read-only (`~/.gemini/antigravity/skills`, `~/.gemini/config/plugins/*/skills`, `~/.codex/skills`, `~/.grok/skills`, `~/.claude/skills`, `~/.agents/skills`), deduplicates by normalized slug, and tags provenance (`Polyglot`, `Workspace`, `Antigravity`, `Codex`, `Grok`, `Claude`).
- **Central Management UI (`Settings → Skills`):** Toggle federated sources, inspect `SKILL.md` in the Markdown Preview plugin, promote any provider skill into `~/.polyglot/skills/`, or create a new skill.

### 4.2 3-Tier Cross-Provider Compatibility Layer
1. **Tier 1 — Native Pass-Through:** If the active provider natively advertises the selected skill, emit its native trigger (`/<name>` on Antigravity/Grok, `/$<name>` on Codex).
2. **Tier 2 — Standard `.agents/skills` Projection (Opt-In):** Mirror enabled Hub skills into standard discovery paths (`~/.agents/skills/` or junction/symlink) so agents also auto-discover them autonomously without explicit `/` calls.
3. **Tier 3 — Universal Polyglot Skill Injection (Any Skill × Any Provider):**
   - When invoking a skill not natively registered on the active provider (e.g., running an Antigravity Flutter skill on Codex, or a Codex skill on Antigravity):
     1. Parse `SKILL.md` (extract frontmatter metadata + body).
     2. Rewrite relative links (`references/...`, `scripts/...`, `assets/...`) to verified absolute paths on disk so the target agent can read/execute them cleanly.
     3. Detect referenced MCP tools not advertised by the active provider and surface a calm non-blocking notice.
     4. Inject normalized skill context via ACP `EmbeddedResourceContent` (or structured prompt preamble) and display a compact **`Skill: <name>`** badge on the user prompt card.

---

## 5. Phased Execution Plan

### Phase 1 — Preview Plugin Hub, Rich Markdown Engine & Markdown Composer (M4-B)
- Add researched dependencies (`re_editor`, `re_highlight`, `diff_view`, `gpt_markdown`, `mermaid_flutter`, `flutter_widget_from_html_core`, `photo_zoom`) and verify clean `flutter pub get` + Dart 3.14 compatibility.
- Build `PreviewPluginRegistry` + Phase-1 plugins:
  - `CodeDiffPreviewPlugin` (`re_editor` + `re_highlight` + `diff_view`, editable + save/revert + `#L` range highlight/jump) and upgrade `ReviewTab` & `ChangesTab` to use the new diff engine.
  - `MarkdownPreviewPlugin` + unified `PolyglotMarkdownRenderer` (LaTeX, 28 Mermaid diagram types, HTML, GFM, highlighted code fences, clickable `file://#L` & `https://` links).
  - `ImageMediaPreviewPlugin` (`photo_zoom` + `flutter_svg`, Lightbox modal + side pane + filmstrip + thumbnails in composer/transcript).
- Upgrade `ComposerBar` with live-styled `MarkdownTextEditingController`, desktop Markdown shortcuts (`Ctrl/Cmd+B/I/E/K`), smart list continuation, and `Write | Preview` toggle.
- Add External Editor & Preview Plugin preferences to `AppSettings` & `Settings → Workspace` (fixing all icon/chevron alignments).
- Verify: `flutter analyze`, full `flutter test`, 2× DPI QA visual checks, commit & push.

### Phase 2 — Grouped `/` Picker, Cross-Provider Workflows & Centralized Skills Hub (M4-C) *(Implemented)*
- Extend `packages/acp` + `SessionController` for unified cross-provider `/goal` (incl. Codex AIR `_session/goal` RPC + `ThreadGoalSnapshot` controls), cross-provider `/plan <task>` bridging, `/review` routing, and Polyglot universal commands (`/fork`, `/usage`, `/changes`, `/switch`, `/new`).
- Build grouped fuzzy-ranked `SlashCommandPopover` (`Built-in Workflows`, `Polyglot Universal Commands`, `Skills Hub`), generalized Composer `WorkflowMode` pills, and unsupported-command provider switch banner.
- Build `PolyglotSkillsRegistry`, `Settings → Skills` management view, and 3-tier cross-provider skill compatibility layer.
- Ship real cached `WebsiteFavicon` across web URL chips, inline domain badges, and search `SOURCES` cards, plus unified `Review` + `Preview`, Focused Composer Mode (`Write | Split | Preview`), multi-color token makeup bars, and per-turn token stats.
- Verify: `flutter analyze`, full `flutter test`, 2× DPI QA visual checks, commit & push.

### Phase 3 — Prompt Queuing, Instant Send & Pluggable Website Chip Hub (M4-I Phase 1) *(Completed in PR `#5`)*
- **Prompt Queuing (`SessionController` + `PromptQueueTray` + `ComposerBar` + `ComposerFocusDialog`):**
  - Keep composer input, `@` mentions, attachments, and `/` commands unlocked while `isBusy == true`.
  - Maintain a per-session FIFO queue (`QueuedPromptItem`: `id`, `text`, `attachments`, `workflowModeName`) surfaced in a compact docked **`PromptQueueTray`** above the composer (`Edit`, `Reorder`, `Send now`, `Remove`, `Pause`/`Resume`, `Clear`), with optional SQLite persistence (`Settings → Workspace`, restored safely paused).
  - Auto-drain next queued prompt strictly on clean `StopReason.endTurn`; pause auto-drain on `cancelled`, errors, or pending permission/question gates with a 1-click `Resume queue` trigger.
- **Instant Prompt Sending (`Steer / Interrupt`):**
  - Expose pluggable `SessionCapabilities.steer`, `AcpClient.steerPrompt`, and `AgentAdapter.supportsNativeSteer`/`tryNativeSteer` hooks for native mid-turn steer RPCs.
  - Universal baseline across all ACP providers: **Cancel-and-Send** (`session/cancel` → await active turn settle with bounded timeout & turn-generation guard → immediate `session/prompt` keeping partial assistant text and completed tool calls in context), triggered explicitly via `Ctrl+Enter` (`⌘+Enter`) or ⚡ **Send now / Steer** (swappable with `Enter` in `Settings → Workspace`).
- **Pluggable Website Chip Preset Hub (`WebChipPresetRegistry` + `WebChipPresetPlugin`):**
  - Extensible pure-Dart URI matcher plugin registry (`register`/`unregister`, priority resolution, per-plugin enable/disable toggles, and user-authored `WebChipCustomRuleConfig` plugins) layered over `WebsiteFavicon` with bundled frame-0 crisp brand SVGs (`WebChipBrandIcons`) and `Settings → Web Chips` live preview + custom rule management UI.
  - 26 built-in presets covering: **Code Hosting** (GitHub PR/Issue/Commit/Blob+line range/Release/Gist, GitLab, Bitbucket, Codeberg, Hugging Face), **Package Registries & Docs** (pub.dev, npm, PyPI, crates.io, pkg.go.dev, MDN, Flutter/Dart API docs, RFC/IETF), **Research & Q&A** (arXiv, Stack Overflow/Stack Exchange, Wikipedia, Hacker News), **Social & Media** (X/Twitter `@handle · Post`, Reddit `r/sub`, YouTube + `@timestamp`), **Design & PM** (Figma Design/FigJam/Slides, Linear & Jira ticket pills, Notion UUID-stripped titles, Google Docs/Sheets/Slides), and **Major News** publishers.

### Phase 4 — Interactive Website Chips, Built-in Browser & Computer Use (`M4-I` Ph2, `M4-J`, `M4-K`) *(Planned)*
- Full architecture, Edge/Chrome App-Bound Encryption analysis, Windows UIPI vs. macOS TCC comparison, and delivery sequence are documented in [m4-browser-interactive-chips-and-computer-use.md](m4-browser-interactive-chips-and-computer-use.md).
