use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use reqwest::{
    blocking::{Client, Response},
    redirect::Policy,
    StatusCode,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    io::Read,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tauri::Url;
use uuid::Uuid;
use zeroize::Zeroizing;

pub(super) const CALLBACK: &str = "http://127.0.0.1:47963/desktop/callback";
const OFFICIAL_SITE: &str = "https://squadlogic.secureyour.tech";
const OFFICIAL_API: &str = "https://mmwupqsjkikqzvmdvuzm.supabase.co";
pub(super) const UNAVAILABLE: &str = "CONNECTION_UNAVAILABLE: The deployment did not respond. Your local work is available. Try again when connected.";
pub(super) const SIGN_IN: &str = "CONNECTION_SIGN_IN: Sign in to this deployment again.";
const INVALID: &str = "CONNECTION_SETUP: Check the project's HTTPS API and authentication origins and publishable key.";
const LIMIT: usize = 512 * 1024;

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Deployment {
    pub api_origin: String,
    pub auth_origin: String,
    pub public_key: String,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Project {
    pub deployment: Deployment,
    pub client_id: Uuid,
}

/// The organization roles the deployment treats as administrators. This is the desktop's copy
/// of the database's `is_org_admin()` role list, which admits `admin`, `tenant_admin` and
/// `staff` (migration 20261020030000; owner decision 2026-10-20 "Staff should be treated like
/// an admin"). The Edge Functions' `verifyOrgAdmin` and the frontend's `ADMIN_ROLES` hold the
/// same list, and `tests/adminRolesParity.test.js` reads all four sources and holds them equal.
/// Every other role, and a membership in any other organization, is refused.
pub(super) const ADMIN_ROLES: [&str; 3] = ["admin", "staff", "tenant_admin"];

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Membership {
    pub organization_id: Uuid,
    pub name: String,
    pub role: String,
}
impl Membership {
    /// True when this membership authorizes organization administration of `organization`.
    pub fn administers(&self, organization: Uuid) -> bool {
        self.organization_id == organization && ADMIN_ROLES.contains(&self.role.as_str())
    }
}

#[derive(Clone)]
pub(super) struct Grant {
    pub access: Zeroizing<String>,
    pub refresh: Zeroizing<String>,
    pub user: Uuid,
    pub expires: u64,
}

pub(super) fn seconds() -> Result<u64, String> {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .map_err(|_| "CONNECTION_CLOCK: Check the Windows clock.".into())
}

fn origin(input: &str, local: bool) -> Result<String, String> {
    let url = Url::parse(input).map_err(|_| INVALID)?;
    let loopback = local && matches!(url.host_str(), Some("127.0.0.1" | "[::1]"));
    let authority = input
        .split_once("://")
        .map(|(_, s)| s.trim_end_matches('/'))
        .ok_or(INVALID)?;
    if (url.scheme() != "https" && !(loopback && url.scheme() == "http"))
        || url.host().is_none()
        || authority.is_empty()
        || authority
            .chars()
            .any(|c| c.is_whitespace() || "/?#@\\".contains(c))
        || url.path() != "/"
        || url.query().is_some()
        || url.fragment().is_some()
        || input.ends_with("//")
    {
        return Err(INVALID.into());
    }
    Ok(url.origin().ascii_serialization())
}

fn public_key(key: &str) -> bool {
    if key.len() > 4096 {
        return false;
    }
    if let Some(suffix) = key.strip_prefix("sb_publishable_") {
        return !suffix.is_empty()
            && suffix
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'_' || c == b'-');
    }
    let mut parts = key.split('.');
    let valid_part = |s: &str| {
        !s.is_empty()
            && s.bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'_' || c == b'-')
    };
    let (Some(header), Some(body), Some(signature)) = (parts.next(), parts.next(), parts.next())
    else {
        return false;
    };
    if parts.next().is_some() || ![header, body, signature].into_iter().all(valid_part) {
        return false;
    }
    URL_SAFE_NO_PAD
        .decode(body)
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
        .is_some_and(|value| value["role"] == "anon")
}

impl Deployment {
    pub(super) fn normalized(&self, local: bool) -> Result<Self, String> {
        if !public_key(&self.public_key) {
            return Err(INVALID.into());
        }
        Ok(Self {
            api_origin: origin(&self.api_origin, local)?,
            auth_origin: origin(&self.auth_origin, local)?,
            public_key: self.public_key.clone(),
        })
    }
}

