# Polyglot Architecture

## Big picture
- **Flutter host app (`app/`):** native desktop UI talking to coding agents over **ACP** (NDJSON JSON-RPC 2.0 over stdin/stdout).
- **Agents** (**Antigravity** `agy acp`, **Codex** `@agentclientprotocol/codex-acp`, or any **Custom ACP** CLI) run as child processes and perform all model calls, file edits, and shell commands themselves.
- **WAL SQLite store (`polyglot.db`):** persists sessions, transcripts, diffs, plans, per-provider ACP session affinity, custom agent profiles, cached capabilities, and 5-min quota snapshots so Polyglot cold-starts with zero idle agent processes.
- **Loopback Plan MCP server (`PolyglotPlanMcpServer`):** lightweight local HTTP MCP endpoint (`127.0.0.1`, ephemeral port, per-run Bearer token) attached when agents advertise HTTP MCP support (e.g. Codex) so live `update_plan` tool calls stream into the Plan tab cleanly.
- **Unified Local Control API (`PolyglotLocalApiServer` + `PolyglotLocalApiService`):** single loopback server (`127.0.0.1:0`, per-launch Bearer token written to `0600` `api.json`) serving authenticated HTTP+JSON REST (`/v1/health`, `/v1/projects`, `/v1/projects/{id}/worktrees`, `/v1/sessions`) and Streamable HTTP MCP (`/mcp`, server `polyglot_app`) for managing Projects, Git worktrees, and Sessions (and future cross-session reading & guarded orchestration; see [plans/agent-polyglot-interaction-and-projects.md](plans/agent-polyglot-interaction-and-projects.md)).
- **Godot pet runtime (`pet_runtime/`):** optional separate process (M5) fed by the agent-state event bus.

## Layers (bottom → top)
```mermaid
flowchart BT
    ACP["packages/acp (pure Dart)"] --> AGENTS["agents"]
    INFRA["infra"] --> AGENTS
    AGENTS --> SESSION["session"]
    SESSION --> SERVICES["services"]
    SERVICES --> UI["ui"]
```

| Layer | Path | Responsibility | Must not |
| :--- | :--- | :--- | :--- |
| ACP protocol | `packages/acp/` | NDJSON JSON-RPC transport, request/response matching, typed ACP messages (`session/*`, `authenticate`, `logout`, `elicitation/create`, `elicitation/complete`, `session/request_permission`) | Import Flutter or anything from `app/` |
| Infra | `app/lib/infra/` | Process spawning & Windows `.cmd`/`.exe` resolution (`process_runner.dart`), `PolyglotDatabase` WAL SQLite (`polyglot_db.dart`), `GitWorktreeInspector` (`git_worktree_inspector.dart`), `PolyglotPlanMcpServer`, `PolyglotBrowserMcpServer`, `PolyglotComputerUseMcpServer`, `PolyglotLocalApiServer` (`polyglot_local_api_server.dart`), native OS browser launcher (`platform_browser.dart`), paths, JSON settings store, rolling logs, OS notifications | Know about UI |
| Agents | `app/lib/agents/` | `AgentProfile`, `AgentAdapter` slot unification (`model`, `thought_level`, `speed`, `mode`, `collaboration_mode`), `AgentRegistry` + capability cache, `AgentConnection`, zero-token `AgentQuotaFetcher` (`agent_quota.dart`), `ComposerAttachment` | Know about UI |
| Session | `app/lib/session/` | Immutable `SessionSnapshot`, `ProviderSessionAffinity`, `TranscriptEntry` models, pure `SessionReducer`, `SessionController` (3-tier resume + per-provider affinity + delta handoff), `SessionManager` (`Fork & Review`), `PendingQuestionPrompt` (`user_question.dart`), `GoalPromptFormat` (`goal_format.dart`), `AgentStateEventBus` | Import widgets |
| Services | `app/lib/services/` | Projects & Workspaces/Worktrees (`workspace_service.dart`), `PolyglotLocalApiService` (`local_api_service.dart`), workspace file indexer (`workspace_file_indexer.dart`), `CommandRegistry` (palette + shortcuts + menus), `SettingsService` | Import widgets |
| UI | `app/lib/ui/` | `design/` (Aerospace theme, status-safe accent presets, typography, Catppuccin file/provider icons, motion) → `shell/` (title bar, sidebar, right context panel) → `features/` (transcript, markdown, composer, approvals, question card, review, plan, changes, usage, settings, palette) | Speak ACP directly |

**Dependency rule:** a layer may only import layers below it.

## Key Runtime Flows

### One-way state flow
- Agent → `packages/acp` → `SessionController` → pure `SessionReducer` → new immutable `SessionSnapshot` → `notifyListeners()` + atomic SQLite write → widgets rebuild.
- User action → `SessionController` / service method → ACP request (`session/prompt`, `session/set_config_option`, `session/cancel`, `elicitation/create` reply, `session/request_permission` reply).

### 3-tier cold resume & per-provider session affinity
- Every session stores a `providerSessions` map (`session_provider_sessions` table in SQLite) tracking `(agent_id → acp_session_id, synced_entry_count)`.
- When connecting to a previously used provider (after app restart or switching `Antigravity ↔ Codex`):
  1. **Tier 1:** `session/resume` with that provider's saved `acp_session_id`.
  2. **Tier 2:** `session/load` (suppressing replayed historical chunks to avoid transcript duplication).
  3. **Tier 3:** `session/new` + automatic upgrade to a **full** structured `<polyglot_handoff_context>` summary from entry `0`.
- When Tier 1/2 succeeds on a return switch, only the **delta** of turns/diffs introduced by other providers after `synced_entry_count` is injected—preserving each provider's full native context and cache.

## State management
Plain Flutter: `ChangeNotifier` / `ValueNotifier` + `ListenableBuilder`. Dependencies are created once in `app.dart` (composition root) and passed down. No third-party state-management framework.

## Event bus
`session/agent_state_event.dart` exposes a stream of agent-state events (`idle`, `thinking`, `talking`, `working`, `needs_permission`, `done`, `error`). The UI and OS notifications subscribe today; M5 plugins and M6 remote control will subscribe without touching core UI.

## Folder layout
```text
packages/acp/
  lib/src/            # json_rpc_peer, acp_client, models, session_updates, elicitation
  test/               # protocol & fixture tests
app/lib/
  main.dart, app.dart
  infra/              # polyglot_db, process_runner, polyglot_plan_mcp_server, platform_browser, ...
  agents/             # agent_profile, agent_adapter, agent_registry, agent_connection, agent_quota, ...
  session/            # transcript_models, session_reducer, session_controller, user_question, goal_format, ...
  services/           # workspace_service, workspace_file_indexer, command_registry, app_settings
  ui/{design,shell,features}/
pet_runtime/  plugins/  docs/
```
