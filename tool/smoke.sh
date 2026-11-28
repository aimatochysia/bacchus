#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Installs the APK on a connected device or emulator, starts it, and checks it
# is still running 45 s later. Writes logcat and a screenshot to smoke/.
set -u
apk=$1
pkg=app.bacchus.browser
mkdir -p smoke
adb install -r "$apk" || { echo "::error::install failed"; exit 1; }
adb logcat -c
adb shell am start -W -n "$pkg/.MainActivity"
ok=1
for i in $(seq 1 9); do
  sleep 5
  if ! adb shell pidof "$pkg" >/dev/null; then ok=0; echo "process gone after $((i*5)) s"; break; fi
done
adb exec-out screencap -p > smoke/screen.png || true
adb logcat -d -v threadtime > smoke/logcat.txt
adb shell dumpsys activity activities | grep -E "mResumedActivity|topResumedActivity" || true
echo "---- crash and app log ----"
grep -E "AndroidRuntime|FATAL|F DEBUG|F libc|Abort message|backtrace|#[0-9]{2} pc|flutter|Gecko|bacchus|Exception|Caused by|ANR" smoke/logcat.txt \
  | grep -v -E "chatty|GnssLocation" | tail -n 400
if [ "$ok" = 1 ]; then
  echo "App still running after 45 s"
else
  echo "::error::Bacchus is not running after startup (see log above)"
  exit 1
fi
