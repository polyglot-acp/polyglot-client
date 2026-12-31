# ADR 0016: Unified Knowledge & Session Taxonomy Substrate — Cross-Client Folders, Low-Cardinality Tagging, Context Radar, and Wave 4B Knowledge Base

- **Status:** Accepted
- **Date:** 2026-12-27
- **Repositories:** `polyglot` (`packages/polyglot_core`, `app/`), `polyglot-mobile`, `polyglot-server`, `polyglot-web`, `polyglot-acpd` (`spec/` wire contract only)
- **Related:** [ADR 0003](./0003-layering-and-state.md), [ADR 0005](./0005-polyglot-server-and-rust-acpd.md), [ADR 0008](./0008-configurable-lifecycle-event-hooks.md), [ADR 0010](./0010-dart-client-governance-and-ui-decomposition.md), [ADR 0011](./0011-polyglot-pda-android-architecture.md), [ADR 0014](./0014-sky-islands-spatial-design-system.md), [ADR 0015](./0015-host-memory-governance-and-lifecycle-invariants.md)

---

## Context

Polyglot now operates simultaneously as an IDE-grade coding host and an everyday cross-device personal assistant across Desktop, Android (`Polyglot PDA`), and Web. Two closely related architectural needs emerged from real daily usage:

1. **Session Organization & Context Awareness (Immediate Need):**
   - Coding sessions group cleanly by Git repository (`workspace_path`), while personal, operational, and cross-topic conversations pile into an undifferentiated flat list (`scratch_workspace` or folderless sessions) split across physical nodes (Desktop vs. `Polyglot PDA` vs. cloud sandboxes).
   - `RecentSessionDigestHookPlugin` ([ADR 0008](./0008-configurable-lifecycle-event-hooks.md)) strictly queries the last 4 local sessions in the exact same `workspacePath`. It prevents repository bleed, yet leaves agents blind to active sibling threads on other devices or topics when a conversation shifts mid-thread.
   - Naive free-form LLM tagging degrades quickly into synonym drift and unbounded cardinality, breaking deterministic routing.
2. **Personal Knowledge Base & Auto-Gardening Librarian (Wave 4B Vision, [ADR 0014](./0014-sky-islands-spatial-design-system.md)):**
   - Spatial workbench gestures (peeled floating capsules, gravity-fused stacks, and the off-screen Singularity Black Hole `◉ N`) provide L0/L1 ephemeral context staging, but require a persistent L2 knowledge substrate—Atomic Knowledge Cards, exact `sessionId#entryId` back-links, stable Maps of Content (Auto-MOC), and a guarded Librarian—to turn Polyglot into a durable personal knowledge base.
   - Building Session Taxonomy and the Wave 4B Knowledge Base as two independent modules would duplicate folder/space trees, tag catalogs, SQLite sidecar tables, Hub sync envelopes, and autonomous curation engines.

---

## Decision

Establish **one completely decoupled, cross-client Knowledge & Taxonomy Substrate** as an **orthogonal metadata overlay** anchored in **`packages/polyglot_core/lib/src/knowledge/`**, relayed statelessly across devices through **`polyglot-server`** (zero server persistence, strict `UserID` tenant isolation) using a language-agnostic Hub Protocol contract (`polyglot-acpd/spec/`), and governed by one overriding **North Star Invariant — Dual Glanceable Legibility**:

- **Visually glanceable for the Human:** Every folder, time grouping, tag chip, and distilled Knowledge Card MUST communicate structure and conclusions at a single glance on both `360×792dp` mobile screens and desktop—low cardinality, clean typography, zero cryptic internals, and zero chat-bubble clutter from curation work.
- **Operationally glanceable for the Agent:** Every MCP catalog (`< 500` tokens), Active Context Radar (`<= 1.5 KB`), typed `FolderPolicy`, and `SourceAnchor` MUST be immediately actionable on first read so any agent knows where to look, where to file, and what to keep isolated without guesswork or multi-hop trial-and-error.

Deliver this substrate strictly in **two progressive stages**:

- **Stage 1 (Now):** Session Taxonomy, Topic Folders + Dynamic Time Views, Low-Cardinality Tagging with autonomous `autoWithUndo` Compaction, dedicated `polyglot_taxonomy_*` MCP tools, specialized non-chat UI pills for curation actions, and the policy-scoped Cross-Node **Active Context Radar** (`ADR 0008` `SessionStart` hook).
- **Stage 2 (Wave 4B):** Personal Knowledge Base (**Atomic Knowledge Cards**, **Auto-MOC Topic Hubs**, **In-Situ Originating-Session Distillation** via [ADR 0007 §3.4](./0007-linear-mainline-side-branches-and-turn-graph.md) `session/fork`, symmetric Human + Agent capture over `polyglot_kb_*` MCP, **Index Lens** tear-off retrieval, **Semantic Scrubber**, and **Jump Breadcrumb** portals) built directly on Stage 1's shared anchors, folders, tag catalog, and reversible patch log with **zero schema rewrite**.

---

## Shared Decoupled Infrastructure Spine (Both Stages)

### 1. Strict Decoupling & Cross-Client Ownership Boundaries

