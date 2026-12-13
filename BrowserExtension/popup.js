const statusNode = document.getElementById("status");
const statsNode = document.getElementById("stats");
const apiPortNode = document.getElementById("api-port");
const interceptNode = document.getElementById("intercept");
const extensionsNode = document.getElementById("extensions");
const minSizeNode = document.getElementById("min-size");
const mediaNode = document.getElementById("media");
const sendPageButton = document.getElementById("send-page");
const diagnosticsButton = document.getElementById("diagnostics");
const pauseAllButton = document.getElementById("pause-all");
const resumeAllButton = document.getElementById("resume-all");

const SWIFTLOAD_CLIENT_HEADER = { "X-SwiftLoad-Client": "swiftload-macos" };

const DEFAULT_SETTINGS = {
  apiPort: 46123,
  interceptDownloads: false,
  interceptExtensions: "zip,rar,7z,tar,gz,xz,bz2,iso,dmg,pkg,exe,msi,mp3,flac,wav,mp4,mkv,avi,mov,webm,pdf,epub,doc,docx,xls,xlsx,ppt,pptx",
  minSizeMB: 0,
  interceptMedia: true
};

function apiPort() {
  return Math.min(65535, Math.max(1024, Number(apiPortNode.value) || 46123));
}

function apiFetch(path, options = {}) {
  const headers = { ...(options.headers || {}), ...SWIFTLOAD_CLIENT_HEADER };
  return fetch(`http://127.0.0.1:${apiPort()}${path}`, { ...options, headers });
}

async function ping() {
  try {
    const response = await apiFetch("/ping");
    if (!response.ok) throw new Error();
    statusNode.textContent = "SwiftLoad запущен";
    statusNode.className = "ok";
    loadStats();
  } catch (_) {
    statusNode.textContent = "SwiftLoad не отвечает";
    statusNode.className = "bad";
  }
}

function formatSpeed(bytesPerSecond) {
  return `${formatBytes(bytesPerSecond)}/с`;
}

function formatBytes(bytes) {
  const units = ["Б", "КБ", "МБ", "ГБ", "ТБ"];
  let value = Number(bytes) || 0;
  let index = 0;
  while (value >= 1024 && index < units.length - 1) {
    value /= 1024;
    index += 1;
  }
  return `${value.toFixed(value >= 100 || index === 0 ? 0 : 1)} ${units[index]}`;
}

async function loadStats() {
  try {
    const response = await apiFetch("/stats");
    if (!response.ok) throw new Error();
    const stats = await response.json();
    const parts = [
      `Скачано: ${formatBytes(stats.totalBytesDownloaded)}`,
      `активных: ${stats.activeDownloads}`,
      `скорость: ${formatSpeed(stats.currentSpeedBytesPerSecond)}`,
      `ошибок: ${stats.failedDownloads}`
    ];
    if (Number(stats.activeConnections) > 0) parts.push(`conn: ${stats.activeConnections}`);
    if (Number(stats.torrentPeers) > 0) parts.push(`peers: ${stats.torrentPeers}`);
    statsNode.textContent = parts.join(" · ");
  } catch (_) {
    statsNode.textContent = "";
  }
}

async function loadSettings() {
  const settings = await chrome.storage.local.get(DEFAULT_SETTINGS);
  apiPortNode.value = settings.apiPort;
  interceptNode.checked = settings.interceptDownloads;
  extensionsNode.value = settings.interceptExtensions;
  minSizeNode.value = settings.minSizeMB;
  mediaNode.checked = settings.interceptMedia;
}

async function saveSettings() {
  await chrome.storage.local.set({
    apiPort: apiPort(),
    interceptDownloads: interceptNode.checked,
    interceptExtensions: extensionsNode.value,
    minSizeMB: Math.max(0, Number(minSizeNode.value) || 0),
    interceptMedia: mediaNode.checked
  });
}

for (const node of [interceptNode, mediaNode]) {
  node.addEventListener("change", saveSettings);
}
for (const node of [extensionsNode, minSizeNode]) {
  node.addEventListener("input", saveSettings);
}
apiPortNode.addEventListener("input", async () => {
  await saveSettings();
  ping();
});

async function performMassAction(action, statuses, label) {
  try {
    const response = await apiFetch("/downloads");
    if (!response.ok) throw new Error();
    const downloads = await response.json();
    const targets = downloads.filter((item) => statuses.includes(item.status));
    await Promise.all(targets.map((item) => apiFetch(`/downloads/${item.id}/${action}`, { method: "POST" })));
    statusNode.textContent = `${label}: ${targets.length}`;
    statusNode.className = "ok";
    setTimeout(ping, 700);
  } catch (_) {
    statusNode.textContent = "SwiftLoad не отвечает";
    statusNode.className = "bad";
  }
}

pauseAllButton.addEventListener("click", () => performMassAction("pause", ["downloading", "merging", "verifying"], "Поставлено на паузу"));
resumeAllButton.addEventListener("click", () => performMassAction("resume", ["waiting", "scheduled", "paused", "failed"], "Запущено"));

diagnosticsButton.addEventListener("click", async () => {
  diagnosticsButton.disabled = true;
  statsNode.textContent = "Диагностика сети…";
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 15000);
  try {
    const response = await apiFetch("/diagnostics", { signal: controller.signal });
    if (!response.ok) throw new Error();
    const report = await response.json();
    const speed = report.measuredBytesPerSecond ? formatSpeed(report.measuredBytesPerSecond) : "нет данных";
    statsNode.textContent = `Интернет: ${report.internetReachable ? "OK" : "ошибка"} · скорость: ${speed} · conn: ${report.activeConnections || 0} · peers: ${report.torrentPeers || 0}`;
  } catch (_) {
    statsNode.textContent = "Диагностика не удалась";
  } finally {
    clearTimeout(timeout);
    diagnosticsButton.disabled = false;
  }
});

sendPageButton.addEventListener("click", async () => {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!tab?.url) return;
  await apiFetch("/downloads", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ url: tab.url, referrer: tab.url })
  });
  window.close();
});

ping();
loadSettings();
