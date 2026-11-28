// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! Encrypted local store for history, bookmarks, settings and per-site
//! settings (docs/PLAN.md sections 3.6, 3.7).
//!
//! The whole store is one file encrypted with XChaCha20-Poly1305 under a
//! random 256-bit key. The key is generated on the device and wrapped by the
//! Android Keystore (or by the vault key when "lock history with the vault" is
//! on); this crate only ever sees the raw key.
//!
//! ```text
//! magic  4  b"BCHS"
//! ver    1  1
//! nonce 24
//! data   …  JSON + tag (header authenticated as associated data)
//! ```
//!
//! Every change is written immediately with an atomic temp-file + rename.

mod bookmarks_html;
pub mod frecency;

use std::collections::BTreeMap;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

pub use bookmarks_html::{export_bookmarks_html, parse_bookmarks_html};
pub use frecency::{NewTabPage, Suggestion, Tile};

const MAGIC: &[u8; 4] = b"BCHS";
const VERSION: u8 = 1;
const NONCE_LEN: usize = 24;
pub const KEY_LEN: usize = 32;

#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error("not a Bacchus store file")]
    BadFormat,
    #[error("wrong key or corrupted store")]
    Decrypt,
    #[error("key must be {KEY_LEN} bytes")]
    BadKey,
    #[error("not found")]
    NotFound,
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
}

/// One history entry. Startpage searches carry the query, because their URL
/// never does (POST search, PLAN.md 3.6).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Visit {
    pub id: u64,
    pub url: String,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub query: Option<String>,
    /// Unix seconds.
    pub time: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Bookmark {
    pub id: u64,
    pub url: String,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub query: Option<String>,
    pub added: u64,
}

/// Remembered popup decision for a site (PLAN.md 3.2).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum PopupRule {
    #[default]
    Ask,
    Allow,
    Block,
}

/// Per-site overrides, keyed by site (scheme + registrable host).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct SiteSettings {
    #[serde(default)]
    pub popups: PopupRule,
    /// Shields (ad/tracker blocking) turned off for this site.
    #[serde(default)]
    pub shields_off: bool,
    /// Dark mode override: None = follow global setting.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dark_mode: Option<bool>,
    /// Strict fingerprinting relaxed for this site.
    #[serde(default)]
    pub relax_fingerprinting: bool,
    /// Show cookie banners (cosmetic hiding off) on this site.
    #[serde(default)]
    pub show_cookie_banners: bool,
    /// Page zoom in percent, kept per main domain (None = 100 %).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub zoom: Option<u16>,
    /// Desktop site, kept per main domain (None = follow the app setting).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub desktop: Option<bool>,
}

impl SiteSettings {
    fn is_default(&self) -> bool {
        self == &SiteSettings::default()
    }
}

/// A normal (never private) tab, for session restore and recently closed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct SavedTab {
    pub url: String,
    #[serde(default)]
    pub title: String,
    /// The engine's session state (back/forward history, scroll), opaque.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub state: String,
    /// Unix seconds when it was closed (recently closed tabs only).
    #[serde(default, skip_serializing_if = "is_zero")]
    pub closed: u64,
}

fn is_zero(v: &u64) -> bool {
    *v == 0
}

/// Open tabs (as last saved) and recently closed tabs, newest first.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct Tabs {
    #[serde(default)]
    pub open: Vec<SavedTab>,
    #[serde(default)]
    pub selected: usize,
    #[serde(default)]
    pub closed: Vec<SavedTab>,
}

/// How many recently closed tabs are kept.
pub const MAX_CLOSED_TABS: usize = 25;

#[derive(Debug, Default, Serialize, Deserialize)]
struct Data {
    next_id: u64,
    history: Vec<Visit>,
    bookmarks: Vec<Bookmark>,
    settings: BTreeMap<String, String>,
    sites: BTreeMap<String, SiteSettings>,
    #[serde(default)]
    tabs: Tabs,
    #[serde(default)]
    new_tab: NewTabPage,
}

pub struct Store {
    path: PathBuf,
    key: Zeroizing<[u8; KEY_LEN]>,
    data: Data,
}

fn now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// Generates a fresh random store key.
pub fn new_key() -> [u8; KEY_LEN] {
    let mut k = [0u8; KEY_LEN];
    OsRng.fill_bytes(&mut k);
    k
}

