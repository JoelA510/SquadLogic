use std::{ffi::OsString, os::windows::ffi::OsStringExt, path::PathBuf};
use windows_sys::Win32::{
    Foundation::HWND,
    UI::Controls::Dialogs::{
        CommDlgExtendedError, GetOpenFileNameW, GetSaveFileNameW, OFN_EXPLORER, OFN_FILEMUSTEXIST,
        OFN_HIDEREADONLY, OFN_NOCHANGEDIR, OFN_OVERWRITEPROMPT, OFN_PATHMUSTEXIST, OPENFILENAMEW,
    },
};

/// Windows alone chooses the path. The renderer supplies neither directories nor path fragments.
pub(crate) fn choose(owner: HWND, save: bool) -> Result<Option<PathBuf>, String> {
    let mut buffer = vec![0_u16; 32_768];
    if save {
        for (place, ch) in buffer
            .iter_mut()
            .zip("SquadLogic league.squadlogic".encode_utf16())
        {
            *place = ch;
        }
    }
    let filter: Vec<_> = "SquadLogic league archive (*.squadlogic)\0*.squadlogic\0\0"
        .encode_utf16()
        .collect();
    let title: Vec<_> = if save {
        "Save encrypted league archive"
    } else {
        "Open encrypted league archive"
    }
    .encode_utf16()
    .chain(Some(0))
    .collect();
    let extension: Vec<_> = "squadlogic".encode_utf16().chain(Some(0)).collect();
    let mut options = OPENFILENAMEW {
        lStructSize: std::mem::size_of::<OPENFILENAMEW>() as u32,
        hwndOwner: owner,
        lpstrFilter: filter.as_ptr(),
        nFilterIndex: 1,
        lpstrFile: buffer.as_mut_ptr(),
        nMaxFile: buffer.len() as u32,
        lpstrDefExt: extension.as_ptr(),
        lpstrTitle: title.as_ptr(),
        Flags: OFN_EXPLORER
            | OFN_HIDEREADONLY
            | OFN_NOCHANGEDIR
            | OFN_PATHMUSTEXIST
            | if save {
                OFN_OVERWRITEPROMPT
            } else {
                OFN_FILEMUSTEXIST
            },
        ..Default::default()
    };
    // Windows fills only the owned buffer, up to nMaxFile; all wide inputs outlive the dialog.
    let ok = unsafe {
        if save {
            GetSaveFileNameW(&mut options)
        } else {
            GetOpenFileNameW(&mut options)
        }
    };
    if ok == 0 {
        return if unsafe { CommDlgExtendedError() } == 0 {
            Ok(None)
        } else {
            Err("ARCHIVE_DIALOG: Windows could not open the file picker.".into())
        };
    }
    let end = buffer
        .iter()
        .position(|ch| *ch == 0)
        .ok_or("ARCHIVE_DIALOG: Windows returned an invalid archive selection.")?;
    let path = PathBuf::from(OsString::from_wide(&buffer[..end]));
    if !path.is_absolute()
        || !path
            .extension()
            .is_some_and(|ext| ext.eq_ignore_ascii_case("squadlogic"))
    {
        return Err("ARCHIVE_FORMAT: Choose a file with the .squadlogic extension.".into());
    }
    Ok(Some(path))
}
