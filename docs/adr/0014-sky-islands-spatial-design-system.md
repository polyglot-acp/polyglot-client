# ADR 0014: Sky Islands Unified Spatial Design System & Degrees-of-Freedom Grammar

- **Status:** Accepted
- **Date:** 2026-12-26
- **Repositories:** `polyglot-mobile`, `polyglot` (`packages/polyglot_ui_kit`)
- **Related:** [ADR 0007](./0007-linear-mainline-side-branches-and-turn-graph.md), [ADR 0011](./0011-polyglot-pda-android-architecture.md), [ADR 0012](./0012-polyglot-mobile-ux-and-governance.md), [ADR 0013](./0013-first-class-native-voice-and-tiered-storage.md)

---

## Context

Following [ADR 0012](./0012-polyglot-mobile-ux-and-governance.md), `polyglot-mobile` shipped the Wave 4A spatial workspace (non-destructive block peeling, Singularity `◉ N` black-hole context pool, and collapsible `QuotedContextPill`). However, the surrounding primary `ChatScreen` chrome still mixes legacy control paradigms:

1. **Fragmented chrome on `360×792dp` viewports:** Legacy header icon buttons, permanent rows of small composer pills (`Queue`, provider/model selectors, quick-action strips), a standalone CoT toggle, and a duplicate tap-a-paragraph quote strip (`RoomQuoteStrip`) crowd narrow phones and visually clash with the darkroom spatial workspace.
2. **Weak `ROOM` vs. `STUDIO` separation:** Both modes behave too similarly, forcing users and agents to manage orthogonal visibility switches instead of one authoritative cognitive mode switch.
3. **Ad-hoc visual & physics magic numbers:** Independent controls invent their own font sizes, border alphas, radii, and spring stiffness/damping constants, producing an assembled-by-hand appearance.
4. **Incomplete interruption UI:** `ApprovalSheetCard` drops structured `ask_question` schemas (rendering only a generic message and plain text input) and lacks a fast path to enable `Bypass Permissions` when unexpected permission prompts fire.

After hands-on physical prototyping on real Android hardware, this ADR freezes a **unified spatial design system** that brings every primary mobile interaction under one material language, one closed token set, and one 3-tier Degrees-of-Freedom (DoF) physics taxonomy.

---

## Decision

### 1. Closed Visual & Motion Token Contract (`SkyIslandTokens`)

Before promoting spatial primitives into `main` (`TD-009`), all Sky Islands widgets MUST consume a single, closed set of tokens—**zero ad-hoc visual or spring magic literals**:

- **Unified Material (`SkyIslandSurface`):** Smoked-obsidian translucent darkroom surface (`88%–90%` opacity for sharp text contrast without heavy live blur), directional top skylight bevel (`0.7–0.85px`), subtle dark underside lip (`2–3dp`), and dual-layer elevation shadows.
- **Four Altitude Tiers:**
  - **Altitude 0 (Canvas):** Primary chat timeline; gently recedes (`scale 1.0 → 0.985`) and dims when higher-altitude overlays open.
  - **Altitude 1 (Resting Islands):** Top session island, resting settings islands, collapsed `1D` anchors (`⇶`, `⚡`, `⑂`), and docked Singularity orb.
  - **Altitude 2 (Active / Priority):** Engaged/peeled islands (triggering gentle outward **Co-Field Recoil** on sibling islands), open borderless `SETTINGS` cluster, and interrupting `Approval` / `Question` islands (highest priority).
- **Three Canonical Size Classes** (replace arbitrary per-card grid ratios):
  - **Hero Island:** Full-width centered primary entity (top crown island, expandable `MODEL` fission island).
  - **Standard Island:** Fixed ergonomic height (`62dp`) single-thumb control block (`BYPASS`, `EFFORT`, `COMPACT`, `DELETE`).
  - **Open-Sky Buoy:** Borderless ambient text action floating below a cluster (secondary utility triggers).
- **Strict Geometry & Motion Tokens:** Nested corner-radius rule (`R_outer = R_inner + padding`), closed typography scale steps, closed hairline opacity table, and **2–3 shared spring presets** across the entire app.

---

### 2. Three-Tier Degrees-of-Freedom (DoF) Physics Taxonomy

Every mobile interaction is classified by constraining the same underlying island physics rather than inventing unrelated UI paradigms:

| DoF Tier | Spatial Constraint | Canonical Surfaces |
| :--- | :--- | :--- |
| **2D Free-Floating** | Full-screen free drift, magnetic docking, black-hole absorption | Peeled transcript cards, Singularity (`◉ N`) context pool, composer citation docking |
| **1D Rail Queue** | Constrained vertical rail + horizontal tear-off escape; collapses into a compact anchor badge (`⇶ ×N`, `⚡ ×N`, `⑂ ×N`) | Pending prompt queue, `Branch` fanout target list, active background/subagent fleet drawer |
| **0D Anchored Controls** | Anchored in place with local physical deformation, cleavage, rotation, or radial track | Top mode island, borderless `SETTINGS` constellation |

