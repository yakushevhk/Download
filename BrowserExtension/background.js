const SWIFTLOAD_CLIENT_HEADER = { "X-SwiftLoad-Client": "swiftload-macos" };

const DEFAULT_SETTINGS = {
  apiPort: 46123,
  interceptDownloads: false,
  interceptExtensions: "zip,rar,7z,tar,gz,xz,bz2,iso,dmg,pkg,exe,msi,mp3,flac,wav,mp4,mkv,avi,mov,webm,pdf,epub,doc,docx,xls,xlsx,ppt,pptx",
  minSizeMB: 0,
  interceptMedia: true
};

async function getSettings() {
  return chrome.storage.local.get(DEFAULT_SETTINGS);
}

async function apiURL(path) {
  const settings = await getSettings();
  const port = Math.min(65535, Math.max(1024, Number(settings.apiPort) || 46123));
  return `http://127.0.0.1:${port}${path}`;
}

async function sendToSwiftLoad(url, referrer) {
  const response = await fetch(await apiURL("/downloads"), {
    method: "POST",
    headers: { "Content-Type": "application/json", ...SWIFTLOAD_CLIENT_HEADER },
    body: JSON.stringify({ url, referrer })
  });
  if (!response.ok) throw new Error(`SwiftLoad HTTP ${response.status}`);
  return response.json();
}

function extensionFor(item) {
  const source = (item.filename || item.url || "").split("?")[0].split("#")[0];
  const match = source.match(/\.([A-Za-z0-9]{1,8})$/);
  return match ? match[1].toLowerCase() : "";
}

function isSendablePageOrLink(url) {
  return /^https?:\/\//i.test(url || "") || /^magnet:\?/i.test(url || "");
}

function shouldIntercept(item, settings) {
  if (!item.url || !/^https?:\/\//i.test(item.url)) return false;
  const size = Number(item.fileSize || item.totalBytes || 0);
  const minBytes = Math.max(0, Number(settings.minSizeMB) || 0) * 1024 * 1024;
  if (minBytes > 0 && size > 0 && size < minBytes) return false;

  const extensions = String(settings.interceptExtensions || "")
    .split(/[ ,;\n]+/)
    .map((value) => value.trim().replace(/^\./, "").toLowerCase())
    .filter(Boolean);
  if (!extensions.length) return true;

  const ext = extensionFor(item);
  if (extensions.includes(ext)) return true;
  if (settings.interceptMedia && /^(video|audio)\//i.test(item.mime || "")) return true;
  return false;
}

async function flashBadge(text, color, delay = 1800) {
  chrome.action.setBadgeBackgroundColor({ color });
  chrome.action.setBadgeText({ text });
  setTimeout(() => chrome.action.setBadgeText({ text: "" }), delay);
}

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.create({
    id: "swiftload-link",
    title: "Скачать через SwiftLoad",
    contexts: ["link", "image", "video", "audio", "page"]
  });
});

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  const url = info.linkUrl || info.srcUrl || info.pageUrl;
  if (!url || !isSendablePageOrLink(url)) return;
  try {
    await sendToSwiftLoad(url, tab?.url);
    flashBadge("✓", "#16863a");
  } catch (_) {
    flashBadge("!", "#b3261e", 2500);
  }
});

chrome.downloads.onCreated.addListener(async (item) => {
  const settings = await getSettings();
  if (!settings.interceptDownloads || !shouldIntercept(item, settings)) return;
  try {
    await sendToSwiftLoad(item.url, item.referrer);
    chrome.downloads.cancel(item.id);
    chrome.downloads.erase({ id: item.id });
    flashBadge("↓", "#1c62b9");
  } catch (_) {
    flashBadge("!", "#b3261e", 1800);
    // If SwiftLoad is not running, keep the normal browser download.
  }
});
