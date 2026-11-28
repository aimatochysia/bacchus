// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Bacchus Dark Mode. The app sends the config over the "bacchus" port:
//   {type: "config", enabled, brightness, contrast, sepia, grayscale, sites: {site: bool}}
// `sites` overrides `enabled` per site (scheme://host without www.).
"use strict";
let config = { enabled: false, brightness: 100, contrast: 100, sepia: 0, grayscale: 0, sites: {} };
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

function settingsFor(url) {
  const site = siteKey(url);
  const on = Object.prototype.hasOwnProperty.call(config.sites, site) ? !!config.sites[site] : !!config.enabled;
  return {
    on,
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
  } catch (e) {
    port = null;
    return;
  }
  // If the app wasn't listening yet when we connected, nothing ever
  // answers: try again until the first config arrives.
  const mine = port;
  let answered = false;
  setTimeout(() => {
    if (!answered && port === mine) {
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
      broadcast();
    } else if (m && m.type === "status?") {
      // Ask every page for a fresh report, then answer.
      broadcast("report");
      setTimeout(() => port && port.postMessage(status()), 500);
    }
  });
  port.onDisconnect.addListener(() => {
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
    return Promise.resolve(settingsFor(url));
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
