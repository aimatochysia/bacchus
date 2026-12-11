#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Installs the APK on a connected device or emulator, starts it, and checks it
# is still running 45 s later. A dev build (BACCHUS_DEV) then runs the privacy
# self-test by itself; its report is saved to smoke/selftest.txt and printed.
# Then it checks session restore across a restart (smoke/tabs.txt).
# Writes logcat and screenshots to smoke/.
set -u
apk=$1
pkg=app.bacchus.browser
mkdir -p smoke
timeout 300 adb install -r "$apk" || { echo "::error::install failed"; exit 1; }
timeout 20 adb logcat -G 16M || true
timeout 20 adb logcat -c
timeout 60 adb shell am start -W -n "$pkg/.MainActivity" --ez bacchus_selftest true
ok=1
for i in $(seq 1 9); do
  sleep 5
  if ! timeout 20 adb shell pidof "$pkg" >/dev/null; then ok=0; echo "process gone after $((i*5)) s"; break; fi
done
timeout 30 adb exec-out screencap -p > smoke/screen.png || echo "screenshot timed out"
timeout 60 adb logcat -d -v threadtime > smoke/logcat.txt || true
timeout 20 adb shell dumpsys activity activities | grep -E "mResumedActivity|topResumedActivity" || true
echo "---- crash and app log ----"
grep -E "AndroidRuntime|FATAL|F DEBUG|F libc|Abort message|backtrace|#[0-9]{2} pc|flutter|Gecko|bacchus|Exception|Caused by|ANR" smoke/logcat.txt \
  | grep -v -E "chatty|GnssLocation" | tail -n 400
echo "---- engine and extension start ----"
grep -E " (bacchus-app|bacchus-shields|bacchus-dark)( *):|\[bacchus-(shields|dark)\] (port|background|connectNative|no config)" smoke/logcat.txt | head -n 40 || true
# A Java crash in the app process counts even if Android restarted it.
if grep -q "FATAL EXCEPTION.*" smoke/logcat.txt && grep -A2 "FATAL EXCEPTION" smoke/logcat.txt | grep -q "Process: $pkg"; then
  ok=0
