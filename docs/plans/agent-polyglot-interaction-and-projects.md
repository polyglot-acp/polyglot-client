# Polyglot Plan: Project–Workspace Decoupling & Agent ↔ Polyglot Interaction

> **Status:** Active architectural plan (2026-12-08).
> **Motivation:** M1–M4 built a strong single-thread multi-provider ACP workbench with cross-provider relay, Preview Hub, Browser MCP, and Computer Use MCP. The next pillar upgrades Polyglot from a single-thread ACP host into an **Agent-addressable multi-session workbench** where Projects, Git Worktrees, cross-session references, inline turn quotes, and guarded cross-session orchestration work as first-class primitives.

---

## 1. Problem Statement & Core Gaps

1. **Project vs. Workspace (Git Worktree) Coupling:**
   - Binding `1 folder = 1 project` breaks as soon as parallel agents or developers use `git worktree add` (or multi-directory projects). Each worktree gets treated as an unrelated folder instead of a workspace inside the same logical Project.
2. **No Cross-Session References or Cross-Session Reading:**
   - Users cannot `@`-reference another session inside the composer, and agents running in session B cannot read transcripts, plans, or diffs produced in session A.
3. **No Inline Turn Output Quoting / Commenting:**
   - Users can select text inside a rendered assistant turn, but cannot quote a specific excerpt (or code/diff block) with structured provenance (`sessionId`, `entryId`, `turnIndex`) to comment on it inline—similar to PR review annotations.
4. **Incomplete Agent ↔ Polyglot Control Loop:**
   - Agents need a structured, loopback-authenticated control plane (`polyglot_app` MCP + REST) to create/manage projects and worktrees, spawn sessions, inspect other sessions, and (behind explicit user guardrails) send follow-up prompts to sibling sessions without resorting to fragile Computer Use UI automation against Polyglot itself.

---

## 2. Target Architecture

### Pillar 0 — Project ↔ Workspace / Worktree Decoupling *(Delivered in Phase 1 / Foundation PR)*

Decouple **logical `ProjectRecord`** from **concrete execution directory (`workspacePath`)**:

```mermaid
flowchart TD
    P["ProjectRecord (id, name, rootPath, gitCommonDir, extraWorkspacePaths, pinned)"]
    W1["Main Workspace (rootPath, branch: main)"]
    W2["Git Worktree (../repo-wt-feat, branch: feat/x)"]
    W3["Linked Folder (optional non-Git directory)"]
    S1["Session A (workspacePath = W1)"]
    S2["Session B (workspacePath = W2)"]
    P --> W1
    P --> W2
    P --> W3
    W1 --> S1
    W2 --> S2
```

- **Logical Project (`ProjectRecord`):** Persisted in `settings.json` (`projects`, backward-compatible with legacy `projectFolders`). Stores `id`, `rootPath`, optional custom `name`, resolved `gitCommonDir`, optional `extraWorkspacePaths`, `pinned`, and `createdAtMs`.
- **Live Workspace / Worktree Discovery (`GitWorktreeInspector` in `app/lib/infra/git_worktree_inspector.dart`):**
  - Fast `< 1 ms` filesystem `.git` directory/file inspection extracts `gitCommonDir` with zero subprocess spawns for non-Git folders.
  - Runs `git -C <rootPath> worktree list --porcelain` on demand to enumerate active worktrees, branches, detached HEAD states, and disk existence.
  - Supports `git worktree add` (`createWorktree`) for spawning isolated parallel workspaces directly from the UI or `polyglot_app` API.
- **Automatic Session Aggregation (`WorkspaceService.resolveProjectForWorkspace`):**
  - Resolves any session's `workspacePath` back to its owning `ProjectRecord` via (1) `rootPath` / `extraWorkspacePaths` match, (2) discovered worktree path match, or (3) shared `gitCommonDir` match.
  - Sidebar `PROJECTS` groups all non-pinned sessions belonging to a Project under one collapsible project row, showing a quiet worktree/branch pill on sessions running in secondary worktrees.
- **Local Control API Foundation (`PolyglotLocalApiServer` — REST `/v1` + MCP `/mcp`):**
  - Canonical REST endpoints: `/v1/health`, `/v1/projects` (`GET`/`POST`/`PATCH`/`DELETE`), `/v1/projects/{id}/worktrees` (`GET`/`POST`), `/v1/sessions` (`GET` with `projectId` / `workspacePath` / `folderPath` / `pinned` / `limit`, `POST` with `projectId` or `workspacePath`, `GET`/`PATCH`/`DELETE` by ID). Legacy `/v1/folders` aliases remain supported.
  - Canonical `polyglot_app` MCP tools: `polyglot_list_projects`, `polyglot_add_project`, `polyglot_update_project`, `polyglot_remove_project`, `polyglot_list_worktrees`, `polyglot_create_worktree`, `polyglot_list_sessions`, `polyglot_create_session`, `polyglot_update_session`, `polyglot_delete_session`.

