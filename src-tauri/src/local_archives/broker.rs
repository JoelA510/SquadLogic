//! Keep the picker grant with the selection. A brokered path is metadata only.
//! Never reopen it, stage a sibling, or grant the renderer filesystem access.
use super::{
    picker::{self, Dialog},
    FileSelection, Result, FILE_ERROR,
};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    fs::OpenOptions,
    io::{self, Read, Write},
    ops::Deref,
    os::windows::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
};
use windows::{
    core::{Interface, HSTRING},
    Storage::{
        Pickers::{FileOpenPicker, FileSavePicker},
        StorageFile,
        Streams::{DataReader, DataWriter},
    },
    Win32::{Foundation::HWND, UI::Shell::IInitializeWithWindow},
};
use windows_sys::Win32::Storage::FileSystem::{
    FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_OPEN_REPARSE_POINT, FILE_SHARE_READ,
};

fn dialog_error(step: &str, error: windows::core::Error) -> String {
    // Expose a stable stage and HRESULT without a system error's path or file name.
    format!(
        "FILE_DIALOG: Windows could not complete file selection ({step} 0x{:08X}).",
        error.code().0 as u32
    )
}
const LOCATION: &str = "ARCHIVE_LOCATION: Save outside SquadLogic's private application folders.";
const CHUNK: usize = 65536;

pub(crate) struct PickedFile {
    path: PathBuf,
    grant: Option<StorageFile>,
    // Fields drop in declaration order. Release the grant first.
    _apartment: Option<crate::isolation::Apartment>,
}

impl From<PathBuf> for PickedFile {
    fn from(path: PathBuf) -> Self {
        Self {
            path,
            grant: None,
            _apartment: None,
        }
    }
}

impl Deref for PickedFile {
    type Target = Path;
    fn deref(&self) -> &Self::Target {
        &self.path
    }
}

fn configure_save(
    picker: &FileSavePicker,
    filter: &FileOpenPicker,
    title: &str,
    name: &str,
) -> windows::core::Result<()> {
    // Windows derives the default extension from the first choice.
    // https://learn.microsoft.com/uwp/api/windows.storage.pickers.filesavepicker.defaultfileextension
    picker
        .FileTypeChoices()?
        .Insert(&HSTRING::from(title), &filter.FileTypeFilter()?)?;
    let stem = Path::new(name).file_stem().unwrap_or_default();
    picker.SetSuggestedFileName(&HSTRING::from(stem))
}

pub(super) fn pick(
    owner: windows_sys::Win32::Foundation::HWND,
    selection: FileSelection,
    title: &str,
    name: &str,
    ext: &str,
    save: bool,
) -> Result<Dialog> {
    // Start on the owner STA. Join only on the calling worker so the window can
    // keep dispatching messages while the broker has the user's attention.
    let mut step = "filters";
    let operation = (|| -> windows::core::Result<_> {
        let open = FileOpenPicker::new()?;
        let types = open.FileTypeFilter()?;
        if matches!(selection, FileSelection::OpenPermit) {
            for suffix in [".pdf", ".jpg", ".jpeg", ".png"] {
                types.Append(&suffix.into())?;
            }
        } else {
            types.Append(&format!(".{ext}").into())?;
        }
        if save {
            step = "save-window";
            let picker = FileSavePicker::new()?;
            unsafe {
                picker
                    .cast::<IInitializeWithWindow>()?
                    .Initialize(HWND(owner))?;
            }
            step = "save-types";
            configure_save(&picker, &open, title, name)?;
            step = "save-start";
            picker.PickSaveFileAsync()
        } else {
            step = "open-window";
            unsafe {
                open.cast::<IInitializeWithWindow>()?
                    .Initialize(HWND(owner))?;
            }
            step = "open-start";
            open.PickSingleFileAsync()
        }
    })()
    .map_err(|error| dialog_error(step, error))?;
    Ok(Box::new(move || {
        let item = (|| -> windows::core::Result<_> {
            let apartment = crate::isolation::Apartment::enter()?;
            let file = match operation.join() {
                Ok(file) => file,
                // A successful null StorageFile is the picker cancellation contract.
                Err(error) if error.code().0 == 0 => return Ok(None),
                Err(error) => return Err(error),
            };
            Ok(Some(PickedFile {
                path: file.Path()?.to_os_string().into(),
                grant: Some(file),
                _apartment: Some(apartment),
            }))
        })()
        .map_err(|error| dialog_error("selection", error))?;
        if let Some(file) = &item {
            picker::validate(file, &selection)?;
        }
        Ok(item)
    }))
}