pub(super) struct Provider {
    client: Client,
    loopback: bool,
}

impl Provider {
    fn permit_request(
        &self,
        project: &Project,
        access: &str,
        method: reqwest::Method,
        org: Uuid,
    ) -> reqwest::blocking::RequestBuilder {
        self.client
            .request(
                method,
                format!(
                    "{}/functions/v1/desktop-permit-transfer",
                    project.deployment.api_origin
                ),
            )
            .query(&[("organizationId", org.to_string())])
            .header("apikey", &project.deployment.public_key)
            .bearer_auth(access)
    }

    /// Asks the deployment to verify the organization's current facility
    /// documents so a snapshot can include their digests. The endpoint
    /// verifies at most four documents per call and reports whether any
    /// remain, so the caller repeats this with its own bounds.
    pub(super) fn prepare_permits(
        &self,
        project: &Project,
        access: &str,
        org: Uuid,
    ) -> Result<Prepared, String> {
        let response = self
            .permit_request(project, access, reqwest::Method::POST, org)
            .header(reqwest::header::CONTENT_LENGTH, "0")
            .send()
            .map_err(|_| UNAVAILABLE)?;
        match response.status() {
            StatusCode::UNAUTHORIZED => return Err(SIGN_IN.into()),
            StatusCode::FORBIDDEN => return Err(PERMIT_PERMISSION.into()),
            // The deployment is still reading a document, another
            // administrator is replacing one, or its storage did not answer.
            StatusCode::CONFLICT
            | StatusCode::TOO_MANY_REQUESTS
            | StatusCode::BAD_GATEWAY
            | StatusCode::SERVICE_UNAVAILABLE
            | StatusCode::GATEWAY_TIMEOUT => return Ok(Prepared::Contended),
            StatusCode::NOT_FOUND
            | StatusCode::METHOD_NOT_ALLOWED
            | StatusCode::NOT_IMPLEMENTED => return Err(PERMITS_UNSUPPORTED.into()),
            status if status.is_success() => (),
            _ => return Err(PERMITS_BLOCKED.into()),
        }
        let receipt = read_json(response)?;
        let count = receipt["verified"]
            .as_u64()
            .filter(|n| *n <= 4)
            .ok_or(PERMITS_BLOCKED)?;
        let complete = receipt["complete"].as_bool().ok_or(PERMITS_BLOCKED)?;
        if receipt["organizationId"] != org.to_string() {
            return Err(PERMITS_BLOCKED.into());
        }
        Ok(Prepared::Verified {
            count: count as usize,
            complete,
        })
    }

    pub(super) fn read_permit(
        &self,
        project: &Project,
        access: &str,
        org: Uuid,
        snapshot: Uuid,
        file: &crate::local_permits::Attachment,
    ) -> Result<Vec<u8>, String> {
        file.validate()?;
        let response = self
            .permit_request(project, access, reqwest::Method::GET, org)
            .query(&[("sha256", &file.sha256)])
            .query(&[("snapshotId", snapshot)])
            .send()
            .map_err(|_| UNAVAILABLE)?;
        let response = permit_response(response)?;
        let header = |name: &str| response.headers().get(name).and_then(|v| v.to_str().ok());
        if header("content-type") != Some(file.mime.as_str())
            || header("content-length").and_then(|v| v.parse::<usize>().ok())
                != Some(file.byte_length)
            || header("x-content-sha256") != Some(file.sha256.as_str())
        {
            return Err(PERMIT_BYTES.into());
        }
        let mut bytes = Vec::with_capacity(file.byte_length);
        response
            .take(file.byte_length as u64 + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| UNAVAILABLE)?;
        file.verify(&bytes).map_err(|_| PERMIT_BYTES)?;
        Ok(bytes)
    }

    pub(super) fn stage_permit(
        &self,
        project: &Project,
        access: &str,
        org: Uuid,
        operation: Uuid,
        file: &crate::local_permits::Attachment,
        bytes: Vec<u8>,
    ) -> Result<(), String> {
        file.verify(&bytes)?;
        let response = self
            .permit_request(project, access, reqwest::Method::PUT, org)
            .query(&[("sha256", &file.sha256)])
            .query(&[("operationId", operation)])
            .header("Content-Type", &file.mime)
            .body(bytes)
            .send()
            .map_err(|_| UNAVAILABLE)?;
        let receipt = read_json(permit_response(response)?)?;
        if receipt["organizationId"] != org.to_string()
            || receipt["operationId"] != operation.to_string()
            || receipt["sha256"] != file.sha256
            || receipt["mime"] != file.mime
            || receipt["size"].as_u64() != Some(file.byte_length as u64)
        {
            return Err(PERMIT_BYTES.into());
        }
        Ok(())
    }

