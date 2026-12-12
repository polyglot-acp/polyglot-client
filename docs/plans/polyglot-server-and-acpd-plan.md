# Polyglot Server (`polyglot-server`) & Rust ACP Runtime (`polyglot-acpd`) Plan

> **ADR:** [ADR 0005](../adr/0005-polyglot-server-and-rust-acpd.md)  
> **Scope:** Cross-device Client ↔ Client relay, Client ↔ Server self-hosting, embedded Web/PWA client, Flutter Phone app, pure stateless-disk Rust ACP runtime, and full Flutter Desktop cutover onto Hub Protocol v1 over FFI.

## 1. Repository Topology & Responsibility Split

| Repository | Language / Stack | Responsibility | Storage Ownership |
| :--- | :--- | :--- | :--- |
| [`polyglot-acp/polyglot-client`](https://github.com/polyglot-acp/polyglot-client) | Flutter (Dart) | Cross-platform UI shell (Desktop Windows/macOS + future Mobile iOS/Android), Desktop native plugins (Browser/CU/Plan MCP, Local API, Pet, inline Shell/Preview/Skills), Sync client (`hub_sync.dart`). | Owns local Desktop `polyglot.db` (SQLite + FTS5) for offline standalone & C2C Host mode. |
| [`polyglot-acp/polyglot-acpd`](https://github.com/polyglot-acp/polyglot-acpd) | Static Specs (JSON Schema / YAML) + Rust | **Single ACP SoT (Pure Stateless-Disk Compute Runtime).** Owns specs, external `providers/*.yaml`, golden fixtures, and `acpd-core` exposed via **FFI** (`acpd-ffi`) and **AF_UNIX UDS / WS daemon** (`acpd-daemon`). | **Zero disk DB.** Pure in-memory runtime + `session.hydrate` cold-resume input + in-memory sync ring. |
| [`polyglot-acp/polyglot-server`](https://github.com/polyglot-acp/polyglot-server) | Go (+ embedded Web UI) | Self-hostable Hub, Relay, Auth/Pairing, Application-Layer Sync (`fromSeq` + `clientMessageId`), embedded Web/PWA client (`//go:embed`), Push gateway. Speaks only **Node/Hub Protocol v1** (zero raw ACP). | Database-free for C2C relay (`devices.json` only); pluggable `Store` interface for C2S & Cloud (pure-Go SQLite `modernc.org/sqlite` or PostgreSQL/Cloud DB). |

---

## 2. System Architecture & Contract Boundaries

```mermaid
flowchart TB
    subgraph Clients
        D1["Desktop Polyglot A\n(Thin UI + Native Plugins + Local polyglot.db + FFI acpd)"]
        D2["Desktop Polyglot B\n(Thin UI + Native Plugins + Local polyglot.db + FFI acpd)"]
        W["Web Client / PWA\n(Embedded in Server + sync.ts)"]
        M["Phone App (M4)\n(Flutter iOS/Android + hub_sync.dart)"]
    end

    HUB["polyglot-server (Go)\nHub · Auth/Pairing · C2C Relay · Sync Ring · Pluggable Store · Web · Push"]
    DB[("Optional Server / Cloud Store\n(None for C2C · SQLite · Postgres)")]
    TOP["Top Contract: Polyglot Node/Hub Protocol v1 + Sync Protocol (seq / fromSeq / clientMessageId)"]
    ACPD["polyglot-acpd (Rust — Stateless-Disk Compute Runtime)\n1 core crate → acpd-ffi (Desktop) + acpd-daemon UDS/WS (Server)"]
    BOT["Bottom Contract: Raw ACP + Extensions + External providers/*.yaml"]
    AGENTS["agy acp · codex-acp · grok · custom ACP"]

    D1 <-->|Outbound WSS| HUB
    D2 <-->|Outbound WSS| HUB
    W <-->|WSS + REST| HUB
    M <-->|WSS + REST + Push| HUB
    HUB <--> DB
    HUB <-->|AF_UNIX UDS / WS| TOP
    TOP <--> ACPD
    ACPD <--> BOT
    BOT <--> AGENTS
```

### Static vs. Dynamic Split
1. **Static (`polyglot-acpd/spec/`):** Shared across Dart, Go, Rust, and TypeScript:
   - `acp-extensions.schema.json`: Standard ACP plus Polyglot extensions (`_session/goal`, `_codex/session/goal_control`, `session/steer`, Grok question RPC, `_meta`).
   - `providers/*.yaml`: External declarative provider presets (`antigravity.yaml`, `codex.yaml`, `grok.yaml`) — command/args/env templates, fallback paths, config-slot mappings, extension method names, stderr auth regexes. Vendor-specific UI/quota quirks remain outside `acpd-core`.
   - `hub-protocol-v1.schema.json`: Versioned wire contract for Node registration, Client ↔ Server ↔ Client relay, normalized transcript deltas, `session.hydrate`, `mcpServers`/`ContentBlock[]` passthrough, permission routing, queue control, provider runtime management, and cross-device orchestration.
   - `fixtures/*.ndjson`: Golden ACP streams + expected normalized state snapshots for cross-language conformance CI.
2. **Dynamic (`polyglot-acpd` Rust core — Pure Compute Runtime):**
   - Deterministic low RAM per warm session & immediate buffer drop for multi-MB tool outputs/diffs.
   - Streaming NDJSON parsing + bounded backpressure channels (`tokio`).
   - OS subprocess lifecycle & clean process-tree teardown (Windows Job Objects / Unix process groups / `--exit-on-stdin-eof` watchdog).
   - Pure-protocol session engine: deterministic `SessionReducer`, 16 ms `DeltaCoalescer`, in-memory `DeltaRingBuffer` (`fromSeq` catch-up), `IdempotencyWindow` (`clientMessageId` dedup), 3-tier cold resume via stateless `session.hydrate`, FIFO prompt queue, single-winner approvals, `session.fork` / `session.switch_provider`, and transparent `mcpServers` / `systemPrompt` / `ContentBlock[]` passthrough.
   - **Zero SQLite / Zero Desktop concepts** inside `acpd-core`.
3. **Application-Layer Sync Protocol (1 thin file per target):**
   - `acpd-core/src/sync.rs` (Rust), `polyglot-server/internal/hub/sync.go` (Go), `polyglot-client/app/lib/infra/hub_sync.dart` (Flutter Desktop + Mobile), and future `polyglot-server/web/sync.ts` (Web).
   - Enforces per-session monotonic `seq`, duplicate suppression, gap-triggered `fromSeq` catch-up, and `clientMessageId` prompt retry idempotency cleanly above ACP.

---

## 3. Flutter ↔ Rust Cutover Boundary (Stage 2 Checkpoint)

Once `polyglot-client` migrates local sessions onto `acpd-ffi` Hub Protocol v1 (`acpd_engine_*`), local and remote sessions share the exact same Snapshot + Delta ViewModel pipeline:

| Layer in `polyglot-client` | Disposition | Notes |
| :--- | :--- | :--- |
| `packages/acp` raw transport / client / update parser (`json_rpc.dart`, `acp_client.dart`, `session_updates.dart` parsers) | **Delete** | Replaced by `acpd-core` over `acpd-ffi`; retain only minimal UI DTOs (`ConfigOption`, `ContentBlock`, `PermissionRequest`, `PlanEntry`, `TokenUsage`, `GoalSnapshot`) and `AcpdFfiRuntime`. |
| `app/lib/session/session_reducer.dart` | **Delete (100%)** | Replaced by Rust `acpd-core/src/reducer.rs`. |
| `app/lib/agents/agent_connection.dart` | **Delete (100%)** | Subprocess spawning & ACP handshake owned by Rust `acpd-core`; retain lightweight `AgentError`. |
| `app/lib/session/session_controller.dart` | **Slim to thin ViewModel** | Unified with `SessionController.remote(...)`; removes local ACP lifecycle, 3-tier resume, chunk throttling, and reducer wiring while persisting incoming Rust snapshots/deltas/affinities to `polyglot.db` and assembling `mcpServers` / `ContentBlock[]` attachments. |
| `app/lib/services/relay/relay_host_handler.dart` | **Slim to thin forwarder + Host RPCs** | Deletes `_LocalSessionStreamTracker`, manual diffing, and 16 ms Dart timer; forwards session/prompt/approval envelopes directly to `AcpdFfiService`, keeping only the 7 Desktop Host RPCs (`session.shell`, `shell.*`, `node.skills.list`, `node.file.*`, `node.mcp.call`). |
| `app/lib/infra/polyglot_db.dart` | **Retain (Desktop Storage Plane)** | Preserves existing user history, FTS5 search, capability & quota caches with zero DB migration. |
| `app/lib/ui/` + Desktop native plugins (Browser/CU/Plan MCP, Local API, Pet, Shell Assistant, Skills, File Preview) | **Retain** | Plug into `acpd-core` strictly via standard `mcpServers`, `ContentBlock[]`, `session.entry.append`, and Host RPCs. |

---

## 4. Milestones

### Milestone 1 (M6.1) — C2C: Polyglot Clients ↔ Server ↔ Polyglot Clients *(Completed)*
- Outbound NAT-friendly WebSocket Hub, device pairing & revocable tokens, presence & project/worktree discovery, 16 ms delta streaming, single-winner approval arbitration, remote shell/skills/file-preview/MCP RPCs, and cross-device `@remote-session` handoff (`polyglot-client` PRs #69 & #70, `polyglot-server` PR #2, `polyglot-acpd` PR #2).

### Milestone 2 (M6.2) — C2S Bridge, Stateless Rust `acpd`, & Sync Protocol *(In Progress)*
- Stateless-disk `polyglot-acpd` (`acpd-core` + `acpd-daemon` UDS/WS + `acpd-ffi`), `polyglot-server` managed sidecar & `AF_UNIX` UDS bridge, application-layer Sync Protocol (`fromSeq` + `clientMessageId`) across Rust/Go/Flutter, and pluggable Go `Store` interface for self-hosted/cloud history.

### Milestone 3 (M6.3) — Desktop Rust FFI Unification & Embedded Web Client
- Seamless replacement of Flutter's Dart ACP/reducer/session-engine/relay-diff stack with embedded Rust `acpd-ffi` over Hub Protocol v1 (Stage 2 checkpoint).
- Embedded Web/PWA frontend (`//go:embed`) inside `polyglot-server` speaking Hub Protocol v1 + `sync.ts`.

### Milestone 4 (M6.4) — Flutter Phone App & Push Gateway
- Native iOS/Android companion app in `polyglot-client` reusing Aerospace UI widgets + `hub_sync.dart`, plus Push notifications (WebPush / APNs / FCM / UnifiedPush) via `polyglot-server`.

---

## 5. Security & Performance Guardrails
- **Private-network-first:** Default bind to loopback/private interface or Tailscale `tsnet`; mandatory short-lived pairing codes + per-device revocable tokens; no unauthenticated endpoints.
- **Single-winner approvals:** Server arbitrates permission prompts across multiple attached devices so only the first decision is forwarded to the owning Node and all other clients immediately clear the prompt.
- **M4-H budgets preserved:** Delta-only streaming with 16 ms chunk coalescing over the wire; lazy session header loading; ~0% idle CPU on both `polyglot-acpd` and `polyglot-server`.
