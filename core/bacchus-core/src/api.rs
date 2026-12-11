// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! JSON method dispatcher behind `bacchus_call`.

use std::sync::{Mutex, MutexGuard};

use std::path::PathBuf;

use bacchus_keyboard::{Action, Key, Keyboard};
use bacchus_lists::Lists;
use bacchus_store::{PopupRule, SavedTab, SiteSettings, Store};
use bacchus_vault::{KdfParams, NewLogin, Vault};
use serde_json::{json, Value};

#[derive(Default)]
struct State {
    store: Option<Store>,
    lists: Lists,
    lists_dir: Option<PathBuf>,
    vault: Option<(Vault, PathBuf)>,
    keyboard: Option<Keyboard>,
}

fn key_id(k: &Key) -> &'static str {
    match k {
        Key::Char(_) => "char",
        Key::Shift => "shift",
        Key::Backspace => "backspace",
        Key::Space => "space",
        Key::Enter => "enter",
        Key::ToggleSymbols => "symbols",
    }
}

fn keyboard_json(kb: &Keyboard) -> Value {
    let rows: Vec<Vec<Value>> = kb
        .rows()
        .iter()
        .map(|r| {
            r.iter()
                .map(|k| json!({"kind": key_id(k), "label": k.label(kb.shift())}))
                .collect()
        })
        .collect();
    json!({
        "rows": rows,
        "shift": format!("{:?}", kb.shift()).to_lowercase(),
        "layer": format!("{:?}", kb.layer()).to_lowercase(),
    })
}

fn save_vault(v: &Vault, path: &std::path::Path) -> Result<(), String> {
    use std::io::Write;
    let tmp = path.with_extension("tmp");
    {
        let mut f = std::fs::File::create(&tmp).map_err(err)?;
        f.write_all(&v.to_bytes()).map_err(err)?;
        f.sync_all().map_err(err)?;
    }
    std::fs::rename(&tmp, path).map_err(err)
}

fn with_vault<T>(
    f: impl FnOnce(&mut Vault, &std::path::Path) -> Result<T, String>,
) -> Result<T, String> {
    let mut g = state();
    let st = g.as_mut().expect("state initialized");
    let (v, path) = st.vault.as_mut().ok_or("vault is locked")?;
    f(v, path)
}

fn login_json(l: &bacchus_vault::Login, with_password: bool) -> Value {
    let mut j = json!({
        "id": l.id, "origin": l.origin, "username": l.username, "notes": l.notes,
        "created": l.created, "updated": l.updated,
    });
    if with_password {
        j["password"] = json!(l.password);
    }
    j
}

