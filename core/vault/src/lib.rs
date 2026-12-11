// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! Encrypted local password vault.
//!
//! File layout (all integers little-endian):
//!
//! ```text
//! magic        4  b"BCHV"
//! version      1  1
//! kdf_m_kib    4  Argon2id memory cost
//! kdf_t        4  Argon2id iterations
//! kdf_p        4  Argon2id parallelism
//! salt        16
//! key_nonce   24  XChaCha20 nonce for the wrapped vault key
//! wrapped_key 48  vault key (32) + Poly1305 tag (16), encrypted with the KEK
//! data_nonce  24  XChaCha20 nonce for the entries
//! data         …  JSON entries + tag, encrypted with the vault key
//! ```
//!
//! The KEK is derived from the master password with Argon2id. The header
//! (everything before `key_nonce`) is authenticated as associated data for both
//! ciphertexts, so tampering with KDF parameters or the salt is detected.
//! Changing the master password only re-wraps the vault key.

mod csv_io;
mod pin;

use argon2::{Algorithm, Argon2, Params, Version};
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

pub use csv_io::{export_csv, import_csv};
pub use pin::{generate_password, hash_pin, verify_pin};

const MAGIC: &[u8; 4] = b"BCHV";
const FORMAT_VERSION: u8 = 1;
const SALT_LEN: usize = 16;
const NONCE_LEN: usize = 24;
const KEY_LEN: usize = 32;
const TAG_LEN: usize = 16;
const HEADER_LEN: usize = 4 + 1 + 12 + SALT_LEN;
const WRAPPED_LEN: usize = KEY_LEN + TAG_LEN;
const MIN_FILE_LEN: usize = HEADER_LEN + NONCE_LEN + WRAPPED_LEN + NONCE_LEN + TAG_LEN;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum VaultError {
    #[error("not a Bacchus vault file")]
    BadFormat,
    #[error("unsupported vault version {0}")]
    UnsupportedVersion(u8),
    #[error("wrong password or corrupted vault")]
    Decrypt,
    #[error("invalid key derivation parameters")]
    BadKdfParams,
    #[error("entry not found")]
    NotFound,
    #[error("CSV error: {0}")]
    Csv(String),
}

/// Argon2id cost parameters, stored in the vault header.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KdfParams {
    pub m_kib: u32,
    pub t: u32,
    pub p: u32,
}

impl KdfParams {
    /// Default for phones: 64 MiB, 3 passes, 1 lane. The app may tune `t`
    /// at setup time so unlocking takes roughly 0.5–1 s.
    pub const DEFAULT: KdfParams = KdfParams {
        m_kib: 64 * 1024,
        t: 3,
        p: 1,
    };

    /// Highest costs accepted from a file. The header is not authenticated
    /// before the key is derived, so a crafted import could otherwise ask
    /// for terabytes of memory or billions of passes and crash or hang the
    /// app. Far above anything Bacchus writes (64 MiB, 3 passes, 1 lane).
    pub const MAX: KdfParams = KdfParams {
        m_kib: 1024 * 1024,
        t: 20,
        p: 8,
    };

    fn derive(&self, password: &[u8], salt: &[u8]) -> Result<Zeroizing<[u8; KEY_LEN]>, VaultError> {
        if self.m_kib > Self::MAX.m_kib || self.t > Self::MAX.t || self.p > Self::MAX.p {
            return Err(VaultError::BadKdfParams);
        }
        let params = Params::new(self.m_kib, self.t, self.p, Some(KEY_LEN))
            .map_err(|_| VaultError::BadKdfParams)?;
        let mut out = Zeroizing::new([0u8; KEY_LEN]);
        Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
            .hash_password_into(password, salt, out.as_mut())
            .map_err(|_| VaultError::BadKdfParams)?;
        Ok(out)
    }
}

/// One saved login.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct Login {
    pub id: u64,
    /// Origin the login belongs to, e.g. `https://example.com`.
    pub origin: String,
    pub username: String,
    pub password: String,
    #[serde(default)]
    pub notes: String,
    /// Unix seconds.
    pub created: u64,
    pub updated: u64,
}

/// Fields for a new login; id and timestamps are assigned by the vault.
#[derive(Debug, Clone, Default, Zeroize, ZeroizeOnDrop)]
pub struct NewLogin {
    pub origin: String,
    pub username: String,
    pub password: String,
    pub notes: String,
}

