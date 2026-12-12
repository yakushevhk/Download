const statusNode = document.getElementById("status");
const interceptNode = document.getElementById("intercept");
const sendPageButton = document.getElementById("send-page");

async function ping() {
  try {
    const response = await fetch("http://127.0.0.1:46123/ping");
    if (!response.ok) throw new Error();
    statusNode.textContent = "SwiftLoad запущен";
    statusNode.className = "ok";
  } catch (_) {
    statusNode.textContent = "SwiftLoad не отвечает";
    statusNode.className = "bad";
  }
}

async function loadSettings() {
  const settings = await chrome.storage.local.get({ interceptDownloads: false });
  interceptNode.checked = settings.interceptDownloads;
}

interceptNode.addEventListener("change", async () => {
  await chrome.storage.local.set({ interceptDownloads: interceptNode.checked });
});

sendPageButton.addEventListener("click", async () => {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!tab?.url) return;
  await fetch("http://127.0.0.1:46123/downloads", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ url: tab.url, referrer: tab.url })
  });
  window.close();
});

ping();
loadSettings();
