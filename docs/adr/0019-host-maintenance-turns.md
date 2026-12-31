# ADR 0019: Host Maintenance Turns (`turnMeta`) — Zero-Ghost-Session Reusable Protocol Primitive

- **Status:** Accepted
- **Date:** 2027-01-01
- **Tracking:** Linear `PLG-30` (`PLG-31` N0 · `PLG-32` N1 · `PLG-33` N2 · `PLG-34` N3 · `PLG-35` N4)
- **Repositories:** `polyglot-acpd` (`spec/`, `crates/acpd-core`), `polyglot` (`packages/polyglot_core`, `app/`), `polyglot-mobile`, `polyglot-web` (`polyglot-server` requires **0** lines)
- **Related:** [ADR 0005](./0005-polyglot-server-and-rust-acpd.md), [ADR 0007](./0007-linear-mainline-side-branches-and-turn-graph.md), [ADR 0008](./0008-configurable-lifecycle-event-hooks.md), [ADR 0015](./0015-host-memory-governance-and-lifecycle-invariants.md), [ADR 0016](./0016-unified-knowledge-substrate-taxonomy-and-context-radar.md)

---

## Context

Across Polyglot's desktop, mobile, and web clients, a growing family of host-initiated workflows needs the live LLM inside an existing session to execute a **short, structured housekeeping turn** using the session's warm context:

1. **Knowledge Base distillation (`ADR 0016`):** Crystallize durable decisions/root causes into `KnowledgeCard`s via `polyglot_kb_crystallize`.
2. **Session taxonomy filing & digest refresh (`ADR 0016`):** File the session into a `TopicFolder`, attach canonical tags, and refresh the 140-char `digestSummary`.
3. **Automatic session titling:** Generate a concise title after early turns without truncating raw user prose.
4. **Prompt-based compaction & provider handoff summaries (`ADR 0004`):** Produce structured summaries when upstream providers lack native `/compact`.
5. **Upcoming workflows:** Issue-tracker sync comments/tickets (Linear/GitHub MCP), engineering rule/scar extraction (`/learn`), PR description & risk checklists, and `/goal` milestone checkpoints.

Previously, [ADR 0016](./0016-unified-knowledge-substrate-taxonomy-and-context-radar.md) proposed isolating distillation behind `ADR 0007` `session/fork` or ephemeral ACP sessions under the assumption that upstream ACP providers implement `session/close` + `session/delete`. In practice, **almost no upstream ACP provider (e.g., Codex, Claude, Antigravity) implements `session/delete`**. Consequently, every forked or ephemeral ACP session leaves behind a permanent **upstream ghost session** in the provider's own history list—even when Polyglot prunes it cleanly on the client side.

Meanwhile, building separate ad-hoc UI suppression rules or business-specific enums for every housekeeping feature violates Polyglot's *No Manual Enumeration* and *Occam's Razor* guardrails.

---

## Decision

Introduce **one orthogonal, domain-agnostic protocol primitive — `HostTurnMeta` (`turnMeta`)** — on `prompt.send`, `QueuedPromptItem`, and conversational `TranscriptEntry` variants (`user_prompt`, `thought`, `tool_call`, `assistant_message`).

Instead of spawning ghost upstream ACP sessions, host-initiated housekeeping executes as a **short, explicitly tagged turn on the existing live session**, reusing 100% of its warm KV cache and MCP tool surface while Polyglot's engine and clients project the entire turn cleanly outside the human chat bubble stream.

### 1. Canonical Wire Schema (`Hub Protocol v1` — Backward-Compatible Extension)

All new fields are optional and omitted on ordinary human turns (`skip_serializing_if = "Option::is_none"`), preserving 100% compatibility with existing clients, Relay Hub, and stored SQLite transcripts.

```json
{
  "turnMeta": {
    "origin": "host",
    "presentation": "pill",
    "touchActivityTimestamp": false,
    "hostTurnId": "entry-u-42",
    "pillMeta": {
      "label": "Distilled session to Knowledge Base",
      "icon": "auto_awesome",
      "undoToken": "patch-card-abc123"
    }
  }
}
```

#### Field Semantics & Ownership (SVO Contract)

| Field | Type | Default (when `origin == "host"`) | Ownership & Invariant |
| :--- | :--- | :--- | :--- |
| `origin` | `"user" \| "host"` | `"user"` (when `turnMeta` omitted) | Caller sets `"host"` for host-initiated maintenance turns; engine and clients treat it as read-only. |
| `presentation` | `"bubble" \| "pill" \| "hidden"` | `"pill"` for `host`, `"bubble"` for `user` | Caller selects UI projection; clients fold `"pill"` into a compact expandable capsule and `"hidden"` into collapsed system traces. |
| `touchActivityTimestamp` | `bool` | `false` for `host`, `true` for `user` | Caller opts into timeline bump only when intended; engine **MUST NOT** advance `header.updated_at` when `false`. |
| `hostTurnId` | `string?` | Engine stamps `UserPrompt.id` when absent | Engine guarantees every `user_prompt`, `thought`, `tool_call`, and `assistant_message` emitted during the turn carries the identical `hostTurnId`, enabling deterministic single-pill grouping across all clients. |
| `pillMeta` | `{ label: string, icon?: string, undoToken?: string }?` | `null` | Caller supplies declarative capsule copy, optional icon token, and optional undo reference; UI renders it directly without hard-coding business-type switches. |

