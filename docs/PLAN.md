# Bacchus: plan

Bacchus is a privacy-first Android browser built on Mozilla's GeckoView engine.
It aims to feel like a cross between DuckDuckGo (simple, one-tap "burn everything")
and Brave (built-in shields that block ads, trackers and popups), with a local,
encrypted, exportable password vault and **no data collection of any kind**.

This document is the plan only. No code has been written yet.

---

## 1. Goals and non-goals

### Goals

1. **Zero data collection.** No telemetry, no crash reporting service, no analytics SDKs,
   no accounts, no backend. The only network traffic Bacchus itself starts is fetching
   filter-list updates, and that can be turned off.
2. **Built-in shields** (on by default, toggleable per site):
   - Ad and tracker blocking using EasyList/EasyPrivacy-style filter lists.
   - A **strict popup blocker** with a small, non-blocking notification and per-site memory.
   - Gecko's own Enhanced Tracking Protection (strict), Total Cookie Protection,
     HTTPS-Only mode, Global Privacy Control, fingerprinting protection.
   - **Cookie consent banner blocking** (auto-reject, then hide what is left).
   - **Tracking pixels and link tracking**: blocks spy pixels (including the email-style
     ones in webmail) and strips tracking parameters from links.
3. **Built-in dark mode** (Dark Reader engine), toggleable globally and per site.
4. **Encrypted local password vault**: saves and fills logins inside the browser,
   encrypted with a master password, exportable and importable.
5. **"Delete everything" (burn) button**: one tap wipes all browsing data and tabs.
6. **Normal and private tabs**, side by side.
7. **Private search by default**: Startpage, with history and bookmarks encrypted on the
   device.

### Non-goals (for v1)

- Sync of any kind (no server means no sync; export/import covers moving devices).
- iOS or desktop. **Bacchus is Android only** (decided). GeckoView only exists for
  Android, and good privacy browsers already exist on other platforms.
- Google Safe Browsing (decided: never on; see section 3.7 for the local alternative).
- Acting as a system-wide Android Autofill provider for other apps (possible later).
- Installing your own add-ons (decided: never; everything is built in).

---

## 2. Architecture

```
┌─────────────────────────────────────────────────────────────┐
│ Flutter UI shell (Dart)                                     │
│  tabs · URL bar · menus · settings · vault UI · popup toast │
└──────────────┬───────────────────────────────┬──────────────┘
               │ platform channels / Pigeon    │ flutter_rust_bridge
┌──────────────▼──────────────┐   ┌────────────▼──────────────┐
│ Android host (Kotlin)       │   │ Rust core (bacchus-core)  │
│  GeckoRuntime + sessions    │◄─►│  vault (Argon2id +        │
│  delegates: navigation,     │JNI│   XChaCha20-Poly1305)     │
│  prompt, autocomplete,      │   │  adblock engine           │
│  content, progress          │   │   (Brave adblock-rust)    │
│  built-in WebExtensions     │   │  site-settings store      │
│  GeckoView platform view    │   │  filter-list updater      │
└──────────────┬──────────────┘   └───────────────────────────┘
               │
┌──────────────▼──────────────┐
│ Built-in WebExtensions (JS) │
│  bacchus-shields: network   │
│   + cosmetic blocking       │
│  bacchus-dark: Dark Reader  │
└─────────────────────────────┘
```

### 2.1 Engine: GeckoView (Kotlin)

- Dependency: `org.mozilla.geckoview:geckoview` (release channel) from Mozilla's Maven.
  We use it as a library; we do **not** fork mozilla-central. This keeps builds fast and
  lets us pick up Gecko security updates by bumping a version. "Firefox fork" in the
  pitch therefore means "Firefox engine", the same approach as Fenix, Focus and Mull's
  upstream.
- One `GeckoRuntime` per process. Each tab is a `GeckoSession`; private tabs use
  `GeckoSessionSettings.Builder().usePrivateMode(true)`.
- Delegates we implement:
  - `NavigationDelegate`: URL changes, `onNewSession` (popup blocker), `onLoadRequest`.
  - `PromptDelegate`: `onPopupPrompt` (popup blocker), alerts, file pickers, auth.
  - `Autocomplete.StorageDelegate`: `onLoginFetch` / `onLoginSave` / `onLoginUsed`
    are the hooks the vault plugs into (this is how Fenix saves passwords).
  - `ContentBlocking.Delegate`: counts blocked trackers for the shields badge.
  - `ProgressDelegate`, `ContentDelegate`, `MediaSessionDelegate` as usual.
