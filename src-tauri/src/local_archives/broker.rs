//! Win32 app isolation brokers access to the chosen file. It does not grant
//! permission to create staging files in the parent directory.
use super::{Result, FILE_ERROR};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    fs::{File, OpenOptions},
    io::{self, Read, Seek, Write},
    ops::Deref,
    os::windows::{
        fs::{MetadataExt, OpenOptionsExt},
        io::AsRawHandle,
    },
    path::{Path, PathBuf},
};
use windows::{
    core::HSTRING,
    Storage::{StorageFile, Streams::DataWriter},
};
use windows_sys::Win32::Storage::FileSystem::{
    FileDispositionInfo, SetFileInformationByHandle, DELETE, FILE_ATTRIBUTE_REPARSE_POINT,
    FILE_DISPOSITION_INFO, FILE_FLAG_OPEN_REPARSE_POINT, FILE_GENERIC_READ, FILE_GENERIC_WRITE,
    FILE_SHARE_READ,
};

const LOCATION: &str = "ARCHIVE_LOCATION: Save outside SquadLogic's private application folders.";
const CHUNK: usize = 65536;

enum Destination {
    Direct,
    New,
    Replace,
}

pub(crate) struct PickedFile {
    path: PathBuf,
    destination: Destination,
}

impl From<PathBuf> for PickedFile {
    fn from(path: PathBuf) -> Self {
        Self {
            path,
            destination: Destination::Direct,
        }
    }
}

impl Deref for PickedFile {
    type Target = Path;
    fn deref(&self) -> &Self::Target {
        &self.path
    }
}

// Mark this exact handle for cleanup until the write and read-back finish.
// Never remove by path after an error. Someone else may now own the name.
fn delete_pending(file: &File, delete: bool) -> Result<()> {
    let info = FILE_DISPOSITION_INFO { DeleteFile: delete };
    // The caller holds this file exclusively and the buffer lives through the call.
    let ok = unsafe {
        SetFileInformationByHandle(
            file.as_raw_handle(),
            FileDispositionInfo,
            std::ptr::from_ref(&info).cast(),
            std::mem::size_of_val(&info) as u32,
        )
    };
    if ok == 0 {
        return Err(FILE_ERROR.into());
    }
    Ok(())
}

fn save_new(path: &Path, write: impl FnOnce(&mut dyn Write) -> Result<()>) -> Result<Value> {
    let mut output = OpenOptions::new()
        .write(true)
        .create_new(true)
        .access_mode(FILE_GENERIC_READ | FILE_GENERIC_WRITE | DELETE)
        .share_mode(0)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)
        .map_err(|_| FILE_ERROR)?;
    delete_pending(&output, true)?;
    write(&mut output)?;
    output.sync_all().map_err(|_| FILE_ERROR)?;
    output.rewind().map_err(|_| FILE_ERROR)?;
    let mut digest = Sha256::new();
    let len = io::copy(&mut output, &mut digest).map_err(|_| FILE_ERROR)?;
    if len == 0 || output.metadata().map_err(|_| FILE_ERROR)?.len() != len {
        return Err(FILE_ERROR.into());
    }
    let name = path.file_name().ok_or(FILE_ERROR)?.to_string_lossy();
    delete_pending(&output, false)?;
    Ok(
        json!({"status":"saved", "fileName": name, "byteLength": len,
        "sha256":format!("{:x}", digest.finalize())}),
    )
}

struct Writer {
    stream: DataWriter,
    digest: Sha256,
    len: u64,
}
impl Write for Writer {
    fn write(&mut self, input: &[u8]) -> io::Result<usize> {
        let chunk = &input[..input.len().min(CHUNK)];
        if chunk.is_empty() {
            return Ok(0);
        }
        self.stream.WriteBytes(chunk).map_err(io::Error::other)?;
        let written = self
            .stream
            .StoreAsync()
            .and_then(|op| op.join())
            .map_err(io::Error::other)?;
        if written as usize != chunk.len() {
            return Err(io::Error::other(FILE_ERROR));
        }
        self.len += u64::from(written);
        self.digest.update(chunk);
        Ok(chunk.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        match self.stream.FlushAsync().and_then(|op| op.join()) {
            Ok(true) => Ok(()),
            _ => Err(io::Error::other(FILE_ERROR)),
        }
    }
}

impl PickedFile {
    pub(super) fn selected_save(path: PathBuf) -> Result<Self> {
        let destination = match std::fs::symlink_metadata(&path) {
            Ok(meta)
                if meta.is_file() && meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0 =>
            {
                Destination::Replace
            }
            Ok(_) => return Err(FILE_ERROR.into()),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Destination::New,
            Err(_) => return Err(FILE_ERROR.into()),
        };
        Ok(Self { path, destination })
    }

    pub(super) fn brokered(&self) -> bool {
        !matches!(self.destination, Destination::Direct)
    }

    pub(crate) fn read<T>(
        &self,
        consume: impl FnOnce(&mut dyn Read, u64) -> Result<T>,
    ) -> Result<T> {
        let mut file = OpenOptions::new()
            .read(true)
            .share_mode(FILE_SHARE_READ)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .open(&self.path)
            .map_err(|_| FILE_ERROR)?;
        let meta = file.metadata().map_err(|_| FILE_ERROR)?;
        if !meta.is_file() || meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            return Err(FILE_ERROR.into());
        }
        consume(&mut file, meta.len())
    }

