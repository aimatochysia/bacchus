// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! JSON method dispatcher behind `bacchus_call`.

use std::sync::{Mutex, MutexGuard};

use std::path::PathBuf;

use bacchus_lists::Lists;
use bacchus_store::{PopupRule, SiteSettings, Store};
use serde_json::{json, Value};

#[derive(Default)]
struct State {
    store: Option<Store>,
    lists: Lists,
    lists_dir: Option<PathBuf>,
}

static STATE: Mutex<Option<State>> = Mutex::new(None);

fn state() -> MutexGuard<'static, Option<State>> {
    let mut g = STATE.lock().unwrap_or_else(|p| p.into_inner());
    if g.is_none() {
        *g = Some(State::default());
    }
    g
}

type R = Result<Value, String>;

fn s<'a>(a: &'a Value, k: &str) -> Result<&'a str, String> {
    a.get(k)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("missing string argument '{k}'"))
}
fn opt_s<'a>(a: &'a Value, k: &str) -> Option<&'a str> {
    a.get(k).and_then(Value::as_str).filter(|v| !v.is_empty())
}
fn u(a: &Value, k: &str) -> Result<u64, String> {
    a.get(k)
        .and_then(Value::as_u64)
        .ok_or_else(|| format!("missing number argument '{k}'"))
}
fn hex_decode(h: &str) -> Result<Vec<u8>, String> {
    if !h.len().is_multiple_of(2) {
        return Err("bad hex".into());
    }
    (0..h.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&h[i..i + 2], 16).map_err(|_| "bad hex".to_string()))
        .collect()
}
fn hex_encode(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}
fn err<E: std::fmt::Display>(e: E) -> String {
    e.to_string()
}

/// Dispatches one call. Always returns a JSON object string.
pub fn call(method: &str, args: &str) -> String {
    let a: Value = if args.trim().is_empty() {
        Value::Null
    } else {
        match serde_json::from_str(args) {
            Ok(v) => v,
            Err(e) => return json!({"err": format!("bad arguments: {e}")}).to_string(),
        }
    };
    let out = dispatch(method, &a);
    match out {
        Ok(v) => json!({ "ok": v }),
        Err(e) => json!({ "err": e }),
    }
    .to_string()
}

fn with_store<T>(f: impl FnOnce(&mut Store) -> Result<T, String>) -> Result<T, String> {
    let mut g = state();
    let st = g.as_mut().expect("state initialized");
    let store = st.store.as_mut().ok_or("store is not open")?;
    f(store)
}

