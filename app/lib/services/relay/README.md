# `app/lib/services/relay` — Desktop Relay Host, Mirror Store & Turn Graph RPCs

Desktop-only Relay Hub components composed by `HubRelayService` alongside the pure-Dart, host-free `HubClientTransport` in `packages/polyglot_core` (see [ADR 0010](../../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md) and [ADR 0011](../../../../docs/adr/0011-polyglot-pda-android-architecture.md)).

## File Responsibility Index
- `direct_lan_cert_store.dart` — Pure-Dart ECDSA P-256 self-signed X.509 v3 leaf certificate generator and `0600` PEM persistence store (`DirectLanCertStore` / `FileDirectLanCertStore` / `MemoryDirectLanCertStore`) computing canonical `sha256(cert.der)` fingerprints for TLS pinning (`PLG-42`).
- `direct_lan_server.dart` — Standalone Desktop Direct LAN TLS 1.3 server (`DirectLanServer`) bound independently of loopback `PolyglotLocalApiServer`, performing physical NIC discovery, mutual Ed25519 WebSocket handshakes (`/v1/direct/ws`) into `HostPeerRouter`, and same-port ephemeral-Bearer authorized HTTPS file endpoints (`/files/raw`, `/transfers/{transferId}/chunks`) (`PLG-42`).
- `host_peer_router.dart` — Multi-connection Desktop Host frame router (`HostPeerRouter`) isolating the central `'relay-hub'` uplink from concurrent direct peer links (`PLG-41` / `PLG-42` / `PLG-43`), tracking per-link session subscriptions and bounded `(correlationId -> originLinkId)` unicast reply routes.
- `desktop_peer_trust_sync.dart` — Persists and synchronizes local `PeerTrustCache` with `polyglot-server` (`PUT /v1/devices/me/peer-key` and `GET /v1/devices/trusted-peers`) with monotonic `revocationEpoch` pruning and graceful legacy 404/405 fallback (`PLG-41`).
- `relay_models.dart` — Re-exports cross-platform mirror DTOs from `package:polyglot_core` (`HubRelayConnectionState`, `RemoteSessionEntriesPage`, `RemoteSessionMirror`) and defines desktop-only `RemoteNodeSkillsSnapshot`, `RemoteShellHighlightResponse`, and `RemoteShellAssistantProvider`.
- `relay_mirror_store.dart` — Maintains desktop `SessionController` remote mirrors and routes `session.snapshot` / `session.delta` / `approval.*` / `session.branch.disposed` frames into native UI state.
- `relay_host_handler.dart` — Executes incoming C2C Desktop Host RPCs (`session.shell`, `shell.*`, `node.skills.list`, `node.file.*`, `node.mcp.call`) and forwards session/prompt/approval frames to embedded `acpd-ffi`, routing outbound frames through `HostPeerRouter`.
- `relay_host_catalog_bridge.dart` — Desktop Host adapter around `HubWireSessionBridge` maintaining host process-level `wireSeq` and bounded 256-frame `deltaRing` across link reconnects and cross-transport handovers.
- `relay_host_serialization.dart` — Standalone acyclic serializer (`RelayHostSerialization`) mapping local sessions, projects, and agents into Hub Protocol v1 payloads.
- `relay_turn_graph_rpc.dart` — Standalone acyclic ADR 0007 Turn Graph & side-branch RPC client (`RelayTurnGraphRpcClient`) composed by `HubRelayService`.
