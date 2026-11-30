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
const ENGINE_VERSION = browser.runtime.getManifest().version + "/3";

let shields = null; // wasm_bindgen.Shields
let enabled = true;
let shieldsOff = new Set();
// "ubo" while the bundled uBlock Origin is the blocking engine: Shields then
// only strips tracking tags and blocks cross-site beacons.
let engine = "shields";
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

// uBO scriptlets (lists/scriptlets.json, built by tool/build_scriptlets.mjs).
// Bundled only: they change with the app, not with the filter lists.
let scriptletsJson = null;
async function scriptlets() {
  if (scriptletsJson === null) {
    try {
      scriptletsJson = await fetchText(browser.runtime.getURL("lists/scriptlets.json"));
    } catch (e) {
      scriptletsJson = "";
      status.errors = Object.assign({}, status.errors, { scriptlets: "no bundled scriptlets" });
    }
  }
  return scriptletsJson;
}

async function build(fromNetwork) {
  const texts = [];
  const trusted = [];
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
    trusted.push(l.trusted ? 1 : 0);
  }
  // Dev builds only: the self-test's scriptlet filter (see tool/build_shields.sh).
  try {
    const t = await fetchText(browser.runtime.getURL("lists/bacchus-selftest.txt"));
    if (t) {
      texts.push(t);
      trusted.push(0);
    }
  } catch (e) {}
  const s = wasm_bindgen.Shields.fromLists(texts, Uint8Array.from(trusted), await scriptlets());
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
      shields = wasm_bindgen.Shields.fromSerialized(saved.bytes, saved.meta.rules, await scriptlets());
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
  status = {
    ready: true,
    rules: meta.rules,
    updated: meta.updated,
    errors: meta.errors || {},
    source: meta.source,
    scriptlets: shields ? shields.scriptlets : 0,
  };
  resetScriptlets();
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
    port.postMessage(
      Object.assign({ type: "status", engine, lists: SHIELDS_LISTS.map((l) => l.name), updating, injection: injectionStats, beaconsBlocked, beaconProbe }, status),
    );
  } catch (e) {}
}

