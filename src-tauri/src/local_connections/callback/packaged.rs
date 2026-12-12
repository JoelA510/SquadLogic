//! Only a browser return reaches this second process. Never open a profile, write
//! a callback to disk, or send a verifier, session or token across processes.
use super::{parameters, ResultCode, BUSY};
use std::{
    fs::{File, OpenOptions},
    io::{Read, Write},
    os::windows::{fs::OpenOptionsExt, io::FromRawHandle},
    time::{Duration, Instant},
};
use windows::{
    core::Interface,
    ApplicationModel::{Activation::IProtocolActivatedEventArgs, AppInstance},
    Win32::System::WinRT::{RoInitialize, RoUninitialize, RO_INIT_SINGLETHREADED},
};
use windows_sys::Win32::{
    Foundation::{ERROR_NO_DATA, ERROR_PIPE_LISTENING, INVALID_HANDLE_VALUE},
    Storage::FileSystem::{
        FILE_FLAG_FIRST_PIPE_INSTANCE, PIPE_ACCESS_INBOUND, SECURITY_IDENTIFICATION,
        SECURITY_SQOS_PRESENT,
    },
    System::Pipes::{
        CreateNamedPipeW, PIPE_NOWAIT, PIPE_READMODE_MESSAGE, PIPE_REJECT_REMOTE_CLIENTS,
        PIPE_TYPE_MESSAGE,
    },
};
use zeroize::Zeroizing;

const SCHEME: &str = "tech.secureyour.squadlogic:";
const MAX: usize = 4200;

fn pipe(state: &str) -> String {
    format!(r"\\.\pipe\LOCAL\SquadLogic-{state}")
}

pub(super) struct Pending {
    state: String,
    file: Option<File>,
    deadline: Instant,
}

impl Pending {
    pub(super) fn new(state: String) -> Result<Self, String> {
        // The unguessable name belongs to exactly one attempt. Closing the profile
        // drops the only server handle, even if the browser is still open.
        let name: Vec<u16> = pipe(&state).encode_utf16().chain(Some(0)).collect();
        let handle = unsafe {
            CreateNamedPipeW(
                name.as_ptr(),
                PIPE_ACCESS_INBOUND | FILE_FLAG_FIRST_PIPE_INSTANCE,
                PIPE_NOWAIT
                    | PIPE_REJECT_REMOTE_CLIENTS
                    | PIPE_TYPE_MESSAGE
                    | PIPE_READMODE_MESSAGE,
                1,
                0,
                MAX as u32,
                0,
                std::ptr::null(),
            )
        };
        if handle == INVALID_HANDLE_VALUE {
            return Err(BUSY.into());
        }
        Ok(Self {
            state,
            file: Some(unsafe { File::from_raw_handle(handle) }),
            deadline: Instant::now() + Duration::from_secs(300),
        })
    }

    pub(super) fn poll(&mut self) -> Option<ResultCode> {
        if Instant::now() >= self.deadline || self.file.is_none() {
            self.file = None;
            return Some(ResultCode::Expired);
        }
        let mut buffer = Zeroizing::new([0; MAX]);
        let result = match self.file.as_mut()?.read(&mut buffer[..]) {
            Err(error)
                if matches!(
                    error.raw_os_error().map(|n| n as u32),
                    Some(ERROR_NO_DATA | ERROR_PIPE_LISTENING)
                ) =>
            {
                return None
            }
            Ok(n) => std::str::from_utf8(&buffer[..n])
                .ok()
                .and_then(|path| parameters(path, &self.state)),
            Err(_) => None,
        };
        self.file = None;
        Some(result.unwrap_or(ResultCode::Expired))
    }
}

fn forward(uri: &str) -> Option<()> {
    if uri.len() > MAX || !uri.is_ascii() || uri.bytes().any(|b| b.is_ascii_control()) {
        return None;
    }
    let path = uri.strip_prefix(SCHEME)?;
    let (state, _) = path
        .strip_prefix("/desktop/callback?state=")?
        .split_once('&')?;
    let nonce = state.strip_prefix("ac1.")?;
    if nonce.len() != 43
        || !nonce
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b))
    {
        return None;
    }
    parameters(path, state)?;
    let mut output = OpenOptions::new()
        .write(true)
        .custom_flags(SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION)
        .open(pipe(state))
        .ok()?;
    (output.write(path.as_bytes()).ok()? == path.len()).then_some(())
}

fn protocol_uri() -> windows::core::Result<String> {
    let activation: IProtocolActivatedEventArgs = AppInstance::GetActivatedEventArgs()?.cast()?;
    Ok(activation.Uri()?.AbsoluteUri()?.to_string())
}

pub(crate) fn handle_activation() -> bool {
    if crate::isolation::isolated() != Ok(true) {
        return false;
    }
    // Packaged desktop activation can supply the URI as a launch argument.
    // Consume protocol activation before Tauri creates a second workspace.
    let argument = std::env::args_os()
        .nth(1)
        .and_then(|a| a.into_string().ok())
        .filter(|a| a.starts_with(SCHEME));
    let uri = argument.or_else(|| unsafe {
        RoInitialize(RO_INIT_SINGLETHREADED).ok()?;
        let uri = protocol_uri();
        RoUninitialize();
        uri.ok()
    });
    if let Some(uri) = uri {
        if forward(&Zeroizing::new(uri)).is_none() {
            eprintln!("SquadLogic could not match the sign-in return to an active attempt.");
        }
        return true;
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn windows_return_is_bounded_to_one_live_attempt() {
        let state = format!("ac1.{}", super::super::nonce().unwrap().as_str());
        let mut pending = Pending::new(state.clone()).unwrap();
        let uri = format!("{SCHEME}/desktop/callback?state={state}&code=synthetic");
        assert!(pending.poll().is_none());
        assert!(forward(&uri.replace("ac1.", "ac1.x")).is_none());
        assert!(forward(&uri.replace(SCHEME, "https://other.example")).is_none());
        assert!(forward(&format!("{uri}&code=again")).is_none());
        assert!(forward(&uri).is_some());
        assert!(matches!(pending.poll(), Some(ResultCode::Approved(code)) if *code == "synthetic"));
        assert!(forward(&uri).is_none());
        assert!(matches!(pending.poll(), Some(ResultCode::Expired)));
        let mut expired = Pending::new(state.clone()).unwrap();
        expired.deadline = Instant::now();
        assert!(matches!(expired.poll(), Some(ResultCode::Expired)));
        let canceled = Pending::new(state).unwrap();
        drop(canceled);
        assert!(forward(&uri).is_none());
    }
}