impl Store {
    /// Opens the store at `path`, creating an empty one if the file doesn't exist.
    pub fn open(path: impl AsRef<Path>, key: &[u8]) -> Result<Store, StoreError> {
        let key: [u8; KEY_LEN] = key.try_into().map_err(|_| StoreError::BadKey)?;
        let key = Zeroizing::new(key);
        let path = path.as_ref().to_path_buf();
        let data = match fs::read(&path) {
            Ok(bytes) => decrypt(&key, &bytes)?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Data {
                next_id: 1,
                ..Data::default()
            },
            Err(e) => return Err(e.into()),
        };
        Ok(Store { path, key, data })
    }

    fn save(&self) -> Result<(), StoreError> {
        let json = Zeroizing::new(serde_json::to_vec(&self.data).expect("store serializes"));
        let mut nonce = [0u8; NONCE_LEN];
        OsRng.fill_bytes(&mut nonce);
        let mut header = Vec::with_capacity(5);
        header.extend_from_slice(MAGIC);
        header.push(VERSION);
        let ct = XChaCha20Poly1305::new(self.key.as_ref().into())
            .encrypt(
                XNonce::from_slice(&nonce),
                Payload {
                    msg: &json,
                    aad: &header,
                },
            )
            .expect("encryption of in-memory data");
        let mut out = header;
        out.extend_from_slice(&nonce);
        out.extend_from_slice(&ct);

        let tmp = self.path.with_extension("tmp");
        {
            let mut f = fs::File::create(&tmp)?;
            f.write_all(&out)?;
            f.sync_all()?;
        }
        fs::rename(&tmp, &self.path)?;
        Ok(())
    }

    fn next_id(&mut self) -> u64 {
        let id = self.data.next_id.max(1);
        self.data.next_id = id + 1;
        id
    }

    // ---------- history ----------

    /// Records a visit. Visiting the same URL (and query) again within 30
    /// minutes updates the existing entry instead of adding a duplicate.
    pub fn record_visit(
        &mut self,
        url: &str,
        title: &str,
        query: Option<&str>,
    ) -> Result<u64, StoreError> {
        let t = now();
        if let Some(v) = self.data.history.iter_mut().rev().take(50).find(|v| {
            v.url == url && v.query.as_deref() == query && t.saturating_sub(v.time) < 1800
        }) {
            v.time = t;
            if !title.is_empty() {
                v.title = title.to_string();
            }
            let id = v.id;
            self.save()?;
            return Ok(id);
        }
        let id = self.next_id();
        self.data.history.push(Visit {
            id,
            url: url.to_string(),
            title: title.to_string(),
            query: query.map(str::to_string),
            time: t,
        });
        self.save()?;
        Ok(id)
    }

    /// Newest first. `search` matches URL, title or query, case-insensitively.
    pub fn history(&self, search: Option<&str>, limit: usize) -> Vec<Visit> {
        let needle = search.map(|s| s.to_lowercase()).filter(|s| !s.is_empty());
        self.data
            .history
            .iter()
            .rev()
            .filter(|v| match &needle {
                None => true,
                Some(n) => {
                    v.url.to_lowercase().contains(n)
                        || v.title.to_lowercase().contains(n)
                        || v.query
                            .as_deref()
                            .is_some_and(|q| q.to_lowercase().contains(n))
                }
            })
            .take(limit)
            .cloned()
            .collect()
    }

    pub fn delete_visit(&mut self, id: u64) -> Result<(), StoreError> {
        let before = self.data.history.len();
        self.data.history.retain(|v| v.id != id);
        if self.data.history.len() == before {
            return Err(StoreError::NotFound);
        }
        self.save()
    }

    /// Removes visits older than `days` days. Returns how many were removed.
    pub fn prune_history(&mut self, days: u64) -> Result<usize, StoreError> {
        let cutoff = now().saturating_sub(days * 86_400);
        let before = self.data.history.len();
        self.data.history.retain(|v| v.time >= cutoff);
        let removed = before - self.data.history.len();
        if removed > 0 {
            self.save()?;
        }
        Ok(removed)
    }

    pub fn clear_history(&mut self) -> Result<(), StoreError> {
        self.data.history.clear();
        // The removed tiles name sites you visited.
        self.data.new_tab.hidden.clear();
        self.save()
    }

    // ---------- suggestions and the new tab page ----------