fn dispatch(method: &str, a: &Value) -> R {
    match method {
        "core.version" => Ok(json!(crate::core_version())),
        "core.new_key" => {
            let k = zeroize::Zeroizing::new(bacchus_store::new_key());
            Ok(json!(hex_encode(k.as_ref())))
        }

        // ---------- store ----------
        "store.open" => {
            let key = zeroize::Zeroizing::new(hex_decode(s(a, "key")?)?);
            let store = Store::open(s(a, "path")?, &key).map_err(err)?;
            state().as_mut().expect("state").store = Some(store);
            Ok(Value::Null)
        }
        "store.close" => {
            state().as_mut().expect("state").store = None;
            Ok(Value::Null)
        }
        "store.visit" => with_store(|st| {
            st.record_visit(
                s(a, "url")?,
                opt_s(a, "title").unwrap_or(""),
                opt_s(a, "query"),
            )
            .map(|id| json!(id))
            .map_err(err)
        }),
        "store.history" => with_store(|st| {
            let limit = a.get("limit").and_then(Value::as_u64).unwrap_or(500) as usize;
            Ok(json!(st.history(opt_s(a, "search"), limit)))
        }),
        "store.delete_visit" => with_store(|st| {
            st.delete_visit(u(a, "id")?)
                .map(|_| Value::Null)
                .map_err(err)
        }),
        "store.prune_history" => with_store(|st| {
            st.prune_history(u(a, "days")?)
                .map(|n| json!(n))
                .map_err(err)
        }),
        "store.clear_history" => {
            with_store(|st| st.clear_history().map(|_| Value::Null).map_err(err))
        }
        "store.add_bookmark" => with_store(|st| {
            st.add_bookmark(
                s(a, "url")?,
                opt_s(a, "title").unwrap_or(""),
                opt_s(a, "query"),
            )
            .map(|id| json!(id))
            .map_err(err)
        }),
        "store.rename_bookmark" => with_store(|st| {
            st.rename_bookmark(u(a, "id")?, s(a, "title")?)
                .map(|_| Value::Null)
                .map_err(err)
        }),
        "store.remove_bookmark" => with_store(|st| {
            st.remove_bookmark(u(a, "id")?)
                .map(|_| Value::Null)
                .map_err(err)
        }),
        "store.bookmarks" => with_store(|st| Ok(json!(st.bookmarks()))),
        "store.find_bookmark" => with_store(|st| Ok(json!(st.find_bookmark(s(a, "url")?)))),
        "store.clear_bookmarks" => {
            with_store(|st| st.clear_bookmarks().map(|_| Value::Null).map_err(err))
        }
        "store.export_bookmarks_html" => {
            with_store(|st| Ok(json!(bacchus_store::export_bookmarks_html(st.bookmarks()))))
        }
        "store.import_bookmarks_html" => with_store(|st| {
            st.import_bookmarks_html(s(a, "html")?)
                .map(|n| json!(n))
                .map_err(err)
        }),
        "store.settings" => with_store(|st| Ok(json!(st.settings()))),
        "store.set_setting" => with_store(|st| {
            st.set_setting(s(a, "key")?, opt_s(a, "value"))
                .map(|_| Value::Null)
                .map_err(err)
        }),
        "store.site" => with_store(|st| Ok(json!(st.site(s(a, "site")?)))),
        "store.sites" => with_store(|st| Ok(json!(st.sites()))),
        "store.set_site" => with_store(|st| {
            let settings: SiteSettings =
                serde_json::from_value(a.get("settings").cloned().unwrap_or(Value::Null))
                    .map_err(err)?;
            st.set_site(s(a, "site")?, settings)
                .map(|_| Value::Null)
                .map_err(err)
        }),
        "store.set_popup_rule" => with_store(|st| {
            let site = s(a, "site")?;
            let rule: PopupRule =
                serde_json::from_value(a.get("rule").cloned().unwrap_or(Value::Null))
                    .map_err(err)?;
            let mut cur = st.site(site);
            cur.popups = rule;
            st.set_site(site, cur).map(|_| Value::Null).map_err(err)
        }),
        "store.clear_sites" => with_store(|st| st.clear_sites().map(|_| Value::Null).map_err(err)),
        "store.wipe" => with_store(|st| st.wipe().map(|_| Value::Null).map_err(err)),

        "lists.load" => {
            let dir = PathBuf::from(s(a, "dir")?);
            let mut g = state();
            let st = g.as_mut().expect("state initialized");
            st.lists = Lists::load(&dir);
            st.lists_dir = Some(dir);
            Ok(json!(st.lists.counts()))
        }
        "lists.update" => {
            let mut g = state();
            let st = g.as_mut().expect("state initialized");
            let dir = st.lists_dir.clone().ok_or("lists are not loaded")?;
            st.lists
                .update(&dir, s(a, "name")?, s(a, "text")?)
                .map(|c| json!(c))
                .map_err(err)
        }
        "lists.counts" => Ok(json!(state().as_ref().expect("state").lists.counts())),
        "lists.check_url" => {
            let url = s(a, "url")?;
            Ok(json!(state().as_ref().expect("state").lists.check_url(url)))
        }
        "lists.check_hash" => {
            let h = s(a, "sha256")?;
            Ok(json!(state().as_ref().expect("state").lists.check_hash(h)))
        }
        "files.assess" => Ok(json!(bacchus_lists::assess_file(
            s(a, "name")?,
            opt_s(a, "mime").unwrap_or("")
        ))),

        _ => Err(format!("unknown method '{method}'")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ok(method: &str, args: Value) -> Value {
        let out: Value = serde_json::from_str(&call(method, &args.to_string())).unwrap();
        assert!(out.get("err").is_none(), "{method} failed: {out}");
        out["ok"].clone()
    }

    #[test]
    fn store_round_trip_through_json_api() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("s.bin");
        let key = ok("core.new_key", Value::Null);
        assert_eq!(key.as_str().unwrap().len(), 64);
        ok("store.open", json!({"path": path, "key": key}));
        ok(
            "store.visit",
            json!({"url": "https://www.startpage.com/sp/search", "title": "Startpage", "query": "cake"}),
        );
        let h = ok("store.history", json!({"search": "cake"}));
        assert_eq!(h[0]["query"], "cake");
        let id = ok(
            "store.add_bookmark",
            json!({"url": "https://a.com/", "title": "A"}),
        );
        assert!(id.as_u64().unwrap() > 0);
        ok(
            "store.set_popup_rule",
            json!({"site": "https://a.com", "rule": "allow"}),
        );
        assert_eq!(
            ok("store.site", json!({"site": "https://a.com"}))["popups"],
            "allow"
        );
        ok("store.close", Value::Null);

        let ld = tempfile::tempdir().unwrap();
        ok("lists.load", json!({"dir": ld.path()}));
        ok(
            "lists.update",
            json!({"name": "phishing", "text": "evil.example\n"}),
        );
        assert_eq!(
            ok("lists.check_url", json!({"url": "https://x.evil.example/"}))["threat"],
            "phishing"
        );
        assert_eq!(
            ok("lists.check_url", json!({"url": "https://good.example/"})),
            Value::Null
        );
        assert_eq!(
            ok("files.assess", json!({"name": "a.apk", "mime": ""})),
            json!(["executable"])
        );

        let e: Value = serde_json::from_str(&call("store.history", "{}")).unwrap();
        assert_eq!(e["err"], "store is not open");
        let e: Value = serde_json::from_str(&call("nope", "")).unwrap();
        assert!(e["err"].as_str().unwrap().contains("unknown method"));
        let e: Value = serde_json::from_str(&call("store.open", "{bad")).unwrap();
        assert!(e["err"].as_str().unwrap().contains("bad arguments"));
    }
}