    /// Asks the deployment to remove the facility documents nothing points at
    /// any more: an upload whose review ended without attaching it, and a
    /// document a permit released. The deployment keeps its own record until
    /// each object is gone, so a call that fails loses nothing.
    pub(super) fn reclaim_permits(
        &self,
        project: &Project,
        access: &str,
        org: Uuid,
    ) -> Result<(), String> {
        let response = self
            .permit_request(project, access, reqwest::Method::DELETE, org)
            .send()
            .map_err(|_| UNAVAILABLE)?;
        permit_response(response).map(|_| ())
    }
    pub fn new() -> Result<Self, String> {
        Self::with_transport(false)
    }
    #[cfg(test)]
    pub fn for_test() -> Result<Self, String> {
        Self::with_transport(true)
    }
    fn with_transport(loopback: bool) -> Result<Self, String> {
        let client = Client::builder()
            .redirect(Policy::none())
            .connect_timeout(Duration::from_secs(5))
            .timeout(Duration::from_secs(15))
            .https_only(!loopback)
            .build()
            .map_err(|_| UNAVAILABLE)?;
        Ok(Self { client, loopback })
    }

    pub fn discover(&self, input: &Deployment) -> Result<Project, String> {
        let deployment = input.normalized(self.loopback)?;
        let document = self.descriptor(&deployment.auth_origin)?;
        self.check_project(validate_descriptor(deployment, document, self.loopback)?)
    }

