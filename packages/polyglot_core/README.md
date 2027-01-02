# `packages/polyglot_core` — Pure-Dart Cross-Platform Core Package

Pure-Dart, desktop-free package hosting Polyglot Hub Protocol v1, host-free `HubClientTransport`, application-layer sync primitives, HTTP proxy guard, and shared domain/hook models consumed by both Desktop `app/` and Mobile `polyglot-mobile` (see [ADR 0010](../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md) and [ADR 0011](../../docs/adr/0011-polyglot-pda-android-architecture.md)).

## Domain Scope
- **HTTP transport (`src/http/`):** `PolyglotHttpClient` SOCKS5 proxy guard & bypass rule matcher with injectable environment provider.
- **Hub Protocol v1 & transport (`src/hub/`):**
  - `hub_protocol_types.dart` + `hub_protocol_file_types.dart` — Versioned wire envelope (`HubEnvelope`), REST/WS DTOs (`HubNodeInfo` with optional `peerPublicKey` / `directHints`), approval/file-transfer models, and URL normalization helpers (standalone acyclic libraries).
  - `hub_catalog_json_codec.dart`, `hub_catalog_primitives.dart`, `hub_catalog_entry_types.dart`, `hub_catalog_rpc_types.dart`, `hub_catalog_types.dart` — Acyclic ADR 0007 catalog wire codec, primitives, entry/detail models, RPC DTOs, and `NodeFileStreamSource`.
  - `hub_catalog_pager.dart` + `hub_catalog_pager_parts.dart` — Acyclic catalog pagination/detail projection state (`CatalogProjectionState`) and backward prose/part slicing helpers.
  - `hub_relay_client.dart` — Pure `dart:io` HTTP + WebSocket client (`HubRelayClient`, `HubWebSocketConnection`).
  - `hub_transport_channel.dart` — Pluggable transport contracts (`HubTransportKind`, `HubLinkHealth`, `HubFrameChannel`, `HubBinaryTransferChannel`, `HubBoundLink`, `PeerRouteCandidate`, `ProbeTrigger`, `HubTransportConnector`) and canonical direct-auth handshake transcript/payloads (`DirectAuthTranscript`, `DirectChallengePayload`, `DirectAuthPayload`, `DirectReadyPayload`) (`PLG-41`).
  - `peer_trust_cache.dart` — Offline peer trust anchor cache (`PeerDirectHints`, `PeerTrustRecord`, `PeerTrustCache`) with dual `nodeId`/`peerPublicKey` indices, monotonic revocation epochs, and bounded per-subnet LAN address memory (`PLG-41`).
  - `relay_ws_connector.dart` — Relay WebSocket + HTTP binary adapters (`RelayWsFrameChannel`, `RelayWsBinaryTransferChannel`, `RelayWsHubConnector`) preserving 100% compatibility with `HubClientTransport` (`PLG-41`).
  - `peer_route_coordinator.dart` — Event-driven Happy Eyeballs route coordinator (`PeerRouteCoordinator`, `PeerRouteSwitchedEvent`) with 800 ms LAN / 8000 ms iroh budgets, per-network AP-isolation negative cache, and Make-Before-Break handover (`PLG-41`).
  - `hub_wire_session_bridge.dart` — Host catalog wire bridge with bounded 256-frame delta replay ring and `resetConnection(preserveSessionSeq: true)` for lossless cross-transport `fromSeq` resumption (`PLG-41`).
  - `hub_sync.dart` — Sequence monotonicity guard (`SessionSyncTracker`), prompt retry idempotency (`PromptIdempotencyTracker`, `PromptIdempotencyGuard`), and bounded replay ring (`DeltaReplayBuffer`).
  - `hub_mirror_models.dart` — `HubRelayConnectionState`, `RemoteSessionEntriesPage`, and `RemoteSessionMirror`.
  - `hub_client_transport.dart` + `hub_client_rpc.dart` — Host-free Relay Hub client transport managing WebSocket lifecycle, exponential backoff reconnect, heartbeat watchdog, correlated RPC waiters, node presence/inventory state, and canonical client RPCs.
  - `streaming_delta_coalescer.dart` — Fixed-cadence streaming delta coalescer (`StreamingDeltaCoalescer`, `HubMirrorChangeEvent`, `kDefaultStreamingCoalesceWindow`) and canonical plan-step parser (`parsePlanSteps`) (ADR 0012).