- Runtime settings at startup (hardened defaults):
  - `contentBlocking`: ETP **strict**, cookie behavior "reject trackers and partition
    foreign" (Total Cookie Protection), anti-tracking categories all on.
  - `allowInsecureConnections = HTTPS_ONLY` (with a per-site "continue to HTTP" escape).
  - `globalPrivacyControlEnabled = true`.
  - `fingerprintingProtection = true` (and evaluate `privacy.resistFingerprinting`,
    which breaks some sites; see Q5).
  - `preferredColorScheme` follows the app theme (sites with native dark mode use it
    before Dark Reader is needed).
  - Telemetry and remote features off: no `telemetryDelegate`, crash handler not
    registered, and prefs such as `toolkit.telemetry.*`, `datareporting.*`,
    `network.captive-portal-service.enabled`, `network.connectivity-service.enabled`,
    `browser.safebrowsing.*` (always off, see section 3.7), `dom.push.enabled` set via a bundled
    `geckoview-config.yaml` / user prefs.

### 2.2 UI: Flutter shell

- Flutter renders all browser chrome. The web content is a GeckoView embedded as an
  Android **platform view**.
- Communication with Kotlin via typed platform channels (Pigeon-generated, so Dart and
  Kotlin share one schema).
- **Main technical risk.** GeckoView renders into its own Surface. Embedding it in
  Flutter via Hybrid Composition or Texture Layer composition can cost scroll
  performance, keyboard/IME correctness and dynamic toolbar behavior. Milestone 0 is a
  spike to measure this. If it is not good enough, the fallback is native Kotlin UI
  (Jetpack Compose) for the browser screen, keeping Flutter only for settings and the
  vault, or dropping Flutter entirely. See Q2.

### 2.3 Rust core (`bacchus-core`) via flutter_rust_bridge

Rust owns everything security- or performance-sensitive and platform-independent:

- `vault`: password storage and crypto (section 3.4).
- `shields`: adblock engine wrapper around Brave's `adblock` crate (section 3.1).
- `sitesettings`: per-origin permissions (popup decisions, shields off, dark mode off,
  HTTP allowed), stored in a small SQLite (or `redb`) file.
- `lists`: filter-list download, ETag/If-Modified-Since caching, parsing and
  serialized engine caching.

Dart calls Rust through flutter_rust_bridge. Kotlin needs the same Rust code for the
hot path (blocking decisions, login fetch), so the core is built as one `.so` with both
FRB bindings and a thin JNI surface, sharing state in the same process.

### 2.4 Built-in WebExtensions

GeckoView supports bundled extensions via
`runtime.webExtensionController.ensureBuiltIn("resource://android/assets/<ext>/", id)`.
They can message the app through `WebExtension.MessageDelegate` (native messaging), so
Kotlin and JS can talk without exposing anything to web pages.

- `bacchus-shields`: `webRequest.onBeforeRequest` blocking listener + cosmetic
  filtering content script (hiding ad elements, scriptlets).
- `bacchus-dark`: Dark Reader engine as a content script, settings pushed from the app.

---

## 3. Feature modules

### 3.1 Ad and tracker blocking ("Shields")

Layers, cheapest first:

1. **Gecko ETP strict** (built in, free): blocks known trackers, cryptominers and
   fingerprinters using Mozilla's lists.
2. **adblock-rust** with EasyList + EasyPrivacy + uBlock filters (+ regional lists
   opt-in) for network blocking and cosmetic filtering. This is the same engine Brave
   uses, so filter compatibility is high.

Where the adblock engine runs is decided in M0 (Q3):

- **Option A (preferred to try first): adblock-rust compiled to WASM inside the
  `bacchus-shields` extension.** Blocking decisions stay inside Gecko's extension
  process, no IPC per request. List updates are fetched by the app and passed in.
- **Option B: engine in native Rust**, `onBeforeRequest` returns a Promise answered via
  native messaging. Simpler to share with the app but adds latency per request.

Per-site toggle: "Shields down for this site" stored in `sitesettings` and checked
first. The toolbar shows a shield icon with a blocked-count badge; tapping it opens a
DuckDuckGo-style privacy panel (what was blocked, toggles for this site).

### 3.1a Cookie consent banners

Two layers, so most banners are refused rather than just hidden:

1. **Gecko cookie banner handling** (the engine behind Firefox's "Cookie Banner
   Reduction"): set `cookieBannerHandlingMode = REJECT` (and the same for private
   tabs). For supported consent platforms it clicks "Reject all" or sets the reject
   cookie, so sites record that you said no.
