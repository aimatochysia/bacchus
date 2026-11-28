// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// First content script: tells content.js (and the self-test) that this
// extension's content scripts run at all, even if Dark Reader fails to load.
//
// It also keeps the real messaging functions: Dark Reader's API build
// replaces chrome.runtime.sendMessage (which in Firefox is the same object as
// browser.runtime) with one that returns nothing, and wraps onMessage. That
// broke every message between content.js and the background page, so dark
// mode never got its settings.
"use strict";
window.__bacchusDarkProbe = true;
window.__bacchusRuntime = {
  sendMessage: browser.runtime.sendMessage.bind(browser.runtime),
  addListener: browser.runtime.onMessage.addListener.bind(browser.runtime.onMessage),
};
if (window === window.top) console.log("[bacchus-dark] content scripts running on " + location.href);