| Layer / Repo | Responsibility | Explicit Non-Responsibilities (Hard Boundaries) |
| :--- | :--- | :--- |
| **`packages/polyglot_core/lib/src/knowledge/`** | Pure-Dart domain models, `KnowledgeStore` & `KnowledgeSyncPort` abstract interfaces, `TagNormalizer`, `AliasResolver`, write-time cardinality guards, deterministic `ContextRadarBuilder`, `CurationPatchEngine` (Compaction / Librarian patch applier & undo), and `GroundingValidator`. | Zero imports of `flutter`, `sqlite3`, `dart:ffi`, `app/lib/`, `SessionController`, or `acpd`. |
| **`polyglot/app/` (Desktop Host)** | Dedicated sibling SQLite database **`polyglot_knowledge.db`** implementing `KnowledgeStore` (zero lines added to `polyglot_db.dart`); acts as default **Primary Knowledge Authority** (`rev` linearizer) for C2C sync; thin MCP tool adapter; pluggable `ADR 0008` `SessionStart` hook (`KnowledgeContextRadarHookPlugin`); thin Desktop UI projections. | Never mutates `polyglot.db` / `SessionController` 16 ms streaming hot path, `transcript_entries`, `saveSession` incremental delta writes, or `ADR 0015` cold-unload invariants. |
| **`polyglot-mobile` (Android PDA)** | Consumes `packages/polyglot_core/knowledge` directly; dedicated local **`polyglot_knowledge.db`** cache + `kb_sync_outbox` synced to the tenant's Primary Knowledge Authority over stateless Hub C2C relay; thin Sky Islands UI projections (Stage 1 folders/time/tags + Stage 2 Index Lens, Semantic Scrubber, Jump Breadcrumb, Black Hole Crystallize). | Never forks domain/compaction logic or performs peer-to-peer multi-master SQLite conflict merging. |
| **`polyglot-server` (Go)** | **Pure stateless transport relay (0 bytes of knowledge data persisted).** Forwards `knowledge.*` C2C WS envelopes and `knowledge.changed` invalidations strictly inside verified `userId` tenant boundaries (`internal/hub/knowledge_relay.go`), with zero `kb_*` DB tables or migrations. | **Never persists knowledge content, folders, tags, or cards on server disk/DB**; never routes or broadcasts `knowledge.*` frames across different `userId` tenants. |
| **`polyglot-acpd` (`spec/` + `acpd-core::mcp`)** | Publishes canonical `spec/knowledge-v1.schema.json` wire contract and registers `polyglot_taxonomy_*` (Stage 1) / `polyglot_kb_*` (Stage 2) as **opt-in standard extension schemas** in `crates/acpd-core/src/mcp/extensions.rs` ([ADR 0005](../../../polyglot-acpd/docs/adr/0005-unified-polyglot-mcp-protocol.md)). Core stateless compute runtime remains untouched. | Zero storage/taxonomy logic inside `acpd-core` runtime; neutral headless embedders never forced to mount taxonomy extensions. |

### 2. Four Reusable Structural Primitives

1. **Unified `SourceAnchor(nodeId, sessionId, entryId?)`:**
   - References immutable conversation history without moving or mutating transcripts.
   - `entryId == null` anchors a **Session** (Stage 1 folder filing, tags, and Active Context Radar).
   - `entryId != null` anchors a specific **Transcript Entry** (Stage 2 Atomic Knowledge Card provenance and cross-session Jump Portal target).
   - A single logical `TopicFolder` seamlessly spans Desktop, `Polyglot PDA`, and cloud sessions.

2. **`TopicFolder` / Space with Typed `FolderPolicy` & High Hysteresis:**
   - **Topic as primary hierarchy, Time as dynamic view:** Calendar dates are never baked into folder paths (avoiding `2026-12/topic` fragmentation). UI and queries project `Today / This Week / Month Archive` dynamically over any folder or tag, while Git repository / worktree views remain completely independent.
   - **Fixed-enum `FolderPolicy` (zero cardinality growth):**
     - `scope: isolated | personalMesh` (hard isolation barrier between work/coding repos and personal-life context mesh)
     - `retention: active | parked | archived`
     - `autoFile: bool` (permit autonomous agent filing)
     - `radarEligible: bool` (permit 1-line summaries in Active Context Radar)
   - **Stable UUID + `userPinned` Lock:** Every folder carries an immutable UUID, `anchorTags`, and `userPinned` protection so autonomous compaction or Stage 2 Librarian can never silently split, rename, or discard user-pinned structure.

3. **Low-Cardinality Tag Catalog (`TagEntry` + `TagAlias`) & Grounded FTS5 Split:**
   - **Strict responsibility split:** Policy rules live on `FolderPolicy` enums; high-cardinality entities (venue names, dates, error codes, symbol names, hardware specs) stay out of tags and rely on existing **SQLite FTS5** plus Stage 1 `digestSummary` (<= 140 chars) / Stage 2 verbatim `entities[]`.
   - **Budgets (physical bandwidth & cardinality caps):** Active `TopicFolder`s target **8–15** (hard cap **24**); max **5** tags per session or card; max **2** new tag proposals per call; `digestSummary <= 140` chars; Active Context Radar `<= 1.5 KB` UTF-8.
   - **Write-time guardrails, `autoFile` enforcement & alias folding:** `TagNormalizer` trims, strips `#`, normalizes case, and transparently resolves `TagAlias` on every write so retired synonyms never recur. `KnowledgeEngine` enforces `FolderPolicy.autoFile` at commit time: non-human actors moving/filing a session into an `autoFile: false` folder are rejected fail-closed (`403 auto_file_disallowed`), while unfiled non-locked sessions matching exactly one active `autoFile: true` folder's `anchorTags` are deterministically auto-filed immediately (ambiguous multi-folder matches remain safely in Inbox). Write contracts separate `tags` (canonical reuse) from `proposeNewTags` (capped at `<= 2` per call with short rationale), and session filing never implicitly creates folders.

