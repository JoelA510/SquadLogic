//! The bundled workspace holds an opaque session. Keys and connections stay in this process.
mod sharing;
use argon2::{Algorithm, Argon2, Params, Version};
use rusqlite::{Connection, OpenFlags};
use serde::{Deserialize, Serialize};
pub(crate) use sharing::Destination;
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    os::windows::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
    ptr,
    sync::{Mutex, MutexGuard},
};
use uuid::Uuid;
use windows_sys::Win32::{
    Foundation::LocalFree,
    Security::Cryptography::{
        CryptProtectData, CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
    },
    Storage::FileSystem::{
        MoveFileExW, FILE_FLAG_OPEN_REPARSE_POINT, MOVEFILE_REPLACE_EXISTING,
        MOVEFILE_WRITE_THROUGH,
    },
};
use zeroize::{Zeroize, Zeroizing};

const FORMAT: u32 = 1;
const MANIFEST: &str = "profile.json";
const DATABASE: &str = "league.sqlite3";
const UNAVAILABLE: &str = "LOCAL_UNAVAILABLE: The local profile could not be opened.";
const LOCKED: &str = "LOCAL_LOCKED: Unlock the local profile again.";
const INVALID_SECRET: &str =
    "LOCAL_UNLOCK_FAILED: The profile could not be unlocked with these credentials.";

#[derive(Clone, Debug, Deserialize, Serialize)]
pub(crate) struct Profile {
    pub id: String,
    pub name: String,
    pub protected: bool,
    #[serde(default)]
    pub unavailable: bool,
}

#[derive(Deserialize, Serialize)]
struct Envelope {
    version: u32,
    profile: Profile,
    salt: [u8; 16],
    wrapped_key: Vec<u8>,
    #[serde(default)]
    last_lock_change: Option<String>,
}

impl Envelope {
    fn write_new(&self, path: &Path) -> Result<(), String> {
        let mut file = File::create_new(path).map_err(|_| UNAVAILABLE)?;
        file.write_all(&serde_json::to_vec(self).map_err(|_| UNAVAILABLE)?)
            .and_then(|()| file.sync_all())
            .map_err(|_| UNAVAILABLE.into())
    }

    fn key(&self, credential: Option<&str>) -> Result<Zeroizing<Vec<u8>>, String> {
        if self.profile.protected != credential.is_some()
            || credential.is_some_and(|s| s.len() > 512)
        {
            return Err(INVALID_SECRET.into());
        }
        let key = protect_key(
            &self.wrapped_key,
            &entropy(&self.profile.id, &self.salt, credential)?,
            false,
        )?;
        if key.len() != 32 {
            return Err(INVALID_SECRET.into());
        }
        Ok(key)
    }
}

#[derive(Serialize)]
pub(crate) struct Unlocked {
    pub profile: Profile,
    pub session: String,
}

struct Active {
    profile_id: String,
    session: Zeroizing<String>,
    db: Connection,
    _lease: File,
    preview: Option<crate::local_archives::Staged>,
    deployment: crate::local_connections::Session,
    permit: Option<crate::local_permits::Staged>,
    activity: Option<crate::local_archives::activity::Staged>,
}

pub(crate) struct LocalVault {
    root: PathBuf,
    active: Mutex<Option<Active>>,
    transfer: Mutex<()>,
}

fn safe_entry(path: &Path, directory: bool) -> Result<(), String> {
    let entry = fs::symlink_metadata(path).map_err(|_| UNAVAILABLE)?;
    if entry.file_attributes() & 0x400 != 0 || entry.is_dir() != directory {
        return Err(UNAVAILABLE.into());
    }
    Ok(())
}

fn profile_id(id: &str) -> Result<Uuid, String> {
    let parsed = Uuid::parse_str(id).map_err(|_| UNAVAILABLE)?;
    if parsed.to_string() != id {
        return Err(UNAVAILABLE.into());
    }
    Ok(parsed)
}

fn entry_exists(path: &Path) -> Result<bool, String> {
    match fs::symlink_metadata(path) {
        Ok(_) => Ok(true),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(_) => Err(UNAVAILABLE.into()),
    }
}

fn get_envelope(root: &Path, id: &str) -> Result<Envelope, String> {
    profile_id(id)?;
    let directory = root.join(id);
    safe_entry(&directory, true)?;
    let path = directory.join(MANIFEST);
    safe_entry(&path, false)?;
    let mut bytes = Vec::new();
    OpenOptions::new()
        .read(true)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)
        .and_then(|file| file.take(8193).read_to_end(&mut bytes))
        .map_err(|_| UNAVAILABLE)?;
    if bytes.len() > 8192 {
        return Err(UNAVAILABLE.into());
    }
    let envelope: Envelope = serde_json::from_slice(&bytes).map_err(|_| UNAVAILABLE)?;
    if envelope.version != FORMAT || envelope.profile.id != id || envelope.wrapped_key.is_empty() {
        return Err(UNAVAILABLE.into());
    }
    Ok(envelope)
}

fn validate_secret(secret: &str) -> Result<(), String> {
    let count = secret.chars().count();
    let minimum = if secret.bytes().all(|b| b.is_ascii_digit()) {
        6
    } else {
        8
    };
    if count < minimum || count > 128 || secret.trim().is_empty() {
        return Err(
            "LOCAL_INVALID: Use a PIN of at least 6 digits or a password of 8 to 128 characters."
                .into(),
        );
    }
    Ok(())
}

fn entropy(id: &str, salt: &[u8; 16], secret: Option<&str>) -> Result<Zeroizing<Vec<u8>>, String> {
    let mut bytes = Zeroizing::new(Vec::from(profile_id(id)?.as_bytes()));
    if let Some(secret) = secret {
        let params = Params::new(65_536, 3, 1, Some(32)).map_err(|_| UNAVAILABLE)?;
        let mut derived = Zeroizing::new([0_u8; 32]);
        Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
            .hash_password_into(secret.as_bytes(), salt, &mut *derived)
            .map_err(|_| INVALID_SECRET)?;
        bytes.extend_from_slice(&*derived);
    }
    Ok(bytes)
}

