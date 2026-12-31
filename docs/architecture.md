# Polyglot Architecture

## Big picture
- **Flutter Desktop UI & Native Shell (`app/`):** Cross-platform UI shell plus Desktop-native plugins (Built-in Browser MCP, Computer Use MCP, Plan MCP, Unified Local API, Godot Pet runtime, inline Shell assistant, Skills discovery, File Preview/Diff hub).
- **Embedded Rust ACP Runtime (`polyglot-acpd` via `acpd-ffi`):** Stateless-disk, zero-IPC-hop Rust compute engine owning all raw ACP (`stdin`/`stdout` NDJSON JSON-RPC 2.0) subprocess supervision (Win32 Job Objects / Unix process groups), external `providers/*.yaml` adaptation, deterministic session reduction, 16 ms delta coalescing, in-memory sync replay (`fromSeq` / `clientMessageId`), prompt queuing, and 3-tier cold resume (`session.hydrate`).
- **Desktop Storage Plane (`polyglot.db` WAL SQLite):** Owned by the Flutter host (not `acpd-core`) so standalone Desktop cold-starts at ~0% idle CPU with FTS5 search, zero dual-DB friction, and seamless C2C host operation while keeping `acpd-core` cloud-ready and database-free.
- **Loopback MCP & Control Servers:**
  - `PolyglotPlanMcpServer`, `PolyglotBrowserMcpServer`, `PolyglotComputerUseMcpServer`, and `PolyglotLocalApiServer` (`127.0.0.1:0`, per-run Bearer token) plug into `acpd-core` strictly through standard ACP `mcpServers` URLs — `acpd-core` has zero knowledge of desktop-only plugins.
- **Remote Relay & Sync (`HubRelayService` + `hub_sync.dart`):** Connects to `polyglot-server` (Go) over Polyglot Node/Hub Protocol v1 so local sessions (driven by embedded `acpd-ffi`) and remote sessions (driven by `polyglot-server` WebSocket) share one identical Snapshot + Delta ViewModel pipeline.
- **Godot pet runtime (`pet_runtime/`):** Optional separate process fed by `AgentStateEventBus`.

## Layers (bottom → top)
```mermaid
flowchart BT
    ACPD["polyglot-acpd (Rust acpd-ffi)\nStateless-Disk ACP Compute Runtime"] --> BRIDGE["packages/acp (FFI Bridge + Shared DTOs)"]
    BRIDGE --> CORE["packages/polyglot_core (Pure-Dart Hub Protocol · Transport · Sync · Models)"]
    CORE --> INFRA["infra (acpd_ffi · MCP servers · process_runner · shims)"]
    INFRA --> SESSION["session (Thin SessionController · PolyglotDatabase WAL SQLite · Models)"]
    CORE --> SESSION
    BRIDGE --> SESSION
    AGENTS["agents (Provider UI hooks · Quota · Attachments · Custom API env)"] --> SESSION
    CORE --> SERVICES["services (AcpdEngineBridge · HubRelayService · Workspace · Browser · CU · Skills · Shell)"]
    SESSION --> SERVICES
    BRIDGE --> UIKIT["packages/polyglot_ui_kit (Aerospace Theme · Primitives · Markdown · ANSI · Selection)"]
    CORE --> UIKIT
    UIKIT --> UI["ui (Desktop Shell · Features · Shims)"]
    SERVICES --> UI
```