    /// Address-bar suggestions from history and bookmarks, by frecency.
    pub fn suggest(&self, input: &str, limit: usize) -> Vec<Suggestion> {
        frecency::suggest(
            &self.data.history,
            &self.data.bookmarks,
            input,
            limit,
            now(),
        )
    }

    /// Inline completion for the address bar ("y" → "youtube.com").
    pub fn complete(&self, input: &str) -> Option<String> {
        frecency::complete(&self.data.history, &self.data.bookmarks, input, now())
    }

    /// Tiles for the new tab page.
    pub fn top_sites(&self, limit: usize) -> Vec<Tile> {
        frecency::top_sites(
            &self.data.history,
            &self.data.bookmarks,
            &self.data.new_tab,
            limit,
            now(),
        )
    }

    /// Pins a tile, at `index` among the pinned ones (or last). Pinning a
    /// pinned tile moves it.
    pub fn pin_tile(
        &mut self,
        url: &str,
        title: &str,
        index: Option<usize>,
    ) -> Result<(), StoreError> {
        let ntp = &mut self.data.new_tab;
        let s = frecency::site(url);
        ntp.pinned.retain(|t| frecency::site(&t.url) != s);
        ntp.hidden.retain(|h| *h != s);
        let at = index.unwrap_or(ntp.pinned.len()).min(ntp.pinned.len());
        ntp.pinned.insert(
            at,
            Tile {
                url: url.to_string(),
                title: title.to_string(),
                pinned: true,
            },
        );
        self.save()
    }

    pub fn unpin_tile(&mut self, url: &str) -> Result<(), StoreError> {
        let s = frecency::site(url);
        self.data
            .new_tab
            .pinned
            .retain(|t| frecency::site(&t.url) != s);
        self.save()
    }

    /// Removes a tile: unpins it and keeps its site out of the tiles.
    pub fn remove_tile(&mut self, url: &str) -> Result<(), StoreError> {
        let s = frecency::site(url);
        let ntp = &mut self.data.new_tab;
        ntp.pinned.retain(|t| frecency::site(&t.url) != s);
        if !s.is_empty() && !ntp.hidden.contains(&s) {
            ntp.hidden.push(s);
        }
        self.save()
    }

    /// Brings back every removed tile.
    pub fn restore_tiles(&mut self) -> Result<(), StoreError> {
        self.data.new_tab.hidden.clear();
        self.save()
    }

    // ---------- bookmarks ----------

    pub fn add_bookmark(
        &mut self,
        url: &str,
        title: &str,
        query: Option<&str>,
    ) -> Result<u64, StoreError> {
        if let Some(b) = self
            .data
            .bookmarks
            .iter()
            .find(|b| b.url == url && b.query.as_deref() == query)
        {
            return Ok(b.id);
        }
        let id = self.next_id();
        self.data.bookmarks.push(Bookmark {
            id,
            url: url.to_string(),
            title: title.to_string(),
            query: query.map(str::to_string),
            added: now(),
        });
        self.save()?;
        Ok(id)
    }

    pub fn rename_bookmark(&mut self, id: u64, title: &str) -> Result<(), StoreError> {
        let b = self
            .data
            .bookmarks
            .iter_mut()
            .find(|b| b.id == id)
            .ok_or(StoreError::NotFound)?;
        b.title = title.to_string();
        self.save()
    }

    pub fn remove_bookmark(&mut self, id: u64) -> Result<(), StoreError> {
        let before = self.data.bookmarks.len();
        self.data.bookmarks.retain(|b| b.id != id);
        if self.data.bookmarks.len() == before {
            return Err(StoreError::NotFound);
        }
        self.save()
    }

    pub fn bookmarks(&self) -> &[Bookmark] {
        &self.data.bookmarks
    }

    pub fn find_bookmark(&self, url: &str) -> Option<&Bookmark> {
        self.data.bookmarks.iter().find(|b| b.url == url)
    }

    pub fn clear_bookmarks(&mut self) -> Result<(), StoreError> {
        self.data.bookmarks.clear();
        // Pinned tiles are kept like bookmarks, and go with them.
        self.data.new_tab.pinned.clear();
        self.save()
    }

