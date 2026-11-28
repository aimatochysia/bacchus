// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Bacchus Shields: network blocking and cosmetic filtering with adblock-rust
// (WebAssembly). Talks to the app over the "bacchus" native port:
//   app -> {type: "config", enabled, shieldsOff: [site...]}
//   app -> {type: "update"}            refetch filter lists now
//   app -> {type: "status?"}
//   ext -> {type: "status", ready, rules, updated, errors, lists}
// Per-tab blocked counts go to the app through the tab's content script, so
// the app knows which tab they belong to.
"use strict";

const UPDATE_EVERY_MS = 4 * 24 * 3600 * 1000;
const DB_NAME = "bacchus-shields";
const ENGINE_VERSION = browser.runtime.getManifest().version + "/1";

let shields = null; // wasm_bindgen.Shields
let enabled = true;
let shieldsOff = new Set();
let status = { ready: false, rules: 0, updated: 0, errors: {}, source: "" };
let port = null;
const tabTop = new Map(); // tabId -> top-level URL
const blockedCount = new Map(); // tabId -> count for the current page
const reportTimers = new Map();

function siteKey(url) {
  try {
    const u = new URL(url);
    const host = u.hostname.startsWith("www.") ? u.hostname.slice(4) : u.hostname;
    return u.protocol.replace(":", "") + "://" + host;
  } catch (e) {
    return "";
  }
}

// ---- storage (IndexedDB holds the compiled engine) ----
function db() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, 1);
    req.onupgradeneeded = () => req.result.createObjectStore("kv");
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}
async function kvGet(key) {
  const d = await db();
  return new Promise((resolve, reject) => {
    const r = d.transaction("kv").objectStore("kv").get(key);
    r.onsuccess = () => resolve(r.result);
    r.onerror = () => reject(r.error);
  });
}
async function kvSet(key, value) {
  const d = await db();
  return new Promise((resolve, reject) => {
    const t = d.transaction("kv", "readwrite");
    t.objectStore("kv").put(value, key);
    t.oncomplete = () => resolve();
    t.onerror = () => reject(t.error);
  });
}

// ---- engine ----
async function fetchText(url) {
  const r = await fetch(url, { credentials: "omit", cache: "no-store", referrerPolicy: "no-referrer" });
  if (!r.ok) throw new Error("HTTP " + r.status);
  return r.text();
}

async function build(fromNetwork) {
  const texts = [];
  const errors = {};
  for (const l of SHIELDS_LISTS) {
    let text = null;
    if (fromNetwork) {
      try {
        text = await fetchText(l.url);
        if (text.length < 100) throw new Error("list too short");
      } catch (e) {
        errors[l.id] = String(e.message || e);
      }
    }
    if (text === null) {
      try {
        text = await fetchText(browser.runtime.getURL("lists/" + l.id + ".txt"));
      } catch (e) {
        errors[l.id] = (errors[l.id] ? errors[l.id] + "; " : "") + "no bundled copy";
        continue;
      }
    }
    texts.push(text);
  }
  const s = wasm_bindgen.Shields.fromLists(texts);
  const bytes = s.serialize();
  const allNetwork = fromNetwork && Object.keys(errors).length === 0;
  const meta = {
    version: ENGINE_VERSION,
    rules: s.rules,
    updated: Date.now(),
    source: allNetwork ? "network" : (fromNetwork ? "network+bundled" : "bundled"),
    errors,
  };
  await kvSet("engine", { bytes, meta });
  return { s, meta };
}

async function start() {
  await wasm_bindgen({ module_or_path: browser.runtime.getURL("shields_wasm_bg.wasm") });
  let saved = null;
  try {
    saved = await kvGet("engine");
  } catch (e) {}
  if (saved && saved.meta && saved.meta.version === ENGINE_VERSION) {
    try {
      shields = wasm_bindgen.Shields.fromSerialized(saved.bytes, saved.meta.rules);
      setStatus(saved.meta);
    } catch (e) {
      shields = null;
    }
  }
  if (!shields) {
    const { s, meta } = await build(false);
    shields = s;
    setStatus(meta);
  }
  scheduleUpdate();
}

function setStatus(meta) {
  status = { ready: true, rules: meta.rules, updated: meta.updated, errors: meta.errors || {}, source: meta.source };
  sendStatus();
}

let updating = false;
async function update() {
  if (updating) return;
  updating = true;
  try {
    const { s, meta } = await build(true);
    const old = shields;
    shields = s;
    if (old) old.free();
    setStatus(meta);
  } catch (e) {
    status.errors = Object.assign({}, status.errors, { build: String(e.message || e) });
    sendStatus();
  } finally {
    updating = false;
  }
}