    fn descriptor(&self, site: &str) -> Result<Value, String> {
        let url = format!("{site}/.well-known/squadlogic-desktop.json");
        let message = format!("CONNECTION_SETUP: Ask the site administrator to publish the desktop descriptor at {url} as application/json, then try sign-in again.");
        let response = self.client.get(&url).send().map_err(|_| UNAVAILABLE)?;
        let json = response
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.split(';').next())
            .is_some_and(|media| media.trim().eq_ignore_ascii_case("application/json"));
        if !response.status().is_success() || !json {
            return Err(message);
        }
        read_json(response).map_err(|reason| {
            if reason == UNAVAILABLE {
                reason
            } else {
                message
            }
        })
    }

    pub fn official(&self) -> Result<Project, String> {
        let doc = self.descriptor(OFFICIAL_SITE)?;
        let deployment=Deployment{api_origin:OFFICIAL_API.into(),auth_origin:OFFICIAL_SITE.into(),public_key:doc["publicKey"].as_str().ok_or("CONNECTION_SETUP: The official website has not published its desktop connection key.")?.to_owned()}.normalized(false)?;
        self.check_project(validate_descriptor(deployment, doc, false)?)
    }

    fn check_project(&self, project: Project) -> Result<Project, String> {
        let deployment = &project.deployment;
        let capabilities = read_public(
            self.client
                .post(format!(
                    "{}/rest/v1/rpc/desktop_sync_capabilities",
                    deployment.api_origin
                ))
                .header("apikey", &deployment.public_key)
                .json(&serde_json::json!({}))
                .send(),
            "CONNECTION_SETUP: Apply the desktop sync migrations and check the project key.",
        )?;
        if capabilities["product"] != "SquadLogic"
            || capabilities["protocolVersion"] != 1
            || capabilities["snapshotSchemaVersion"] != 1
            || capabilities["archiveSchemaVersion"].as_u64()
                != Some(u64::from(crate::local_archives::ARCHIVE_SCHEMA_VERSION))
            || !capabilities["capabilities"].as_array().is_some_and(|list| {
                ["organization_snapshot", "reviewed_apply", "version_restore"]
                    .iter()
                    .all(|feature| list.iter().any(|v| v.as_str() == Some(*feature)))
            })
        {
            return Err("CONNECTION_SETUP: The deployment needs compatible snapshot, reviewed apply and version restore support.".into());
        }
        let issuer = format!("{}/auth/v1", project.deployment.api_origin);
        let metadata=read_public(self.client.get(format!("{issuer}/.well-known/openid-configuration")).header("apikey",&project.deployment.public_key).send(),
            "CONNECTION_SETUP: Enable the project's OAuth server and register the desktop public client.")?;
        if metadata["issuer"] != issuer
            || metadata["authorization_endpoint"] != format!("{issuer}/oauth/authorize")
            || metadata["token_endpoint"] != format!("{issuer}/oauth/token")
            || !metadata["code_challenge_methods_supported"]
                .as_array()
                .is_some_and(|v| v.iter().any(|s| s == "S256"))
        {
            return Err("CONNECTION_SETUP: The project's OAuth issuer, endpoints or S256 configuration do not match the selected deployment.".into());
        }
        Ok(project)
    }

    pub fn exchange(&self, project: &Project, code: &str, verifier: &str) -> Result<Grant, String> {
        self.token(
            project,
            &[
                ("grant_type", "authorization_code"),
                ("client_id", &project.client_id.to_string()),
                ("code", code),
                ("redirect_uri", CALLBACK),
                ("code_verifier", verifier),
            ],
        )
    }

    pub fn refresh(&self, project: &Project, refresh: &str) -> Result<Grant, String> {
        self.token(
            project,
            &[
                ("grant_type", "refresh_token"),
                ("client_id", &project.client_id.to_string()),
                ("refresh_token", refresh),
            ],
        )
    }

    fn token(&self, project: &Project, form: &[(&str, &str)]) -> Result<Grant, String> {
        let reply = self
            .client
            .post(format!(
                "{}/auth/v1/oauth/token",
                project.deployment.api_origin
            ))
            .form(form)
            .send()
            .map_err(|_| UNAVAILABLE)?;
        let status = reply.status();
        if !status.is_success() {
            if matches!(
                status,
                StatusCode::BAD_REQUEST | StatusCode::UNAUTHORIZED | StatusCode::FORBIDDEN
            ) {
                let error = read_json(reply)?;
                if matches!(
                    error["error"].as_str(),
                    Some(
                        "invalid_grant"
                            | "invalid_client"
                            | "unauthorized_client"
                            | "access_denied"
                    )
                ) {
                    return Err(SIGN_IN.into());
                }
            }
            return Err("CONNECTION_SERVICE: The sign-in service could not issue a desktop session. If this continues, ask the site administrator to check the OAuth server logs.".into());
        }
        let value = read_json(reply)?;
        let secret = |key: &str| {
            value[key]
                .as_str()
                .filter(|v| !v.is_empty() && v.len() <= 16384)
                .map(|v| Zeroizing::new(v.to_owned()))
                .ok_or(SIGN_IN)
        };
        let access = secret("access_token")?;
        let refresh = secret("refresh_token")?;
        let duration = value["expires_in"]
            .as_u64()
            .filter(|n| *n > 0 && *n <= 604800)
            .ok_or(SIGN_IN)?;
        let claims = access
            .split('.')
            .nth(1)
            .and_then(|s| URL_SAFE_NO_PAD.decode(s).ok())
            .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
            .ok_or(SIGN_IN)?;
        let user = valid_id(&claims["sub"]).ok_or(SIGN_IN)?;
        if claims["iss"] != format!("{}/auth/v1", project.deployment.api_origin)
            || claims["client_id"] != project.client_id.to_string()
            || claims["role"] != "authenticated"
        {
            return Err(SIGN_IN.into());
        }
        Ok(Grant {
            access,
            refresh,
            user,
            expires: seconds()?.checked_add(duration).ok_or(SIGN_IN)?,
        })
    }

    pub fn memberships(&self, project: &Project, grant: &Grant) -> Result<Vec<Membership>, String> {
        let user = self.member_read(project, &grant.access, "/auth/v1/user")?;
        if valid_id(&user["id"]) != Some(grant.user) {
            return Err(SIGN_IN.into());
        }
        let mut items = Vec::new();
        let mut after = String::new();
        loop {
            let value=self.member_read(project,&grant.access,&format!("/rest/v1/organization_members?select=organization_id,role,organizations(id,name)&profile_id=eq.{}&order=organization_id&limit=150{after}",grant.user))?;
            let rows = value.as_array().ok_or(UNAVAILABLE)?;
            if rows.is_empty() {
                break;
            }
            for row in rows {
                let id = valid_id(&row["organization_id"]).ok_or(UNAVAILABLE)?;
                if items
                    .last()
                    .is_some_and(|m: &Membership| m.organization_id >= id)
                {
                    return Err(UNAVAILABLE.into());
                }
                if valid_id(&row["organizations"]["id"]) != Some(id) {
                    return Err(UNAVAILABLE.into());
                }
                let name = row["organizations"]["name"]
                    .as_str()
                    .filter(|s| !s.trim().is_empty())
                    .ok_or(UNAVAILABLE)?;
                let role = row["role"]
                    .as_str()
                    .filter(|s| !s.trim().is_empty())
                    .ok_or(UNAVAILABLE)?;
                items.push(Membership {
                    organization_id: id,
                    name: name.into(),
                    role: role.into(),
                });
            }
            after = format!(
                "&organization_id=gt.{}",
                items.last().ok_or(UNAVAILABLE)?.organization_id
            );
        }
        Ok(items)
    }

    fn member_read(&self, project: &Project, access: &str, path: &str) -> Result<Value, String> {
        let response = self
            .client
            .get(format!("{}{path}", project.deployment.api_origin))
            .header("apikey", &project.deployment.public_key)
            .bearer_auth(access)
            .send()
            .map_err(|_| UNAVAILABLE)?;
        if response.status() == StatusCode::UNAUTHORIZED {
            return Err(SIGN_IN.into());
        }
        if !response.status().is_success() {
            return Err(UNAVAILABLE.into());
        }
        read_json(response)
    }

    pub fn sign_out(&self, project: &Project, access: &str) -> Result<(), String> {
        let response = self
            .client
            .post(format!(
                "{}/auth/v1/logout?scope=local",
                project.deployment.api_origin
            ))
            .header("apikey", &project.deployment.public_key)
            .bearer_auth(access)
            .send()
            .map_err(|_| UNAVAILABLE)?;
        if response.status().is_success() {
            Ok(())
        } else {
            Err("CONNECTION_REVOKE: The deployment did not confirm session revocation.".into())
        }
    }

    pub(super) fn sync_call(
        &self,
        project: &Project,
        access: &str,
        operation: super::sync::Rpc,
        body: Value,
    ) -> Result<Value, String> {
        let payload =
            Zeroizing::new(serde_json::to_vec(&body).map_err(|_| {
                "SYNC_INPUT: SquadLogic could not serialize this league operation."
            })?);
        if payload.len() > 4 * 1024 * 1024 {
            return Err("SYNC_SIZE: This reviewed change exceeds the 4 MiB request limit. Split the changes or transfer an encrypted league file.".into());
        }
        let response = self
            .client
            .post(format!(
                "{}/rest/v1/rpc/{}",
                project.deployment.api_origin,
                operation.name()
            ))
            .header("apikey", &project.deployment.public_key)
            .header("Content-Type", "application/json")
            .bearer_auth(access)
            .body(payload.to_vec())
            .send()
            .map_err(|_| UNAVAILABLE)?;
        match response.status(){
            StatusCode::UNAUTHORIZED=>return Err(SIGN_IN.into()),
            StatusCode::FORBIDDEN=>return Err("SYNC_PERMISSION: An administrator membership in the selected organization is required.".into()),
            status if !status.is_success()=>{
                let detail=read_json(response)?;
                return Err(match detail["code"].as_str(){
                    Some("40001")=>"SYNC_STALE: The league changed. Read the latest version and review again.",
                    Some("42501")=>"SYNC_PERMISSION: The selected organization requires an administrator membership.",
                    Some("PGRST202")=>"SYNC_SETUP: Install the compatible desktop sync migrations on this deployment.",
                    Some("P0002")=>"SYNC_REVIEW: The selected operation is unavailable in this account and organization. Open its current review.",
                    Some("SLP01")=>PERMITS_PENDING,
                    Some("0A000") if detail["message"].as_str().is_some_and(|s|s.contains("season settings"))=>"SYNC_SCHEMA: This deployment cannot transfer the season settings. Check the season start and end dates in Settings, then retry with a compatible deployment.",
                    Some("0A000")=>"SYNC_SCHEMA: This deployment cannot transfer one or more reviewed record types. Update the deployment or transfer an encrypted league file.",
                    _=>"SYNC_UNCONFIRMED: The deployment did not confirm this operation. Check its saved status before trying again.",
                }.into())
            },
            _=>(),
        }
        read_limited(
            response,
            8 * 1024 * 1024,
            "SYNC_SIZE: The deployment returned a page larger than 8 MiB. No changes were applied.",
        )
    }
}

