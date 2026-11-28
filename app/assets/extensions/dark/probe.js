// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// First content script: tells content.js (and the self-test) that this
// extension's content scripts run at all, even if Dark Reader fails to load.
"use strict";
window.__bacchusDarkProbe = true;
if (window === window.top) console.log("[bacchus-dark] content scripts running on " + location.href);
