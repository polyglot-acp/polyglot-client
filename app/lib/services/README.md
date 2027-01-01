# `app/lib/services` — Application Services & Cross-Feature BFF Layer

Headless application services coordinating host capabilities, persistence facades, remote relay, and runtime bridges across the client (see [ADR 0003](../../../docs/adr/0003-layering-and-state.md) and [ADR 0010](../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md)).

## Domain Scope
- `acpd-ffi` Hub Protocol v1 engine bridge (`acpd_engine_bridge.dart`, implementing `AcpdProviderBridgePort` and `AcpdSessionBridgePort`).
- Remote Hub Relay client (`hub_relay_service.dart`, composing `HubClientTransport` from `packages/polyglot_core`), C2C Desktop Host RPC handler, Turn Graph RPCs, and mirror store (`relay/`).
- Host feature orchestration: Workspace/Git, Settings, Declarative Hooks (`hooks_config_service.dart`, event-driven watcher `hooks_config_watcher.dart`), External MCP Keyring Gateway (`external_mcp_service.dart`, `PLG-9`), Built-in Browser, Computer Use, Local API, Desktop Knowledge Distillation (`desktop_knowledge_distillation_adapter.dart`), Shell Assistant, Skills Registry, Web Chips (`web_chips/`), Pet Runtime (`pet/`), Command Registry, and Composer History.

## Target Subdomains (Incremental Move-on-Touch)
`acpd/` · `relay/` *(existing)* · `web_chips/` · `workspace/` · `pet/`

## Exclusion Boundaries (Must NOT Enter)
- **No `ui/` imports or Flutter widgets:** Never import `app/lib/ui/`, `package:flutter/widgets.dart`, `material.dart`, `cupertino.dart`, `package:material_ui/*`, or `package:cupertino_ui/*`.
- **No UI-ephemeral interaction state:** Transient viewport/input state machines belong in `app/lib/ui/features/<feature>/controllers/`.
- **No ungrounded magic constants:** Network timeouts, reconnect backoff, debounce intervals, and cache caps must be named constants with documented rationale.

## Upstream / Downstream Map
- **Upstream callers:** `app/lib/ui/` and composition root `app/lib/app.dart`.
- **Downstream callees:** `packages/acp`, `packages/polyglot_core`, `app/lib/infra/`, `app/lib/agents/`, and `app/lib/session/`.
