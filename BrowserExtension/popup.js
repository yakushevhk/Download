const statusNode = document.getElementById("status");
const statsNode = document.getElementById("stats");
const apiPortNode = document.getElementById("api-port");
const interceptNode = document.getElementById("intercept");
const extensionsNode = document.getElementById("extensions");
const minSizeNode = document.getElementById("min-size");
const mediaNode = document.getElementById("media");
const sendPageButton = document.getElementById("send-page");
const scanLinksButton = document.getElementById("scan-links");
const scanPanel = document.getElementById("scan-panel");
const scanSummary = document.getElementById("scan-summary");
const scanList = document.getElementById("scan-list");
const scanSelectAllButton = document.getElementById("scan-select-all");
const scanClearButton = document.getElementById("scan-clear");
const sendSelectedButton = document.getElementById("send-selected");
const diagnosticsButton = document.getElementById("diagnostics");
const pauseAllButton = document.getElementById("pause-all");
const resumeAllButton = document.getElementById("resume-all");

const SWIFTLOAD_CLIENT_HEADER = { "X-SwiftLoad-Client": "swiftload-macos" };
const PAUSABLE_STATUSES = ["waiting", "downloading", "scheduled"];
const RESUMABLE_STATUSES = ["paused", "failed", "scheduled"];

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
    if (Number(stats.activeConnections) > 0) parts.push(`соединения: ${stats.activeConnections}`);
    if (Number(stats.torrentPeers) > 0) parts.push(`пиры: ${stats.torrentPeers}`);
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
    const results = await Promise.allSettled(targets.map((item) => apiFetch(`/downloads/${item.id}/${action}`, { method: "POST" }).then((response) => {
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
    })));
    const succeeded = results.filter((result) => result.status === "fulfilled").length;
    const failed = results.length - succeeded;
    statusNode.textContent = failed ? `${label}: ${succeeded}, ошибок: ${failed}` : `${label}: ${succeeded}`;
    statusNode.className = failed ? "bad" : "ok";
    setTimeout(ping, 700);
  } catch (_) {
    statusNode.textContent = "SwiftLoad не отвечает";
    statusNode.className = "bad";
  }
}

pauseAllButton.addEventListener("click", () => performMassAction("pause", PAUSABLE_STATUSES, "Поставлено на паузу"));
resumeAllButton.addEventListener("click", () => performMassAction("resume", RESUMABLE_STATUSES, "Запущено"));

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
    statsNode.textContent = `Интернет: ${report.internetReachable ? "OK" : "ошибка"} · скорость: ${speed} · соединения: ${report.activeConnections || 0} · пиры: ${report.torrentPeers || 0}`;
  } catch (_) {
    statsNode.textContent = "Диагностика не удалась";
  } finally {
    clearTimeout(timeout);
    diagnosticsButton.disabled = false;
  }
});

function extensionFor(urlString) {
  try {
    const pathname = new URL(urlString).pathname;
    const name = pathname.split("/").pop() || "";
    const dot = name.lastIndexOf(".");
    return dot >= 0 ? name.slice(dot + 1).toLowerCase() : "";
  } catch (_) {
    return "";
  }
}

function fileLabel(urlString, fallback) {
  try {
    const pathname = new URL(urlString).pathname;
    return decodeURIComponent(pathname.split("/").pop() || fallback || urlString);
  } catch (_) {
    return fallback || urlString;
  }
}

function collectPageMediaAndLinks() {
  const results = [];
  const add = (rawURL, kind, text) => {
    if (!rawURL) return;
    try {
      results.push({
        url: new URL(rawURL, document.baseURI).href,
        kind,
        text: String(text || "").trim().slice(0, 120)
      });
    } catch (_) {}
  };
  document.querySelectorAll("a[href]").forEach((node) => add(node.getAttribute("href"), "link", node.textContent));
  document.querySelectorAll("video[src], audio[src], source[src]").forEach((node) => add(node.getAttribute("src"), "media", node.getAttribute("title") || node.getAttribute("aria-label")));
  return results.slice(0, 500);
}

function filteredScanCandidates(entries) {
  const configured = extensionsNode.value.split(/[ ,;\n]+/).map((value) => value.trim().replace(/^\./, "").toLowerCase()).filter(Boolean);
  const fallback = DEFAULT_SETTINGS.interceptExtensions.split(/[ ,;\n]+/).map((value) => value.trim().replace(/^\./, "").toLowerCase()).filter(Boolean);
  const allowedExtensions = new Set(configured.length ? configured : fallback);
  const mediaExtensions = new Set(["mp3", "flac", "m4a", "aac", "wav", "ogg", "opus", "mp4", "m4v", "mkv", "avi", "mov", "webm"]);
  const seen = new Set();
  const results = [];
  for (const entry of entries || []) {
    const url = entry.url;
    if (!url || seen.has(url)) continue;
    const isMagnet = url.toLowerCase().startsWith("magnet:");
    const extension = extensionFor(url);
    const matchesExtension = allowedExtensions.has(extension);
    const matchesMedia = mediaNode.checked && entry.kind === "media" && mediaExtensions.has(extension);
    if (!isMagnet && !matchesExtension && !matchesMedia) continue;
    seen.add(url);
    results.push({ ...entry, label: fileLabel(url, entry.text) });
    if (results.length >= 100) break;
  }
  return results;
}