#[derive(Serialize, Deserialize, Default, Zeroize, ZeroizeOnDrop)]
struct Contents {
    next_id: u64,
    logins: Vec<Login>,
}

/// An unlocked vault held in memory. Keys and entries are wiped on drop.
pub struct Vault {
    kdf: KdfParams,
    salt: [u8; SALT_LEN],
    kek: Zeroizing<[u8; KEY_LEN]>,
    vault_key: Zeroizing<[u8; KEY_LEN]>,
    contents: Contents,
}

fn random<const N: usize>() -> [u8; N] {
    let mut b = [0u8; N];
    OsRng.fill_bytes(&mut b);
    b
}

fn header_bytes(kdf: &KdfParams, salt: &[u8; SALT_LEN]) -> Vec<u8> {
    let mut h = Vec::with_capacity(HEADER_LEN);
    h.extend_from_slice(MAGIC);
    h.push(FORMAT_VERSION);
    h.extend_from_slice(&kdf.m_kib.to_le_bytes());
    h.extend_from_slice(&kdf.t.to_le_bytes());
    h.extend_from_slice(&kdf.p.to_le_bytes());
    h.extend_from_slice(salt);
    h
}

fn seal(key: &[u8; KEY_LEN], nonce: &[u8; NONCE_LEN], msg: &[u8], aad: &[u8]) -> Vec<u8> {
    XChaCha20Poly1305::new(key.into())
        .encrypt(XNonce::from_slice(nonce), Payload { msg, aad })
        .expect("XChaCha20-Poly1305 encryption cannot fail for in-memory buffers")
}

fn open(
    key: &[u8; KEY_LEN],
    nonce: &[u8],
    ct: &[u8],
    aad: &[u8],
) -> Result<Zeroizing<Vec<u8>>, VaultError> {
    XChaCha20Poly1305::new(key.into())
        .decrypt(XNonce::from_slice(nonce), Payload { msg: ct, aad })
        .map(Zeroizing::new)
        .map_err(|_| VaultError::Decrypt)
}

fn now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// Normalizes an origin for matching: lowercase scheme and host, no path,
/// no trailing slash, default ports removed.
pub fn normalize_origin(origin: &str) -> String {
    let o = origin.trim().to_ascii_lowercase();
    let (scheme, rest) = match o.split_once("://") {
        Some((s, r)) => (s.to_string(), r.to_string()),
        None => ("https".to_string(), o),
    };
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    let host = match (scheme.as_str(), host.rsplit_once(':')) {
        ("https", Some((h, "443"))) | ("http", Some((h, "80"))) => h,
        _ => host,
    };
    format!("{scheme}://{host}")
}

impl Vault {
    /// Creates a new, empty vault protected by `password`.
    pub fn create(password: &[u8], kdf: KdfParams) -> Result<Vault, VaultError> {
        let salt = random::<SALT_LEN>();
        let kek = kdf.derive(password, &salt)?;
        Ok(Vault {
            kdf,
            salt,
            kek,
            vault_key: Zeroizing::new(random::<KEY_LEN>()),
            contents: Contents {
                next_id: 1,
                logins: Vec::new(),
            },
        })
    }

    /// Decrypts a vault file.
    pub fn unlock(file: &[u8], password: &[u8]) -> Result<Vault, VaultError> {
        let (kdf, salt, header, rest) = Self::parse(file)?;
        let kek = kdf.derive(password, &salt)?;
        Self::open_with(kdf, salt, kek, header, rest)
    }

    #[allow(clippy::type_complexity)]
    fn parse(file: &[u8]) -> Result<(KdfParams, [u8; SALT_LEN], &[u8], &[u8]), VaultError> {
        if file.len() < MIN_FILE_LEN || &file[..4] != MAGIC {
            return Err(VaultError::BadFormat);
        }
        if file[4] != FORMAT_VERSION {
            return Err(VaultError::UnsupportedVersion(file[4]));
        }
        let u32_at = |i: usize| u32::from_le_bytes(file[i..i + 4].try_into().unwrap());
        let kdf = KdfParams {
            m_kib: u32_at(5),
            t: u32_at(9),
            p: u32_at(13),
        };
        let mut salt = [0u8; SALT_LEN];
        salt.copy_from_slice(&file[17..HEADER_LEN]);
        Ok((kdf, salt, &file[..HEADER_LEN], &file[HEADER_LEN..]))
    }