function scheduleUpdate() {
  const due = status.source === "bundled" ? 60 * 1000 : Math.max(60 * 1000, status.updated + UPDATE_EVERY_MS - Date.now());
  setTimeout(async () => {
    await update();
    scheduleUpdate();
  }, due);
}

const ready = start().catch((e) => {
  status.errors = { start: String(e.message || e) };
  sendStatus();
});

// ---- app port ----
function sendStatus() {
  if (!port) return;
  try {
    port.postMessage(Object.assign({ type: "status", lists: SHIELDS_LISTS.map((l) => l.name), updating }, status));
  } catch (e) {}
}

function connect() {
  try {
    port = browser.runtime.connectNative("bacchus");
  } catch (e) {
    port = null;
    return;
  }
  port.onMessage.addListener((m) => {
    if (!m || typeof m !== "object") return;
    if (m.type === "config") {
      enabled = m.enabled !== false;
      shieldsOff = new Set(Array.isArray(m.shieldsOff) ? m.shieldsOff : []);
    } else if (m.type === "update") {
      update();
    } else if (m.type === "status?") {
      sendStatus();
    } else if (m.type === "check") {
      // Self-test: what would happen to this request?
      const d = shields ? JSON.parse(shields.check(m.url, m.source || m.url, m.requestType || "script")) : null;
      port.postMessage({ type: "check", id: m.id, decision: d, ready: !!shields });
    }
  });
  port.onDisconnect.addListener(() => {
    port = null;
    setTimeout(connect, 1000);
  });
  sendStatus();
}
connect();

// ---- network blocking ----
function off(tabId, fallbackUrl) {
  if (!enabled) return true;
  const top = tabTop.get(tabId) || fallbackUrl || "";
  return shieldsOff.has(siteKey(top));
}

function countBlocked(tabId) {
  if (tabId < 0) return;
  blockedCount.set(tabId, (blockedCount.get(tabId) || 0) + 1);
  if (reportTimers.has(tabId)) return;
  reportTimers.set(
    tabId,
    setTimeout(() => {
      reportTimers.delete(tabId);
      browser.tabs
        .sendMessage(tabId, { type: "blocked", count: blockedCount.get(tabId) || 0, url: tabTop.get(tabId) || "" }, { frameId: 0 })
        .catch(() => {});
    }, 300),
  );
}

function decide(details) {
  if (!shields) return {};
  const type = details.type;
  if (type === "main_frame") {
    tabTop.set(details.tabId, details.url);
    blockedCount.set(details.tabId, 0);
    if (off(details.tabId, details.url)) return {};
    // Main documents are never blocked here (that's the phishing/malware
    // check in the app), but tracking parameters are removed.
    const d = JSON.parse(shields.check(details.url, details.url, "document"));
    if (d.rewritten && d.rewritten !== details.url) return { redirectUrl: d.rewritten };
    return {};
  }
  const source = details.documentUrl || details.originUrl || tabTop.get(details.tabId) || details.url;
  if (off(details.tabId, source)) return {};
  const d = JSON.parse(shields.check(details.url, source, type));
  if (d.block) {
    countBlocked(details.tabId);
    return { cancel: true };
  }
  if (d.rewritten && d.rewritten !== details.url) return { redirectUrl: d.rewritten };
  return {};
}

browser.webRequest.onBeforeRequest.addListener(
  (details) => {
    if (shields) return decide(details);
    // Hold requests until the engine is ready (at most 5 s) so nothing
    // slips through right after start.
    return Promise.race([ready, new Promise((r) => setTimeout(r, 5000))]).then(() => decide(details));
  },
  { urls: ["<all_urls>"] },
  ["blocking"],
);

browser.tabs.onRemoved.addListener((tabId) => {
  tabTop.delete(tabId);
  blockedCount.delete(tabId);
});

// ---- cosmetic filtering for content scripts ----
browser.runtime.onMessage.addListener((m, sender) => {
  if (!m || !shields) return Promise.resolve(null);
  const tabId = sender.tab ? sender.tab.id : -1;
  const top = tabTop.get(tabId) || m.url;
  if (off(tabId, top)) return Promise.resolve({ off: true });
  if (m.type === "cosmetic") {
    return Promise.resolve(JSON.parse(shields.cosmetic(m.url)));
  }
  if (m.type === "hidden") {
    return Promise.resolve(JSON.parse(shields.hidden(m.classes || [], m.ids || [], m.exceptions || [])));
  }
  if (m.type === "count") {
    return Promise.resolve({ count: blockedCount.get(tabId) || 0 });
  }
  return Promise.resolve(null);
});