#### Approved 0D Control Primitives
1. **Two-Stage Adaptive Vector Arc (`Top Mode Island`):** Symmetric 1-detent flick for `ROOM ↔ STUDIO`, guarded by a heavy Stage-2 detent (`1.85×` resistance) + flick-velocity cap to reach terminal `SETTINGS` without accidental overshoot.
2. **Parametric `N`-Shard Obsidian Crystal Fission (`Discrete Choice`, `N = 2..9`):** Deterministic seam fracture into balanced multi-row lattice (`<= 3/row` on `360dp`) + gravitational-nucleus re-fusion on commit; supports both tap→tap and zero-lift press-glide-release.
3. **Omnidirectional Thumb-Arc Lever (`Ordered Steps`, `3..6` tiers, e.g., `EFFORT`):** Resting card displays clean nameplate + ordinal (`3/4`) with **no static horizontal slider track**; dragging in any comfortable direction spawns an unclipped thumb-arc rail with automatic direction fallback when viewport space is tight.
4. **4-Way 180° 3D Flip Tile (`Boolean Toggle`, e.g., `BYPASS PERMISSIONS`):** Tap or 1:1 thumb scrub in all 4 directions (`←/→/↑/↓`) from either face; counter-rotates past `±90°` so labels never mirror.
5. **Inward Hydraulic Press (`High-Cost Confirm`, e.g., `/compact`, `Branch Land`):** Ignores casual taps/swipes; steady `560ms` in-place hold compresses inward with progressive haptics before committing.
6. **Outward Tether Tear-Off (`Irreversible Destructive`, e.g., `DELETE`):** Orthogonal outward pull stretches a `1px` crimson tether past threshold to snap and collapse; cannot be confused with inward hydraulic press.

---

### 3. Inter-Island Spatial Verbs & Mode Consolidation

#### Inter-Component Spatial Matrix (Making the Whole App One Connected Surface)
Every island shares direct spatial drop/transfer verbs with neighboring surfaces—eliminating in-place mini-editors, redundant icon bars, and dead-end floating layers:

| Source Island | Spatial Action / Drop Target | Resulting Verb |
| :--- | :--- | :--- |
| **2D Floating Card / Note / Voice** | Drop onto **Composer Dock** *(magnetic top lip)* | Attach directly as quoted context chip (closes the gap where peeled cards had to detour through the Black Hole) |
| **2D Floating Card / Note / Voice** | Drop into **Black Hole (`◉ N`)** | Absorb into cross-session Singularity context pool |
| **2D Floating Card / Note** | Collide with **Sibling 2D Card** | Group / tether (and Wave 4B Knowledge Base gravity fusion) |
| **1D Queued Entry *(strictly FIFO — NO drag-to-reorder)*** | Drag down into **Composer Dock** | Pop into composer for editing; if composer holds an unsent draft, **swap atomically** (draft moves into that queue slot, zero loss) |
| **1D Compact Queue Pill *(small control only)*** | Outward tear-off | Cancel / remove that single queued entry |
| **Branch Island** | Drag compact handle into **Composer Dock** | Switch composer target to **`Follow up`** on that branch (advance that branch by another turn/node) |
| **Branch Reply Block** | Peel specific paragraph → **`◉ N`** / Composer | Cherry-pick one insight from an unlanded branch back into mainline without landing the whole branch |
| **Expanded Branch Layer** | Horizontal swipe / `560ms` inward hydraulic hold | Switch parallel branch responses / **`Land`** chosen branch into mainline *(rare **`Prune`** stays on a small dedicated destructive control—NEVER bound to swiping the large branch body)* |
| **Subagent / Fleet Entry (`⚡ N`, Wave 2)** | Tap / Compact action | Jump/peek worker session; exact card form deferred to `TD-002b`, obeying the **Small-Control-Only Destructive Rule** below |
| **0D `Allow Always` Island** | Tap / 1-detent light flick | Approve tool (`Allow Always`) / escalate in one motion to **`Enable Bypass`** + approve |

#### Hard Safety Rule: Small-Control-Only Destructive Tear-Off
Outward tear-off destruction (`DELETE` / `Cancel` / `Prune`) MUST ONLY be bound to **compact, intentionally targeted small controls** (e.g., a `62dp` `DELETE` island, a compact 1-line queue pill, or a dedicated small action chip). **NEVER** bind destructive tear-off to large scrollable blocks (such as an expanded Branch card or large Subagent panel), where vertical reading scrolls could accidentally fling and destroy active work.