    pub(super) fn save(
        &self,
        root: &Path,
        write: impl FnOnce(&mut dyn Write) -> Result<()>,
    ) -> Result<Value> {
        let name = self.file_name().ok_or(FILE_ERROR)?.to_string_lossy();
        let private = root.file_name().ok_or(FILE_ERROR)?;
        let roaming = dirs::data_dir().map(|p| p.join(private));
        let local = dirs::data_local_dir().map(|p| p.join(private));
        // Windows can expose the same app-local files through a virtualized path
        // and the physical package directory. Keep backups outside both views.
        let package = if crate::isolation::isolated()? {
            let local_folder = crate::isolation::worker(|| {
                windows::Storage::ApplicationData::Current()?
                    .LocalFolder()?
                    .Path()
            })
            .map_err(|_| LOCATION)?;
            Some(
                PathBuf::from(local_folder.to_os_string())
                    .parent()
                    .ok_or(LOCATION)?
                    .to_owned(),
            )
        } else {
            None
        };
        let destination = PathBuf::from(self.path.to_string_lossy().to_lowercase());
        for folder in [
            Some(root),
            roaming.as_deref(),
            local.as_deref(),
            package.as_deref(),
        ]
        .into_iter()
        .flatten()
        {
            if destination.starts_with(folder.to_string_lossy().to_lowercase()) {
                return Err(LOCATION.into());
            }
        }
        match self.destination {
            Destination::Direct => return Err(FILE_ERROR.into()),
            Destination::New => return save_new(&self.path, write),
            Destination::Replace => (),
        }
        crate::isolation::worker(|| {
            let file =
                StorageFile::GetFileFromPathAsync(&HSTRING::from(self.path.as_os_str()))?.join()?;
            let transaction = file.OpenTransactedWriteAsync()?.join()?;
            let stream = transaction.Stream()?;
            stream.SetSize(0)?;
            let mut writer = Writer {
                stream: DataWriter::CreateDataWriter(&stream.GetOutputStreamAt(0)?)?,
                digest: Sha256::new(),
                len: 0,
            };
            if let Err(error) = write(&mut writer) {
                return Ok(Err(error));
            }
            if writer.flush().is_err() || stream.Size()? != writer.len {
                return Ok(Err(FILE_ERROR.into()));
            }
            writer.stream.DetachStream()?;
            transaction.CommitAsync()?.join()?;
            Ok(Ok(json!({
                "status":"saved",
                "fileName":name,
                "sha256":format!("{:x}",writer.digest.finalize()),
                "byteLength":writer.len
            })))
        })
        .map_err(|_| FILE_ERROR)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn isolated_export_creates_only_the_selection_and_preserves_a_late_file() {
        crate::isolation::initialize_test_host();
        let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        std::fs::create_dir(&root).unwrap();
        let app = root.join("private");
        let path = root.join("Synthetic.csv");
        let picked = PickedFile::selected_save(path.clone()).unwrap();
        assert!(picked.save(&root, |_| panic!("private output")).is_err());
        assert!(!path.exists());
        let interrupted = picked.save(&app, |file| {
            file.write_all(b"interrupted").unwrap();
            Err("stop".into())
        });
        assert_eq!(interrupted.unwrap_err(), "stop");
        assert_eq!(std::fs::read_dir(&root).unwrap().count(), 0);
        let receipt = picked
            .save(&app, |file| {
                file.write_all(b"complete").unwrap();
                Ok(())
            })
            .unwrap();
        assert_eq!(receipt["byteLength"], 8);
        assert_eq!(
            receipt["sha256"],
            format!("{:x}", Sha256::digest(b"complete"))
        );
        assert_eq!(std::fs::read_dir(&root).unwrap().count(), 1);
        assert!(picked.save(&app, |_| panic!("late file")).is_err());
        assert_eq!(std::fs::read(&path).unwrap(), b"complete");
        assert!(PickedFile::selected_save(root.clone()).is_err());
        std::fs::remove_file(path).unwrap();
        std::fs::remove_dir(root).unwrap();
    }

    #[test]
    fn selected_item_round_trip_and_interrupted_overwrite() {
        crate::isolation::initialize_test_host();
        let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        std::fs::create_dir(&root).unwrap();
        let path = root.join("Synthetic.csv");
        let bytes = vec![b'x'; CHUNK + 1];
        std::fs::write(&path, vec![b'z'; CHUNK * 2]).unwrap();
        let picked = PickedFile::selected_save(path.clone()).unwrap();
        let app = root.join("private");
        assert!(picked.save(&root, |_| panic!("private output")).is_err());
        let receipt = picked
            .save(&app, |file| {
                file.write_all(&bytes).unwrap();
                Ok(())
            })
            .unwrap();
        assert_eq!(receipt["byteLength"], bytes.len());
        assert_eq!(receipt["sha256"], format!("{:x}", Sha256::digest(&bytes)));
        let result = picked.save(&app, |file| {
            file.write_all(b"interrupted").unwrap();
            Err("stop".into())
        });
        assert_eq!(result.unwrap_err(), "stop");
        let input = picked
            .read(|file, length| {
                let mut read = Vec::new();
                file.read_to_end(&mut read).unwrap();
                assert_eq!(read.len() as u64, length);
                Ok(read)
            })
            .unwrap();
        assert_eq!(input, bytes);
        drop(picked);
        std::fs::remove_file(path).unwrap();
        std::fs::remove_dir(root).unwrap();
    }
}