struct Reader(DataReader);
impl Read for Reader {
    fn read(&mut self, output: &mut [u8]) -> io::Result<usize> {
        let count = output.len().min(CHUNK);
        if count == 0 {
            return Ok(0);
        }
        let n = self
            .0
            .LoadAsync(count as u32)
            .and_then(|op| op.join())
            .map_err(io::Error::other)? as usize;
        if n > count {
            return Err(io::Error::other(FILE_ERROR));
        }
        if n != 0 {
            self.0
                .ReadBytes(&mut output[..n])
                .map_err(io::Error::other)?;
        }
        Ok(n)
    }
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
    pub(super) fn brokered(&self) -> bool {
        self.grant.is_some()
    }

    pub(crate) fn read<T>(
        &self,
        consume: impl FnOnce(&mut dyn Read, u64) -> Result<T>,
    ) -> Result<T> {
        if let Some(file) = &self.grant {
            return crate::isolation::worker(|| {
                let stream = file.OpenReadAsync()?.join()?;
                let mut reader =
                    Reader(DataReader::CreateDataReader(&stream.GetInputStreamAt(0)?)?);
                Ok(consume(&mut reader, stream.Size()?))
            })
            .map_err(|_| FILE_ERROR)?;
        }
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
        let file = self.grant.as_ref().ok_or(FILE_ERROR)?;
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
        crate::isolation::worker(|| {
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
    fn windows_accepts_a_single_archive_extension_and_preserves_the_stem() {
        crate::isolation::initialize_test_host();
        let _ui = crate::isolation::Apartment::ui().unwrap();
        let open = FileOpenPicker::new().unwrap();
        open.FileTypeFilter()
            .unwrap()
            .Append(&".squadlogic".into())
            .unwrap();
        let save = FileSavePicker::new().unwrap();
        configure_save(&save, &open, "League", "Test.2026.squadlogic").unwrap();
        let choices = save.FileTypeChoices().unwrap();
        assert_eq!(choices.Size().unwrap(), 1);
        let extensions = choices.Lookup(&"League".into()).unwrap();
        assert_eq!(extensions.Size().unwrap(), 1);
        assert_eq!(extensions.GetAt(0).unwrap().to_string(), ".squadlogic");
        assert_eq!(save.SuggestedFileName().unwrap().to_string(), "Test.2026");
    }

    #[test]
    fn diagnostic_contains_only_the_picker_stage_and_code() {
        let error = windows::core::Error::new(
            windows::core::HRESULT(0x80070005u32 as i32),
            "private-name.csv",
        );
        let message = dialog_error("save-start", error);
        assert!(message.ends_with("(save-start 0x80070005)."));
        assert!(!message.contains("private-name"));
    }

    #[test]
    fn selected_item_round_trip_and_interrupted_overwrite() {
        crate::isolation::initialize_test_host();
        let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        std::fs::create_dir(&root).unwrap();
        let path = root.join("Synthetic.csv");
        let bytes = vec![b'x'; CHUNK + 1];
        std::fs::write(&path, vec![b'z'; CHUNK * 2]).unwrap();
        let apartment = crate::isolation::Apartment::enter().unwrap();
        let grant = StorageFile::GetFileFromPathAsync(&HSTRING::from(path.as_os_str()))
            .unwrap()
            .join()
            .unwrap();
        let picked = PickedFile {
            path: path.clone(),
            grant: Some(grant),
            _apartment: Some(apartment),
        };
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