const PERMIT_BYTES:&str="SYNC_ATTACHMENT: The deployment did not verify the complete facility attachment for this operation. The league transfer has not been confirmed.";
const PERMIT_PERMISSION: &str =
    "SYNC_PERMISSION: Administrator access is required for these facility documents.";
/// The deployment refused the snapshot until it has verified this
/// organization's current facility documents. Recognized by the caller, which
/// prepares them and starts the same snapshot again.
pub(super) const PERMITS_PENDING:&str="SYNC_ATTACHMENTS_PENDING: The deployment is still preparing this organization's current facility documents.";
pub(super) const PERMITS_BLOCKED:&str="SYNC_ATTACHMENTS: The deployment could not prepare this organization's current facility documents. Another administrator may be replacing one, or a saved attachment is missing. Open Fields and availability, check each facility document, then start the download again.";
const PERMITS_UNSUPPORTED:&str="SYNC_SETUP: This deployment cannot prepare its facility documents for desktop download. Update its desktop sync migrations and Edge Functions, or transfer an encrypted league file.";

/// One reply from the facility-document preparation endpoint. It carries no
/// document identity or session, so a test may print it.
#[derive(Debug)]
pub(super) enum Prepared {
    /// The deployment verified `count` documents (at most four) and said
    /// whether every current document is now verified.
    Verified { count: usize, complete: bool },
    /// The deployment is busy or a document changed under it. Retryable
    /// within the caller's bounds.
    Contended,
}