| Layer | Path | Responsibility | Must not |
| :--- | :--- | :--- | :--- |
| Rust ACP Runtime | `polyglot-acpd` (`acpd-ffi`) | Subprocess supervision (Job Objects / pgid), raw ACP JSON-RPC 2.0, `providers/*.yaml`, deterministic `SessionReducer`, 16 ms `DeltaCoalescer`, in-memory `fromSeq`/`clientMessageId` sync, 3-tier cold resume (`session.hydrate`), FIFO prompt queue | Own disk SQLite or depend on Flutter / Desktop plugins |
| FFI Bridge & DTOs | `packages/acp/` | `AcpdFfiBindings`, `AcpdFfiRuntime` (`NativeCallable.listener`), and minimal shared UI DTOs (`ConfigOption`, `ContentBlock`, `PermissionRequest`, `ElicitationRequest`, `PlanEntry`, `TokenUsage`, `GoalSnapshot`) via `acp.dart` and FFI-free `models.dart` | Import Flutter or duplicate ACP reduction |
| Pure-Dart Core | `packages/polyglot_core/` | Desktop-free Hub Protocol v1 wire DTOs & REST/WS client (`hub_protocol_types.dart`, `hub_relay_client.dart`), host-free `HubClientTransport` (`hub_client_transport.dart`, `hub_client_rpc.dart`), `HubSync`, `PolyglotHttpClient`, and shared domain/hook models & crypto (ADR 0011) | Import Flutter, desktop plugins, FFI, or `app/` |
| Shared UI Kit | `packages/polyglot_ui_kit/` | Cross-platform Aerospace theme tokens (`PolyglotColors`, `PolyglotTypography`, `buildPolyglotTheme`), icons/primitives, bundled OFL fonts & Catppuccin SVG assets, `PolyglotCodeHighlight`, Markdown cards & `PolyglotSimpleMarkdown`, `AnsiText`, and `TranscriptSelection` (ADR 0011) | Import desktop native plugins, FFI, `sqlite3`, or `app/` |
| Infra | `app/lib/infra/` | `AcpdFfiService` native FFI bootstrap, `storage_models.dart`, `hub_protocol.dart`, `hub_sync.dart` (`SessionSyncTracker`, `PromptIdempotencyTracker`), `process_runner.dart` (for local shell/git/browser/CU), loopback MCP/Local API servers, `GitWorktreeInspector`, `FilePreviewLoader`, paths, JSON settings store, rolling logs | Know about `session/`, `services/`, or UI |
| Agents | `app/lib/agents/` | External provider customization layer: `AgentRegistry`, zero-token `AgentQuotaFetcher`, `ComposerAttachment` multimodal block encoding, `agent_ports.dart`, Antigravity custom API env builder, auth wizard helpers | Import `session/`, `services/`, or duplicate raw ACP wire parsing |
| Session | `app/lib/session/` | Thin unified `SessionController` ViewModel (local via `acpd-ffi` + remote via `HubRelayService`), `PolyglotDatabase` WAL SQLite + FTS5 (`polyglot_db.dart`), `session_ports.dart`, `skill_models.dart`, immutable `SessionSnapshot` & `TranscriptEntry` models, `SessionManager`, `PendingQuestionPrompt`, `GoalPromptFormat`, `AgentStateEventBus` | Import `services/`, widgets, or speak raw ACP |
| Services | `app/lib/services/` | `AcpdEngineBridge`, `HubRelayService` + `RelayMirrorStore` + `RelayHostHandler` (7 Desktop Host RPCs + direct envelope forwarding to `acpd-ffi`), `WorkspaceService`, `BuiltInBrowserService`, `ComputerUseService`, `ShellAssistantService`, `SkillsRegistry`, `PolyglotLocalApiService`, `CommandRegistry`, `SettingsService` | Import widgets |
| UI | `app/lib/ui/` | `design/` → `shell/` → `features/` (transcript, markdown, composer, approvals, question card, review/preview, plan, changes, usage, settings, palette) | Speak ACP or SQLite directly |

**Dependency rule:** a layer may only import layers below it. Enforced automatically by `app/test/architecture_boundary_test.dart`, while structural decomposition health (acyclicity, anti-fake-split Dart `part` checks, and advisory fan-out/complexity telemetry) is enforced by org-wide `polyglot_guard` (`polyglot-acp/.github` `reusable-guard.yml`; see [ADR 0010](adr/0010-dart-client-governance-and-ui-decomposition.md) for UI feature-folder decomposition, BFF subdomain grouping, and layer `README.md` boundaries).

## Key Runtime Flows

### Unified local & remote state flow (Hub Protocol v1)
- **Local session:** `acpd-core` (Rust FFI) → normalized `SessionSnapshot` / 16 ms `SessionDelta` + `providerAffinities` → `SessionController` → `notifyListeners()` + incremental `O(Δ)` write to `polyglot.db` → widgets rebuild.
- **Remote session:** `polyglot-server` (WSS) → `SessionSyncTracker` (`hub_sync.dart`, seq ordering & gap `fromSeq` catch-up) → `RelayMirrorStore` → `SessionController` → widgets rebuild.
- **Host sharing (C2C):** Incoming `session.*` / `prompt.*` / `approval.*` frames from `polyglot-server` forward straight into embedded `acpd-ffi`; Desktop Host RPCs (`session.shell`, `shell.*`, `node.skills.list`, `node.file.*`, `node.mcp.call`) execute in `RelayHostHandler`.

### Stateless 3-tier cold resume (`session.hydrate`)
- `polyglot.db` persists `(agent_id → acp_session_id, synced_entry_count)` in `session_provider_sessions` alongside transcript entries and the latest `seq`.
- When waking a cold session, Flutter sends `session.hydrate` with saved `providerAffinities`, `initialSeq`, optional `handoffSummary`, and active `mcpServers` URLs.
- Rust `acpd-core` executes Tier 1 (`session/resume`) → Tier 2 (`session/load` with replay dedup) → Tier 3 (`session/new` + handoff summary) and reports updated affinities back to Flutter for persistence.

## State management
Plain Flutter: `ChangeNotifier` / `ValueNotifier` + `ListenableBuilder`. Dependencies are created once in `app.dart` (composition root) and passed down. No third-party state-management framework.

## Event bus
`session/agent_state_event.dart` exposes a stream of agent-state events (`idle`, `thinking`, `talking`, `working`, `needs_permission`, `done`, `error`). The UI, OS notifications, Computer Use guard, and Godot pet runtime subscribe without coupling to `acpd-core`.
