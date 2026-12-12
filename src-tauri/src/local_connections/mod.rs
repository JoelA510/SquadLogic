mod callback;
pub(crate) use callback::handle_activation;
mod checkpoint;
mod checkpoint_schema;
#[cfg(test)]
mod checkpoint_schema_tests;
pub(crate) use checkpoint_schema::initialize_league_checkpoints;
mod protocol;
mod store;
mod sync;
#[cfg(test)]
mod tests;
pub(crate) mod transfer;
pub(crate) use store::initialize as init;

use crate::local_vault::LocalVault;
use callback::{Handoff, ResultCode};
use protocol::{seconds, Deployment, Grant, Project, Provider, SIGN_IN};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    sync::{Mutex, TryLockError},
};
use tauri::Url;
use uuid::Uuid;

const GONE:&str="CONNECTION_ATTEMPT: This sign-in no longer belongs to the open profile. Start a new connection.";
const NO_ORG:&str="CONNECTION_MEMBERSHIP: This account no longer has access to that organization. Choose another organization or sign in again.";
const BUSY: &str =
    "CONNECTION_BUSY: Another deployment operation is still running. Try again when it finishes.";
type Reply = Result<Value, String>;

#[derive(Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(crate) enum Action {
    List,
    Begin {
        deployment: Deployment,
    },
    BeginOfficial,
    Poll {
        attempt_id: Uuid,
    },
    Cancel {
        attempt_id: Uuid,
    },
    SelectOrganization {
        attempt_id: Uuid,
        organization_id: Uuid,
        remember: bool,
    },
    Resume {
        connection_id: Uuid,
    },
    OpenWorkspace {
        connection_id: Uuid,
    },
    OpenAccessManagement {
        connection_id: Uuid,
    },
    Disconnect {
        connection_id: Uuid,
    },
    Forget {
        connection_id: Uuid,
    },
    Revoke {
        connection_id: Uuid,
    },
}

enum Stage {
    Waiting(Handoff),
    Choosing(Grant),
    Done {
        connection_id: Uuid,
        organization_id: Uuid,
        remember: bool,
    },
}
struct Attempt {
    id: Uuid,
    project: Project,
    stage: Stage,
}
#[derive(Default)]
pub(crate) struct Session {
    pull: Option<transfer::Pull>,
    attempt: Option<Attempt>,
    grants: HashMap<Uuid, Grant>,
    validated: HashSet<Uuid>,
}

#[derive(Default)]
pub(crate) struct Operations(Mutex<()>);

impl Operations {
    fn run<T>(&self, action: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
        let _claim = self.0.try_lock().map_err(|error| match error {
            TryLockError::WouldBlock => BUSY,
            TryLockError::Poisoned(_) => protocol::UNAVAILABLE,
        })?;
        action()
    }
}