    fn open_with(
        kdf: KdfParams,
        salt: [u8; SALT_LEN],
        kek: Zeroizing<[u8; KEY_LEN]>,
        header: &[u8],
        rest: &[u8],
    ) -> Result<Vault, VaultError> {
        let key_nonce = &rest[..NONCE_LEN];
        let wrapped = &rest[NONCE_LEN..NONCE_LEN + WRAPPED_LEN];
        let data_nonce = &rest[NONCE_LEN + WRAPPED_LEN..2 * NONCE_LEN + WRAPPED_LEN];
        let data = &rest[2 * NONCE_LEN + WRAPPED_LEN..];
        let key_bytes = open(&kek, key_nonce, wrapped, header)?;
        let mut vault_key = Zeroizing::new([0u8; KEY_LEN]);
        vault_key.copy_from_slice(&key_bytes);
        let json = open(&vault_key, data_nonce, data, header)?;
        let contents: Contents =
            serde_json::from_slice(&json).map_err(|_| VaultError::BadFormat)?;
        Ok(Vault {
            kdf,
            salt,
            kek,
            vault_key,
            contents,
        })
    }

    /// The key-encryption key derived from the master password. The app keeps
    /// it wrapped by a biometric-bound Keystore key for fingerprint unlock;
    /// it changes whenever the master password does.
    pub fn kek(&self) -> Zeroizing<[u8; KEY_LEN]> {
        self.kek.clone()
    }

    /// Unlocks with a KEK from [Vault::kek] instead of the password.
    pub fn unlock_with_kek(file: &[u8], kek: &[u8]) -> Result<Vault, VaultError> {
        let (kdf, salt, header, rest) = Self::parse(file)?;
        if kek.len() != KEY_LEN {
            return Err(VaultError::Decrypt);
        }
        let mut k = Zeroizing::new([0u8; KEY_LEN]);
        k.copy_from_slice(kek);
        Self::open_with(kdf, salt, k, header, rest)
    }

    /// Serializes and encrypts the vault. Fresh nonces are used every time.
    pub fn to_bytes(&self) -> Vec<u8> {
        let header = header_bytes(&self.kdf, &self.salt);
        let key_nonce = random::<NONCE_LEN>();
        let data_nonce = random::<NONCE_LEN>();
        let wrapped = seal(&self.kek, &key_nonce, self.vault_key.as_ref(), &header);
        let json =
            Zeroizing::new(serde_json::to_vec(&self.contents).expect("vault contents serialize"));
        let data = seal(&self.vault_key, &data_nonce, &json, &header);

        let mut out = header;
        out.extend_from_slice(&key_nonce);
        out.extend_from_slice(&wrapped);
        out.extend_from_slice(&data_nonce);
        out.extend_from_slice(&data);
        out
    }

    /// Changes the master password. Uses a new salt; entries are not re-encrypted
    /// with a new key, only the vault key is re-wrapped.
    pub fn change_password(
        &mut self,
        new_password: &[u8],
        kdf: KdfParams,
    ) -> Result<(), VaultError> {
        let salt = random::<SALT_LEN>();
        self.kek = kdf.derive(new_password, &salt)?;
        self.salt = salt;
        self.kdf = kdf;
        Ok(())
    }

    /// Writes an encrypted export protected by a separate password. The export
    /// has its own salt and vault key, so it shares nothing with the live vault.
    pub fn export_encrypted(
        &self,
        export_password: &[u8],
        kdf: KdfParams,
    ) -> Result<Vec<u8>, VaultError> {
        let mut copy = Vault::create(export_password, kdf)?;
        copy.contents.next_id = self.contents.next_id;
        copy.contents.logins = self.contents.logins.clone();
        Ok(copy.to_bytes())
    }

    /// Merges logins from another vault (e.g. an encrypted export), skipping
    /// exact duplicates. Returns how many were added.
    pub fn merge_from(&mut self, other: &Vault) -> usize {
        let mut added = 0;
        for l in &other.contents.logins {
            let dup = self.contents.logins.iter().any(|e| {
                e.origin == l.origin && e.username == l.username && e.password == l.password
            });
            if !dup {
                self.add(NewLogin {
                    origin: l.origin.clone(),
                    username: l.username.clone(),
                    password: l.password.clone(),
                    notes: l.notes.clone(),
                });
                added += 1;
            }
        }
        added
    }

    pub fn kdf_params(&self) -> KdfParams {
        self.kdf
    }

    pub fn logins(&self) -> &[Login] {
        &self.contents.logins
    }

