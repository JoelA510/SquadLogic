use super::protocol::{Membership, Project};
use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;
use uuid::Uuid;
use zeroize::Zeroizing;

const STORE: &str =
    "CONNECTION_STORAGE: SquadLogic could not read or update this profile's deployment settings.";
pub(super) const UNKNOWN: &str =
    "CONNECTION_UNKNOWN: This connection is no longer in this profile.";
pub(super) struct Saved {
    pub id: Uuid,
    pub project: Project,
    pub user: Uuid,
    pub org: Membership,
    pub refresh: Option<Zeroizing<String>>,
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct View<'a> {
    pub connection_id: Uuid,
    pub api_origin: &'a str,
    pub auth_origin: &'a str,
    pub organization_id: Uuid,
    pub organization_name: &'a str,
    pub role: &'a str,
    pub remembered: bool,
    pub connected: bool,
    /// Whether this profile can sign this connection in again without the deployment's website:
    /// a remembered token in the profile vault, or a refresh grant still held for the unlocked
    /// profile. The in-memory grant is never written to the vault, so it is gone once the
    /// profile locks or the process exits, and this reports false again.
    pub renewable: bool,
}
impl Saved {
    /// `held` is true when the open profile still has a refresh grant for this connection in
    /// memory, whether or not its access token has expired.
    pub fn view(&self, connected: bool, held: bool) -> View<'_> {
        View {
            connection_id: self.id,
            api_origin: &self.project.deployment.api_origin,
            auth_origin: &self.project.deployment.auth_origin,
            organization_id: self.org.organization_id,
            organization_name: &self.org.name,
            role: &self.org.role,
            remembered: self.refresh.is_some(),
            connected,
            renewable: self.refresh.is_some() || held,
        }
    }
}

// This profile-local table deliberately lives outside the league/archive record model.
// SQLCipher encrypts every page using the selected profile’s DPAPI-wrapped key.
pub fn initialize(db: &Connection) -> Result<(), String> {
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS local_deployment_connections (
      id TEXT PRIMARY KEY, api_origin TEXT NOT NULL, organization_id TEXT NOT NULL,
      project TEXT NOT NULL,actor TEXT NOT NULL,organization_name TEXT NOT NULL,role TEXT NOT NULL,
      refresh_token TEXT,UNIQUE(api_origin,organization_id)
    )",
    )
    .map_err(|_| STORE.into())
}
fn row(r: &rusqlite::Row<'_>) -> rusqlite::Result<Saved> {
    use rusqlite::{types::Type, Error};
    let uuid = |index: usize| -> rusqlite::Result<Uuid> {
        Uuid::parse_str(&r.get::<_, String>(index)?)
            .map_err(|error| Error::FromSqlConversionFailure(index, Type::Text, Box::new(error)))
    };
    let project = serde_json::from_str(&r.get::<_, String>(1)?)
        .map_err(|error| Error::FromSqlConversionFailure(1, Type::Text, Box::new(error)))?;
    Ok(Saved {
        id: uuid(0)?,
        project,
        user: uuid(2)?,
        org: Membership {
            organization_id: uuid(3)?,
            name: r.get(4)?,
            role: r.get(5)?,
        },
        refresh: r.get::<_, Option<String>>(6)?.map(Zeroizing::new),
    })
}
const SELECT:&str="SELECT id,project,actor,organization_id,organization_name,role,refresh_token FROM local_deployment_connections";

pub fn list(db: &Connection) -> Result<Vec<Saved>, String> {
    let mut stmt = db
        .prepare(&format!(
            "{SELECT} ORDER BY api_origin,organization_name,id"
        ))
        .map_err(|_| STORE)?;
    let rows = stmt.query_map([], row).map_err(|_| STORE)?;
    rows.collect::<Result<_, _>>().map_err(|_| STORE.into())
}
pub fn find(db: &Connection, id: Uuid) -> Result<Saved, String> {
    db.query_row(&format!("{SELECT} WHERE id=?1"), [id.to_string()], row)
        .optional()
        .map_err(|_| STORE)?
        .ok_or_else(|| UNKNOWN.into())
}
pub fn save(
    db: &Connection,
    project: &Project,
    user: Uuid,
    org: &Membership,
    refresh: Option<&str>,
) -> Result<Saved, String> {
    let id: String=db.query_row("INSERT INTO local_deployment_connections(id,api_origin,organization_id,project,actor,organization_name,role,refresh_token) VALUES (?1,?2,?3,?4,?5,?6,?7,?8) ON CONFLICT(api_origin,organization_id) DO UPDATE SET project=excluded.project,actor=excluded.actor,organization_name=excluded.organization_name,role=excluded.role,refresh_token=excluded.refresh_token RETURNING id",params![Uuid::new_v4().to_string(),project.deployment.api_origin,org.organization_id.to_string(),serde_json::to_string(project).map_err(|_|STORE)?,user.to_string(),org.name,org.role,refresh],|r|r.get(0)).map_err(|_|STORE)?;
    find(db, Uuid::parse_str(&id).map_err(|_| STORE)?)
}
pub fn rotate(db: &Connection, saved: &Saved, next: &str) -> Result<(), String> {
    let previous = saved.refresh.as_ref().map(|s| s.as_str()).ok_or(STORE)?;
    let count=db.execute("UPDATE local_deployment_connections SET refresh_token=?1 WHERE id=?2 AND actor=?3 AND refresh_token=?4",params![next,saved.id.to_string(),saved.user.to_string(),previous]).map_err(|_|STORE)?;
    if count != 1 {
        return Err(UNKNOWN.into());
    }
    Ok(())
}
pub fn forget(db: &Connection, id: Uuid) -> Result<(), String> {
    let count = db
        .execute(
            "DELETE FROM local_deployment_connections WHERE id=?1",
            [id.to_string()],
        )
        .map_err(|_| STORE)?;
    if count != 1 {
        return Err(UNKNOWN.into());
    }
    Ok(())
}