function renderScanResults(links) {
  scanList.textContent = "";
  scanPanel.hidden = false;
  scanSummary.textContent = links.length ? `Найдено файловых ссылок: ${links.length}` : "Файловые ссылки на странице не найдены";
  sendSelectedButton.disabled = !links.length;
  scanSelectAllButton.disabled = !links.length;
  for (const link of links) {
    const row = document.createElement("label");
    row.className = "scan-item";
    const checkbox = document.createElement("input");
    checkbox.type = "checkbox";
    checkbox.checked = true;
    checkbox.dataset.url = link.url;
    const text = document.createElement("span");
    const title = document.createElement("span");
    title.textContent = link.label;
    const url = document.createElement("small");
    url.textContent = link.url;
    text.append(title, url);
    row.append(checkbox, text);
    scanList.append(row);
  }
}

scanLinksButton.addEventListener("click", async () => {
  scanLinksButton.disabled = true;
  scanSummary.textContent = "Сканирую страницу…";
  scanPanel.hidden = false;
  try {
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    if (!tab?.id) throw new Error("Нет активной вкладки");
    const executions = await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      func: collectPageMediaAndLinks
    });
    const entries = executions?.[0]?.result || [];
    renderScanResults(filteredScanCandidates(entries));
  } catch (_) {
    scanSummary.textContent = "Не удалось сканировать страницу. На chrome:// и Web Store это запрещено браузером.";
    scanList.textContent = "";
    sendSelectedButton.disabled = true;
  } finally {
    scanLinksButton.disabled = false;
  }
});

scanSelectAllButton.addEventListener("click", () => {
  scanList.querySelectorAll('input[type="checkbox"]').forEach((checkbox) => {
    checkbox.checked = true;
  });
});

scanClearButton.addEventListener("click", () => {
  scanList.querySelectorAll('input[type="checkbox"]').forEach((checkbox) => {
    checkbox.checked = false;
  });
});

sendSelectedButton.addEventListener("click", async () => {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  const checkedUrls = Array.from(scanList.querySelectorAll('input[type="checkbox"]:checked')).map((checkbox) => checkbox.dataset.url).filter(Boolean);
  if (!checkedUrls.length) return;
  let existingUrls = new Set();
  try {
    const response = await apiFetch("/downloads");
    if (response.ok) {
      existingUrls = new Set((await response.json()).map((item) => item.url));
    }
  } catch (_) {}
  const urls = checkedUrls.filter((url) => !existingUrls.has(url));
  const skipped = checkedUrls.length - urls.length;
  sendSelectedButton.disabled = true;
  if (!urls.length) {
    scanSummary.textContent = `Уже в SwiftLoad: ${skipped}`;
    sendSelectedButton.disabled = false;
    return;
  }
  scanSummary.textContent = `Отправляю 0/${urls.length}…`;
  let sent = 0;
  let failed = 0;
  for (let index = 0; index < urls.length; index += 3) {
    const chunk = urls.slice(index, index + 3);
    const results = await Promise.allSettled(chunk.map((url) => apiFetch("/downloads", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ url, referrer: tab?.url || url })
    }).then((response) => {
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
    })));
    sent += results.filter((result) => result.status === "fulfilled").length;
    failed += results.filter((result) => result.status === "rejected").length;
    scanSummary.textContent = `Отправляю ${Math.min(index + chunk.length, urls.length)}/${urls.length}…`;
  }
  const duplicateNote = skipped ? ` · уже есть: ${skipped}` : "";
  scanSummary.textContent = failed ? `Добавлено: ${sent}, ошибок: ${failed}${duplicateNote}` : `Добавлено в SwiftLoad: ${sent}${duplicateNote}`;
  sendSelectedButton.disabled = false;
  setTimeout(ping, 700);
});

sendPageButton.addEventListener("click", async () => {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!tab?.url) return;
  sendPageButton.disabled = true;
  try {
    const response = await apiFetch("/downloads", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ url: tab.url, referrer: tab.url })
    });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    window.close();
  } catch (_) {
    statusNode.textContent = "Не удалось отправить страницу в SwiftLoad";
    statusNode.className = "bad";
  } finally {
    sendPageButton.disabled = false;
  }
});

ping();
loadSettings();