    /// Logins saved for the same origin as `origin`.
    pub fn find_for_origin(&self, origin: &str) -> Vec<&Login> {
        let o = normalize_origin(origin);
        self.contents
            .logins
            .iter()
            .filter(|l| l.origin == o)
            .collect()
    }

    /// Logins for a site and its subdomains, as Gecko asks for them: by
    /// domain ("example.com"), so a login saved on accounts.example.com or
    /// www.example.com is found too. Gecko then picks the ones whose origin
    /// fits the page. Accepts a bare domain or an origin.
    pub fn find_for_domain(&self, domain: &str) -> Vec<&Login> {
        let d = normalize_origin(domain);
        let d = d.split_once("://").map(|(_, h)| h).unwrap_or(&d);
        let d = d.rsplit_once(':').map(|(h, _)| h).unwrap_or(d);
        let d = d.strip_prefix("www.").unwrap_or(d);
        if d.is_empty() {
            return Vec::new();
        }
        self.contents
            .logins
            .iter()
            .filter(|l| {
                let host = l
                    .origin
                    .split_once("://")
                    .map(|(_, h)| h)
                    .unwrap_or(&l.origin);
                let host = host.rsplit_once(':').map(|(h, _)| h).unwrap_or(host);
                host == d || host.ends_with(&format!(".{d}"))
            })
            .collect()
    }

    pub fn add(&mut self, new: NewLogin) -> u64 {
        let id = self.contents.next_id;
        self.contents.next_id += 1;
        let t = now();
        self.contents.logins.push(Login {
            id,
            origin: normalize_origin(&new.origin),
            username: new.username.clone(),
            password: new.password.clone(),
            notes: new.notes.clone(),
            created: t,
            updated: t,
        });
        id
    }

    pub fn update(&mut self, id: u64, new: NewLogin) -> Result<(), VaultError> {
        let l = self
            .contents
            .logins
            .iter_mut()
            .find(|l| l.id == id)
            .ok_or(VaultError::NotFound)?;
        l.origin = normalize_origin(&new.origin);
        l.username = new.username.clone();
        l.password = new.password.clone();
        l.notes = new.notes.clone();
        l.updated = now();
        Ok(())
    }

    pub fn remove(&mut self, id: u64) -> Result<(), VaultError> {
        let pos = self
            .contents
            .logins
            .iter()
            .position(|l| l.id == id)
            .ok_or(VaultError::NotFound)?;
        self.contents.logins.remove(pos);
        Ok(())
    }
}

#[cfg(test)]
mod kek_tests {
    use super::*;

