// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Turns uBlock Origin's scriptlets (src/js/resources/*.js of a pinned uBO
// release, GPL-3.0) into adblock-rust resources, so `##+js(...)` filters in
// uBO's lists work in Bacchus Shields (YouTube ads, anti-adblock walls).
//
//   node tool/build_scriptlets.mjs <tag> <out.json>
//
// The files are downloaded one by one from raw.githubusercontent.com into a
// fresh temporary folder, following the imports from scriptlets.js, and
// imported there (they are plain ES modules that only register functions).
import { mkdtempSync, writeFileSync, mkdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname, posix } from "node:path";
import { pathToFileURL } from "node:url";

const [tag, out] = process.argv.slice(2);
if (!tag || !out) {
  console.error("usage: node tool/build_scriptlets.mjs <uBO tag> <out.json>");
  process.exit(2);
}
const base = `https://raw.githubusercontent.com/gorhill/uBlock/${tag}/src/js/`;
const dir = mkdtempSync(join(tmpdir(), "ubo-scriptlets-"));

async function get(name) {
  for (let attempt = 1; ; attempt++) {
    try {
      const r = await fetch(base + name);
      if (!r.ok) throw new Error(`HTTP ${r.status} for ${name}`);
      return await r.text();
    } catch (e) {
      if (attempt >= 4) throw e;
      await new Promise((res) => setTimeout(res, 1000 * attempt));
    }
  }
}

const seen = new Set();
async function fetchTree(name) {
  if (seen.has(name)) return;
  seen.add(name);
  const text = await get(name);
  const path = join(dir, name);
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, text);
  const imports = [...text.matchAll(/^\s*(?:import|export)\b[^'"]*?from\s+['"](\.{1,2}\/[^'"]+)['"]|^\s*import\s+['"](\.{1,2}\/[^'"]+)['"]/gm)]
    .map((m) => m[1] || m[2]);
  for (const i of imports) {
    const target = posix.normalize(posix.join(posix.dirname(name), i));
    if (target.startsWith("..")) throw new Error(`import outside src/js: ${target}`);
    await fetchTree(target);
  }
}

await fetchTree("resources/scriptlets.js");
const { builtinScriptlets } = await import(pathToFileURL(join(dir, "resources/scriptlets.js")).href);

// adblock-rust: a resource whose content is a JS function is called with
// the filter's arguments; dependencies are other resources by name. Trusted
// scriptlets need the "trusted" permission bit (uBO's own lists only).
const TRUSTED = 1;
const resources = builtinScriptlets.map((s) => ({
  name: s.name,
  aliases: s.aliases || [],
  // Helpers ("safe-self.fn") can only be pulled in as dependencies.
  kind: { mime: s.name.endsWith(".fn") ? "fn/javascript" : "application/javascript" },
  content: Buffer.from(s.fn.toString()).toString("base64"),
  dependencies: s.dependencies || [],
  permission: s.requiresTrust ? TRUSTED : 0,
}));
// uBO's scriptlets keep shared state in a `scriptletGlobals` object that
// uBO itself defines around them; the content script defines it too.
if (!resources.some((r) => r.name === "json-prune.js")) throw new Error("json-prune.js missing: format changed?");
writeFileSync(out, JSON.stringify(resources));
console.log(`${resources.length} scriptlets from uBO ${tag} (${seen.size} files) -> ${out}`);
