//! Keys, hashes, encryption and the API Token format (ADR-0009). No I/O besides the system random source.
//!
//! Every key is derived from `MATARA_SECRET_KEY` with HKDF-SHA256 (salt `matara-v1`) under its own `info` label,
//! so the keys are independent of each other.

use argon2::{
    Argon2,
    password_hash::{PasswordHash, PasswordHasher, PasswordVerifier, SaltString},
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use chacha20poly1305::{
    XChaCha20Poly1305,
    aead::{Aead, KeyInit, Payload},
};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use sha2::Sha256;
use std::{fmt, sync::OnceLock};

const SALT: &[u8] = b"matara-v1";
const NONCE_LEN: usize = 24;

type HmacSha256 = Hmac<Sha256>;

/// Fill `buf` from the operating system's random source. A failing source is not recoverable.
pub fn random_bytes<const N: usize>() -> [u8; N] {
    let mut buf = [0u8; N];
    getrandom::fill(&mut buf).expect("the system random source is available");
    buf
}

/// The sub-keys of one Instance. Never printed.
#[derive(Clone)]
pub struct Keys {
    token: [u8; 32],
    session_refresh: [u8; 32],
    session_cookie: [u8; 32],
    csrf: [u8; 32],
    encrypt: [u8; 32],
    idempotency_body: [u8; 32],
    idempotency_fingerprint: [u8; 32],
}

impl fmt::Debug for Keys {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Keys([redacted])")
    }
}

impl Keys {
    /// Derive every sub-key from the decoded `MATARA_SECRET_KEY` (at least 32 bytes, checked by `Config`).
    pub fn derive(secret_key: &[u8]) -> Keys {
        let hk = Hkdf::<Sha256>::new(Some(SALT), secret_key);
        let sub = |info: &str| {
            let mut okm = [0u8; 32];
            hk.expand(info.as_bytes(), &mut okm)
                .expect("32 bytes is a valid HKDF output length");
            okm
        };
        Keys {
            token: sub("api-token"),
            session_refresh: sub("session-refresh"),
            session_cookie: sub("session-cookie"),
            csrf: sub("csrf"),
            encrypt: sub("encrypt"),
            idempotency_body: sub("idempotency-body"),
            idempotency_fingerprint: sub("idempotency-fingerprint"),
        }
    }

    /// `HMAC-SHA256(k_token, whole token)`: what `api_tokens.secret_hash` holds.
    pub fn hash_token(&self, token: &str) -> [u8; 32] {
        hmac(&self.token, token.as_bytes())
    }

    /// Constant-time check of a presented token against a stored hash.
    pub fn verify_token(&self, token: &str, stored: &[u8]) -> bool {
        let mut mac =
            <HmacSha256 as Mac>::new_from_slice(&self.token).expect("HMAC takes any key length");
        mac.update(token.as_bytes());
        mac.verify_slice(stored).is_ok()
    }

    /// `HMAC-SHA256(k_refresh, value)`.
    pub fn hash_refresh_token(&self, value: &str) -> [u8; 32] {
        hmac(&self.session_refresh, value.as_bytes())
    }

    /// `HMAC-SHA256(k_cookie, data)`, signing the access cookie.
    pub fn sign_cookie(&self, data: &[u8]) -> [u8; 32] {
        hmac(&self.session_cookie, data)
    }

    /// Constant-time check of an access cookie signature.
    pub fn verify_cookie(&self, data: &[u8], sig: &[u8]) -> bool {
        let mut mac = <HmacSha256 as Mac>::new_from_slice(&self.session_cookie)
            .expect("HMAC takes any key length");
        mac.update(data);
        mac.verify_slice(sig).is_ok()
    }

    /// `HMAC-SHA256(k_csrf, data)`; the page CSRF token is this over the Session id.
    pub fn csrf(&self, data: &[u8]) -> [u8; 32] {
        hmac(&self.csrf, data)
    }

    /// Constant-time check of a CSRF token against `data`.
    pub fn verify_csrf(&self, data: &[u8], sig: &[u8]) -> bool {
        let mut mac =
            <HmacSha256 as Mac>::new_from_slice(&self.csrf).expect("HMAC takes any key length");
        mac.update(data);
        mac.verify_slice(sig).is_ok()
    }

    /// XChaCha20-Poly1305 under `k_encrypt`; the result is `nonce ‖ ciphertext`. `aad` binds it to its row.
    pub fn encrypt(&self, plaintext: &[u8], aad: &[u8]) -> Vec<u8> {
        seal(&self.encrypt, plaintext, aad)
    }

    /// Like `encrypt`, under its own sub-key: the stored response bodies of the idempotency store (ADR-0006).
    pub fn seal_idempotent(&self, plaintext: &[u8], aad: &[u8]) -> Vec<u8> {
        seal(&self.idempotency_body, plaintext, aad)
    }

