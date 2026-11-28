// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! Ad and tracker blocking engine (adblock-rust, the engine Brave uses),
//! compiled to WebAssembly for the built-in `bacchus-shields` extension
//! (app/assets/extensions/shields). The extension calls it from its
//! webRequest handler and content scripts.

use std::collections::HashSet;

use adblock::lists::{FilterSet, ParseOptions};
use adblock::request::Request;
use adblock::resources::{PermissionMask, Resource};
use adblock::Engine;
use serde::Serialize;
use wasm_bindgen::prelude::*;

#[wasm_bindgen]
pub struct Shields {
    engine: Engine,
    rules: usize,
    scriptlets: usize,
}

/// Permission bit for trusted scriptlets (uBO's `requiresTrust`).
const TRUSTED: u8 = 1;

#[derive(Serialize, Default, Debug, PartialEq, Eq)]
pub struct Decision {
    pub block: bool,
    /// Data URL / resource to serve instead (redirect rules), if any.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub redirect: Option<String>,
    /// Same request with tracking parameters removed (removeparam).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rewritten: Option<String>,
}

/// Hosts-file lines ("0.0.0.0 host") become `||host^` rules; other lines are
/// kept as they are.
fn normalize_list(text: String) -> String {
    if !text
        .lines()
        .take(200)
        .any(|l| l.starts_with("0.0.0.0 ") || l.starts_with("127.0.0.1 "))
    {
        return text;
    }
    text.lines()
        .map(|l| {
            let mut parts = l.split_whitespace();
            match (parts.next(), parts.next()) {
                (Some("0.0.0.0" | "127.0.0.1"), Some(h)) if h != "0.0.0.0" && h != "localhost" => {
                    format!("||{h}^")
                }
                _ => l.to_string(),
            }
        })
        .collect::<Vec<_>>()
        .join("\n")
}

impl Shields {
    fn load_resources(&mut self, json: &str) {
        if json.trim().is_empty() {
            return;
        }
        if let Ok(list) = serde_json::from_str::<Vec<Resource>>(json) {
            self.scriptlets = list.len();
            self.engine.use_resources(list);
        }
    }

    pub fn decide(&self, url: &str, source: &str, request_type: &str) -> Decision {
        let Ok(req) = Request::new(url, source, request_type, "GET") else {
            return Decision::default();
        };
        let r = self.engine.check_network_request(&req);
        Decision {
            block: r.should_block(),
            redirect: r.redirect,
            rewritten: r.rewritten_url,
        }
    }
}

#[wasm_bindgen]
impl Shields {
    /// Builds an engine from filter list texts (EasyList syntax or hosts files).
    /// `trusted[i] == 1` marks list `i` as trusted (uBO's own lists), which
    /// may use trusted scriptlets. `resources` is the scriptlet JSON from
    /// tool/build_scriptlets.mjs (empty: no scriptlets).
    #[wasm_bindgen(js_name = fromLists)]
    pub fn from_lists(lists: Vec<String>, trusted: Vec<u8>, resources: &str) -> Shields {
        let mut set = FilterSet::new(false);
        let mut rules = 0;
        for (i, text) in lists.into_iter().enumerate() {
            let text = normalize_list(text);
            rules += text
                .lines()
                .map(str::trim)
                .filter(|l| {
                    !l.is_empty() && !l.starts_with('!') && !l.starts_with('#') || l.contains("##")
                })
                .count();
            let permissions = if trusted.get(i) == Some(&1) {
                PermissionMask::from_bits(TRUSTED)
            } else {
                PermissionMask::default()
            };
            set.add_filter_list(
                text,
                ParseOptions {
                    permissions,
                    ..ParseOptions::default()
                },
            );
        }
        let mut s = Shields {
            engine: Engine::new_with_filter_set(set),
            rules,
            scriptlets: 0,
        };
        s.load_resources(resources);
        s
    }

    /// Restores an engine saved with [Shields::serialize]. Resources are not
    /// part of the saved engine and are loaded again.
    #[wasm_bindgen(js_name = fromSerialized)]
    pub fn from_serialized(
        bytes: &[u8],
        rules: usize,
        resources: &str,
    ) -> Result<Shields, JsError> {
        let mut engine = Engine::default();
        engine
            .deserialize(bytes)
            .map_err(|e| JsError::new(&format!("{e:?}")))?;
        let mut s = Shields {
            engine,
            rules,
            scriptlets: 0,
        };
        s.load_resources(resources);
        Ok(s)
    }

    /// Number of scriptlets available to `+js()` filters.
    #[wasm_bindgen(getter)]
    pub fn scriptlets(&self) -> usize {
        self.scriptlets
    }

    pub fn serialize(&self) -> Vec<u8> {
        self.engine.serialize()
    }

    #[wasm_bindgen(getter)]
    pub fn rules(&self) -> usize {
        self.rules
    }

    /// Decision for one request, as JSON: {block, redirect?, rewritten?}.
    pub fn check(&self, url: &str, source: &str, request_type: &str) -> String {
        serde_json::to_string(&self.decide(url, source, request_type)).unwrap_or_default()
    }

