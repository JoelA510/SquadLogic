#![windows_subsystem = "windows"]

use std::{
    ffi::OsString,
    fs, io,
    os::windows::fs::MetadataExt,
    path::{Path, PathBuf},
    process::ExitCode,
    thread,
    time::{Duration, Instant},
};

#[derive(Debug, PartialEq)]
enum Failure {
    Unavailable,
    Redirected,
    Busy,
}

fn exists(root: &Path) -> Result<bool, Failure> {
    match fs::symlink_metadata(root) {
        Ok(metadata) if metadata.file_attributes() & 0x400 != 0 || !metadata.is_dir() => {
            Err(Failure::Redirected)
        }
        Ok(_) => Ok(true),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(_) => Err(Failure::Busy),
    }
}

fn remove_profiles(roots: &[PathBuf; 2], timeout: Duration) -> Result<(), Failure> {
    let deadline = Instant::now() + timeout;
    loop {
        // Inspect both roots before deleting anything. The standard library also removes
        // directory links encountered inside a tree without descending into their targets.
        let presence = [exists(&roots[0]), exists(&roots[1])];
        if presence.contains(&Err(Failure::Redirected)) {
            return Err(Failure::Redirected);
        }
        let mut retry = false;
        for (root, present) in roots.iter().zip(presence) {
            match present {
                Ok(false) => (),
                Ok(true) => {
                    if let Err(error) = fs::remove_dir_all(root) {
                        retry |= error.kind() != io::ErrorKind::NotFound;
                    }
                }
                Err(_) => retry = true,
            }
        }
        if !retry && roots.iter().all(|root| exists(root) == Ok(false)) {
            return Ok(());
        }
        if Instant::now() >= deadline {
            return Err(Failure::Busy);
        }
        thread::sleep(Duration::from_millis(250));
    }
}

fn product_id(
    compiled: Option<&str>,
    arguments: impl Iterator<Item = OsString>,
) -> Result<&str, Failure> {
    let id = compiled.ok_or(Failure::Unavailable)?;
    // Refuse a mismatched package before inspecting any profile. Only the compiled ID
    // can select directories, including when two build variants are packaged together.
    if !arguments.eq(["--delete-app-data", id])
        || id.is_empty()
        || id.split('.').any(|part| {
            part.is_empty() || !part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
    {
        return Err(Failure::Unavailable);
    }
    Ok(id)
}

fn run() -> Result<(), Failure> {
    let id = product_id(
        option_env!("SQUADLOGIC_PROFILE_IDENTIFIER"),
        std::env::args_os().skip(1),
    )?;
    let folder = |base: Option<PathBuf>| {
        base.filter(|path| path.is_absolute())
            .map(|path| path.join(id))
            .ok_or(Failure::Unavailable)
    };
    let roots = [folder(dirs::data_dir())?, folder(dirs::data_local_dir())?];
    remove_profiles(&roots, Duration::from_secs(10))
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(Failure::Unavailable) => ExitCode::from(2),
        Err(Failure::Redirected) => ExitCode::from(3),
        Err(Failure::Busy) => ExitCode::from(4),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{os::windows::fs::OpenOptionsExt, process::Command, time::SystemTime};

    struct Fixture(PathBuf);

    impl Fixture {
        fn new(label: &str) -> Self {
            let stamp = SystemTime::now()
                .duration_since(SystemTime::UNIX_EPOCH)
                .unwrap()
                .as_nanos();
            let dir = std::env::temp_dir().join(format!(
                "squadlogic-profile-{label}-{}-{stamp}",
                std::process::id()
            ));
            fs::create_dir(&dir).unwrap();
            Self(dir)
        }

        fn roots(&self) -> [PathBuf; 2] {
            [self.0.join("roaming"), self.0.join("local")]
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            // Best-effort cleanup of this test's newly created private directory.
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn junction(link: &Path, target: &Path) {
        // An NTFS directory junction can be created by a standard Windows user.
        let result = Command::new("powershell.exe")
            .args(["-NoProfile", "-NonInteractive", "-Command", "$ErrorActionPreference = 'Stop'; $null = New-Item -ItemType Junction -Path $env:SQUADLOGIC_TEST_LINK -Target $env:SQUADLOGIC_TEST_TARGET"])
            .env("SQUADLOGIC_TEST_LINK", link)
            .env("SQUADLOGIC_TEST_TARGET", target)
            .status().unwrap();
        assert!(result.success());
    }

    #[test]
    fn the_request_must_match_the_product_embedded_at_build_time() {
        let hosted = "tech.secureyour.squadlogic";
        let qa = "tech.secureyour.squadlogic.qa";
        let args =
            |name: &str| [OsString::from("--delete-app-data"), OsString::from(name)].into_iter();
        assert_eq!(product_id(Some(hosted), args(hosted)), Ok(hosted));
        assert_eq!(product_id(Some(qa), args(qa)), Ok(qa));
        assert_eq!(
            product_id(Some(qa), args(hosted)),
            Err(Failure::Unavailable)
        );
        assert_eq!(product_id(None, args(hosted)), Err(Failure::Unavailable));
        assert_eq!(
            product_id(Some(".."), args("..")),
            Err(Failure::Unavailable)
        );
    }

    #[test]
    fn a_persistent_handle_refuses_and_an_unlocked_retry_succeeds() {
        let fixture = Fixture::new("lock");
        let roots = fixture.roots();
        fs::create_dir(&roots[1]).unwrap();
        let file = roots[1].join("marker");
        let held = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .share_mode(1)
            .open(&file)
            .unwrap();
        assert_eq!(remove_profiles(&roots, Duration::ZERO), Err(Failure::Busy));
        assert!(file.exists());
        drop(held);
        assert_eq!(remove_profiles(&roots, Duration::ZERO), Ok(()));
        assert!(roots.iter().all(|root| !root.exists()));
    }

    #[test]
    fn a_redirected_root_is_refused_and_a_nested_link_keeps_its_target() {
        let fixture = Fixture::new("junction");
        let roots = fixture.roots();
        let outside = fixture.0.join("outside");
        fs::create_dir(&outside).unwrap();
        fs::write(outside.join("export"), b"synthetic export").unwrap();
        fs::create_dir(&roots[0]).unwrap();
        fs::write(roots[0].join("keep"), b"still present").unwrap();
        junction(&roots[1], &outside);
        assert_eq!(
            remove_profiles(&roots, Duration::ZERO),
            Err(Failure::Redirected)
        );
        assert!(roots[0].join("keep").exists());
        fs::remove_dir(&roots[1]).unwrap();
        fs::create_dir(&roots[1]).unwrap();
        junction(&roots[1].join("link"), &outside);
        assert_eq!(remove_profiles(&roots, Duration::ZERO), Ok(()));
        assert_eq!(
            fs::read(outside.join("export")).unwrap(),
            b"synthetic export"
        );
    }
}