pub(crate) fn run(
    vault: &LocalVault,
    ops: &Operations,
    session: &str,
    action: Action,
    open: impl FnOnce(&Url) -> Result<(), String>,
) -> Reply {
    if matches!(action, Action::List) {
        return vault.with_deployment(session, |db, work| {
            let all = store::list(db)?;
            let now = seconds()?;
            let visible = all
                .iter()
                .map(|row| {
                    let held = work.grants.contains_key(&row.id);
                    let signed = work.validated.contains(&row.id)
                        && work.grants.get(&row.id).is_some_and(|g| g.expires > now);
                    // A temporary sign-in whose access token has expired is still renewable
                    // while the profile stays unlocked: `credential` falls back to the grant
                    // held here, so Reconnect has something to use.
                    row.view(signed, held)
                })
                .collect::<Vec<_>>();
            Ok(json!({"connections":visible}))
        });
    }
    ops.run(|| {
        // Recheck after every provider call. A lock/switch invalidates the initiating native session.
        vault.with_deployment(session, |_, _| Ok(()))?;
        match action {
            Action::List => unreachable!(),
            Action::OpenWorkspace { connection_id }
            | Action::OpenAccessManagement { connection_id } => {
                let manage_access = matches!(action, Action::OpenAccessManagement { .. });
                let site = vault.with_deployment(session, |db, _| {
                    let saved = store::find(db, connection_id)?;
                    let configured = saved.project.deployment.normalized(false)?;
                    let mut url = Url::parse(&configured.auth_origin).map_err(|_| {
                        "CONNECTION_SETUP: The saved workspace website is invalid.".to_owned()
                    })?;
                    if manage_access {
                        url.set_path("/desktop/access");
                        url.set_fragment(Some(&format!("account={}", saved.user)));
                    }
                    Ok(url)
                })?;
                open(&site)?;
                Ok(json!({"status":"opened"}))
            }
            Action::Begin { deployment } => begin(
                vault,
                session,
                Provider::new()?.discover(&deployment)?,
                open,
            ),
            Action::BeginOfficial => begin(vault, session, Provider::new()?.official()?, open),
            Action::Poll { attempt_id } => poll(vault, session, attempt_id, &Provider::new()?),
            Action::SelectOrganization {
                attempt_id,
                organization_id,
                remember,
            } => select(
                vault,
                session,
                attempt_id,
                organization_id,
                remember,
                &Provider::new()?,
            ),
            Action::Cancel { attempt_id } => vault.with_deployment(session, |_, state| {
                active(state, attempt_id)?;
                state.attempt = None;
                Ok(json!({"status":"canceled"}))
            }),
            Action::Disconnect { connection_id } => vault.with_deployment(session, |db, state| {
                store::find(db, connection_id)?;
                state.grants.remove(&connection_id);
                state.validated.remove(&connection_id);
                Ok(json!({"status":"disconnected"}))
            }),
            Action::Forget { connection_id } => vault.with_deployment(session, |db, state| {
                store::forget(db, connection_id)?;
                state.grants.remove(&connection_id);
                state.validated.remove(&connection_id);
                Ok(json!({"status":"forgotten"}))
            }),
            Action::Resume { connection_id } => {
                resume(vault, session, connection_id, &Provider::new()?)
            }
            Action::Revoke { connection_id } => {
                let provider = Provider::new()?;
                let (row, grant) = credential(vault, session, connection_id, &provider)?;
                provider.sign_out(&row.project, &grant.access)?;
                vault.with_deployment(session, |db, state| {
                    store::forget(db, connection_id)?;
                    state.grants.remove(&connection_id);
                    state.validated.remove(&connection_id);
                    Ok(json!({"status":"revoked"}))
                })
            }
        }
    })
}
fn active(state: &mut Session, id: Uuid) -> Result<&mut Attempt, String> {
    state
        .attempt
        .as_mut()
        .filter(|a| a.id == id)
        .ok_or_else(|| GONE.into())
}

fn begin(
    vault: &LocalVault,
    session: &str,
    project: Project,
    open: impl FnOnce(&Url) -> Result<(), String>,
) -> Reply {
    vault.with_deployment(session, |_, state| {
        if state
            .attempt
            .as_ref()
            .is_some_and(|a| !matches!(a.stage, Stage::Done { .. }))
        {
            return Err(
                "CONNECTION_PENDING: Finish or cancel the current sign-in before starting another."
                    .into(),
            );
        }
        let (handoff, url) = Handoff::start(&project)?;
        let id = Uuid::new_v4();
        open(&url)?;
        state.attempt = Some(Attempt {
            id,
            project,
            stage: Stage::Waiting(handoff),
        });
        Ok(json!({"status":"waiting","attemptId":id}))
    })
}

enum Decision {
    Reply(Value),
    Approved(
        Project,
        zeroize::Zeroizing<String>,
        zeroize::Zeroizing<String>,
    ),
    Choosing(Project, Grant),
}
fn poll(vault: &LocalVault, session: &str, id: Uuid, provider: &Provider) -> Reply {
    let outcome=vault.with_deployment(session,|db,state|{
        let a=active(state,id)?;
        match &mut a.stage{
            Stage::Done{connection_id,..}=>Ok(Decision::Reply(json!({"status":"connected","connection":store::find(db,*connection_id)?.view(true,true)}))),
            Stage::Choosing(grant)=>Ok(Decision::Choosing(a.project.clone(),grant.clone())),
            Stage::Waiting(listener)=>match listener.poll(){
                None=>Ok(Decision::Reply(json!({"status":"waiting","attemptId":id}))),
                Some(ResultCode::Approved(code))=>Ok(Decision::Approved(a.project.clone(),code,listener.verifier.clone())),
                Some(other)=>{state.attempt=None;Ok(Decision::Reply(json!({"status":if matches!(other,ResultCode::Denied){"denied"}else{"expired"}})))}
            }
        }
    })?;
    let (project, grant) = match outcome {
        Decision::Reply(value) => return Ok(value),
        Decision::Choosing(project, grant) => (project, grant),
        Decision::Approved(project, code, verifier) => {
            let result = provider.exchange(&project, &code, &verifier);
            vault.with_deployment(session, |_, state| {
                let a = active(state, id)?;
                match &result {
                    Ok(grant) => a.stage = Stage::Choosing(grant.clone()),
                    Err(_) => state.attempt = None,
                }
                Ok(())
            })?;
            match result {
                Ok(grant) => (project, grant),
                Err(message) => return Ok(json!({"status":"restartRequired","message":message})),
            }
        }
    };
    let orgs = provider.memberships(&project, &grant)?;
    vault.with_deployment(session, |_, s| {
        active(s, id)?;
        Ok(json!({"status":"chooseOrganization","attemptId":id,"organizations":orgs}))
    })
}