4. **Event-Sourced Reversible Curation Patch Log (`curation_patch_log`):**
   - Append-only log of typed curation patches carrying `patchId`, `actor: user | agent | librarian`, `operations`, `undoSnapshot`, and `createdAtMs`.
   - **`userPinned` Immutability Invariant:** Any folder, tag binding, session placement, or card field marked `userPinned = true` cannot be mutated by `actor: agent | librarian`.
   - **Zero Background Polling:** Curation and compaction are strictly **event/counter-triggered** (never driven by always-on background polling timers).

---

## Stage 1: Session Taxonomy, Low-Cardinality Tagging & Active Context Radar

### 1. Stage 1 Core Entities (`packages/polyglot_core/lib/src/knowledge/`)

```text
TopicFolder
  id: String                   // immutable UUID
  name: String
  icon / colorToken: String?
  policy: FolderPolicy         // { scope, retention, autoFile, radarEligible }
  anchorTags: List<String>     // canonical tag IDs routing to this folder
  userPinned: bool
  sortOrder: int
  createdAtMs / updatedAtMs: int
  archivedAtMs: int?

SessionOverlay (Keyed by SourceAnchor(nodeId, sessionId, entryId: null))
  anchor: SourceAnchor
  folderId: String?            // null => Inbox / Unfiled
  topicTags: List<String>      // canonical tag IDs (<= 5)
  digestSummary: String?       // rolling 1-line summary (<= 140 chars)
  userPinned: bool
  updatedBy: user | agent
  updatedAtMs: int

TagEntry & TagAlias
  TagEntry: { id, canonicalName, usageCount, lastUsedAtMs, status: active | pruned }
  TagAlias: { aliasNormalized -> canonicalTagId, createdAtMs, reason }
```

### 2. Explicit On-Demand Compaction & Deterministic Write-Time Organization (No Magic Counters)

- **Trigger Policy (Zero Arbitrary Counters, Zero Silent Background Tokens):**
  - Routine organization happens **deterministically at write time** with zero arbitrary session/tag counter thresholds: unambiguous `anchorTags` auto-filing for `autoFile: true` folders in `KnowledgeEngine`, and instant `belongs_to_moc` attachment to existing compatible non-tombstoned MOCs inside `KnowledgeService.crystallizeCard`.
  - Batch taxonomy compaction (`CompactionPlanner`) defaults to **explicit on-demand invocation** (`autoCompactEnabled = false`) via Desktop/Mobile UI or `polyglot_taxonomy_compact` rather than silently firing after arbitrary counters (`15 / 10 / 48`). Hosts may still opt into milestone triggers via `autoCompactEnabled: true` where desired.
- **Three lossless operations (when explicitly invoked):**
  1. **Synonym Merge + Alias:** Fold duplicate/near-duplicate tags into one canonical tag and persist the retired name in `TagAlias`.
  2. **Cold Orphan Prune:** Mark single-use tags idle `> 30 days` (configurable) as `status: pruned`, removing them from the active catalog and Radar budget while keeping all sessions and FTS5 search 100% intact.
  3. **Capped Inbox Promotion:** Promote dense unfiled tag clusters (`>= 4` sessions, configurable) into a `TopicFolder` with stable UUID strictly bounded by `activeFolderSoftCap (24)`.
- **Execution Modes:**
  - `apply` (`autoWithUndo`): Commits an atomic CAS-guarded (`expectedRev`) patch with a full `undoSnapshot` in `curation_patch_log` (archiving/merging folders re-homes sessions losslessly and never deletes transcripts).
  - `dryRun`: Evaluates proposals without mutating state and emits a structured preview report.

### 3. Dedicated Agent MCP Surface (`polyglot_taxonomy_*`)

Expose a cohesive, decoupled `polyglot_taxonomy_*` tool family (mirroring `polyglot_branch_*` and leaving `polyglot_update_session` untouched for workspace/title/pin lifecycle operations). Isolating taxonomy into its own namespace improves agent tool discovery, prevents accidental conflation of Git `workspacePath` / active-tab switching with personal filing, and delivers tight schema guidance enforcing `catalog`-first canonical tag reuse:

- `polyglot_taxonomy_catalog({ nodeId?, includePruned? })` — returns active folders (with `FolderPolicy` & `anchorTags`), canonical tags sorted by frequency, and alias stats in `< 500` tokens.
- `polyglot_taxonomy_list_sessions({ folderId?, tag?, retention?, nodeId?, sinceMs?, limit? })` — queries sessions by logical folder, tag, or time range across nodes.
- `polyglot_taxonomy_file_session({ sessionId, nodeId?, folderId?, tags?, proposeNewTags?, digestSummary? })` — updates the `SessionOverlay` for any local or remote session with Gate 2 normalization, alias folding, `userPinned` respect, and tag caps.
- `polyglot_taxonomy_upsert_folder({ id?, name, policy?, anchorTags?, archived? })` — creates/updates/archives a folder (respecting hard folder cap; archiving never deletes sessions).
- `polyglot_taxonomy_compact({ mode: "dry_run" | "apply" | "undo", patchId? })` — runs evaluation dry-run, applies autonomous compaction, or reverts a logged patch by `patchId`.

