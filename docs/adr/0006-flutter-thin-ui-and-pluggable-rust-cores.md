# ADR 0006: Retain Flutter Thin UI Shell with Pluggable Rust FFI Cores (Editor / Diff / Search)

- **Status:** Accepted (2026-12-12)
- **Related:** [ADR 0001](0001-flutter-host-godot-pets.md), [ADR 0005](0005-polyglot-server-and-rust-acpd.md)

## Decision

Keep **Flutter/Dart** as Polyglot's cross-platform UI and native-interaction shell across Desktop (Windows, macOS, Linux) and Mobile (iOS, Android), while isolating high-throughput IO, allocation-heavy parsing, and system-level algorithms into **pluggable Rust FFI cores**:

1. **Completed baseline (`acpd-ffi`):** ACP transport, NDJSON streaming, provider quirks, deterministic session state reduction, 16 ms delta coalescing, sync ring buffers, and Win32 Job Object / Unix process-group supervision live in Rust (`polyglot-acpd`).
2. **Future pluggable Rust FFI plugins (TODO — progressive rollout):** When heavy workspace search, large-file diff/code viewing, or heavy code editing becomes a real bottleneck, replace individual Flutter packages/plugins (such as `re_editor` / `re_highlight` / pure-Dart diff & search paths) with focused **Rust FFI engine plugins** paired with thin Flutter viewport widgets — rather than rewriting the entire desktop application in a Rust GUI framework (GPUI / iced / Slint).

## Why

- **Measured `--profile` A/B evidence:** Extracting `acpd` into Rust FFI already eliminated the core UI-Isolate contention and GC tax (`2.9×–4.0×` lower Dart GC pause, `3.5×` faster burst P95, `0.000 s` steady idle CPU, `0.21 ms` P95 scroll on 200-entry transcripts, `3.15 ms` P95 streaming on 20 KB rich Markdown, `0%` jank under 60-tool-call storms). Flutter's Impeller rendering layer is far below the 16.6 ms frame budget.
- **Memory reality:** Idle Dart heap is `~33–55 MB`; total desktop RAM is dominated by external agent subprocesses (`150–400 MB` each) and on-demand CEF (`~260 MB` when built-in browser is enabled). A full Rust UI rewrite would save negligible RAM relative to agent runtimes.
- **Platform UX & cross-platform reuse:** Flutter already provides production-grade GPU compositing, high-DPI multi-monitor scaling, accessibility, and full-platform CJK IME integration (Windows TSF, macOS `NSTextInputClient`, iOS/Android keyboards), while sharing UI components across Desktop and Mobile. Rewriting Desktop in Rust GUI would split the frontend codebase and incur months of IME, text-selection, and OS-polish engineering.
- **Right tool per layer:** Dart hits structural limits mainly on UTF-8 zero-copy SIMD scanning, non-shared-memory multi-core file traversal (`Isolate`), and multi-million-node heap object graphs (Rope / ASTs). Rust (`ropey`, `tree-sitter`, `imara-diff`, `ignore` + `grep-searcher`) excels precisely at those data-intensive kernels.

## Plugin Architecture & FFI Boundary Guidelines (Future TODO)

When implementing pluggable Rust editor / diff / search plugins under `PreviewPluginRegistry`:

1. **Strict responsibility split:**
   - **Rust plugin core (headless, zero UI):** Owns `ropey` Rope text buffers, `tree-sitter` incremental syntax trees & folding, `imara-diff` / `similar` diff computation, `ignore` + `grep-searcher` SIMD workspace search, plus cursor/multi-selection/undo state and dirty line versions.
   - **Flutter thin viewport shell:** Owns GPU compositing (`CustomPainter` / custom `RenderBox`), scroll physics, theme palette, context menus, and native IME / clipboard / keyboard bridging via `DeltaTextInputClient` (`composingRange`, `setCaretRect`).
2. **Flat binary FFI boundary (no per-frame JSON):**
   - Unlike 16 ms coalesced session events in `acpd-ffi`, 120 fps viewport scrolling must avoid per-frame JSON serialization/deserialization.
   - Rust should return only visible-viewport line slices (`firstLine..lastLine`) as flat contiguous buffers (e.g., `Pointer<Uint32>` token tuples `[startByte, byteLen, styleId]` plus contiguous UTF-8 text slices).
3. **Soft-wrap and text shaping:**
   - Keep monospace no-wrap as the default fast path for code views (logical line mapping in Rust, per-line `TextPainter` in Flutter).
   - If CJK/proportional soft-wrap is enabled, cache measured line heights in the Flutter `Paragraph` viewport layer rather than duplicating DirectWrite / CoreText shaping in Rust.
4. **Progressive two-phase rollout:**
   - **Phase 1 (Read-only & Review — highest ROI, zero IME scope):** Virtualized Rust large-file Code & Diff `PreviewPlugin` (`ropey` + `tree-sitter` + `imara-diff`) and ripgrep-grade workspace search FFI plugin (`ignore` + `grep-searcher`).
   - **Phase 2 (Optional heavy editing):** Extend the same Rust text core with editing/selection/undo commands and a thin Flutter `RenderBox` + `DeltaTextInputClient` editor widget (reusable across Desktop and Mobile).

## Revisit Trigger

Re-evaluate a full Rust desktop UI only if Polyglot's product scope pivots into a primary Zed/Neovim-class heavy code editor requiring microsecond keystroke latency, multi-million-line live LSP editing, and explicit acceptance of forked Desktop vs. Mobile UI codebases.

## Rejected

- Rewriting the entire Polyglot Desktop UI in GPUI / iced / Slint (forfeits Desktop/Mobile UI sharing and incurs heavy CJK IME / platform maintenance cost with minimal user-visible frame improvement).
- Passing per-frame editor syntax tokens across FFI as JSON strings (reintroduces Dart GC pressure on high-refresh scrolling).
- Re-implementing ripgrep-class regex search, Rope buffers, or `tree-sitter` grammars in pure Dart.