    /// Cosmetic resources for a page, as JSON (hide_selectors, exceptions,
    /// generichide, ...).
    pub fn cosmetic(&self, url: &str) -> String {
        serde_json::to_string(&self.engine.url_cosmetic_resources(url)).unwrap_or_default()
    }

    /// Generic hiding selectors matching the classes and ids seen on a page.
    pub fn hidden(
        &self,
        classes: Vec<String>,
        ids: Vec<String>,
        exceptions: Vec<String>,
    ) -> String {
        let ex: HashSet<String> = exceptions.into_iter().collect();
        serde_json::to_string(&self.engine.hidden_class_id_selectors(classes, ids, &ex))
            .unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blocks_and_round_trips() {
        let s = Shields::from_lists(
            vec![
                "||ads.example^\n@@||ads.example/ok.js\n##.banner-ad\nnews.example##.promo\n"
                    .into(),
                "0.0.0.0 tracker.example\n".into(),
            ],
            vec![],
            "",
        );
        assert!(s.rules >= 4);
        let d = s.decide(
            "https://ads.example/x.js",
            "https://news.example/",
            "script",
        );
        assert!(d.block);
        assert!(
            !s.decide(
                "https://ads.example/ok.js",
                "https://news.example/",
                "script"
            )
            .block
        );
        assert!(
            s.decide(
                "https://tracker.example/p",
                "https://news.example/",
                "image"
            )
            .block
        );
        assert!(
            !s.decide(
                "https://news.example/app.js",
                "https://news.example/",
                "script"
            )
            .block
        );

        let c = s.cosmetic("https://news.example/a");
        assert!(c.contains(".promo"), "{c}");
        let h = s.hidden(vec!["banner-ad".into()], vec![], vec![]);
        assert!(h.contains(".banner-ad"), "{h}");

        let restored = Shields::from_serialized(&s.serialize(), s.rules, "").unwrap();
        assert!(
            restored
                .decide("https://ads.example/y", "https://a.example/", "image")
                .block
        );
    }

    fn resources() -> String {
        use base64::Engine as _;
        let b = |t: &str| base64::engine::general_purpose::STANDARD.encode(t);
        serde_json::json!([
            {"name": "set-constant.js", "aliases": ["set.js"], "kind": {"mime": "application/javascript"},
             "content": b("function setConstant(a, b) { safeSelf(); window[a] = b; }"),
             "dependencies": ["safe-self.fn"]},
            {"name": "safe-self.fn", "kind": {"mime": "fn/javascript"},
             "content": b("function safeSelf() { return scriptletGlobals; }")},
            {"name": "trusted-set.js", "kind": {"mime": "application/javascript"},
             "content": b("function trustedSet(a) { window[a] = 1; }"), "permission": 1},
        ])
        .to_string()
    }

    #[test]
    fn scriptlets_and_trust() {
        let s = Shields::from_lists(
            vec![
                "video.example##+js(set, ads, 0)\nvideo.example##+js(trusted-set, x)\n".into(),
                "other.example##+js(trusted-set, y)\n".into(),
            ],
            vec![1, 0],
            &resources(),
        );
        assert_eq!(s.scriptlets(), 3);
        let c = s.cosmetic("https://video.example/watch");
        assert!(c.contains("setConstant"), "{c}");
        assert!(c.contains("safeSelf"), "{c}");
        assert!(
            c.contains("trustedSet"),
            "trusted list may use trusted scriptlets: {c}"
        );
        let o = s.cosmetic("https://other.example/");
        assert!(!o.contains("trustedSet"), "untrusted list must not: {o}");

        let restored = Shields::from_serialized(&s.serialize(), s.rules, &resources()).unwrap();
        assert!(restored
            .cosmetic("https://video.example/")
            .contains("setConstant"));
    }

    /// With real data: BACCHUS_SCRIPTLETS=res.json BACCHUS_LIST=filters.txt
    /// cargo test -p bacchus-adblock real_scriptlets -- --ignored
    #[test]
    #[ignore]
    fn real_scriptlets() {
        let res = std::fs::read_to_string(std::env::var("BACCHUS_SCRIPTLETS").unwrap()).unwrap();
        let list = std::fs::read_to_string(std::env::var("BACCHUS_LIST").unwrap()).unwrap();
        let s = Shields::from_lists(vec![list], vec![1], &res);
        let url =
            std::env::var("BACCHUS_URL").unwrap_or("https://www.youtube.com/watch?v=x".into());
        let c = s.cosmetic(&url);
        let v: serde_json::Value = serde_json::from_str(&c).unwrap();
        let js = v["injected_script"].as_str().unwrap();
        println!("{} scriptlets, {} bytes injected", s.scriptlets(), js.len());
        if let Ok(out) = std::env::var("BACCHUS_DUMP") {
            std::fs::write(out, js).unwrap();
        }
        let want = std::env::var("BACCHUS_EXPECT").unwrap_or("jsonPrune".into());
        assert!(
            js.contains(&want) || js.contains("json-prune"),
            "{}",
            &js[..js.len().min(400)]
        );
    }
}
