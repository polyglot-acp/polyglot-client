# M4-J & M4-K Follow-Up Hardening Plan (Post-PR #7)

> **Status:** Active Follow-Up Plan (canonical engineering disposition for deviations & lighter implementations shipped in PR `#7`, `feat/m4-i-extended-interactive-browser-cu`)  
> **Parent Blueprint:** [m4-browser-interactive-chips-and-computer-use.md](m4-browser-interactive-chips-and-computer-use.md)  
> **Context:** PR `#7` delivered a clean, passing cross-platform baseline for **M4-I Phase 2** (Interactive Live Chips), **M4-J** (Built-in Browser & Consented Edge/Chrome Integration), and **M4-K** (Cross-Platform Computer Use & Guided OS Permissions) while staying isolated from concurrent M4-H (`#8`) and Quick-Prompt (`#9` / `#10`) work and avoiding heavy CI toolchain expansion in a single 12.7k-LOC PR.

---

## 1. Deviation & Gap Triage (PR #7 Baseline vs. Blueprint)

| # | Area | Shipped in PR `#7` | Blueprint Target | Classification | Target Milestone |
| :- | :--- | :--- | :--- | :--- | :--- |
| **1** | **M4-J Browser Host** | Separate native popup window via `desktop_webview_window` (WebView2 on Windows, WKWebView on macOS) — zero `nuget.exe` CI dependency and zero merge contention on `context_panel.dart` | Inline docked multi-tab `Browser` tab in Right `ContextPanel` (`ManagedCdpBrowserEngine` + `Page.startScreencast` over loopback CDP, zero `flutter_inappwebview` / NuGet divergence) | Intentional CI & isolation trade-off | **Completed in PR `#15` (`v1.0.0-rc.2`)** |
| **2** | **M4-J MV3 Companion Extension** | Starter scaffold under `extensions/polyglot-browser-bridge/`; live auth reuse works via Built-in Browser + `CdpBrowserBridge` | Registered OS Native Messaging host (`HKCU\...\NativeMessagingHosts` / `~/Library/.../NativeMessagingHosts`) + stdio-to-loopback bridge | Deferred (requires pinned extension ID & OS host installer) | **Deferred (`v1.1`)** |
| **3** | **M4-K Execution Runtime & Tool Parity** | Per-action OS runtime commands (PowerShell/`.NET` UI Automation + `SendInput` + `System.Drawing` on Windows; `osascript`/`swift`/`screencapture` on macOS) — zero extra CI toolchains, ~250–600 ms spawn latency, shallow macOS AX tree, and missing `cu_hotkey`/`cu_scroll`/`cu_focus_window` + semantic element actions | Pluggable **3 first-class third-party CU MCP presets** (**`Terminator`** on Windows, **`Peekaboo`** on macOS, **`CUA`** cross-platform background/sandbox) + Custom `stdio` MCP lazily proxied behind Polyglot's Safety & Elevation Gateway, keeping built-in engine as zero-install fallback *(revises earlier bespoke-daemon plan)* | Intentional CI-scope trade-off → **Don't-reinvent-the-wheel pivot** | **Completed in PR `#16` (`v1.0.0-rc.2`)** |
| **4** | **M4-K Windows Tier-2 `uiAccess` Helper** | `scripts/setup_windows_uiaccess.ps1` compiles a minimal C# `polyglot-cu-helper.exe` supporting `--version` and `--click` only; `ComputerUseEngine` does not yet route actions through it | Full elevated input parity (`--click`, `--right-click`, `--double-click`, `--drag`, `--type` via `KEYEVENTF_UNICODE`) auto-dispatched when Tier 2 is installed | **Genuine contract gap** (Settings installs helper that isn't dispatched yet) | **Completed in PR `#12` (`v1.0.0-rc.1`)** |
| **5** | **M4-K Active Overlay & Global Kill-Switch** | In-app emergency stop button + Command Palette action (`computer_use.emergency_stop`) and app denylist; no always-on-top screen border or unfocused global abort hook | Click-through active screen border overlay (`WS_EX_LAYERED \| WS_EX_TRANSPARENT` / floating `NSWindow`) + OS-global kill-switch chord & physical mouse takeover pause | **Safety hardening gap** (Flutter only sees input when focused) | **Completed in PR `#12` (`v1.0.0-rc.1`)** |
| **6** | **M4-K Control-Plane Policy Enforcement** | `computerUseBlockedApps` checked only in `cu_ui_tree`; `computerUseRequireApproval` persisted in `AppSettings` but unwired; `computerUseTier` not gated during dispatch; `blockedByUipi` never set; `cu_screenshot` returns file path JSON without active guardrail wrapper | Foreground-window denylist enforcement on *every* action, wired approval gate + XPIA untrusted-text framing at the gateway, explicit `computerUseTier` / `blockedByUipi` signaling, and inline MCP image responses for screenshots | **Control-plane hardening gap** (Polyglot-owned guardrails that third-party backends do not provide) | **Completed in PR `#16` (`v1.0.0-rc.2`)** |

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