    #[test]
    fn unlock_with_kek() {
        let kdf = KdfParams {
            m_kib: 8,
            t: 1,
            p: 1,
        };
        let mut v = Vault::create(b"pw", kdf).unwrap();
        v.add(NewLogin {
            origin: "https://a.com".into(),
            username: "u".into(),
            password: "p".into(),
            notes: String::new(),
        });
        let file = v.to_bytes();
        let kek = v.kek();
        let w = Vault::unlock_with_kek(&file, kek.as_ref()).unwrap();
        assert_eq!(w.logins().len(), 1);
        assert_eq!(
            Vault::unlock_with_kek(&file, &[0u8; 32]).err(),
            Some(VaultError::Decrypt)
        );
        assert_eq!(
            Vault::unlock_with_kek(&file, &[0u8; 3]).err(),
            Some(VaultError::Decrypt)
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Cheap parameters so tests run fast; real vaults use KdfParams::DEFAULT.
    const TEST_KDF: KdfParams = KdfParams {
        m_kib: 1024,
        t: 1,
        p: 1,
    };

    fn sample() -> Vault {
        let mut v = Vault::create(b"correct horse", TEST_KDF).unwrap();
        v.add(NewLogin {
            origin: "https://Example.com:443/login?x=1".into(),
            username: "hael".into(),
            password: "s3cret".into(),
            notes: String::new(),
        });
        v
    }

    #[test]
    fn rejects_huge_kdf_costs_from_a_file() {
        let mut bytes = sample().to_bytes();
        // m_kib at offset 5: ask for ~4 TiB.
        bytes[5..9].copy_from_slice(&u32::MAX.to_le_bytes());
        assert_eq!(
            Vault::unlock(&bytes, b"correct horse").err(),
            Some(VaultError::BadKdfParams)
        );
        let mut bytes = sample().to_bytes();
        // t at offset 9: a billion passes.
        bytes[9..13].copy_from_slice(&1_000_000_000u32.to_le_bytes());
        assert_eq!(
            Vault::unlock(&bytes, b"correct horse").err(),
            Some(VaultError::BadKdfParams)
        );
        let mut bytes = sample().to_bytes();
        bytes[13..17].copy_from_slice(&64u32.to_le_bytes());
        assert_eq!(
            Vault::unlock(&bytes, b"correct horse").err(),
            Some(VaultError::BadKdfParams)
        );
    }

    #[test]
    fn round_trip() {
        let v = sample();
        let bytes = v.to_bytes();
        let u = Vault::unlock(&bytes, b"correct horse").unwrap();
        assert_eq!(u.logins(), v.logins());
        assert_eq!(u.logins()[0].origin, "https://example.com");
        assert_eq!(u.kdf_params(), TEST_KDF);
    }

    #[test]
    fn wrong_password_fails() {
        let bytes = sample().to_bytes();
        assert_eq!(
            Vault::unlock(&bytes, b"wrong").err(),
            Some(VaultError::Decrypt)
        );
    }

    #[test]
    fn tampering_is_detected() {
        let bytes = sample().to_bytes();
        // Flip a bit in the data, in the wrapped key, and in the header (KDF t).
        for idx in [bytes.len() - 1, HEADER_LEN + NONCE_LEN + 3, 9] {
            let mut b = bytes.clone();
            b[idx] ^= 1;
            assert!(
                Vault::unlock(&b, b"correct horse").is_err(),
                "tamper at {idx} not detected"
            );
        }
    }

    #[test]
    fn bad_format() {
        assert_eq!(
            Vault::unlock(b"nope", b"x").err(),
            Some(VaultError::BadFormat)
        );
        let mut b = sample().to_bytes();
        b[4] = 9;
        assert_eq!(
            Vault::unlock(&b, b"correct horse").err(),
            Some(VaultError::UnsupportedVersion(9))
        );
    }

    #[test]
    fn nonces_change_every_save() {
        let v = sample();
        assert_ne!(v.to_bytes(), v.to_bytes());
    }

    #[test]
    fn change_password() {
        let mut v = sample();
        v.change_password(b"new pass", TEST_KDF).unwrap();
        let bytes = v.to_bytes();
        assert!(Vault::unlock(&bytes, b"correct horse").is_err());
        assert_eq!(
            Vault::unlock(&bytes, b"new pass").unwrap().logins().len(),
            1
        );
    }

    #[test]
    fn crud_and_lookup() {
        let mut v = sample();
        let id = v.add(NewLogin {
            origin: "http://other.org".into(),
            username: "a".into(),
            password: "b".into(),
            notes: "n".into(),
        });
        assert_eq!(v.find_for_origin("https://example.com/").len(), 1);
        assert_eq!(v.find_for_origin("http://other.org:80").len(), 1);
        assert!(v.find_for_origin("https://other.org").is_empty());
        v.update(
            id,
            NewLogin {
                origin: "http://other.org".into(),
                username: "a".into(),
                password: "c".into(),
                notes: String::new(),
            },
        )
        .unwrap();
        assert_eq!(v.find_for_origin("http://other.org")[0].password, "c");
        v.remove(id).unwrap();
        assert_eq!(v.remove(id).err(), Some(VaultError::NotFound));
        assert_eq!(v.logins().len(), 1);
        v.add(NewLogin {
            origin: "http://other.org".into(),
            username: "a".into(),
            password: "b".into(),
            notes: String::new(),
        });
        v.add(NewLogin {
            origin: "https://accounts.other.org".into(),
            username: "sub".into(),
            password: "d".into(),
            notes: String::new(),
        });
        assert_eq!(v.find_for_domain("other.org").len(), 2);
        assert_eq!(v.find_for_domain("www.other.org").len(), 2);
        assert_eq!(v.find_for_domain("https://other.org").len(), 2);
        assert!(v.find_for_domain("notother.org").is_empty());
        assert!(v.find_for_domain("org.evil").is_empty());
        assert!(v.find_for_domain("").is_empty());
    }

    #[test]
    fn encrypted_export_and_merge() {
        let v = sample();
        let export = v.export_encrypted(b"export pw", TEST_KDF).unwrap();
        assert!(Vault::unlock(&export, b"correct horse").is_err());
        let e = Vault::unlock(&export, b"export pw").unwrap();
        let mut other = Vault::create(b"x", TEST_KDF).unwrap();
        assert_eq!(other.merge_from(&e), 1);
        assert_eq!(other.merge_from(&e), 0, "duplicates are skipped");
    }
}
