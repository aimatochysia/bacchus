// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! App-lock PIN hashing and password generation.

use argon2::{Algorithm, Argon2, Params, Version};
use rand_core::{OsRng, RngCore};
use zeroize::Zeroizing;

/// Lighter than the vault KDF: the PIN only gates the UI (the store key lives
/// in the Keystore), and it is checked on every app open.
const PIN_M_KIB: u32 = 19 * 1024;
const PIN_T: u32 = 2;

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn unhex(s: &str) -> Option<Vec<u8>> {
    if !s.len().is_multiple_of(2) {
        return None;
    }
    (0..s.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(s.get(i..i + 2)?, 16).ok())
        .collect()
}

fn derive(pin: &[u8], salt: &[u8], m: u32, t: u32) -> Option<Zeroizing<[u8; 32]>> {
    // A tampered stored hash must not make checking a PIN hang the app.
    if m > crate::KdfParams::MAX.m_kib || t > crate::KdfParams::MAX.t {
        return None;
    }
    let params = Params::new(m, t, 1, Some(32)).ok()?;
    let mut out = Zeroizing::new([0u8; 32]);
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into(pin, salt, out.as_mut())
        .ok()?;
    Some(out)
}

/// `argon2id$m$t$salt$hash`
pub fn hash_pin(pin: &str) -> String {
    let mut salt = [0u8; 16];
    OsRng.fill_bytes(&mut salt);
    let h = derive(pin.as_bytes(), &salt, PIN_M_KIB, PIN_T).expect("valid argon2 params");
    format!(
        "argon2id${PIN_M_KIB}${PIN_T}${}${}",
        hex(&salt),
        hex(h.as_ref())
    )
}

pub fn verify_pin(stored: &str, pin: &str) -> bool {
    let parts: Vec<&str> = stored.split('$').collect();
    let [alg, m, t, salt, hash] = parts.as_slice() else {
        return false;
    };
    if *alg != "argon2id" {
        return false;
    }
    let (Ok(m), Ok(t), Some(salt), Some(hash)) = (m.parse(), t.parse(), unhex(salt), unhex(hash))
    else {
        return false;
    };
    let Some(h) = derive(pin.as_bytes(), &salt, m, t) else {
        return false;
    };
    // Constant-time compare.
    h.len() == hash.len() && h.iter().zip(&hash).fold(0u8, |a, (x, y)| a | (x ^ y)) == 0
}

const LOWER: &[u8] = b"abcdefghijkmnopqrstuvwxyz";
const UPPER: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZ";
const DIGITS: &[u8] = b"23456789";
const SYMBOLS: &[u8] = b"!@#$%^&*-_=+?";

fn pick(set: &[u8]) -> u8 {
    // Rejection sampling: no modulo bias.
    let limit = 256 - (256 % set.len());
    loop {
        let mut b = [0u8; 1];
        OsRng.fill_bytes(&mut b);
        if (b[0] as usize) < limit {
            return set[b[0] as usize % set.len()];
        }
    }
}

/// A random password with at least one of each enabled character class.
pub fn generate_password(len: usize, symbols: bool) -> Zeroizing<String> {
    let len = len.clamp(8, 128);
    let mut classes: Vec<&[u8]> = vec![LOWER, UPPER, DIGITS];
    if symbols {
        classes.push(SYMBOLS);
    }
    let all: Vec<u8> = classes.concat();
    let mut out: Vec<u8> = classes.iter().map(|c| pick(c)).collect();
    while out.len() < len {
        out.push(pick(&all));
    }
    // Fisher-Yates shuffle so the guaranteed characters aren't up front.
    for i in (1..out.len()).rev() {
        let mut b = [0u8; 8];
        OsRng.fill_bytes(&mut b);
        let j = (u64::from_le_bytes(b) % (i as u64 + 1)) as usize;
        out.swap(i, j);
    }
    Zeroizing::new(String::from_utf8(out).expect("ASCII"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pin_round_trip() {
        let h = hash_pin("123456");
        assert!(verify_pin(&h, "123456"));
        assert!(!verify_pin(&h, "123457"));
        assert!(!verify_pin("garbage", "123456"));
        assert_ne!(hash_pin("123456"), h, "salted");
    }

    #[test]
    fn generator() {
        let p = generate_password(20, true);
        assert_eq!(p.len(), 20);
        assert!(p.bytes().any(|c| c.is_ascii_digit()));
        assert!(p.bytes().any(|c| c.is_ascii_uppercase()));
        assert!(p.bytes().any(|c| SYMBOLS.contains(&c)));
        assert!(!generate_password(12, false)
            .bytes()
            .any(|c| SYMBOLS.contains(&c)));
        assert_eq!(generate_password(2, false).len(), 8);
    }
}