### Follow-Up PR B — M4-J Unified Multi-Tab Side-Panel Browser *(Completed in PR `#15` / `b494542` · Zero New CI Toolchains)*
Closes **Item #1** via `ManagedCdpBrowserEngine` (`--headless=new` / consented CDP attach + `Page.startScreencast`) without `flutter_inappwebview` / NuGet CI overhead:
- Added an inline docked multi-tab **`Browser`** tab inside `ContextPanel` (`app/lib/ui/features/browser/docked_browser_tab.dart`) with URL bar, bookmarks/history autocomplete, tab strip, and **Pop out** / **Open in system browser** actions.
- Shared the loopback CDP endpoint seamlessly with `@playwright/mcp`, `chrome-devtools-mcp`, and the expanded 11-tool `PolyglotBrowserMcpServer`.

### Follow-Up PR C — M4-K Pluggable Best-in-Class Third-Party CU Backends & Control-Plane Hardening *(Completed in PR `#16` / `0072f28` · Zero New CI Toolchains)*
Closes **Items #3 and #6** by **not reinventing bespoke OS accessibility daemons** (superseding the earlier custom `.NET`/`C++`/`swiftc` sidecar plan). Instead, Polyglot owns the **Safety, Policy, Elevation & MCP Gateway** and delegates low-level OS accessibility/capture execution to mature, permissively licensed per-OS third-party tools lazily spawned over `stdio`:

```text
ACP Agent (Antigravity / Codex / Grok / Custom ACP)
   │  Streamable HTTP MCP (127.0.0.1:0 + Bearer token)
   ▼
PolyglotComputerUseMcpServer + ComputerUseService  ← Polyglot Control Plane
   ├── Policy: opt-in toggle, foreground denylist on every action, approval gate + XPIA framing, audit log
   ├── Safety: active-only OS kill-switch (hard-kills child backend), click-through overlay, mouse-takeover pause
   └── Elevation: explicit Tier 1 / Tier 2 gating + Windows signed uiAccess helper fallback for Admin windows
   │
   ▼  Shared StdioMcpProxyBackend (lazy spawn on 1st call; idle shutdown & hard-kill on emergencyStop → ~0% idle CPU)
   ├── Preset 1 — Terminator (Windows Host · mediar-ai/terminator, MIT): native Rust UIA trees & semantic locators
   ├── Preset 2 — Peekaboo (macOS Host · openclaw/Peekaboo, MIT): native Swift AXUIElement + ScreenCaptureKit + CGEvent
   ├── Preset 3 — CUA (Cross-Platform · trycua/cua, MIT core): background non-cursor-hijacking driver & Lume/Cua Sandboxes
   ├── Custom stdio MCP: escape hatch for WindowsMCP.NET, Windows-MCP, munim-computer-use, or user servers
   └── Built-in Engine: zero-install fallback + Windows Tier-2 signed polyglot-cu-helper.exe
```

