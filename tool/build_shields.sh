#!/usr/bin/env bash
# Builds the Bacchus Shields extension's WebAssembly engine and bundles a
# snapshot of its filter lists. Run from the repo root. Needs the
# wasm32-unknown-unknown target and wasm-bindgen-cli matching Cargo.lock.
#   tool/build_shields.sh            build wasm + fetch lists
#   tool/build_shields.sh --no-lists build wasm only
set -euo pipefail
ext=app/assets/extensions/shields
(cd core && cargo build --release -p bacchus-adblock --target wasm32-unknown-unknown)
wasm-bindgen --target no-modules --no-typescript --out-name shields_wasm \
  --out-dir "$ext" core/target/wasm32-unknown-unknown/release/bacchus_adblock.wasm
ls -la "$ext"/shields_wasm*

[ "${1:-}" = "--no-lists" ] && exit 0
mkdir -p "$ext/lists"
# Dev builds only (the emulator self-test): one harmless scriptlet filter for
# example.com, so the self-test can check scriptlets end to end on a light
# page. Release builds never contain it.
if [ "${BACCHUS_DEV:-}" = "true" ]; then
  echo 'example.com##+js(set-constant, bacchusScriptletProbe, true)' > "$ext/lists/bacchus-selftest.txt"
else
  rm -f "$ext/lists/bacchus-selftest.txt"
fi
# uBlock Origin's scriptlets (GPL-3.0) for ##+js() filters, from the same
# uBO release as the bundled uBlock Origin engine.
UBO_TAG=$(cat tool/ubo_version)
node tool/build_scriptlets.mjs "$UBO_TAG" "$ext/lists/scriptlets.json"

# The official uBlock Origin Firefox release, unpacked as a built-in
# extension (the optional "uBlock Origin" blocking engine). Android assets,
# not Flutter assets: it has deep folders. Checked against tool/ubo_sha256.
ubo_dir=app/android/app/src/main/assets/ubo
xpi=$(mktemp -d)/ubo.xpi
curl -fsSL --retry 3 --max-time 300 -o "$xpi" \
  "https://github.com/gorhill/uBlock/releases/download/$UBO_TAG/uBlock0_$UBO_TAG.firefox.signed.xpi"
got=$(sha256sum "$xpi" | cut -d' ' -f1)
echo "uBlock Origin $UBO_TAG xpi sha256 $got"
if [ -s tool/ubo_sha256 ] && [ "$got" != "$(cat tool/ubo_sha256)" ]; then
  echo "uBlock Origin download does not match tool/ubo_sha256"; exit 1
fi
rm -rf "$ubo_dir" && mkdir -p "$ubo_dir"
unzip -q "$xpi" -d "$ubo_dir"
rm -rf "$ubo_dir/META-INF"
grep -q '"uBlock0@raymondhill.net"' "$ubo_dir/manifest.json" || { echo "unexpected uBO manifest"; exit 1; }
du -sh "$ubo_dir"
# id + url pairs, same as lists.js
grep -oE '\{ id: "[^"]+",( trusted: true,)? name: "[^"]*", url: "[^"]+"' "$ext/lists.js" |
  sed -E 's/\{ id: "([^"]+)",( trusted: true,)? name: "[^"]*", url: "([^"]+)"/\1 \3/' |
  while read -r id url; do
    echo "fetching $id"
    curl -fsSL --retry 3 --max-time 120 -o "$ext/lists/$id.txt" "$url"
    [ "$(wc -c < "$ext/lists/$id.txt")" -gt 100 ] || { echo "list $id is empty"; exit 1; }
  done
du -sh "$ext/lists"
