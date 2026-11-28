// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! Netscape bookmark file format (what Firefox, Chrome and most browsers
//! export and import).

use crate::Bookmark;

fn escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

fn unescape(s: &str) -> String {
    s.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&amp;", "&")
}

pub fn export_bookmarks_html(bookmarks: &[Bookmark]) -> String {
    let mut out = String::from(
        "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n\
         <META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n\
         <TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n<DL><p>\n",
    );
    for b in bookmarks.iter().filter(|b| b.query.is_none()) {
        out.push_str(&format!(
            "    <DT><A HREF=\"{}\" ADD_DATE=\"{}\">{}</A>\n",
            escape(&b.url),
            b.added,
            escape(&b.title)
        ));
    }
    out.push_str("</DL><p>\n");
    out
}

/// Extracts (url, title) pairs from `<A HREF="...">title</A>` links. Only
/// http(s) links are kept; `javascript:` and `place:` entries are skipped.
pub fn parse_bookmarks_html(html: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    let lower = html.to_ascii_lowercase();
    let mut pos = 0;
    while let Some(start) = lower[pos..].find("<a ") {
        let a = pos + start;
        let Some(tag_end) = lower[a..].find('>').map(|i| a + i) else {
            break;
        };
        let tag = &html[a..tag_end];
        let tag_lower = &lower[a..tag_end];
        let href = tag_lower.find("href=\"").and_then(|i| {
            let v = i + 6;
            tag[v..].find('"').map(|j| unescape(&tag[v..v + j]))
        });
        let close = lower[tag_end..].find("</a>").map(|i| tag_end + i);
        pos = close.map(|c| c + 4).unwrap_or(tag_end + 1);
        if let (Some(url), Some(c)) = (href, close) {
            if url.starts_with("https://") || url.starts_with("http://") {
                out.push((url, unescape(html[tag_end + 1..c].trim())));
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip_and_firefox_format() {
        let b = vec![Bookmark {
            id: 1,
            url: "https://a.com/?x=1&y=2".into(),
            title: "A <b>".into(),
            query: None,
            added: 5,
        }];
        let html = export_bookmarks_html(&b);
        assert_eq!(
            parse_bookmarks_html(&html),
            vec![("https://a.com/?x=1&y=2".to_string(), "A <b>".to_string())]
        );

        let ff = r#"<DL><p><DT><H3>Folder</H3><DL><p>
            <DT><A HREF="https://mozilla.org/" ADD_DATE="1" ICON="data:x">Mozilla</A>
            <DT><A HREF="place:sort=8">Recent</A>
            <DT><a href="http://old.example/">Old</a></DL></DL>"#;
        assert_eq!(
            parse_bookmarks_html(ff),
            vec![
                ("https://mozilla.org/".into(), "Mozilla".into()),
                ("http://old.example/".into(), "Old".into())
            ]
        );
    }
}
