# M4 Expansion Blueprint & Feasibility Evaluation: Interactive Chips, Built-in Browser & Cross-Platform Computer Use

> **Status:** Implemented in Extended M4-I PR (`feat/m4-i-extended-interactive-browser-cu`)  
> **Scope:** `M4-I Phase 2` (Interactive Live Website Chips), `M4-J` (Built-in Browser & Consented Edge/Chrome Integration), and `M4-K` (Cross-Platform Computer Use with Guided OS Permissions on Windows & macOS)  
> **Design Constraints:** Strictly adheres to [ADR 0002](../adr/0002-acp-only.md) (ACP + loopback MCP tool exposure; zero proprietary agent hacks), [ADR 0003](../adr/0003-layering-and-state.md) (strict downward layering), and Principle 5 (*Plugins are add-ons — core never depends on a plugin*).

---

## 1. Executive Feasibility Summary

| Capability Track | Feasibility | Primary Platform Constraint | Recommended Architecture |
| :--- | :--- | :--- | :--- |
| **M4-I Phase 2 — Interactive Live Website Chips** | **High (8.5 / 10)** | Needs authenticated session context (from `M4-J`) or opt-in CLI/API tokens; anti-bot/Cloudflare sites cannot be scraped silently. | Extend `WebChipPresetPlugin` with optional `WebChipLiveDataProvider` + `WebChipAction` contracts; hover/click rich popover card with TTL cache; **Tier A** (built-in browser session) + **Tier B** (opt-in `gh`/OAuth/PAT connectors) with graceful fallback to static Phase-1 chips. |
| **M4-J — Built-in Browser + Consented Edge/Chrome Profile, History & Auth Reuse** | **High with architectural pivot (8 / 10)** | **Critical 2026 reality:** Chrome 127+ and Edge 130+ enforce **App-Bound Encryption (`v20`)** on Windows (SYSTEM COM path verification) and Keychain locks on macOS. Direct out-of-process cookie/password SQLite decryption is blocked by design and triggers AV/Defender. *History & Bookmarks remain unencrypted.* | **Never decrypt raw cookie DBs from disk.** Combine: **(1)** Read-only snapshot import of **Edge/Chrome profiles, Bookmarks & History** (explicit consent wizard); **(2)** Embedded **`flutter_inappwebview`** (`WebView2` on Windows / `WKWebView` on macOS) with persistent profile & `CookieManager`; **(3)** Sanctioned live auth reuse via **Chrome `chrome://inspect/#remote-debugging` (`--autoConnect`) / Edge CDP debug profile** and an optional **per-domain MV3 Companion Extension**; **(4)** Loopback **`PolyglotBrowserMcpServer`** so all ACP agents share the browser. |
| **M4-K — Cross-Platform Computer Use (Windows + macOS Smoothness Parity)** | **Very High (9 / 10)** | **Windows:** Standard apps work with **zero permission prompts** (and Polyglot already enables `PerMonitorV2` DPI awareness), *except* elevated/Admin windows are blocked by **UIPI** unless using a signed `uiAccess="true"` helper.<br>**macOS:** App Sandbox is already disabled, but **TCC** (`Accessibility` + `Screen Recording`) breaks on every rebuild when binaries are ad-hoc signed, and macOS Sequoia+ periodically re-prompts. | **Pluggable 3-Preset CU Backend + Polyglot Safety & Elevation MCP Gateway:** expose loopback **`PolyglotComputerUseMcpServer`** enforcing denylist, approval/XPIA, kill-switch, click-through overlay, and Windows Tier-2 signed `uiAccess` fallback — delegating low-level OS accessibility/capture execution to 3 first-class lazily spawned `stdio` MCP presets (**`Terminator`** on Windows, **`Peekaboo`** on macOS, **`CUA`** cross-platform background/sandbox) plus Custom `stdio` MCP and Polyglot's zero-install built-in fallback. |

---

## 2. Detailed Track Designs & Technical Evaluation

### 2.1 M4-I Phase 2 — Interactive Live Website Chips (`WebChipLiveDataProvider`)

Phase 1 (PR `#5`) shipped the pluggable `WebChipPresetRegistry` (26 local URI plugins, bundled frame-0 SVGs, custom URL rules, and `Settings → Web Chips`). Phase 2 upgrades chips from static semantic links into **live, interactive mini-cards**:

