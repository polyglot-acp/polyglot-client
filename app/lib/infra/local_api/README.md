# `app/lib/infra/local_api` — Loopback REST & MCP Server Modules

Acyclic collaborators composed by `../polyglot_local_api_server.dart` to serve the authenticated `127.0.0.1:0` control REST API (`/v1/*`) and Streamable HTTP MCP endpoint (`/mcp*`) (see [ADR 0003](../../../../docs/adr/0003-layering-and-state.md) and [ADR 0010](../../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md)).

## File Responsibility Index
- `local_api_contracts.dart` — Zero-internal-dependency leaf contracts (`LocalApiResponse`, `PolyglotLocalApiDelegate`, `RemoteMcpToolForwarder`, `RemoteNodesSummaryProvider`, `ExternalMcpBridgeBinding`) shared by the loopback server and `../local_mcp_extension.dart`.
- `local_api_mcp_tool_schemas.dart` — Builds Desktop's `tools/list` catalog from Rust `acpd-ffi`'s canonical MCP protocol specification (`AcpdMcpProtocolSpec`, ADR 0005), applying minimal Desktop-only orchestration overlays, mounting Rust's `polyglot_set_ui_mode` standard extension, mounting exact `PLG-8`/`PLG-9` `polyglot_external_mcp_search`/`polyglot_external_mcp_call`/`polyglot_external_mcp_configure` schemas when wired, and merging registered host extensions with `nodeId` parameter injection.
- `local_api_rest_router.dart` — `LocalApiRestRouter`: resource-oriented `/v1/health`, `/v1/projects`, worktree, session, search, diff, message, and idle-reap HTTP+JSON routing.
- `local_api_mcp_executor.dart` — `LocalApiMcpExecutor`: domain-grouped local execution of built-in `polyglot_*` MCP tools (external MCP keyring bridge, projects/worktrees, sessions, side-branch guardrails, and `polyglot_set_ui_mode`), shared with inbound Relay Hub `node.mcp.call` dispatches.
- `local_api_mcp_protocol.dart` — `LocalApiMcpProtocol`: Streamable HTTP `/mcp*` framing, `URL > Header` caller-scope extraction across all 4 scoped path shapes, JSON-RPC 2.0 dispatch, remote `nodeId` forwarding, extension-chain traversal, and session-portal node identity enrichment.
