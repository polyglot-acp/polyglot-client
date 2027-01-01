# Contributing (notes for future me)

- **Engineering Charter:** Follow [AGENTS.md](AGENTS.md) and [ADR 0010](docs/adr/0010-dart-client-governance-and-ui-decomposition.md) for Dart/Flutter layer boundaries, UI feature-folder decomposition, entity provenance docs, and deterministic testing.
- **Branches:** one branch per feature (`feat/…`, `fix/…`, `docs/…`, `ci/…`, `refactor/…`), merged into `main` with `git merge --squash`.
- **Commits:** Conventional Commits (`feat:`, `fix:`, `docs:`, `ci:`, `chore:`, `refactor:`).
- **Architecture:** follow [docs/architecture.md](docs/architecture.md); imports only go downward (verified by `app/test/architecture_boundary_test.dart`).
- **Tests:** follow [ADR 0004](docs/adr/0004-testing-policy.md): only stable contracts, zero wall-clock sleep races.
- **Before committing:** run `flutter analyze --fatal-infos` and locally run only the tests for the code being edited; CI runs the full suite.
- **Windows:** enable Developer Mode (Settings → System → For developers) so native Flutter plugins build.
- **Slow downloads (CN):** set `FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn` and `PUB_HOSTED_URL=https://pub.flutter-io.cn` for the current shell.
- **Tracking:** check off items in [docs/ROADMAP.md](docs/ROADMAP.md).
