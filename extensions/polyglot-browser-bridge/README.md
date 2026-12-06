# Polyglot Browser Bridge (MV3 Companion Extension)

Optional companion extension for **Microsoft Edge** and **Google Chrome** supporting Polyglot `M4-J`.

## Why an Extension?
Chrome 127+ and Edge 130+ on Windows enforce **App-Bound Encryption (`v20`)**, intentionally preventing external desktop apps from decrypting cookie files on disk. Because this MV3 extension runs *inside* Edge/Chrome with your explicit consent, it can forward scoped cookies for **only the domains you click to sync** directly to Polyglot Desktop via Native Messaging without disabling browser security policies or triggering antivirus warnings.

## Loading Unpacked (Edge or Chrome)
1. Open `edge://extensions` or `chrome://extensions`.
2. Toggle **Developer mode** ON.
3. Click **Load unpacked** and select this `extensions/polyglot-browser-bridge` directory.
4. Click the extension icon on any signed-in site (e.g. GitHub, Linear, Figma, Notion) to sync that domain's session to Polyglot.
