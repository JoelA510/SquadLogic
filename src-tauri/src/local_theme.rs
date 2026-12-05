use std::{fs, io, path::Path};

/// Appearance belongs to this Windows account, including the screen before profile selection.
/// The presence of an empty file means dark. Creating or removing it is one atomic change.
pub(super) fn preference(directory: &Path, dark: Option<bool>) -> io::Result<bool> {
    let marker = directory.join("dark-theme");
    match dark {
        Some(true) => {
            fs::create_dir_all(directory)?;
            match fs::File::create_new(&marker) {
                Ok(_) => return Ok(true),
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
                Err(e) => return Err(e),
            }
        }
        Some(false) => {
            return match fs::remove_file(marker) {
                Ok(()) => Ok(false),
                Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(false),
                Err(e) => Err(e),
            }
        }
        None => {}
    }
    match fs::symlink_metadata(marker) {
        Ok(info) if info.is_file() => Ok(true),
        Ok(_) => Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "Invalid theme preference",
        )),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(e) => Err(e),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn appearance_survives_reopen_and_keeps_each_account_separate() {
        let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        let other = dir.join("other-account");
        assert!(!preference(&dir, None).unwrap());
        assert!(preference(&dir, Some(true)).unwrap());
        assert!(preference(&dir, Some(true)).unwrap());
        assert!(preference(&dir, None).unwrap());
        assert!(!preference(&other, None).unwrap());
        assert!(!preference(&dir, Some(false)).unwrap());
        assert!(!preference(&dir, Some(false)).unwrap());
        assert!(!preference(&dir, None).unwrap());
        let marker = dir.join("dark-theme");
        fs::create_dir(&marker).unwrap();
        assert!(preference(&dir, None).is_err());
        assert!(preference(&dir, Some(true)).is_err());
        fs::remove_dir(marker).unwrap();
        fs::remove_dir(dir).unwrap();
    }
}
