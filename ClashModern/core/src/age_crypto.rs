//! Thin wrapper around the official pure-Rust `age` crate (v0.13.x) for backup
//! archive encryption. Supports:
//! - Passphrase (`scrypt`) encryption/decryption
//! - Post-quantum hybrid recipient/identity (`mlkem768x25519`, `age1pq1...` /
//!   `AGE-SECRET-KEY-PQ-...`) encryption/decryption
//! - Classic `x25519` (`age1...` / `AGE-SECRET-KEY-1...`) fallback via default
//!   `legacy` feature

use age::secrecy::{ExposeSecret, SecretString};
use std::str::FromStr;

/// `age` v1 binary header prefix.
pub const AGE_HEADER: &[u8] = b"age-encryption.org/v1\n";

/// Default scrypt work factor (`N = 2^15 = 32768`, `r = 8`, `p = 1`, 32 MiB RAM).
/// Balances brute-force resistance with mobile/desktop memory budgets.
pub const DEFAULT_LOG_N: u8 = 15;
const MIN_LOG_N: u8 = 1;
const MAX_LOG_N: u8 = 20;

/// Returns `true` when `data` begins with the `age` v1 header line.
pub fn is_age_encrypted(data: &[u8]) -> bool {
    data.starts_with(AGE_HEADER)
}

/// Encrypt `plaintext` using `age` v1 passphrase (`scrypt`) encryption with
/// [`DEFAULT_LOG_N`].
pub fn encrypt_with_passphrase(plaintext: &[u8], passphrase: &str) -> Result<Vec<u8>, String> {
    encrypt_with_passphrase_log_n(plaintext, passphrase, DEFAULT_LOG_N)
}

/// Encrypt `plaintext` using `age` v1 passphrase (`scrypt`) encryption with an
/// explicit scrypt `log_n` (primarily for fast unit tests).
pub fn encrypt_with_passphrase_log_n(
    plaintext: &[u8],
    passphrase: &str,
    log_n: u8,
) -> Result<Vec<u8>, String> {
    if passphrase.is_empty() {
        return Err("passphrase must not be empty".into());
    }
    if !(MIN_LOG_N..=MAX_LOG_N).contains(&log_n) {
        return Err(format!("invalid scrypt work factor: {log_n}"));
    }
    let mut recipient = age::scrypt::Recipient::new(SecretString::from(passphrase.to_owned()));
    recipient.set_work_factor(log_n);
    age::encrypt(&recipient, plaintext).map_err(|e| e.to_string())
}

/// Decrypt an `age` v1 passphrase (`scrypt`) ciphertext.
pub fn decrypt_with_passphrase(ciphertext: &[u8], passphrase: &str) -> Result<Vec<u8>, String> {
    if passphrase.is_empty() {
        return Err("passphrase is required to decrypt backup".into());
    }
    let identity = age::scrypt::Identity::new(SecretString::from(passphrase.to_owned()));
    age::decrypt(&identity, ciphertext).map_err(|e| e.to_string())
}

/// Generate a new post-quantum hybrid (`mlkem768x25519`) age identity and
/// corresponding recipient string.
///
/// Returns `(identity_str, recipient_str)` where `identity_str` starts with
/// `AGE-SECRET-KEY-PQ-` and `recipient_str` starts with `age1pq1`.
pub fn generate_pq_identity() -> (String, String) {
    let identity = age::pq::Identity::generate();
    let recipient = identity.to_public();
    (
        identity.to_string().expose_secret().to_owned(),
        recipient.to_string(),
    )
}

/// Generate a fresh backup recipient key pair.
///
/// The `age` crate is built with post-quantum hybrid support enabled, so this
/// always returns an `mlkem768x25519` pair. Returns `(public_key, secret_key)`
/// where `public_key` starts with `age1pq1` and `secret_key` starts with
/// `AGE-SECRET-KEY-PQ-`.
pub fn generate_keypair() -> (String, String) {
    let (secret_key, public_key) = generate_pq_identity();
    (public_key, secret_key)
}

/// Encrypt `plaintext` to a post-quantum hybrid (`age1pq1...`) recipient or,
/// for backwards compatibility with existing keys, a classic `x25519`
/// (`age1...`) recipient.
#[allow(deprecated)]
pub fn encrypt_with_recipient(plaintext: &[u8], recipient_str: &str) -> Result<Vec<u8>, String> {
    let trimmed = recipient_str.trim();
    if trimmed.is_empty() {
        return Err("recipient must not be empty".into());
    }
    if let Ok(pq_recipient) = age::pq::Recipient::from_str(trimmed) {
        return age::encrypt(&pq_recipient, plaintext).map_err(|e| e.to_string());
    }
    if let Ok(classic_recipient) = age::x25519::Recipient::from_str(trimmed) {
        return age::encrypt(&classic_recipient, plaintext).map_err(|e| e.to_string());
    }
    Err("invalid age recipient (expected age1pq1... or age1...)".into())
}

