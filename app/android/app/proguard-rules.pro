# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# GeckoView reads Bacchus's prefs file (GeckoRuntimeSettings.configFilePath)
# with SnakeYAML into DebugConfig by reflection. R8 renaming SnakeYAML moves it
# into the unnamed package, and its static init then crashes on
# getPackage().getName() (v0.0.1 crashed on start). Keep both as they are.
-keep class org.yaml.snakeyaml.** { *; }
-dontwarn org.yaml.snakeyaml.**
-keep class org.mozilla.gecko.util.DebugConfig { *; }
-keep class org.mozilla.gecko.util.DebugConfig$** { *; }
