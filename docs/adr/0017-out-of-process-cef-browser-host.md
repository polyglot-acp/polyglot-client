# ADR 0017: Out-of-Process CEF Browser Host, Cross-Process GPU Texture Sharing, and Zero-MB Idle Shutdown

- **Status:** Accepted
- **Date:** 2026-12-27
- **Repositories:** `polyglot` (`app/`), paired with `polyglot-webview-cef`
- **Related:** [ADR 0003](./0003-layering-and-state.md), [ADR 0010](./0010-dart-client-governance-and-ui-decomposition.md), [ADR 0015](./0015-host-memory-governance-and-lifecycle-invariants.md)

---

## Context

`ADR 0015` eliminated monotonic Dart heap growth and enforced default-coverage memory governance across Polyglot's 7×24 host services. However, a live process audit of `polyglot.exe` revealed one structural footprint that cannot be reclaimed inside the main process:

1. **CEF cannot re-initialize after `CefShutdown()` in the same OS process.** Once the user opens the Built-in Browser a single time, `polyglot.exe` / `Polyglot.app` loads `libcef.dll` / `Chromium Embedded Framework.framework` (~260 MB) and spawns the Chromium GPU, Network, Storage, Utility, and Renderer child processes (~465 MB total Private Bytes). Even after closing all browser tabs and collapsing the browser panel for days, that footprint remains pinned until the entire Polyglot application exits.
2. **Hidden-panel VBlank wakeups:** Once `webview_cef` is loaded, its display-vblank driver (`IDXGIOutput::WaitForVBlank` on Windows, `CVDisplayLink` on macOS) continues waking at monitor refresh rate (e.g., 120 Hz) even when the docked browser panel is hidden (`isVisible == false`).
3. **Blast-radius coupling:** Hosting the CEF Browser process in-process means a Chromium/GPU/plugin crash inside CEF tears down the entire Polyglot workbench and all active agent sessions.

Upstream `hlwhl/webview_cef` (`0.7.0`) and upstream Chromium/CEF (`149`–`158`) do not support in-process `CefInitialize()` after `CefShutdown()`, so an out-of-process browser host is the only architecture that preserves 120 Hz zero-copy GPU rendering while enabling true 0 MB idle memory reclamation and crash isolation.

---

## Decision

Move the CEF Browser process out of `polyglot.exe` / `Polyglot.app` into a dedicated **out-of-process CEF Host helper** (`webview_cef_host.exe` on Windows; embedded XPC/Helper on macOS), communicating with a thin, zero-CEF Flutter plugin bridge via binary IPC and cross-process GPU shared surfaces.

### 1. Process Topology & Crash/Orphan Containment

- **Main GUI process (`polyglot.exe` / `Polyglot.app`):**
  - Links **zero** `libcef.dll` / `Chromium Embedded Framework` symbols.
  - Registers a lightweight `webview_cef` Flutter plugin (`webview_cef_plugin.dll` on Windows) that manages the helper lifecycle, local Flutter external GPU textures, Win32/macOS IME & keyboard hooks, and IPC framing.
