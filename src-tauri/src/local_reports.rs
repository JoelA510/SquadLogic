use crate::local_archives::{save_external, FileSelection};
use crate::local_vault::LocalVault;
use serde_json::{json, Value};
use std::{
    io::Write,
    path::{Path, PathBuf},
};

const MAX_BYTES: usize = 32 * 1024 * 1024;
const INVALID: &str = "REPORT_INVALID: Choose a named CSV or calendar report of up to 32 MiB.";

fn validate(format: &str, name: &str, content: &str) -> Result<(), String> {
    if !matches!(format, "csv" | "ics")
        || name.trim() != name
        || name.chars().count() > 160
        || name
            .chars()
            .any(|c| c.is_control() || r#"\/:*?"<>|"#.contains(c))
        || name.starts_with('.')
        || !name.ends_with(&format!(".{format}"))
        || content.is_empty()
        || content.len() > MAX_BYTES
        || content.as_bytes().contains(&0)
        || format == "ics"
            && !(content.starts_with("BEGIN:VCALENDAR\r\n")
                && content.ends_with("END:VCALENDAR\r\n"))
    {
        return Err(INVALID.into());
    }
    let base = name
        .split('.')
        .next()
        .unwrap_or_default()
        .trim_end()
        .to_ascii_uppercase();
    if matches!(
        base.as_str(),
        "CON" | "NUL" | "AUX" | "PRN" | "CONIN$" | "CONOUT$"
    ) || ["LPT", "COM"].iter().any(|p| {
        base.strip_prefix(p).is_some_and(|d| {
            matches!(
                d,
                "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
            )
        })
    }) {
        return Err(INVALID.into());
    }
    Ok(())
}

#[cfg(test)]
pub(crate) fn save(
    vault: &LocalVault,
    session: &str,
    format: String,
    suggested_name: String,
    content: String,
    choose: impl FnOnce(FileSelection) -> Result<Option<PathBuf>, String>,
) -> Result<Value, String> {
    save_scoped(
        vault,
        session,
        format,
        suggested_name,
        content,
        None,
        choose,
    )
}
pub(crate) fn save_scoped(
    vault: &LocalVault,
    session: &str,
    format: String,
    suggested_name: String,
    content: String,
    context: Option<crate::local_archives::ExportContext>,
    choose: impl FnOnce(FileSelection) -> Result<Option<PathBuf>, String>,
) -> Result<Value, String> {
    validate(&format, &suggested_name, &content)?;
    let _transfer = vault.claim_transfer()?;
    if let Some(scope) = &context {
        if let Some(saved) = scope.previous(vault, session, &suggested_name, &content)? {
            return Ok(saved);
        }
    } else {
        vault.with_connection(session, |_, _| Ok(()))?;
    }
    let requested_name = suggested_name.clone();
    let Some(path) = choose(FileSelection::SaveReport(suggested_name))? else {
        return Ok(json!({"status":"canceled"}));
    };
    let selected = path.file_name().and_then(|n| n.to_str()).ok_or(INVALID)?;
    let suffix = Path::new(selected)
        .extension()
        .and_then(|s| s.to_str())
        .ok_or(INVALID)?;
    if !suffix.eq_ignore_ascii_case(&format) {
        return Err(INVALID.into());
    }
    let root = vault.with_export_location(session, |root| Ok(root.to_owned()))?;
    let save = || {
        save_external(&path, &root, |file| {
            file.write_all(content.as_bytes())
                .map_err(|_| "REPORT_IO: Windows could not finish writing the report.".into())
        })
    };
    if let Some(scope) = context {
        if !crate::local_domain::valid_source_label(selected) {
            return Err(INVALID.into());
        }
        crate::local_archives::save_with_receipt(
            vault,
            session,
            &scope,
            &requested_name,
            &content,
            save,
        )
    } else {
        vault.with_connection(session, |_, _| save())
    }
}

/// The sample is public and fixed. The same two files are served by the hosted import.
pub(crate) fn save_weekly_template(
    vault: &LocalVault,
    session: &str,
    format: &str,
    choose: impl FnOnce(FileSelection) -> Result<Option<PathBuf>, String>,
) -> Result<Value, String> {
    let (name, bytes): (&str, &[u8]) = match format {
        "csv" => (
            "squadlogic-weekly-fields.csv",
            include_bytes!("../../frontend/public/templates/squadlogic-weekly-fields.csv"),
        ),
        "xlsx" => (
            "squadlogic-weekly-fields.xlsx",
            include_bytes!("../../frontend/public/templates/squadlogic-weekly-fields.xlsx"),
        ),
        _ => return Err("TEMPLATE_FORMAT: Choose CSV or Excel.".into()),
    };
    let _transfer = vault.claim_transfer()?;
    let root = vault.with_export_location(session, |root| Ok(root.to_owned()))?;
    let Some(path) = choose(FileSelection::SaveTemplate(name))? else {
        return Ok(json!({"status":"canceled"}));
    };
    if !path
        .extension()
        .and_then(|s| s.to_str())
        .is_some_and(|ext| ext.eq_ignore_ascii_case(format))
    {
        return Err("TEMPLATE_FORMAT: Keep the selected template file extension.".into());
    }
    vault.with_connection(session, |_, _| {
        save_external(&path, &root, |file| {
            file.write_all(bytes)
                .map_err(|_| "TEMPLATE_IO: Windows could not finish writing the template.".into())
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn report_type_bounds_and_filename_are_checked_before_opening_the_picker() {
        assert!(validate("csv", "SquadLogic League.csv", "Team,Score\r\nNorth,0").is_ok());
        assert!(validate(
            "ics",
            "SquadLogic League.ics",
            "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n"
        )
        .is_ok());
        for name in [
            "../league.csv",
            "COM1.csv",
            "CON.name.csv",
            "AUX .csv",
            "League:shadow.csv",
            ".csv",
            "league.cmd",
        ] {
            assert!(validate("csv", name, "Team\r\nNorth").is_err());
        }
        assert!(validate("ics", "League.ics", "Team,Score").is_err());
        assert!(validate("csv", "League.csv", "Team\0Score").is_err());
    }
}