/// Decrypt an `age` ciphertext with a post-quantum hybrid
/// (`AGE-SECRET-KEY-PQ-...`) identity or, for backwards compatibility with
/// existing keys, a classic `x25519` (`AGE-SECRET-KEY-1...`) identity.
#[allow(deprecated)]
pub fn decrypt_with_identity(ciphertext: &[u8], identity_str: &str) -> Result<Vec<u8>, String> {
    let trimmed = identity_str.trim();
    if trimmed.is_empty() {
        return Err("identity is required to decrypt backup".into());
    }
    if let Ok(pq_identity) = age::pq::Identity::from_str(trimmed) {
        return age::decrypt(&pq_identity, ciphertext).map_err(|e| e.to_string());
    }
    if let Ok(classic_identity) = age::x25519::Identity::from_str(trimmed) {
        return age::decrypt(&classic_identity, ciphertext).map_err(|e| e.to_string());
    }
    Err("invalid age identity (expected AGE-SECRET-KEY-PQ-... or AGE-SECRET-KEY-1...)".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scrypt_roundtrip_empty_small_and_multichunk() {
        for size in [0usize, 1, 17, 65536, 65536 + 123] {
            let plain: Vec<u8> = (0..size)
                .map(|i| (i.wrapping_mul(31) % 251) as u8)
                .collect();
            let enc = encrypt_with_passphrase_log_n(&plain, "hunter2-中文", 10).unwrap();
            assert!(is_age_encrypted(&enc));
            let dec = decrypt_with_passphrase(&enc, "hunter2-中文").unwrap();
            assert_eq!(dec, plain, "size={size}");
        }
    }

    #[test]
    fn scrypt_wrong_passphrase_and_tampering_rejected() {
        let enc = encrypt_with_passphrase_log_n(b"secret backup zip", "correct horse", 10).unwrap();
        assert!(decrypt_with_passphrase(&enc, "wrong horse").is_err());
        assert!(decrypt_with_passphrase(&enc, "").is_err());
        let mut tampered = enc.clone();
        let last = tampered.len() - 1;
        tampered[last] ^= 0x01;
        assert!(decrypt_with_passphrase(&tampered, "correct horse").is_err());
    }

    #[test]
    fn pq_mlkem768x25519_keygen_and_roundtrip() {
        let (identity, recipient) = generate_pq_identity();
        assert!(
            identity.starts_with("AGE-SECRET-KEY-PQ-"),
            "unexpected identity prefix: {identity}"
        );
        assert!(
            recipient.starts_with("age1pq1"),
            "unexpected recipient prefix: {recipient}"
        );

        let plaintext = b"post-quantum mlkem768x25519 payload";
        let enc = encrypt_with_recipient(plaintext, &recipient).unwrap();
        assert!(is_age_encrypted(&enc));
        let dec = decrypt_with_identity(&enc, &identity).unwrap();
        assert_eq!(dec, plaintext);

        let (wrong_identity, _) = generate_pq_identity();
        assert!(decrypt_with_identity(&enc, &wrong_identity).is_err());
        assert!(decrypt_with_identity(&enc, "").is_err());
        assert!(encrypt_with_recipient(plaintext, "not-a-recipient").is_err());
    }

    #[test]
    fn generated_keypair_encrypts_and_decrypts() {
        let (public_key, secret_key) = generate_keypair();
        assert!(public_key.starts_with("age1pq1"), "{public_key}");
        assert!(
            secret_key.starts_with("AGE-SECRET-KEY-PQ-"),
            "{secret_key}"
        );

        let plaintext = b"backup payload encrypted to generated public key";
        let enc = encrypt_with_recipient(plaintext, &public_key).unwrap();
        assert!(is_age_encrypted(&enc));
        assert_eq!(
            decrypt_with_identity(&enc, &secret_key).unwrap(),
            plaintext
        );
    }

    #[test]
    #[allow(deprecated)]
    fn classic_x25519_roundtrip_fallback() {
        let identity = age::x25519::Identity::generate();
        let recipient = identity.to_public();
        let id_str = identity.to_string().expose_secret().to_owned();
        let rc_str = recipient.to_string();
        assert!(rc_str.starts_with("age1"));
        assert!(!rc_str.starts_with("age1pq1"));

        let enc = encrypt_with_recipient(b"classic fallback", &rc_str).unwrap();
        assert!(is_age_encrypted(&enc));
        let dec = decrypt_with_identity(&enc, &id_str).unwrap();
        assert_eq!(dec, b"classic fallback");
    }
}
