// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Hides ad and cookie-banner elements (cosmetic filters), runs the page's
// uBO scriptlets, and relays the tab's blocked count to the app.
"use strict";
(() => {
  // Bot checks (Cloudflare's challenge frame) fail when their page is changed.
  if (location.hostname === "challenges.cloudflare.com") return;
  const isTop = window === window.top;
  let style = null;
  let exceptions = [];
  const seenClasses = new Set();
  const seenIds = new Set();

  function addSelectors(selectors) {
    if (!selectors || !selectors.length) return;
    if (!style) {
      style = document.createElement("style");
      style.setAttribute("data-bacchus", "");
      (document.head || document.documentElement).appendChild(style);
    }
    // Chunked so one bad selector only drops its own chunk.
    for (let i = 0; i < selectors.length; i += 200) {
      const chunk = selectors.slice(i, i + 200).join(",\n");
      try {
        style.sheet.insertRule(chunk + "{display:none!important}", style.sheet.cssRules.length);
      } catch (e) {
        for (const s of selectors.slice(i, i + 200)) {
          try {
            style.sheet.insertRule(s + "{display:none!important}", style.sheet.cssRules.length);
          } catch (e2) {}
        }
      }
    }
  }

  let pending = null;
  function collect(nodes) {
    const classes = [];
    const ids = [];
    for (const el of nodes) {
      if (el.nodeType !== 1) continue;
      const list = [el, ...el.querySelectorAll("[id],[class]")];
      for (const n of list) {
        if (n.id && !seenIds.has(n.id)) {
          seenIds.add(n.id);
          ids.push(n.id);
        }
        if (n.classList) {
          for (const c of n.classList) {
            if (!seenClasses.has(c)) {
              seenClasses.add(c);
              classes.push(c);
            }
          }
        }
      }
    }
    if (!classes.length && !ids.length) return;
    if (!pending) pending = { classes: [], ids: [] };
    pending.classes.push(...classes);
    pending.ids.push(...ids);
    setTimeout(flush, 50);
  }
  function flush() {
    if (!pending) return;
    const p = pending;
    pending = null;
    browser.runtime
      .sendMessage({ type: "hidden", classes: p.classes, ids: p.ids, exceptions })
      .then(addSelectors)
      .catch(() => {});
  }

  // Same as injectorSource in background.js: runs the page's scriptlets in
  // the page itself, unless the content script registered for this host
  // already did at document_start.
  function injectScriptlets(code) {
    if (!code || window.__bacchusScriptlets) return;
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
    browser.runtime.sendMessage({ type: "injected", ok, early: false }).catch(() => {});
  }

  browser.runtime
    .sendMessage({ type: "cosmetic", url: location.href })
    .then((r) => {
      if (!r || r.off) return;
      injectScriptlets(r.injected_script);
      exceptions = r.exceptions || [];
      addSelectors(r.hide_selectors || []);
      if (r.generichide) return;
      const start = () => {
        collect([document.documentElement]);
        new MutationObserver((muts) => {
          const added = [];
          for (const m of muts) {
            if (m.type === "attributes") added.push(m.target);
            for (const n of m.addedNodes) added.push(n);
          }
          collect(added);
        }).observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ["class", "id"] });
      };
      if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start, { once: true });
      else start();
    })
    .catch(() => {});

  if (isTop) {
    browser.runtime.onMessage.addListener((m) => {
      if (m && m.type === "blocked") {
        browser.runtime.sendNativeMessage("bacchus", { type: "blocked", count: m.count, url: m.url }).catch(() => {});
      }
    });
  }
})();
