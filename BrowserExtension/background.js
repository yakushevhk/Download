const API = "http://127.0.0.1:46123/downloads";

async function sendToSwiftLoad(url, referrer) {
  const response = await fetch(API, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ url, referrer })
  });
  if (!response.ok) throw new Error(`SwiftLoad HTTP ${response.status}`);
  return response.json();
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
  if (!url || !/^https?:\/\//i.test(url)) return;
  try {
    await sendToSwiftLoad(url, tab?.url);
    chrome.action.setBadgeText({ text: "✓" });
    setTimeout(() => chrome.action.setBadgeText({ text: "" }), 1800);
  } catch (error) {
    chrome.action.setBadgeText({ text: "!" });
    setTimeout(() => chrome.action.setBadgeText({ text: "" }), 2500);
  }
});

chrome.downloads.onCreated.addListener(async (item) => {
  const settings = await chrome.storage.local.get({ interceptDownloads: false });
  if (!settings.interceptDownloads) return;
  if (!item.url || !/^https?:\/\//i.test(item.url)) return;
  try {
    await sendToSwiftLoad(item.url, item.referrer);
    chrome.downloads.cancel(item.id);
    chrome.downloads.erase({ id: item.id });
  } catch (_) {
    // If SwiftLoad is not running, keep the normal browser download.
  }
});
