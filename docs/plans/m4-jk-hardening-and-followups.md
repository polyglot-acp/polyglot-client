# M4-J & M4-K Follow-Up Hardening Plan (Post-PR #7)

> **Status:** Active Follow-Up Plan (canonical engineering disposition for deviations & lighter implementations shipped in PR `#7`, `feat/m4-i-extended-interactive-browser-cu`)  
> **Parent Blueprint:** [m4-browser-interactive-chips-and-computer-use.md](m4-browser-interactive-chips-and-computer-use.md)  
> **Context:** PR `#7` delivered a clean, passing cross-platform baseline for **M4-I Phase 2** (Interactive Live Chips), **M4-J** (Built-in Browser & Consented Edge/Chrome Integration), and **M4-K** (Cross-Platform Computer Use & Guided OS Permissions) while staying isolated from concurrent M4-H (`#8`) and Quick-Prompt (`#9` / `#10`) work and avoiding heavy CI toolchain expansion in a single 12.7k-LOC PR.

---

## 1. Deviation & Gap Triage (PR #7 Baseline vs. Blueprint)

| # | Area | Shipped in PR `#7` | Blueprint Target | Classification | Target Milestone |
| :- | :--- | :--- | :--- | :--- | :--- |
| **1** | **M4-J Browser Host** | Separate native popup window via `desktop_webview_window` (WebView2 on Windows, WKWebView on macOS) — zero `nuget.exe` CI dependency and zero merge contention on `context_panel.dart` | Inline docked `Browser` tab in Right `ContextPanel` (`flutter_inappwebview`) with persistent profile & `CookieManager` | Intentional CI & isolation trade-off | **Follow-Up PR B (`v1.0.x`)** |
| **2** | **M4-J MV3 Companion Extension** | Starter scaffold under `extensions/polyglot-browser-bridge/`; live auth reuse works via Built-in Browser + `CdpBrowserBridge` | Registered OS Native Messaging host (`HKCU\...\NativeMessagingHosts` / `~/Library/.../NativeMessagingHosts`) + stdio-to-loopback bridge | Deferred (requires pinned extension ID & OS host installer) | **Deferred (`v1.1`)** |
| **3** | **M4-K Execution Runtime** | Per-action OS runtime commands (PowerShell/`.NET` UI Automation + `SendInput` + `System.Drawing` on Windows; `osascript`/`swift`/`screencapture` on macOS) — zero extra CI toolchains, ~250–600 ms spawn latency | Persistent low-latency (`< 20 ms`) native accessibility + vision JSON-lines daemon | Intentional CI-scope trade-off | **Follow-Up PR C (`v1.0.x`)** |
| **4** | **M4-K Windows Tier-2 `uiAccess` Helper** | `scripts/setup_windows_uiaccess.ps1` compiles a minimal C# `polyglot-cu-helper.exe` supporting `--version` and `--click` only; `ComputerUseEngine` does not yet route actions through it | Full elevated input parity (`--click`, `--right-click`, `--double-click`, `--drag`, `--type` via `KEYEVENTF_UNICODE`) auto-dispatched when Tier 2 is installed | **Genuine contract gap** (Settings installs helper that isn't dispatched yet) | **Completed in PR `#12` (`v1.0.0-rc.1`)** |
| **5** | **M4-K Active Overlay & Global Kill-Switch** | In-app emergency stop button + Command Palette action (`computer_use.emergency_stop`) and app denylist; no always-on-top screen border or unfocused global abort hook | Click-through active screen border overlay (`WS_EX_LAYERED \| WS_EX_TRANSPARENT` / floating `NSWindow`) + OS-global kill-switch chord & physical mouse takeover pause | **Safety hardening gap** (Flutter only sees input when focused) | **Completed in PR `#12` (`v1.0.0-rc.1`)** |

---

## 2. Canonical Delivery Plan (Small, Isolated Follow-Up PRs)

Never pile CMake/NuGet/toolchain changes or OS hooks onto a merged/rebased 12.7k-LOC baseline PR. Close each gap in clean, independently reviewable PRs ordered by user safety & contract integrity:

### Follow-Up PR A — M4-K Safety & Elevation Completion *(Completed in PR `#12` / `48e508f` · Zero New CI Toolchains)*
Closed **Items #4 and #5** with zero new external dependencies:
1. **Complete Tier-2 Windows `uiAccess` helper & dispatch (`Item #4` — Shipped):**
   - Expanded the embedded C# source in `scripts/setup_windows_uiaccess.ps1` (and `ComputerUseEngine.windowsElevatedSetupScriptSource`) to full Win32 `SendInput`: `--version`, `--cursor`, `--click <x> <y> [--right] [--double]`, `--drag <x1> <y1> <x2> <y2>`, and `--type-b64 <utf8-b64>` using `KEYEVENTF_UNICODE` (full CJK/Unicode fidelity).
   - Updated `ComputerUseEngine` to detect `%ProgramFiles%\Polyglot\polyglot-cu-helper.exe` and automatically route `clickAt`, `drag`, `typeText`, and `getCursorPosition` through it, plus exposed `cu_drag` on `PolyglotComputerUseMcpServer`.
2. **OS-Global Hardware Kill-Switch & Physical Takeover Pause (`Item #5` — Shipped):**
   - Added `ComputerUseKillSwitchHotkey` (`app/lib/infra/computer_use_safety.dart`) reusing `nativeapi.ShortcutManager` to register `Ctrl+Alt+Shift+Esc` / `⌃⌥⇧Esc` **strictly while a Computer Use action runs**, unregistering immediately when idle (`~0%` idle overhead).
   - Wired physical mouse-takeover auto-pause into `ComputerUseService` (cursor-delta check right before pointer actions when enabled in Settings).
3. **Click-Through Active Screen Border Overlay (`Item #5` — Shipped):**
   - Added lightweight native border overlays via `MethodChannel('polyglot/cu_overlay')` — **no second Flutter engine**, zero idle CPU:
     - **Windows (`app/windows/runner/flutter_window.{h,cpp}`):** frameless `WS_POPUP` with `WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE` painting an active border around the work area.
     - **macOS (`app/macos/Runner/MainFlutterWindow.swift`):** borderless transparent `NSWindow` with `ignoresMouseEvents = true`.

### Follow-Up PR B — M4-J Inline Docked Browser Tab *(Optional v1.0.x)*
Closes **Item #1** cleanly now that M4-H (`context_panel.dart`) has stabilized on `main`:
- Add `nuget/setup-nuget@v2` to `.github/workflows/ci.yml` (`windows-latest`) so `flutter_inappwebview_windows` builds cleanly in CI and locally.
- Add an inline docked **`Browser`** tab inside `ContextPanel` (`app/lib/ui/shell/context_panel.dart`) with URL bar, bookmarks/history autocomplete, and session status — keeping a **Pop out ↗** action for multi-monitor workflows.

### Follow-Up PR C — M4-K Persistent Low-Latency Native Sidecars *(Optional v1.0.x · No Rust Required)*
Closes **Item #3** without adding Rust (`cargo`) to CI:
- **Windows:** Compile a tiny persistent JSON-lines stdio helper using the **already-installed** `.NET` (`csc.exe`) or MSVC C++ runner build (`IUIAutomation` + `SendInput` + screen capture), eliminating the ~250–600 ms PowerShell process startup tax per action (`< 15 ms` steady-state).
- **macOS:** Compile a single-file `swiftc` helper (`AXUIElement` + `CGEventPost` + `ScreenCaptureKit` + optional `CGEventTap` physical mouse takeover detection) inside the existing macOS Xcode CI job, replacing fragile `osascript` calls with native Swift APIs.

### Follow-Up PR D — M4-J MV3 Companion Extension Native Messaging Host *(Deferred to v1.1)*
Closes **Item #2** if users require selective per-domain cookie push beyond Built-in Browser + `CdpBrowserBridge`:
- Keep `extensions/polyglot-browser-bridge/` explicitly labeled as an **experimental starter scaffold** in v1.0.
- In v1.1, ship a pinned extension ID/key, a small stdio-to-loopback Native Messaging host binary, an authenticated localhost intake endpoint on `BuiltInBrowserService`, and opt-in Windows Registry (`HKCU\Software\{Google\Chrome,Microsoft\Edge}\NativeMessagingHosts\dev.polyglot.browser_bridge`) + macOS plist registration helpers.

---

## 3. Merge Hygiene Note
- After PR `#7` merges onto `main`, verify the combined tree (`PR #8` M4-H + `PR #10` isolated Quick-Prompt + `PR #7` Extended M4-I/J/K) with `flutter analyze`, full `flutter test`, and a live `flutter run -d windows` smoke check before starting **Follow-Up PR A**.
