// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! Address-bar suggestions and new-tab tiles, ranked by frecency: how often
//! and how recently a page was opened, the way Firefox ranks them.
//!
//! Each of a page's last [SAMPLED] visits scores by age (100 within 4 days,
//! 70 within 2 weeks, 50 within a month, 30 within 3 months, 10 after), and
//! the average is multiplied by the page's total visit count. A bookmark
//! counts as an extra fresh visit and adds 40 %. Everything runs on the
//! phone; nothing is sent anywhere as you type.

use std::collections::{BTreeMap, HashMap};

use serde::{Deserialize, Serialize};

use crate::{Bookmark, Visit};

/// Visits sampled per page, newest first.
const SAMPLED: usize = 10;
const DAY: u64 = 86_400;

/// Score of one visit `age` seconds old.
fn visit_weight(age: u64) -> f64 {
    match age / DAY {
        0..=3 => 100.0,
        4..=13 => 70.0,
        14..=30 => 50.0,
        31..=89 => 30.0,
        _ => 10.0,
    }
}

/// One suggestion for the address bar.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Suggestion {
    pub url: String,
    pub title: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub query: Option<String>,
    pub bookmarked: bool,
    pub visits: usize,
    pub score: f64,
}

/// A tile on the new tab page.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Tile {
    pub url: String,
    pub title: String,
    #[serde(default)]
    pub pinned: bool,
}

/// What the user changed on the new tab page.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct NewTabPage {
    /// Pinned tiles, in the user's order; they come first.
    #[serde(default)]
    pub pinned: Vec<Tile>,
    /// Sites (see [site]) removed from the most-visited tiles.
    #[serde(default)]
    pub hidden: Vec<String>,
}

/// A page's history, grouped.
struct Page<'a> {
    url: &'a str,
    title: &'a str,
    query: Option<&'a str>,
    times: Vec<u64>,
    bookmarked: bool,
}

/// The address without scheme and `www.`, lowercased, for matching.
pub fn bare(url: &str) -> String {
    let l = url.trim().to_lowercase();
    let l = l
        .strip_prefix("https://")
        .or_else(|| l.strip_prefix("http://"))
        .unwrap_or(&l);
    l.strip_prefix("www.").unwrap_or(l).to_string()
}

/// The site a tile stands for: the host without `www.`.
pub fn site(url: &str) -> String {
    let b = bare(url);
    let end = b.find(['/', '?', '#']).unwrap_or(b.len());
    b[..end].to_string()
}

fn web(url: &str) -> bool {
    url.starts_with("https://") || url.starts_with("http://")
}

fn pages<'a>(history: &'a [Visit], bookmarks: &'a [Bookmark]) -> Vec<Page<'a>> {
    let mut by_key: HashMap<(&str, Option<&str>), usize> = HashMap::new();
    let mut out: Vec<Page> = Vec::new();
    // Newest first, so the title is the latest one.
    for v in history.iter().rev() {
        if v.query.is_none() && !web(&v.url) {
            continue;
        }
        let key = (v.url.as_str(), v.query.as_deref());
        match by_key.get(&key) {
            Some(&i) => out[i].times.push(v.time),
            None => {
                by_key.insert(key, out.len());
                out.push(Page {
                    url: &v.url,
                    title: &v.title,
                    query: v.query.as_deref(),
                    times: vec![v.time],
                    bookmarked: false,
                });
            }
        }
    }
    for b in bookmarks {
        if b.query.is_none() && !web(&b.url) {
            continue;
        }
        let key = (b.url.as_str(), b.query.as_deref());
        match by_key.get(&key) {
            Some(&i) => {
                out[i].bookmarked = true;
                if !b.title.is_empty() {
                    out[i].title = &b.title;
                }
            }
            None => {
                by_key.insert(key, out.len());
                out.push(Page {
                    url: &b.url,
                    title: &b.title,
                    query: b.query.as_deref(),
                    times: Vec::new(),
                    bookmarked: true,
                });
            }
        }
    }
    out
}