#### `ROOM` vs. `STUDIO` Consolidation & Legacy Cuts
- **Absorb Standalone CoT Toggle (`TD-006`):** `ROOM` hides CoT completely and filters stream noise via `RoomActionWhitelist`; `STUDIO` surfaces CoT (auto-collapsed to a compact 1-line pill once settled on `360dp`), semantic tool portals (`TD-004`), diffs, and engineering telemetry. Retire the standalone UI CoT button; **`BYPASS PERMISSIONS`** takes the 4-way 3D Flip Tile slot in borderless `SETTINGS`.
- **Clean Composer Floor (`TD-005`):** Both `ROOM` and `STUDIO` show only the single-capsule voice/text composer (plus Singularity orb when non-empty) in idle state; compact collapsible anchors (`⇶`, `⚡`, `⑂`) appear dynamically **only** when active queued prompts, background tasks, or branches exist.
- **Retire Legacy Tap-a-Paragraph Quote (`TD-007`):** Remove `RoomQuoteStrip` and single-paragraph tap-to-quote; all block quoting routes exclusively through `SingularityWorkspaceController`.

---

### 4. Interruption Islands (`Approval` & Structured `ask_question`)

- **Priority & Dismissal:** Permission approvals and agent questions drop into **Altitude 2 (priority top)**, automatically collapsing open `SETTINGS` clusters and vanishing immediately on commit.
- **Fast Approval UX with Dual-Action Escalation:** Because unexpected permission prompts primarily signal that `Bypass Permissions` was left off, **`Allow Always`** serves as the primary hero button (**tap** = allow always for this tool; **one light flick** morphs into **`Enable Bypass`** to enable session bypass and approve in one gesture), while **`Allow Once`** and **`Deny`** sit as lower-weight secondary tap actions. `BYPASS PERMISSIONS` also owns the 4-way 3D Flip Tile inside borderless `SETTINGS`.
- **Structured `ask_question` Support (`TD-010`):** Parse and render structured multi-question / multiple-choice elicitation schemas (`packages/polyglot_core/lib/src/models/user_question.dart`) natively instead of falling back to a bare text field.

---

### 5. Explicit Non-Goals (Hard Red Lines)

Do **not** force floating-island metaphors onto surfaces where standard forms are objectively superior:
- Credential / URL / numeric text-entry settings (`API Key`, `wss://`, custom thresholds, session rename);
- Long raw diagnostic logs (`DiagnosticsLogScreen`) and terminal emulator panes.

---

### 6. Platform & Engineering Invariants

1. **Android Gesture-Nav Safety:** Enforce a `≥ 24dp` horizontal edge exclusion margin for horizontal drag/tear-off initiations; Android System Back MUST pop the top-most Altitude 2 overlay before navigating away from `ChatScreen`.
2. **IME Soft Keyboard Safety:** Opening the soft keyboard immediately dismisses borderless `SETTINGS`, clamps or tucks active 2D floating islands into the visible upper half (or Singularity `◉ N`), and keeps the single-capsule composer flush above the keyboard.
3. **Zero Idle Tickers:** Every spring, shader, and recoil animation runs strictly on demand and stops cleanly at rest (`0%` idle frame burn).
4. **Reduced-Motion & Accessibility Parity:** Respect `MediaQuery.disableAnimations`, and retain semantic accessibility actions / tap fallbacks on every physical control for both accessibility and automated UI testing (`360×792` gate).
5. **100% Single-Thumb Ergonomics:** Never require two-finger pinch gestures on primary mobile controls; group expand/collapse and spatial transfers rely exclusively on single-thumb taps, double-taps, drags, and vector arcs.

---

## Future Spatial Extensions (Post-Wave 1 Backlog)

Recorded as non-blocking future evolutions compatible with the exact primitives above:
1. **Voice Capsule Vector-Arc Fork:** While holding the mic, sliding into an arc detent routes the recording directly as a Side Branch (`⑂`) or drops a floating voice memo into the Black Hole (`◉ N`) without triggering an LLM turn.
2. **Fling-to-Desktop Portal:** Dragging a 2D peeled card upward toward the top crown island relays it straight into a running Desktop session over Relay.
3. **Timeline Landmark Gravity Scrubber:** Pressing the `1px` right edge awakens a magnetic turn-landmark loupe with haptic detents on voice notes, images, diffs, and branch anchors.
4. **Single-Finger Group Tether & Turn-Settle Pulse:** Single-thumb group linking / double-tap expand-collapse on activity groups, plus an opt-in subtle haptic shutter-click when long turns settle.
