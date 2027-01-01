# `app/lib/infra/local_api` — Loopback REST & Desktop MCP Host Adapters

Acyclic collaborators composed by `../polyglot_local_api_server.dart` alongside `packages/polyglot_core`'s shared `PolyglotMcpHttpServer` and `PolyglotMcpRouter` to serve the authenticated `127.0.0.1:0` control REST API (`/v1/*`) and built-in Streamable HTTP MCP endpoints (`/mcp*` and `/plan*`) (see [ADR 0003](../../../../docs/adr/0003-layering-and-state.md), [ADR 0005](../../../../docs/adr/0005-polyglot-mcp-protocol.md), [ADR 0010](../../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md), and `PLG-75`).

## File Responsibility Index
- `local_api_contracts.dart` — Zero-internal-dependency leaf contracts (`LocalApiResponse` typedef onto `McpToolResult`, `PolyglotLocalApiDelegate extends McpHostDelegate`, `RemoteMcpToolForwarder`, `RemoteNodesSummaryProvider`) passed directly into `PolyglotMcpRouter` with zero intermediate forwarding wrapper.
- `desktop_ui_mode_mcp_extension.dart` — Desktop `McpHostExtension` mounting `polyglot_set_ui_mode` onto `PolyglotMcpRouter` from Rust `acpd-ffi`'s canonical schema.
- `local_api_rest_router.dart` — `LocalApiRestRouter`: resource-oriented `/v1/health`, `/v1/projects`, worktree, session, search, diff, message, and idle-reap HTTP+JSON routing mounted via `PolyglotMcpHttpServer.onUnhandledRoute`.