fn score(p: &Page, now: u64) -> f64 {
    let mut sampled: Vec<f64> = p
        .times
        .iter()
        .take(SAMPLED)
        .map(|t| visit_weight(now.saturating_sub(*t)))
        .collect();
    if p.bookmarked {
        sampled.push(100.0);
    }
    if sampled.is_empty() {
        return 0.0;
    }
    let count = p.times.len() + usize::from(p.bookmarked);
    let avg = sampled.iter().sum::<f64>() / sampled.len() as f64;
    let s = avg * count as f64;
    if p.bookmarked {
        s * 1.4
    } else {
        s
    }
}

/// How well `p` matches `needle` (already lowercased and bare): 0 = the site
/// name starts with it, 1 = a word of the address, title or search starts
/// with it, 2 = it appears anywhere. None = no match.
fn tier(p: &Page, needle: &str) -> Option<u8> {
    let addr = bare(p.url);
    let title = p.title.to_lowercase();
    let query = p.query.map(str::to_lowercase);
    if p.query.is_none() && addr.starts_with(needle) {
        return Some(0);
    }
    let words = |s: &str| {
        s.split(|c: char| !c.is_alphanumeric())
            .any(|w| w.starts_with(needle))
    };
    if words(&addr) || words(&title) || query.as_deref().is_some_and(words) {
        return Some(1);
    }
    // A short needle matching in the middle of a word is mostly noise.
    if needle.chars().count() >= 3
        && (addr.contains(needle)
            || title.contains(needle)
            || query.as_deref().is_some_and(|q| q.contains(needle)))
    {
        return Some(2);
    }
    None
}

/// Suggestions for what was typed, best first.
pub fn suggest(
    history: &[Visit],
    bookmarks: &[Bookmark],
    input: &str,
    limit: usize,
    now: u64,
) -> Vec<Suggestion> {
    let needle = bare(input);
    if needle.is_empty() || limit == 0 {
        return Vec::new();
    }
    let mut hits: Vec<(u8, f64, Page)> = pages(history, bookmarks)
        .into_iter()
        .filter_map(|p| tier(&p, &needle).map(|t| (t, score(&p, now), p)))
        .collect();
    hits.sort_by(|a, b| a.0.cmp(&b.0).then(b.1.total_cmp(&a.1)));
    hits.into_iter()
        .take(limit)
        .map(|(_, s, p)| Suggestion {
            url: p.url.to_string(),
            title: p.title.to_string(),
            query: p.query.map(str::to_string),
            bookmarked: p.bookmarked,
            visits: p.times.len(),
            score: s,
        })
        .collect()
}

/// Inline completion for what was typed: the text the address bar should
/// show, or None. Without a `/` it completes a site name ("y" → "youtube.com");
/// with one it completes a longer address you opened before.
pub fn complete(
    history: &[Visit],
    bookmarks: &[Bookmark],
    input: &str,
    now: u64,
) -> Option<String> {
    let typed = input.trim();
    if typed.is_empty() || typed.contains(char::is_whitespace) {
        return None;
    }
    let needle = bare(typed);
    if needle.is_empty() {
        return None;
    }
    let pages = pages(history, bookmarks);
    let mut best: BTreeMap<String, f64> = BTreeMap::new();
    for p in pages.iter().filter(|p| p.query.is_none()) {
        let addr = bare(p.url);
        let candidate = if needle.contains('/') {
            addr.trim_end_matches('/').to_string()
        } else {
            site(p.url)
        };
        if candidate.len() > needle.len() && candidate.starts_with(&needle) {
            *best.entry(candidate).or_default() += score(p, now);
        }
    }
    let (full, _) = best.into_iter().max_by(|a, b| a.1.total_cmp(&b.1))?;
    // Keep what the user typed (including "https://" or "www."), add the rest.
    Some(format!("{typed}{}", &full[needle.len()..]))
}