### 4. Pluggable Cross-Node Active Context Radar ([ADR 0008](./0008-configurable-lifecycle-event-hooks.md))

Register built-in `KnowledgeContextRadarHookPlugin` on `SessionStart` (mainline only, `< 5 ms` local/mirror read):

- **Hard Isolation (`scope: isolated`):** Work repositories and isolated coding folders receive **only** same-folder / same-workspace context (zero personal-life leakage, preserving full parity with `RecentSessionDigestHookPlugin`).
- **Personal Mesh Radar (`scope: personalMesh` or unfiled personal chat):** Injects a strictly bounded **`<= 1.5 KB` Active Context Radar** containing active `radarEligible` folders (`name` + `anchorTags`), a concise 1-line operational curation hint (`polyglot_taxonomy_file_session` / `polyglot_kb_crystallize`, strictly omitted in `isolated` and strictly inside the 1.5 KB budget), and top recent cross-node 1-line summaries (`[Folder] digestSummary`).
- **Pull-on-Demand Recall:** Full transcripts remain closed in their drawers. On mid-conversation topic shifts, the Radar supplies exact drawer labels and `SourceAnchor` coordinates so the agent immediately invokes `polyglot_read_session` or `polyglot_search_sessions` instead of guessing blind.

---

## Stage 2: Wave 4B Personal Knowledge Base & Auto-Gardening Librarian

Stage 2 layers directly onto Stage 1's `TopicFolder`s, `TagEntry`/`TagAlias` catalog, `SourceAnchor`, SQLite sidecar (`kb_*`), Hub sync, and `curation_patch_log` without altering Stage 1 contracts.

### 1. In-Situ Originating-Session Distillation & Symmetric Human/Agent Capture

Rather than relying on a heavy, cold-start shadow Librarian to guess context from detached logs—or requiring the user to manually remember to save every insight—Stage 2 unifies all knowledge capture around **one execution & MCP contract**:

1. **Originating Session Does Distillation (Warm KV Cache + Cold-Read Fallback, Explicit Trigger Only):**
   - Whenever distillation is explicitly triggered from a single session (user taps Desktop "Distill Session → KB", Mobile Black Hole `◉ N` "Crystallize", or invokes MCP), Desktop executes through `DesktopKnowledgeDistillationAdapter` wired into `KnowledgeService` in `app/lib/app.dart`—preferring **Path A** ([ADR 0007 §3.4](./0007-linear-mainline-side-branches-and-turn-graph.md) native `session.branch.fork` ephemeral `curation` branch on warm locally connected Rust `acpd-core` sessions with guaranteed `pruneBranch` disposal) and degrading cleanly to **Path B** (ephemeral read-only Rust session fed by an `ADR 0015`-compliant cold-read SQLite excerpt with guaranteed `disconnectSession(evict: true)` + `deleteSession` teardown).
   - Zero silent idle LLM sweeps: distillation runs strictly on explicit user/agent invocation, while non-isolated Radar reminds live agents they may call `polyglot_taxonomy_file_session` / `polyglot_kb_crystallize` opportunistically during normal conversation.
   - Only **cross-session synthesis** (fusing cards peeled from multiple distinct sessions in the Black Hole) or explicit **global cross-session Compaction / Auto-MOC consolidation** spawns an ephemeral curation session fed strictly with the selected anchors/catalog.
2. **Symmetric Human + Agent Capture (Never Forgotten):**
   - Every UI spatial capture gesture (peel, fuse, crystallize, file, link) is mirrored 1:1 as an explicit `polyglot_kb_*` / `polyglot_taxonomy_*` MCP tool exposed to the live agent inside the session.
   - Users never have to remember manual filing: the active agent can proactively file the session or crystallize high-signal conclusions (verified root causes, architecture decisions, durable specs/preferences) directly via MCP during normal flow.
3. **Specialized Non-Chat UI Rendering (Zero Conversation Clutter):**
   - Distillation turns, `curation` forks, and `polyglot_taxonomy_*` / `polyglot_kb_*` mutations MUST NOT render as ordinary user/assistant chat bubbles.
   - Clients project them onto a **specialized compact Knowledge / Filing Card Pill** anchored at the relevant turn (expandable on tap, with instant 1-tap `Undo / Dismiss` if an agent ever over-captures), keeping the conversational transcript clean.

### 2. 2.5-Layer Knowledge Architecture

- **L0/L1 (Ephemeral Spatial Workbench — [ADR 0014](./0014-sky-islands-spatial-design-system.md)):** Peeled 2D floating capsules, gravity-fused stacks (`<= 6`), and the off-screen Singularity Black Hole (`◉ N`) acting as the zero-friction **Crystallize → KB** gateway (zero mandatory folder/tag modal prompts at capture time).
- **L2 (Persistent Knowledge Layer — 2.5 Tiers, No Deep Nesting):**
  - **Spaces / `TopicFolder`s + Auto-MOC (`TopicHubCard`):** Reuses Stage 1 `TopicFolder`s as top-level isolation Spaces. Newly crystallized non-pinned atomic cards immediately attach (`belongs_to_moc`) to an existing compatible non-tombstoned active MOC inside the same atomic `CurationPatch`, while new Auto-MOC hubs are synthesized on explicit `consolidate` passes once a topic accumulates a cluster of unclustered cards.
  - **Atomic Knowledge Cards (`KnowledgeCard`):** Distilled conclusions/decisions/root causes containing `title`, `summary`, `entities[]` (verbatim code symbols, error codes, commands, paths for FTS5), `topicTags` (same canonical catalog), `anchors: List<SourceAnchor>` (precise `nodeId + sessionId + entryId`), `scope`, and `userPinned`.
  - **Typed Reversible Graph Edges (`KnowledgeEdge`):** `belongs_to_moc`, `related_to`, `supersedes`, and `contradicts`—never deleting or overwriting superseded cards.
