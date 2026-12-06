document.getElementById('syncBtn').addEventListener('click', async () => {
  const statusEl = document.getElementById('status');
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!tab?.url || !/^https?:\/\//i.test(tab.url)) {
    statusEl.textContent = 'Open an http/https tab first.';
    return;
  }
  statusEl.textContent = 'Syncing scoped session...';
  chrome.runtime.sendMessage({ type: 'SYNC_ACTIVE_DOMAIN', url: tab.url }, (res) => {
    if (res?.ok) {
      statusEl.textContent = `Synced ${res.count} cookies for ${res.domain}.`;
    } else {
      statusEl.textContent = `Sync failed: ${res?.error ?? 'Native host not registered'}`;
    }
  });
});
