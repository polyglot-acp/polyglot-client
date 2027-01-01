# `app/lib/infra` — Host Infrastructure & System Adapters

Lowest layer inside `app/lib/` owning local persistence, transport codecs, loopback control/MCP servers, and OS/desktop system integrations (see [ADR 0003](../../../docs/adr/0003-layering-and-state.md) and [ADR 0010](../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md)).

## Domain Scope
- Local infrastructure utilities (`storage_models.dart`, `host_memory_governance.dart`, `desktop_peer_identity_store.dart`, `safe_uri.dart`, JSON store, app paths, rolling logs, diagnostics bundles) and `acpd-ffi` native runtime bootstrap (`acpd_ffi_service.dart`).
- Wire protocol and sync compatibility shims (`hub_protocol.dart`, `hub_sync.dart`, `http_client_factory.dart`) re-exporting `packages/polyglot_core`.
- Loopback MCP and local HTTP control servers (`127.0.0.1:0`, entry shell `polyglot_local_api_server.dart` composing `packages/polyglot_core`'s `PolyglotMcpHttpServer` + `PolyglotMcpRouter` for `/mcp*` and `/plan*` alongside `/v1/*` REST via acyclic collaborators in [`local_api/`](local_api/README.md)).
- Local external MCP credential gateway sidecar (`keyring/` — [`keyring_sidecar_service.dart`](keyring/keyring_sidecar_service.dart)) managing Desktop `polyglot-keyring serve` with strictly separated Control/Data loopback clients (`PLG-9`).
- Desktop system adapters (process execution, Git worktree inspection, file preview loaders, CEF/CDP browser engines, Computer Use engines, Quick Prompt IPC, window/clipboard/notification bridges).

## Target Subdomains (Incremental Move-on-Touch)
`storage/` · `browser/` · `computer_use/` · `keyring/` *(existing)* · `local_api/` · `mcp/` · `hub/` · `quick_prompt/` · `desktop/`

## Exclusion Boundaries (Must NOT Enter)
- **No upward imports:** Must not import `session/`, `services/`, or `ui/` (enforced at 0 violations by `app/test/architecture_boundary_test.dart`).
- **No Flutter UI widgets:** Never import `package:flutter/widgets.dart`, `material.dart`, `cupertino.dart`, `package:material_ui/*`, or `package:cupertino_ui/*` (legacy exception `cef_browser_engine.dart` is locked shrink-only in `app/test/architecture_boundary_test.dart`).
- **No ungrounded magic constants:** Timeouts, buffer bounds, retry budgets, and chunk sizes must be named constants with documented rationale.

## Upstream / Downstream Map
- **Upstream callers:** `app/lib/agents/`, `app/lib/session/`, `app/lib/services/`, `app/lib/ui/` (window/preview/protocol helpers), and composition root `app/lib/app.dart`.
- **Downstream callees:** `packages/acp`, `packages/polyglot_core`, peer `app/lib/agents/` metadata (`diagnostics_bundle.dart`), Dart/OS APIs, local HTTP/IPC sockets, and native plugins.