    /// Imports bookmarks from a Netscape bookmarks HTML file (Firefox/Chrome
    /// export). Returns how many were added.
    pub fn import_bookmarks_html(&mut self, html: &str) -> Result<usize, StoreError> {
        let mut added = 0;
        for (url, title) in parse_bookmarks_html(html) {
            if self.find_bookmark(&url).is_none() {
                let id = self.next_id();
                self.data.bookmarks.push(Bookmark {
                    id,
                    url,
                    title,
                    query: None,
                    added: now(),
                });
                added += 1;
            }
        }
        if added > 0 {
            self.save()?;
        }
        Ok(added)
    }

    // ---------- settings ----------

    pub fn setting(&self, key: &str) -> Option<&str> {
        self.data.settings.get(key).map(String::as_str)
    }

    pub fn settings(&self) -> &BTreeMap<String, String> {
        &self.data.settings
    }

    pub fn set_setting(&mut self, key: &str, value: Option<&str>) -> Result<(), StoreError> {
        match value {
            Some(v) => self.data.settings.insert(key.to_string(), v.to_string()),
            None => self.data.settings.remove(key),
        };
        self.save()
    }

    // ---------- per-site settings ----------

    pub fn site(&self, site: &str) -> SiteSettings {
        self.data.sites.get(site).cloned().unwrap_or_default()
    }

    pub fn sites(&self) -> &BTreeMap<String, SiteSettings> {
        &self.data.sites
    }

    /// Stores `settings` for `site`; storing the defaults forgets the site.
    pub fn set_site(&mut self, site: &str, settings: SiteSettings) -> Result<(), StoreError> {
        if settings.is_default() {
            self.data.sites.remove(site);
        } else {
            self.data.sites.insert(site.to_string(), settings);
        }
        self.save()
    }

    pub fn clear_sites(&mut self) -> Result<(), StoreError> {
        self.data.sites.clear();
        self.save()
    }

    // ---------- tabs ----------

    pub fn tabs(&self) -> &Tabs {
        &self.data.tabs
    }

    /// Replaces the saved open tabs (session restore).
    pub fn set_open_tabs(
        &mut self,
        open: Vec<SavedTab>,
        selected: usize,
    ) -> Result<(), StoreError> {
        let selected = selected.min(open.len().saturating_sub(1));
        if self.data.tabs.open == open && self.data.tabs.selected == selected {
            return Ok(());
        }
        self.data.tabs.open = open;
        self.data.tabs.selected = selected;
        self.save()
    }

    /// Remembers a closed tab, newest first, keeping [MAX_CLOSED_TABS].
    pub fn add_closed_tab(&mut self, mut tab: SavedTab) -> Result<(), StoreError> {
        if tab.closed == 0 {
            tab.closed = now();
        }
        self.data.tabs.closed.insert(0, tab);
        self.data.tabs.closed.truncate(MAX_CLOSED_TABS);
        self.save()
    }

    /// Takes closed tab `index` (0 = most recent) off the list, to reopen it.
    pub fn take_closed_tab(&mut self, index: usize) -> Result<SavedTab, StoreError> {
        if index >= self.data.tabs.closed.len() {
            return Err(StoreError::NotFound);
        }
        let t = self.data.tabs.closed.remove(index);
        self.save()?;
        Ok(t)
    }

    /// Forgets the saved session and the closed tabs (burn).
    pub fn clear_tabs(&mut self) -> Result<(), StoreError> {
        self.data.tabs = Tabs::default();
        self.save()
    }

    /// Forgets only the recently closed tabs.
    pub fn clear_closed_tabs(&mut self) -> Result<(), StoreError> {
        self.data.tabs.closed.clear();
        self.save()
    }

