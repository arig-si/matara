//! Floor grants (ADR-0024): an admin grants a Service Account with a role one Floor, to run it or to serve it. What
//! a grant allows is decided by the policy with the facts `holds` looks up here, per request, so a grant taken back
//! takes effect at once, also for tokens already made.

use crate::{
    domain::{
        grant::Purpose,
        ids::Uuid,
        policy::{self, Action},
        principal::{Actor, Principal},
    },
    http::problem::ApiError,
    store::{accounts, floors, grants},
};
use sqlx::PgConnection;
use time::OffsetDateTime;

pub use grants::GrantRow;

fn forbidden(what: &str) -> ApiError {
    ApiError::forbidden(format!("The credential does not allow {what}."))
}

/// Whether the principal is a Service Account granted `floor_id` for `purpose`. Users, Station Workers and the
/// System hold no grants.
pub async fn holds(
    conn: &mut PgConnection,
    p: &Principal,
    floor_id: Uuid,
    purpose: Purpose,
) -> Result<bool, ApiError> {
    match p.actor {
        Actor::ServiceAccount { id, .. } => Ok(grants::holds(conn, id, floor_id, purpose).await?),
        _ => Ok(false),
    }
}

/// The account and the Floor of a grant, both of which must exist (`404`).
async fn both_exist(
    conn: &mut PgConnection,
    service_account_id: Uuid,
    floor_id: Uuid,
) -> Result<accounts::ServiceAccountRow, ApiError> {
    let sa = accounts::get_service_account(conn, service_account_id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    floors::get_floor(conn, floor_id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    Ok(sa)
}

/// The grant of `floor_id` to the account; `404` when there is none (admin+, as reading Service Accounts).
pub async fn get(
    conn: &mut PgConnection,
    p: &Principal,
    service_account_id: Uuid,
    floor_id: Uuid,
) -> Result<GrantRow, ApiError> {
    if !policy::authorize(p, &Action::ReadServiceAccounts).is_allowed() {
        return Err(forbidden("reading Service Accounts"));
    }
    both_exist(conn, service_account_id, floor_id).await?;
    grants::get(conn, service_account_id, floor_id)
        .await?
        .ok_or_else(ApiError::not_found)
}

/// Grant the account `floor_id` for `purpose`, or change the purpose of its grant of that Floor. A Station Worker
/// is bound to its Station and is never granted a Floor; a deactivated account is not granted one (`409`).
pub async fn put(
    conn: &mut PgConnection,
    p: &Principal,
    service_account_id: Uuid,
    floor_id: Uuid,
    purpose: Purpose,
    now: OffsetDateTime,
) -> Result<GrantRow, ApiError> {
    if !policy::authorize(p, &Action::ManageFloorGrants).is_allowed() {
        return Err(forbidden("granting Floors"));
    }
    let by = p.actor_ref().ok_or_else(ApiError::internal)?;
    let sa = both_exist(conn, service_account_id, floor_id).await?;
    if sa.station_id.is_some() {
        return Err(ApiError::conflict(
            "The Service Account is a Station Worker, bound to its Station: grant the Floor to a Service Account with a role.",
        ));
    }
    if sa.status != "active" {
        return Err(ApiError::conflict("The Service Account is deactivated."));
    }
    grants::upsert(conn, service_account_id, floor_id, purpose, by, now).await?;
    grants::get(conn, service_account_id, floor_id)
        .await?
        .ok_or_else(ApiError::internal)
}

/// Take the grant of `floor_id` back; taking back a grant that does not exist changes nothing.
pub async fn delete(
    conn: &mut PgConnection,
    p: &Principal,
    service_account_id: Uuid,
    floor_id: Uuid,
) -> Result<(), ApiError> {
    if !policy::authorize(p, &Action::ManageFloorGrants).is_allowed() {
        return Err(forbidden("taking Floor grants back"));
    }
    both_exist(conn, service_account_id, floor_id).await?;
    grants::delete(conn, service_account_id, floor_id).await?;
    Ok(())
}
