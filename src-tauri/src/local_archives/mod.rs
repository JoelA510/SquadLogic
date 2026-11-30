pub(crate) mod activity;
mod alias;
mod apply;
pub(crate) use alias::decorate as decorate_league;
mod attribution;
pub(crate) mod connected;
mod dated_practice;
mod encryption;
mod history;
mod legacy_v4;
mod lifecycle;
mod model;
pub(crate) use model::ARCHIVE_SCHEMA_VERSION;
mod operations;
pub(crate) use operations::reports::save_with_receipt;
pub(crate) use operations::reports::ExportContext;
mod people;
mod permits;
mod picker;
mod preferences;
pub(crate) mod publication;
mod schedule;
mod schedule_files;
mod shared;
mod store;
#[cfg(test)]
mod tests;

use crate::local_vault::{Destination, LocalVault};
use model::{Archive, Result, INVALID};
pub(crate) use picker::{choose, FileSelection};
use serde::Deserialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeSet,
    fs::{self, File, OpenOptions},
    io::{BufReader, Read},
    os::windows::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
    time::{Duration, Instant},
};
pub(crate) use store::migrate;
use uuid::Uuid;
use windows_sys::Win32::Storage::FileSystem::{
    MoveFileExW, FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_OPEN_REPARSE_POINT, FILE_SHARE_READ,
    MOVEFILE_REPLACE_EXISTING, MOVEFILE_WRITE_THROUGH,
};
use zeroize::Zeroizing;

#[derive(Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(crate) enum Action {
    ListHistoricalGames {
        league_id: String,
        season_id: String,
        run_id: String,
        #[serde(default)]
        offset: u32,
    },
    ListTerminalOperations {
        league_id: String,
        season_id: String,
        #[serde(default)]
        offset: u32,
    },
    ReadTerminalOperation {
        league_id: String,
        season_id: String,
        id: String,
    },
    PreviewTerminalUndo {
        league_id: String,
        season_id: String,
        id: String,
        expected_revision: i64,
    },
    ConfirmTerminalUndo {
        league_id: String,
        season_id: String,
        id: String,
        expected_revision: i64,
        preview_token: String,
        operation_id: String,
    },
    Export {
        league_id: String,
        passphrase: String,
    },
    Preview {
        mode: Mode,
        league_id: Option<String>,
        passphrase: String,
    },
    Cancel {
        preview_id: String,
    },
    Confirm {
        preview_id: String,
        operation_id: String,
        overrides: Vec<String>,
        copy_name: Option<String>,
    },
}
#[derive(Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Mode {
    Copy,
    Update,
}
pub(crate) struct Staged {
    id: String,
    archive: Archive,
    target: Option<String>,
    base_revision: Option<i64>,
    expires: Instant,
}
impl Staged {
    pub(crate) fn destination(&self) -> Option<(&str, &str)> {
        self.target.as_deref().map(|id| (self.id.as_str(), id))
    }
}

const FILE_ERROR:&str="ARCHIVE_IO: Windows could not finish the selected file operation. Your existing file is preserved.";

fn save(path: &Path, app_root: &Path, archive: &Archive, passphrase: &str) -> Result<Value> {
    save_external(path, app_root, |file| {
        let clear = encryption::encode(archive)?;
        encryption::encrypt(clear.as_slice(), file, passphrase)
    })
}

