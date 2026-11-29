// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Bacchus Dark Mode. The app sends the config over the "bacchus" port:
//   {type: "config", enabled, brightness, contrast, sepia, grayscale, sites: {site: bool}}
// `sites` overrides `enabled` per site (scheme://host without www.).
// The same config carries the page zoom per main domain, in percent:
//   zoom: {domain: percent}, privateZoom: {domain: percent} (private tabs,
//   never saved by the app).
// Dev builds add mediaTest: true for the emulator's mixer check.
// Tab volume (media.js) talks to the app directly, per tab, not through here.
"use strict";
let config = { enabled: false, brightness: 100, contrast: 100, sepia: 0, grayscale: 0, sites: {}, zoom: {}, privateZoom: {} };
let port = null;

function siteKey(url) {
  try {
    const u = new URL(url);
    const host = u.hostname.startsWith("www.") ? u.hostname.slice(4) : u.hostname;
    return u.protocol.replace(":", "") + "://" + host;
  } catch (e) {
    return "";
  }
}

// Main domain, as the app keys it (url_input.dart mainDomain).
const TWO_LEVEL = /\.(co|com|net|org|gov|ac|edu|or|ne|go)\.[a-z]{2}$/;
function mainDomain(url) {
  let host = "";
  try {
    host = new URL(url).hostname.toLowerCase();
  } catch (e) {
    return "";
  }
  if (/^[\d.]+$/.test(host) || host.includes(":") || host.startsWith("[")) return host.replace(/^\[|\]$/g, "");
  const parts = host.split(".");
  const keep = TWO_LEVEL.test(host) ? 3 : 2;
  return parts.length <= keep ? host : parts.slice(parts.length - keep).join(".");
}

function zoomFor(url, incognito) {
  const d = mainDomain(url);
  const has = (o) => o && Object.prototype.hasOwnProperty.call(o, d);
  if (incognito && has(config.privateZoom)) return config.privateZoom[d];
  return has(config.zoom) ? config.zoom[d] : 100;
}

function settingsFor(url, incognito) {
  const site = siteKey(url);
  const on = Object.prototype.hasOwnProperty.call(config.sites, site) ? !!config.sites[site] : !!config.enabled;
  return {
    on,
    zoom: zoomFor(url, incognito),
    // Dev builds only: media.js may add its test tone (see there).
    mediaTest: !!config.mediaTest,
    theme: {
      brightness: config.brightness,
      contrast: config.contrast,
      sepia: config.sepia,
      grayscale: config.grayscale,
    },
  };
}

// What the pages said (see content.js), for the self-test.
const pages = new Map();
const diag = { broadcasts: 0, tabs: 0, sendErrors: 0, lastError: "" };

async function broadcast(type = "apply") {
  let tabs = [];
  try {
    tabs = await browser.tabs.query({});
  } catch (e) {
    diag.lastError = "tabs.query: " + e.message;
    return;
  }
  diag.broadcasts++;
  diag.tabs = tabs.length;
  for (const t of tabs) {
    browser.tabs.sendMessage(t.id, { type }).catch((e) => {
      diag.sendErrors++;
      diag.lastError = "tabs.sendMessage: " + e.message;
    });
  }
}

function status() {
  return {
    type: "status",
    enabled: !!config.enabled,
    sites: Object.keys(config.sites).length,
    diag,
    pages: Array.from(pages.values()),
  };
}

function connect() {
  try {
    port = browser.runtime.connectNative("bacchus");
    console.log("[bacchus-dark] port opened");
  } catch (e) {
    console.log("[bacchus-dark] connectNative failed", String(e && e.message || e));
    port = null;
    return;
  }
  // If the app wasn't listening yet when we connected, nothing ever
  // answers: try again until the first config arrives.
  const mine = port;
  let answered = false;
  setTimeout(() => {
    if (!answered && port === mine) {
      console.log("[bacchus-dark] no config from the app in 3 s, reconnecting");
      diag.reconnects = (diag.reconnects || 0) + 1;
      try {
        mine.disconnect();
      } catch (e) {}
      port = null;
      connect();
    }
  }, 3000);
  port.onMessage.addListener((m) => {
    answered = true;
    if (m && m.type === "config") {
      config = Object.assign(config, m);
      config.sites = m.sites || {};
      config.zoom = m.zoom || {};
      config.privateZoom = m.privateZoom || {};
      console.log("[bacchus-dark] config, enabled", !!config.enabled);
      broadcast();
    } else if (m && m.type === "status?") {
      // Ask every page for a fresh report, then answer.
      broadcast("report");
      setTimeout(() => port && port.postMessage(status()), 500);
    }
  });
  port.onDisconnect.addListener((p) => {
    console.log("[bacchus-dark] port closed", String((p && p.error && p.error.message) || ""));
    port = null;
    setTimeout(connect, 1000);
  });
  port.postMessage({ type: "ready" });
}
connect();
console.log("[bacchus-dark] background started");

browser.runtime.onMessage.addListener((m, sender) => {
  if (m && m.type === "get") {
    const url = m.top || (sender.tab && sender.tab.url) || m.url;
    return Promise.resolve(settingsFor(url, !!(sender.tab && sender.tab.incognito)));
  }
  if (m && m.type === "status") {
    console.log("[bacchus-dark] page status", JSON.stringify(m));
    const key = sender.tab ? sender.tab.id : m.url;
    pages.set(key, Object.assign({ tab: sender.tab ? sender.tab.id : -1, at: Date.now() }, m));
    if (pages.size > 20) pages.delete(pages.keys().next().value);
    return Promise.resolve(null);
  }
  return Promise.resolve(null);
});