```text
Markdown / ToolCall SOURCES Chip (e.g. GitHub PR #5, Linear ENG-412, Figma Frame)
        │
        ├── Frame 0: Static Phase-1 WebChipDescriptor (instant, 0 network calls)
        │
        └── On Hover / Click (opt-in live enrichment enabled):
              │
              ▼
        WebChipLiveEnrichmentService (2–5 min TTL cache + request coalescing)
          ├── Tier A: Built-in Browser Session Bridge (M4-J cookies / pooled hidden tab)
          ├── Tier B: Opt-in Direct API Connector (e.g. local `gh` token / PAT / OAuth)
          └── Fallback: Static Phase-1 chip + "Open in Built-in Browser" button
```

- **Plugin contract extension** (`app/lib/ui/design/web_chip_presets.dart` + `app/lib/services/web_chip_live_service.dart`):
  - `WebChipLiveSummary`: `{ title, statusLabel, statusTone, subtitle, author, updatedAt, thumbnailUrl, metadataBadges, actions }`.
  - `WebChipAction`: `{ id, label, icon, requiresConfirmation, isDestructive }` (e.g. *Open in Built-in Browser*, *Copy Link / Markdown*, *Re-fetch*, and for API-backed plugins with explicit confirmation: *Comment*, *Approve PR*, *Update Ticket Status*).
- **UX guardrails:**
  - Never auto-fetch every URL in a 500-message transcript on scroll; enrich **lazily on hover/click** (or optional viewport-visible cap for top-N chips) with strict per-domain rate limits and offline graceful degradation.
  - Sites behind CAPTCHAs, Cloudflare Turnstile, or expired logins never trigger silent bypasses — the popover simply shows *"Sign in via Built-in Browser to load live details"* with a 1-click button opening the page in Polyglot's built-in browser pane.

---

### 2.2 M4-J — Built-in Browser & Consented Edge/Chrome Integration

#### What is & isn't technically feasible for Edge & Chrome data reuse

| Browser Artifact | Edge & Chrome Location | Encrypted? | Safe Sanctioned Access Strategy |
| :--- | :--- | :--- | :--- |
| **Profiles metadata** (`Local State`) | Windows: `%LOCALAPPDATA%\Microsoft\Edge\User Data` & `%LOCALAPPDATA%\Google\Chrome\User Data`<br>macOS: `~/Library/Application Support/Microsoft Edge` & `Google/Chrome` | **No (JSON)** | Parse profile display names, avatars, and folder names (`Default`, `Profile 1`, …) after explicit user consent. |
| **Bookmarks** (`Bookmarks`) | `<ProfileDir>/Bookmarks` | **No (JSON)** | Direct read-only parse into Polyglot's Built-in Browser bookmarks bar and URL autocomplete. |
| **Browsing History** (`History`) | `<ProfileDir>/History` (SQLite) | **No (SQLite)** | Copy `History` (+ `-wal`/`-shm` if present) to a temporary snapshot before querying with `SQLITE_OPEN_READONLY` to avoid `database is locked` errors while Edge/Chrome is open. |
| **Cookies & Auth Sessions** (`Network/Cookies`) | `<ProfileDir>/Network/Cookies` | **YES — App-Bound Encryption (`v20`) on Windows; Keychain Safe Storage on macOS** | **Do NOT decrypt from disk.** Windows ABE verifies caller path (`msedge.exe`/`chrome.exe`) via a SYSTEM COM elevation service; third-party decryption is intentionally blocked and flagged as infostealer behavior by Defender/AV. Use the 3 sanctioned session paths below instead. |

#### Three-Path Sanctioned Browser Architecture
1. **Embedded In-App Browser Pane (`flutter_inappwebview`):**
   - Uses native **Edge WebView2** on Windows (pre-installed on Win10/11) and native **WKWebView** on macOS — lightweight, native scrolling, zero Electron/CEF bundle bloat.
   - Persists its own user data folder (`<appDataDir>/browser_profile/`) with full `CookieManager`, tabs, address bar, history/bookmark autocomplete (seeded from consented Edge/Chrome import), and dockable placement inside Polyglot's Right Context Panel (`Preview` / `Browser`) or detachable window.
   - Once signed in (including Passkeys / Windows Hello / corporate SSO), sessions persist cleanly across restarts and directly power **M4-I Phase 2 Interactive Chips**.
2. **Consented Live Edge/Chrome Session Attachment (Zero Re-login):**
   - **Google Chrome (M144+):** Guided consent setup pointing the user to `chrome://inspect/#remote-debugging` (`--autoConnect`), where Chrome presents its native OS-level permission prompt allowing Polyglot to attach over localhost CDP and share live cookies/logins/extensions safely.
   - **Microsoft Edge:** Guided setup supporting either a **dedicated persistent Polyglot Edge profile** launched with `--remote-debugging-port` (auto-seeded with consented Edge bookmarks/history) or `edge://inspect` attachment.