- **L3 (Immutable Raw Archives):** Original session transcripts remain untouched ground-truth evidence reachable in one tap via `SourceAnchor`.

### 3. Four Mandatory Cross-Session Consolidation Invariants

For global Auto-MOC synthesis and cross-session consolidation passes, `packages/polyglot_core/lib/src/knowledge/` enforces four deterministic invariants:

1. **Anti-Clustering-Drift (High Hysteresis & Append-Mostly):** Existing Auto-MOCs keep immutable UUIDs and stable boundaries. Incoming cards attach to existing hubs first (or rest in `Inbox`); splitting/reorganizing existing hubs requires high hysteresis thresholds and never mutates `userPinned` structure.
2. **Anti-False-Supersede (Event-Sourcing & Scoped Edges):** Different environments or contexts (`Windows localhost` vs. `Android proot`) must not silently erase one another. Supersedence is strictly an append-only `supersedes` edge conditioned on matching `scope`, logged in `curation_patch_log` with full undo.
3. **$O(1)$ Constant-Token Two-Stage Funnel:** Librarian never feeds the full knowledge base into an LLM. Stage A runs local millisecond retrieval (`FTS5` + optional lightweight embeddings) to select only **Top-5 related cards + Top-3 candidate MOCs** (~2k tokens); Stage B synthesizes a schema-validated JSON Patch—keeping cost and quality constant from 50 to 50,000 cards.
4. **Hard Grounding (Anti-JPEG Summary Decay):** Atomic cards preserve exact technical tokens verbatim in `entities[]`. Every bullet inside a synthesized Auto-MOC MUST cite at least one valid `[#card_id]` checked by `GroundingValidator`—uncited hallucinated summaries are rejected before commit.

### 4. Stage 2 Spatial Navigation & MCP Extensions

- **Mobile & Cross-Client Surfaces:**
  - **Index Lens (Bottom Bar):** Unified FTS5 + tag/card search showing active Auto-MOCs at rest; **tap** teleports straight to `sessionId#entryId`, while **horizontal tear-off** peels a historical Knowledge Card directly into the current session as a 2D floating capsule without leaving the active chat.
  - **Invisible Semantic Scrubber:** Edge-safe long-thread scrubber appearing only on fast scroll/press, highlighting crystallized/pinned (gold), decision/root-cause (blue), and user-turn (white) landmarks.
  - **Jump Breadcrumb Stack:** Automatic top return pill (`↩ Back to <Session> · #42`) after any cross-session portal jump, allowing users to carry newly torn capsules back to the originating conversation.
- **Stage 2 MCP Extensions (`polyglot_kb_*`):** `polyglot_kb_crystallize` (supports peeling/distilling single or grouped anchors directly from the active session), `polyglot_kb_search`, `polyglot_kb_read`, `polyglot_kb_link_edge`, and `polyglot_kb_consolidate({ mode: "dry_run" | "apply" | "undo" })` backed by the same `KnowledgeStore` and `curation_patch_log`.

---

## Storage, Zero-Data Server Relay, Tenant Isolation & Data Sovereignty

### 1. Dedicated Local Sidecar Database (`polyglot_knowledge.db`)
- **Complete storage decoupling:** Knowledge/taxonomy tables (`kb_folders`, `kb_tags`, `kb_tag_aliases`, `kb_session_overlays`, `kb_curation_patch_log`, `kb_sync_outbox` in Stage 1; `kb_cards`, `kb_card_anchors`, `kb_edges`, `kb_cards_fts` in Stage 2) live in a **dedicated sibling SQLite file `polyglot_knowledge.db`**—never inside `polyglot.db`.
- This adds **zero lines** to `polyglot_db.dart` (already near its `ADR 0010` LOC ceiling), eliminates WAL write-lock contention with `transcript_entries`, and allows independent backup/reset without touching chat transcripts.

