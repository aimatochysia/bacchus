// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

"use strict";
(() => {
  if (typeof DarkReader === "undefined") return;
  // Dark Reader fetches cross-origin stylesheets to invert them.
  DarkReader.setFetchMethod((url) => fetch(url, { credentials: "omit", referrerPolicy: "no-referrer" }));
  let on = false;
  function apply() {
    let top = location.href;
    try {
      top = window.top.location.href;
    } catch (e) {}
    browser.runtime
      .sendMessage({ type: "get", url: location.href, top })
      .then((s) => {
        if (!s) return;
        if (s.on) {
          DarkReader.enable(s.theme);
          on = true;
        } else if (on) {
          DarkReader.disable();
          on = false;
        }
      })
      .catch(() => {});
  }
  apply();
  browser.runtime.onMessage.addListener((m) => {
    if (m && m.type === "apply") apply();
  });
})();
