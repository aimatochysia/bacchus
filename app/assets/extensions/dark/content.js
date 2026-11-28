// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

"use strict";
(() => {
  // Bot checks (Cloudflare's challenge frame) fail when their page is changed.
  if (location.hostname === "challenges.cloudflare.com") return;
  const isTop = window === window.top;
  // What happened on this page, for the self-test (top frame only).
  const state = {
    probe: window.__bacchusDarkProbe === true,
    loaded: typeof DarkReader !== "undefined",
    asked: 0,
    answered: 0,
    on: false,
    error: "",
  };
  // Messaging saved by probe.js before Dark Reader patched it.
  const rt = window.__bacchusRuntime || {
    sendMessage: (m) => browser.runtime.sendMessage(m),
    addListener: (f) => browser.runtime.onMessage.addListener(f),
  };
  const log = (...a) => isTop && console.log("[bacchus-dark]", ...a);
  log("content.js on", location.href, "probe", state.probe, "Dark Reader loaded", state.loaded);

  function report() {
    if (!isTop) return;
    let bg = "";
    try {
      bg = getComputedStyle(document.documentElement).backgroundColor;
      if (document.body) bg += " / " + getComputedStyle(document.body).backgroundColor;
    } catch (e) {}
    Promise.resolve(rt.sendMessage({
        type: "status",
        url: location.href,
        probe: state.probe,
        loaded: state.loaded,
        asked: state.asked,
        answered: state.answered,
        on: state.on,
        styles: document.querySelectorAll("style.darkreader").length,
        ua: navigator.userAgent,
        width: window.innerWidth,
        zoom: (document.documentElement && document.documentElement.style.getPropertyValue("zoom")) || "",
        bg,
        error: state.error,
      }))
      .catch(() => {});
  }

  function fail(where, e) {
    state.error = where + ": " + ((e && e.message) || String(e));
    log("error", state.error, e && e.stack);
    report();
  }

  if (!state.loaded) {
    state.error = "Dark Reader script did not load";
    if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", report, { once: true });
    else report();
  } else {
    // Dark Reader fetches cross-origin stylesheets to invert them.
    try {
      DarkReader.setFetchMethod((url) => fetch(url, { credentials: "omit", referrerPolicy: "no-referrer" }));
    } catch (e) {
      fail("setFetchMethod", e);
    }
  }

  // Page zoom, kept per site by the app (GeckoView has no zoom of its own
  // to set). CSS zoom on the top document scales everything, frames too.
  function setZoom(percent) {
    if (!isTop) return;
    const root = document.documentElement;
    if (!root) return;
    const z = Number(percent) || 100;
    if (z === 100) {
      if (root.style.getPropertyValue("zoom")) root.style.removeProperty("zoom");
    } else {
      root.style.setProperty("zoom", String(z / 100), "important");
    }
  }

  function apply() {
    let top = location.href;
    try {
      top = window.top.location.href;
    } catch (e) {}
    state.asked++;
    Promise.resolve(rt.sendMessage({ type: "get", url: location.href, top }))
      .then((s) => {
        state.answered++;
        log("settings", JSON.stringify(s));
        if (!s) return;
        try {
          setZoom(s.zoom);
        } catch (e) {
          fail("zoom", e);
        }
        if (!state.loaded) return;
        try {
          if (s.on) {
            DarkReader.enable(s.theme);
            state.on = true;
          } else if (state.on) {
            DarkReader.disable();
            state.on = false;
          }
        } catch (e) {
          fail(s.on ? "enable" : "disable", e);
          return;
        }
        // Let Dark Reader add its styles, then say how it went.
        setTimeout(report, 1500);
      })
      .catch((e) => fail("get", e));
  }
  try {
    apply();
  } catch (e) {
    fail("apply", e);
  }
  rt.addListener((m) => {
    if (m && m.type === "apply") apply();
    if (m && m.type === "report") report();
  });
})();
