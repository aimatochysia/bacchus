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
use adblock::Engine;
use serde::Serialize;
use wasm_bindgen::prelude::*;

#[wasm_bindgen]
pub struct Shields {
    engine: Engine,
    rules: usize,
}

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
    #[wasm_bindgen(js_name = fromLists)]
    pub fn from_lists(lists: Vec<String>) -> Shields {
        let mut set = FilterSet::new(false);
        let mut rules = 0;
        for text in lists {
            let text = normalize_list(text);
            rules += text
                .lines()
                .map(str::trim)
                .filter(|l| {
                    !l.is_empty() && !l.starts_with('!') && !l.starts_with('#') || l.contains("##")
                })
                .count();
            set.add_filter_list(text, ParseOptions::default());
        }
        Shields {
            engine: Engine::new_with_filter_set(set),
            rules,
        }
    }

    /// Restores an engine saved with [Shields::serialize].
    #[wasm_bindgen(js_name = fromSerialized)]
    pub fn from_serialized(bytes: &[u8], rules: usize) -> Result<Shields, JsError> {
        let mut engine = Engine::default();
        engine
            .deserialize(bytes)
            .map_err(|e| JsError::new(&format!("{e:?}")))?;
        Ok(Shields { engine, rules })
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
        let s = Shields::from_lists(vec![
            "||ads.example^\n@@||ads.example/ok.js\n##.banner-ad\nnews.example##.promo\n".into(),
            "0.0.0.0 tracker.example\n".into(),
        ]);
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

        let restored = Shields::from_serialized(&s.serialize(), s.rules).unwrap();
        assert!(
            restored
                .decide("https://ads.example/y", "https://a.example/", "image")
                .block
        );
    }
}
