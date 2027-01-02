# Polyglot Yingzao Desktop (`yingzao/main`)

Ground-up, zero-compatibility Flutter Desktop thin shell and shared presentation layer for **Polyglot Yingzao (*营造*)**.

> **Branch & Isolation Notice (`yingzao/main`)**: This branch is a clean orphan mainline separated from legacy `main` (Git blocks default merges across unrelated histories). It builds as **Polyglot Yingzao** (`polyglot_yingzao_desktop.exe`) and is designed to store local state in an isolated directory (`%LOCALAPPDATA%\PolyglotYingzao`), leaving legacy Desktop installs and data untouched.

## Ecosystem Panorama

```mermaid
flowchart TB
    Pages["app/lib/src/pages/ (Thin Desktop Shell)\nWindow layout, keyboard shortcuts, read-only view binding"]
    UI["packages/yingzao_ui (Shared Presentation Layer)\nPure view models & reusable block widgets (0 Core, 0 dart:io)"]
    Shell["app/lib/src/shell/ (Desktop Shell Controller)\nDrives polyglot_core LedgerStore + LocalEngineClient"]
    Core["polyglot-core (Pure Dart, 0 Flutter)\n7-Table SQLite Ledger & v2.1 Binary Envelope"]
    Acpd["polyglot-acpd (yingzao/main · Rust)\nStateless-disk ACP Execution Engine (agy / codex)"]

    Pages --> UI
    Pages --> Shell
    Shell --> UI
    Shell --> Core
    Core <-->|"v2.1 Binary Envelopes (stdio)"| Acpd
```

## Architecture Guardrails (CI-Enforced)

To guarantee true UI/state decoupling ("dual-unplug") and prevent Desktop UI from turning back into a second state machine, [`tool/check_arch.dart`](tool/check_arch.dart) parses `pubspec.yaml` (via `package:yaml`) and every Dart AST under `packages/yingzao_ui/lib/` and `app/lib/` (via `package:analyzer`) in [`.github/workflows/yingzao-ci.yml`](.github/workflows/yingzao-ci.yml):

1. **Static Dual-Unplug Isolation (`packages/yingzao_ui`)**:
   - **Purpose**: Keeps the shared presentation layer statically decoupled from `polyglot_core` and OS I/O so it can render standalone against synthetic streams (live dual-unplug rendering is verified separately on real builds).
   - CI enforces a closed presentation dependency budget (`flutter`, `material_ui`, `markdown`, `re_highlight`, `flutter_test`, `flutter_lints`; zero `path`/`git` deps) and blocks `dart:io` from `packages/yingzao_ui`.
   - Public barrels (`lib/yingzao_ui.dart` and `lib/models.dart`) must contain only `library;` and `export` directives with zero top-level declarations; `lib/models.dart` may only export from `lib/src/model/` (zero widget imports).
2. **UI Pages Never Touch Core or OS I/O (`app/lib/src/pages/`)**:
   - **Purpose**: Forces Desktop pages to stay pure projections + intent dispatchers — pages read view models from `app/lib/src/shell/` and call intent methods (`sendPrompt`, `resolveHook`, `cancelTurn`), never importing `polyglot_core`, `sqlite3`, `dart:io`, or `yingzao_ui/src/` internals.
3. **Shell Controller Never Imports Widget Trees (`app/lib/src/shell/`)**:
   - **Purpose**: Keeps `LedgerStore` / `LocalEngineClient` orchestration cleanly separated from Flutter widgets (`app/lib/src/shell/` may only import `package:flutter/foundation.dart` and `package:yingzao_ui/models.dart`, never `material_ui`, widget libraries, `yingzao_ui.dart`, or `pages/`).
4. **Zero Direct `sqlite3` in Desktop Shell**:
   - **Purpose**: All persistence flows strictly through `polyglot_core`'s single-writer `LedgerStore`.
5. **Zero Handwritten `part`/`part of`, Zero Cycles, Zero External/SDK Re-Exports**:
   - **Purpose**: Preserves Dart's per-library `_private` boundary and bans re-exporting external packages or `dart:*` SDK libraries (preventing `shell` from smuggling `dart:io` into `pages`).

> **Review-enforced boundaries**: Keeping `packages/yingzao_ui` strictly focused on rendering mechanisms (no platform gestures or `Platform.is*` branching) and forwarding raw ACP approval `optionId` values verbatim are verified in independent code review.

> **Who guards the guard?** Any PR that modifies `tool/check_arch.dart` or `.github/workflows/yingzao-ci.yml` to relax an architecture rule or remove a check must be an independent PR with explicit independent review — never bundled with a feature or fix PR trying to pass the gate.

## Verification

```bash
cd tool && dart pub get && cd ..
dart run tool/check_arch.dart
cd packages/yingzao_ui && flutter pub get && flutter analyze --fatal-infos
cd ../../app && flutter pub get && flutter analyze --fatal-infos
```
