# `app/lib/agents` — External Provider Profiles, Quota & Attachment Encoding

Host-side customization and presentation metadata for external ACP coding agents (see [ADR 0003](../../../docs/adr/0003-layering-and-state.md) and [ADR 0010](../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md)).

## Domain Scope
- Provider registry, profile metadata (`agent_capability_profile.dart`), auth/detection helpers, and custom API environment builders.
- Zero-token provider quota fetchers and structured provider error classification.
- Multimodal `ComposerAttachment` encoding into ACP `ContentBlock` payloads.

## Exclusion Boundaries (Must NOT Enter)
- **No upward imports:** Must not import `session/`, `services/`, or `ui/` (invert dependencies through narrow ports in `agent_ports.dart`; enforced at 0 violations by `app/test/architecture_boundary_test.dart`).
- **No Flutter UI widgets:** Never import `package:flutter/widgets.dart`, `material.dart`, `cupertino.dart`, `package:material_ui/*`, or `package:cupertino_ui/*`.
- **No raw ACP JSON-RPC parsing or subprocess supervision:** Provider wire quirks and process trees live in Rust `polyglot-acpd` (`providers/`).

## Upstream / Downstream Map
- **Upstream callers:** peer `app/lib/infra/` (`diagnostics_bundle.dart`), `app/lib/session/`, `app/lib/services/`, and read-only metadata consumers in `app/lib/ui/`.
- **Downstream callees:** `packages/acp` and `app/lib/infra/`.
