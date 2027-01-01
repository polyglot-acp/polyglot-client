# `app/lib/session` — Headless Session Domain & Client-BFF Orchestration

Unified, widget-independent session state and orchestration layer serving local (`acpd-ffi`) and remote (`HubRelayService`) sessions identically (see [ADR 0003](../../../docs/adr/0003-layering-and-state.md) and [ADR 0010](../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md)).

## Domain Scope
- Thin `SessionController` facade holding immutable `SessionSnapshot` state, `SessionManager` multi-session lifecycle management, and `PolyglotDatabase` (`polyglot_db.dart`) WAL SQLite + FTS5 session persistence.
- Pure immutable transcript, diff/file-change (`session_diff_models.dart`), branch, question, goal, skill (`skill_models.dart`), and agent-state event models (`models/`).
- Headless execution delegates: Rust runtime bridge, remote mirror delegate, ADR 0007 side-branch orchestration, and mainline reset/undo (`runtime/`).
- Pure projections and codecs: Hub Protocol v1 mapping, Turn Graph layout, slash-command catalog, and transcript export (`projection/`).

## Exclusion Boundaries (Must NOT Enter)
- **No upward imports:** Must not import `services/` or `ui/` (invert dependencies through narrow port interfaces in `session_ports.dart`; enforced at 0 violations by `app/test/architecture_boundary_test.dart`).
- **No Flutter UI widgets or viewport state:** Never import `package:flutter/widgets.dart`, `material.dart`, `cupertino.dart`, `package:material_ui/*`, or `package:cupertino_ui/*`, and never store `FocusNode`, `ScrollController`, `OverlayEntry`, or popover cursor state here.
- **No raw ACP wire parsing:** Delegate protocol reduction and subprocess lifecycle to `polyglot-acpd`.

## Upstream / Downstream Map
- **Upstream callers:** `app/lib/services/`, `app/lib/ui/`, and `app/lib/app.dart`.
- **Downstream callees:** `packages/acp`, `packages/polyglot_core`, `app/lib/infra/`, `app/lib/agents/`, and narrow injected ports from `services/`.
