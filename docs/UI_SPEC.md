# Polyglot UI Spec (v1.1 — Synced for `v0.3.0-pre.1`)

Established on 2026-12-05 and updated through M3 (`v0.3.0-pre.1`). Source of truth for UI craft; update via commit when visual or interaction decisions evolve.

## Design philosophy: progressive exposure
| Layer | Reference | Rule |
| :--- | :--- | :--- |
| **First sight** | Linear / Raycast | Calm, minimal, border-diet tonal surfaces. Everything reachable within **one click** or the command palette. |
| **Depth & interaction** | Zed agent panel | Dense details on demand, keyboard-first, nothing hidden from power use. |
| **Garnish** | Playful / expressive | Separate, **fail-open** layer (toggleable, never blocks input, never the only place information appears). Built in M5. |

## Window layout
```text
┌────────────────────────────────────────────────────────────────────┐
│ ● ● ●  [≡]  Session title          [plan 3/7] [Fork] [⌘K] [◧]     │  ← integrated title bar
├────────────┬──────────────────────────────────┬────────────────────┤
│ Sessions   │                                  │ Review │ Plan      │
│ (by ws /   │     Transcript (document)        │ Changes│ Usage     │
│  General)  │                                  │ Log (collapsed by  │
│            │                                  │  default)          │
│            ├──────────────────────────────────┤                    │
│            │ [ApprovalBar or QuestionCard]    │                    │
│            │ ┌──────────────────────────────┐ │                    │
│            │ │ [Goal mode pill] [Attach]    │ │                    │
│            │ │ Composer                     │ │                    │
│            │ │ [+] [Provider Model ⌄] [◐]   │ │                    │
│            │ └──────────────────────────────┘ │                    │
└────────────┴──────────────────────────────────┴────────────────────┘
```
- **Center:** focused chat column (`maxWidth: 740`). Sidebar (left) and Right Context Panel are collapsible, each one click / one shortcut away.
- **Quick-prompt window** (M4-G): global hotkey (`Alt+Space` / `⌥Space`) opens a small floating window streaming from the most recent session with 1-key expand into the main window.

## Components
### Title bar
- Custom integrated title bar with native caption buttons (Windows) / traffic lights (macOS).
- Contains: sidebar toggle, session title + provider icon(s), plan progress pill (e.g. `3/7`, opens Plan tab), `Fork & Review` button, palette button (`⌘K`/`Ctrl+K`), context-panel toggle.

### Transcript (document style)
- No chat bubbles. User prompts are subtle tinted cards with a vertical accent rail; `/goal` prompts show a crisp **`GOAL`** badge above clean task text.
- Agent output is full-width Markdown prose (`Newsreader` headings, `Inter` prose, `JetBrains Mono` code blocks with copy). HTML comments (`<!-- ... -->`) are stripped outside code blocks; `/goal` completion renders a quiet **`Goal completed`** / **`Goal cancelled`** status pill.
- Multi-model/multi-provider threads show quiet provider headers whenever the responding provider/model changes, plus clean `Switched provider` handoff dividers.
- Agent work collapses into **one-line summary rows** (`Thought for Ns`, tool calls) that expand inline into dense Zed-style details (status, terminal ANSI output, compact diffs).

### Approval bar & Question Prompt Card
- Both dock directly **above the composer** using border-diet elevated surfaces with a quiet 2px top accent signal edge.
- **ApprovalBar (`session/request_permission`):** compact command or diff preview, agent options with keyboard shortcuts (`Enter`/`Ctrl+Enter` allow, `Esc` reject), `"View full diff"` jump to Review tab, OS notification when unfocused.
- **QuestionPromptCard (`ask_question`, ACP `elicitation/create` `form`/`url`, Codex `genui` multi-select):** single-select radios, multi-select checkboxes, multi-step chip navigation, single-layer inline **`Other — type your own answer…`** input (no double-boxed frames), explicit **`Decline`** button vs. top-right `×` / `Esc` (`Cancel`), and browser launch UI for URL elicitations.

### Composer
- Multiline (`Enter` sends, `Shift+Enter` newline, safe CJK IME composing guard); **Stop replaces Send** while busy.
- Uniform `28px` attachment strip above input with automatic `+N more ⌄` overflow popover; borderless `+` attach trigger.
- Active **`Goal mode`** tonal pill when `/goal` is selected or typed (prevents accidental bare `/goal` sends; exits cleanly on `×`, `Esc`, or `Backspace` when empty).
- Unified quiet control row underneath: **`[+]` `[ProviderIcon Model ⌄]` `·` `[Lunar Effort ⌄]` `·` `[Mode ⌄]`** plus clickable context-usage ring meter (opens `Usage` tab).
- Auto-scrolling `/` slash-command picker (with `<task>` parameter hints and key-repeat `↑`/`↓`) and `@` workspace file/folder picker (MIT Catppuccin SVGs).

