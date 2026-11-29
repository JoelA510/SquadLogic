use argon2::{Algorithm, Argon2, Params, Version};
use openssl::symm::{Cipher, Crypter, Mode};
use std::io::{Read, Write};
use zeroize::Zeroizing;

pub(super) const MAX_BYTES: u64 = 128 * 1024 * 1024;
const MAGIC: &[u8; 8] = b"SQUADARC";
const HEADER: usize = 8 + 2 + 16 + 12;
const TAG: usize = 16;
const CHUNK: usize = 65_536;
const IO: &str = "ARCHIVE_IO: Windows could not read or write the chosen archive.";
const AUTH: &str = "ARCHIVE_AUTH: The passphrase is incorrect or the archive has changed.";
const SIZE: &str = "ARCHIVE_SIZE: Choose an archive no larger than 128 MiB.";

pub(super) fn encode(value: &impl serde::Serialize) -> Result<Zeroizing<Vec<u8>>, String> {
    struct Bounded(Zeroizing<Vec<u8>>);
    impl Write for Bounded {
        fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
            if bytes.len() > ((MAX_BYTES as usize) - (HEADER + TAG) - self.0.len()) {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::FileTooLarge,
                    "archive size",
                ));
            }
            self.0.extend_from_slice(bytes);
            Ok(bytes.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }
    let mut output = Bounded(Zeroizing::new(Vec::new()));
    serde_json::to_writer(&mut output, value).map_err(|err| {
        if err.io_error_kind() == Some(std::io::ErrorKind::FileTooLarge) {
            SIZE
        } else {
            super::model::INVALID
        }
    })?;
    Ok(output.0)
}

fn crypter(header: &[u8; HEADER], passphrase: &str, mode: Mode) -> Result<Crypter, String> {
    if !(12..=128).contains(&passphrase.chars().count()) || passphrase.trim().is_empty() {
        return Err("ARCHIVE_PASSPHRASE: Use a backup passphrase of 12 to 128 characters.".into());
    }
    // Version 1 fixes the algorithm and costs. An archive cannot choose its own resource budget.
    let params = Params::new(65_536, 3, 1, Some(32)).map_err(|_| AUTH)?;
    let mut key = Zeroizing::new([0_u8; 32]);
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into(passphrase.as_bytes(), &header[10..26], &mut *key)
        .map_err(|_| AUTH)?;
    let mut cipher = Crypter::new(Cipher::aes_256_gcm(), mode, &key[..], Some(&header[26..]))
        .map_err(|_| AUTH)?;
    cipher.aad_update(header).map_err(|_| AUTH)?;
    Ok(cipher)
}

pub(super) fn encrypt(
    mut source: impl Read,
    mut output: impl Write,
    passphrase: &str,
) -> Result<(), String> {
    let mut header = [0_u8; HEADER];
    header[..8].copy_from_slice(MAGIC);
    header[8..10].copy_from_slice(&1_u16.to_be_bytes());
    getrandom::fill(&mut header[10..]).map_err(|_| IO)?;
    let mut cipher = crypter(&header, passphrase, Mode::Encrypt)?;
    output.write_all(&header).map_err(|_| IO)?;
    let mut input = Zeroizing::new(vec![0_u8; CHUNK]);
    let mut encrypted = vec![0_u8; CHUNK + 16];
    let mut total = (HEADER + TAG) as u64;
    loop {
        let size = source.read(&mut input).map_err(|_| IO)?;
        if size == 0 {
            break;
        }
        total += size as u64;
        if total > MAX_BYTES {
            return Err(SIZE.into());
        }
        let written = cipher
            .update(&input[..size], &mut encrypted)
            .map_err(|_| AUTH)?;
        output.write_all(&encrypted[..written]).map_err(|_| IO)?;
    }
    let length = cipher.finalize(&mut encrypted).map_err(|_| AUTH)?;
    output.write_all(&encrypted[..length]).map_err(|_| IO)?;
    let mut tag = [0_u8; TAG];
    cipher.get_tag(&mut tag).map_err(|_| AUTH)?;
    output.write_all(&tag).map_err(|_| IO.into())
}

pub(super) fn decrypt(
    mut file: impl Read,
    file_size: u64,
    passphrase: &str,
) -> Result<Zeroizing<Vec<u8>>, String> {
    if file_size > MAX_BYTES {
        return Err(SIZE.into());
    }
    if file_size < (HEADER + TAG) as u64 {
        return Err(AUTH.into());
    }
    let mut header = [0_u8; HEADER];
    file.read_exact(&mut header).map_err(|_| AUTH)?;
    if &header[..8] != MAGIC {
        return Err("ARCHIVE_FORMAT: Choose a SquadLogic league archive.".into());
    }
    if header[8..10] != 1_u16.to_be_bytes() {
        return Err("ARCHIVE_VERSION: This archive needs a newer version of SquadLogic.".into());
    }
    let mut cipher = crypter(&header, passphrase, Mode::Decrypt)?;
    let mut remaining = file_size - (HEADER + TAG) as u64;
    let mut result = Zeroizing::new(Vec::with_capacity(remaining as usize));
    let mut input = vec![0_u8; CHUNK];
    let mut clear = Zeroizing::new(vec![0_u8; CHUNK + 16]);
    while remaining > 0 {
        let part = remaining.min(CHUNK as u64) as usize;
        file.read_exact(&mut input[..part]).map_err(|_| AUTH)?;
        let length = cipher
            .update(&input[..part], &mut clear)
            .map_err(|_| AUTH)?;
        result.extend_from_slice(&clear[..length]);
        remaining -= part as u64;
    }
    let mut tag = [0_u8; TAG];
    file.read_exact(&mut tag).map_err(|_| AUTH)?;
    if file.read(&mut [0_u8; 1]).map_err(|_| IO)? != 0 {
        return Err(AUTH.into());
    }
    cipher.set_tag(&tag).map_err(|_| AUTH)?;
    let length = cipher.finalize(&mut clear).map_err(|_| AUTH)?;
    result.extend_from_slice(&clear[..length]);
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ciphertexts_are_unique_and_require_an_authentic_archive_and_the_backup_passphrase() {
        let mut bytes = vec![b'Q'; CHUNK * 2 + 7];
        bytes[..6].copy_from_slice(b"Roster");
        let passphrase = "synthetic archive passphrase";
        let mut first = Vec::new();
        let mut second = Vec::new();
        encrypt(bytes.as_slice(), &mut first, passphrase).unwrap();
        encrypt(bytes.as_slice(), &mut second, passphrase).unwrap();
        assert_ne!(first, second);
        assert!(!first.windows(6).any(|part| part == b"Roster"));
        let recovered = decrypt(&first[..], first.len() as u64, passphrase).unwrap();
        assert_eq!(*recovered, bytes);
        assert!(decrypt(&first[..], first.len() as u64, "the wrong passphrase").is_err());
        for index in [12, HEADER + 10, first.len() - 1] {
            let mut changed = first.clone();
            changed[index] ^= 1;
            assert!(decrypt(&changed[..], changed.len() as u64, passphrase).is_err());
        }
        assert!(decrypt(&first[..], MAX_BYTES + 1, passphrase).is_err());
        assert!(decrypt(&first[..], first.len() as u64 - 1, passphrase).is_err());
        first[9] = 2;
        assert!(decrypt(&first[..], first.len() as u64, passphrase)
            .unwrap_err()
            .starts_with("ARCHIVE_VERSION"));
    }
}
