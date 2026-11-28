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

async function broadcast() {
  const tabs = await browser.tabs.query({});
  for (const t of tabs) {
    browser.tabs.sendMessage(t.id, { type: "apply" }).catch(() => {});
  }
}

function connect() {
  try {
    port = browser.runtime.connectNative("bacchus");
  } catch (e) {
    port = null;
    return;
  }
  port.onMessage.addListener((m) => {
    if (m && m.type === "config") {
      config = Object.assign(config, m);
      config.sites = m.sites || {};
      broadcast();
    }
  });
  port.onDisconnect.addListener(() => {
    port = null;
    setTimeout(connect, 1000);
  });
  port.postMessage({ type: "ready" });
}
connect();

browser.runtime.onMessage.addListener((m, sender) => {
  if (m && m.type === "get") {
    const url = m.top || (sender.tab && sender.tab.url) || m.url;
    return Promise.resolve(settingsFor(url));
  }
  return Promise.resolve(null);
});