---

### Pillar 1 — Cross-Session References & Cross-Session Reading *(Phase 2 PR)*

- **User-Facing Session References (`ComposerAttachmentKind.session`):**
  - Extend `@` context picker in `ComposerBar` to search both workspace files/folders and Polyglot sessions (plus a `"Reference in active session"` action in the sidebar session menu).
  - Serialize referenced sessions into compact `<polyglot_referenced_session id="..." title="..." project="..." workspace="...">` metadata headers rather than dumping entire transcripts into the prompt, instructing the agent to fetch details on demand via MCP.
- **Read-Only Cross-Session MCP & REST Endpoints:**
  - `polyglot_read_session(id, tailTurns?, fromEntry?, includeDiffs?, includePlan?)` / `GET /v1/sessions/{id}/transcript` — bounded paginated/windowed transcript & plan retrieval.
  - `polyglot_search_sessions(query, projectId?, limit?)` / `GET /v1/sessions/search` — powered by Polyglot's existing SQLite FTS5 index (`PolyglotDatabase.searchTranscripts`).
  - `polyglot_read_session_diffs(id)` / `GET /v1/sessions/{id}/diffs` — structured file diff summary from a sibling session.

---

### Pillar 2 — Inline Turn Output Quoting & Commenting *(Phase 2 PR)*

- **User-Facing Quote Interactions:**
  - **Selection Quote:** Selecting text inside any assistant turn (`SelectionArea` in `MarkdownView` / diff / tool output) surfaces a **`Quote & Comment`** action that attaches a structured `ComposerAttachmentKind.quote` card above the composer (`sourceSessionId`, `entryId`, `turnIndex`, `agentId`, `quotedText`, optional `filePath`/`lineRange`).
  - **Block / Turn Quote:** Quiet hover `Quote` action on assistant turns and fenced code blocks for 1-click quoting; supports attaching multiple quotes in a single review-style prompt.
- **Transcript Echo & Structured Prompt Context:**
  - Sent `UserPromptEntry` renders compact clickable quote pills above the comment; clicking jumps to and highlights the original turn.
  - Serializes to ACP as `<polyglot_quote session_id="..." entry_id="..." turn="N">...</polyglot_quote>` paired with the user's commentary so any ACP agent unambiguously understands the referenced passage.

---

### Pillar 3 — Agent-Driven Cross-Session Messaging & Guardrails *(Phase 3 PR)*

- **Control Tools & Endpoints:**
  - `polyglot_send_to_session(sessionId, prompt, waitForTurn?: bool, timeoutSec?)` / `POST /v1/sessions/{id}/messages` — dispatches a prompt to another open or newly created session, optionally awaiting turn completion and returning a bounded summary (or returning immediately for asynchronous orchestration).
- **Mandatory Safety & Control Guardrails (User in Control):**
  - **Explicit Settings Policy:** Opt-in toggle and approval policy (`Always ask`, `Auto-allow within same Project`, `Allow all`) controlling whether an agent may trigger turns in another session.
  - **Loop & Recursion Guard:** Track `originSessionId` and `delegationDepth` (default max depth `2`, cycle detection rejecting `A -> B -> A` ping-pong loops) to prevent runaway token burn.
  - **Clear UI Provenance & Instant Stop:** Messages dispatched by another session display a quiet `From session: <title>` attribution pill, and the user can cancel any session turn at any time.

---

## 3. Rollout Plan

| Phase | PR Scope | Status |
| :--- | :--- | :--- |
| **Phase 1 (Foundation)** | Docs sync (`ROADMAP`, `architecture`, `UI_SPEC`, this plan), **Project ↔ Workspace/Worktree decoupling** (`ProjectRecord`, `GitWorktreeInspector`, `WorkspaceService`, sidebar Project aggregation + worktree badges, Aerospace `ProjectFolderDialog` & searchable `ProjectWorktreesDialog`, Local Control API `/v1/projects` + `/worktrees` + `polyglot_app` MCP), responsive single-line composer toolbar, and macOS `AccessibilityBridge` crash fix | **Merged (PR #25)** |
| **Phase 2 (Context & Review)** | `ComposerAttachmentKind.session` & `.quote`, `@` session picker + sidebar quick-reference, inline selection **`Quote & Comment`** + turn/code-block quoting with jump-back provenance, read-only cross-session MCP/REST (`polyglot_read_session`, `polyglot_search_sessions`, `polyglot_read_session_diffs`), and zero-polling event-driven Git worktree watcher | **In Progress (Phase 2 PR)** |
| **Phase 3 (Orchestration)** | Guarded `polyglot_send_to_session`, approval policy settings, recursion/cycle protection, and cross-session message provenance UI | Planned (Follow-up PR) |