3. **Optional Polyglot Companion MV3 Extension (Edge & Chrome):**
   - A small open-source Manifest V3 extension communicating over **Native Messaging (`stdio`)** to Polyglot. Because it executes inside the legitimate Edge/Chrome process, it cleanly reads only **user-allowlisted domains** via `chrome.cookies` (working seamlessly with App-Bound Encryption, zero AV warnings) and can push scoped auth state into Polyglot's embedded `CookieManager` on explicit user click (*"Share github.com session with Polyglot"*).
4. **Agent Integration via Loopback MCP (`PolyglotBrowserMcpServer`):**
   - Follows the exact security model of `PolyglotPlanMcpServer` (`127.0.0.1:0` + per-launch random Bearer token).
   - Exposes browser navigation, accessibility/DOM snapshots, screenshots, and scoped form/click actions to **Codex, Grok, Antigravity, and Custom ACP** with Polyglot's approval bar and domain allowlists/denylists.

---

### 2.3 M4-K — Cross-Platform Computer Use & Guided Elevated Access (Windows vs. macOS)

#### Direct Answer: Can Windows be as smooth as macOS?
**Yes — and for standard desktop applications (~90% of daily work), Windows is actually *smoother* than macOS.**

- **Why Windows wins out of the box for standard apps:**
  - Windows **UI Automation (`IUIAutomation`)**, **`Windows.Graphics.Capture`**, and **`SendInput`** require **zero OS privacy popups** for normal user-level applications (VS Code, browsers, Explorer, Office, Figma, Slack, standard terminals).
  - Polyglot's [`app/windows/runner/runner.exe.manifest`](../../app/windows/runner/runner.exe.manifest) **already declares `PerMonitorV2` DPI awareness**, avoiding multi-monitor coordinate scaling bugs.
