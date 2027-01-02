# Agent Guidelines (`polyglot-client` · `yingzao/main`)

Mandatory engineering charter for contributors and coding agents working on **Polyglot Yingzao Desktop** (`yingzao/main`).

## 1. Branch & Release Guardrails (CRITICAL)

- **Orphan mainline isolation**: `yingzao/main` is an orphan branch completely isolated from frozen legacy `main`. NEVER merge into or open PRs targeting legacy `main`, and NEVER push `v*` release tags from `yingzao/*` branches.
- **Branch naming**: Integration mainline is `yingzao/main`; feature/fix branches use `yingzao/<slice>` (never create a bare `yingzao` branch).
- **Side-by-side safety**: Keep the app display name as **Polyglot Yingzao** and local data isolated under `%LOCALAPPDATA%\PolyglotYingzao` so legacy Polyglot installs and data are untouched.

## 2. Architecture Gate & Anti-Inertia Discipline (Seek Truth)

- **CI-Enforced Boundaries (`tool/check_arch.dart` + `.github/workflows/yingzao-ci.yml`)**:
  - **`packages/yingzao_ui`**: Shared presentation layer under an approved closed dependency budget (`flutter`, `material_ui`, `markdown`, `re_highlight`, `flutter_test`, `flutter_lints`; zero `path`/`git` deps, zero `dart:io`); one-way `src/model/` (only `foundation.dart`) ← `src/widgets/`; declaration-free `export`-only barrels (`lib/yingzao_ui.dart` and model-only `lib/models.dart`) with no internal back-imports.
  - **`app` (`polyglot_yingzao_desktop`)**:
    - `app/lib/src/shell/`: Owns `LedgerStore` + `LocalEngineClient` + view-model projection; may import `package:yingzao_ui/models.dart` and `package:flutter/foundation.dart` only — ZERO Flutter widget libraries (`material_ui`, `material.dart`, `widgets.dart`, `cupertino.dart`), ZERO `yingzao_ui.dart` widget barrel, and ZERO `src/pages/` imports.
    - `app/lib/src/pages/`: Thin Desktop UI & keyboard/window gestures; ZERO `polyglot_core`, `sqlite3`, `dart:io`, or `yingzao_ui/src/` imports.
    - Zero direct `sqlite3` dependency in `app/pubspec.yaml` or `app/lib/`.
  - **Zero handwritten `part` / `part of`**, **zero cycles**, and **zero external `package:` or `dart:*` SDK re-exports** in both packages.
- **Review-Enforced Boundaries**:
  - `packages/yingzao_ui` owns mechanisms only (block rendering, frozen completed blocks via `RepaintBoundary`, live tail block, approval cards). Platform gestures, shortcuts, and window controls stay in `app/lib/src/pages/`. Never branch on platform inside `yingzao_ui`.
  - Approval UI MUST submit the provider's exact `optionId` verbatim (never substitute `kind`).
- **No "Clean It Up Later" Exemptions**: When a module gains a new independent reason to change, land a dedicated structural split PR *first*, then add the feature on top.
- **Cross-Review First Question**: Every PR must answer which package/layer owns the new logic and why it belongs there. Reviewers check *whether the change belongs here at all* before line-level correctness.
- **Who Guards the Guard (Meta-Rule)**: Modifying `tool/check_arch.dart` or `.github/workflows/yingzao-ci.yml` to relax any boundary or remove a gate MUST be submitted as its own standalone PR with explicit independent review — NEVER bundled with a feature or fix PR.
- **Tests Are Complexity Too**: Do NOT add boilerplate widget/unit tests by default. Prove changes with `dart run tool/check_arch.dart`, `flutter analyze --fatal-infos`, real Windows builds, and live execution against `yingzao-acpd` + real CLIs.
- **Public Repo Hygiene**: Never commit real tokens, hostnames, private security notes, or local user paths.
