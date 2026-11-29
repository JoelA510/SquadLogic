//! The private key is retained only in the user's password/PIN-protected SQLCipher vault.
use super::*;
use openssl::{
    encrypt::{Decrypter, Encrypter},
    hash::MessageDigest,
    pkey::{PKey, Private},
    rsa::{Padding, Rsa},
};

const KEY_ERROR: &str =
    "SHARING_KEY: The local profile's sharing key could not be opened. Unlock this profile again.";
pub(super) fn enrolled(db: &Connection, catalog: &Connection, profile: &str) -> Result<(), String> {
    sql(db.execute_batch("CREATE TABLE IF NOT EXISTS vault_sharing_identity(profile_id TEXT PRIMARY KEY,private_key BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS vault_shared_origins(league_id TEXT PRIMARY KEY);
        CREATE TABLE IF NOT EXISTS vault_preview_destinations(id TEXT PRIMARY KEY,league_id TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS vault_share_preparations(league_id TEXT PRIMARY KEY,catalog_id TEXT NOT NULL);"))?;
    if private(db, profile)?.is_none() {
        let private =
            PKey::from_rsa(Rsa::generate(3072).map_err(|_| KEY_ERROR)?).map_err(|_| KEY_ERROR)?;
        let der = Zeroizing::new(private.private_key_to_pkcs8().map_err(|_| KEY_ERROR)?);
        sql(db.execute(
            "INSERT INTO vault_sharing_identity(profile_id,private_key) VALUES(?,?)",
            params![profile, &*der],
        ))?;
    }
    let public = private(db, profile)?
        .ok_or(KEY_ERROR)?
        .public_key_to_der()
        .map_err(|_| KEY_ERROR)?;
    sql(catalog.execute(
        "INSERT OR IGNORE INTO enrolled(profile_id,public_key) VALUES(?,?)",
        params![profile, &public],
    ))?;
    if public_key(catalog, profile)?.as_ref() != Some(&public) {
        return Err(KEY_ERROR.into());
    }
    Ok(())
}
fn private(db: &Connection, profile: &str) -> Result<Option<PKey<Private>>, String> {
    let bytes = sql(db
        .query_row(
            "SELECT private_key FROM vault_sharing_identity WHERE profile_id=?",
            [profile],
            |r| r.get::<_, Vec<u8>>(0),
        )
        .optional())?;
    bytes
        .map(|data| {
            PKey::private_key_from_pkcs8(&Zeroizing::new(data)).map_err(|_| KEY_ERROR.to_owned())
        })
        .transpose()
}
pub(super) fn public_key(catalog: &Connection, profile: &str) -> Result<Option<Vec<u8>>, String> {
    sql(catalog
        .query_row(
            "SELECT public_key FROM enrolled WHERE profile_id=?",
            [profile],
            |r| r.get(0),
        )
        .optional())
}
fn binding(league: &str, generation: &str, profile: &str) -> String {
    format!("SquadLogic shared league v1/{league}/{generation}/{profile}")
}
pub(super) fn wrap(
    public: &[u8],
    key: &[u8],
    league: &str,
    generation: &str,
    profile: &str,
) -> Result<Vec<u8>, String> {
    let p = PKey::public_key_from_der(public).map_err(|_| KEY_ERROR)?;
    let mut ctx = Encrypter::new(&p).map_err(|_| KEY_ERROR)?;
    ctx.set_rsa_padding(Padding::PKCS1_OAEP)
        .and_then(|_| ctx.set_rsa_oaep_md(MessageDigest::sha256()))
        .and_then(|_| ctx.set_rsa_mgf1_md(MessageDigest::sha256()))
        .and_then(|_| ctx.set_rsa_oaep_label(binding(league, generation, profile).as_bytes()))
        .map_err(|_| KEY_ERROR)?;
    let mut wrapped = vec![0; ctx.encrypt_len(key).map_err(|_| KEY_ERROR)?];
    let len = ctx.encrypt(key, &mut wrapped).map_err(|_| KEY_ERROR)?;
    wrapped.truncate(len);
    Ok(wrapped)
}
pub(super) fn unwrap(
    db: &Connection,
    wrapped: &[u8],
    league: &str,
    generation: &str,
    profile: &str,
) -> Result<Zeroizing<Vec<u8>>, String> {
    let p = private(db, profile)?.ok_or(KEY_ERROR)?;
    let mut ctx = Decrypter::new(&p).map_err(|_| KEY_ERROR)?;
    ctx.set_rsa_padding(Padding::PKCS1_OAEP)
        .and_then(|_| ctx.set_rsa_oaep_md(MessageDigest::sha256()))
        .and_then(|_| ctx.set_rsa_mgf1_md(MessageDigest::sha256()))
        .and_then(|_| ctx.set_rsa_oaep_label(binding(league, generation, profile).as_bytes()))
        .map_err(|_| KEY_ERROR)?;
    let mut plain = Zeroizing::new(vec![0; ctx.decrypt_len(wrapped).map_err(|_| KEY_ERROR)?]);
    let size = ctx.decrypt(wrapped, &mut plain).map_err(|_| KEY_ERROR)?;
    if size != 32 {
        return Err(KEY_ERROR.into());
    }
    plain.truncate(size);
    Ok(plain)
}