fn select(
    vault: &LocalVault,
    session: &str,
    id: Uuid,
    org: Uuid,
    remember: bool,
    provider: &Provider,
) -> Reply {
    let choice = vault.with_deployment(session, |db, state| {
        let a = active(state, id)?;
        match &a.stage {
            Stage::Choosing(g) => Ok(Decision::Choosing(a.project.clone(), g.clone())),
            Stage::Done {
                connection_id,
                organization_id,
                remember: was,
            } if *organization_id == org && *was == remember => Ok(Decision::Reply(
                json!({"connection":store::find(db,*connection_id)?.view(true,true)}),
            )),
            _ => Err(GONE.into()),
        }
    })?;
    let (project, grant) = match choice {
        Decision::Reply(v) => return Ok(v),
        Decision::Choosing(p, g) => (p, g),
        _ => unreachable!(),
    };
    let membership = provider
        .memberships(&project, &grant)?
        .into_iter()
        .find(|m| m.organization_id == org)
        .ok_or(NO_ORG)?;
    vault.with_deployment(session, |db, state| {
        let a = active(state, id)?;
        let row = store::save(
            db,
            &project,
            grant.user,
            &membership,
            remember.then_some(grant.refresh.as_str()),
        )?;
        a.stage = Stage::Done {
            connection_id: row.id,
            organization_id: org,
            remember,
        };
        state.grants.insert(row.id, grant);
        state.validated.insert(row.id);
        Ok(json!({"connection":row.view(true,true)}))
    })
}

fn credential(
    vault: &LocalVault,
    session: &str,
    id: Uuid,
    provider: &Provider,
) -> Result<(store::Saved, Grant), String> {
    let (row, cached) = vault.with_deployment(session, |db, state| {
        Ok((store::find(db, id)?, state.grants.get(&id).cloned()))
    })?;
    if let Some(g) = &cached {
        if g.expires > seconds()?.saturating_add(45) {
            return Ok((row, g.clone()));
        }
    }
    let refresh = row
        .refresh
        .as_ref()
        .or_else(|| cached.as_ref().map(|g| &g.refresh))
        .ok_or(SIGN_IN)?;
    let grant = provider.refresh(&row.project, refresh)?;
    if grant.user != row.user {
        return Err(SIGN_IN.into());
    }
    // Persist a rotated remembered token before any subsequent member/network read can fail.
    vault.with_deployment(session, |db, state| {
        if row.refresh.is_some() {
            store::rotate(db, &row, &grant.refresh)?
        }
        state.grants.insert(id, grant.clone());
        state.validated.remove(&id);
        Ok(())
    })?;
    Ok((row, grant))
}

fn resume(vault: &LocalVault, session: &str, id: Uuid, provider: &Provider) -> Reply {
    let (row, grant) = credential(vault, session, id, provider)?;
    let org = provider
        .memberships(&row.project, &grant)?
        .into_iter()
        .find(|o| o.organization_id == row.org.organization_id);
    vault.with_deployment(session, |db, state| {
        let Some(org) = org else {
            state.grants.remove(&id);
            state.validated.remove(&id);
            return Err(NO_ORG.into());
        };
        let next = store::save(
            db,
            &row.project,
            grant.user,
            &org,
            row.refresh.is_some().then_some(grant.refresh.as_str()),
        )?;
        state.grants.insert(id, grant);
        state.validated.insert(id);
        Ok(json!({"connection":next.view(true,true)}))
    })
}
