// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! Plain CSV import/export, compatible with Firefox, Chrome and Bitwarden
//! exports. CSV is unencrypted; the app must warn and re-authenticate first.

use crate::{NewLogin, Vault, VaultError};
use zeroize::Zeroizing;

/// Exports all logins as CSV with header `url,username,password,notes`
/// (the columns Firefox and Chrome both read).
pub fn export_csv(vault: &Vault) -> Zeroizing<String> {
    let mut w = csv::Writer::from_writer(Vec::new());
    w.write_record(["url", "username", "password", "notes"])
        .expect("write to Vec");
    for l in vault.logins() {
        w.write_record([&l.origin, &l.username, &l.password, &l.notes])
            .expect("write to Vec");
    }
    let bytes = Zeroizing::new(w.into_inner().expect("flush Vec"));
    Zeroizing::new(String::from_utf8(bytes.to_vec()).expect("CSV of UTF-8 strings is UTF-8"))
}

/// Imports logins from a Firefox / Chrome / Bitwarden CSV export into `vault`.
/// Column names are matched case-insensitively. Returns how many were added.
pub fn import_csv(vault: &mut Vault, data: &str) -> Result<usize, VaultError> {
    let mut r = csv::ReaderBuilder::new()
        .flexible(true)
        .from_reader(data.as_bytes());
    let headers: Vec<String> = r
        .headers()
        .map_err(|e| VaultError::Csv(e.to_string()))?
        .iter()
        .map(|h| h.trim().to_ascii_lowercase())
        .collect();
    let col = |names: &[&str]| headers.iter().position(|h| names.contains(&h.as_str()));
    let url = col(&["url", "login_uri", "origin", "hostname"])
        .ok_or_else(|| VaultError::Csv("no url column".into()))?;
    let user = col(&["username", "login_username"])
        .ok_or_else(|| VaultError::Csv("no username column".into()))?;
    let pass = col(&["password", "login_password"])
        .ok_or_else(|| VaultError::Csv("no password column".into()))?;
    let notes = col(&["notes", "note"]);

    let mut added = 0;
    for rec in r.records() {
        let rec = rec.map_err(|e| VaultError::Csv(e.to_string()))?;
        let get = |i: usize| rec.get(i).unwrap_or("").to_string();
        let origin = get(url);
        if origin.is_empty() {
            continue;
        }
        vault.add(NewLogin {
            origin,
            username: get(user),
            password: get(pass),
            notes: notes.map(get).unwrap_or_default(),
        });
        added += 1;
    }
    Ok(added)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::KdfParams;

    const TEST_KDF: KdfParams = KdfParams {
        m_kib: 1024,
        t: 1,
        p: 1,
    };

    #[test]
    fn csv_round_trip() {
        let mut v = Vault::create(b"pw", TEST_KDF).unwrap();
        v.add(NewLogin {
            origin: "https://a.com".into(),
            username: "u, with comma".into(),
            password: "p\"q".into(),
            notes: "line1\nline2".into(),
        });
        let csv = export_csv(&v);
        let mut w = Vault::create(b"pw", TEST_KDF).unwrap();
        assert_eq!(import_csv(&mut w, &csv).unwrap(), 1);
        let (a, b) = (&v.logins()[0], &w.logins()[0]);
        assert_eq!(
            (&a.origin, &a.username, &a.password, &a.notes),
            (&b.origin, &b.username, &b.password, &b.notes)
        );
    }

    #[test]
    fn imports_bitwarden_columns() {
        let data = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n\
                    ,,login,Example,hi,,0,https://example.com/login,me,pw,\n";
        let mut v = Vault::create(b"pw", TEST_KDF).unwrap();
        assert_eq!(import_csv(&mut v, data).unwrap(), 1);
        assert_eq!(v.find_for_origin("https://example.com")[0].username, "me");
    }

    #[test]
    fn rejects_unknown_csv() {
        let mut v = Vault::create(b"pw", TEST_KDF).unwrap();
        assert!(import_csv(&mut v, "a,b\n1,2\n").is_err());
    }
}
