# `app/lib/services/relay` — Desktop Relay Host, Mirror Store & Turn Graph RPCs

Desktop-only Relay Hub components composed by `HubRelayService` alongside the pure-Dart, host-free `HubClientTransport` in `packages/polyglot_core` (see [ADR 0010](../../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md) and [ADR 0011](../../../../docs/adr/0011-polyglot-pda-android-architecture.md)).

## File Responsibility Index
- `relay_models.dart` — Re-exports cross-platform mirror DTOs from `package:polyglot_core` (`HubRelayConnectionState`, `RemoteSessionEntriesPage`, `RemoteSessionMirror`) and defines desktop-only `RemoteNodeSkillsSnapshot`, `RemoteShellHighlightResponse`, and `RemoteShellAssistantProvider`.
- `relay_mirror_store.dart` — Maintains desktop `SessionController` remote mirrors and routes `session.snapshot` / `session.delta` / `approval.*` / `session.branch.disposed` frames into native UI state.
- `relay_host_handler.dart` — Executes incoming C2C Desktop Host RPCs (`session.shell`, `shell.*`, `node.skills.list`, `node.file.*`, `node.mcp.call`) and forwards session/prompt/approval frames to embedded `acpd-ffi`.
- `relay_host_serialization.dart` — Standalone acyclic serializer (`RelayHostSerialization`) mapping local sessions, projects, and agents into Hub Protocol v1 payloads.
- `relay_catalog_rpc.dart` — Standalone acyclic ADR 0007 catalog pagination, detail, diff, and raw entry-asset RPC client (`RelayCatalogRpcClient`) composed by `HubRelayService`.
- `relay_turn_graph_rpc.dart` — Standalone acyclic ADR 0007 Turn Graph & side-branch RPC client (`RelayTurnGraphRpcClient`) composed by `HubRelayService`.