- **Security primitives (`src/security/`):** `WorkspacePathGuard` canonical symlink-safe workspace path confinement helper (ADR 0012).
- **External MCP Keyring Protocol (`src/keyring/`):** Pure-Dart `keyring-protocol-v1` wire models (`keyring_protocol_types.dart`), strict two-plane Control/Data RPC clients (`LoopbackHttpKeyringClient`, `UdsKeyringClient` in `keyring_client.dart`), and stateless `ExternalMcpGatewayDispatcher` (`keyring_external_mcp_handler.dart`) shared by Desktop and Mobile (`PLG-9`).
- **Built-in MCP Runtime (`src/mcp/`):** Acyclic, `part`-free pure-Dart Streamable HTTP MCP runtime shared by Desktop and Mobile (`ADR 0005` / `PLG-73`):
  - `mcp_types.dart` — Shared MCP contracts (`McpToolResult`, `McpCallerSessionState`, `McpCallContext`, `McpTargetRoute`, `McpJsonRpcOutcome`, `McpExternalKeyringBinding`, `McpHostExtension`, `McpEndpointExtension`, `McpHostDelegate`).
  - `mcp_protocol_spec.dart` — `PolyglotMcpProtocolSpec` supporting host-injected `acpd_mcp_protocol_spec_json` maps plus built-in defaults aligned with `acpd-core::mcp` (19 platform-neutral `polyglot_app` core tools incl. branch tools and `polyglot_set_reasoning_effort`, `polyglot_plan` / `update_plan`, `kPlanProtocolInstruction`, `kMainlineBranchSystemInstruction`), strict `parseStrictPlanSteps`, and collision-checked tool catalog assembly.
  - `mcp_http_security.dart` — Per-launch 24-byte Bearer token generation + constant-time check, loopback `Host`/`Origin`/`Content-Type` header validation, bounded 2 MiB UTF-8 body reader, and `URL > Header` caller scope extraction.
  - `mcp_node_identity_enrichment.dart` — Shared session-portal `nodeId`/`nodeName` response enrichment (`enrichMcpSessionToolNodeIdentityBody`).
  - `mcp_reasoning_effort.dart` — Shared `polyglot_set_reasoning_effort` resolver (`McpReasoningEffortResolver`) with canonical tier mapping (`low`/`medium`/`high`/`xhigh`) and safe lower-bound rejection (`none`/`off`/`disabled`/`0`).
  - `mcp_protocol_guards.dart` — Cross-platform protocol invariants: read-only branch write denial (`403 read_only_branch_write_denied`, preserving `polyglot_branch_return` exception), side-branch fan-out depth guard (`409 max_fanout_depth_exceeded`), permission no-escalation & inheritance (`403 permission_escalation_denied`), delegation depth/cycle/self-dispatch checks, and cross-node `nodeId` / session-inferred routing.
  - `mcp_router.dart` — `PolyglotMcpRouter` supporting both JSON-RPC 2.0 and zero-HTTP direct invocation (`invokeToolDirect` / `invokePlanDirect`) with `ExternalMcpGatewayDispatcher` and pluggable `McpHostExtension` support.
  - `mcp_http_server.dart` — `PolyglotMcpHttpServer` serving `/mcp*`, `/plan*`, and optional `McpEndpointExtension` paths on a single `127.0.0.1:0` port with `mcpServersForSession(...)` (automatically stripping `polyglot_plan` and non-read-only endpoints on side branches).
- **Shared domain models (`src/models/`):** `GoalPromptFormat` / `GoalOutcome`, `PendingQuestionPrompt` / `UserQuestion*`, and `AgentStateEvent` / `AgentStateEventBus`.
- **Lifecycle hook schemas & crypto (`src/hooks/`):** `ProtocolHookEvent`, `HookSubscription`, `HostHookInvokePayload`, `HostHookResultPayload`, `LifecycleHookRunner`, `HookConfigDocument`, `HookRuleConfig`, `HookRuleMatcher`, `HookExecutionRecord`, `WorkspaceHookTrustEntry`, and pure-Dart `HookCrypto` (SHA-256 / HMAC-SHA256).

## Exclusion Boundaries (Must NOT Enter)
- **Zero Flutter SDK dependency:** Never import `package:flutter/*`, `material_ui`, or `cupertino_ui`. Use `package:meta/meta.dart` for annotations.
- **Zero desktop plugins or FFI:** Never import `dart:ffi`, `package:acp/acp.dart` (use `package:acp/models.dart`), `window_manager`, `nativeapi`, `webview_cef`, `desktop_webview_window`, `process_runner`, `desktop_window`, or `sqlite3`.
- **Zero desktop host-role orchestration:** `RelayHostHandler`, `AcpdEngineBridge`, `PolyglotLocalApiServer`, `WorkspaceService`, and desktop `SessionController` proxies stay in desktop `app/`.

## Upstream / Downstream Map
- **Upstream callers:** Desktop `app/` (`infra/`, `session/`, `services/`, `ui/`) and future Android/iOS `polyglot-mobile`.
- **Downstream callees:** Dart SDK (`dart:async`, `dart:collection`, `dart:convert`, `dart:io`, `dart:math`, `dart:typed_data`), `package:acp/models.dart`, `package:meta/meta.dart`, and `package:path/path.dart`.
