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
  if (!response.ok) {
    const errorText = await response.text().catch(() => "");
    if (response.status === 409 || errorText.includes("Duplicate download URL")) {
      return { ok: true, duplicate: true };
    }
    throw new Error(`SwiftLoad HTTP ${response.status}`);
  }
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

function cancelBrowserDownload(id) {
  return new Promise((resolve) => chrome.downloads.cancel(id, resolve));
}

function eraseBrowserDownload(id) {
  return new Promise((resolve) => chrome.downloads.erase({ id }, resolve));
}

const restartedDownloadURLs = new Map();

function restartBrowserDownload(url) {
  return new Promise((resolve, reject) => {
    chrome.downloads.download({ url, saveAs: false }, (downloadId) => {
      if (chrome.runtime.lastError || downloadId === undefined) {
        reject(new Error(chrome.runtime.lastError?.message || "browser restart failed"));
      } else {
        resolve(downloadId);
      }
    });
  });
}

chrome.downloads.onCreated.addListener(async (item) => {
  const restartedAt = restartedDownloadURLs.get(item.url) || 0;
  if (restartedAt && Date.now() - restartedAt < 10_000) {
    restartedDownloadURLs.delete(item.url);
    return;
  }
  const settings = await getSettings();
  if (!settings.interceptDownloads || !shouldIntercept(item, settings)) return;

  await cancelBrowserDownload(item.id);
  try {
    await sendToSwiftLoad(item.url, item.referrer);
  } catch (_) {
    flashBadge("!", "#b3261e", 1800);
    try {
      await eraseBrowserDownload(item.id);
      restartedDownloadURLs.set(item.url, Date.now());
      await restartBrowserDownload(item.url);
    } catch (_) {
      // Keep the extension quiet if Chrome cannot restart the original URL.
    }
    return;
  }

  try {
    await eraseBrowserDownload(item.id);
  } catch (_) {
    // SwiftLoad already owns the download; failing to erase a cancelled browser entry is harmless.
  }
  flashBadge("↓", "#1c62b9");
});
