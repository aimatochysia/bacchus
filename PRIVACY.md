# Bacchus privacy policy

**Short version: Bacchus collects nothing.** There are no accounts, no analytics, no
telemetry, no crash reports and no ads. The developers have no server that receives
anything from the app.

## What stays on your phone

| Data | Where | Protection |
|---|---|---|
| History, saved searches, bookmarks, site settings, app settings | App storage | Encrypted (XChaCha20-Poly1305) with a key held in the Android Keystore |
| New tab page: pinned tiles, removed sites and today's blocked-tracker count (a number only) | App storage, in the same encrypted store | Removed sites are forgotten with your history. Pinned tiles go when bookmarks are deleted. |
| Open tabs and recently closed tabs (normal tabs only, with their back/forward history) | App storage, in the same encrypted store | Saved so they come back after a restart. Private tabs are never saved. "Restore tabs" and "Keep recently closed tabs" can be turned off in Settings → Tabs; with "Burn when leaving Bacchus" on, no tabs are saved at all. |
| Passwords | Vault file in app storage | Encrypted with your master password (Argon2id + XChaCha20-Poly1305). Fingerprint unlock keeps a copy of the vault key wrapped by a Keystore key that needs your fingerprint. |
| App lock PIN | App storage | Only a salted Argon2id hash |
| Cookies, site storage, cache | Browser engine storage | Cookies are isolated per site. Private tabs keep nothing after they close. The disk cache is off. |
| Downloads | Your Downloads folder, once you save them | Checked on the phone before saving |
| Zoom levels and desktop-site choices, per main domain (normal tabs only) | App storage, in the same encrypted store | Private tabs use them but never save their own; theirs are forgotten when the last private tab closes. Burn and "Forget this site" clear them. |
| New tab page pictures you pick | App storage (not encrypted) | Bacchus gets only the picture you choose in Android's photo picker, and keeps a smaller copy. Burn leaves it; "Remove picture" in Settings → Appearance deletes it. |
| Tab card previews (small pictures of open tabs) | Memory only | Never written to storage, private tabs included; gone when the tab closes, on Burn and when Bacchus closes. |
| Pages saved as PDF | Where you choose to save them | Made on the phone. The temporary copy in app storage is deleted as soon as it is saved or the save is cancelled. |

Android's app backup is turned off, so none of this is copied to Google's cloud. "Burn"
deletes all of it except the vault and bookmarks, which are deleted only when you tick them.
With "Burn when leaving Bacchus" on (Settings → Tabs, off by default), swiping Bacchus away
from recent apps deletes cookies, site data and cache straight away, and the rest of the
burn runs when Bacchus next opens, before any page loads.
Uninstalling the app deletes everything.

Address-bar suggestions and inline completion come from your own history and bookmarks,
ranked on the phone. Nothing you type is sent to a search engine until you press Enter.

Translation runs on the phone with Firefox's translator. Downloaded languages stay in app storage
until you delete them in Settings → Translation; your "always" and "never" choices are kept with
the browser engine's site settings. A private tab never saves "Never translate this site".

Reader view is made on the phone from the page that is already loaded (Mozilla's Readability).
Nothing is sent anywhere; the article's own images load from the site as they would on the page.

The sound notification shows what plays and the site's name. For a private tab it says only
"Private tab", and the locked screen only ever says "Playing in Bacchus". The audio mixer's
volume settings live in memory only and are gone when the tab closes.

While a private tab is in front, Android is told to keep Bacchus out of screenshots and to blank
its picture in recent apps; the lock screen and the password vault do the same.

Tracking protection lets human checks through even though they are on tracker lists:
Cloudflare's (challenges.cloudflare.com), Google reCAPTCHA (only its /recaptcha/ addresses on
google.com and gstatic.com, and recaptcha.net) and hCaptcha. Sites put these in front of forms
and pages, and Firefox lets them through the same way. On a site where you relax fingerprinting protection, that check is relaxed too.

The engine's strict tracking protection runs without Disconnect's "Content" list, as in Firefox's
strict mode. That list includes public CDNs like cdnjs and jsDelivr, which many sites load icon
fonts and scripts from, so blocking them broke those sites. Trackers served from such CDNs are
still blocked by Shields (EasyPrivacy and the uBlock lists).

Copying a link or a page address (long-press menu, or the menu's "Copy clean address") takes out the same tracking tags that Bacchus removes before loading a page, like `utm_*`, `fbclid` and `gclid`, so a shared link doesn't carry them on.

## Connections Bacchus makes on its own

Apart from the sites you open, Bacchus only connects to:

| Connection | When | What is sent |
|---|---|---|
| Filter lists (easylist.to, ublockorigin.github.io, secure.fanboy.co.nz, filters.adtidy.org, pgl.yoyo.org) | Every 4 days, or when you tap Update | A plain download request, no cookies |
| Safety lists (URLhaus data from malware-filter.gitlab.io or its mirrors, phishing.army) | Once a day (on by default, can be turned off in Settings) | A plain download request, no cookies |
| MalwareBazaar hash list (bazaar.abuse.ch) | Once a day, only if you added your own abuse.ch Auth-Key in Settings | The download request with your key |
| Encrypted DNS (Quad9, dns.quad9.net) | For every site name looked up | The site name, encrypted. Quad9 is a non-profit that does not log IP addresses. |
| Translation models (Mozilla: firefox.settings.services.mozilla.com and its download servers) | Only the first time you translate from or into a language, or download one in Settings → Translation | A plain request for the language model files, no cookies. The page text is never sent: translation runs on the phone. |
| VirusTotal | **Off by default.** Only after you turn it on and add your own API key | The SHA-256 hash of a downloaded file, never the file |

Bacchus never checks the pages you visit against an online service. Google Safe
Browsing is turned off; the phishing and malware lists are checked on the phone.

The GeckoView engine can also make its own security connections, such as certificate
revocation checks, which contact the certificate's issuer. These carry no history or
identifiers from Bacchus.

## Search

Startpage is the default search engine. Searches are sent as a form, so the words you
search for are not in any URL or Referer header. Startpage's, DuckDuckGo's, Brave's and
Mojeek's own privacy policies apply to the searches you send them. Your searches are also
kept in your encrypted history on the phone; you can turn this off in Settings.

## Permissions

| Permission | Why |
|---|---|
| Internet | To load web pages |
| Biometric | Fingerprint unlock of the app and the vault |
| Notifications (Android 13 and later) | The play/pause notification while a page plays sound. Asked the first time a page plays, never before. |
| Foreground service (media playback) | Lets sound go on when you leave Bacchus or turn the screen off. Turn it off in Settings → Audio. |
| Display over other apps | Only if you choose "Everywhere" for the floating mixer button in Settings → Audio, and only shown while a tab plays. Asked at that moment. |

Bacchus does not ask for camera, microphone, location or storage permissions, so sites can't use them either.
Pictures for the new tab page come through Android's photo picker, which needs no permission.
Sites asking for location, notifications or other permissions are refused without a prompt.
Video without sound may start by itself; sound starts only when you tap play.

## Changes

Changes to this policy are made in this file in the public repository, so its history
shows every change.

Contact: open an issue at https://github.com/aimatochysia/bacchus/issues.