### Sessions sidebar
- Persistent collapsible **PROJECTS** section grouping sessions by logical **Project** (automatically aggregating Git worktrees sharing the same repository via `gitCommonDir`, with a quiet branch/worktree badge on secondary worktree sessions), plus **PINNED** sessions on top and ungrouped **TODAY / EARLIER** threads.
- `+` on `PROJECTS` opens the calm Aerospace tonal `ProjectFolderDialog` (`SettingsTextField`, live `EXISTS` / `WILL CREATE` / `WORKTREE` status badge, recent workspace quick-chips, `SettingsToggleRow` options).
- Row: title, fixed-brand provider icon(s), live status dot (running / needs attention / done / error), and optional worktree branch chip.

### Right Context Panel & Settings
- **Right Context Panel tabs:** **Review** (diffs) | **Plan** | **Changes** (files touched) | **Usage** (5h/weekly quota bars) | **Log** (agent stderr / protocol, hidden from default prominence unless diagnostics enabled). Never opens on its own.
- **Settings dialog tabs:** **Appearance** | **Agents** | **Usage** | **Workspace** (including per-provider Account sign-in/switch/sign-out & executable override).

### Empty state & first run
- Prominent centered **hero composer** with `[workspace ▾]` dropdown (recent workspaces, `Open folder…`, and `No folder` with `folder_off` icon).
- Slim quiet bottom status strip showing detected providers & auth state; expands into an actionable callout only when sign-in or installation is needed.

## Keyboard (rebindable in M4-F)
| Action | macOS | Windows |
| :--- | :--- | :--- |
| Command palette | ⌘K | Ctrl+K |
| New session | ⌘N | Ctrl+N |
| Toggle sidebar | ⌘B | Ctrl+B |
| Toggle context panel | ⌘J | Ctrl+J |
| Context panel tabs (Review / Plan / Changes / Usage) | ⌘1–⌘4 | Ctrl+1–Ctrl+4 |
| Stop agent | ⌘. | Ctrl+. |
| Focus composer | ⌘L | Ctrl+L |
| Approve once / Allow / Reject | ↵ / ⌘↵ / Esc | Enter / Ctrl+↵ / Esc |

## Visual style (Aerospace / Flight Manual)
- Follows the system light/dark setting (or explicit override in Settings); **both themes designed equally**.
- Grounded in NASA Graphics Standards and spacecraft flight manuals:
  - **Dark (*"Deep Field"*):** `#0B0D14` void canvas, `#111520` hull, `#171C2A` flight deck, `#F3EFE6` starlight ivory text, semantic `#3B9E8C` ok turquoise, `#ED3B52` danger red.
  - **Light (*"Flight Manual"*):** `#F8F5EE` Apollo checklist paper, `#EFECE3` stock, `#FFFDF9` vellum deck, `#181B22` carbon ink text, semantic `#2A6F68` ok turquoise, `#D91E3C` danger red.
- **User-selectable accent presets (status-safe — no pure red or pure green):**
  1. **Supernova** *(default)* — NASA PMS 185 International Orange (`#F06428` / `#D94E18`)
  2. **Kapton Gold** — Spacecraft MLI thermal foil ochre (`#D9A45B` / `#B57E28`)
  3. **NASA Orbit** — NASA Pantone 286 Orbital Cobalt (`#4B8BF5` / `#1B56C4`)
  4. **Ion Cyan** — Hall-effect thruster plasma cyan (`#38BDF8` / `#0277BD`)
  5. **Nebula Violet** — Deep-space ultraviolet telemetry (`#9B7BFF` / `#6B46E5`)
- **Provider icons:** Rendered with fixed brand colors (`branded: true`) so switching theme accents never recolors Antigravity or Codex marks.
- **Fonts:** `Newsreader` (editorial serif) + `Inter` (UI sans) + `JetBrains Mono` (code & telemetry), all SIL OFL 1.1, with CJK system fallback.

## Motion
- 120–200 ms ease-out transitions, subtle entrance glides, pulsing status dots; honors OS reduce-motion.
- Independent deep-space atmosphere & custom icon layer remains deferred to **M5** (fail-open, `~0%` idle CPU).

## Milestone mapping
| Milestone | UI delivered |
| :--- | :--- |
| **M1** | App shell, hero empty state, document transcript with thinking rows, composer + Stop, ⌘K palette, aerospace themes, Log tab |
| **M2** | Tool summary rows, approval bar, Review / Plan / Changes tabs, plan pill, mode chip, OS notifications |
| **M3 (`v0.3.0-pre.1`)** | Multi-provider sidebar & relay, unified model/effort/mode/speed controls, Usage tabs, auth & device-code sheets, QuestionPromptCard, `/goal` mode pill, `@` & `/` auto-scrolling popovers, attachments strip, `Fork & Review` |
| **M4** | Built-in file previews & clickable links, rich slash commands, search & `.md` export, `en`/`zh-Hans` localization, shortcut rebinding, Quick-Prompt window, crash recovery & 10k-msg perf |
| **M4.5** | Decoupled **Projects & Git Worktrees** sidebar + tonal `ProjectFolderDialog` + `polyglot_app` Local Control API (Phase 1); `@`-session references, inline turn **`Quote & Comment`**, and guarded agent ↔ session orchestration (Phases 2–3) |
| **M5** | Independent deep-space atmosphere & icon pack layer, playful garnish, Godot pets, extensible preview plugins (`glTF`/3D) |
| **M6** | Phone-friendly private-network remote PWA companion |