fn permit_response(response: Response) -> Result<Response, String> {
    match response.status() {
        StatusCode::UNAUTHORIZED => Err(SIGN_IN.into()),
        StatusCode::FORBIDDEN => Err(PERMIT_PERMISSION.into()),
        s if s.is_success() => Ok(response),
        _ => Err(PERMIT_BYTES.into()),
    }
}
fn read_public(result: reqwest::Result<Response>, message: &str) -> Result<Value, String> {
    let response = result.map_err(|_| UNAVAILABLE)?;
    if !response.status().is_success() {
        return Err(message.into());
    }
    read_json(response)
}

fn read_json(response: Response) -> Result<Value, String> {
    read_limited(
        response,
        LIMIT,
        "CONNECTION_RESPONSE: The deployment returned too much data for its connection metadata.",
    )
}

fn read_limited(response: Response, limit: usize, message: &str) -> Result<Value, String> {
    let mut payload = Zeroizing::new(Vec::new());
    response
        .take((limit + 1) as u64)
        .read_to_end(&mut payload)
        .map_err(|_| UNAVAILABLE)?;
    if payload.len() > limit {
        return Err(message.into());
    }
    serde_json::from_slice(&payload).map_err(|_| {
        "CONNECTION_RESPONSE: The deployment returned invalid connection metadata.".into()
    })
}

fn valid_id(value: &Value) -> Option<Uuid> {
    Uuid::parse_str(value.as_str()?).ok()
}

pub(super) fn validate_descriptor(
    deployment: Deployment,
    value: Value,
    local: bool,
) -> Result<Project, String> {
    let object = value.as_object().filter(|o| {
        o.keys().all(|key| {
            matches!(
                key.as_str(),
                "product" | "clientId" | "apiOrigin" | "publicKey"
            )
        })
    });
    if object.is_none()
        || value["product"] != "SquadLogic"
        || origin(value["apiOrigin"].as_str().unwrap_or(""), local)? != deployment.api_origin
    {
        return Err(
            "CONNECTION_SETUP: The consent website must identify this exact SquadLogic API origin."
                .into(),
        );
    }
    let client_id = valid_id(&value["clientId"])
        .ok_or("CONNECTION_SETUP: Configure this deployment's public OAuth client ID.")?;
    if object.is_some_and(|o| o.contains_key("publicKey"))
        && value["publicKey"] != deployment.public_key
    {
        return Err(
            "CONNECTION_SETUP: The website's publishable key must match the selected project."
                .into(),
        );
    }
    Ok(Project {
        deployment,
        client_id,
    })
}
