// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Reader view, top frame only, after Readability.js and
// Readability-readerable.js (Mozilla, Apache-2.0: the code behind Firefox's
// reader view). Everything runs on the phone.
//
// When a page looks like an article, this opens a port to the app
// ("bacchus_reader"; it arrives at the tab's own session) and says so:
//   -> {type: "readerable", url, readerable: true}
// The app then sends:
//   <- {type: "show", style}   show the article in place of the page
//   <- {type: "style", style}  font, size, width, theme changed
//   <- {type: "hide"}          back to the page
//   <- {type: "state?"}
// and hears back {type: "state", on, url, title, byline, site, words, error}.
// style: {font: "sans"|"serif", size: px, width: "narrow"|"medium"|"wide",
//         theme: "light"|"sepia"|"dark"}.
//
// The article is shown in a closed shadow root on top of the page, whose
// body is hidden meanwhile; the page itself stays loaded underneath, so
// leaving reader view is instant and the page keeps its state. Only the
// page's own text and images are shown, without its scripts, forms or
// frames.
"use strict";
(() => {
  if (window !== window.top) return;
  if (location.protocol !== "https:" && location.protocol !== "http:") return;
  if (location.hostname === "challenges.cloudflare.com") return;
  const say = (m) => console.log("[bacchus-reader] " + m);
  if (typeof Readability === "undefined" || typeof isProbablyReaderable === "undefined") {
    say("Readability missing on " + location.href);
    return;
  }
  say("running on " + location.href + " state " + document.readyState);

  let port = null;
  let host = null; // the shadow host while reader view is on
  let root = null;
  let hideStyle = null;
  let article = null;
  let style = { font: "sans", size: 18, width: "medium", theme: "light" };
  let checkedUrl = "";
  let error = "";

  const post = (m) => {
    try {
      if (port) port.postMessage(m);
    } catch (e) {}
  };

  function state() {
    return {
      type: "state",
      on: !!host,
      url: location.href,
      title: (article && article.title) || "",
      byline: (article && article.byline) || "",
      site: (article && article.siteName) || "",
      words: (article && article.words) || 0,
      error,
    };
  }

  function connect() {
    if (port) return true;
    try {
      port = browser.runtime.connectNative("bacchus_reader");
    } catch (e) {
      port = null;
      say("connect failed: " + ((e && e.message) || e));
      return false;
    }
    port.onMessage.addListener((m) => {
      if (!m) return;
      if (m.style) style = Object.assign({}, style, m.style);
      say("asked " + m.type);
      if (m.type === "show") {
        try {
          show();
        } catch (e) {
          error = "show: " + ((e && e.message) || String(e));
          say(error);
          post(state());
        }
      }
      else if (m.type === "style") applyStyle();
      else if (m.type === "hide") hide();
      else if (m.type === "state?") post(state());
    });
    port.onDisconnect.addListener(() => {
      say("port closed");
      port = null;
      checkedUrl = "";
    });
    return true;
  }

  // Readerable check: on load, and again once for pages that fill in late.
  function check() {
    if (host || checkedUrl === location.href) return;
    let ok = false;
    try {
      ok = isProbablyReaderable(document, { minContentLength: 140, minScore: 20 });
    } catch (e) {
      say("readerable check failed: " + ((e && e.message) || e));
      ok = false;
    }
    let text = 0;
    try {
      text = (document.body && document.body.textContent.trim().length) || 0;
    } catch (e) {}
    say(
      "readerable " + ok + " on " + location.href + " state " + document.readyState +
        " p " + document.querySelectorAll("p").length + " text " + text,
    );
    if (!ok) return;
    checkedUrl = location.href;
    if (connect()) post({ type: "readerable", url: location.href, readerable: true });
  }
  // Checked as soon as the page has its text, again at load, and once more
  // for pages that fill in late; a page found readerable is not checked again.
  const later = () => {
    check();
    setTimeout(check, 2500);
  };
  check();
  if (document.readyState === "complete") setTimeout(check, 2500);
  else window.addEventListener("load", later, { once: true });

  // ---- making the article safe to show ----

  const DROP = new Set([
    "SCRIPT", "NOSCRIPT", "STYLE", "LINK", "META", "IFRAME", "FRAME", "FRAMESET", "OBJECT",
    "EMBED", "APPLET", "FORM", "INPUT", "BUTTON", "SELECT", "TEXTAREA", "TEMPLATE", "SLOT",
    "DIALOG", "PORTAL", "BASE", "SVG", "MATH", "CANVAS",
  ]);
  const KEEP_ATTRS = new Set([
    "href", "src", "srcset", "sizes", "alt", "title", "width", "height", "colspan", "rowspan",
    "lang", "dir", "start", "reversed", "datetime", "cite", "controls", "poster", "loading",
  ]);
  const SAFE_URL = /^(https?:|#|mailto:)/i;

  function clean(node) {
    for (const child of Array.from(node.children)) {
      const tag = child.tagName.toUpperCase();
      if (DROP.has(tag)) {
        child.remove();
        continue;
      }
      for (const a of Array.from(child.attributes)) {
        const name = a.name.toLowerCase();
        if (!KEEP_ATTRS.has(name)) {
          child.removeAttribute(a.name);
          continue;
        }
        if (name === "href" || name === "src" || name === "poster" || name === "cite") {
          let abs = "";
          try {
            abs = new URL(a.value, location.href).href;
          } catch (e) {}
          if (!SAFE_URL.test(a.value) && !SAFE_URL.test(abs)) child.removeAttribute(a.name);
          else if (abs) child.setAttribute(a.name, abs);
        }
        if (name === "srcset" && /javascript:|data:text/i.test(a.value)) child.removeAttribute(a.name);
      }
      if (tag === "A") {
        child.setAttribute("rel", "noopener noreferrer");
      }
      if (tag === "IMG") child.setAttribute("loading", "lazy");
      if (tag === "VIDEO" || tag === "AUDIO") {
        child.setAttribute("controls", "");
        child.removeAttribute("autoplay");
      }
      clean(child);
    }
  }

  function wordCount(text) {
    const t = (text || "").trim();
    return t ? t.split(/\s+/).length : 0;
  }

  function parse() {
    const doc = document.cloneNode(true);
    // Collapsed sections (Wikipedia's mobile pages) are hidden="until-found":
    // part of the text, shown by find in page, but Readability skips hidden
    // nodes.
    for (const el of Array.from(doc.querySelectorAll('[hidden="until-found"]'))) el.removeAttribute("hidden");
    const r = new Readability(doc, { serializer: (el) => el, charThreshold: 300 });
    const a = r.parse();
    if (!a || !a.content) return null;
    clean(a.content);
    a.words = wordCount(a.textContent);
    return a;
  }

  // ---- showing it ----

  const THEMES = {
    light: { bg: "#ffffff", fg: "#1b1b1f", muted: "#5f6368", link: "#0b57d0", rule: "#dadce0" },
    sepia: { bg: "#f4ecd8", fg: "#5b4636", muted: "#7d6650", link: "#8a4b0f", rule: "#d9c9a8" },
    dark: { bg: "#1c1b22", fg: "#e8e6e3", muted: "#a8a5a0", link: "#8ab4f8", rule: "#3c3b44" },
  };
  const WIDTHS = { narrow: "30em", medium: "38em", wide: "50em" };

  function css() {
    const t = THEMES[style.theme] || THEMES.light;
    const size = Math.min(32, Math.max(12, Number(style.size) || 18));
    const font =
      style.font === "serif"
        ? 'Georgia, "Noto Serif", "Droid Serif", serif'
        : 'system-ui, Roboto, "Noto Sans", sans-serif';
    return `
:host { all: initial; display: block !important; position: absolute !important; top: 0; left: 0;
  width: 100% !important; min-height: 100vh !important; z-index: 2147483647 !important;
  background: ${t.bg} !important; color-scheme: ${style.theme === "dark" ? "dark" : "light"}; }
.page { box-sizing: border-box; margin: 0 auto; max-width: ${WIDTHS[style.width] || WIDTHS.medium};
  padding: 24px 18px 64px; font-family: ${font}; font-size: ${size}px; line-height: 1.65;
  color: ${t.fg}; background: ${t.bg}; overflow-wrap: break-word; }
.site { font-family: system-ui, sans-serif; font-size: 0.8em; color: ${t.muted}; margin: 0 0 0.4em; }
h1.title { font-size: 1.6em; line-height: 1.25; margin: 0 0 0.4em; }
.meta { font-family: system-ui, sans-serif; font-size: 0.8em; color: ${t.muted};
  margin: 0 0 1.4em; padding-bottom: 1em; border-bottom: 1px solid ${t.rule}; }
a { color: ${t.link}; }
img, video, picture, figure { max-width: 100%; height: auto; }
figure { margin: 1.2em 0; }
figcaption { font-size: 0.85em; color: ${t.muted}; }
h1, h2, h3, h4, h5, h6 { line-height: 1.3; }
blockquote { margin: 1em 0; padding: 0 0 0 1em; border-left: 3px solid ${t.rule}; color: ${t.muted}; }
pre, code { font-family: ui-monospace, "Roboto Mono", monospace; font-size: 0.9em; }
pre { overflow-x: auto; padding: 0.8em; border: 1px solid ${t.rule}; }
table { border-collapse: collapse; max-width: 100%; display: block; overflow-x: auto; }
td, th { border: 1px solid ${t.rule}; padding: 0.3em 0.5em; }
hr { border: 0; border-top: 1px solid ${t.rule}; }
`;
  }

  function applyStyle() {
    if (!root) return;
    const s = root.querySelector("style");
    if (s) s.textContent = css();
  }

  function show() {
    error = "";
    if (host) {
      applyStyle();
      post(state());
      return;
    }
    let a = null;
    try {
      a = parse();
    } catch (e) {
      error = "parse: " + ((e && e.message) || String(e));
    }
    if (!a) {
      if (!error) error = "no article found";
      post(state());
      return;
    }
    article = a;
    host = document.createElement("bacchus-reader");
    root = host.attachShadow({ mode: "closed" });
    const s = document.createElement("style");
    s.textContent = css();
    root.appendChild(s);
    const page = document.createElement("article");
    page.className = "page";
    if (a.lang) page.setAttribute("lang", a.lang);
    if (a.dir) page.setAttribute("dir", a.dir);
    let siteName = a.siteName || "";
    if (!siteName) siteName = location.hostname.replace(/^www\./, "");
    const site = document.createElement("p");
    site.className = "site";
    site.textContent = siteName;
    page.appendChild(site);
    const h = document.createElement("h1");
    h.className = "title";
    h.textContent = a.title || document.title || "";
    page.appendChild(h);
    const meta = document.createElement("p");
    meta.className = "meta";
    const minutes = Math.max(1, Math.round(a.words / 230));
    meta.textContent = [a.byline || "", minutes + " min read"].filter(Boolean).join(" · ");
    page.appendChild(meta);
    page.appendChild(document.importNode(a.content, true));
    root.appendChild(page);
    // The page's own body is hidden (not removed) while the article shows.
    hideStyle = document.createElement("style");
    hideStyle.textContent = "html > body { display: none !important; } html { overflow: auto !important; }";
    (document.head || document.documentElement).appendChild(hideStyle);
    document.documentElement.appendChild(host);
    window.scrollTo(0, 0);
    post(state());
  }

  function hide() {
    if (host) host.remove();
    if (hideStyle) hideStyle.remove();
    host = null;
    root = null;
    hideStyle = null;
    post(state());
  }

  // In-page navigations (single-page sites) leave reader view and look again.
  let lastUrl = location.href;
  setInterval(() => {
    if (location.href === lastUrl) return;
    lastUrl = location.href;
    if (host) hide();
    article = null;
    later();
  }, 1000);
})();