/// Tiles for the new tab page: pinned ones first, then the most visited
/// sites that weren't removed.
pub fn top_sites(
    history: &[Visit],
    bookmarks: &[Bookmark],
    ntp: &NewTabPage,
    limit: usize,
    now: u64,
) -> Vec<Tile> {
    let mut out: Vec<Tile> = ntp.pinned.iter().take(limit).cloned().collect();
    for t in &mut out {
        t.pinned = true;
    }
    let taken: Vec<String> = out.iter().map(|t| site(&t.url)).collect();
    // Per site: summed score, and its most frecent page for the title.
    let mut sites: BTreeMap<String, (f64, f64, String, String)> = BTreeMap::new();
    for p in pages(history, bookmarks)
        .iter()
        .filter(|p| p.query.is_none())
    {
        let s = site(p.url);
        if s.is_empty() || taken.contains(&s) || ntp.hidden.contains(&s) {
            continue;
        }
        let sc = score(p, now);
        let e = sites
            .entry(s)
            .or_insert((0.0, -1.0, String::new(), String::new()));
        e.0 += sc;
        // Prefer the site's front page for the tile; else its best page.
        let front = bare(p.url).trim_end_matches('/') == site(p.url);
        let rank = if front { sc + 1e9 } else { sc };
        if rank > e.1 {
            e.1 = rank;
            let scheme = if p.url.starts_with("http://") {
                "http"
            } else {
                "https"
            };
            e.2 = format!("{scheme}://{}/", host_of(p.url));
            e.3 = if front {
                p.title.to_string()
            } else {
                String::new()
            };
        }
    }
    let mut ranked: Vec<(String, (f64, f64, String, String))> = sites.into_iter().collect();
    ranked.sort_by(|a, b| b.1 .0.total_cmp(&a.1 .0));
    for (s, (_, _, url, title)) in ranked {
        if out.len() >= limit {
            break;
        }
        out.push(Tile {
            url,
            title: if title.is_empty() { s } else { title },
            pinned: false,
        });
    }
    out
}

