use super::*;
use std::{
    fs::OpenOptions,
    io::Read,
    os::windows::fs::{MetadataExt, OpenOptionsExt},
    path::Path,
};
use windows_sys::Win32::Storage::FileSystem::{
    FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_OPEN_REPARSE_POINT, FILE_SHARE_READ,
};

pub const MAX: usize = 10 * 1024 * 1024;
const INVALID: &str = "PERMIT_FILE: Choose a PDF, JPEG or PNG facility permit of up to 10 MiB.";
#[derive(Clone, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Attachment {
    pub name: String,
    pub mime: String,
    pub byte_length: usize,
    pub sha256: String,
}
impl Attachment {
    pub(crate) fn validate(&self) -> Result<()> {
        let name = &self.name;
        let ext = Path::new(name)
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or_default()
            .to_ascii_lowercase();
        let expected = match ext.as_str() {
            "pdf" => "application/pdf",
            "jpg" | "jpeg" => "image/jpeg",
            "png" => "image/png",
            _ => return Err(INVALID.into()),
        };
        if name.trim() != name
            || name.chars().count() > 255
            || name.contains(['/', '\\', ':', '<', '>', '"', '|', '?', '*'])
            || name.chars().any(char::is_control)
            || self.mime != expected
            || !(1..=MAX).contains(&self.byte_length)
            || self.sha256.len() != 64
            || !self
                .sha256
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        {
            return Err(INVALID.into());
        }
        Ok(())
    }
    pub(crate) fn verify(&self, bytes: &[u8]) -> Result<()> {
        self.validate()?;
        if bytes.len() != self.byte_length
            || digest(bytes) != self.sha256
            || media_type(bytes) != Some(self.mime.as_str())
        {
            return Err("PERMIT_INTEGRITY: The saved attachment did not match its recorded type, length and digest.".into());
        }
        Ok(())
    }
}
pub(crate) fn digest(bytes: &[u8]) -> String {
    format!("{:x}", sha2::Sha256::digest(bytes))
}
fn media_type(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(b"%PDF-")
        && bytes[bytes.len().saturating_sub(1024)..]
            .windows(5)
            .any(|w| w == b"%%EOF")
    {
        Some("application/pdf")
    } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) && bytes.ends_with(&[0xff, 0xd9]) {
        Some("image/jpeg")
    } else if bytes.starts_with(b"\x89PNG\r\n\x1a\n")
        && bytes.get(12..16) == Some(b"IHDR")
        && bytes.ends_with(b"IEND\xaeB\x60\x82")
    {
        Some("image/png")
    } else {
        None
    }
}
pub(super) fn read(path: &Path) -> Result<(Attachment, Zeroizing<Vec<u8>>)> {
    let file = OpenOptions::new()
        .read(true)
        .share_mode(FILE_SHARE_READ)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)
        .map_err(|_| "PERMIT_IO: Windows could not open the selected permit.")?;
    let meta = file.metadata().map_err(|_| INVALID)?;
    if !meta.is_file()
        || meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
        || !(1..=MAX as u64).contains(&meta.len())
    {
        return Err(INVALID.into());
    }
    let mut data = Zeroizing::new(Vec::with_capacity(meta.len() as usize));
    file.take(MAX as u64 + 1)
        .read_to_end(&mut data)
        .map_err(|_| INVALID)?;
    let info = Attachment {
        name: path
            .file_name()
            .and_then(|s| s.to_str())
            .ok_or(INVALID)?
            .into(),
        mime: media_type(&data).ok_or(INVALID)?.into(),
        byte_length: data.len(),
        sha256: digest(&data),
    };
    info.validate()?;
    Ok((info, data))
}
