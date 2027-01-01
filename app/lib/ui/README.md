# `app/lib/ui` — Flutter Thin UI Shell, Design System & Feature Views

Cross-platform presentation layer built on plain Flutter (`ChangeNotifier` / `ValueNotifier` + `ListenableBuilder`) following unidirectional Action -> State -> View flow (see [ADR 0003](../../../docs/adr/0003-layering-and-state.md), [ADR 0006](../../../docs/adr/0006-flutter-thin-ui-and-pluggable-rust-cores.md), and [ADR 0010](../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md)).

## Structure
- `design/` — Desktop backdrops/web-chip themes, shared telemetry formatting helpers (`telemetry_format.dart`), plus compatibility shims re-exporting shared Aerospace tokens, primitives, and icons from `packages/polyglot_ui_kit`.
- `shell/` — Root desktop/mobile window shell, sidebar, context panel, status bar, and global shortcut wiring.
- `features/<feature>/` — Feature-scoped folders organized around:
  - Descriptive entry shell (`<feature>_view.dart` / `<feature>_bar.dart`; **no `index.dart`**)
  - Optional `controllers/` for UI-local interaction coordinators (`ChangeNotifier`, zero widget rendering)
  - Optional `widgets/` for presentational sub-widgets and popup pickers/menus (shallow depth: max 2 levels inside a feature; small features `<= 8` files stay flat)

## Exclusion Boundaries (Must NOT Enter)
- **No direct SQLite (`polyglot_db.dart`) access:** Route queries and persistence through `session/` or `services/` (enforced at 0 violations by `app/test/architecture_boundary_test.dart`).
- **No raw ACP wire logic or multi-session domain orchestration:** Belongs in `session/`, `services/`, or Rust `polyglot-acpd`.
- **No `part` / `part of` as a final decomposition pattern:** Extract independent `Widget` classes and coordinators instead of giant `_buildXxx()` methods.

## Upstream / Downstream Map
- **Upstream callers:** `app/lib/app.dart` (composition root) and platform entrypoints.
- **Downstream callees:** `packages/polyglot_ui_kit`, `app/lib/services/`, `app/lib/session/`, and read-only shared DTOs/metadata from `packages/acp` and `app/lib/agents/`.
