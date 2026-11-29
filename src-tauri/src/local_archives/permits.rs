use super::{
    model::{Content, Record, Result, INVALID},
    store::db,
};
use crate::local_permits::{Attachment, Permit};
use base64::{engine::general_purpose::STANDARD, Engine};
use rusqlite::{params, Connection};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use zeroize::Zeroizing;

pub(super) fn parse_row(value: &Value) -> Result<(Permit, Option<Attachment>)> {
    let mut metadata = value.as_object().cloned().ok_or(INVALID)?;
    let file: Option<Attachment> =
        serde_json::from_value(metadata.remove("file").ok_or(INVALID)?).map_err(|_| INVALID)?;
    let permit: Permit = serde_json::from_value(Value::Object(metadata)).map_err(|_| INVALID)?;
    permit.validate()?;
    if permit.id.is_none() {
        return Err(INVALID.into());
    }
    if let Some(f) = &file {
        f.validate()?;
    }
    Ok((permit, file))
}
pub(super) fn remap(permit: &mut Permit, map: &impl Fn(&str) -> String) {
    permit.id = permit.id.as_deref().map(map);
    for id in permit.field_ids.iter_mut().chain(&mut permit.location_ids) {
        *id = map(id);
    }
    // Coverage has no ordering. Normalize after translating into this identity namespace.
    permit.field_ids.sort();
    permit.location_ids.sort();
}
pub(super) fn read(
    conn: &Connection,
    league: &str,
    map: &impl Fn(&str) -> String,
    rows: &mut Vec<Record>,
) -> Result<()> {
    let mut stmt = db(conn.prepare("SELECT id FROM local_permits WHERE league_id=?"))?;
    let mut query = db(stmt.query([league]))?;
    while let Some(row) = db(query.next())? {
        let id: String = db(row.get(0))?;
        let value = crate::local_permits::record(conn, league, &id)?.ok_or(INVALID)?;
        let (mut metadata, file) = parse_row(&value)?;
        remap(&mut metadata, map);
        rows.push(Record {
            lineage: id,
            content: Content::Permit { metadata, file },
        });
    }
    Ok(())
}
fn observe(out: &mut BTreeMap<String, Attachment>, file: Option<Attachment>) -> Result<()> {
    if let Some(f) = file {
        f.validate()?;
        if out
            .get(&f.sha256)
            .is_some_and(|v| v.byte_length != f.byte_length || v.mime != f.mime)
        {
            return Err(INVALID.into());
        }
        out.insert(f.sha256.clone(), f);
    }
    Ok(())
}
/// One document a history record names, with the permit it belonged to at
/// that point. The identity comes from the recorded image, so it is still
/// available after the permit itself is deleted.
pub(super) struct Document {
    pub permit: String,
    pub issuer: String,
    pub number: Option<String>,
    pub file: Attachment,
}
/// Every document one immutable history record names, one entry per recorded
/// occurrence: the before and after of a saved permit or a replaced file, and
/// each permit version of a nested archive import. Any other record names
/// none.
pub(super) fn history_documents(content: &Content) -> Result<Vec<Document>> {
    let mut named = Vec::new();
    let mut observe_image = |permit: &Permit, file: Option<Attachment>| -> Result<()> {
        if let Some(file) = file {
            file.validate()?;
            named.push(Document {
                permit: permit.id.clone().ok_or(INVALID)?,
                issuer: permit.issuer.clone(),
                number: permit.permit_number.clone(),
                file,
            });
        }
        Ok(())
    };
    match content {
        Content::History {
            action, changes, ..
        } if action == "saveFacilityPermit" || action == "setFacilityPermitFile" => {
            for key in ["before", "after"] {
                if !changes[key].is_null() {
                    let (permit, file) = parse_row(&changes[key])?;
                    observe_image(&permit, file)?;
                }
            }
        }
        Content::History {
            action, changes, ..
        } if action == "importLeagueArchive" => {
            for v in changes["versions"].as_array().into_iter().flatten() {
                for key in ["before", "after"] {
                    let s = &v[key];
                    if s["kind"] == "permit" {
                        let metadata: Permit =
                            serde_json::from_value(s["metadata"].clone()).map_err(|_| INVALID)?;
                        observe_image(
                            &metadata,
                            serde_json::from_value(s["file"].clone()).map_err(|_| INVALID)?,
                        )?;
                    }
                }
            }
        }
        _ => (),
    }
    Ok(named)
}
/// The document a permit has attached now. A shared organization holds these
/// and no others.
pub(super) fn attached_digests(rows: &[Record]) -> BTreeSet<String> {
    rows.iter()
        .filter_map(|row| match &row.content {
            Content::Permit { file: Some(f), .. } => Some(f.sha256.clone()),
            _ => None,
        })
        .collect()
}
/// The digests this one record says its holder does not keep. A transfer to a
/// shared organization writes these on the records it sends; a local league
/// never does, because it keeps every document it has ever attached.
///
/// The statement belongs to the record that carries it, never to a digest
/// everywhere: another record of this league may hold the same bytes, and
/// that requirement stands.
pub(super) fn unavailable_digests(content: &Content) -> BTreeSet<String> {
    match content {
        Content::History { changes, .. } => changes["offlineDocuments"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|v| v.as_str().map(str::to_owned))
            .collect(),
        _ => BTreeSet::new(),
    }
}
/// Include each distinct permit file still referenced by a live permit or its immutable history.
/// A replacement keeps its earlier bytes available for the next independent transfer.
///
/// A record that came from a shared organization says which of the documents
/// *it* names its holder does not keep, and those occurrences ask for
/// nothing: requiring them would refuse an archive the organization can never
/// complete. Any other record that names the same bytes still requires them,
/// so a league's own attachment history keeps its documents in its exports.
pub(super) fn references(rows: &[Record]) -> Result<BTreeMap<String, Attachment>> {
    let mut wanted = BTreeMap::new();
    for row in rows {
        match &row.content {
            Content::Permit { file, .. } => observe(&mut wanted, file.clone())?,
            Content::History { .. } => {
                let unavailable = unavailable_digests(&row.content);
                for document in history_documents(&row.content)? {
                    if !unavailable.contains(&document.file.sha256) {
                        observe(&mut wanted, Some(document.file))?;
                    }
                }
            }
            _ => (),
        }
    }
    Ok(wanted)
}
pub(super) fn load_blobs(
    conn: &Connection,
    league: &str,
    rows: &[Record],
) -> Result<BTreeMap<String, String>> {
    let files = references(rows)?;
    let mut result = BTreeMap::new();
    let mut total = 0;
    for (hash, info) in files {
        total += info.byte_length;
        if total > 96 * 1024 * 1024 {
            return Err(
                "ARCHIVE_SIZE: The facility attachments exceed the archive capacity.".into(),
            );
        }
        let bytes = Zeroizing::new(db(conn.query_row(
            "SELECT bytes FROM local_permit_blobs WHERE league_id=? AND sha256=?",
            params![league, hash],
            |r| r.get::<_, Vec<u8>>(0),
        ))?);
        info.verify(&bytes)?;
        result.insert(hash, STANDARD.encode(bytes.as_slice()));
    }
    Ok(result)
}
pub(super) fn checked_bytes(
    info: &Attachment,
    blobs: &BTreeMap<String, String>,
) -> Result<Zeroizing<Vec<u8>>> {
    let encoded = blobs
        .get(&info.sha256)
        .ok_or("ARCHIVE_PERMIT: A recorded facility attachment is missing.")?;
    if encoded.len() != info.byte_length.div_ceil(3) * 4 {
        return Err(INVALID.into());
    }
    let bytes = Zeroizing::new(STANDARD.decode(encoded).map_err(|_| INVALID)?);
    info.verify(&bytes)?;
    Ok(bytes)
}
pub(super) fn validate(rows: &[Record], blobs: &BTreeMap<String, String>) -> Result<()> {
    let wanted = references(rows)?;
    if wanted.len() != blobs.len() {
        return Err(
            "ARCHIVE_PERMIT: The attachment list does not match the recorded facility permits."
                .into(),
        );
    }
    for info in wanted.values() {
        checked_bytes(info, blobs)?;
    }
    Ok(())
}
