#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""Lists the Rust crates compiled into Bacchus (core library + shields wasm)
with their licenses, for THIRD_PARTY_LICENSES.md and the in-app license page.

  tool/third_party.py            print the crate table (Markdown)
  tool/third_party.py --write    update THIRD_PARTY_LICENSES.md and app/assets/licenses/crates.tsv
  tool/third_party.py --check    fail if either is out of date
"""
import json, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DOC = os.path.join(ROOT, "THIRD_PARTY_LICENSES.md")
ASSET = os.path.join(ROOT, "app", "assets", "licenses", "crates.tsv")
BEGIN, END = "<!-- crates:begin -->", "<!-- crates:end -->"
ALLOWED = {"MIT", "Apache-2.0", "BSD-3-Clause", "BSD-2-Clause", "Unlicense", "BSL-1.0",
           "Unicode-3.0", "MPL-2.0", "ISC", "Zlib", "CC0-1.0"}


def crates():
    rows = {}
    for target, roots in (("aarch64-linux-android", {"bacchus-core"}),
                          ("wasm32-unknown-unknown", {"bacchus-adblock"})):
        out = subprocess.check_output(
            ["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", target],
            cwd=os.path.join(ROOT, "core"))
        m = json.loads(out)
        ws = set(m["workspace_members"])
        nodes = {n["id"]: n for n in m["resolve"]["nodes"]}
        pk = {p["id"]: p for p in m["packages"]}
        stack = [i for i in ws if pk[i]["name"] in roots]
        seen = set()
        while stack:
            x = stack.pop()
            if x in seen:
                continue
            seen.add(x)
            for d in nodes[x]["deps"]:
                if any(k["kind"] in (None, "build") for k in d["dep_kinds"]):
                    stack.append(d["pkg"])
        for i in seen - ws:
            p = pk[i]
            rows[(p["name"], p["version"])] = (p.get("license") or "?").replace("/", " OR ")
    return sorted((n, v, l) for (n, v), l in rows.items())


def table(rows):
    lines = ["| Crate | Version | License |", "|---|---|---|"]
    lines += [f"| {n} | {v} | {l} |" for n, v, l in rows]
    return "\n".join(lines)


def bad(rows):
    out = []
    for n, v, l in rows:
        ids = {t.strip("()") for t in l.replace(" AND ", " OR ").split(" OR ")}
        if not ids & ALLOWED or "?" in ids:
            out.append(f"{n} {v}: {l}")
    return out


def tsv(rows):
    return "".join(f"{n}\t{v}\t{l}\n" for n, v, l in rows)


def main():
    rows = crates()
    problems = bad(rows)
    if problems:
        sys.exit("Unreviewed licenses:\n" + "\n".join(problems))
    t = table(rows)
    if "--check" in sys.argv:
        doc = open(DOC, encoding="utf-8").read()
        cur = doc.split(BEGIN, 1)[1].split(END, 1)[0].strip()
        asset = open(ASSET, encoding="utf-8").read() if os.path.exists(ASSET) else ""
        if cur != t or asset != tsv(rows):
            sys.exit("License lists are out of date: run tool/third_party.py --write")
        print(f"{len(rows)} crates, list up to date")
    elif "--write" in sys.argv:
        doc = open(DOC, encoding="utf-8").read()
        head, rest = doc.split(BEGIN, 1)
        tail = rest.split(END, 1)[1]
        open(DOC, "w", encoding="utf-8").write(f"{head}{BEGIN}\n{t}\n{END}{tail}")
        open(ASSET, "w", encoding="utf-8").write(tsv(rows))
        print(f"wrote {len(rows)} crates")
    else:
        print(t)


if __name__ == "__main__":
    main()
