//! `GET /me` (SPEC §5.2): the calling User, or Service Account (a Station Worker with its `station_id`).

use crate::{
    domain::{
        policy::{self, Action},
        principal::Actor,
        time as wire_time,
    },
    http::{AppState, auth::Authed, extract::Json, problem::ApiError},
    store::accounts::{self, ServiceAccountRow, UserRow},
};
use axum::extract::State;
use serde::Serialize;
use utoipa::ToSchema;
use utoipa_axum::{router::OpenApiRouter, routes};

pub fn router() -> OpenApiRouter<AppState> {
    OpenApiRouter::new().routes(routes!(get_me))
}

#[derive(Debug, Serialize, ToSchema)]
pub struct ExternalIdentityOut {
    pub issuer: String,
    pub subject: String,
    pub last_login_at: String,
}

#[derive(Debug, Serialize, ToSchema)]
pub struct UserOut {
    pub id: String,
    /// Always `user`.
    pub kind: &'static str,
    pub name: String,
    pub email: Option<String>,
    /// `viewer`, `member`, `admin` or `owner`.
    pub role: String,
    /// `active` or `deactivated`.
    pub status: String,
    pub has_password: bool,
    pub external_identities: Vec<ExternalIdentityOut>,
    pub created_by_id: Option<String>,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Debug, Serialize, ToSchema)]
pub struct ServiceAccountOut {
    pub id: String,
    /// Always `service_account`.
    pub kind: &'static str,
    pub name: String,
    /// Set for a Station Worker.
    pub station_id: Option<String>,
    /// `admin`, `member` or `viewer`; null for a Station Worker.
    pub role: Option<String>,
    /// `active` or `deactivated`.
    pub status: String,
    pub created_by_id: String,
    pub created_at: String,
    pub updated_at: String,
}

/// The calling User or Service Account.
#[derive(Debug, Serialize, ToSchema)]
#[serde(untagged)]
pub enum MeOut {
    User(UserOut),
    ServiceAccount(ServiceAccountOut),
}

impl UserOut {
    pub fn new(row: UserRow, identities: Vec<accounts::ExternalIdentityRow>) -> Self {
        UserOut {
            id: row.id.to_string(),
            kind: "user",
            name: row.name,
            email: row.email,
            role: row.role,
            status: row.status,
            has_password: row.has_password,
            external_identities: identities
                .into_iter()
                .map(|i| ExternalIdentityOut {
                    issuer: i.issuer,
                    subject: i.subject,
                    last_login_at: wire_time::format(i.last_login_at),
                })
                .collect(),
            created_by_id: row.created_by_id.map(|id| id.to_string()),
            created_at: wire_time::format(row.created_at),
            updated_at: wire_time::format(row.updated_at),
        }
    }
}

impl From<ServiceAccountRow> for ServiceAccountOut {
    fn from(row: ServiceAccountRow) -> Self {
        ServiceAccountOut {
            id: row.id.to_string(),
            kind: "service_account",
            name: row.name,
            station_id: row.station_id.map(|id| id.to_string()),
            role: row.role,
            status: row.status,
            created_by_id: row.created_by_id.to_string(),
            created_at: wire_time::format(row.created_at),
            updated_at: wire_time::format(row.updated_at),
        }
    }
}

/// The calling User or Service Account. A Station Worker is its Service Account, with `station_id`.
#[utoipa::path(
    get,
    path = "/me",
    tag = "accounts",
    operation_id = "getMe",
    security(("bearer" = [])),
    responses(
        (status = 200, description = "The calling User or Service Account", body = MeOut),
        (status = 401, description = "No valid API Token", content_type = "application/problem+json", body = serde_json::Value),
    )
)]
pub async fn get_me(
    State(state): State<AppState>,
    Authed(principal): Authed,
) -> Result<Json<MeOut>, ApiError> {
    if !policy::authorize(&principal, &Action::ReadMe).is_allowed() {
        return Err(ApiError::forbidden(
            "The credential does not allow reading itself.",
        ));
    }
    let mut conn = state.pool.acquire().await?;
    let out = match &principal.actor {
        Actor::User { id, .. } => {
            let row = accounts::get_user(&mut conn, *id).await?;
            let identities = accounts::external_identities(&mut conn, *id).await?;
            row.map(|r| MeOut::User(UserOut::new(r, identities)))
        }
        Actor::ServiceAccount { id, .. }
        | Actor::StationWorker {
            service_account_id: id,
            ..
        } => accounts::get_service_account(&mut conn, *id)
            .await?
            .map(|r| MeOut::ServiceAccount(r.into())),
        Actor::System => None,
    };
    // the holder was loaded a moment ago by authentication; gone since is a 401
    out.map(Json).ok_or_else(ApiError::unauthorized)
}
