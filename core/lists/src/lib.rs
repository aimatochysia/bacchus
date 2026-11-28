// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! Local safety lists (docs/PLAN.md 3.7 and 3.8). Everything is checked on the
//! device: lists are downloaded whole, so no visited URL or file hash is ever
//! sent anywhere.
//!
//! - URLhaus: URLs currently serving malware (abuse.ch).
//! - Phishing hosts: Phishing Army blocklist (domains).
//! - MalwareBazaar: SHA-256 of recent malware samples (abuse.ch). The "recent"
//!   export only covers about two days, so new hashes are merged into the
//!   saved set and kept (up to [MAX_HASHES]).

use serde::Serialize;
use std::collections::HashSet;
use std::fs;
use std::io;
use std::path::Path;

pub const MAX_HASHES: usize = 1_000_000;

pub const URLHAUS: &str = "urlhaus";
pub const PHISHING: &str = "phishing";
pub const MALWAREBAZAAR: &str = "malwarebazaar";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Threat {
    Malware,
    Phishing,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Verdict {
    pub threat: Threat,
    /// Which list matched.
    pub list: &'static str,
    /// What matched: the URL or the host.
    pub matched: String,
}

#[derive(Debug, Default, Serialize, Clone, Copy, PartialEq, Eq)]
pub struct Counts {
    pub malware_urls: usize,
    pub malware_hosts: usize,
    pub phishing_hosts: usize,
    pub malware_hashes: usize,
}

#[derive(Default)]
pub struct Lists {
    malware_urls: HashSet<String>,
    malware_hosts: HashSet<String>,
    phishing_hosts: HashSet<String>,
    hashes: HashSet<[u8; 32]>,
}

fn lines(text: &str) -> impl Iterator<Item = &str> {
    text.lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#') && !l.starts_with('!'))
}

/// Lowercase, no fragment, no trailing slash on a bare host, `www.` kept.
fn normalize_url(url: &str) -> String {
    let u = url.trim();
    let u = u.split('#').next().unwrap_or(u);
    let mut s = u.to_ascii_lowercase();
    if s.ends_with('/') && s.matches('/').count() == 3 {
        s.pop();
    }
    s
}

/// The host of an http(s) URL, lowercase, without port, userinfo or a
/// trailing dot.
pub fn host_of(url: &str) -> Option<String> {
    let rest = url
        .strip_prefix("https://")
        .or_else(|| url.strip_prefix("http://"))
        .or_else(|| url.strip_prefix("HTTPS://"))
        .or_else(|| url.strip_prefix("HTTP://"))?;
    let authority = rest.split(['/', '?', '#']).next()?;
    let hostport = authority.rsplit('@').next()?;
    let host = if let Some(v6) = hostport.strip_prefix('[') {
        v6.split(']').next()?
    } else {
        hostport.split(':').next()?
    };
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    (!host.is_empty()).then_some(host)
}

/// Host and its parent domains, down to two labels: a.b.example.com,
/// b.example.com, example.com.
fn host_and_parents(host: &str) -> impl Iterator<Item = &str> {
    let mut cur = Some(host);
    std::iter::from_fn(move || {
        let h = cur?;
        cur = h
            .split_once('.')
            .map(|(_, p)| p)
            .filter(|p| p.contains('.'));
        Some(h)
    })
}

/// A host from a domain-list or hosts-file line ("0.0.0.0 host"), lowercase.
fn bare_host(line: &str) -> Option<String> {
    let h = line.split_whitespace().last()?;
    let h = h.trim_end_matches('.').to_ascii_lowercase();
    (h.contains('.') && h != "0.0.0.0" && h != "127.0.0.1" && h != "localhost").then_some(h)
}

fn parse_hex32(s: &str) -> Option<[u8; 32]> {
    let s = s.trim();
    if s.len() != 64 {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, b) in out.iter_mut().enumerate() {
        *b = u8::from_str_radix(s.get(i * 2..i * 2 + 2)?, 16).ok()?;
    }
    Some(out)
}

fn hex(b: &[u8; 32]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

impl Lists {
    /// Loads whatever lists are saved in `dir` (missing ones are empty).
    pub fn load(dir: &Path) -> Lists {
        let read =
            |name: &str| fs::read_to_string(dir.join(format!("{name}.txt"))).unwrap_or_default();
        let mut l = Lists::default();
        l.set_urlhaus(&read(URLHAUS));
        l.set_phishing(&read(PHISHING));
        l.hashes = lines(&read(MALWAREBAZAAR))
            .filter_map(parse_hex32)
            .collect();
        l
    }

    pub fn counts(&self) -> Counts {
        Counts {
            malware_urls: self.malware_urls.len(),
            malware_hosts: self.malware_hosts.len(),
            phishing_hosts: self.phishing_hosts.len(),
            malware_hashes: self.hashes.len(),
        }
    }

    /// URLhaus data, in either form:
    /// - full URLs (abuse.ch's own text list): those URLs are blocked, and
    ///   hosts serving several of them are blocked as a whole, while single
    ///   URLs on big shared hosts are not;
    /// - bare hosts or hosts-file lines (malware-filter's URLhaus domain
    ///   list, which already leaves out shared hosts): blocked as a whole.
    fn set_urlhaus(&mut self, text: &str) {
        self.malware_urls.clear();
        self.malware_hosts.clear();
        let mut per_host = std::collections::HashMap::<String, usize>::new();
        for l in lines(text) {
            if l.contains("://") {
                self.malware_urls.insert(normalize_url(l));
                if let Some(h) = host_of(l) {
                    *per_host.entry(h).or_default() += 1;
                }
            } else if let Some(h) = bare_host(l) {
                self.malware_hosts.insert(h);
            }
        }
        self.malware_hosts.extend(
            per_host
                .into_iter()
                .filter(|(_, n)| *n >= 3)
                .map(|(h, _)| h),
        );
    }

    /// Domain list, one per line; hosts-file lines ("0.0.0.0 host") work too.
    fn set_phishing(&mut self, text: &str) {
        self.phishing_hosts = lines(text).filter_map(bare_host).collect();
    }

    /// Saves a freshly downloaded list to `dir` and loads it. MalwareBazaar
    /// hashes are merged into the saved ones; other lists are replaced.
    /// Returns the new counts.
    pub fn update(&mut self, dir: &Path, name: &str, text: &str) -> io::Result<Counts> {
        fs::create_dir_all(dir)?;
        let body = match name {
            URLHAUS => {
                self.set_urlhaus(text);
                text.to_string()
            }
            PHISHING => {
                self.set_phishing(text);
                text.to_string()
            }
            MALWAREBAZAAR => {
                for h in lines(text).filter_map(parse_hex32) {
                    if self.hashes.len() >= MAX_HASHES {
                        break;
                    }
                    self.hashes.insert(h);
                }
                let mut v: Vec<String> = self.hashes.iter().map(hex).collect();
                v.sort();
                v.join("\n") + "\n"
            }
            _ => return Err(io::Error::new(io::ErrorKind::InvalidInput, "unknown list")),
        };
        let path = dir.join(format!("{name}.txt"));
        let tmp = dir.join(format!("{name}.tmp"));
        fs::write(&tmp, body)?;
        fs::rename(tmp, path)?;
        Ok(self.counts())
    }

    /// Checks a page or download URL.
    pub fn check_url(&self, url: &str) -> Option<Verdict> {
        let norm = normalize_url(url);
        if self.malware_urls.contains(&norm) {
            return Some(Verdict {
                threat: Threat::Malware,
                list: URLHAUS,
                matched: norm,
            });
        }
        let host = host_of(url)?;
        if let Some(h) = host_and_parents(&host).find(|h| self.malware_hosts.contains(*h)) {
            return Some(Verdict {
                threat: Threat::Malware,
                list: URLHAUS,
                matched: h.to_string(),
            });
        }
        let found = host_and_parents(&host)
            .find(|h| self.phishing_hosts.contains(*h))
            .map(|h| Verdict {
                threat: Threat::Phishing,
                list: PHISHING,
                matched: h.to_string(),
            });
        found
    }

    /// Checks a file's SHA-256 (hex) against known malware.
    pub fn check_hash(&self, sha256_hex: &str) -> bool {
        parse_hex32(sha256_hex).is_some_and(|h| self.hashes.contains(&h))
    }
}

/// A warning about a downloaded file, from its name and type alone.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum FileWarning {
    /// An app or program that can run code (APK, EXE, script...).
    Executable,
    /// Looks like one type but ends in another (`invoice.pdf.exe`).
    DoubleExtension,
    /// The server's content type disagrees with the file name.
    TypeMismatch,
    /// An archive: its contents weren't checked.
    Archive,
}

const EXECUTABLE: &[&str] = &[
    "apk", "apks", "xapk", "apkm", "aab", "dex", "jar", "exe", "msi", "com", "scr", "pif", "bat",
    "cmd", "ps1", "vbs", "vbe", "js", "jse", "wsf", "hta", "lnk", "dll", "sh", "bash", "run",
    "bin", "elf", "appimage", "deb", "rpm", "dmg", "pkg", "app", "iso", "img",
];
const ARCHIVE: &[&str] = &[
    "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "cab",
];
const DOCUMENT: &[&str] = &[
    "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "jpg", "jpeg", "png", "gif", "mp3",
    "mp4", "mkv", "webm", "odt", "rtf", "csv",
];

fn extension(name: &str) -> Option<String> {
    let (_, ext) = name.rsplit_once('.')?;
    Some(ext.to_ascii_lowercase())
}

pub fn assess_file(name: &str, mime: &str) -> Vec<FileWarning> {
    let mut out = Vec::new();
    let mime = mime.to_ascii_lowercase();
    let ext = extension(name).unwrap_or_default();
    let exec_mime = mime.contains("android.package-archive")
        || mime.contains("msdownload")
        || mime.contains("x-msdos-program")
        || mime.contains("x-executable")
        || mime.contains("x-sh")
        || mime.contains("java-archive");
    if EXECUTABLE.contains(&ext.as_str()) || exec_mime {
        out.push(FileWarning::Executable);
    }
    let stem = name.rsplit_once('.').map(|(s, _)| s).unwrap_or("");
    if EXECUTABLE.contains(&ext.as_str())
        && extension(stem).is_some_and(|e| DOCUMENT.contains(&e.as_str()))
    {
        out.push(FileWarning::DoubleExtension);
    }
    let doc_ext = DOCUMENT.contains(&ext.as_str());
    if (doc_ext && exec_mime)
        || (ext == "pdf"
            && !mime.is_empty()
            && !mime.contains("pdf")
            && !mime.contains("octet-stream"))
    {
        out.push(FileWarning::TypeMismatch);
    }
    if ARCHIVE.contains(&ext.as_str())
        || mime.contains("zip")
        || mime.contains("x-rar")
        || mime.contains("x-7z")
    {
        out.push(FileWarning::Archive);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hosts() {
        assert_eq!(
            host_of("https://User@Ex.COM.:8080/a?b").as_deref(),
            Some("ex.com")
        );
        assert_eq!(host_of("http://[::1]:80/").as_deref(), Some("::1"));
        assert_eq!(host_of("data:text/html,x"), None);
        let v: Vec<_> = host_and_parents("a.b.example.com").collect();
        assert_eq!(v, ["a.b.example.com", "b.example.com", "example.com"]);
    }

    #[test]
    fn url_checks_and_update() {
        let d = tempfile::tempdir().unwrap();
        let mut l = Lists::load(d.path());
        assert_eq!(l.counts(), Counts::default());
        l.update(
            d.path(),
            URLHAUS,
            "# comment\nhttp://bad.example/x.apk\nhttp://farm.example/1\nhttp://farm.example/2\nhttp://farm.example/3\nhttp://shared.example/one\n",
        )
        .unwrap();
        l.update(
            d.path(),
            PHISHING,
            "# list\nlogin-paypa1.example\n0.0.0.0 bank-verify.example\n",
        )
        .unwrap();

        assert_eq!(
            l.check_url("HTTP://bad.example/x.apk#frag").unwrap().threat,
            Threat::Malware
        );
        assert!(l.check_url("http://bad.example/other").is_none());
        assert_eq!(
            l.check_url("https://farm.example/anything")
                .unwrap()
                .matched,
            "farm.example"
        );
        assert!(l.check_url("http://shared.example/two").is_none());
        let p = l
            .check_url("https://secure.login-paypa1.example/x")
            .unwrap();
        assert_eq!(
            (p.threat, p.matched.as_str()),
            (Threat::Phishing, "login-paypa1.example")
        );
        assert!(l.check_url("https://bank-verify.example/").is_some());
        assert!(l.check_url("https://example.com/").is_none());

        let reloaded = Lists::load(d.path());
        assert_eq!(reloaded.counts(), l.counts());
    }

    #[test]
    fn urlhaus_domain_list() {
        // malware-filter's URLhaus domain list: bare hosts, comments, IPs.
        let d = tempfile::tempdir().unwrap();
        let mut l = Lists::load(d.path());
        let c = l
            .update(
                d.path(),
                URLHAUS,
                "# Title: URLhaus domains\n# Updated: today\nmal.example\n0.0.0.0 drop.example\n203.0.113.9\n",
            )
            .unwrap();
        assert_eq!((c.malware_urls, c.malware_hosts), (0, 3));
        assert_eq!(
            l.check_url("https://cdn.mal.example/a.zip")
                .unwrap()
                .matched,
            "mal.example"
        );
        assert!(l.check_url("http://203.0.113.9:8080/bins/x").is_some());
        assert!(l.check_url("https://drop.example/").is_some());
        assert!(l.check_url("https://example.com/").is_none());
        assert_eq!(Lists::load(d.path()).counts(), l.counts());
    }

    #[test]
    fn hashes_merge() {
        let d = tempfile::tempdir().unwrap();
        let a = "a".repeat(64);
        let b = "B".repeat(64);
        let mut l = Lists::load(d.path());
        l.update(
            d.path(),
            MALWAREBAZAAR,
            &format!("# recent\n{a}\nnot-a-hash\n"),
        )
        .unwrap();
        l.update(d.path(), MALWAREBAZAAR, &format!("{b}\n{a}\n"))
            .unwrap();
        assert_eq!(l.counts().malware_hashes, 2);
        let l = Lists::load(d.path());
        assert!(l.check_hash(&a));
        assert!(l.check_hash(&"b".repeat(64)));
        assert!(!l.check_hash(&"c".repeat(64)));
        assert!(!l.check_hash("zz"));
        assert!(Lists::default().update(d.path(), "nope", "").is_err());
    }

    #[test]
    fn file_assessment() {
        use FileWarning::*;
        assert_eq!(assess_file("photo.jpg", "image/jpeg"), vec![]);
        assert_eq!(
            assess_file("app.apk", "application/vnd.android.package-archive"),
            vec![Executable]
        );
        assert_eq!(
            assess_file("Invoice.PDF.exe", "application/octet-stream"),
            vec![Executable, DoubleExtension]
        );
        assert_eq!(
            assess_file("report.pdf", "application/vnd.android.package-archive"),
            vec![Executable, TypeMismatch]
        );
        assert_eq!(assess_file("report.pdf", "text/html"), vec![TypeMismatch]);
        assert_eq!(assess_file("stuff.zip", "application/zip"), vec![Archive]);
    }
}