fn new_login(a: &Value) -> Result<NewLogin, String> {
    Ok(NewLogin {
        origin: s(a, "origin")?.to_string(),
        username: a
            .get("username")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        password: s(a, "password")?.to_string(),
        notes: a
            .get("notes")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
    })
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
        "store.tabs" => with_store(|st| Ok(json!(st.tabs()))),
        "store.set_open_tabs" => with_store(|st| {
            let open: Vec<SavedTab> =
                serde_json::from_value(a.get("open").cloned().unwrap_or(json!([]))).map_err(err)?;
            let selected = a.get("selected").and_then(Value::as_u64).unwrap_or(0) as usize;
            st.set_open_tabs(open, selected)
                .map(|_| Value::Null)
                .map_err(err)
        }),
        "store.add_closed_tab" => with_store(|st| {
            let tab: SavedTab =
                serde_json::from_value(a.get("tab").cloned().unwrap_or(Value::Null))
                    .map_err(err)?;
            st.add_closed_tab(tab).map(|_| Value::Null).map_err(err)
        }),
        "store.take_closed_tab" => with_store(|st| {
            st.take_closed_tab(u(a, "index")? as usize)
                .map(|t| json!(t))
                .map_err(err)
        }),
        "store.clear_tabs" => with_store(|st| st.clear_tabs().map(|_| Value::Null).map_err(err)),
        "store.clear_closed_tabs" => {
            with_store(|st| st.clear_closed_tabs().map(|_| Value::Null).map_err(err))
        }
        "store.wipe" => with_store(|st| st.wipe().map(|_| Value::Null).map_err(err)),
        "store.suggest" => with_store(|st| {
            let limit = a.get("limit").and_then(Value::as_u64).unwrap_or(5) as usize;
            Ok(json!(st.suggest(s(a, "input")?, limit.min(20))))
        }),
        "store.complete" => with_store(|st| Ok(json!(st.complete(s(a, "input")?)))),
        "store.top_sites" => with_store(|st| {
            let limit = a.get("limit").and_then(Value::as_u64).unwrap_or(8) as usize;
            Ok(json!(st.top_sites(limit.min(40))))
        }),
        "store.pin_tile" => with_store(|st| {
            let title = a.get("title").and_then(Value::as_str).unwrap_or("");
            let index = a.get("index").and_then(Value::as_u64).map(|i| i as usize);
            st.pin_tile(s(a, "url")?, title, index)
                .map(|_| Value::Null)
                .map_err(err)
        }),
        "store.unpin_tile" => with_store(|st| {
            st.unpin_tile(s(a, "url")?)
                .map(|_| Value::Null)
                .map_err(err)
        }),
        "store.remove_tile" => with_store(|st| {
            st.remove_tile(s(a, "url")?)
                .map(|_| Value::Null)
                .map_err(err)
        }),
        "store.restore_tiles" => {
            with_store(|st| st.restore_tiles().map(|_| Value::Null).map_err(err))
        }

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
        "vault.status" => {
            let path = PathBuf::from(s(a, "path")?);
            let g = state();
            let st = g.as_ref().expect("state");
            Ok(json!({
                "exists": path.exists(),
                "unlocked": st.vault.as_ref().is_some_and(|(_, p)| *p == path),
                "count": st.vault.as_ref().map(|(v, _)| v.logins().len()).unwrap_or(0),
            }))
        }
        "vault.create" => {
            let path = PathBuf::from(s(a, "path")?);
            if path.exists() {
                return Err("a vault already exists".into());
            }
            let pw = s(a, "password")?;
            if pw.chars().count() < 8 {
                return Err("master password must be at least 8 characters".into());
            }
            let v = Vault::create(pw.as_bytes(), KdfParams::DEFAULT).map_err(err)?;
            save_vault(&v, &path)?;
            state().as_mut().expect("state").vault = Some((v, path));
            Ok(Value::Null)
        }
        "vault.unlock" | "vault.unlock_kek" => {
            let path = PathBuf::from(s(a, "path")?);
            let file = std::fs::read(&path).map_err(err)?;
            let v = if method == "vault.unlock" {
                Vault::unlock(&file, s(a, "password")?.as_bytes())
            } else {
                let kek = zeroize::Zeroizing::new(hex_decode(s(a, "kek")?)?);
                Vault::unlock_with_kek(&file, &kek)
            }
            .map_err(err)?;
            let n = v.logins().len();
            state().as_mut().expect("state").vault = Some((v, path));
            Ok(json!(n))
        }
        "vault.lock" => {
            state().as_mut().expect("state").vault = None;
            Ok(Value::Null)
        }
        "vault.kek" => with_vault(|v, _| Ok(json!(hex_encode(v.kek().as_ref())))),
        "vault.list" => with_vault(|v, _| {
            let q = opt_s(a, "search").map(str::to_lowercase);
            let mut out: Vec<Value> = v
                .logins()
                .iter()
                .filter(|l| {
                    q.as_ref().is_none_or(|q| {
                        l.origin.to_lowercase().contains(q) || l.username.to_lowercase().contains(q)
                    })
                })
                .map(|l| login_json(l, false))
                .collect();
            out.sort_by(|x, y| x["origin"].as_str().cmp(&y["origin"].as_str()));
            Ok(json!(out))
        }),
        "vault.get" => with_vault(|v, _| {
            let id = u(a, "id")?;
            v.logins()
                .iter()
                .find(|l| l.id == id)
                .map(|l| login_json(l, true))
                .ok_or_else(|| "entry not found".to_string())
        }),
        "vault.find" => with_vault(|v, _| {
            Ok(json!(v
                .find_for_origin(s(a, "origin")?)
                .into_iter()
                .map(|l| login_json(l, true))
                .collect::<Vec<_>>()))
        }),
        "vault.findDomain" => with_vault(|v, _| {
            Ok(json!(v
                .find_for_domain(s(a, "domain")?)
                .into_iter()
                .map(|l| login_json(l, true))
                .collect::<Vec<_>>()))
        }),
        "vault.add" => with_vault(|v, p| {
            let id = v.add(new_login(a)?);
            save_vault(v, p)?;
            Ok(json!(id))
        }),
        "vault.update" => with_vault(|v, p| {
            v.update(u(a, "id")?, new_login(a)?).map_err(err)?;
            save_vault(v, p).map(|_| Value::Null)
        }),
        "vault.remove" => with_vault(|v, p| {
            v.remove(u(a, "id")?).map_err(err)?;
            save_vault(v, p).map(|_| Value::Null)
        }),
        "vault.change_password" => with_vault(|v, p| {
            let file = std::fs::read(p).map_err(err)?;
            Vault::unlock(&file, s(a, "old")?.as_bytes())
                .map_err(|_| "current password is wrong")?;
            let new = s(a, "new")?;
            if new.chars().count() < 8 {
                return Err("master password must be at least 8 characters".into());
            }
            v.change_password(new.as_bytes(), KdfParams::DEFAULT)
                .map_err(err)?;
            save_vault(v, p).map(|_| Value::Null)
        }),
        "vault.export_encrypted" => with_vault(|v, _| {
            let pw = s(a, "password")?;
            if pw.chars().count() < 8 {
                return Err("export password must be at least 8 characters".into());
            }
            let bytes = v
                .export_encrypted(pw.as_bytes(), KdfParams::DEFAULT)
                .map_err(err)?;
            Ok(json!(hex_encode(&bytes)))
        }),
        "vault.import_encrypted" => with_vault(|v, p| {
            let bytes = hex_decode(s(a, "data")?)?;
            let other = Vault::unlock(&bytes, s(a, "password")?.as_bytes()).map_err(err)?;
            let n = v.merge_from(&other);
            save_vault(v, p)?;
            Ok(json!(n))
        }),
        "vault.export_csv" => with_vault(|v, _| Ok(json!(bacchus_vault::export_csv(v).as_str()))),
        "vault.import_csv" => with_vault(|v, p| {
            let n = bacchus_vault::import_csv(v, s(a, "text")?).map_err(err)?;
            save_vault(v, p)?;
            Ok(json!(n))
        }),
        "vault.wipe" => {
            let path = PathBuf::from(s(a, "path")?);
            state().as_mut().expect("state").vault = None;
            if path.exists() {
                std::fs::remove_file(&path).map_err(err)?;
            }
            Ok(Value::Null)
        }
        // In-memory crypto checks for the in-app self-test; touches no files
        // and not the open vault.
        "vault.selftest" => {
            let kdf = KdfParams {
                m_kib: 1024,
                t: 1,
                p: 1,
            };
            let mut v = Vault::create(b"correct horse", kdf).map_err(err)?;
            v.add(NewLogin {
                origin: "https://example.com".into(),
                username: "u".into(),
                password: "secret-pw".into(),
                notes: String::new(),
            });
            let bytes = v.to_bytes();
            let plain_leak = bytes.windows(9).any(|w| w == b"secret-pw");
            let round_trip = Vault::unlock(&bytes, b"correct horse")
                .map(|w| w.logins().len() == 1 && w.logins()[0].password == "secret-pw")
                .unwrap_or(false);
            let wrong_rejected = Vault::unlock(&bytes, b"wrong").is_err();
            let mut tampered = bytes.clone();
            let last = tampered.len() - 1;
            tampered[last] ^= 1;
            let tamper_rejected = Vault::unlock(&tampered, b"correct horse").is_err();
            let h = bacchus_vault::hash_pin("2468");
            let pin_ok =
                bacchus_vault::verify_pin(&h, "2468") && !bacchus_vault::verify_pin(&h, "2469");
            Ok(json!({
                "encrypted": !plain_leak,
                "round_trip": round_trip,
                "wrong_password_rejected": wrong_rejected,
                "tamper_rejected": tamper_rejected,
                "pin_hash": pin_ok,
                "kdf_default": format!("argon2id m={} KiB t={} p={}", KdfParams::DEFAULT.m_kib, KdfParams::DEFAULT.t, KdfParams::DEFAULT.p),
            }))
        }
        // On-screen keyboard (docs/PLAN.md 3.9). Keys are addressed by row and
        // column of the last layout returned.
        "keyboard.reset" => {
            let kb = match opt_s(a, "mode") {
                Some("pin") => Keyboard::pin(),
                _ => Keyboard::text(),
            };
            let j = keyboard_json(&kb);
            state().as_mut().expect("state").keyboard = Some(kb);
            Ok(j)
        }
        "keyboard.layout" => {
            let mut g = state();
            let st = g.as_mut().expect("state");
            Ok(keyboard_json(
                st.keyboard.get_or_insert_with(Keyboard::text),
            ))
        }
        "keyboard.press" => {
            let (r, c) = (u(a, "row")? as usize, u(a, "col")? as usize);
            let mut g = state();
            let st = g.as_mut().expect("state");
            let kb = st.keyboard.get_or_insert_with(Keyboard::text);
            let key = kb
                .rows()
                .get(r)
                .and_then(|row| row.get(c).cloned())
                .ok_or("no such key")?;
            let action = match kb.press(&key) {
                Action::Insert(t) => json!({"action": "insert", "text": t}),
                Action::DeleteBackward => json!({"action": "delete"}),
                Action::Submit => json!({"action": "submit"}),
                Action::Redraw => json!({"action": "redraw"}),
                Action::SecretLen(n) => json!({"action": "secret", "len": n}),
            };
            Ok(json!({"result": action, "layout": keyboard_json(kb)}))
        }
        "pin.hash" => Ok(json!(bacchus_vault::hash_pin(s(a, "pin")?))),
        "pin.verify" => Ok(json!(bacchus_vault::verify_pin(
            s(a, "stored")?,
            s(a, "pin")?
        ))),
        "password.generate" => Ok(json!(bacchus_vault::generate_password(
            a.get("length").and_then(Value::as_u64).unwrap_or(20) as usize,
            a.get("symbols").and_then(Value::as_bool).unwrap_or(true),
        )
        .as_str())),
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