/// The host of `url` as written (keeps `www.`).
fn host_of(url: &str) -> String {
    let rest = url
        .strip_prefix("https://")
        .or_else(|| url.strip_prefix("http://"))
        .unwrap_or(url);
    let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    rest[..end].to_lowercase()
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: u64 = 1_800_000_000;

    fn visit(id: u64, url: &str, title: &str, days_ago: u64) -> Visit {
        Visit {
            id,
            url: url.into(),
            title: title.into(),
            query: None,
            time: NOW - days_ago * DAY,
        }
    }

    fn mark(url: &str, title: &str) -> Bookmark {
        Bookmark {
            id: 999,
            url: url.into(),
            title: title.into(),
            query: None,
            added: NOW,
        }
    }

    #[test]
    fn frequent_beats_rare() {
        let mut h = vec![visit(1, "https://rare.example/", "Rare", 1)];
        for i in 0..5 {
            h.push(visit(10 + i, "https://often.example/", "Often", 1));
        }
        let s = suggest(&h, &[], "example", 5, NOW);
        assert_eq!(s[0].url, "https://often.example/");
        assert_eq!(s[0].visits, 5);
        assert_eq!(s[1].url, "https://rare.example/");
    }

    #[test]
    fn recent_beats_old() {
        let h = vec![
            visit(1, "https://old.example/", "Old", 200),
            visit(2, "https://old.example/", "Old", 201),
            visit(3, "https://new.example/", "New", 0),
        ];
        let s = suggest(&h, &[], "example", 5, NOW);
        assert_eq!(s[0].url, "https://new.example/");
    }

    #[test]
    fn bookmarks_count_extra() {
        let h = vec![
            visit(1, "https://a.example/", "A", 1),
            visit(2, "https://a.example/", "A", 1),
            visit(3, "https://b.example/", "B", 1),
            visit(4, "https://b.example/", "B", 1),
        ];
        let b = [mark("https://b.example/", "B")];
        let s = suggest(&h, &b, "example", 5, NOW);
        assert_eq!(s[0].url, "https://b.example/");
        assert!(s[0].bookmarked);
        // A bookmark you never opened still shows up.
        let s = suggest(
            &[],
            &[mark("https://never.example/", "Never")],
            "nev",
            5,
            NOW,
        );
        assert_eq!(s.len(), 1);
    }

    #[test]
    fn site_name_matches_first() {
        let mut h = vec![visit(1, "https://www.youtube.com/", "YouTube", 3)];
        for i in 0..20 {
            h.push(visit(
                10 + i,
                "https://news.example/you",
                "What you missed",
                0,
            ));
        }
        let s = suggest(&h, &[], "you", 5, NOW);
        assert_eq!(s[0].url, "https://www.youtube.com/");
        assert_eq!(s[1].url, "https://news.example/you");
        // Mid-word matches need 3 letters.
        assert!(suggest(&h, &[], "ou", 5, NOW).is_empty());
        assert_eq!(suggest(&h, &[], "outub", 5, NOW).len(), 1);
    }

    #[test]
    fn searches_match_and_internal_pages_dont() {
        let mut h = vec![
            Visit {
                id: 1,
                url: "https://www.startpage.com/sp/search".into(),
                title: "Startpage".into(),
                query: Some("christmas cake".into()),
                time: NOW,
            },
            visit(2, "data:text/html,cake", "Cake", 0),
            visit(3, "about:blank", "", 0),
        ];
        h.push(visit(4, "https://cake.example/", "Cakes", 9));
        let s = suggest(&h, &[], "cake", 5, NOW);
        assert_eq!(s.len(), 2);
        assert!(s
            .iter()
            .any(|x| x.query.as_deref() == Some("christmas cake")));
        assert!(s.iter().all(|x| !x.url.starts_with("data:")));
    }

    #[test]
    fn inline_completion() {
        let mut h = vec![
            visit(1, "https://www.youtube.com/", "YouTube", 0),
            visit(2, "https://www.youtube.com/watch?v=abc", "Video", 0),
            visit(3, "https://yahoo.com/", "Yahoo", 30),
        ];
        h.push(visit(
            4,
            "https://www.youtube.com/feed/library",
            "Library",
            0,
        ));
        h.push(visit(
            5,
            "https://www.youtube.com/feed/library",
            "Library",
            0,
        ));
        assert_eq!(complete(&h, &[], "y", NOW).as_deref(), Some("youtube.com"));
        assert_eq!(complete(&h, &[], "Ya", NOW).as_deref(), Some("Yahoo.com"));
        assert_eq!(
            complete(&h, &[], "www.you", NOW).as_deref(),
            Some("www.youtube.com")
        );
        assert_eq!(
            complete(&h, &[], "https://you", NOW).as_deref(),
            Some("https://youtube.com")
        );
        assert_eq!(
            complete(&h, &[], "youtube.com/f", NOW).as_deref(),
            Some("youtube.com/feed/library")
        );
        // Already complete, a search, or nothing known: no completion.
        assert_eq!(complete(&h, &[], "youtube.com", NOW), None);
        assert_eq!(complete(&h, &[], "you tube", NOW), None);
        assert_eq!(complete(&h, &[], "zzz", NOW), None);
    }

    #[test]
    fn tiles() {
        let mut h = Vec::new();
        for i in 0..5 {
            h.push(visit(i, "https://www.youtube.com/watch?v=x", "Video", 0));
        }
        h.push(visit(10, "https://www.youtube.com/", "YouTube", 0));
        for i in 0..3 {
            h.push(visit(20 + i, "https://news.example/a", "A story", 0));
        }
        h.push(visit(30, "https://rare.example/", "Rare", 0));
        let mut ntp = NewTabPage::default();
        let t = top_sites(&h, &[], &ntp, 8, NOW);
        assert_eq!(t[0].url, "https://www.youtube.com/");
        assert_eq!(t[0].title, "YouTube");
        assert_eq!(t[1].url, "https://news.example/");
        assert_eq!(t[1].title, "news.example");
        assert_eq!(t.len(), 3);

        ntp.hidden.push("news.example".into());
        ntp.pinned.push(Tile {
            url: "https://rare.example/".into(),
            title: "Rare".into(),
            pinned: true,
        });
        let t = top_sites(&h, &[], &ntp, 8, NOW);
        assert_eq!(
            t.iter().map(|t| t.url.as_str()).collect::<Vec<_>>(),
            ["https://rare.example/", "https://www.youtube.com/"]
        );
        assert!(t[0].pinned && !t[1].pinned);
        assert_eq!(top_sites(&h, &[], &ntp, 1, NOW).len(), 1);
    }
}