### 2. Zero-Data Stateless Server Relay & 5-Rule C2C Sync Contract
`polyglot-server` is strictly a **stateless transport relay holding 0 bytes of persistent knowledge data** (matching [ADR 0013](./0013-first-class-native-voice-and-tiered-storage.md)'s node-autonomy & server-purity invariant):

1. **Primary Knowledge Authority (Single `rev` Linearizer):** One designated user-owned node (default: always-on Desktop `polyglot.exe` host) owns the authoritative `polyglot_knowledge.db` and assigns strictly monotonic `rev` (`1, 2, 3...`) inside a single SQLite transaction. Clients never invent authoritative `rev` numbers. *(Optional future escape hatch for users with no always-on home desktop: plug a BYOK encrypted S3/R2/OSS adapter behind `KnowledgeSyncPort`—`polyglot-server` still holds 0 bytes.)*
2. **Optimistic Local Write + Idempotent Outbox (`clientOpId`):** Mobile/Web/Desktop mutations apply optimistically locally (0 ms UI latency) and enqueue in `kb_sync_outbox` with UUID `clientOpId` + `baseRev`. Online peers submit `knowledge.patch.commit.req` over WS relay immediately; offline peers (e.g. subway tunnel or Primary Node reboot) flush FIFO automatically on `node.presence` reconnect. Primary enforces `UNIQUE(client_op_id)` for 100% retry idempotency.
3. **Zero-Polling Catch-Up + Snapshot Fallback:** On commit at `rev = R`, the Primary emits one ~30-byte `knowledge.changed { authorityNodeId, rev }` event relayed via `/v1/ws`. Peers with `R > localSyncedRev` fetch delta patches (`knowledge.patches.req { afterRev }`), falling back cleanly to `knowledge.snapshot.req` on cold start or large gaps (> 500 patches).
4. **Per-Operation Deterministic Conflict Resolution (Zero Whole-Row Clobber):**
   - **Set ops (`addTags`, `removeTags`, `addAnchor`, `addEdge`):** Commutative set-merge (concurrent offline tags from Desktop and PDA both survive).
   - **Alias folding:** Stale offline tag names fold transparently through `kb_tag_aliases` inside the Primary commit transaction.
   - **Scalar fields (`folderId`, `digestSummary`, `name`):** `userPinned` and `actor: user` unconditionally outrank `actor: agent | librarian`; concurrent `user` scalar edits resolve via deterministic `(clientTimestampMs, deviceId)` LWW with prior values retained in `kb_curation_patch_log`.
   - **Deletes:** Always soft-delete tombstones (`archivedAtMs` / `deletedAtMs`) so offline peers never resurrect deleted items.
5. **At-Most-Once Autonomous Compaction (Optimistic CAS):** Compaction patches carry `expectedRev`; stale concurrent compaction returns `409 compaction_stale` so peers simply pull the committed result instead of duplicating work.

### 3. Three-Layer Tenant Isolation
1. **Fail-Closed Hub Relay Gate (`polyglot-server/internal/hub/knowledge_relay.go`):** Every `knowledge.*` C2C RPC forward (`targetNodeID`) and every `knowledge.changed` broadcast MUST verify **`sender.device.UserID == target.device.UserID`** (rejecting cross-tenant or mismatched-owner targets with `403 forbidden`, and never broadcasting across different `UserID` boundaries; unowned local single-tenant devices with empty `UserID` may only reach other empty-`UserID` local devices, never an owned user's nodes).
2. **Client-Side Tenant-Partitioned Storage:** Local sidecar databases partition cleanly by `(hubServerId, userId)` (e.g., separate DB file per tenant profile) so switching accounts or connecting to another Hub never mixes folders, tags, or Radar digests.
3. **Intra-Tenant Scope Boundary:** Within a tenant, `FolderPolicy.scope: isolated` prevents work/coding workspaces from receiving personal-mesh Context Radar entries.

### 4. Deterministic Markdown Export (Zero Lock-In)
`polyglot_core` provides deterministic lossless Markdown export (YAML frontmatter with immutable UUID, folder, canonical tags, `entities[]`, and `SourceAnchor` links) so the entire knowledge base can be backed up or opened directly in Obsidian / Git at any time.

---

## Execution DAG & Two-Stage Delivery Plan

```text
           [N0 · Contract & MCP Schema SoT (polyglot-acpd)]
        spec/knowledge-v1.schema.json + mcp/extensions.rs
                      /                       \
                     v                         v
   [N1 · Pure-Dart Core (polyglot)]    [N2 · Stateless Tenant Relay (polyglot-server)]
   packages/polyglot_core/knowledge    internal/hub/knowledge_relay.go (0 DB, UserID gate)
             |        \                     /       |        \
             |         \                   /        |         \
             v          v                 v         v          v
  [N3 · Desktop Authority]    [N4 · Mobile PDA Client]       [N7 · Web Projection]
  polyglot_knowledge.db +      local cache + outbox +         polyglot-web
  MCP + ADR0008 Radar Hook     PDA MCP + Radar Hook           src/ext/knowledge/
             |                          |                          |
             v                          v                          |
  [N5 · Desktop Thin UI]      [N6 · Mobile Sky Islands UI]         |
  Folders/Time/Pill/Undo       Home Switch/Pill/360dp Tests        |
              \                         |                         /
               v                        v                        v
        [G1 · Stage 1 Gate: Cross-Node Desktop <-> PDA Radar + dryRun Eval]
                                        |
                                        v
        [N8 · Stage 2 Cards + ADR0007 Fork In-Situ Distill + polyglot_kb_*]
                                        |
                                        v
        [N9 · Stage 2 Spatial Nav (Index Lens/Scrubber/Breadcrumb) + O(1) Auto-MOC]
```

### Live Execution DAG Tracker

Update this table in-place as each node transitions (`Pending` → `In Progress` → `Done` / `Blocked`). Each node lands on its own isolated feature branch/worktree and must pass its deterministic exit gate before downstream dependents merge.

| Node | Stage | Repo | Depends On | Status | Branch / Commit | Notes |
| :--- | :---: | :--- | :--- | :---: | :--- | :--- |
| **N0** | S1 | `polyglot-acpd` | — | `Done` | `main` (`000d290`, merged `feat/adr-0016-knowledge-contract`) | `spec/knowledge-v1.schema.json`, golden fixtures, `mcp/extensions.rs` (`polyglot_taxonomy_*`); `acpd-core` + `acpd-ffi` tests green |
| **N1** | S1 | `polyglot` (`packages/polyglot_core`) | `N0` | `Done` | `main` (`e532362`, merged `feat/adr-0016-knowledge-core`) | Pure-Dart `knowledge/` engine, 5-rule sync reducer, Radar, Compaction, MD exporter; `dart analyze` clean & 30/30 tests green |
| **N2** | S1 | `polyglot-server` (`internal/hub`) | `N0` | `Done` | `main` (`7bcdd88`, merged `feat/adr-0016-knowledge-relay`) | Stateless `knowledge_relay.go` (0 DB, fail-closed `UserID` tenant isolation); `internal/hub` + `internal/protocol` tests green |
| **N3** | S1 | `polyglot` (`app/`) | `N1`, `N2` | `Done` | `main` (`4a1b96f`, merged `feat/adr-0016-desktop-knowledge`) | Desktop `polyglot_knowledge.db` (0 lines in `polyglot_db.dart`), Primary Authority, MCP handler, `ADR 0008` Radar Hook; 22/22 tests green |
| **N4** | S1 | `polyglot-mobile` | `N1`, `N2` | `Done` | `main` (`fe47eec`, merged `feat/adr-0016-mobile-knowledge`) | PDA decoupled knowledge store + Outbox, C2C sync, PDA MCP + Radar Hook; 13/13 tests green |
| **N7** | S1 | `polyglot-web` | `N2` | `Done` | `main` (`8c3cb02`, merged `feat/adr-0016-web-knowledge`) | `src/ext/knowledge/` C2C WS client + store + thin sidebar UI; 105/105 tests & `vite build` green |
| **N5** | S1 | `polyglot` (`app/`) | `N3` | `Done` | `main` (`934e2c7`, merged `feat/adr-0016-desktop-knowledge-ui`) | Desktop thin UI (Topic Folders, Dynamic Time View, Curation Pill, Compaction/Undo Drawer); pushed to `origin/main` |
| **N6** | S1 | `polyglot-mobile` | `N4` | `Done` | `main` (`8b83d68`, merged `feat/adr-0016-mobile-knowledge-ui`) | Mobile Sky Islands thin UI (Home Switch, Curation Pill, Compaction/Undo Sheet); `360x792` gate green; pushed to `origin/main` |
| **G1** | S1 | All | `N5`, `N6`, `N7` | `Done` | All 5 repos pushed (`5ff66e7` / `9ba8b02` / `934e2c7` / `8b83d68` / `492f28b`) | Stage 1 Spear x Shield reviewed and merged to `origin/main` across all 5 repos |
| **N8** | S2 | `polyglot-acpd`, `polyglot-server`, `polyglot`, `polyglot-mobile` | `G1` | `Done` | Local `main`: `acpd` `21c4467`, `server` `691a3d5`, `polyglot` `4691af3` + `19cfed7`, `mobile` `a6168d4` | Wave A1/A2 + B1/B2: Stage 2 schema/golden SoT, 5 `polyglot_kb_*` MCP tools, `GroundingValidator`, local-first FTS5 (`< 5 ms` @ 1k cards), `ADR 0007` `session/fork` distillation, `FolderScope.isolated` cloud-embedding hard gate |
| **N9** | S2 | `polyglot`, `polyglot-mobile` | `N8` | `Done` | Local `main`: `polyglot` `148bfbb`, `mobile` `f1b9410` | Wave C1/C2: Mobile Black Hole `Crystallize -> KB`, Index Lens + tear-off 2D Floating Island, invisible Semantic Scrubber (0 idle tickers), Jump Breadcrumb return stack (`360x792` 48/48 green), Desktop KB Explorer + Graph Inspector + non-chat pills (`53/53` green); awaiting push & `polyglot-mobile` `pubspec.yaml` pin |

### Stage 1 — Session Taxonomy, Low-Cardinality Tagging & Active Context Radar

| Node | Scope | Exit Criteria |
| :--- | :--- | :--- |
| **N0 · Contract & MCP Schema SoT (`polyglot-acpd`)** | Publish `spec/knowledge-v1.schema.json` (domain + 4 `knowledge.*` C2C relay envelopes + golden fixtures) and register `polyglot_taxonomy_*` as opt-in standard extension schemas in `crates/acpd-core/src/mcp/extensions.rs`. | `cargo test` contract suite green; schema docs & golden JSON fixtures verified. |
| **N1 · Pure-Dart Core (`packages/polyglot_core/lib/src/knowledge/`)** | Models (`SourceAnchor`, `TopicFolder`, `FolderPolicy`, `SessionOverlay`, `TagEntry`, `TagAlias`, `CurationPatch`), `KnowledgeStore` / `KnowledgeSyncPort` interfaces, `TagNormalizer`, `AliasResolver`, 5-rule sync/merge reducer, `ContextRadarBuilder`, `CompactionPlanner`, Markdown exporter. | Deterministic invariant tests pass: alias idempotency, 90-day cardinality cap simulation, set-merge & `userPinned` precedence, CAS `expectedRev`, `isolated` zero-bleed proof, `< 1.5 KB` Radar cap, `dryRun` eval report. |
| **N2 · Stateless Tenant-Isolated Relay (`polyglot-server/internal/hub/`)** | Add `knowledge_relay.go` forwarding the 4 `knowledge.*` C2C envelopes with strict fail-closed `UserID` tenant gating (0 DB tables, 0 persisted knowledge bytes). | Go unit tests prove same-tenant C2C delivery, cross-tenant `403 forbidden` rejection, and zero cross-tenant `knowledge.changed` broadcast leakage. |
| **N3 · Desktop Primary Authority, MCP & Radar Hook (`polyglot/app/`)** | Dedicated `polyglot_knowledge.db` (`KnowledgeSqliteStore`, 0 lines in `polyglot_db.dart`), `polyglot_taxonomy_*` MCP handler, `KnowledgeContextRadarHookPlugin` in `SessionHookPipeline`, C2C Primary Authority responder, and `architecture_boundary_test.dart` check. | Agents file/tag local & remote sessions via MCP; `autoWithUndo` + `undo` verified; `< 5 ms` Radar injection; zero regression to `ADR 0015` memory invariants. |
| **N4 · Mobile PDA Client, Cache, MCP & Radar (`polyglot-mobile`)** | Pin updated `polyglot_core` + `polyglot-acpd`; dedicated local `polyglot_knowledge.db` cache + `kb_sync_outbox`; flush/catch-up over stateless Hub relay; PDA `polyglot_taxonomy_*` MCP + Radar hook. | Offline writes queue in `kb_sync_outbox` and sync idempotently on reconnect; PDA ↔ Desktop Radar converges identically. |
| **N5 / N6 / N7 · Multi-Client Thin UI (`polyglot/app`, `polyglot-mobile`, `polyglot-web`)** | Topic Folder + Dynamic Time (`Today / Week / Month`) + Tag filters, compact non-chat Curation/Filing Pills, and optional Undo drawer across all three clients. | Narrow mobile viewport (`360×792`) and Desktop/Web views satisfy Dual Glanceable Legibility without touching Git Project/Worktree workflows. |
| **G1 · Stage 1 Acceptance Gate** | Cross-node live Desktop ↔ `Polyglot PDA` Radar verification + `dryRun` model Compaction benchmark (duplicate reduction, merge accuracy, latency). | Both Dual Glanceable Legibility criteria pass on real hardware before Stage 2 starts. |

### Stage 2 — Wave 4B Personal Knowledge Base & Auto-Gardening Librarian

| Node | Scope | Exit Criteria |
| :--- | :--- | :--- |
| **N8 · Grounded Cards, In-Situ Fork Distillation & `polyglot_kb_*`** | Add `kb_cards`, `kb_card_anchors`, `kb_edges`, `kb_cards_fts` to `polyglot_knowledge.db`, `GroundingValidator`, [ADR 0007 §3.4](./0007-linear-mainline-side-branches-and-turn-graph.md) `session/fork` in-situ distillation, Black Hole `Crystallize → KB`, compact non-chat Knowledge Card pills, and `polyglot_kb_*` MCP extensions. | Zero-friction capture preserves verbatim `entities[]` and exact `sessionId#entryId` links with zero mainline chat pollution; FTS5 search `< 5 ms`. |
| **N9 · Spatial Navigation Closed Loop & $O(1)$ Auto-MOC** | Ship bottom **Index Lens** (search + tear-off to 2D floating island), invisible **Semantic Scrubber**, **Jump Breadcrumb** return stack, and $O(1)$ Top-K Auto-MOC consolidator with scoped `supersedes / contradicts` edges. | Grounding validator rejects 100% of uncited MOC statements; `userPinned` entries survive simulated 1,000-card consolidation untouched; mobile `360×792` tests green with zero idle tickers (`ADR 0014`). |

---

## Consequences

- **Positive:**
  - Single decoupled infrastructure spine serves both immediate cross-device session organization (Stage 1) and the full Wave 4B Knowledge Base (Stage 2) with zero duplicate trees, sync protocols, or rework.
  - Solves context bleed (`isolated` policy boundary) and cross-device context blindness (`<= 1.5 KB` Active Context Radar) simultaneously.
  - Zero human maintenance tax: `autoWithUndo` compaction and the $O(1)$ grounded Librarian run autonomously behind reversible event-sourced patch logs and `userPinned` safety locks.
- **Trade-offs:**
  - Introduces a dedicated sibling database (`polyglot_knowledge.db`) and 4 lightweight `knowledge.*` C2C WS relay envelopes.
  - Because `polyglot-server` holds zero data, live cross-device convergence relies on the tenant's designated Primary Knowledge Node (e.g. always-on home Desktop) being online; while Primary is offline, peers continue working locally and flush `kb_sync_outbox` automatically upon reconnect (with an optional future BYOK encrypted S3/R2/OSS adapter behind `KnowledgeSyncPort` for users without an always-on home host).

---

## Rejected Alternatives

- **Building Session Taxonomy and Wave 4B Knowledge Base as separate systems:** Duplicates folder/space hierarchies, tag governance, sync envelopes, and autonomous curation pipelines, creating irreconcilable drift.
- **Putting taxonomy or KB logic inside `polyglot-mobile` only:** Breaks cross-client parity with Desktop and Web and violates [ADR 0011](./0011-polyglot-pda-android-architecture.md)'s shared `polyglot_core` contract.
- **Embedding folders, tags, or cards inside `acpd-core`:** Violates [ADR 0005](./0005-polyglot-server-and-rust-acpd.md)'s stateless-disk compute boundary.
- **Requiring manual user approval for routine tag compaction:** Imposes ongoing librarian fatigue that leads to abandonment; `autoWithUndo` + `userPinned` locks + `dryRun` evaluation deliver safety without friction.
- **Always-on background polling for compaction or Librarian runs:** Violates the zero-silent-polling red line; counter/event-driven triggers maintain strict bounds at zero idle CPU cost.
