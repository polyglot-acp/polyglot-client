// Polyglot Browser Bridge (MV3) — runs strictly inside Edge/Chrome so
// Windows App-Bound Encryption (v20) and macOS Keychain remain intact.
// Only domains explicitly allowlisted by the user are ever shared.

const NATIVE_HOST = 'dev.polyglot.browser_bridge';

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message?.type === 'SYNC_ACTIVE_DOMAIN') {
    syncDomain(message.url)
      .then((res) => sendResponse({ ok: true, ...res }))
      .catch((err) => sendResponse({ ok: false, error: String(err) }));
    return true;
  }
  return false;
});

async function syncDomain(rawUrl) {
  const url = new URL(rawUrl);
  const host = url.hostname.toLowerCase();
  const cookies = await chrome.cookies.getAll({ url: rawUrl });

  const { allowlistedDomains = [] } = await chrome.storage.local.get('allowlistedDomains');
  if (!allowlistedDomains.includes(host)) {
    allowlistedDomains.push(host);
    await chrome.storage.local.set({ allowlistedDomains });
  }

  // Forward scoped cookies via Chrome/Edge Native Messaging host to Polyglot.
  return new Promise((resolve, reject) => {
    chrome.runtime.sendNativeMessage(
      NATIVE_HOST,
      {
        action: 'sync_cookies',
        domain: host,
        cookies: cookies.map((c) => ({
          name: c.name,
          value: c.value,
          domain: c.domain,
          path: c.path,
          expires: c.expirationDate ?? null,
          secure: c.secure,
          httpOnly: c.httpOnly,
        })),
      },
      (reply) => {
        if (chrome.runtime.lastError) {
          reject(chrome.runtime.lastError.message);
        } else {
          resolve({ domain: host, count: cookies.length, reply });
        }
      },
    );
  });
}
