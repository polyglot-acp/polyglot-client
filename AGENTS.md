# Agent Guidelines

Concise working conventions for coding agents operating in this repository.

## Workspace Isolation

- Treat this repository as a self-contained workspace. Do not read, search, or access files, configs, logs, or directories outside the repository root without explicit user permission (aside from sibling `polyglot-*` repositories when explicitly coordinating cross-repo work).
- Do not inspect or copy host-specific environment variables, shell profiles, browser profiles, or personal/local paths into repository artifacts.

## Public Repository Hygiene

- Use synthetic, standards-reserved placeholders for all tests, localization examples, docs, comments, changelogs, and PR descriptions:
  - Domains: `example.com`, `*.internal.example`, `gateway.example`
  - IPs: RFC 5737 documentation ranges (`192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`)
  - Identifiers: clearly synthetic values (`acme/demo-app`, `CUSTOM_API_KEY`, `example0001`)
- Never commit real hostnames, IP addresses, resource IDs, credentials, tokens, or personal/work contact metadata—even if they appear in local debugging output or pasted logs.

## Engineering Charter & Documentation Hygiene ([ADR 0010](docs/adr/0010-dart-client-governance-and-ui-decomposition.md))

- **Layer boundaries & automated guardrails:** Follow [docs/architecture.md](docs/architecture.md) and [ADR 0003](docs/adr/0003-layering-and-state.md). Keep `app/test/architecture_boundary_test.dart` green—never add new upward imports, non-UI Flutter widget imports, or direct `ui/` -> `polyglot_db.dart` imports; split files strictly by cohesive responsibilities and dependency direction rather than mechanical line count.
- **Structural decomposition governance (`polyglot_guard`):** Org-wide `polyglot_guard` (`polyglot-acp/.github` `reusable-guard.yml`) enforces the two hard structural gates in CI (no new cross-file import cycles and no new handwritten Dart `part`/`part of` directives), while reporting import fan-out, mutable class fields, and cognitive complexity as non-blocking PR review advisories. Do not launch speculative rewrites of unrelated files or split code mechanically by line count; when a feature or bugfix substantially touches an oversized file, decompose it along cohesive boundaries (preferring a clean prep PR when behavior is also changing).
- **Read directory `README.md` first:** Before entering a directory, read its `README.md` (or the nearest ancestor directory's `README.md` if absent) and use it to decide which files to open.
- **Directory `README.md` boundaries:** Maintain concise Boundary & Admission Gate `README.md` files at every top-level layer (`packages/acp/`, `app/lib/infra/`, `agents/`, `session/`, `services/`, `ui/`) and short file responsibility indexes in core/BFF subdirectories and major multi-file UI feature/shell roots (`shell/`, `composer/`, `transcript/`, `graph/`, `review/`). Leaf UI subdirs (`widgets/`, `controllers/`) and small UI features (`<= 8` files) do not require READMEs.
- **Entity provenance & field docs:** Domain, protocol, and state entities (`packages/acp`, `session/models/*`, `session_ports.dart`, `infra/hub/*`, `services/relay/*`, `AppSettings`, UI `*_coordinator.dart` state models) should carry `///` comments stating origin (ADR/requirement) and invariant/purpose, plus docs on non-obvious fields. Pure presentational UI widgets stay lightweight.
- **Constants & determinism:** Name and rationalize runtime/protocol/IO timeouts, retries, debounce intervals, and buffer limits in `infra/`, `session/`, and `services/` (visual layout tokens live in `ui/design/`; local UI spacing/micro-durations do not require config structs). Never write wall-clock `Future.delayed` race tests—use `FakeAsync`, `WidgetTester.pump(duration)`, or deterministic streams.
- **No manual enumeration by default (如非必要切勿穷举):** Never introduce hand-maintained field/op/keyword enumeration lists, blacklists, or exhaustive key maps when a structural invariant, single positive trigger source, schema validation, or compiler/type check solves the problem cleanly.
- **No arbitrary magic constants by default (如非必要切勿常量):** Never introduce arbitrary heuristic thresholds or counter-driven magic gates when an event-driven, explicit-trigger, or structural invariant solves the problem cleanly; retain only constants grounded in real physical, protocol, memory, or token-bandwidth constraints with documented rationale.

## Git Workflow & Hooks

- **Worktree isolation & cleanup:** For feature, bugfix, or multi-file tasks, create a dedicated `git worktree` branched cleanly from `origin/main` (avoid working directly in the shared main checkout or branching off unpushed local commits). Once the task is completed and merged/handed off, remove the temporary worktree (`git worktree remove`) and prune stale worktree metadata (`git worktree prune`) so the workspace stays clean.
- **Squash merge by default:** Prefer **Squash and merge** when landing PRs to keep `main` history clean and linear, unless preserving distinct multi-commit history is explicitly warranted.
- Follow [CONTRIBUTING.md](CONTRIBUTING.md): Conventional Commits, downward-only architectural imports ([docs/architecture.md](docs/architecture.md)), and contract-oriented tests ([docs/adr/0004-testing-policy.md](docs/adr/0004-testing-policy.md)).
- Respect all configured Git hooks (`pre-commit`, `pre-push`, including `gitleaks` or local secret/hygiene checks). **Never bypass hooks with `--no-verify` or `-n`.** If a hook blocks a commit or push, fix the underlying issue rather than working around it.
- Keep `flutter analyze --fatal-infos` green and locally run only the tests for the code being edited; CI runs the full suite.
