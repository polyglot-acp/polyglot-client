# Polyglot Browser Bridge (MV3 Companion Extension)

> **Status: Experimental Scaffold (`v1.1` follow-up)**  
> This extension directory contains the Manifest V3 popup/background scaffold for per-domain cookie syncing. OS Native Messaging host registration (`HKCU\...\NativeMessagingHosts\dev.polyglot.browser_bridge` on Windows / `~/Library/Application Support/.../NativeMessagingHosts/` on macOS) and the loopback intake daemon are deferred to `v1.1`.  
> **For live auth reuse today**, use Polyglot's **Built-in Desktop Browser** (`Settings → Browser`) or **`CdpBrowserBridge`** (`chrome://inspect/#remote-debugging` / Edge isolated debug profile).

Optional companion extension for **Microsoft Edge** and **Google Chrome** supporting Polyglot `M4-J`.

## Why an Extension?
Chrome 127+ and Edge 130+ on Windows enforce **App-Bound Encryption (`v20`)**, intentionally preventing external desktop apps from decrypting cookie files on disk. Because an MV3 extension runs *inside* Edge/Chrome with your explicit consent, it can forward scoped cookies for **only the domains you click to sync** directly to Polyglot Desktop via Native Messaging without disabling browser security policies or triggering antivirus warnings.

## Loading Unpacked (Experimental)
1. Open `edge://extensions` or `chrome://extensions`.
2. Toggle **Developer mode** ON.
3. Click **Load unpacked** and select this `extensions/polyglot-browser-bridge` directory.
4. *(Requires the `v1.1` Native Messaging host registration to complete `sendNativeMessage` delivery into Polyglot.)*
