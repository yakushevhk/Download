const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

function element() {
  return {
    addEventListener() {},
    append() {},
    checked: false,
    className: "",
    dataset: {},
    disabled: false,
    hidden: false,
    querySelectorAll() { return []; },
    textContent: "",
    value: ""
  };
}

function jsonResponse(value, status = 200) {
  return {
    ok: status >= 200 && status < 300,
    status,
    async json() { return value; },
    async text() { return JSON.stringify(value); }
  };
}

async function loadPopup(downloads, posts) {
  const nodes = new Map();
  const document = {
    getElementById(id) {
      if (!nodes.has(id)) nodes.set(id, element());
      return nodes.get(id);
    },
    createElement() { return element(); }
  };
  const fetch = async (url, options = {}) => {
    const pathname = new URL(url).pathname;
    if (pathname === "/ping") return jsonResponse({ ok: true, version: "0.2.3" });
    if (pathname === "/stats") return jsonResponse({});
    if (pathname === "/downloads" && !options.method) return jsonResponse(downloads);
    if (pathname.startsWith("/downloads/") && options.method === "POST") {
      posts.push(pathname);
      return jsonResponse({ ok: true });
    }
    throw new Error(`unexpected fetch ${options.method || "GET"} ${pathname}`);
  };
  const context = {
    AbortController,
    URL,
    chrome: {
      storage: {
        local: {
          async get(defaults) { return defaults; },
          async set() {}
        }
      }
    },
    document,
    fetch,
    setTimeout,
    window: { close() {} }
  };
  const source = fs.readFileSync(path.join(__dirname, "..", "popup.js"), "utf8");
  return vm.runInNewContext(`${source}\n;({ performMassAction, PAUSABLE_STATUSES, RESUMABLE_STATUSES });`, context);
}

function fixtureDownloads() {
  return [
    ["waiting", "00000000-0000-0000-0000-000000000001"],
    ["downloading", "00000000-0000-0000-0000-000000000002"],
    ["scheduled", "00000000-0000-0000-0000-000000000003"],
    ["merging", "00000000-0000-0000-0000-000000000004"],
    ["paused", "00000000-0000-0000-0000-000000000005"],
    ["failed", "00000000-0000-0000-0000-000000000006"],
    ["completed", "00000000-0000-0000-0000-000000000007"]
  ].map(([status, id]) => ({ id, status }));
}

test("popup mass pause targets exactly the core pausable statuses", async () => {
  const posts = [];
  const popup = await loadPopup(fixtureDownloads(), posts);
  assert.deepEqual(Array.from(popup.PAUSABLE_STATUSES), ["waiting", "downloading", "scheduled"]);
  await popup.performMassAction("pause", popup.PAUSABLE_STATUSES, "pause");
  assert.deepEqual([...posts].sort(), [
    "/downloads/00000000-0000-0000-0000-000000000001/pause",
    "/downloads/00000000-0000-0000-0000-000000000002/pause",
    "/downloads/00000000-0000-0000-0000-000000000003/pause"
  ].sort());
});

test("popup mass resume targets exactly the core resumable statuses", async () => {
  const posts = [];
  const popup = await loadPopup(fixtureDownloads(), posts);
  assert.deepEqual(Array.from(popup.RESUMABLE_STATUSES), ["paused", "failed", "scheduled"]);
  await popup.performMassAction("resume", popup.RESUMABLE_STATUSES, "resume");
  assert.deepEqual([...posts].sort(), [
    "/downloads/00000000-0000-0000-0000-000000000005/resume",
    "/downloads/00000000-0000-0000-0000-000000000006/resume",
    "/downloads/00000000-0000-0000-0000-000000000003/resume"
  ].sort());
});

test("popup includes dark scheme variables and scan clear control", () => {
  const html = fs.readFileSync(path.join(__dirname, "..", "popup.html"), "utf8");
  const source = fs.readFileSync(path.join(__dirname, "..", "popup.js"), "utf8");
  assert.match(html, /prefers-color-scheme:\s*dark/);
  assert.match(html, /id="scan-clear"/);
  assert.match(source, /scanClearButton\.addEventListener\("click"/);
});
