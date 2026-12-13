use super::broker::PickedFile;
use std::{ffi::OsString, os::windows::ffi::OsStringExt, path::PathBuf};
use windows_sys::Win32::{
    Foundation::HWND,
    UI::Controls::Dialogs::{
        CommDlgExtendedError, GetOpenFileNameW, GetSaveFileNameW, OFN_EXPLORER, OFN_FILEMUSTEXIST,
        OFN_HIDEREADONLY, OFN_NOCHANGEDIR, OFN_OVERWRITEPROMPT, OFN_PATHMUSTEXIST, OPENFILENAMEW,
    },
};

pub(crate) enum FileSelection {
    OpenArchive,
    SaveArchive,
    OpenPermit,
    SavePermit(String),
    SaveReport(String),
    SaveTemplate(&'static str),
}
/// The renderer supplies neither directories nor path fragments. Permit export suggests the
/// previously validated filename recorded in this profile's encrypted database.
pub(crate) fn choose(owner: HWND, selection: FileSelection) -> Result<Option<PickedFile>, String> {
    let save = matches!(
        selection,
        FileSelection::SaveArchive
            | FileSelection::SavePermit(_)
            | FileSelection::SaveReport(_)
            | FileSelection::SaveTemplate(_)
    );
    let permit = matches!(
        selection,
        FileSelection::OpenPermit | FileSelection::SavePermit(_)
    );
    let (title, default) = match &selection {
        FileSelection::OpenArchive => ("Open encrypted league archive", ""),
        FileSelection::SaveArchive => (
            "Save encrypted league archive",
            "SquadLogic league.squadlogic",
        ),
        FileSelection::OpenPermit => ("Choose facility permit attachment", ""),
        FileSelection::SavePermit(name) => ("Save facility permit attachment", name.as_str()),
        FileSelection::SaveReport(name) => ("Save league report", name.as_str()),
        FileSelection::SaveTemplate(name) => ("Save weekly field template", *name),
    };
    let mut buffer = vec![0u16; 32768];
    for (cell, ch) in buffer.iter_mut().zip(default.encode_utf16()) {
        *cell = ch;
    }
    let report = matches!(selection, FileSelection::SaveReport(_));
    let template = matches!(selection, FileSelection::SaveTemplate(_));
    let (filter, ext) = if template {
        if default.ends_with(".xlsx") {
            ("Excel workbook (*.xlsx)\0*.xlsx\0\0", "xlsx")
        } else {
            ("CSV template (*.csv)\0*.csv\0\0", "csv")
        }
    } else if report {
        match std::path::Path::new(default)
            .extension()
            .and_then(|s| s.to_str())
        {
            Some("csv") => ("CSV report (*.csv)\0*.csv\0\0", "csv"),
            Some("ics") => ("Calendar (*.ics)\0*.ics\0\0", "ics"),
            _ => return Err("REPORT_FORMAT: Choose a CSV or calendar export.".into()),
        }
    } else if permit {
        (
            "Facility permit (*.pdf, *.jpg, *.jpeg, *.png)\0*.pdf;*.jpg;*.jpeg;*.png\0\0",
            std::path::Path::new(default)
                .extension()
                .and_then(|v| v.to_str())
                .unwrap_or(""),
        )
    } else {
        (
            "SquadLogic league archive (*.squadlogic)\0*.squadlogic\0\0",
            "squadlogic",
        )
    };
    // Windows 11 brokers these common dialogs in an app silo. WinRT desktop
    // picker initialization inside AppContainer fails with E_ACCESSDENIED
    // (https://github.com/microsoft/microsoft-ui-xaml/issues/9557).
    let isolated = crate::isolation::isolated()?;
    let filter: Vec<_> = filter.encode_utf16().collect();
    let title: Vec<_> = title.encode_utf16().chain(Some(0)).collect();
    let extension: Vec<_> = ext.encode_utf16().chain(Some(0)).collect();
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
    validate(&path, &selection)?;
    if isolated && save {
        return PickedFile::selected_save(path).map(Some);
    }
    Ok(Some(path.into()))
}

pub(super) fn validate(path: &std::path::Path, selection: &FileSelection) -> Result<(), String> {
    let template = matches!(selection, FileSelection::SaveTemplate(_));
    let report = matches!(selection, FileSelection::SaveReport(_));
    let permit = matches!(
        selection,
        FileSelection::OpenPermit | FileSelection::SavePermit(_)
    );
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    let allowed = match selection {
        FileSelection::OpenPermit => matches!(ext.as_str(), "pdf" | "jpg" | "jpeg" | "png"),
        FileSelection::SavePermit(name) | FileSelection::SaveReport(name) => {
            std::path::Path::new(name)
                .extension()
                .is_some_and(|expected| expected.eq_ignore_ascii_case(&ext))
        }
        FileSelection::SaveTemplate(name) => std::path::Path::new(name)
            .extension()
            .is_some_and(|expected| expected.eq_ignore_ascii_case(&ext)),
        _ => ext == "squadlogic",
    };
    if !path.is_absolute() || !allowed {
        return Err(if template{"TEMPLATE_FORMAT: Keep the selected template file extension."}else if report{"REPORT_FORMAT: Keep the selected CSV or calendar file extension."}else if permit{"PERMIT_FORMAT: Keep the recorded attachment type when saving and choose a PDF, JPEG or PNG when opening."}else{"ARCHIVE_FORMAT: Choose a file with the .squadlogic extension."}.into());
    }
    Ok(())
}