    pub fn open_idempotent(&self, sealed: &[u8], aad: &[u8]) -> Option<Vec<u8>> {
        open(&self.idempotency_body, sealed, aad)
    }

    /// `HMAC-SHA256(k_idempotency_fingerprint, data)`: the keyed fingerprint of a request, so a stored value
    /// cannot be used to guess the (possibly secret) body offline.
    pub fn idempotency_fingerprint(&self, data: &[u8]) -> [u8; 32] {
        hmac(&self.idempotency_fingerprint, data)
    }

    /// The inverse of `encrypt`; `None` when the data, the key or the `aad` is not the one it was made with.
    pub fn decrypt(&self, sealed: &[u8], aad: &[u8]) -> Option<Vec<u8>> {
        open(&self.encrypt, sealed, aad)
    }
}

fn seal(key: &[u8; 32], plaintext: &[u8], aad: &[u8]) -> Vec<u8> {
    let nonce = random_bytes::<NONCE_LEN>();
    let ct = XChaCha20Poly1305::new(key.into())
        .encrypt(
            (&nonce).into(),
            Payload {
                msg: plaintext,
                aad,
            },
        )
        .expect("encrypting in memory does not fail");
    let mut out = nonce.to_vec();
    out.extend_from_slice(&ct);
    out
}

fn open(key: &[u8; 32], sealed: &[u8], aad: &[u8]) -> Option<Vec<u8>> {
    if sealed.len() < NONCE_LEN {
        return None;
    }
    let (nonce, ct) = sealed.split_at(NONCE_LEN);
    let nonce: [u8; NONCE_LEN] = nonce.try_into().ok()?;
    XChaCha20Poly1305::new(key.into())
        .decrypt((&nonce).into(), Payload { msg: ct, aad })
        .ok()
}

/// Comparison of two byte strings whose time does not depend on where they differ.
pub fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

fn hmac(key: &[u8], data: &[u8]) -> [u8; 32] {
    let mut mac = <HmacSha256 as Mac>::new_from_slice(key).expect("HMAC takes any key length");
    mac.update(data);
    mac.finalize().into_bytes().into()
}

// ---------------------------------------------------------------- API Token format

pub const TOKEN_PREFIX_LEN: usize = 16;
const TOKEN_LEN: usize = 4 + 12 + 1 + 43;
const BASE32: &[u8; 32] = b"abcdefghijklmnopqrstuvwxyz234567";

/// A freshly generated API Token: the whole secret (shown once) and its `prefix` (stored, shown, unique).
pub struct NewToken {
    pub secret: String,
    pub prefix: String,
}

impl fmt::Debug for NewToken {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("NewToken")
            .field("prefix", &self.prefix)
            .finish_non_exhaustive()
    }
}

/// `mtr_` + 12 base32 characters (60 random bits, lowercase) + `_` + 43 base64url characters (32 random bytes).
pub fn generate_token() -> NewToken {
    let id: [u8; 8] = random_bytes();
    let bits = u64::from_be_bytes(id) >> 4; // 60 bits
    let public: String = (0..12)
        .map(|i| char::from(BASE32[((bits >> (55 - 5 * i)) & 31) as usize]))
        .collect();
    let secret = URL_SAFE_NO_PAD.encode(random_bytes::<32>());
    let token = format!("mtr_{public}_{secret}");
    let prefix = token[..TOKEN_PREFIX_LEN].to_owned();
    NewToken {
        secret: token,
        prefix,
    }
}

/// The prefix of a well-formed token, or `None` for anything that is not the format (so no lookup is needed).
pub fn parse_token(token: &str) -> Option<&str> {
    let b = token.as_bytes();
    let well_formed = b.len() == TOKEN_LEN
        && token.starts_with("mtr_")
        && b[4..16].iter().all(|c| BASE32.contains(c))
        && b[16] == b'_'
        && b[17..]
            .iter()
            .all(|c| c.is_ascii_alphanumeric() || *c == b'-' || *c == b'_');
    well_formed.then(|| &token[..TOKEN_PREFIX_LEN])
}

// ---------------------------------------------------------------- Passwords (Argon2id)

fn argon2() -> Argon2<'static> {
    // the crate defaults are Argon2id v19 with m = 19 MiB, t = 2, p = 1 (ADR-0009)
    Argon2::default()
}

/// An Argon2id PHC string with a fresh salt.
pub fn hash_password(password: &str) -> String {
    let salt = SaltString::encode_b64(&random_bytes::<16>()).expect("16 bytes is a valid salt");
    argon2()
        .hash_password(password.as_bytes(), &salt)
        .expect("hashing a password does not fail")
        .to_string()
}