**Strict Anti-Enumeration Invariant:** Neither `acpd-core`, `polyglot_core`, nor client transcript views may switch on business task enums (`distill | title | linear | scar | ...`). All rendering and engine behavior derives solely from the orthogonal fields above.

---

## Mandatory System Invariants

1. **Zero Upstream Ghost Sessions:** Reuses the active session over standard ACP `session/prompt` with zero upstream ACP protocol changes and zero orphaned provider sessions.
2. **Single-Writer `updated_at` & Auto-Title Protection:** When `turnMeta.origin == "host"` and `touchActivityTimestamp == false`, `acpd-core` MUST:
   - preserve `header.updated_at` across prompt append, streaming deltas, tool calls, and turn settlement (enforced by the existing Single-Writer field-ownership CI gate);
   - skip auto-deriving `header.title` from the host prompt text (never naming a session after a maintenance prompt).
3. **Whole-Turn Atomic Grouping (`hostTurnId`):** `acpd-core` attaches the resolved `HostTurnMeta` (including `hostTurnId`) to the `user_prompt` entry and to every `thought`, `tool_call`, and `assistant_message` emitted until that turn settles. Clients group contiguous entries sharing `hostTurnId` into **one** collapsible capsule (`presentation == "pill"`) or hidden system trace (`presentation == "hidden"`).
4. **Non-Preemptive Concurrency:** Host maintenance turns MUST NOT force-interrupt an active human turn (`origin == "host"` ignores/rejects `forceInterrupt: true`). When a session is busy, callers either enqueue behind the active turn or surface a non-blocking busy hint.
5. **Zero Server Persistence & Zero DB Migration:**
   - `polyglot-server` forwards `prompt.send` and `session.delta` payloads transparently (**0** lines changed).
   - `polyglot.db` and `polyglot-mobile` store `turnMeta` inside existing extensible entry JSON (**0** SQLite schema migrations).
6. **Clean Boundary (When NOT to Use `HostTurn`):**
   - Multi-session synthesis (e.g., Mobile Black Hole fusing capsules from 2+ distinct sessions) and strictly cold archived sessions that must never be woken do **not** use `HostTurn`; they remain on 0 ms local capture today or a future stateless direct-HTTP lightweight LLM endpoint (also zero upstream ACP sessions).
   - For desktop cold sessions (`!isConnectedLocally`), `DesktopKnowledgeDistillationAdapter` may retain its explicit fallback path until a stateless direct-HTTP backend replaces ephemeral ACP sessions completely.

---

## Cross-Repo Execution DAG

| Node | Linear | Repo | Scope | Exit Gate |
| :--- | :---: | :--- | :--- | :--- |
| **N0** | `PLG-31` | `polyglot` | Land `docs/adr/0019-host-maintenance-turns.md` | PR merged to `main` |
| **N1** | `PLG-32` | `polyglot-acpd` | Add `HostTurnMeta` to `protocol/session.rs`, `protocol/transcript.rs`, `spec/hub-protocol-v1.schema.json`, golden fixtures; propagate `hostTurnId` across turn entries; enforce `touchActivityTimestamp == false` (`updated_at` + auto-title guard) + SVO doc contract | `cargo test` (incl. field-ownership & SVO gates) all green, merged to `main` |
| **N2** | `PLG-33` | `polyglot` (`polyglot_core` + `app/`) | Add pure-Dart `HostTurnMeta` + `hostTurnId` grouping helper; wire `AcpdEngineBridge`, `HubSessionMapper`, `TranscriptEntry`, `TranscriptView` collapsible pill; route warm Desktop `Distill Session -> KB` over `HostTurn` (0 upstream ghost sessions) | `dart analyze`, `flutter analyze --fatal-infos`, randomized `polyglot_core` + `app` boundary/transcript/knowledge tests green, merged to `main` |
| **N3** | `PLG-34` | `polyglot-mobile` | Bump `polyglot_core` pin; wire `turnMeta` + shared `hostTurnId` collapsible pill (`360x792dp` gate); add explicit Organize-menu "Distill with AI" `HostTurn` trigger (Black Hole stays 0 ms default) | `flutter analyze --fatal-infos` + randomized mobile knowledge & `360x792dp` UI tests green, merged to `main` |
| **N4** | `PLG-35` | `polyglot-web` | Parse `entry.turnMeta` and render grouped `hostTurnId` entries as a compact expandable pill (`hidden` collapsed) | `vitest` + `vite build` green, merged to `main` |

---

## Consequences

- **Positive:**
  - Eliminates upstream ACP ghost-session sprawl across Codex, Claude, and other providers lacking `session/delete`.
  - Unifies desktop, mobile, and web around one declarative, domain-agnostic turn primitive with zero business-type enumeration.
  - Instantly brings Mobile and Desktop to full functional parity for zero-clutter in-session AI distillation without duplicating side-branch state machines.
- **Trade-offs:**
  - Adds a tiny (~200–400 token) maintenance turn to the session's live context window when triggered explicitly—negligible against 200k–1M context windows and self-documenting to subsequent turns.
  - Cold-session and cross-session synthesis remain outside `HostTurn` scope until an optional stateless direct-HTTP lightweight model adapter is introduced.