- **Where Windows requires explicit elevation guidance (UIPI):**
  - Windows **User Interface Privilege Isolation (UIPI)** silently drops `SendInput` and window messages sent from a standard-integrity process to elevated Administrator windows (Admin PowerShell, Task Manager, MSI installers, Device Manager).
  - **Clean personal-app solution (2-tier mode in Polyglot's Setup Wizard):**
    - **Tier 1 (Standard — Instant, Zero UAC):** Runs out of the box for all non-elevated apps. If the agent attempts to target an elevated window, Polyglot detects the higher integrity level cleanly and displays an inline hint (*"Target window runs as Administrator — Enable Elevated Helper in Settings → Computer Use"*).
    - **Tier 2 (Elevated Parity — Guided 1-Click Setup):** Installs a small standalone helper binary (`polyglot-cu-helper.exe`) into `%ProgramFiles%\Polyglot\` with `<requestedExecutionLevel level="asInvoker" uiAccess="true" />`, signed with a locally generated **personal Code Signing certificate** (`New-SelfSignedCertificate`) imported into Local Machine `Trusted Root` + `Trusted Publishers` via a single transparent, user-approved elevated setup script. *(No paid EV certificate required for personal builds; avoids repeated UAC prompts on launch; UAC Secure Desktop itself remains human-only by Windows security design.)*
- **Where macOS actually has MORE friction (and how our Setup Wizard fixes it):**
  - Polyglot's [`app/macos/Runner/Release.entitlements`](../../app/macos/Runner/Release.entitlements) already sets `com.apple.security.app-sandbox = false`, so Accessibility and ScreenCaptureKit are unlocked.
  - However, macOS **TCC** (`Accessibility` + `Screen & System Audio Recording`) requires manual System Settings toggles, macOS Sequoia+ triggers periodic re-prompts, and **ad-hoc signed `.dmg` releases invalidate TCC permissions on every rebuild** (causing the "toggle is ON but access is still denied" bug).
  - **Guided macOS Wizard fixes:** Live permission status probes (`AXIsProcessTrusted`, `CGPreflightScreenCaptureAccess`), 1-click System Settings deep-links, automatic stale-signature detection with 1-click recovery instructions, and an optional local **Keychain Self-Signed Code Signing identity** guide for stable TCC persistence across personal rebuilds.

#### Unified Engine & Safety Architecture (Both OSes)
- **Pluggable Best-in-Class Backends behind Polyglot's Safety & Elevation Gateway** *(revised in [m4-jk-hardening-and-followups.md](m4-jk-hardening-and-followups.md) so Polyglot avoids reinventing bespoke Rust/Swift OS accessibility daemons)*:
  - **Windows primary backend:** `mediar-ai/terminator` (`terminator-mcp-agent`, MIT, prebuilt Rust UIA binary) or `pm-jd/WindowsMCP.NET` / `CursorTouch/Windows-MCP` for deep `IUIAutomation` semantic trees, `InvokePattern`/`ValuePattern`, and fast screen capture — paired with Polyglot's locally signed Tier-2 `%ProgramFiles%\Polyglot\polyglot-cu-helper.exe` (`uiAccess="true"`) for elevated Admin-window input parity.
  - **macOS primary backend:** `openclaw/Peekaboo` (`brew install openclaw/tap/peekaboo` / `npx @steipete/peekaboo`, native Swift `AXUIElement` + `ScreenCaptureKit` + `CGEvent` with indexed element maps) — paired with Polyglot's macOS TCC readiness probe and Keychain signing guide.
  - **CUA preset (Cross-Platform Background & Sandbox):** `trycua/cua` (`cua-driver mcp` / `cua-mcp-server`, MIT core) for non-cursor-hijacking background host control or isolated Lume/Cua Sandbox desktop VMs — shipped as a first-class auto-detected preset without bundling Python/QEMU/VM images in Polyglot's installer.
  - **Zero-install fallback & Custom `stdio` MCP:** keep Polyglot's built-in `ComputerUseEngine` as the zero-dependency default fallback, and allow any custom `stdio` MCP server command/args (`WindowsMCP.NET`, `Windows-MCP`, `munim-computer-use`, etc.).
  - Normalized tools exposed via loopback **`PolyglotComputerUseMcpServer`**: `cu_status`, `cu_list_windows`, `cu_ui_tree`, `cu_screenshot` (inline image content), `cu_click`, `cu_drag`, `cu_type`, `cu_hotkey`, `cu_scroll`, `cu_focus_window`, and gated `cu_backend_call` pass-through.
- **Mandatory Safety & User Control Guardrails (Always Owned by Polyglot):**
  - **Global Hardware Kill-Switch:** Active-only OS-global abort chord (`Ctrl+Alt+Shift+Esc` / `⌃⌥⇧Esc`) that immediately halts actions and terminates any active child backend process, plus **physical mouse-hijack auto-pause**.
  - **Visual Active Border Overlay:** Native zero-idle-CPU click-through Aerospace status bezel (`WS_EX_LAYERED | WS_EX_TRANSPARENT` / click-through `NSWindow`) around the controlled display while Computer Use is active.
  - **App Allowlist / Denylist & Approval Gate:** Explicit opt-in per session + built-in denylist protection checked against the active/target foreground window for password managers, Keychain/Credential Manager, and OS security dialogs.
  - **Cross-Prompt Injection (XPIA) Mitigation:** Treat all extracted UI text/DOM content as untrusted data; enforce `computerUseRequireApproval` for high-impact actions (file deletion, form submission, terminal execution, credential prompts).

---

## 3. Recommended Delivery Order (Incremental & Isolated)

1. **`M4-J` Phase 1 (Built-in Browser Pane + Consented Edge/Chrome History & Bookmarks Import + Loopback Browser MCP):** Immediate standalone value and lays the `CookieManager` / WebView foundation.
2. **`M4-I` Phase 2 (Interactive Live Website Chips):** Builds directly on `M4-J`'s persistent session + opt-in CLI/API connectors (`GitHub`, `Linear`, `Figma`, `Jira`, `Notion`, `YouTube`, `arXiv`).
3. **`M4-J` Phase 2 (Live Chrome `--autoConnect` / Edge CDP Attachment + Optional Companion MV3 Extension):** Adds zero-relogin reuse of active Edge/Chrome auth sessions.
4. **`M4-K` (Cross-Platform Computer Use Gateway + Guided Windows/macOS Elevated Access Wizard + Safety Kill-Switch):** Ships Tier 1 (instant user-space UIA/AX + capture + input) first, followed by Tier 2 guided elevated `uiAccess` (Windows), active-only global kill-switch & border overlays (PR `#12`), and pluggable best-in-class per-OS third-party CU MCP backends (`Terminator` / `Peekaboo` + optional `CUA`) in Follow-Up PR C.

---

## 4. Post-PR #7 Follow-Up Hardening

For the exact disposition of intentional PR `#7` trade-offs vs. concrete follow-up PRs — including completed **Follow-Up PR A** (PR `#12`: Windows Tier-2 `uiAccess` dispatch, OS-global kill-switch & click-through border overlay), optional **Follow-Up PR B** (inline `ContextPanel` browser), revised **Follow-Up PR C** (pluggable best-in-class per-OS third-party CU MCP backends — `Terminator` on Windows, `Peekaboo` on macOS, optional `CUA`/custom — behind Polyglot's Safety & Elevation Gateway), and **Follow-Up PR D** (`v1.1` MV3 Native Messaging) — see [m4-jk-hardening-and-followups.md](m4-jk-hardening-and-followups.md).