function connect() {
  try {
    port = browser.runtime.connectNative("bacchus");
    console.log("[bacchus-shields] port opened");
  } catch (e) {
    console.log("[bacchus-shields] connectNative failed", String(e && e.message || e));
    port = null;
    return;
  }
  // If the app wasn't listening yet when we connected, its config never
  // comes: try again until it does.
  const mine = port;
  let answered = false;
  setTimeout(() => {
    if (!answered && port === mine) {
      console.log("[bacchus-shields] no config from the app in 3 s, reconnecting");
      try {
        mine.disconnect();
      } catch (e) {}
      port = null;
      connect();
    }
  }, 3000);
  port.onMessage.addListener((m) => {
    answered = true;
    if (!m || typeof m !== "object") return;
    if (m.type === "config") {
      enabled = m.enabled !== false;
      shieldsOff = new Set(Array.isArray(m.shieldsOff) ? m.shieldsOff : []);
      engine = m.engine === "ubo" ? "ubo" : "shields";
      resetScriptlets();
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
  port.onDisconnect.addListener((p) => {
    console.log("[bacchus-shields] port closed", String((p && p.error && p.error.message) || ""));
    port = null;
    setTimeout(connect, 1000);
  });
  sendStatus();
}
connect();

// ---- scriptlets ----
// A page's `+js()` scriptlets must run before the page's own scripts. A
// content script registered for the page's host runs synchronously at
// document_start, so it is registered (and the document request held) before
// the first document of a host loads. content.js injects them too if the
// registration came too late.
const registered = new Map(); // host -> {code, reg}
const injectionStats = { registered: 0, injected: 0, failed: 0, lastError: "" };

function resetScriptlets() {
  for (const r of registered.values()) {
    if (r.reg) r.reg.unregister().catch(() => {});
  }
  registered.clear();
  injectionStats.registered = 0;
}

function scriptletsFor(url) {
  if (!shields) return "";
  try {
    return JSON.parse(shields.cosmetic(url)).injected_script || "";
  } catch (e) {
    return "";
  }
}

async function ensureScriptlets(url, tabId) {
  if (!browser.contentScripts || engine !== "shields" || off(tabId, url)) return;
  let host;
  try {
    const u = new URL(url);
    if (u.protocol !== "https:" && u.protocol !== "http:") return;
    host = u.hostname;
  } catch (e) {
    return;
  }
  const code = scriptletsFor(url);
  const old = registered.get(host);
  if (old && old.code === code) return;
  if (old && old.reg) old.reg.unregister().catch(() => {});
  registered.delete(host);
  if (!code) return;
  // Keep at most 300 hosts registered.
  if (registered.size >= 300) {
    const [h, r] = registered.entries().next().value;
    if (r.reg) r.reg.unregister().catch(() => {});
    registered.delete(h);
  }
  const entry = { code, reg: null };
  registered.set(host, entry);
  try {
    entry.reg = await browser.contentScripts.register({
      matches: ["*://" + host + "/*"],
      js: [{ code: "(" + injectorSource + ")(" + JSON.stringify(code) + "," + JSON.stringify(host) + ");" }],
      runAt: "document_start",
      allFrames: true,
    });
    injectionStats.registered = registered.size;
  } catch (e) {
    injectionStats.lastError = "register: " + (e.message || e);
  }
}

// Runs in the content script world (see content.js for the same function).
const injectorSource = String(function (code, host) {
  if (location.hostname !== host || window.__bacchusScriptlets) return;
  window.__bacchusScriptlets = true;
  const id = "__bacchus_" + Math.random().toString(36).slice(2);
  const s = document.createElement("script");
  s.textContent = "(function(){try{window." + id + "=1}catch(e){}\nconst scriptletGlobals={};\n" + code + "\n})();";
  (document.head || document.documentElement).appendChild(s);
  s.remove();
  let ok = false;
  try {
    ok = window.wrappedJSObject[id] === 1;
    delete window.wrappedJSObject[id];
  } catch (e) {}
  browser.runtime.sendMessage({ type: "injected", ok, early: true }).catch(() => {});
});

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

// ---- link tags and beacons ----
// Tracking tags removed from every page and frame address, also before the
// engine is ready. Gecko's own stripping keeps utm_*, and the AdGuard list's
// $removeparam rules only apply once the engine has loaded.
const STRIP = new Set([
  "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid",
  "igshid", "igsh", "li_fat_id", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp",
  "hsctatracking", "mkt_tok", "oly_anon_id", "oly_enc_id", "s_cid", "vero_id", "vero_conv", "wickedid",
  "rb_clickid", "__s", "_openstat", "epik", "srsltid", "ref_src", "spm",
  "_ga", "_gl", "mtm_campaign", "mtm_source", "mtm_medium", "pk_campaign", "pk_source", "pk_medium",
]);
const STRIP_PREFIX = ["utm_"];
// Share-link trackers that are ordinary words elsewhere: only on these sites.
const STRIP_ON = { si: /(^|\.)(youtube\.com|youtu\.be|spotify\.com)$/, feature: /(^|\.)(youtube\.com|youtu\.be)$/ };

function stripTags(url) {
  let u;
  try {
    u = new URL(url);
  } catch (e) {
    return url;
  }
  if (!u.search) return url;
  let changed = false;
  for (const k of Array.from(u.searchParams.keys())) {
    const key = k.toLowerCase();
    const only = STRIP_ON[key];
    if (only ? only.test(u.hostname) : STRIP.has(key) || STRIP_PREFIX.some((p) => key.startsWith(p))) {
      u.searchParams.delete(k);
      changed = true;
    }
  }
  return changed ? u.toString() : url;
}

// Registrable domain, approximately (enough to tell first from third party
// for beacons): the last two labels, or three under common two-level TLDs.
const TWO_LEVEL = /\.(co|com|net|org|gov|ac|edu|or|ne|go)\.[a-z]{2}$/;
function site(host) {
  const parts = host.split(".");
  const n = TWO_LEVEL.test(host) ? 3 : 2;
  return parts.slice(-n).join(".");
}

let beaconsBlocked = 0;
// The self-test's beacon (?bacchus_beacon=1), as the engine saw it.
const beaconProbe = [];

const HUMAN_CHECK = [
  /^https:\/\/([a-z0-9-]+\.)*challenges\.cloudflare\.com\//,
  /^https:\/\/([a-z0-9-]+\.)*cloudflarecaptcha\.com\//,
  /^https:\/\/www\.(google|gstatic)\.com\/recaptcha\//,
  /^https:\/\/(www\.)?recaptcha\.net\//,
  /^https:\/\/([a-z0-9-]+\.)*hcaptcha\.com\//,
];
function humanCheck(url) {
  return HUMAN_CHECK.some((r) => r.test(url));
}

function decide(details) {
  const type = details.type;
  if (type === "main_frame" || type === "sub_frame") {
    if (type === "main_frame") {
      tabTop.set(details.tabId, details.url);
      blockedCount.set(details.tabId, 0);
    }
    if (off(details.tabId, type === "main_frame" ? details.url : undefined)) return {};
    // Documents are never blocked here (that's the phishing/malware check in
    // the app), but tracking parameters are removed.
    let url = stripTags(details.url);
    if (shields && engine === "shields") {
      const d = JSON.parse(shields.check(url, url, type === "main_frame" ? "document" : "subdocument"));
      if (d.rewritten) url = d.rewritten;
    }
    return url !== details.url ? { redirectUrl: url } : {};
  }
  const source = details.documentUrl || details.originUrl || tabTop.get(details.tabId) || details.url;
  if (details.url.includes("bacchus_beacon=1") && beaconProbe.length < 5) {
    beaconProbe.push(type + " from " + String(source).slice(0, 40));
  }
  if (off(details.tabId, source)) return {};
  // Human checks (Cloudflare, reCAPTCHA, hCaptcha) fail if any of their own
  // requests is held back.
  if (humanCheck(details.url)) return {};
  // sendBeacon and <a ping> to another site only ever track.
  if (type === "beacon" || type === "ping") {
    try {
      if (site(new URL(details.url).hostname) !== site(new URL(source).hostname)) {
        beaconsBlocked++;
        countBlocked(details.tabId);
        return { cancel: true };
      }
    } catch (e) {
      beaconsBlocked++;
      return { cancel: true };
    }
  }
  if (!shields || engine !== "shields") return {};
  const d = JSON.parse(shields.check(details.url, source, type));
  if (d.block) {
    countBlocked(details.tabId);
    return { cancel: true };
  }
  if (d.rewritten && d.rewritten !== details.url) return { redirectUrl: d.rewritten };
  return {};
}

function withScriptlets(details, result) {
  if (details.type !== "main_frame" && details.type !== "sub_frame") return result;
  // At most 300 ms: never hold a page for long because of this.
  return Promise.race([ensureScriptlets(details.url, details.tabId), new Promise((r) => setTimeout(r, 300))]).then(
    () => result,
  );
}

browser.webRequest.onBeforeRequest.addListener(
  (details) => {
    if (shields) return withScriptlets(details, decide(details));
    // Not ready yet: tags are still stripped right away.
    if (details.type === "main_frame" || details.type === "sub_frame") {
      const r = decide(details);
      if (r.redirectUrl) return r;
    }
    // Hold requests until the engine is ready (at most 5 s) so nothing
    // slips through right after start.
    return Promise.race([ready, new Promise((r) => setTimeout(r, 5000))]).then(() =>
      withScriptlets(details, decide(details)),
    );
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
  if (engine !== "shields" || off(tabId, top)) return Promise.resolve({ off: true });
  if (m.type === "cosmetic") {
    return Promise.resolve(JSON.parse(shields.cosmetic(m.url)));
  }
  if (m.type === "hidden") {
    return Promise.resolve(JSON.parse(shields.hidden(m.classes || [], m.ids || [], m.exceptions || [])));
  }
  if (m.type === "injected") {
    if (m.ok) injectionStats.injected++;
    else {
      injectionStats.failed++;
      injectionStats.lastError = "inline script refused on " + (sender.url || "?");
    }
    return Promise.resolve(null);
  }
  if (m.type === "count") {
    return Promise.resolve({ count: blockedCount.get(tabId) || 0 });
  }
  return Promise.resolve(null);
});
