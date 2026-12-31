# `packages/polyglot_ui_kit` — Cross-Platform Aerospace UI Kit

Platform-agnostic Flutter presentation library shared across Polyglot Desktop (`app/`) and Polyglot Mobile (`polyglot-mobile`) per [ADR 0011](../../docs/adr/0011-polyglot-pda-android-architecture.md).

## Contents
- `lib/src/design/` — Aerospace theme tokens (`PolyglotColors`, `AccentPreset`, `PolyglotTypography`, `PolyglotMotion`, `buildPolyglotTheme`), luminescence & scope (`PolyglotWindowScope`, `PolyglotGlowLayer`), icon registries (`PolyglotIcons`, `aerospace_icons.dart`, `file_icon_theme.dart`), atmosphere metadata (`atmosphere_registry.dart`), and shared primitives (`primitives.dart`).
- `lib/src/markdown/` — Syntax highlighting bridge (`PolyglotCodeHighlight`), `GptMarkdown` Aerospace theme (`PolyglotMarkdownTheme`), preprocessing & bounded LRU caches (`MarkdownPreprocessing`, `LruCache`, `CodeHighlightSpanCache`), code/HTML/Mermaid cards (`MarkdownCodeCard`, `MarkdownHtmlBlock`, `MarkdownMermaidCard`), and the mobile-friendly `PolyglotSimpleMarkdown` renderer.
- `lib/src/transcript/` — ANSI terminal text rendering (`AnsiText`), cross-block transcript selection (`TranscriptSelectionScope`, `TranscriptEntrySelectionScope`, `TranscriptSelectionDelegate`, `SelectableInlineChip`), and shared built-in Polyglot MCP tool presentation (`PolyglotToolPresenter`, `PolyglotToolPresentation`, `PolyglotSessionPortalTarget`, `PolyglotToolBadge`, `PolyglotToolPortalChip`, `PolyglotToolSummaryCard`).
- `lib/src/licenses/` — Bundled third-party OFL font & MIT Catppuccin icon license registration (`registerPolyglotUiKitLicenses`).
- `assets/` — Canonical bundled `Newsreader`, `IBMPlexSans`, `JetBrainsMono` font families and MIT Catppuccin SVG file icons.

## Admission & Exclusion Boundaries (Enforced by `test/desktop_free_boundary_test.dart`)
- **Zero desktop native plugins:** Must NOT import `window_manager`, `nativeapi`, `desktop_webview_window`, `webview_cef`, or `file_selector`.
- **Zero FFI coupling:** Must NOT import `dart:ffi`, `package:ffi/`, or `package:acp/acp.dart` (use `package:acp/models.dart` for pure DTO types).
- **Zero app coupling:** Must NOT import `package:polyglot/...`.
- **Structural governance:** Dependency acyclicity, anti-fake-split Dart `part` gates, and advisory structural health telemetry are enforced by org-wide `polyglot_guard` (`polyglot-acp/.github` `reusable-guard.yml`).