**Concrete deliverables for Follow-Up PR C:**
1. **Shared `StdioMcpProxyBackend` + 3 First-Class Built-in Presets (`Item #3`):**
   - Extract a pluggable `ComputerUseBackend` interface + reusable MCP-over-`stdio` JSON-RPC 2.0 client (`StdioMcpProxyBackend`) that spawns lazily on the first CU call, discovers upstream `tools/list`, shuts down after idle timeout (`~0%` idle CPU), and **hard-kills the child process immediately on `emergencyStop()`**.
   - Ship **3 first-class built-in presets** (auto-detect + guided install command + normalized tool adapter, mirroring `Settings → Agents` — never bundling heavy runtimes/VMs into Polyglot's `.zip`/`.dmg`):
     - **Terminator (Windows Host):** auto-detects `terminator-mcp-agent` / `npx` (`mediar-ai/terminator`, MIT) for `< 15 ms` steady-state Windows UIA trees, semantic element locators (`InvokePattern`/`ValuePattern`), and fast capture.
     - **Peekaboo (macOS Host):** auto-detects `peekaboo` (`brew install openclaw/tap/peekaboo` / `npx @steipete/peekaboo`, MIT) for native Swift `AXUIElement`, `ScreenCaptureKit`, indexed element maps (`B1`/`T1`), and `CGEvent`, replacing fragile `osascript` / `/usr/bin/swift -e` / `screencapture` spawns.
     - **CUA (Cross-Platform Background & Sandbox):** auto-detects `cua-driver` / `cua-mcp-server` / `cua` (`trycua/cua`, MIT core) for non-cursor-hijacking background host control or isolated Lume/Cua Sandbox desktop VMs.
     - **Built-in Fallback & Custom `stdio` MCP:** `Auto` mode selects the best detected host preset (`Terminator` on Windows / `Peekaboo` on macOS) and falls back cleanly to Polyglot's zero-install `ComputerUseEngine`; `Custom` accepts any user `stdio` command/args (e.g., `WindowsMCP.NET`, `Windows-MCP`, `munim-computer-use`).
   - **Never bypass `PolyglotComputerUseMcpServer`:** always proxy `stdio` backends through Polyglot's authenticated loopback HTTP MCP server (`127.0.0.1:0` + Bearer token).
   - **Expanded normalized MCP tool contract:** add `cu_hotkey`, `cu_scroll`, `cu_focus_window`, semantic element-ID click/type (when supported by the active backend), gated `cu_backend_call` pass-through for native preset tools, and inline MCP `image` content blocks from `cu_screenshot`.
   - **`Settings → Computer Use` Backend Card:** mirror `Settings → Agents` with live auto-detection across all 3 presets (`Auto`, `Terminator`, `Peekaboo`, `CUA`, `Built-in`, `Custom`), 1-click install command copy, and custom command/args override.
2. **Control-Plane Hardening — Polyglot's Customizations (`Item #6`):**
   - **Foreground-window denylist enforcement:** check the active/target window process & title against `computerUseBlockedApps` before *every* action (`cu_click`, `cu_drag`, `cu_type`, `cu_hotkey`, `cu_scroll`, `cu_screenshot`), not only `cu_ui_tree`; wrap `cu_screenshot` with `_runWithActiveGuardrails`.
   - **Approval gate & XPIA framing:** wire the already-persisted `AppSettings.computerUseRequireApproval` toggle in `ComputerUseService` + `Settings → Computer Use`, and wrap extracted UI accessibility text in explicit untrusted-data framing to mitigate cross-prompt injection (XPIA).
   - **Tier-2 Windows `uiAccess` fallback & macOS TCC attribution:**
     - Third-party Windows binaries cannot cross UIPI into Admin windows without running as Admin (UAC) or being signed under `%ProgramFiles%`. Explicitly honor `settings.computerUseTier`: use the third-party backend for standard windows, detect/report `blockedByUipi: true` cleanly when an elevated window rejects input, and route elevated input through Polyglot's locally signed `%ProgramFiles%\Polyglot\polyglot-cu-helper.exe` when Tier 2 is enabled & installed.
     - Retain Polyglot's macOS TCC readiness probe and personal Keychain signing guide in `Settings → Computer Use`, because macOS TCC commonly attributes permissions of spawned child binaries (`peekaboo`, etc.) to the responsible parent GUI app (`Polyglot.app`).

### Follow-Up PR D — M4-J MV3 Companion Extension Native Messaging Host *(Deferred to v1.1)*
Closes **Item #2** if users require selective per-domain cookie push beyond Built-in Browser + `CdpBrowserBridge`:
- Keep `extensions/polyglot-browser-bridge/` explicitly labeled as an **experimental starter scaffold** in v1.0.
- In v1.1, ship a pinned extension ID/key, a small stdio-to-loopback Native Messaging host binary, an authenticated localhost intake endpoint on `BuiltInBrowserService`, and opt-in Windows Registry (`HKCU\Software\{Google\Chrome,Microsoft\Edge}\NativeMessagingHosts\dev.polyglot.browser_bridge`) + macOS plist registration helpers.

---

## 3. Verification & Hygiene Note
- `PR #7`, `PR #8`, `PR #10`, `PR #11`, `PR #12` (Follow-Up PR A), `PR #13` (`v1.0.0-rc.1`), `PR #14`, `PR #15` (Follow-Up PR B), `PR #16` (Follow-Up PR C), and `PR #17` are merged on `main` and shipped in `v1.0.0-rc.2`.
- Only **Follow-Up PR D** (MV3 Companion Extension Native Messaging host) remains deferred to `v1.1`.