fi
# Self-test (dev builds only): wait up to 8 minutes for the report.
if [ "$ok" = 1 ]; then
  for i in $(seq 1 96); do
    if timeout 20 adb logcat -d -s flutter:I | grep -q "BACCHUS_REPORT_END"; then break; fi
    if ! timeout 20 adb shell pidof "$pkg" >/dev/null; then ok=0; echo "process gone during the self-test"; break; fi
    sleep 5
  done
  timeout 30 adb exec-out screencap -p > smoke/selftest.png || true
  timeout 60 adb logcat -d -s flutter:I | sed -n 's/.*BACCHUS_REPORT \(.*\)$/\1/p' > smoke/selftest.txt || true
  if [ -s smoke/selftest.txt ]; then
    echo "---- self-test report ----"
    cat smoke/selftest.txt
    grep "^\[FAIL\]" smoke/selftest.txt | while read -r line; do echo "::warning::self-test $line"; done
  else
    echo "No self-test report (release build without BACCHUS_DEV, or it never finished)"
    echo "---- self-test progress ----"
    timeout 60 adb logcat -d -s flutter:I | grep BACCHUS_LOG | tail -n 80 || true
    echo "---- app threads and ANR ----"
    timeout 30 adb shell dumpsys activity processes "$pkg" | grep -iE "anr|notResponding|crashing" | head -20 || true
  fi
  # Session restore across a restart, then (in the restarted app) a heavy
  # page, YouTube, which can overload the CI emulator, so it goes last.
  if [ -s smoke/selftest.txt ] && [ "$ok" = 1 ]; then
    # Session restore: the app leaves 3 tabs open and saves them; kill it,
    # start it again and check that the 3 tabs (and their history) are back.
    for i in $(seq 1 30); do
      if timeout 20 adb logcat -d -s flutter:I | grep -q "BACCHUS_TABS_SAVED"; then break; fi
      if ! timeout 20 adb shell pidof "$pkg" >/dev/null; then ok=0; echo "process gone while saving tabs"; break; fi
      sleep 5
    done
    echo "---- session restore ----"
    timeout 60 adb logcat -d -s flutter:I | sed -n 's/.*BACCHUS_TABS \(.*\)$/\1/p' || true
    timeout 60 adb logcat -d -v threadtime > smoke/logcat-before-restart.txt || true
    crashlog() {
      grep -E "AndroidRuntime|FATAL|F DEBUG|F libc|Abort message|#[0-9]{2} pc|Caused by|lowmemorykiller|am_kill|has died|Killing [0-9]+:$pkg|ANR in" "$1" \
        | grep -v -E "chatty|GnssLocation" | tail -n 120
    }
    if ! grep -q "BACCHUS_TABS_SAVED" smoke/logcat-before-restart.txt; then
      echo "---- no BACCHUS_TABS_SAVED: crash, kill and app log before the restart ----"
      crashlog smoke/logcat-before-restart.txt
      grep -E "flutter" smoke/logcat-before-restart.txt | tail -n 40
    fi
    timeout 20 adb shell am force-stop "$pkg"
    for i in $(seq 1 12); do
      timeout 20 adb shell pidof "$pkg" >/dev/null || break
      sleep 5
    done
    timeout 20 adb logcat -c
    timeout 60 adb shell am start -W -n "$pkg/.MainActivity" --ez bacchus_tabs_check true
    # Keyboard shortcuts, as real key events: Ctrl+T opens a tab, Ctrl+W
    # closes it again (the app logs the tab count after each).
    for i in $(seq 1 30); do
      if timeout 20 adb logcat -d -s flutter:I | grep -qE "BACCHUS_KEYS_READY|BACCHUS_TABS_END"; then break; fi
      if ! timeout 20 adb shell pidof "$pkg" >/dev/null; then break; fi
      sleep 5
    done
    if timeout 20 adb logcat -d -s flutter:I | grep -q "BACCHUS_KEYS_READY"; then
      timeout 20 adb shell input keycombination 113 48 || echo "keycombination Ctrl+T failed"
      for i in $(seq 1 10); do
        if timeout 20 adb logcat -d -s flutter:I | grep -q "BACCHUS_TABS keys newTab"; then break; fi
        sleep 1
      done
      sleep 2
      timeout 20 adb shell input keycombination 113 51 || echo "keycombination Ctrl+W failed"
    fi
    # Then desktop site and zoom checks, then the audio mixer (the test
    # tone starts muted; a tap after BACCHUS_MEDIA_READY turns its sound on),
    # before BACCHUS_TABS_END.
    tapped=0
    for i in $(seq 1 150); do
      if timeout 20 adb logcat -d -s flutter:I | grep -q "BACCHUS_TABS_END"; then break; fi
      if [ "$tapped" = 0 ] && timeout 20 adb logcat -d -s flutter:I | grep -q "BACCHUS_MEDIA_READY"; then
        size=$(timeout 20 adb shell wm size | sed -n 's/.*: \([0-9]*\)x\([0-9]*\).*/\1 \2/p' | tail -n 1)
        w=${size% *}; h=${size#* }
        echo "tapping the media test page at $(( ${w:-1080} / 2 )),$(( ${h:-1920} * 2 / 3 ))"
        timeout 20 adb shell input tap $(( ${w:-1080} / 2 )) $(( ${h:-1920} * 2 / 3 )) || echo "input tap failed"
        tapped=1
      fi
      if ! timeout 20 adb shell pidof "$pkg" >/dev/null; then ok=0; echo "process gone after the restart"; break; fi
      sleep 5
    done
    timeout 60 adb logcat -d -s flutter:I | sed -n 's/.*BACCHUS_TABS \(.*\)$/\1/p' > smoke/tabs.txt || true
    cat smoke/tabs.txt
    timeout 60 adb logcat -d -v threadtime > smoke/logcat-after-restart.txt || true
    if ! grep -q "BACCHUS_TABS_END" smoke/logcat-after-restart.txt; then
      echo "---- no BACCHUS_TABS_END: crash, kill and app log after the restart ----"
      crashlog smoke/logcat-after-restart.txt
      grep -E "flutter|Gecko" smoke/logcat-after-restart.txt | tail -n 80
    fi
    timeout 30 adb exec-out screencap -p > smoke/restored.png || true
    if ! grep -qx "restored 3" smoke/tabs.txt; then
      ok=0; echo "::error::session restore: expected 3 tabs back after the restart"
    fi
    if ! grep -qx "back true" smoke/tabs.txt; then
      ok=0; echo "::error::session restore: the restored tab lost its back history"
    fi
    start=$(sed -n 's/^keys start tabs \([0-9]*\)$/\1/p' smoke/tabs.txt)
    opened=$(sed -n 's/^keys newTab tabs \([0-9]*\)$/\1/p' smoke/tabs.txt)
    closed=$(sed -n 's/^keys closeTab tabs \([0-9]*\)$/\1/p' smoke/tabs.txt)
    echo "keyboard shortcuts: tabs $start, after Ctrl+T ${opened:-none}, after Ctrl+W ${closed:-none}"
    if [ -z "$start" ] || [ "$opened" != "$((start + 1))" ] || [ "$closed" != "$start" ]; then
      ok=0; echo "::error::keyboard shortcuts: Ctrl+T then Ctrl+W should go from $start to $((start + 1)) to $start tabs"
    fi
    # Desktop site and zoom, as the page itself reports them.
    grep -E "^(desktop|zoom) " smoke/tabs.txt || true
    # Gecko lays a desktop page out 980 px wide; a phone is far narrower.
    dwidth=$(sed -n 's/^desktop on .*width=\([0-9][0-9]*\).*/\1/p' smoke/tabs.txt | head -n 1)
    if [ -z "$dwidth" ] || [ "$dwidth" -lt 900 ]; then
      ok=0; echo "::error::desktop site: the page did not get a desktop-wide layout (width ${dwidth:-none})"
    fi
    if ! grep -qE "^desktop on ua_mobile=false" smoke/tabs.txt; then
      ok=0; echo "::error::desktop site: the page still saw a mobile user agent"
    fi
    if ! grep -qE "^zoom set .*zoom=1.5" smoke/tabs.txt; then
      ok=0; echo "::error::zoom: 150 % was not applied to the page"
    fi
    if ! grep -qx "desktop saved after reset 0" smoke/tabs.txt; then
      ok=0; echo "::error::zoom/desktop: reset left something saved"
    fi
    # Audio mixer: the page's own volume follows the mixer.
    grep -E "^media " smoke/tabs.txt || true
    if ! grep -qE "^media ports [1-9]" smoke/tabs.txt; then
      ok=0; echo "::error::audio mixer: the test tone never connected to the app (tapped=$tapped)"
    elif ! grep -qE "^media volume30 .*volumes=0\.3(,|$)" smoke/tabs.txt; then
      ok=0; echo "::error::audio mixer: 30 % did not reach the page's audio"
    elif ! grep -qE "^media volume100 .*volumes=1(\.0)?(,|$)" smoke/tabs.txt; then
      ok=0; echo "::error::audio mixer: back to 100 % did not reach the page's audio"
    elif ! grep -qE "^media muted true .*volumes=0(\.0)?(,|$)" smoke/tabs.txt; then
      ok=0; echo "::error::audio mixer: mute did not silence the page's audio"
    fi
    if ! grep -q "media test playing with sound" smoke/logcat.txt smoke/logcat-after-restart.txt 2>/dev/null; then
      echo "::warning::audio mixer: the tap did not start the tone's sound (the check ran on the muted tone)"
    fi
    # Reader view on a Wikipedia article.
    grep -E "^reader " smoke/tabs.txt || true
    grep -E "bacchus-reader\]|BacchusReader" smoke/logcat-after-restart.txt | grep -v "example.com" | tail -n 30 || true
    if ! grep -qE "^reader readerable true" smoke/tabs.txt; then
      ok=0; echo "::error::reader view: the Wikipedia article was not found to be an article"
    elif ! grep -qE "^reader shown .*on=true" smoke/tabs.txt; then
      ok=0; echo "::error::reader view: it did not show"
    elif ! grep -qE "^reader page title=\".*Dionysus.*\" words=[0-9]{4,}" smoke/tabs.txt; then
      ok=0; echo "::error::reader view: the article's title or text is missing"
    elif ! grep -qE "^reader closed on=false" smoke/tabs.txt; then
      ok=0; echo "::error::reader view: it did not close"
    fi
    # On-device translation (German Wikipedia into English).
    grep -E "^translate " smoke/tabs.txt || true
    if grep -qE "^translate supported false" smoke/tabs.txt; then
      echo "::warning::translation: the translator isn't supported on this emulator"
    elif ! grep -qE "^translate supported true from [1-9][0-9]* to [1-9]" smoke/tabs.txt; then
      ok=0; echo "::error::translation: no languages listed (the model list from Mozilla did not load)"
    else
      if ! grep -qE "^translate visible=true" smoke/tabs.txt; then
        echo "::warning::translation: the translated text didn't show in time (download or emulator speed)"
      fi
      if ! grep -qE "^translate page doc=de .*expected=true" smoke/tabs.txt; then
        echo "::warning::translation: the German page was not detected as German, so the translate button would not show"
      fi
      if ! grep -qE "^translate models left 0" smoke/tabs.txt; then
        ok=0; echo "::error::translation: downloaded languages were not deleted"
      fi
    fi
    # Tab card previews and the private look.
    grep -E "^look " smoke/tabs.txt || true
    if ! grep -qE "^look preview bytes=[0-9]{4,} jpeg=true" smoke/tabs.txt; then
      ok=0; echo "::error::tab cards: no preview of the page was taken"
    fi
    if ! grep -qx "typing commit=true title=typed:bacchus" smoke/tabs.txt; then
      ok=0; echo "::error::built-in keyboard: text typed into a page input did not arrive"
    fi
    grep -E "^(sweep|iconfont)" smoke/tabs.txt || true
    echo "Gecko blocks and load errors for the icon CDNs:"
    timeout 60 adb logcat -d -s BacchusBlocked:I BacchusLoad:W | grep -E "cdnjs|jsdelivr" | head -n 20 || true
    if ! grep -qx 'sweep before="bacchus two" select=true title="typed:bacchus"' smoke/tabs.txt; then
      ok=0; echo "::error::built-in keyboard: backspace swipe did not select and delete the last word in a page input"
    fi
    if ! grep -qE "^iconfont title=icons:.*face=loaded.*check=true" smoke/tabs.txt; then
      ok=0; echo "::error::icon fonts: Font Awesome from cdnjs did not load on a page (public CDNs must not be blocked)"
    fi
    if ! grep -qx "look secure normal=false private=true after=false" smoke/tabs.txt; then
      ok=0; echo "::error::private look: a private tab in front must block screenshots, and only then"
    fi
    if ! grep -qE "^media paused .*playing=0" smoke/tabs.txt; then
      echo "::warning::audio mixer: pause did not reach the page (needs Gecko's media session, which the silent emulator may not start)"
    fi
    if ! grep -qE "^media session active=true" smoke/tabs.txt; then
      echo "::warning::audio mixer: Gecko's media session did not start (the emulator has no audio device)"
    fi
  fi
  if [ "$ok" = 1 ] && grep -q "BACCHUS_TABS_END" smoke/logcat-after-restart.txt; then
    # Cloudflare's check on disgrowth.net (hael's site), relaxed as a user
    # would. Informational: screenshots every 10 s while the app logs the tab.
    for i in $(seq 1 9); do
      sleep 10
      timeout 30 adb exec-out screencap -p > "smoke/cloudflare-$i.png" || true
      if timeout 20 adb logcat -d -s flutter:I | grep -q "BACCHUS_CF_END"; then break; fi
      if ! timeout 20 adb shell pidof "$pkg" >/dev/null; then ok=0; echo "process gone on the Cloudflare check"; break; fi
    done
    echo "---- Cloudflare check on disgrowth.net (informational) ----"
    timeout 60 adb logcat -d -s flutter:I | sed -n 's/.*BACCHUS_CF \(.*\)$/\1/p' || true
    timeout 60 adb logcat -d -v threadtime | grep -iE "cloudflare|turnstile|challenge-platform|cdn-cgi" | grep -v GeckoDebugConfig > smoke/cloudflare.txt || true
    tail -n 60 smoke/cloudflare.txt
    if grep -q "challenges.cloudflare.com.*blocked because Enhanced Tracking Protection" smoke/cloudflare.txt; then
      ok=0; echo "::error::Cloudflare check: tracking protection blocked challenges.cloudflare.com"
    fi
    echo "---- Firefox's own exceptions for human checks (remote settings) ----"
    curl -s -m 30 "https://firefox.settings.services.mozilla.com/v1/buckets/main/collections/url-classifier-exceptions/records" \
      | python3 -c 'import json,sys
for e in json.load(sys.stdin).get("data", []):
    u = e.get("urlPattern", "")
    if any(k in u for k in ("captcha", "challenges.cloudflare", "gstatic", "arkoselabs", "funcaptcha")):
        print(e.get("category"), u, e.get("topLevelUrlPattern", "") or "-", ",".join(e.get("classifierFeatures", [])))' || true
    echo "---- reCAPTCHA demo ----"
    timeout 60 adb logcat -d -v threadtime | grep -E "recaptcha|gstatic" | grep -v GeckoDebugConfig > smoke/recaptcha.txt || true
    grep -E "LocationChange|blocked because|Blocked" smoke/recaptcha.txt | tail -n 30
    if grep -qE "(recaptcha|gstatic).*blocked because Enhanced Tracking Protection" smoke/recaptcha.txt; then
      ok=0; echo "::error::reCAPTCHA: tracking protection blocked its script or frame"
    fi
    if ! grep -q "LocationChange uri=https://www.google.com/recaptcha/api2/anchor" smoke/recaptcha.txt; then
      echo "::warning::reCAPTCHA: its checkbox frame did not load on the demo page"
    fi
    if grep -q "challenges.cloudflare.com.*CORS request did not succeed" smoke/cloudflare.txt; then
      echo "::warning::Cloudflare check: a request to its challenge servers did not get through"
    fi
    for i in $(seq 1 18); do
      if timeout 20 adb logcat -d -s flutter:I | grep -q "BACCHUS_YT_END"; then break; fi
      if ! timeout 20 adb shell pidof "$pkg" >/dev/null; then ok=0; echo "process gone on YouTube"; break; fi
      sleep 5
    done
    echo "---- heavy page (YouTube, informational: the CI emulator is often too slow for it) ----"
    timeout 60 adb logcat -d -s flutter:I | sed -n 's/.*BACCHUS_YT \(.*\)$/\1/p' || true
    timeout 30 adb shell top -b -n 1 -m 8 || true
    timeout 30 adb exec-out screencap -p > smoke/youtube.png || true
  fi
  timeout 60 adb logcat -d -v threadtime > smoke/logcat.txt || true
  echo "---- web console (dev builds) ----"
  grep -E "GeckoConsole|Console|bacchus-" smoke/logcat.txt | grep -v BACCHUS_REPORT | tail -n 200
  if grep -A2 "FATAL EXCEPTION" smoke/logcat.txt | grep -q "Process: $pkg"; then ok=0; fi
fi
if [ "$ok" = 1 ]; then
  echo "App still running after 45 s"
else
  echo "::error::Bacchus is not running after startup (see log above)"
  exit 1
fi
