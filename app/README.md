# Polyglot Desktop App (`app/`)

Flutter desktop host for Polyglot (Windows + macOS tier 1; Linux scaffolded).

## Common Commands

```powershell
# Dependencies & static checks
flutter pub get
flutter analyze --fatal-infos
flutter test

# Run locally
flutter run -d windows
flutter run -d macos

# Release builds
flutter build windows --release
flutter build macos --release
```

## 2x DPI Visual QA Captures

The widget QA suite (`test/ui/m3_workbench_qa_test.dart`) can render 2x DPI PNG snapshots on demand without touching the repository tree:

```powershell
$env:POLYGLOT_CAPTURE_M3_QA='1'
$env:POLYGLOT_QA_OUT_DIR='C:\temp\polyglot_qa'
flutter test test/ui/m3_workbench_qa_test.dart
```

For architecture boundaries and design tokens, see [../docs/architecture.md](../docs/architecture.md) and [../docs/UI_SPEC.md](../docs/UI_SPEC.md).
