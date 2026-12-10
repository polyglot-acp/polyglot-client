# Polyglot Server (`polyglot-server`) & Rust ACP Daemon (`polyglot-acpd`) Plan

> **ADR:** [ADR 0005](../adr/0005-polyglot-server-and-rust-acpd.md)  
> **Scope:** Cross-device Client ↔ Client relay, Client ↔ Server self-hosting, embedded Web/PWA client, Flutter Phone app, and a single Rust + static-spec ACP Source of Truth.

## 1. Repository Topology

| Repository | Language / Stack | Responsibility |
| :--- | :--- | :--- |
| [`eicc27/polyglot-client`](https://github.com/eicc27/polyglot-client) | Flutter (Dart) | Native Desktop app (Windows / macOS) and future Mobile app (iOS / Android, Milestone 4). |
| [`eicc27/polyglot-acpd`](https://github.com/eicc27/polyglot-acpd) | Static Specs (JSON Schema / YAML) + Rust | **Single ACP SoT.** Holds language-agnostic protocol schemas, provider presets, golden conformance fixtures, codegen helpers, and the Rust `polyglot-acpd-core` engine with **FFI** (zero-IPC-hop Desktop embedding) and **WS/UDS daemon** (server backend) bindings. |
| [`eicc27/polyglot-server`](https://github.com/eicc27/polyglot-server) | Go (+ embedded Web UI) | Self-hostable Hub, Relay, Auth/Pairing, Offline Sync Store, embedded Web/PWA client (`//go:embed`), and Push Notification gateway. Speaks only **Polyglot Node/Hub Protocol v1** (zero raw ACP logic). |

---

## 2. System Architecture & Contract Boundaries

```mermaid
flowchart TB
    subgraph Clients
        D1["Desktop Polyglot A\n(Flutter + FFI acpd)"]
        D2["Desktop Polyglot B\n(Flutter + FFI acpd)"]
        W["Web Client / PWA\n(Embedded in Server)"]
        M["Phone App (M4)\n(Flutter iOS/Android)"]
    end

    HUB["polyglot-server (Go)\nHub · Auth/Pairing · C2C Relay · Sync · Web · Push"]
    TOP["Top Contract: Polyglot Node/Hub Protocol v1\n(Normalized sessions, deltas, approvals, projects/worktrees, queue)"]
    ACPD["polyglot-acpd (Rust)\n1 core crate → FFI lib (Desktop) + WS/UDS daemon (Server)"]
    BOT["Bottom Contract: Raw ACP + Extensions + providers/*.yaml"]
    AGENTS["agy acp · codex-acp · grok · custom ACP"]

    D1 <-->|Outbound WSS| HUB
    D2 <-->|Outbound WSS| HUB
    W <-->|WSS + REST| HUB
    M <-->|WSS + REST + Push| HUB
    HUB <-->|UDS / WS| TOP
    TOP <--> ACPD
    ACPD <--> BOT
    BOT <--> AGENTS
```

### Static vs. Dynamic Split
1. **Static (`polyglot-acpd/spec/`):** Consumable by Dart, Go, Rust, and TypeScript via validation or codegen:
   - `acp-extensions.schema.json`: Standard ACP plus Polyglot extensions (`_session/goal`, `_codex/session/goal_control`, `steerPrompt`, Grok question RPC, `_meta`).
   - `providers/*.yaml`: Declarative provider presets (`antigravity.yaml`, `codex.yaml`, `grok.yaml`) — command/args/env templates, fallback paths, config-slot mappings, extension method names, stderr auth regexes.
   - `hub-protocol-v1.schema.json`: Versioned wire contract for Node registration, Client ↔ Server ↔ Client relay, normalized transcript deltas, permission routing, and cross-device orchestration.
   - `fixtures/*.ndjson`: Golden ACP streams + expected normalized state snapshots for cross-language conformance CI.
2. **Dynamic (`polyglot-acpd` Rust core):** Owns all stateful ACP mechanics and scaling-critical systems work:
   - Deterministic low RAM per warm session & immediate buffer drop for multi-MB tool outputs/diffs.
   - Streaming NDJSON parsing + bounded backpressure channels (`tokio`).
   - OS subprocess lifecycle & clean process-tree teardown (Windows Job Objects / Unix process groups).
   - Single-writer batched WAL SQLite + FTS5 persistence (`rusqlite`).
   - 3-tier cold resume (`session/resume` → `session/load` with replay dedup → `session/new` + delta handoff), per-provider affinity, prompt queue drain, and provider CLI/auth/quota hooks.
   - Two thin bindings over `polyglot-acpd-core`:
     - **FFI mode** (`flutter_rust_bridge` / C-ABI) for 0-perf-tradeoff Desktop integration.
     - **Daemon mode** (`polyglot-acpd` over UDS / loopback WebSocket) as the headless backend for `polyglot-server`.

---

## 3. Milestones

### Milestone 1 (M6.1) — C2C: Polyglot Clients ↔ Server ↔ Polyglot Clients
- **Goal:** Any Desktop Polyglot client can discover, mirror, approve, prompt, and orchestrate sessions running on another Desktop Polyglot client across different devices/networks.
- **Key deliverables:**
  - `hub-protocol-v1` static schema (Device/Node auth & pairing, presence, project/worktree listing, delta transcript subscriptions, distributed approval arbitration, prompt dispatch, cross-device `send_to_session`).
  - `polyglot-server` (Go) Phase 1: outbound NAT-friendly WebSocket Hub, device pairing & token revocation, multiplexed session pub/sub relay, TLS/ACME & optional Tailscale `tsnet`, single static binary + Docker image.
  - `polyglot-client` (Flutter) Hub connector: existing Desktop app connects to `polyglot-server` as both a **Node** (sharing local sessions) and a **Client** (attaching to remote Nodes) — delivering C2C immediately with zero rewrite of local ACP.

### Milestone 2 (M6.2) — C2S: Polyglot Clients ↔ Self-Hosted Server (`polyglot-acpd`)
- **Goal:** Run 24/7 headless coding agents directly on a self-hosted Linux/macOS/Windows server with full session persistence and offline history sync.
- **Key deliverables:**
  - `polyglot-acpd` (Rust) Daemon mode (`WS/UDS`) implementing static `providers/*.yaml`, core ACP + Antigravity/Codex/Grok/Custom adapters, 3-tier resume, delta handoff, and SQLite WAL+FTS5, verified against `fixtures/*.ndjson`.
  - `polyglot-server` (Go) Phase 2: manages local `polyglot-acpd` backend over UDS/WS (identical Node Protocol v1), stores synced session metadata/history cache for offline browsing, and handles reconnect catch-up.

### Milestone 3 (M6.3) — Embedded Web Client Shipped with `polyglot-server`
- **Goal:** Zero-install browser / mobile-web access to both server-hosted agents and online desktop Nodes from the same single `polyglot-server` binary.
- **Key deliverables:**
  - Lightweight Web/PWA frontend embedded via `//go:embed`, speaking the exact same `hub-protocol-v1` REST + WebSocket API.
  - Responsive transcript streaming, diff viewer, approval bar, prompt composer, and device/node switcher.

### Milestone 4 (M6.4) — Flutter Phone App & Desktop Rust FFI Unification
- **Goal:** Native iOS/Android companion app for on-the-go coding supervision, and final unification of Desktop onto Rust `polyglot-acpd` FFI.
- **Key deliverables:**
  - Mobile Flutter target in `polyglot-client` reusing Aerospace design tokens, Markdown/diff/approval widgets, connecting over `hub-protocol-v1`, plus Push notifications (WebPush / APNs / FCM / UnifiedPush) via `polyglot-server`.
  - Desktop Flutter app switches from Dart `packages/acp` + `agents/` + `session/` to `polyglot-acpd` FFI once 100% of golden conformance tests pass — completing the single Rust ACP SoT across every platform.

---

## 4. Security & Performance Guardrails
- **Private-network-first:** Default bind to loopback/private interface or Tailscale `tsnet`; mandatory short-lived pairing codes + per-device revocable tokens; no unauthenticated endpoints.
- **Single-winner approvals:** Server arbitrates permission prompts across multiple attached devices so only the first decision is forwarded to the owning Node and all other clients immediately clear the prompt.
- **M4-H budgets preserved:** Delta-only streaming with 16 ms chunk coalescing over the wire; lazy session header loading; ~0% idle CPU on both `polyglot-acpd` and `polyglot-server`.
