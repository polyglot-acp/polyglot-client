# `packages/acp` — Pure-Dart FFI Bridge & Shared ACP DTOs

Pure-Dart local package bridging `polyglot-acpd` (`acpd-ffi`) into the Dart host and defining minimal shared protocol DTOs (see [ADR 0003](../../docs/adr/0003-layering-and-state.md) and [ADR 0010](../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md)).

## Domain Scope
- Native C-ABI FFI bindings (`acpd_ffi_bindings.dart`) and listener runtime (`acpd_ffi_runtime.dart`).
- Minimal shared protocol value types (`protocol_types.dart`, `session_updates.dart`) and JSON codec helpers (`json_helpers.dart`) re-exported via `acp.dart` and the FFI-free `models.dart` barrel.

## Exclusion Boundaries (Must NOT Enter)
- **No Flutter dependency:** Never import `package:flutter/*`.
- **No ACP state reduction or UI formatting:** Raw NDJSON parsing, 16 ms coalescing, and session reduction live in Rust `polyglot-acpd`.
- **No disk persistence or OS shell utilities:** Loopback servers and desktop integrations belong in `app/lib/infra/`, and primary `PolyglotDatabase` SQLite persistence lives in `app/lib/session/polyglot_db.dart`.

## Upstream / Downstream Map
- **Upstream callers:** `packages/polyglot_core` (via FFI-free `models.dart`), `app/lib/infra/`, `app/lib/agents/`, `app/lib/session/`, `app/lib/services/`, and shared DTO consumers in `app/lib/ui/`.
- **Downstream callees:** Native `acpd_ffi` shared library (`polyglot-acpd`) via `dart:ffi`.
