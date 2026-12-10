# ADR 0005: Separate Go Hub Server (`polyglot-server`) and Rust ACP Daemon (`polyglot-acpd`)
- **Status:** Accepted (2026-12-11)
- **Decision:** Split the multi-device and self-hosted server architecture across three focused repositories with a single ACP Source of Truth:
  1. **`eicc27/polyglot-client` (Flutter/Dart):** Desktop (Windows/macOS) and future Mobile (M6.4) UI clients.
  2. **`eicc27/polyglot-acpd` (Static Specs + Rust):** Owns the static language-agnostic protocol/provider specs (`spec/`: ACP + extensions JSON Schema, `providers/*.yaml`, Hub/Node Protocol v1, golden conformance fixtures, and codegen) **plus** the single dynamic Rust ACP engine (`polyglot-acpd-core`) exposing two thin bindings: **FFI** (`flutter_rust_bridge` / C-ABI for zero-IPC-hop Desktop integration) and **WS/UDS daemon mode** (`polyglot-acpd` headless backend for servers).
  3. **`eicc27/polyglot-server` (Go):** Self-hostable Hub/Relay/Sync server with embedded Web/PWA client (`//go:embed`), optional Tailscale `tsnet`, TLS/ACME, and mobile Push notifications. Speaks only the normalized **Node/Hub Protocol v1** (never raw ACP).
- **Why:**
  - **1 ACP SoT without rewriting twice:** Static ACP/extension schemas and provider manifests are shared across Dart, Go, Rust, and TypeScript, while dynamic ACP state transitions (3-tier resume, replay dedup, delta handoff, prompt queue, SQLite WAL+FTS5, subprocess/Job-Object hygiene) live in one Rust engine.
  - **Workload fit:** Rust matches the ACP engine's real scaling bottlenecks (deterministic low RAM per warm session, zero GC pauses on multi-MB tool-output bursts, strict subprocess cleanup, batched SQLite WAL writes, exhaustive state-machine types, and direct Flutter FFI). Go matches the Hub server's workload (concurrent WebSocket fan-out, NAT-friendly outbound device relay, `tsnet`, single static cross-compiled binary with `//go:embed` Web UI).
  - **Incremental delivery:** Milestone 1 (Client ↔ Server ↔ Client) ships immediately against the existing Flutter desktop engine over Node/Hub Protocol v1, without blocking on a big-bang rewrite.
- **Rejected:**
  - Maintaining separate Dart and Go ACP implementations (violates 1 ACP SoT; high drift risk across ~18k LOC of provider/session logic).
  - Putting raw ACP/provider quirks directly into the Go Hub server (couples network relay/sync/web concerns to rapidly changing agent CLI specifics).
  - Keeping the self-hosted server inside `polyglot-client` (drags Flutter/CEF/Godot desktop concerns into Linux/Docker headless deployments).