2. **Cosmetic and network rules** for everything else: EasyList Cookie and the uBlock
   "Annoyances: cookie notices" list in adblock-rust hide the remaining banners and
   block consent-platform scripts.

If hiding a banner breaks a site (scroll locked, page greyed out), the shields panel has
"Show cookie banners on this site".

### 3.1b Tracking pixels, link tracking, referrers

- **Spy pixels**: 1×1 tracking images and beacons are blocked by EasyPrivacy rules and
  ETP. In webmail (Gmail, Outlook, Proton web) the same rules block known email-tracking
  pixel hosts when an email loads its images. Gmail proxies images through Google, which
  hides your IP but still tells the sender the email was opened; an optional
  **"Block remote images in webmail"** toggle covers that case. Limitation: this protects
  webmail opened in Bacchus, not separate email apps.
- **Link tracking**: Gecko query stripping (`queryParameterStrippingEnabled`) plus
  adblock-rust `$removeparam` rules remove `utm_*`, `fbclid`, `gclid`, `mc_eid` and
  similar from URLs. Known redirect wrappers (e.g. `google.com/url?q=`) are unwrapped.
- **Referrers**: cross-site referrers are trimmed to the origin
  (`network.http.referer.XOriginTrimmingPolicy = 2`).
- **DNS** (decided: always encrypted): DNS-over-HTTPS only (`network.trr.mode = 3`, no
  fallback), Quad9 by default with Mullvad DNS and custom selectable, plus Encrypted
  Client Hello. `.local`/`.lan`/`home.arpa` names are excluded so local devices work.
  Captive-portal Wi-Fi logins may need "Pause encrypted DNS" in the shields panel.
- **Third-party cookies**: blocked for trackers and partitioned for everything else
  (Total Cookie Protection), so sites can't follow you around even when cookies work.

### 3.1c Fingerprinting

- **Default: strict** (decided): `privacy.resistFingerprinting` (same base as Tor
  Browser) plus Gecko's `fingerprintingProtection`. Every Bacchus user reports the same
  timezone (UTC), screen/window size rounded to fixed steps, a generic user agent,
  standard fonts, fixed hardware values (CPU cores, memory), randomized canvas reads, and
  coarse timers.
- Known side effects, and the fix for each:
  - Times shown in UTC on sites that read the timezone from the browser (calendars,
    booking, chat timestamps).
  - Sites that pick a layout from the reported window size may show a slightly wrong
    size or the desktop/mobile variant.
  - Canvas-based sites (image editors, some captchas, maps) may show noise or fail.
  - Some bot checks (Cloudflare, banking) may ask for extra verification.
  - Fix: "Relax fingerprinting on this site" in the shields panel drops that site to the
    lighter `fingerprintingProtection` mode only. Remembered per site.
- Fingerprinting scripts on known lists are blocked outright by ETP.

Filter lists are **downloaded from their publishers at runtime** (and on first launch),
not bundled as source, which keeps licensing simple (section 6). A small snapshot may be
bundled so blocking works offline on first run, with attribution.

### 3.2 Strict popup blocker

Behavior requested: whenever a site tries to open a popup or new tab, Bacchus does not
open it and instead shows a **small notification in the top-right** that does not cover
or block the page. It offers four actions:

| Action        | Effect                                                                 | Remembered |
|---------------|------------------------------------------------------------------------|------------|
| **Trust site**| Open this one, and from now on allow all popups/new tabs from the site | Yes (site → allow) |
| **Allow once**| Open this one only                                                      | No |
| **Deny**      | Don't open this one (default if the notification times out)            | No |
| **Block**     | Don't open this one, and silently block all future ones from the site  | Yes (site → block) |

How it hooks into GeckoView:

- **Popups without a user gesture** (classic spam popups) arrive at
  `PromptDelegate.onPopupPrompt`. We answer allow/deny from the user's choice.
- **Gesture-initiated new windows** (`window.open` on click, `target="_blank"`) arrive at
  `NavigationDelegate.onNewSession(session, uri)`. Strict mode intercepts these too,
  unless the site is trusted. This catches "click anywhere opens an ad tab" tricks.
- Plain same-tab navigations are never intercepted.

Notification UI:

- A compact chip anchored top-right under the toolbar: favicon, "example.com wants to
  open a popup", the target host, and the four actions (Trust / Allow once / Deny /
  Block, with Deny/Block shown as icons if space is tight).
- Non-modal: the page stays fully interactive underneath; the chip only occupies its own
  small area. Multiple requests from the same page collapse into one chip with a count.