/// Verify `password` against a PHC string. `None` (no such credential) verifies against a dummy hash, so a missing
/// account costs the same time as a wrong password, and is always `false`.
pub fn verify_password(stored: Option<&str>, password: &str) -> bool {
    static DUMMY: OnceLock<String> = OnceLock::new();
    let phc = stored.unwrap_or_else(|| DUMMY.get_or_init(|| hash_password("matara-dummy")));
    let Ok(parsed) = PasswordHash::new(phc) else {
        return false;
    };
    let ok = argon2()
        .verify_password(password.as_bytes(), &parsed)
        .is_ok();
    ok && stored.is_some()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn keys() -> Keys {
        Keys::derive(&[7u8; 40])
    }

    #[test]
    fn sub_keys_are_distinct_and_deterministic() {
        let a = keys();
        let b = keys();
        assert_eq!(a.token, b.token);
        let all = [
            a.token,
            a.session_refresh,
            a.session_cookie,
            a.csrf,
            a.encrypt,
        ];
        for (i, x) in all.iter().enumerate() {
            for y in &all[i + 1..] {
                assert_ne!(x, y);
            }
        }
        assert_ne!(Keys::derive(&[8u8; 40]).token, a.token);
    }

    #[test]
    fn token_format() {
        let t = generate_token();
        assert_eq!(t.secret.len(), 60);
        assert!(t.secret.starts_with("mtr_"));
        assert_eq!(&t.secret[..16], t.prefix);
        assert_eq!(t.secret.as_bytes()[16], b'_');
        assert_eq!(parse_token(&t.secret), Some(t.prefix.as_str()));
        assert_ne!(generate_token().secret, t.secret);
    }

    #[test]
    fn malformed_tokens_are_not_parsed() {
        let good = generate_token().secret;
        assert!(parse_token("nope").is_none());
        assert!(parse_token("").is_none());
        assert!(parse_token(&good[..59]).is_none());
        assert!(parse_token(&format!("{good}A")).is_none());
        assert!(parse_token(&good.replacen("mtr_", "mtx_", 1)).is_none());
        assert!(parse_token(&good.replacen('_', "-", 2)).is_none());
        let upper = format!("mtr_{}{}", "A".repeat(12), &good[16..]);
        assert!(parse_token(&upper).is_none(), "the public id is lowercase");
        assert!(parse_token(&format!("mtr_aaaaaaaaaaaa_{}", "A".repeat(43))).is_some());
    }

    #[test]
    fn token_hash_verifies_only_the_same_token_and_key() {
        let k = keys();
        let t = generate_token();
        let h = k.hash_token(&t.secret);
        assert!(k.verify_token(&t.secret, &h));
        assert!(!k.verify_token(&generate_token().secret, &h));
        assert!(!k.verify_token(&t.secret, &h[..31]));
        assert!(!Keys::derive(&[8u8; 40]).verify_token(&t.secret, &h));
        assert_ne!(&h[..], t.secret.as_bytes());
    }

    #[test]
    fn aead_round_trip_and_binding() {
        let k = keys();
        let sealed = k.encrypt(b"refresh", b"session-1");
        assert_ne!(k.encrypt(b"refresh", b"session-1"), sealed, "fresh nonce");
        assert_eq!(
            k.decrypt(&sealed, b"session-1").as_deref(),
            Some(&b"refresh"[..])
        );
        assert!(k.decrypt(&sealed, b"session-2").is_none());
        assert!(
            Keys::derive(&[8u8; 40])
                .decrypt(&sealed, b"session-1")
                .is_none()
        );
        let mut bad = sealed.clone();
        *bad.last_mut().unwrap() ^= 1;
        assert!(k.decrypt(&bad, b"session-1").is_none());
        assert!(k.decrypt(&sealed[..10], b"session-1").is_none());
    }

    #[test]
    fn cookie_signature() {
        let k = keys();
        let sig = k.sign_cookie(b"data");
        assert!(k.verify_cookie(b"data", &sig));
        assert!(!k.verify_cookie(b"datb", &sig));
        assert_ne!(k.csrf(b"data"), sig);
        assert_ne!(k.hash_refresh_token("data"), sig);
    }

    #[test]
    fn passwords_are_argon2id() {
        let h = hash_password("correct horse");
        assert!(h.starts_with("$argon2id$v=19$m=19456,t=2,p=1$"), "{h}");
        assert!(verify_password(Some(&h), "correct horse"));
        assert!(!verify_password(Some(&h), "wrong"));
        assert!(!verify_password(None, "correct horse"));
        assert!(!verify_password(Some("not a hash"), "x"));
        assert_ne!(hash_password("correct horse"), h, "salted");
    }
}