pub(crate) fn save_external(
    path: &Path,
    app_root: &Path,
    write: impl FnOnce(&mut File) -> Result<()>,
) -> Result<Value> {
    let parent = path
        .parent()
        .ok_or(FILE_ERROR)?
        .canonicalize()
        .map_err(|_| FILE_ERROR)?;
    let app = app_root.canonicalize().map_err(|_| FILE_ERROR)?;
    if parent.starts_with(&app) {
        return Err(
            "ARCHIVE_LOCATION: Save this backup outside SquadLogic's private application folder."
                .into(),
        );
    }
    if let Some(roaming) = dirs::data_dir()
        .zip(app_root.file_name())
        .map(|(base, product)| base.join(product))
    {
        if roaming
            .canonicalize()
            .is_ok_and(|root| parent.starts_with(root))
        {
            return Err("ARCHIVE_LOCATION: Save this backup outside SquadLogic's private application folder.".into());
        }
    }
    let name = path.file_name().ok_or(FILE_ERROR)?;
    let target = parent.join(name);
    let replace = match fs::symlink_metadata(&target) {
        Ok(m) if m.is_file() && !m.is_symlink() => true,
        Ok(_) => return Err(FILE_ERROR.into()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => false,
        Err(_) => return Err(FILE_ERROR.into()),
    };
    let temp = parent.join(format!(".squadlogic-{}.partial", Uuid::new_v4()));
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temp)
        .map_err(|_| FILE_ERROR)?;
    let result = (|| -> Result<Value> {
        let mut file = file;
        write(&mut file)?;
        file.sync_all().map_err(|_| FILE_ERROR)?;
        drop(file);
        let mut input = File::open(&temp).map_err(|_| FILE_ERROR)?;
        let mut digest = Sha256::new();
        let length = std::io::copy(&mut input, &mut digest).map_err(|_| FILE_ERROR)?;
        drop(input);
        let wide = |p: &Path| {
            p.as_os_str()
                .encode_wide()
                .chain(Some(0))
                .collect::<Vec<_>>()
        };
        let flags = MOVEFILE_WRITE_THROUGH
            | if replace {
                MOVEFILE_REPLACE_EXISTING
            } else {
                0
            };
        // A selection that was new cannot replace a file created before the final rename.
        if unsafe { MoveFileExW(wide(&temp).as_ptr(), wide(&target).as_ptr(), flags) } == 0 {
            return Err(FILE_ERROR.into());
        }
        Ok(
            json!({"status":"saved","fileName":name.to_string_lossy(),"sha256":format!("{:x}",digest.finalize()),"byteLength":length}),
        )
    })();
    if result.is_err() {
        let _ = fs::remove_file(temp);
    } // Best-effort cleanup of this export's unique private staging file.
    result
}

fn read_archive(path: &Path, passphrase: &str) -> Result<(Archive, String)> {
    struct HashingReader<R>(R, Sha256);
    impl<R: Read> Read for HashingReader<R> {
        fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
            let count = self.0.read(buffer)?;
            self.1.update(&buffer[..count]);
            Ok(count)
        }
    }
    let file = OpenOptions::new()
        .read(true)
        .share_mode(FILE_SHARE_READ)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)
        .map_err(|_| FILE_ERROR)?;
    let meta = file.metadata().map_err(|_| FILE_ERROR)?;
    if !meta.is_file() || meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
        return Err(FILE_ERROR.into());
    }
    let mut reader = HashingReader(BufReader::new(file), Sha256::new());
    let clear = encryption::decrypt(&mut reader, meta.len(), passphrase)?;
    let mut archive = match serde_json::from_slice::<Archive>(&clear) {
        Ok(archive) if archive.schema_version == 4 => match archive.validate() {
            Ok(()) => archive,
            Err(_) => legacy_v4::decode(&clear)?,
        },
        Ok(archive) => {
            archive.validate()?;
            archive
        }
        Err(_) => legacy_v4::decode(&clear)?,
    };
    archive.canonicalize_exceptions()?;
    Ok((archive, format!("{:x}", reader.1.finalize())))
}
#[cfg(test)]
fn open(path: &Path, passphrase: &str) -> Result<Archive> {
    read_archive(path, passphrase).map(|v| v.0)
}