- Auto-dismisses after ~8 seconds as **Deny**.
- Sites set to **Block** show nothing except a small counter in the shields panel.

Per-site memory:

- Keyed by the **opener's site** (scheme + eTLD+1 by default, so `login.example.com`
  and `www.example.com` share a decision). Exact-origin keying is an advanced option.
- Stored in `sitesettings`; listed and editable in Settings → Site permissions → Popups.
- Global default setting: Strict (ask for everything, default), Standard (only
  non-gesture popups are blocked, like Firefox), Off.

Technical caveat to resolve in M0 (Q6): `onNewSession` returns a `GeckoResult`. If we
deny immediately and later "Allow once" by opening the URL ourselves, the popup loses
its `window.opener` link, which breaks OAuth / "Sign in with X" / payment popups. The
plan is to **hold the `GeckoResult` pending** while the chip is visible and complete it
with a real new session if the user allows, so the opener link is kept. If Gecko does not
tolerate long-pending results, fall back to deny + reopen, and recommend "Trust site" for
login popups.

### 3.3 Dark mode (Dark Reader)

- Use the **`darkreader` library (MIT)**, the same engine as the Dark Reader extension,
  inside the `bacchus-dark` built-in extension's content script. We drive it with
  `DarkReader.enable(theme)` / `DarkReader.disable()` and push settings from the app via
  native messaging. This avoids shipping the full Dark Reader extension UI and gives us
  a native toggle.