- **Out-of-process CEF Host (`webview_cef_host.exe` on Windows; macOS Helper/XPC in Phase 2):**
  - Spawned lazily on `WebviewManager.initialize(...)`.
  - Runs `CefExecuteProcess` (for its own `--type=gpu-process`, `--type=renderer`, `--type=utility`, `--type=network` children via `browser_subprocess_path`) and `CefInitialize` / `CefShutdown` in its own isolated OS process.
  - Exposes the standard localhost CDP endpoint (`http://127.0.0.1:<port>`) directly from the host process so `@playwright/mcp`, `chrome-devtools-mcp`, and cookie sync work unchanged.
  - **Orphan-free containment:**
    - **Windows:** Parent assigns `webview_cef_host.exe` to an unnamed Win32 Job Object with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`. If `polyglot.exe` crashes or is terminated, the OS kernel immediately terminates `webview_cef_host.exe` and its entire Chromium child tree.
    - **macOS (Phase 2):** Embedded XPC Service lifecycle + parent-death watchdog guarantees zero orphaned helpers.
- **Repeatable Lifecycle (`init -> quit -> init`):**
  - Calling `quit` sends a graceful `Shutdown` IPC message; `webview_cef_host` closes all browsers, runs `CefShutdown()`, and exits (with a bounded 2 s timeout fallback to `TerminateProcess`).
  - Re-calling `initialize(...)` spawns a fresh `webview_cef_host` process, unlocking unlimited shutdown/restart cycles within a single Polyglot session.

### 2. Binary IPC Wire Protocol (`common/cef_ipc_protocol.h` — Contract SoT)

All control, input, and surface notifications travel over a local duplex byte stream (Windows Named Pipe `\\.\pipe\polyglot_webview_cef_<pid>_<seq>`; macOS XPC / Unix socket in Phase 2) using little-endian length-prefixed frames (`uint32 payloadLen`, `uint8 opcode`, `payload`):

| Opcode | Name | Direction | Payload |
| :--- | :--- | :--- | :--- |
| `0x01` | `MethodCall` | Client -> Host | `uint32 reqId`, `string method`, serialized `WValue` args |
| `0x02` | `MethodResult` | Host -> Client | `uint32 reqId`, `int32 status` (`>0` ok, `<0` err, `0` unimpl), serialized `WValue` |
| `0x03` | `EventInvoke` | Host -> Client | `string method`, serialized `WValue` args (callbacks: URL/title/load/popup/focus/IME/etc.) |
| `0x04` | `KeyEvent` | Client -> Host | `uint32 type`, `uint32 modifiers`, `int32 winKeyCode`, `int32 nativeKeyCode`, `uint8 isSystemKey`, `uint16 character`, `uint16 unmodifiedChar` |
| `0x05` | `ImeEvent` | Client -> Host | `uint8 action` (`0=setComposition`, `1=commitText`, `2=finishComposition`), `int32 cursor`, `string utf8Text` |
| `0x06` | `SurfaceRegister` | Host -> Client | `int32 browserId`, `uint32 slotIndex`, `uint64 childNtHandle` (16 B) |
| `0x07` | `FrameReady` | Host -> Client | `int32 browserId`, `uint32 slotIndex` (8 B/frame) |
| `0x08` | `HostVisibility` | Client -> Host | `uint8 visible` (`0=hidden` -> pauses VSync + `WasHidden(true)`, `1=visible` -> resumes VSync + `WasHidden(false)`) |
| `0x09` | `Shutdown` | Client -> Host | Empty — triggers `CloseAllBrowsers(true)` + `CefShutdown()` + clean process exit |
| `0x0A` | `SoftwareFrame` | Host -> Client | Fallback when GPU texture unavailable: `int32 browserId`, `uint32 width`, `uint32 height`, BGRA bytes |
| `0x0B` | `SurfaceAck` | Client -> Host | `int32 browserId`, `uint64 childNtHandle` (12 B — acknowledges `DuplicateHandle` + `OpenSharedResource1` handoff) |

### 3. Cross-Process Zero-Copy GPU Texture Ring

- **Windows (Phase 1):**
  - Inside `webview_cef_host.exe`, each browser maintains a 2-slot ring of D3D11 textures created with `D3D11_RESOURCE_MISC_SHARED_NTHANDLE | D3D11_RESOURCE_MISC_SHARED_KEYEDMUTEX` (shared via `IDXGIResource1::CreateSharedHandle` and synchronized across processes with `IDXGIKeyedMutex`).
  - On `OnAcceleratedPaint`: acquire the slot's `IDXGIKeyedMutex`, open CEF's ephemeral shared texture via `OpenSharedResource1`, GPU `CopyResource` into `ring[slot]`, release the keyed mutex, and emit `FrameReady` (8 B).
  - Only on tab creation or resize: send `SurfaceRegister` (16 B) with the child's NT handle value. The parent plugin (`webview_cef_plugin.dll`, which holds `hChildProcess` from `CreateProcessW`) duplicates the handle via `DuplicateHandle(hChildProcess, childHandle, GetCurrentProcess(), &localHandle, 0, FALSE, DUPLICATE_SAME_ACCESS)`, opens it once via `OpenSharedResource1`, immediately calls `CloseHandle(localHandle)`, and replies with `SurfaceAck` (`0x0B`, 12 B) so the host knows the shared NT handle has been safely duplicated before retiring or reusing the slot.
  - On `FrameReady`: the parent plugin acquires the slot's `IDXGIKeyedMutex`, performs a GPU-resident `CopyResource` from `ring[slot]` into its ANGLE bridge texture (`D3D11_RESOURCE_MISC_SHARED`), releases the keyed mutex, and invokes `FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable`. Zero CPU pixel copies, zero `OpenSharedResource1` per frame.
- **macOS (Phase 2):**
  - Embedded XPC Service allocates a 2-slot `IOSurface`-backed `CVPixelBufferPool`, Metal-blits CEF's `IOSurface`, transfers each slot's surface once per resize via `IOSurfaceCreateXPCObject` / `IOSurfaceLookupFromXPCObject`, and signals `FrameReady` to `FlutterTextureRegistry`.

### 4. Visibility Gating, Idle Auto-Shutdown, and Crash Recovery (`CefBrowserEngine`)

- **Visibility gating (`setVisible(bool)`):**
  - Wired from `DockedBrowserTab.isVisible` via `BuiltInBrowserService.setViewportVisible(bool)` to both `ManagedCdpBrowserEngine` and `CefBrowserEngine`.
  - When hidden (`false`), `webview_cef_host` immediately pauses its VSync driver and calls `WasHidden(true)` on all browsers (0% background GPU/VBlank wakeups while warm).
- **Idle auto-shutdown to 0 MB (`idleShutdownTimeout`, default `10 minutes`):**
  - Gated on `CefRuntimeAdapter.supportsIdleShutdown` (`Platform.isWindows` in Phase 1). macOS stays on `WasHidden` visibility gating without calling `quit()` until Phase 2 moves macOS CEF out-of-process.
  - Starts when the browser panel is hidden (`!isVisible`). Any user interaction, navigation, or Browser MCP call refreshes `touchActivity()`.
  - When `now - lastActivityAt >= idleShutdownTimeout` while hidden and idle:
    1. Snapshots open tab URLs + active tab index into `_suspendedTabUrls` / `_suspendedActiveIndex`.
    2. Disposes tab handles and calls `_runtime.quit()`, terminating `webview_cef_host` and reclaiming **100% of CEF + Chromium child RAM (~465 MB -> 0 MB)**.
    3. Resets `_initialized = false` (keeping `_unavailable = false`) and increments `idleShutdownCount`.
  - Next time the user opens the Browser tab or a Browser MCP tool targets the open tabs (`_ensureCefAwakeForMcp()` / `ensureRunning()`): spawns a fresh `webview_cef_host` and transparently restores `_suspendedTabUrls` (cookies & login sessions persist on disk in `cef_profile`).
- **Crash isolation & recovery (`onHostExited`):**
  - If `webview_cef_host` terminates unexpectedly, the thin plugin emits `onHostExited(int exitCode)` on the `webview_cef` channel (graceful `quit()` suppresses this callback).
  - `CefBrowserEngine` clears dead tabs, snapshots their last URLs into `_suspendedTabUrls` (including any still-unrestored URLs if a crash occurs mid-restore), resets `_initialized = false` (never permanently wedging `_unavailable = true`), increments `crashRestartCount`, and automatically re-launches cleanly on the next interaction.
- **Observability (`ADR 0015` `HostMemoryParticipant`):**
  - `BuiltInBrowserService.collectMemoryBudgets()` reports `cefTabs`, `cdpTabs`, `cefRunning` (`maxAllowed: 1`), `cefSuspendedTabs`, `cefIdleShutdowns`, and `cefCrashRestarts`.

---

## Rollout Phases

1. **Phase 1 (Windows Native Host + Dart Lifecycle — Parallel Tracks):**
   - `polyglot-webview-cef`: `common/cef_ipc_protocol.h`, `windows/webview_cef_host_main.cpp`, thin `windows/webview_cef_plugin.cpp` & `webview_cef_gpu_texture.cc`, `windows/CMakeLists.txt`, and Dart `WebviewManager` (`setVisible`, repeatable `init`/`quit`, `onHostExited`). Verified with `flutter build windows` and `dumpbin /dependents`.
   - `polyglot`: `CefBrowserEngine` visibility gating, idle auto-shutdown + tab restoration, crash recovery, `BuiltInBrowserService` & `DockedBrowserTab` wiring, runner cleanup (removing `/DELAYLOAD` & `initCEFProcesses` from `polyglot.exe`), and deterministic unit/widget tests.
2. **Phase 2 (macOS Out-of-Process XPC Helper + CI Parity):**
   - Reuse `common/cef_ipc_protocol.h` with macOS embedded XPC Service (`IOSurfaceCreateXPCObject`) and verify single-arch + universal builds via GitHub Actions `test_macos.yaml`.

---

## Consequences

- **True 0 MB idle browser footprint:** Closing or hiding the Built-in Browser past the idle window reclaims the entire ~465 MB Chromium process tree without restarting Polyglot.
- **Process crash isolation:** Chromium/GPU/renderer faults cannot crash `polyglot.exe` or interrupt running coding agents.
- **Zero hidden-panel VBlank wakeups:** VSync ticks and Chromium rendering pause immediately when the browser panel is hidden.
- **Clean dependency boundary:** `polyglot.exe` no longer links `libcef.dll` or requires MSVC `/DELAYLOAD` workarounds.