    /// Deletes the store file and empties memory (burn button).
    pub fn wipe(&mut self) -> Result<(), StoreError> {
        self.data = Data {
            next_id: 1,
            ..Data::default()
        };
        match fs::remove_file(&self.path) {
            Ok(()) => Ok(()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(e.into()),
        }
    }
}

fn decrypt(key: &[u8; KEY_LEN], bytes: &[u8]) -> Result<Data, StoreError> {
    if bytes.len() < 5 + NONCE_LEN + 16 || &bytes[..4] != MAGIC || bytes[4] != VERSION {
        return Err(StoreError::BadFormat);
    }
    let (header, rest) = bytes.split_at(5);
    let (nonce, ct) = rest.split_at(NONCE_LEN);
    let json = XChaCha20Poly1305::new(key.into())
        .decrypt(
            XNonce::from_slice(nonce),
            Payload {
                msg: ct,
                aad: header,
            },
        )
        .map(Zeroizing::new)
        .map_err(|_| StoreError::Decrypt)?;
    serde_json::from_slice(&json).map_err(|_| StoreError::BadFormat)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp() -> (tempfile::TempDir, PathBuf) {
        let d = tempfile::tempdir().unwrap();
        let p = d.path().join("store.bin");
        (d, p)
    }

    #[test]
    fn new_tab_tiles_pin_remove_and_burn() {
        let (_d, p) = tmp();
        let key = new_key();
        let mut s = Store::open(&p, &key).unwrap();
        s.record_visit("https://a.example/", "A", None).unwrap();
        s.record_visit("https://b.example/", "B", None).unwrap();
        assert_eq!(s.top_sites(8).len(), 2);
        s.remove_tile("https://a.example/x").unwrap();
        assert_eq!(s.top_sites(8).len(), 1);
        s.pin_tile("https://c.example/", "C", None).unwrap();
        s.pin_tile("https://b.example/", "B", Some(0)).unwrap();
        let t = Store::open(&p, &key).unwrap().top_sites(8);
        assert_eq!(
            t.iter().map(|t| t.url.as_str()).collect::<Vec<_>>(),
            ["https://b.example/", "https://c.example/"]
        );
        // Pinning a removed site brings it back.
        s.pin_tile("https://a.example/", "A", Some(1)).unwrap();
        assert_eq!(s.top_sites(8)[1].url, "https://a.example/");
        s.unpin_tile("https://c.example/").unwrap();
        assert_eq!(s.top_sites(8).len(), 2);
        s.remove_tile("https://b.example/").unwrap();
        s.clear_history().unwrap();
        assert_eq!(s.data.new_tab.hidden.len(), 0);
        s.clear_bookmarks().unwrap();
        assert!(s.top_sites(8).is_empty());
        assert_eq!(s.complete("a"), None);
    }

    #[test]
    fn persists_encrypted() {
        let (_d, p) = tmp();
        let key = new_key();
        let mut s = Store::open(&p, &key).unwrap();
        s.record_visit(
            "https://www.startpage.com/sp/search",
            "Startpage",
            Some("christmas cake"),
        )
        .unwrap();
        s.add_bookmark("https://example.com/", "Example", None)
            .unwrap();
        s.set_setting("search_engine", Some("startpage")).unwrap();

        let raw = fs::read(&p).unwrap();
        assert!(
            !String::from_utf8_lossy(&raw).contains("christmas"),
            "plaintext on disk"
        );

        let s2 = Store::open(&p, &key).unwrap();
        assert_eq!(
            s2.history(None, 10)[0].query.as_deref(),
            Some("christmas cake")
        );
        assert_eq!(s2.bookmarks().len(), 1);
        assert_eq!(s2.setting("search_engine"), Some("startpage"));
    }

    #[test]
    fn wrong_key_and_tamper_fail() {
        let (_d, p) = tmp();
        let mut s = Store::open(&p, &new_key()).unwrap();
        s.set_setting("a", Some("b")).unwrap();
        assert!(matches!(
            Store::open(&p, &new_key()),
            Err(StoreError::Decrypt)
        ));
        assert!(matches!(
            Store::open(&p, &[0u8; 5]),
            Err(StoreError::BadKey)
        ));
        let mut raw = fs::read(&p).unwrap();
        let last = raw.len() - 1;
        raw[last] ^= 1;
        fs::write(&p, raw).unwrap();
        assert!(Store::open(&p, &s.key[..]).is_err());
    }

    #[test]
    fn history_dedup_search_delete() {
        let (_d, p) = tmp();
        let mut s = Store::open(&p, &new_key()).unwrap();
        let a = s.record_visit("https://a.com/", "A", None).unwrap();
        let a2 = s.record_visit("https://a.com/", "A page", None).unwrap();
        assert_eq!(a, a2, "revisit within 30 min updates the entry");
        s.record_visit(
            "https://www.startpage.com/sp/search",
            "Startpage",
            Some("Cake"),
        )
        .unwrap();
        assert_eq!(s.history(None, 10).len(), 2);
        assert_eq!(s.history(Some("cake"), 10).len(), 1);
        assert_eq!(s.history(Some("page"), 10).len(), 2);
        s.delete_visit(a).unwrap();
        assert!(matches!(s.delete_visit(a), Err(StoreError::NotFound)));
        assert_eq!(s.prune_history(1).unwrap(), 0);
        s.clear_history().unwrap();
        assert!(s.history(None, 10).is_empty());
    }

    #[test]
    fn bookmarks_and_sites() {
        let (_d, p) = tmp();
        let mut s = Store::open(&p, &new_key()).unwrap();
        let id = s.add_bookmark("https://a.com/", "A", None).unwrap();
        assert_eq!(s.add_bookmark("https://a.com/", "dup", None).unwrap(), id);
        s.rename_bookmark(id, "Renamed").unwrap();
        assert_eq!(s.find_bookmark("https://a.com/").unwrap().title, "Renamed");
        s.remove_bookmark(id).unwrap();
        assert!(s.bookmarks().is_empty());

        let site = "https://ads.example";
        s.set_site(
            site,
            SiteSettings {
                popups: PopupRule::Block,
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(s.site(site).popups, PopupRule::Block);
        s.set_site(site, SiteSettings::default()).unwrap();
        assert!(s.sites().is_empty(), "defaults forget the site");
    }

    #[test]
    fn wipe_removes_file() {
        let (_d, p) = tmp();
        let mut s = Store::open(&p, &new_key()).unwrap();
        s.set_setting("x", Some("y")).unwrap();
        assert!(p.exists());
        s.wipe().unwrap();
        assert!(!p.exists());
        assert!(s.settings().is_empty());
    }

    #[test]
    fn saved_and_closed_tabs() {
        let (_d, path) = tmp();
        let key = new_key();
        let tab = |u: &str| SavedTab {
            url: u.into(),
            title: u.into(),
            state: "{}".into(),
            closed: 0,
        };
        {
            let mut s = Store::open(&path, &key).unwrap();
            s.set_open_tabs(vec![tab("https://a"), tab("https://b")], 5)
                .unwrap();
            assert_eq!(s.tabs().selected, 1, "selected is clamped");
            for i in 0..30 {
                s.add_closed_tab(tab(&format!("https://c{i}"))).unwrap();
            }
            assert_eq!(s.tabs().closed.len(), MAX_CLOSED_TABS);
            assert_eq!(s.tabs().closed[0].url, "https://c29", "newest first");
            assert!(s.tabs().closed[0].closed > 0);
        }
        let mut s = Store::open(&path, &key).unwrap();
        assert_eq!(s.tabs().open.len(), 2, "survives a restart");
        assert_eq!(s.tabs().open[1].state, "{}");
        let t = s.take_closed_tab(0).unwrap();
        assert_eq!(t.url, "https://c29");
        assert_eq!(s.tabs().closed.len(), MAX_CLOSED_TABS - 1);
        assert!(s.take_closed_tab(99).is_err());
        s.clear_closed_tabs().unwrap();
        assert!(s.tabs().closed.is_empty());
        assert_eq!(s.tabs().open.len(), 2);
        s.clear_tabs().unwrap();
        assert!(s.tabs().open.is_empty());
    }

    #[test]
    fn zoom_and_desktop_per_site() {
        let (_d, p) = tmp();
        let key = new_key();
        {
            let mut s = Store::open(&p, &key).unwrap();
            let mut yt = s.site("https://youtube.com");
            yt.zoom = Some(150);
            yt.desktop = Some(true);
            s.set_site("https://youtube.com", yt).unwrap();
            // Settings sent from Dart without the new fields keep defaults.
            let old: SiteSettings = serde_json::from_str(r#"{"shields_off":true}"#).unwrap();
            assert_eq!(old.zoom, None);
            assert_eq!(old.desktop, None);
        }
        let mut s = Store::open(&p, &key).unwrap();
        let yt = s.site("https://youtube.com");
        assert_eq!(yt.zoom, Some(150), "survives a restart");
        assert_eq!(yt.desktop, Some(true));
        let json = serde_json::to_value(&yt).unwrap();
        assert_eq!(json["zoom"], 150);
        // Back to defaults: the entry goes away.
        let mut back = yt.clone();
        back.zoom = None;
        back.desktop = None;
        s.set_site("https://youtube.com", back).unwrap();
        assert!(s.sites().is_empty());
        let z = SiteSettings {
            zoom: Some(80),
            ..Default::default()
        };
        s.set_site("https://a.example", z).unwrap();
        s.clear_sites().unwrap();
        assert!(s.sites().is_empty(), "burn clears zoom levels");
    }
}