pub(crate) fn run(
    vault: &LocalVault,
    session: &str,
    action: Action,
    choose: impl FnOnce(bool) -> Result<Option<PathBuf>>,
) -> Result<Value> {
    let _transfer = vault.claim_transfer()?;
    vault.with_connection(session, |_, _| Ok(()))?;
    use operations::history::{run as operation_history, Query};
    match action {
        Action::ListHistoricalGames {
            league_id,
            season_id,
            run_id,
            offset,
        } => vault.with_league(session, &league_id, |conn, actor| {
            let tx = store::db(conn.transaction())?;
            let (revision, _) = operations::history::scope(&tx, actor, &league_id, &season_id)?;
            operations::historical_games::page(
                &tx, &league_id, &season_id, &run_id, offset, revision,
            )
        }),
        Action::ListTerminalOperations {
            league_id,
            season_id,
            offset,
        } => operation_history(
            vault,
            session,
            Query::List {
                league_id,
                season_id,
                offset,
            },
        ),
        Action::ReadTerminalOperation {
            league_id,
            season_id,
            id,
        } => operation_history(
            vault,
            session,
            Query::Read {
                league_id,
                season_id,
                id,
            },
        ),
        Action::PreviewTerminalUndo {
            league_id,
            season_id,
            id,
            expected_revision,
        } => operation_history(
            vault,
            session,
            Query::PreviewUndo {
                league_id,
                season_id,
                id,
                expected_revision,
            },
        ),
        Action::ConfirmTerminalUndo {
            league_id,
            season_id,
            id,
            expected_revision,
            preview_token,
            operation_id,
        } => operation_history(
            vault,
            session,
            Query::ConfirmUndo {
                league_id,
                season_id,
                id,
                expected_revision,
                preview_token,
                operation_id,
            },
        ),
        Action::Export {
            league_id,
            passphrase,
        } => {
            let secret = Zeroizing::new(passphrase);
            let Some(path) = choose(true)? else {
                return Ok(json!({"status":"canceled"}));
            };
            vault.with_archive(session,Destination::League(&league_id), |connection, profile, app, _| {
                let tx = store::db(connection.transaction())?;
                let mut record = store::read(&tx, &profile.id, &league_id)?;
                record
                    .archive
                    .source
                    .actors
                    .insert(profile.id.clone(), profile.name.clone());
                store::remember_export(&tx,&league_id,&record)?;
                let mut receipt=save(&path, app, &record.archive, &secret)?;
                if tx.commit().is_err() {
                    receipt["warning"]=json!("Your file was saved. SquadLogic could not record its version for future comparisons.");
                }
                Ok(receipt)
            })
        }
        Action::Preview {
            mode,
            league_id,
            passphrase,
        } => {
            let secret = Zeroizing::new(passphrase);
            if (mode == Mode::Update) != league_id.is_some() {
                return Err(
                    "ARCHIVE_SCOPE: Choose an existing destination league for an update.".into(),
                );
            }
            let Some(path) = choose(false)? else {
                return Ok(json!({"status":"canceled"}));
            };
            let (archive, digest) = read_archive(&path, &secret)?;
            let target = league_id.clone();
            vault.with_archive(session,target.as_deref().map_or(Destination::Personal,Destination::League),|connection,profile,_,preview|{
                let mut tx=store::db(connection.transaction())?;
                let mut current=league_id.as_deref().map(|id|store::read(&tx,&profile.id,id)).transpose()?;
                if let Some(local)=&mut current {local.archive.source.actors.insert(profile.id.clone(),profile.name.clone());}
                if current.as_ref().is_some_and(|v|v.archive.league_lineage!=archive.league_lineage){return Err("ARCHIVE_SCOPE: Choose a league with the same lineage or import a new independent copy.".into());}
                let changes=apply::reviewed_differences(&mut tx,&archive,current.as_ref(),&profile.id)?;
                let revision=current.as_ref().map(|v|v.archive.source.revision);
                let id=Uuid::new_v4().to_string();let conflicts:Vec<_>=changes.iter().filter(|c|c.conflict).map(|v|v.id.clone()).collect();
                let value=json!({"status":"ready","previewId":id,"fileName":path.file_name().unwrap_or_default().to_string_lossy(),"sha256":digest,"attribution":"archiveReported","source":archive.source,"counts":archive.counts,"changes":changes,"conflicts":conflicts,"baseRevision":revision});
                store::db(tx.commit())?;
                *preview=Some(Staged{id,archive,target:league_id,base_revision:revision,expires:Instant::now()+Duration::from_secs(30*60)});
                Ok(value)
            })
        }
        Action::Cancel { preview_id } => {
            vault.with_archive(session, Destination::Personal, |_, _, _, stage| {
                if stage.as_ref().is_some_and(|p| p.id == preview_id) {
                    *stage = None;
                }
                Ok(json!({"status":"canceled"}))
            })
        }
        Action::Confirm {
            preview_id,
            operation_id,
            overrides,
            copy_name,
        } => vault.with_archive(
            session,
            Destination::Preview(&preview_id),
            |conn, profile, _, stage| {
                let unique: BTreeSet<_> = overrides.iter().cloned().collect();
                if unique.len() != overrides.len() {
                    return Err(INVALID.into());
                }
                let copy_name = alias::normalize(copy_name.as_deref())?;
                if let Some(receipt) = apply::previous(
                    conn,
                    &profile.id,
                    &preview_id,
                    &operation_id,
                    &unique,
                    copy_name,
                )? {
                    return Ok(receipt);
                }
                let p = stage
                    .as_ref()
                    .filter(|s| s.id == preview_id && s.expires > Instant::now())
                    .ok_or(
                        "ARCHIVE_PREVIEW: Open the archive and review it again before confirming.",
                    )?;
                let result =
                    apply::confirm(conn, &profile.id, p, &operation_id, &unique, copy_name)?;
                *stage = None;
                Ok(result)
            },
        ),
    }
}
