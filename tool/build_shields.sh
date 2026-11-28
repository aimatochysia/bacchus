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
# id + url pairs, same as lists.js
grep -oE '\{ id: "[^"]+", name: "[^"]*", url: "[^"]+"' "$ext/lists.js" |
  sed -E 's/\{ id: "([^"]+)", name: "[^"]*", url: "([^"]+)"/\1 \2/' |
  while read -r id url; do
    echo "fetching $id"
    curl -fsSL --retry 3 --max-time 120 -o "$ext/lists/$id.txt" "$url"
    [ "$(wc -c < "$ext/lists/$id.txt")" -gt 100 ] || { echo "list $id is empty"; exit 1; }
  done
du -sh "$ext/lists"
