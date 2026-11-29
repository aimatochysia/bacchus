// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Tab volume for the audio mixer. Runs first in every frame, before Dark
// Reader patches anything.
//
// Once a <video> or <audio> in this frame plays, the frame opens a port to
// the app ("bacchus"). It arrives at the tab's own session, so the app knows
// which tab it is and sends {type: "volume", volume: 0..1} for that tab.
// Each element plays at the page's own volume times the mixer's: when the
// page changes its volume, the mixer's share is applied again on top.
//
// Nothing is patched in the page itself (that could be noticed by the page),
// so media that never joins the document, or Web Audio, only follows mute,
// which the app does through Gecko.
"use strict";
(() => {
  if (location.hostname === "challenges.cloudflare.com") return;
  const isTop = window === window.top;
  let port = null;
  let mixer = 1;
  const elements = new Set();
  const pageVolume = new WeakMap(); // element -> volume the page asked for
  const setByUs = new WeakMap(); // element -> volume we last set

  const isMedia = (el) => el instanceof HTMLMediaElement;

  function apply(el) {
    if (!pageVolume.has(el)) pageVolume.set(el, el.volume);
    const want = Math.min(1, Math.max(0, pageVolume.get(el) * mixer));
    if (Math.abs(el.volume - want) < 0.0005) return;
    setByUs.set(el, want);
    try {
      el.volume = want;
    } catch (e) {}
  }

  function report() {
    if (!port) return;
    const list = Array.from(elements).filter((el) => el.isConnected);
    try {
      port.postMessage({
        type: "media",
        top: isTop,
        count: list.length,
        playing: list.filter((el) => !el.paused).length,
        mixer,
        volumes: list.slice(0, 4).map((el) => Math.round(el.volume * 1000) / 1000),
      });
    } catch (e) {}
  }

  function connect() {
    if (port) return;
    try {
      port = browser.runtime.connectNative("bacchus");
    } catch (e) {
      port = null;
      return;
    }
    port.onMessage.addListener((m) => {
      if (m && m.type === "report?") return report();
      if (!m || m.type !== "volume") return;
      const v = Number(m.volume);
      mixer = Number.isFinite(v) ? Math.min(1, Math.max(0, v)) : 1;
      for (const el of elements) apply(el);
      report();
    });
    port.onDisconnect.addListener(() => {
      port = null;
    });
  }

  function track(el) {
    if (!elements.has(el)) {
      elements.add(el);
      pageVolume.set(el, el.volume);
    }
    apply(el);
    connect();
  }

  // Media events don't bubble, but they pass the document while capturing.
  document.addEventListener(
    "play",
    (e) => {
      if (isMedia(e.target)) track(e.target);
    },
    true,
  );
  document.addEventListener(
    "volumechange",
    (e) => {
      const el = e.target;
      if (!isMedia(el) || !elements.has(el)) return;
      const ours = setByUs.get(el);
      if (ours !== undefined && Math.abs(el.volume - ours) < 0.0005) return;
      // The page (or the user, in the page's own player) changed it.
      setByUs.delete(el);
      pageVolume.set(el, el.volume);
      apply(el);
    },
    true,
  );

  // Dev builds: a quiet test tone for the emulator check, on example.com
  // only and only when the app turned the test on. It starts muted (silent
  // autoplay is allowed), so the mixer can be checked without a tap; a tap
  // turns the sound on, as audible autoplay is refused.
  if (isTop && location.hostname === "example.com" && /[?&]bacchus_media=1\b/.test(location.search)) {
    Promise.resolve(browser.runtime.sendMessage({ type: "get", url: location.href, top: location.href }))
      .then((s) => {
        if (!s || !s.mediaTest) return;
        const add = () => {
          const a = document.createElement("audio");
          a.id = "bacchus-media-test";
          a.loop = true;
          a.muted = true;
          a.src = testTone();
          document.body.appendChild(a);
          a.play().then(
            () => console.log("[bacchus-dark] media test playing (muted)"),
            (e) => console.log("[bacchus-dark] media test play failed (muted): " + e),
          );
          const sound = (how) => () => {
            a.muted = false;
            a.play().then(
              () => console.log("[bacchus-dark] media test playing with sound (" + how + ")"),
              (e) => console.log("[bacchus-dark] media test play failed (" + how + "): " + e),
            );
          };
          document.addEventListener("click", sound("click"), { once: true });
          document.addEventListener("touchend", sound("touchend"), { once: true });
          console.log("[bacchus-dark] media test ready");
        };
        if (document.body) add();
        else document.addEventListener("DOMContentLoaded", add, { once: true });
      })
      .catch(() => {});
  }

  // 5 s of a soft 440 Hz tone as a WAV data: address (8 kHz, 8-bit mono).
  function testTone() {
    const rate = 8000;
    const n = rate * 5;
    const bytes = new Uint8Array(44 + n);
    const dv = new DataView(bytes.buffer);
    const text = (o, s) => {
      for (let i = 0; i < s.length; i++) bytes[o + i] = s.charCodeAt(i);
    };
    text(0, "RIFF");
    dv.setUint32(4, 36 + n, true);
    text(8, "WAVEfmt ");
    dv.setUint32(16, 16, true);
    dv.setUint16(20, 1, true);
    dv.setUint16(22, 1, true);
    dv.setUint32(24, rate, true);
    dv.setUint32(28, rate, true);
    dv.setUint16(32, 1, true);
    dv.setUint16(34, 8, true);
    text(36, "data");
    dv.setUint32(40, n, true);
    for (let i = 0; i < n; i++) bytes[44 + i] = 128 + Math.round(20 * Math.sin((2 * Math.PI * 440 * i) / rate));
    let bin = "";
    for (let i = 0; i < bytes.length; i += 8192) bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192));
    return "data:audio/wav;base64," + btoa(bin);
  }
})();