- Controls:
  - Global toggle in the main menu (quick access) and in Settings.
  - Per-site override: "Dark mode on / off for this site", stored in `sitesettings`.
  - Brightness, contrast, sepia sliders (Dark Reader's theme options) in Settings.
  - Mode: "Auto (follow system)", "Always", "Off".
- If a site already supports `prefers-color-scheme: dark`, we prefer the site's own dark
  theme and skip Dark Reader on it (configurable), which is faster and looks better.
- Not applied in the vault UI or internal pages (those are Flutter and already themed).

### 3.4 Password vault

Crypto design (all in Rust, RustCrypto crates):

- **Key derivation:** master password → Argon2id (`argon2` crate). Starting parameters
  m = 64 MiB, t = 3, p = 1, tuned at setup time so unlock takes ~0.5–1 s on the device;
  parameters and a 16-byte random salt are stored in the vault header.
- **Key hierarchy:** the Argon2id output is a key-encryption key (KEK) that wraps a random
  256-bit vault key. Changing the master password only re-wraps the vault key.
- **Encryption:** XChaCha20-Poly1305 (`chacha20poly1305` crate), random 24-byte nonce per
  write, vault header authenticated as associated data.
- **Biometric unlock (optional):** the vault key is additionally wrapped by an Android
  Keystore key that requires user authentication (`BiometricPrompt`,
  `setUserAuthenticationRequired(true)`, invalidated on new enrollment). The master
  password always works as fallback.
- **Memory hygiene:** `zeroize` on keys and decrypted secrets, auto-lock after a
  configurable timeout and when the app is backgrounded, `FLAG_SECURE` on vault screens
  (no screenshots / recents thumbnail).
- **Storage:** one encrypted file in app-private storage, written atomically
  (write temp + fsync + rename). Excluded from Android cloud backup
  (`android:allowBackup="false"`, `dataExtractionRules`).

Browser integration via GeckoView `Autocomplete.StorageDelegate`:

- `onLoginFetch(domain)` → if unlocked, return matching logins; if locked, show an
  "Unlock to fill" prompt.
- `onLoginSave` / `PromptDelegate.onLoginSave` → "Save password for example.com?"
  bar with Save / Never for this site / Not now.
- Login selection prompt when several accounts match.
- Never fills in private tabs unless the user opts in. Never saves from private tabs by
  default.

Vault features: list, search, view (reveal requires re-auth), edit, delete, copy with
clipboard auto-clear (30 s), password generator, notes field.

Export / import:

- **Encrypted export** (default): a `.bacchus` file in the same format as the vault,
  protected by the master password or a separate export password. Saved through Android's
  Storage Access Framework, so the user picks the location.
- **Plain CSV export**: compatible with Firefox / Chrome / Bitwarden CSV, behind a
  re-auth and a clear warning.
- **Import**: `.bacchus` files and Firefox / Chrome / Bitwarden CSV.

### 3.5 Delete everything (burn button)

Placed on the main toolbar like DuckDuckGo's Fire button, with a short confirmation and
animation. It:

1. Closes all tabs (normal and private) and their `GeckoSession`s.
2. Calls `GeckoRuntime.storageController.clearData(ClearFlags.ALL)`: cookies, cache,
   site storage, permissions, history in Gecko, auth sessions.
3. Clears Bacchus's own history, tab state and download list, and the app's cache dirs.
4. Optionally (checkboxes, unchecked by default): site settings, bookmarks, and the
   **password vault** (requires master password to confirm).

Extras: "Burn on exit" setting, and per-site "Forget this site" in the shields panel.

### 3.6 Tabs, private mode, search

- Tab switcher with separate Normal and Private groups; private tabs are burned when the
  last one closes.
- **Isolated private tabs** (decided): each private tab gets its own cookie and storage
  jar (a separate Gecko container / `contextId` per tab), so two private tabs can't see
  each other's logins or be linked by cookies. Closing a private tab deletes its jar.

### 3.6a App lock

**On by default** (decided). Opening Bacchus requires fingerprint/face (`BiometricPrompt`)
or a PIN, set up during onboarding. Locks again after a configurable time in the
background (default: immediately). While locked, the recents screen shows a blank
thumbnail (`FLAG_SECURE`). The PIN is stored only as an Argon2id hash. Unlocking the app
does not unlock the vault unless "Unlock vault with app lock" is enabled.
- **Default search engine: Startpage** (decided). Others selectable: DuckDuckGo, Brave
  Search, Mojeek, custom.
  - Startpage needs no integration or API: it is a search URL, like any engine. We send
    the query as an **HTTP POST** (Startpage supports this), so the search terms never
    appear in the URL. That keeps them out of the Referer header sent to result sites
    and out of Gecko's session history.
  - **Keeping searches in history anyway.** Because the URL is always
    `startpage.com/sp/search`, a plain history entry wouldn't say what you searched.
    Bacchus records the query itself instead:
    - Searches typed in the Bacchus URL bar: the app already knows the text, so it saves
      a history entry "Startpage: christmas cake" with the query attached.
    - Searches typed in Startpage's own search box on the results page: the
      `bacchus-shields` extension reads the `query` field of the POST form to
      `startpage.com/sp/search` (`webRequest` `requestBody`) and passes it to the app.
    - Opening that history entry (or a bookmark of it) re-runs the search as a POST, so
      it behaves like the original page.
    - These queries are stored only in the encrypted history database (section 3.7),
      never in a URL. A setting "Save search queries in history" (on by default) turns
      this off.
  - Optional "Use search URLs (GET)" setting for people who want shareable
    `?query=` links, off by default.
  - Search suggestions are **off** by default (they send each keystroke to the engine).
  - Startpage's own settings (dark theme, family filter, etc.) are saved as a Startpage
    cookie; Bacchus keeps that one cookie through a burn only if the user chooses.
- **Bookmarks and history, encrypted locally** (see section 3.7).
- Downloads via GeckoView's download handling into the user-selected folder, with
  safety checks (section 3.8).

### 3.7 Encrypted history and bookmarks; phishing protection

**Storage.** Bacchus keeps its own history and bookmarks (GeckoView reports visits via
`HistoryDelegate`; it doesn't store them for us). They live in a small SQLite database
encrypted with **SQLCipher** (AES-256, whole-file encryption), separate from the vault:

- The database key is random and wrapped by an **Android Keystore** key, so history and
  bookmarks open without typing a password each launch but can't be read off the device
  or from a backup.
- Optional "Lock history and bookmarks with the vault": the key is wrapped by the vault
  key instead, so they need the master password or biometrics, like passwords.
- History settings: keep for N days / until burn / never record. Search queries are
  saved as described in section 3.6 (on by default, can be turned off).
- Bookmarks are **not** removed by the burn button unless that checkbox is ticked (same
  pattern as the vault, decided). History is.
- Export bookmarks as standard HTML bookmarks file; import from Firefox / Chrome HTML.

Gecko's own profile data (cookies, cache, site storage) stays in Gecko's profile
directory, protected by Android's file-based encryption, and is wiped by the burn button.

**Phishing and malware protection without Google.** Safe Browsing stays off (decided).
Instead, adblock-rust loads local blocklists such as the uBlock "Badware risks" list and
the Phishing URL Blocklist. Every check happens on the device; nothing is sent anywhere.
Matches show a full-page warning with "Go back" / "Continue anyway". This is weaker than
Safe Browsing against brand-new phishing sites, which is the tradeoff for not asking
Google about URLs.

### 3.8 Download safety (virus checks)

Constraint: nothing about your files leaves the phone unless you tap a button. Full
antivirus engines (e.g. ClamAV) are too heavy for a phone (hundreds of MB of signatures
in RAM) and add little for typical downloads, so the plan is layered local checks:

1. **Before download, check the URL locally.** The malware blocklists from section 3.7
   plus abuse.ch **URLhaus** (a public, downloadable list of URLs currently serving
   malware) are checked in adblock-rust. A match shows "This file is known malware" with
   Cancel / Download anyway.
2. **After download, check the file hash locally.** Bacchus computes the file's SHA-256
   and looks it up in a local copy of abuse.ch **MalwareBazaar**'s recent-malware hash
   list (downloadable as a dump, updated with the filter lists). This catches known
   malware samples exactly; it cannot catch new or modified ones.
3. **File-type warnings.** APKs, scripts, Office files with macros (`.docm`, `.xlsm`),
   archives containing executables, and files whose real type doesn't match the extension
   (checked by magic bytes) get a clear warning before opening. APK installs always go
   through Android's own installer prompt.
4. **Optional manual check: "Check with VirusTotal"** (decided: off by default; enable
   in Settings). A button on a finished download
   sends **only the SHA-256 hash** (not the file) to VirusTotal's API and shows how many
   of ~70 antivirus engines flagged it. This needs your own free VirusTotal API key
   (entered in Settings) and is never automatic. Uploading the file itself is not offered,
   since uploaded files become visible to VirusTotal's paying users.

Android also scans installed APKs with Play Protect if the phone has Google Play
services; Bacchus neither depends on nor disables that.

### 3.9 Built-in keyboard (Rust)

**Why.** The real risk when typing is the *system keyboard app* (Gboard, SwiftKey,
manufacturer keyboards): it is a separate app that sees every keystroke, including
passwords, and may learn from or upload them. Flutter itself is not a risk here. It is a
UI toolkit compiled into Bacchus, runs inside our own process, and sends nothing
anywhere at runtime (Flutter's analytics belong to the developer CLI, not the app, and
are disabled in CI anyway). So the goal is: **no third-party keyboard ever sees what you
type in Bacchus.**

**Design.**

- **Bacchus Keyboard** is on by default whenever no physical keyboard is connected. When
  a USB or Bluetooth keyboard is attached (`Configuration.keyboard` /
  `hardKeyboardHidden`, plus `InputManager.InputDeviceListener` for hot-plug), the
  on-screen keyboard is hidden and physical keys go straight to the page.
- **Rust owns the logic** (`core/keyboard`): layouts (QWERTY, symbols, numbers, PIN pad),
  shift/caps state, long-press accents, and **secure input buffers**.
- **Flutter only draws keys.** It renders whatever layout Rust hands it and reports
  "key N pressed". It never holds what you typed into a password field.
- **Secret fields** (master password, PIN, vault entry editing, web `<input type=password>`):
  characters go into a zeroize-on-drop buffer in Rust. Flutter only learns the length
  (to draw dots). The vault reads the buffer directly, Rust to Rust.
- **Normal web fields**: Rust turns key presses into text and the Kotlin host sends it
  to GeckoView through `GeckoSession.textInput` (key events), so the system IME is
  never shown. A `GeckoView` subclass suppresses the system soft keyboard and listens to
  `SessionTextInput.Delegate` show/hide calls to show ours instead.
- **Flutter text fields** (URL bar, settings, search) use Flutter's
  `TextInputControl` API, which exists for exactly this: a custom in-app keyboard
  replacing the system one.
- **No dictionary, prediction, learning, clipboard history or network.** Paste works
  from the system clipboard on a long-press; Bacchus clears clipboard copies from the
  vault after 30 s.
- **Escape hatch:** Settings → "Use system keyboard" for people who need swipe typing,
  voice or another language. When used, every field sets
  `IME_FLAG_NO_PERSONALIZED_LEARNING` (the "incognito keyboard" flag that Gboard and
  SwiftKey respect) and password fields still go through the Rust keyboard.
- v1 layouts: English QWERTY + symbols + number/PIN pads. More layouts later.

Spike in M0: confirm key events injected via `SessionTextInput` behave correctly in
`contenteditable` editors and on sites that listen to `input`/`keydown`.

---

## 4. Privacy guarantees (how "no data collection" is enforced)

- **No Google Play Services, Firebase, Sentry, or analytics SDKs.** A dependency check in
  CI fails the build if one appears (e.g. checking the resolved Gradle dependency tree
  and the APK for known trackers with a tool like Exodus' tracker signatures).
- Gecko telemetry and remote services off (section 2.1).
- The only outbound requests Bacchus itself makes: filter-list updates (configurable
  interval or manual only). Everything else is the user's own browsing.
- No crash uploads. Crashes can be written to a local log the user can choose to share
  manually.
- Builds aim to be reproducible and F-Droid compatible.
- A `PRIVACY.md` lists every network request the app makes, kept up to date with code.

---

## 5. Repository layout (proposed)

```
bacchus/
  app/                       Flutter app
    lib/                     Dart UI (tabs, toolbar, settings, vault, popup chip)
    android/                 Kotlin host: GeckoView integration, delegates, platform view
  core/                      Rust workspace
    bacchus-core/            FRB + JNI entry points
    vault/                   crypto + storage
    shields/                 adblock-rust wrapper (+ wasm target for Option A)
    sitesettings/
    keyboard/                built-in keyboard logic + secure input buffers
  extensions/
    bacchus-shields/         built-in WebExtension (network + cosmetic blocking)
    bacchus-dark/            built-in WebExtension (Dark Reader engine)
  docs/
    PLAN.md                  this file
    PRIVACY.md               every network request the app makes
    THIRD_PARTY_LICENSES.md
  .github/workflows/         CI: Rust tests, Flutter tests, APK build, signed releases
```

### 5.1 Builds, versions and signing

All builds run on **GitHub Actions** (the repo is public, so CI minutes are free).

- **Every push / PR** (`ci.yml`): Rust tests (`cargo test`), `flutter analyze` and
  `flutter test`, Rust cross-compiled for Android (`cargo ndk`), debug APK uploaded as
  a workflow artifact.
- **Versions** come from git tags `vMAJOR.MINOR.PATCH`. The Android `versionName` is the
  tag, and `versionCode = MAJOR*10000 + MINOR*100 + PATCH` (always increasing). Untagged
  builds are `0.0.0-dev.<run>`.
- **In-app self-test (dev builds only).** CI dev APKs have a 🧪 button in the toolbar
  that runs privacy checks inside the real engine and lists pass/fail: GPC, UTC timezone,
  normalized language, screen = window size, canvas protection, reduced timer precision,
  no WebRTC local-IP leak, beacons and web push disabled, Google Analytics / Facebook /
  DoubleClick blocked, tracking tags stripped from a followed link, http:// upgraded to
  https://. It also links to outside checks (Quad9, Cloudflare ECH trace, BrowserLeaks,
  Cover Your Tracks). Release builds don't include the button. New features add a check
  here when they land.
- **Releases** (`release.yml`): run it from the Actions tab and choose `patch`, `minor`
  or `major`. It reads the latest tag, bumps it, tags the commit, builds the release APK,
  signs it, and publishes a GitHub Release with:
  - `bacchus-<version>.apk`, signed with the Android release key (apksigner, v2+v3).
  - `SHA256SUMS` and `SHA256SUMS.minisig`, signed with minisign, so anyone can verify the
    download against `docs/minisign.pub`.
- **Keys** are created once on your computer (openssl for the Android key, minisign for
  the release signature) and stored as GitHub Actions secrets. They never enter the repo.
  See `docs/RELEASING.md`.

---

## 6. Licensing

| Component | License | What it means for us |
|---|---|---|
| GeckoView | MPL-2.0 | Used as an unmodified library: fine in an app under any license. If we ever patch Gecko files, those files' changes must be published under MPL-2.0. |
| adblock-rust (Brave) | MPL-2.0 | Same file-level copyleft; publish changes to its files. |
| Dark Reader / `darkreader` npm | MIT | Keep its copyright and license notice in the app (About → Licenses) and in `THIRD_PARTY_LICENSES.md`. |
| EasyList / EasyPrivacy | GPLv3+ or CC BY-SA 3.0+ (dual) | Download at runtime; if a snapshot is bundled, ship attribution and license text. |
| uBlock Origin filter lists | GPLv3 | Same: download at runtime; bundle only with license text. |
| Flutter, flutter_rust_bridge, RustCrypto crates | BSD-3 / MIT / Apache-2.0 | Permissive, notices only. |

**Bacchus license: MPL-2.0** (decided, see `LICENSE`), matching GeckoView and
adblock-rust. Anyone may use, modify and redistribute Bacchus; changes to Bacchus's own
files must stay open under MPL-2.0. abuse.ch data (URLhaus, MalwareBazaar) is CC0.

Branding: we must not use Firefox or Mozilla trademarks (name, logo) in the app. "Built on
Mozilla GeckoView" in About is fine.

---

## 7. Milestones

**Status (2026-11-28): M0–M5 are built.** Adblock runs as adblock-rust WebAssembly in a
built-in extension (Q3: about 136k rules, about 9 µs per request check). The browser
screen stays in Flutter with a hybrid-composition GeckoView (Q2). Still to confirm on a
real phone with the privacy self-test: scrolling, autofill, the built-in keyboard,
fingerprint unlock. F-Droid's main repository needs GeckoView built from source, so the
first store target is IzzyOnDroid (docs/RELEASING.md).

**M0 — Spikes (de-risk before building)** ✓
- Flutter + GeckoView platform view: scroll FPS, keyboard/IME, dynamic toolbar,
  fullscreen video. Decide Flutter vs native browser screen (Q2).
- adblock-rust as WASM in an extension vs native via messaging; measure page-load
  overhead on a mid-range phone (Q3).
- Popup blocker: can `onNewSession` stay pending while the chip is shown (Q6)?
- Keyboard: inject text into GeckoView from an in-app keyboard (section 3.9).
- Output: a short decision note appended to this plan.

**M1 — Minimal private browser** ✓
- Single GeckoRuntime with hardened prefs, telemetry off.
- Tabs (normal + private), URL bar, Startpage search via POST, back/forward/reload,
  downloads.
- Encrypted history and bookmarks (SQLCipher + Keystore), with saved Startpage queries.
- Download safety: URLhaus URL check, local MalwareBazaar hash check, file-type warnings.
- Settings screen skeleton, `sitesettings` store.
- CI: build APK, Rust + Flutter tests, tracker/dependency check.

**M2 — Shields** ✓
- ETP strict + HTTPS-Only + GPC wired to settings.
- adblock-rust network + cosmetic blocking, filter-list updater.
- Cookie banner auto-reject + cookie-notice lists; query stripping, referrer trimming,
  webmail remote-image toggle; fingerprinting default + strict option.
- Local phishing/malware blocklists with a warning page.
- Shields panel with blocked counts and per-site toggle.
- Strict popup blocker with the top-right chip and per-site memory.

**M3 — Password vault** ✓
- Rust vault crate with tests (KDF, encrypt/decrypt round-trip, tamper detection,
  password change, wrong password).
- Setup / unlock / biometric unlock, auto-lock.
- App lock (biometric + PIN to open Bacchus).
- Save and fill via `Autocomplete.StorageDelegate`.
- Vault UI, generator, encrypted export/import, CSV import/export.

**M4 — Dark mode and burn** ✓
- `bacchus-dark` extension with global and per-site toggles and theme sliders.
- Burn button, burn on exit, forget this site.

**M5 — Release** ✓
- Polish, onboarding (3 screens: what Bacchus blocks, set up vault, pick search engine).
- `PRIVACY.md`, `THIRD_PARTY_LICENSES.md`, About → Licenses.
- Signed release build, reproducible-build check, F-Droid metadata, GitHub Releases.
- Update strategy: track GeckoView release versions promptly (security).

---

## 8. Open questions

1. ~~**Platforms.**~~ **Decided: Android only.**
2. **Flutter vs native UI.** Keep Flutter if the M0 spike shows smooth scrolling and
   correct keyboard handling; otherwise go native Kotlin/Compose for the browser screen.
   OK to decide based on the spike?
3. **Adblock placement.** WASM-in-extension vs native Rust, decided by M0 measurements.
4. ~~**Safe Browsing.**~~ **Decided: always off**, replaced by local blocklists
   (section 3.7). Default search engine is Startpage, with queries kept in encrypted
   local history (section 3.6).
5. ~~**Fingerprinting.**~~ **Decided: strict on by default**, relax per site.
6. **Popup "Allow once" for login popups.** If holding the request pending is not
   reliable, is deny-and-reopen acceptable (with "Trust site" recommended for sign-in
   flows)?
7. ~~**Extra extensions.**~~ **Decided: built-in only.**
8. ~~**Burn scope.**~~ **Decided: the vault (and bookmarks) are only deleted when their
   checkbox is ticked.**
9. ~~**License.**~~ **Decided: MPL-2.0.**
10. ~~**VirusTotal button.**~~ **Decided: optional, off by default.**
11. ~~**Name/branding and app id.**~~ **Decided: `app.bacchus.browser`**, icon in
    `assets/icon/bacchus.png` (pixel-art grapes; scale with nearest-neighbor for
    launcher sizes).

Remaining open items are technical and get settled by the M0 spikes: Q2 (Flutter vs
native browser screen), Q3 (adblock placement), Q6 (popup opener handling).