fn protect_key(input: &[u8], entropy: &[u8], encrypt: bool) -> Result<Zeroizing<Vec<u8>>, String> {
    fn blob(bytes: &[u8]) -> CRYPT_INTEGER_BLOB {
        CRYPT_INTEGER_BLOB {
            cbData: bytes.len() as u32,
            pbData: bytes.as_ptr().cast_mut(),
        }
    }
    let mut output = CRYPT_INTEGER_BLOB {
        cbData: 0,
        pbData: ptr::null_mut(),
    };
    // The inputs outlive the call. Windows owns the returned buffer until LocalFree below.
    unsafe {
        let ok = if encrypt {
            CryptProtectData(
                &blob(input),
                ptr::null(),
                &blob(entropy),
                ptr::null(),
                ptr::null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        } else {
            CryptUnprotectData(
                &blob(input),
                ptr::null_mut(),
                &blob(entropy),
                ptr::null(),
                ptr::null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        };
        if ok == 0 {
            return Err(if encrypt { UNAVAILABLE } else { INVALID_SECRET }.into());
        }
        if output.pbData.is_null() || output.cbData == 0 {
            if !output.pbData.is_null() {
                LocalFree(output.pbData.cast());
            }
            return Err(UNAVAILABLE.into());
        }
        let memory = std::slice::from_raw_parts_mut(output.pbData, output.cbData as usize);
        let result = Zeroizing::new(memory.to_vec());
        memory.zeroize();
        LocalFree(output.pbData.cast());
        Ok(result)
    }
}

fn open_database(path: &Path, key: &[u8], id: &str, create: bool) -> Result<Connection, String> {
    open_workspace_database(path, key, id, create, Some(id))
}
fn open_shared_database(
    path: &Path,
    key: &[u8],
    league: &str,
    create: bool,
) -> Result<Connection, String> {
    open_workspace_database(path, key, league, create, None)
}
fn open_workspace_database(
    path: &Path,
    key: &[u8],
    id: &str,
    create: bool,
    legacy_profile: Option<&str>,
) -> Result<Connection, String> {
    if !create {
        safe_entry(path, false)?;
    }
    let mut flags = OpenFlags::SQLITE_OPEN_READ_WRITE
        | OpenFlags::SQLITE_OPEN_NO_MUTEX
        | OpenFlags::SQLITE_OPEN_NOFOLLOW;
    if create {
        flags |= OpenFlags::SQLITE_OPEN_CREATE;
    }
    let mut db = Connection::open_with_flags(path, flags).map_err(|_| UNAVAILABLE)?;
    db.key(Some("main"), key, false).map_err(|_| UNAVAILABLE)?;
    let cipher: String = db
        .query_row("PRAGMA cipher_version", [], |row| row.get(0))
        .map_err(|_| UNAVAILABLE)?;
    if cipher.is_empty() {
        return Err(UNAVAILABLE.into());
    }
    db.execute_batch("PRAGMA cipher_memory_security=ON; PRAGMA temp_store=MEMORY; PRAGMA foreign_keys=ON; PRAGMA synchronous=FULL;").map_err(|_| UNAVAILABLE)?;
    if create {
        let tx = db.transaction().map_err(|_| UNAVAILABLE)?;
        tx.execute_batch(
            "CREATE TABLE vault_identity (version INTEGER PRIMARY KEY, profile_id TEXT NOT NULL);",
        )
        .map_err(|_| UNAVAILABLE)?;
        tx.execute(
            "INSERT INTO vault_identity(version, profile_id) VALUES (?1, ?2)",
            (FORMAT, id),
        )
        .map_err(|_| UNAVAILABLE)?;
        tx.commit().map_err(|_| UNAVAILABLE)?;
    }
    let receipt: (u32, String) = db
        .query_row(
            "SELECT version, profile_id FROM vault_identity",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .map_err(|_| UNAVAILABLE)?;
    if receipt != (FORMAT, id.to_owned()) {
        return Err(UNAVAILABLE.into());
    }
    crate::local_domain::migrate(&mut db)?;
    crate::local_archives::migrate(&mut db)?;
    crate::local_permits::migrate(&mut db)?;
    crate::local_connections::initialize_league_checkpoints(&mut db, legacy_profile)?;
    Ok(db)
}

impl LocalVault {
    pub(crate) fn new(app_local_data: PathBuf) -> Self {
        Self {
            root: app_local_data.join("profiles"),
            active: Mutex::new(None),
            transfer: Mutex::new(()),
        }
    }

    fn guard(&self) -> Result<MutexGuard<'_, Option<Active>>, String> {
        self.active.lock().map_err(|_| UNAVAILABLE.into())
    }
    pub(crate) fn claim_transfer(&self) -> Result<MutexGuard<'_, ()>, String> {
        self.transfer.try_lock().map_err(|error| match error {
            std::sync::TryLockError::WouldBlock => {
                "ARCHIVE_BUSY: Finish the current file operation before opening another.".into()
            }
            std::sync::TryLockError::Poisoned(_) => UNAVAILABLE.into(),
        })
    }

    fn directory(&self) -> Result<&Path, String> {
        let app = self.root.parent().ok_or(UNAVAILABLE)?;
        fs::create_dir_all(app).map_err(|_| UNAVAILABLE)?;
        safe_entry(app, true)?;
        if !self.root.exists() {
            match fs::create_dir(&self.root) {
                Ok(()) => (),
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => (),
                Err(_) => return Err(UNAVAILABLE.into()),
            }
        }
        safe_entry(&self.root, true)?;
        Ok(&self.root)
    }

    pub(crate) fn list(&self) -> Result<Vec<Profile>, String> {
        let root = self.directory()?;
        let mut profiles = Vec::new();
        for entry in fs::read_dir(root).map_err(|_| UNAVAILABLE)? {
            let entry = entry.map_err(|_| UNAVAILABLE)?;
            let name = entry.file_name();
            let Some(id) = name.to_str().filter(|id| profile_id(id).is_ok()) else {
                continue;
            };
            // A damaged profile must remain visible without blocking its healthy siblings.
            profiles.push(
                get_envelope(root, id)
                    .map(|envelope| envelope.profile)
                    .unwrap_or_else(|_| Profile {
                        id: id.to_owned(),
                        name: format!("Unavailable profile ({})", &id[..8]),
                        protected: true,
                        unavailable: true,
                    }),
            );
        }
        profiles.sort_by(|a, b| a.name.cmp(&b.name).then_with(|| a.id.cmp(&b.id)));
        Ok(profiles)
    }

    pub(crate) fn create(
        &self,
        name: String,
        secret: Option<String>,
        request_id: Option<String>,
    ) -> Result<Unlocked, String> {
        let name = name.trim();
        if name.is_empty() || name.chars().count() > 80 || name.chars().any(char::is_control) {
            return Err("LOCAL_INVALID: Choose a profile name of 1 to 80 characters.".into());
        }
        let secret = secret.map(Zeroizing::new);
        let credential = secret.as_ref().map(|s| s.as_str());
        if let Some(value) = credential {
            validate_secret(value)?;
        }
        let root = self.directory()?;
        let id = match request_id {
            None => Uuid::new_v4().to_string(),
            Some(id) if profile_id(&id).is_ok_and(|value| value.get_version_num() == 4) => id,
            Some(_) => return Err("LOCAL_INVALID: The create request ID is invalid.".into()),
        };
        let profile = Profile {
            id: id.clone(),
            name: name.to_owned(),
            protected: credential.is_some(),
            unavailable: false,
        };
        let destination = root.join(&id);
        let recover = || self.activate(&id, credential, Some(&profile));
        if entry_exists(&destination)? {
            return recover();
        }
        let mut key = Zeroizing::new([0_u8; 32]);
        let mut salt = [0_u8; 16];
        getrandom::fill(&mut *key).map_err(|_| UNAVAILABLE)?;
        getrandom::fill(&mut salt).map_err(|_| UNAVAILABLE)?;
        let wrapped = protect_key(&*key, &entropy(&id, &salt, credential)?, true)?;
        let envelope = Envelope {
            version: FORMAT,
            profile: profile.clone(),
            salt,
            wrapped_key: wrapped.to_vec(),
            last_lock_change: None,
        };
        let pending = root.join(format!(".creating-{}", Uuid::new_v4()));
        fs::create_dir(&pending).map_err(|_| UNAVAILABLE)?;
        let created = (|| -> Result<(), String> {
            drop(open_database(&pending.join(DATABASE), &*key, &id, true)?);
            envelope.write_new(&pending.join(MANIFEST))?;
            fs::rename(&pending, &destination).map_err(|_| UNAVAILABLE)?;
            Ok(())
        })();
        if let Err(error) = created {
            // A failed staging directory is never listed. Only these two files are ours to clean.
            let _ = fs::remove_file(pending.join(MANIFEST));
            let _ = fs::remove_file(pending.join(DATABASE));
            let _ = fs::remove_dir(&pending);
            if entry_exists(&destination)? {
                return recover();
            }
            return Err(error);
        }
        recover()
    }

    pub(crate) fn unlock(&self, id: String, secret: Option<String>) -> Result<Unlocked, String> {
        let secret = secret.map(Zeroizing::new);
        let credential = secret.as_ref().map(|s| s.as_str());
        self.activate(&id, credential, None)
    }

    fn activate(
        &self,
        id: &str,
        credential: Option<&str>,
        expected: Option<&Profile>,
    ) -> Result<Unlocked, String> {
        profile_id(id)?;
        let root = self.directory()?;
        let directory = root.join(id);
        safe_entry(&directory, true)?;
        let mut active = self.guard()?;
        let authenticate = || {
            let envelope = get_envelope(root, id)?;
            if expected.is_some_and(|original| {
                original.name != envelope.profile.name
                    || original.protected != envelope.profile.protected
            }) {
                return Err("LOCAL_CONFLICT: This request already created a profile with different details.".into());
            }
            let key = envelope.key(credential)?;
            Ok::<_, String>((envelope.profile, key))
        };
        let session = Uuid::new_v4().to_string();
        if let Some(current) = active.as_mut().filter(|item| item.profile_id == id) {
            let (profile, _key) = authenticate()?;
            current.deployment = Default::default();
            current.preview = None;
            current.session = Zeroizing::new(session.clone());
            return Ok(Unlocked { profile, session });
        }
        let lock_path = directory.join("open.lock");
        if lock_path.exists() {
            safe_entry(&lock_path, false)?;
        }
        let lease = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .share_mode(0)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .open(lock_path)
            .map_err(|error| {
                if error.raw_os_error() == Some(32) {
                    "LOCAL_BUSY: This profile is open in another SquadLogic window."
                } else {
                    UNAVAILABLE
                }
            })?;
        let (profile, key) = authenticate()?;
        let db = open_database(&directory.join(DATABASE), &key, &profile.id, false)?;
        sharing::enroll(root, &db, &profile.id)?;
        *active = Some(Active {
            profile_id: profile.id.clone(),
            session: Zeroizing::new(session.clone()),
            db,
            _lease: lease,
            preview: None,
            deployment: Default::default(),
            permit: None,
            activity: None,
        });
        Ok(Unlocked { profile, session })
    }

    pub(crate) fn lock(&self, session: &str) -> Result<(), String> {
        let mut active = self.guard()?;
        if !active
            .as_ref()
            .is_some_and(|item| item.session.as_str() == session)
        {
            return Err(LOCKED.into());
        }
        *active = None;
        Ok(())
    }

    pub(crate) fn change_lock(
        &self,
        session: &str,
        current_secret: Option<String>,
        new_secret: Option<String>,
        request_id: Option<String>,
    ) -> Result<Profile, String> {
        let previous = current_secret.map(Zeroizing::new);
        let next = new_secret.map(Zeroizing::new);
        let active = self.guard()?;
        let current = active
            .as_ref()
            .filter(|item| item.session.as_str() == session)
            .ok_or(LOCKED)?;
        let root = self.directory()?;
        let mut envelope = get_envelope(root, &current.profile_id)?;
        let credential = next.as_ref().map(|s| s.as_str());
        if let Some(value) = credential {
            validate_secret(value)?;
        }
        if let Some(id) = &request_id {
            if !profile_id(id).is_ok_and(|uuid| uuid.get_version_num() == 4) {
                return Err("LOCAL_INVALID: The lock change request ID is invalid.".into());
            }
            if envelope.last_lock_change.as_ref() == Some(id) {
                envelope.key(credential)?;
                return Ok(envelope.profile);
            }
        }
        let key = envelope.key(previous.as_ref().map(|s| s.as_str()))?;
        getrandom::fill(&mut envelope.salt).map_err(|_| UNAVAILABLE)?;
        envelope.wrapped_key = protect_key(
            &key,
            &entropy(&current.profile_id, &envelope.salt, credential)?,
            true,
        )?
        .to_vec();
        envelope.profile.protected = credential.is_some();
        envelope.last_lock_change = request_id;
        let directory = root.join(&current.profile_id);
        let temporary = directory.join(format!(".rewrap-{}", Uuid::new_v4()));
        let replace = || -> Result<(), String> {
            envelope.write_new(&temporary)?;
            let wide = |path: &Path| {
                path.as_os_str()
                    .encode_wide()
                    .chain(Some(0))
                    .collect::<Vec<_>>()
            };
            // Both generated paths are within this profile. All handles on the new file have closed.
            let ok = unsafe {
                MoveFileExW(
                    wide(&temporary).as_ptr(),
                    wide(&directory.join(MANIFEST)).as_ptr(),
                    MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
                )
            };
            if ok == 0 {
                return Err("LOCAL_UNAVAILABLE: The profile lock could not be changed. Your previous lock is still active.".into());
            }
            Ok(())
        };
        if let Err(error) = replace() {
            // Best-effort cleanup of this operation's encrypted staging file only.
            let _ = fs::remove_file(&temporary);
            return Err(error);
        }
        Ok(envelope.profile)
    }

    pub(crate) fn with_connection<T>(
        &self,
        session: &str,
        operation: impl FnOnce(&mut Connection, &str) -> Result<T, String>,
    ) -> Result<T, String> {
        let mut active = self.guard()?;
        let current = active
            .as_mut()
            .filter(|item| item.session.as_str() == session)
            .ok_or(LOCKED)?;
        operation(&mut current.db, &current.profile_id)
    }

    pub(crate) fn with_export_location<T>(
        &self,
        session: &str,
        operation: impl FnOnce(&Path) -> Result<T, String>,
    ) -> Result<T, String> {
        self.with_connection(session, |_, _| {
            operation(self.root.parent().ok_or(UNAVAILABLE)?)
        })
    }

    pub(crate) fn with_activity<T>(
        &self,
        session: &str,
        destination: Destination<'_>,
        operation: impl FnOnce(
            &mut Connection,
            &Profile,
            &mut Option<crate::local_archives::activity::Staged>,
        ) -> Result<T, String>,
    ) -> Result<T, String> {
        let mut active = self.guard()?;
        let current = active
            .as_mut()
            .filter(|item| item.session.as_str() == session)
            .ok_or(LOCKED)?;
        let profile = get_envelope(&self.root, &current.profile_id)?.profile;
        let league = destination.resolve(&current.db)?;
        let out = sharing::scoped(
            &self.root,
            &mut current.db,
            &profile.id,
            league.as_deref(),
            |db| operation(db, &profile, &mut current.activity),
        )?;
        if let Some(stage) = current.activity.as_ref() {
            let (id, league) = stage.destination();
            sharing::remember_preview(&current.db, id, league)?;
        }
        Ok(out)
    }
    pub(crate) fn with_permit<T>(
        &self,
        session: &str,
        league: Option<&str>,
        operation: impl FnOnce(
            &mut Connection,
            &str,
            &Path,
            &mut Option<crate::local_permits::Staged>,
        ) -> Result<T, String>,
    ) -> Result<T, String> {
        let mut active = self.guard()?;
        let current = active
            .as_mut()
            .filter(|item| item.session.as_str() == session)
            .ok_or(LOCKED)?;
        sharing::scoped(
            &self.root,
            &mut current.db,
            &current.profile_id,
            league,
            |db| {
                operation(
                    db,
                    &current.profile_id,
                    self.root.parent().ok_or(UNAVAILABLE)?,
                    &mut current.permit,
                )
            },
        )
    }

    pub(crate) fn with_deployment<T>(
        &self,
        session: &str,
        action: impl FnOnce(
            &mut Connection,
            &mut crate::local_connections::Session,
        ) -> Result<T, String>,
    ) -> Result<T, String> {
        let mut guard = self.guard()?;
        let current = guard
            .as_mut()
            .filter(|s| s.session.as_str() == session)
            .ok_or(LOCKED)?;
        crate::local_connections::init(&current.db)?;
        action(&mut current.db, &mut current.deployment)
    }

    pub(crate) fn with_sync<T>(
        &self,
        session: &str,
        action: impl FnOnce(
            &mut Connection,
            &str,
            &mut crate::local_connections::Session,
        ) -> Result<T, String>,
    ) -> Result<T, String> {
        let mut guard = self.guard()?;
        let current = guard
            .as_mut()
            .filter(|p| p.session.as_str() == session)
            .ok_or(LOCKED)?;
        crate::local_connections::init(&current.db)?;
        action(
            &mut current.db,
            &current.profile_id,
            &mut current.deployment,
        )
    }

    pub(crate) fn with_league_sync<T>(
        &self,
        session: &str,
        league: Option<uuid::Uuid>,
        action: impl FnOnce(
            &mut Connection,
            &str,
            &mut crate::local_connections::Session,
        ) -> Result<T, String>,
    ) -> Result<T, String> {
        let Some(league) = league else {
            return self.with_sync(session, action);
        };
        let mut guard = self.guard()?;
        let active = guard
            .as_mut()
            .filter(|p| p.session.as_str() == session)
            .ok_or(LOCKED)?;
        let actor = &active.profile_id;
        sharing::route(
            &self.root,
            &mut active.db,
            actor,
            &league.to_string(),
            |db| action(db, actor, &mut active.deployment),
        )
    }

    pub(crate) fn with_archive<T>(
        &self,
        session: &str,
        destination: Destination<'_>,
        operation: impl FnOnce(
            &mut Connection,
            &Profile,
            &Path,
            &mut Option<crate::local_archives::Staged>,
        ) -> Result<T, String>,
    ) -> Result<T, String> {
        let mut active = self.guard()?;
        let current = active
            .as_mut()
            .filter(|item| item.session.as_str() == session)
            .ok_or(LOCKED)?;
        let profile = get_envelope(&self.root, &current.profile_id)?.profile;
        let league = destination.resolve(&current.db)?;
        let out = sharing::scoped(
            &self.root,
            &mut current.db,
            &profile.id,
            league.as_deref(),
            |db| {
                operation(
                    db,
                    &profile,
                    self.root.parent().ok_or(UNAVAILABLE)?,
                    &mut current.preview,
                )
            },
        )?;
        if let Some((id, league)) = current.preview.as_ref().and_then(|s| s.destination()) {
            sharing::remember_preview(&current.db, id, league)?;
        }
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Fixture(PathBuf);
    impl Fixture {
        fn new() -> Self {
            Self(std::env::temp_dir().join(format!("squadlogic-offline-vault-{}", Uuid::new_v4())))
        }
        fn vault(&self) -> LocalVault {
            LocalVault::new(self.0.clone())
        }
    }
    impl Drop for Fixture {
        fn drop(&mut self) {
            // Only a random directory created by this test is removed.
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn set_marker(vault: &LocalVault, session: &str, value: &str) {
        vault
            .with_connection(session, |db, _| {
                db.execute_batch("CREATE TABLE marker (label TEXT NOT NULL)")
                    .unwrap();
                db.execute("INSERT INTO marker VALUES (?1)", [value])
                    .unwrap();
                Ok(())
            })
            .unwrap();
    }

    fn marker(vault: &LocalVault, session: &str) -> Result<String, String> {
        vault.with_connection(session, |db, _| {
            db.query_row("SELECT label FROM marker", [], |row| row.get(0))
                .map_err(|_| UNAVAILABLE.into())
        })
    }

    #[test]
    fn named_two_profile_workspaces_share_only_the_selected_league_and_revoke_on_relaunch() {
        use serde_json::json;
        let fixture = Fixture::new();
        let owner_vault = fixture.vault();
        let member_vault = fixture.vault();
        let owner = owner_vault
            .create("League owner".into(), Some("One-47-day".into()), None)
            .unwrap();
        let member = member_vault
            .create("League deputy".into(), Some("Two-74-dog".into()), None)
            .unwrap();
        let fresh = |name: &str| json!({"type":"createLeague","operationId":Uuid::new_v4().to_string(),"name":name,"seasonName":"Autumn","seasonYear":2026});
        let l = owner_vault
            .league_action(&owner.session, fresh("Shared Park"))
            .unwrap();
        let other = owner_vault
            .league_action(&owner.session, fresh("Separate Park"))
            .unwrap();
        let own = member_vault
            .league_action(&member.session, fresh("Deputy private"))
            .unwrap();
        let read = |id: &serde_json::Value| json!({"type":"readLeague","leagueId":id});
        assert!(member_vault
            .league_action(&member.session, read(&l["id"]))
            .is_err());
        let preview = |change: &str, rev: i32| json!({"type":"previewLocalAccess","leagueId":l["id"],"expectedRevision":rev,"profileId":member.profile.id,"change":change});
        let apply = |change: &str, rev: i32, token: &serde_json::Value| json!({"type":"applyLocalAccess","leagueId":l["id"],"expectedRevision":rev,"profileId":member.profile.id,"change":change,"previewToken":token,"operationId":Uuid::new_v4().to_string()});
        let p = owner_vault
            .league_action(&owner.session, preview("grant", 0))
            .unwrap();
        let a = apply("grant", 0, &p["previewToken"]);
        // A future storage type must stop the initial transfer before an authorized file is published.
        owner_vault
            .with_connection(&owner.session, |db, _| {
                db.execute_batch("CREATE TABLE synthetic_future_type(id TEXT);")
                    .map_err(|e| e.to_string())
            })
            .unwrap();
        assert!(owner_vault
            .league_action(&owner.session, a.clone())
            .unwrap_err()
            .starts_with("SHARING_VERSION"));
        assert!(member_vault
            .league_action(&member.session, read(&l["id"]))
            .is_err());
        assert_eq!(
            owner_vault
                .league_action(&owner.session, read(&l["id"]))
                .unwrap()["league"]["revision"],
            0
        );
        owner_vault
            .with_connection(&owner.session, |db, _| {
                db.execute_batch("DROP TABLE synthetic_future_type;")
                    .map_err(|e| e.to_string())
            })
            .unwrap();
        let done = owner_vault
            .league_action(&owner.session, a.clone())
            .unwrap();
        assert_eq!(owner_vault.league_action(&owner.session, a).unwrap(), done);
        assert_eq!(
            member_vault
                .league_action(&member.session, read(&l["id"]))
                .unwrap()["league"]["revision"],
            1
        );
        let list = member_vault
            .league_action(&member.session, json!({"type":"listLeagues"}))
            .unwrap();
        assert_eq!(list.as_array().unwrap().len(), 2);
        assert!(list
            .as_array()
            .unwrap()
            .iter()
            .any(|r| r["id"] == own["id"]));
        assert!(member_vault
            .league_action(&member.session, read(&other["id"]))
            .is_err());
        let write = json!({"type":"createDivision","leagueId":l["id"],"seasonId":l["seasonId"],"name":"U8","expectedRevision":1,"operationId":Uuid::new_v4().to_string()});
        member_vault.league_action(&member.session, write).unwrap();
        assert_eq!(
            owner_vault
                .league_action(&owner.session, read(&l["id"]))
                .unwrap()["divisions"][0]["name"],
            "U8"
        );
        let authors = owner_vault
            .with_league(&owner.session, l["id"].as_str().unwrap(), |db, _| {
                db.query_row(
                    "SELECT profile_id FROM local_league_changes WHERE revision=2",
                    [],
                    |r| r.get::<_, String>(0),
                )
                .map_err(|e| e.to_string())
            })
            .unwrap();
        assert_eq!(authors, member.profile.id);
        assert!(member_vault
            .league_action(&member.session, preview("revoke", 2))
            .unwrap_err()
            .contains("owner"));
        assert!(owner_vault
            .league_action(&owner.session, preview("revoke", 1))
            .unwrap_err()
            .starts_with("STALE"));
        let p = owner_vault
            .league_action(&owner.session, preview("revoke", 2))
            .unwrap();
        owner_vault
            .league_action(&owner.session, apply("revoke", 2, &p["previewToken"]))
            .unwrap();
        assert!(member_vault
            .league_action(&member.session, read(&l["id"]))
            .is_err());
        drop(member_vault);
        drop(owner_vault);
        let reopened = fixture.vault();
        let deputy = reopened
            .unlock(member.profile.id, Some("Two-74-dog".into()))
            .unwrap();
        assert!(reopened
            .league_action(&deputy.session, read(&l["id"]))
            .is_err());
        assert_eq!(
            reopened
                .league_action(&deputy.session, json!({"type":"listLeagues"}))
                .unwrap()
                .as_array()
                .unwrap()
                .len(),
            1
        );
        let active = reopened
            .unlock(owner.profile.id, Some("One-47-day".into()))
            .unwrap();
        let opened = reopened
            .league_action(&active.session, read(&l["id"]))
            .unwrap();
        assert_eq!(opened["league"]["revision"], 3);
        assert_eq!(opened["divisions"][0]["name"], "U8");
    }

    #[test]
    fn named_two_author_lighting_and_permit_use_the_same_granted_league() {
        use serde_json::{json, Value};
        let fixture = Fixture::new();
        let office = fixture.vault();
        let field = fixture.vault();
        let owner = office
            .create("Office".into(), Some("Office-47".into()), None)
            .unwrap();
        let deputy = field
            .create("Grounds".into(), Some("Grounds-74".into()), None)
            .unwrap();
        let id = || Uuid::new_v4().to_string();
        let league=office.league_action(&owner.session,json!({"type":"createLeague","operationId":id(),"name":"Two admin club","seasonName":"Autumn","seasonYear":2026})).unwrap();
        let act = |v: &LocalVault, session: &str, rev: i64, mut req: Value| {
            req["leagueId"] = league["id"].clone();
            req["seasonId"] = league["seasonId"].clone();
            req["expectedRevision"] = json!(rev);
            if req["type"].as_str().unwrap().starts_with("preview") == false {
                req["operationId"] = json!(id());
            }
            v.league_action(session, req)
        };
        act(&office,&owner.session,0,json!({"type":"saveSeasonSettings","settings":{"timeZone":"America/Los_Angeles","startDate":"2026-09-01","endDate":"2026-11-30"}})).unwrap();
        let v=act(&office,&owner.session,1,json!({"type":"saveFacility","record":{"kind":"location","name":"North Park","lighting_available":false}})).unwrap();
        let f=act(&office,&owner.session,2,json!({"type":"saveFacility","record":{"kind":"field","name":"East","location_id":v["id"],"active":true,"supports_halves":false,"priority_rating":1}})).unwrap();
        let s=act(&office,&owner.session,3,json!({"type":"saveFacility","record":{"kind":"practiceSlot","field_id":f["id"],"day_of_week":"mon","start_time":"18:00","end_time":"19:00","capacity":1}})).unwrap();
        let key = id();
        let request = json!({"type":"requestLighting","id":key,"slotId":s["id"],"firstDate":"2026-09-07","lastDate":"2026-09-28"});
        let p = act(
            &office,
            &owner.session,
            4,
            json!({"type":"previewPracticeOverride","change":request}),
        )
        .unwrap();
        act(&office,&owner.session,4,json!({"type":"applyPracticeOverride","change":request,"previewToken":p["previewToken"]})).unwrap();
        let decide = json!({"type":"decideLighting","id":key,"decision":"approve"});
        assert!(act(
            &office,
            &owner.session,
            5,
            json!({"type":"previewPracticeOverride","change":decide})
        )
        .unwrap_err()
        .contains("different authorized"));
        let access = json!({"type":"previewLocalAccess","leagueId":league["id"],"profileId":deputy.profile.id,"expectedRevision":5,"change":"grant"});
        let proof = office
            .league_action(&owner.session, access.clone())
            .unwrap();
        let mut grant = access;
        grant["type"] = json!("applyLocalAccess");
        grant["previewToken"] = proof["previewToken"].clone();
        grant["operationId"] = json!(id());
        office.league_action(&owner.session, grant).unwrap();
        let p = act(
            &field,
            &deputy.session,
            6,
            json!({"type":"previewPracticeOverride","change":decide}),
        )
        .unwrap();
        act(&field,&deputy.session,6,json!({"type":"applyPracticeOverride","change":decide,"previewToken":p["previewToken"]})).unwrap();
        let out=office.league_action(&owner.session,json!({"type":"readPracticeOverrides","leagueId":league["id"],"seasonId":league["seasonId"]})).unwrap();
        assert_eq!(out["lightingOverrides"][0]["id"], key);
        assert_eq!(out["lightingOverrides"][0]["requestedBy"], owner.profile.id);
        assert_eq!(out["lightingOverrides"][0]["decidedBy"], deputy.profile.id);
        let permit = |v: &LocalVault, session: &str, req: Value| {
            crate::local_permits::run(v, session, serde_json::from_value(req).unwrap(), |_| {
                panic!("No file picker expected")
            })
        };
        let saved=permit(&field,&deputy.session,json!({"type":"save","leagueId":league["id"],"expectedRevision":7,"operationId":id(),"permit":{"issuer":"City","validFrom":"2026-09-01","validTo":"2026-11-30","locationIds":[v["id"]],"fieldIds":[f["id"]]}})).unwrap();
        assert_eq!(
            permit(
                &office,
                &owner.session,
                json!({"type":"list","leagueId":league["id"]})
            )
            .unwrap()["permits"][0]["id"],
            saved["id"]
        );
        let external = Fixture::new();
        fs::create_dir(&external.0).unwrap();
        let path = external.0.join("Validated shared league.squadlogic");
        let archive = |req: Value| {
            crate::local_archives::run(
                &field,
                &deputy.session,
                serde_json::from_value(req).unwrap(),
                |_| Ok(Some(path.clone().into())),
            )
        };
        let secret = "Synthetic portable practice receipt";
        archive(json!({"type":"export","leagueId":league["id"],"passphrase":secret})).unwrap();
        let preview = archive(json!({"type":"preview","mode":"copy","passphrase":secret})).unwrap();
        let copied=archive(json!({"type":"confirm","previewId":preview["previewId"],"operationId":id(),"overrides":[]})).unwrap();
        assert_ne!(copied["leagueId"], league["id"]);
        let access = field
            .league_action(
                &deputy.session,
                json!({"type":"readLocalAccess","leagueId":copied["leagueId"]}),
            )
            .unwrap();
        assert_eq!(access["ownerId"], deputy.profile.id);
        assert_eq!(
            access["profiles"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|p| p["granted"] == true)
                .count(),
            1
        );
        assert!(office
            .league_action(
                &owner.session,
                json!({"type":"readLeague","leagueId":copied["leagueId"]})
            )
            .is_err());
    }

    #[test]
    fn protected_and_unprotected_databases_survive_restart_without_crossing_profiles() {
        let fixture = Fixture::new();
        let (first, second);
        {
            let vault = fixture.vault();
            first = vault
                .create("Same display name".into(), Some("765432".into()), None)
                .unwrap();
            set_marker(&vault, &first.session, "Synthetic private chalk roster");
            second = vault
                .create("Same display name".into(), None, None)
                .unwrap();
            assert_ne!(first.profile.id, second.profile.id);
            assert!(marker(&vault, &first.session).is_err());
            set_marker(&vault, &second.session, "Synthetic blue practice");
            assert!(vault.lock(&first.session).is_err());
            assert_eq!(
                marker(&vault, &second.session).unwrap(),
                "Synthetic blue practice"
            );
            vault.lock(&second.session).unwrap();
            assert!(marker(&vault, &second.session).is_err());
        }
        let vault = fixture.vault();
        assert_eq!(vault.list().unwrap().len(), 2);
        assert!(marker(&vault, &first.session).is_err());
        assert!(vault.unlock(first.profile.id.clone(), None).is_err());
        assert!(vault
            .unlock(first.profile.id.clone(), Some("000000".into()))
            .is_err());
        let reopened = vault
            .unlock(first.profile.id.clone(), Some("765432".into()))
            .unwrap();
        assert_ne!(reopened.session, first.session);
        assert_eq!(
            marker(&vault, &reopened.session).unwrap(),
            "Synthetic private chalk roster"
        );
        let unprotected = vault.unlock(second.profile.id.clone(), None).unwrap();
        assert_eq!(
            marker(&vault, &unprotected.session).unwrap(),
            "Synthetic blue practice"
        );
        assert!(marker(&vault, &reopened.session).is_err());
        vault.lock(&unprotected.session).unwrap();
        for profile in [&first, &second] {
            let path = vault.root.join(&profile.profile.id).join(DATABASE);
            let bytes = fs::read(&path).unwrap();
            assert!(!bytes.starts_with(b"SQLite format 3"));
            assert!(!bytes.windows(9).any(|part| part == b"Synthetic"));
            let unkeyed = Connection::open(path).unwrap();
            assert!(unkeyed
                .query_row("SELECT count(*) FROM sqlite_schema", [], |r| r
                    .get::<_, u32>(0))
                .is_err());
        }
    }

    #[test]
    fn a_changed_lock_flag_cannot_unwrap_a_key_and_a_missing_db_is_never_replaced() {
        let fixture = Fixture::new();
        let vault = fixture.vault();
        let original = vault
            .create("One".into(), Some("synthetic password".into()), None)
            .unwrap();
        vault.lock(&original.session).unwrap();
        let path = vault.root.join(&original.profile.id);
        let file = path.join(MANIFEST);
        let saved = fs::read(&file).unwrap();
        let mut envelope: Envelope = serde_json::from_slice(&saved).unwrap();
        envelope.profile.protected = false;
        fs::write(&file, serde_json::to_vec(&envelope).unwrap()).unwrap();
        assert!(vault.unlock(original.profile.id.clone(), None).is_err());
        fs::write(file, saved).unwrap();
        fs::rename(path.join(DATABASE), path.join("saved-fixture")).unwrap();
        assert!(vault
            .unlock(original.profile.id, Some("synthetic password".into()))
            .is_err());
        assert!(!path.join(DATABASE).exists());
    }

    #[test]
    fn input_errors_do_not_create_a_partial_profile() {
        let fixture = Fixture::new();
        let vault = fixture.vault();
        assert!(vault.create("   ".into(), None, None).is_err());
        assert!(vault
            .create("Example".into(), Some("123".into()), None)
            .is_err());
        assert!(vault.unlock("../".into(), None).is_err());
        assert!(vault.list().unwrap().is_empty());
    }

    #[test]
    fn the_named_league_operation_uses_the_unlocked_profile_on_an_encrypted_database() {
        use serde_json::json;
        let fixture = Fixture::new();
        let vault = fixture.vault();
        let first = vault
            .create("Locker one".into(), Some("675432".into()), None)
            .unwrap();
        let created = vault.with_connection(&first.session, |db, id| crate::local_domain::dispatch(db, id, json!({
            "type":"createLeague","operationId":Uuid::new_v4().to_string(),"name":"Local only league","seasonName":"Winter","seasonYear":2026
        }))).unwrap();
        let read = json!({"type":"readLeague","leagueId":created["id"]});
        let second = vault.create("Locker two".into(), None, None).unwrap();
        assert!(vault
            .with_connection(&second.session, |db, id| crate::local_domain::dispatch(
                db,
                id,
                read.clone()
            ))
            .is_err());
        drop(vault);
        let next = fixture.vault();
        let unlocked = next
            .unlock(first.profile.id, Some("675432".into()))
            .unwrap();
        let restored = next
            .with_connection(&unlocked.session, |db, id| {
                crate::local_domain::dispatch(db, id, read)
            })
            .unwrap();
        assert_eq!(restored["league"]["name"], "Local only league");
    }

    #[test]
    fn an_interrupted_key_replacement_keeps_the_previous_lock() {
        let fixture = Fixture::new();
        let vault = fixture.vault();
        let created = vault
            .create("Held manifest".into(), Some("654321".into()), None)
            .unwrap();
        let path = vault.root.join(&created.profile.id).join(MANIFEST);
        let reader = OpenOptions::new()
            .read(true)
            .share_mode(1)
            .open(&path)
            .unwrap();
        assert!(vault
            .change_lock(
                &created.session,
                Some("654321".into()),
                Some("567890".into()),
                None
            )
            .is_err());
        drop(reader);
        drop(vault);
        let fresh = fixture.vault();
        assert!(fresh
            .unlock(created.profile.id.clone(), Some("567890".into()))
            .is_err());
        assert!(fresh
            .unlock(created.profile.id, Some("654321".into()))
            .is_ok());
    }

    #[test]
    fn changing_the_lock_rewraps_the_existing_database_and_survives_restart() {
        let fixture = Fixture::new();
        let vault = fixture.vault();
        let created = vault.create("Lock changes".into(), None, None).unwrap();
        set_marker(&vault, &created.session, "The same protected league");
        let database = vault.root.join(&created.profile.id).join(DATABASE);
        let bytes = fs::read(&database).unwrap();
        let operation = Uuid::new_v4().to_string();
        assert!(
            vault
                .change_lock(
                    &created.session,
                    None,
                    Some("604821".into()),
                    Some(operation.clone())
                )
                .unwrap()
                .protected
        );
        assert!(
            vault
                .change_lock(
                    &created.session,
                    None,
                    Some("604821".into()),
                    Some(operation.clone())
                )
                .unwrap()
                .protected
        );
        assert!(vault
            .change_lock(
                &created.session,
                None,
                Some("wrong secret".into()),
                Some(operation)
            )
            .is_err());
        assert_eq!(bytes, fs::read(&database).unwrap());
        assert!(vault
            .change_lock(&created.session, None, None, None)
            .is_err());
        assert!(vault
            .change_lock(&created.session, Some("000000".into()), None, None)
            .is_err());
        drop(vault);
        let reopened = fixture.vault();
        assert!(reopened.unlock(created.profile.id.clone(), None).is_err());
        let current = reopened
            .unlock(created.profile.id.clone(), Some("604821".into()))
            .unwrap();
        assert!(reopened
            .change_lock(&created.session, Some("604821".into()), None, None)
            .is_err());
        assert!(
            reopened
                .change_lock(
                    &current.session,
                    Some("604821".into()),
                    Some("another synthetic password".into()),
                    None
                )
                .unwrap()
                .protected
        );
        reopened.lock(&current.session).unwrap();
        assert!(reopened
            .unlock(created.profile.id.clone(), Some("604821".into()))
            .is_err());
        let current = reopened
            .unlock(
                created.profile.id.clone(),
                Some("another synthetic password".into()),
            )
            .unwrap();
        assert!(
            !reopened
                .change_lock(
                    &current.session,
                    Some("another synthetic password".into()),
                    None,
                    None
                )
                .unwrap()
                .protected
        );
        drop(reopened);
        let fresh = fixture.vault();
        let current = fresh.unlock(created.profile.id, None).unwrap();
        assert_eq!(
            marker(&fresh, &current.session).unwrap(),
            "The same protected league"
        );
    }

    #[test]
    fn lost_create_confirmation_recovers_the_same_profile_and_checks_original_credentials() {
        let fixture = Fixture::new();
        let id = Uuid::new_v4().to_string();
        {
            let vault = fixture.vault();
            let first = vault
                .create(
                    "Practice club".into(),
                    Some("654321".into()),
                    Some(id.clone()),
                )
                .unwrap();
            set_marker(&vault, &first.session, "The original local record");
        }
        let relaunched = fixture.vault();
        let result = relaunched
            .create(
                "Practice club".into(),
                Some("654321".into()),
                Some(id.clone()),
            )
            .unwrap();
        assert_eq!(result.profile.id, id);
        assert_eq!(
            marker(&relaunched, &result.session).unwrap(),
            "The original local record"
        );
        assert!(relaunched
            .create("New name".into(), Some("654321".into()), Some(id.clone()))
            .is_err());
        assert!(relaunched
            .create("Practice club".into(), None, Some(id.clone()))
            .is_err());
        assert!(relaunched
            .create(
                "Practice club".into(),
                Some("000000".into()),
                Some(id.clone())
            )
            .is_err());
        assert_eq!(relaunched.list().unwrap().len(), 1);
        fs::write(relaunched.root.join(&id).join(MANIFEST), b"corrupt").unwrap();
        assert!(relaunched
            .create(
                "Practice club".into(),
                Some("654321".into()),
                Some(id.clone())
            )
            .is_err());
        assert!(relaunched.list().unwrap()[0].unavailable);
    }

    #[test]
    fn one_unreadable_profile_leaves_the_others_available() {
        let fixture = Fixture::new();
        let vault = fixture.vault();
        let first = vault.create("Damaged fixture".into(), None, None).unwrap();
        let second = vault
            .create("Available fixture".into(), None, None)
            .unwrap();
        fs::write(
            vault.root.join(&first.profile.id).join(MANIFEST),
            b"unreadable",
        )
        .unwrap();
        let profiles = vault.list().unwrap();
        assert!(profiles
            .iter()
            .any(|p| p.id == first.profile.id && p.unavailable));
        assert!(profiles
            .iter()
            .any(|p| p.id == second.profile.id && !p.unavailable));
        assert!(vault.unlock(first.profile.id, None).is_err());
        assert!(vault.unlock(second.profile.id, None).is_ok());
    }

    #[test]
    fn profile_ownership_precedes_unlock_and_failed_reauthentication_preserves_the_session() {
        let fixture = Fixture::new();
        let first = fixture.vault();
        let second = fixture.vault();
        let opened = first
            .create("Practice".into(), Some("synthetic original".into()), None)
            .unwrap();
        let id = opened.profile.id.clone();
        set_marker(&first, &opened.session, "Unchanged");
        assert!(
            matches!(second.unlock(id.clone(),None),Err(reason) if reason.starts_with("LOCAL_BUSY"))
        );
        first
            .change_lock(
                &opened.session,
                Some("synthetic original".into()),
                Some("synthetic current".into()),
                None,
            )
            .unwrap();
        assert!(first
            .unlock(id.clone(), Some("synthetic original".into()))
            .is_err());
        assert_eq!(marker(&first, &opened.session).unwrap(), "Unchanged");
        first.lock(&opened.session).unwrap();
        assert!(second
            .unlock(id.clone(), Some("synthetic original".into()))
            .is_err());
        let reopened = second.unlock(id, Some("synthetic current".into())).unwrap();
        assert_eq!(marker(&second, &reopened.session).unwrap(), "Unchanged");
    }

    #[test]
    fn a_second_instance_can_open_a_different_profile_and_retry_after_the_first_releases_its_own() {
        let fixture = Fixture::new();
        let owner = fixture.vault();
        let other = fixture.vault();
        let first = owner.create("First".into(), None, None).unwrap();
        assert!(other.unlock(first.profile.id.clone(), None).is_err());
        let second = other.create("Second".into(), None, None).unwrap();
        set_marker(&other, &second.session, "Owned by second instance");
        owner.lock(&first.session).unwrap();
        assert!(other.unlock(first.profile.id, None).is_ok());
        assert!(marker(&other, &second.session).is_err());
    }
}
