//! API Token use cases (SPEC §3.2, §5.2): create with scope ceilings, revoke. The REST routes (S2) and the account
//! page (S3) call these; each takes the caller's transaction.

use super::{grants as app_grants, tx::Locks};
use crate::{
    crypto::{self, Keys},
    domain::{
        error::{FieldCode, FieldError},
        grant::Purpose,
        ids::{Uuid, new_id},
        policy::{self, Action},
        principal::{Actor, ActorRef, Principal, Role, Scope},
        text,
    },
    http::problem::ApiError,
    store::{
        accounts, floors, grants,
        tokens::{self, Holder, NewTokenRow, TokenRow},
    },
};
use sqlx::PgConnection;
use time::{Duration, OffsetDateTime};

/// How long a Station Worker token got on request lives (ADR-0024): the server asks again before it runs out.
pub const WORKER_TOKEN_TTL: Duration = Duration::hours(24);

/// A token to create, as the request states it.
#[derive(Debug, Clone)]
pub struct NewToken {
    pub name: String,
    pub scopes: Vec<Scope>,
    pub expires_at: Option<OffsetDateTime>,
}

/// A created token; `secret` is the whole token and exists only here.
pub struct CreatedToken {
    pub row: TokenRow,
    pub secret: String,
}

impl std::fmt::Debug for CreatedToken {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CreatedToken")
            .field("row", &self.row)
            .finish_non_exhaustive()
    }
}

fn forbidden(what: &str) -> ApiError {
    ApiError::forbidden(format!("The credential does not allow {what}."))
}

fn validate(input: &NewToken, now: OffsetDateTime) -> Result<(), ApiError> {
    let mut errors = Vec::new();
    if let Err(e) = text::required("/name", "name", &input.name, text::NAME_MAX) {
        errors.push(e);
    }
    if input.scopes.is_empty() {
        errors.push(FieldError::required("/scopes", "scopes"));
    }
    if input.expires_at.is_some_and(|t| t <= now) {
        errors.push(FieldError::out_of_range(
            "/expires_at",
            "expires_at must be in the future",
        ));
    }
    if errors.is_empty() {
        Ok(())
    } else {
        Err(ApiError::invalid_field(errors))
    }
}

/// The scopes must stay within the holder's ceiling (with the purposes of its Floor grants, ADR-0024) and the
/// creating token's own scopes (§8.4, SPEC §3.2 note).
fn check_ceiling(
    holder: &Actor,
    purposes: &[Purpose],
    creator: &Principal,
    scopes: &[Scope],
) -> Result<(), ApiError> {
    let over = policy::scopes_over_ceiling_with_grants(
        holder,
        purposes,
        Some(&creator.credential),
        scopes,
    );
    if over.is_empty() {
        return Ok(());
    }
    let errors = scopes
        .iter()
        .enumerate()
        .filter(|(_, s)| over.contains(s))
        .map(|(i, s)| {
            FieldError::new(
                format!("/scopes/{i}"),
                FieldCode::ScopeExceedsHolder,
                format!(
                    "scope {} exceeds what the holder or the creating credential may do",
                    s.as_str()
                ),
            )
        })
        .collect();
    Err(ApiError::invalid_field(errors))
}

async fn insert(
    conn: &mut PgConnection,
    keys: &Keys,
    created_by: ActorRef,
    holder: Holder,
    input: &NewToken,
    now: OffsetDateTime,
) -> Result<CreatedToken, ApiError> {
    let generated = crypto::generate_token();
    let id = new_id();
    tokens::insert(
        conn,
        &NewTokenRow {
            id,
            holder,
            name: &input.name,
            scopes: &input.scopes,
            prefix: &generated.prefix,
            secret_hash: &keys.hash_token(&generated.secret),
            expires_at: input.expires_at,
            created_by,
            now,
        },
    )
    .await?;
    let row = tokens::get(conn, id)
        .await?
        .ok_or_else(ApiError::internal)?;
    Ok(CreatedToken {
        row,
        secret: generated.secret,
    })
}

/// `CreateOwnToken`: a personal token of the calling User.
pub async fn create_own(
    conn: &mut PgConnection,
    keys: &Keys,
    principal: &Principal,
    input: &NewToken,
    now: OffsetDateTime,
) -> Result<CreatedToken, ApiError> {
    if !policy::authorize(principal, &Action::CreateOwnToken).is_allowed() {
        return Err(forbidden("creating a personal token"));
    }
    let Actor::User { id, .. } = principal.actor else {
        return Err(forbidden("creating a personal token"));
    };
    validate(input, now)?;
    check_ceiling(&principal.actor, &[], principal, &input.scopes)?;
    let by = principal.actor_ref().ok_or_else(ApiError::internal)?;
    insert(conn, keys, by, Holder::User(id), input, now).await
}

/// `CreateServiceAccountToken`: a token of Service Account `service_account_id`, within that account's rights.
pub async fn create_for_service_account(
    conn: &mut PgConnection,
    keys: &Keys,
    principal: &Principal,
    service_account_id: Uuid,
    input: &NewToken,
    now: OffsetDateTime,
) -> Result<CreatedToken, ApiError> {
    if !policy::authorize(principal, &Action::CreateServiceAccountToken).is_allowed() {
        return Err(forbidden("creating Service Account tokens"));
    }
    let sa = accounts::get_service_account(conn, service_account_id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    if sa.status != "active" {
        return Err(ApiError::conflict("The Service Account is deactivated."));
    }
    validate(input, now)?;
    let holder = match (sa.station_id, sa.role.as_deref().and_then(Role::parse)) {
        (Some(station_id), _) => Actor::StationWorker {
            service_account_id,
            station_id,
            // only the Actor kind matters for the ceiling
            floor_revision_id: Uuid::nil(),
        },
        (None, Some(role)) => Actor::ServiceAccount {
            id: service_account_id,
            role,
        },
        (None, None) => return Err(ApiError::internal()),
    };
    let purposes = grants::purposes_of(conn, service_account_id).await?;
    check_ceiling(&holder, &purposes, principal, &input.scopes)?;
    let by = principal.actor_ref().ok_or_else(ApiError::internal)?;
    insert(
        conn,
        keys,
        by,
        Holder::ServiceAccount(service_account_id),
        input,
        now,
    )
    .await
}

/// A token of the Owner with every scope of its role, made by the engine's own `owner-token` command (ADR-0025),
/// not by a request: there is no caller whose rights or scopes could bound it, and the Owner is named as its maker.
pub async fn create_for_owner(
    conn: &mut PgConnection,
    keys: &Keys,
    owner_id: Uuid,
    name: &str,
    now: OffsetDateTime,
) -> Result<CreatedToken, ApiError> {
    let input = NewToken {
        name: name.to_owned(),
        scopes: policy::scope_ceiling(&Actor::User {
            id: owner_id,
            role: Role::Owner,
        }),
        expires_at: None,
    };
    validate(&input, now)?;
    let holder = Holder::User(owner_id);
    insert(conn, keys, ActorRef::User(owner_id), holder, &input, now).await
}

/// `RevokeOwnToken` (`DELETE /me/api_tokens/{id}`): another holder's token is `404`; revoking twice is a no-op.
pub async fn revoke_own(
    conn: &mut PgConnection,
    principal: &Principal,
    token_id: Uuid,
    now: OffsetDateTime,
) -> Result<(), ApiError> {
    if !policy::authorize(principal, &Action::RevokeOwnToken).is_allowed() {
        return Err(forbidden("revoking personal tokens"));
    }
    let (Actor::User { id, .. }, Some(by)) = (&principal.actor, principal.actor_ref()) else {
        return Err(ApiError::not_found());
    };
    let row = tokens::get(conn, token_id).await?;
    match row.and_then(|r| r.holder()) {
        Some(Holder::User(holder)) if holder == *id => {
            tokens::revoke(conn, token_id, by, now).await?;
            Ok(())
        }
        _ => Err(ApiError::not_found()),
    }
}

/// `DELETE /api_tokens/{id}`: `RevokeAnyToken` (admin+), or the holder User for its own token. A token the
/// caller may not see is `404`.
pub async fn revoke(
    conn: &mut PgConnection,
    principal: &Principal,
    token_id: Uuid,
    now: OffsetDateTime,
) -> Result<(), ApiError> {
    let by = principal.actor_ref().ok_or_else(ApiError::internal)?;
    let row = tokens::get(conn, token_id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    let own = matches!(
        (&principal.actor, row.holder()),
        (Actor::User { id, .. }, Some(Holder::User(h))) if *id == h
    );
    if own {
        return revoke_own(conn, principal, token_id, now).await;
    }
    // others' tokens are readable by admin+ only
    let admin = policy::is_admin(&principal.actor);
    if !admin {
        return Err(ApiError::not_found());
    }
    if !policy::authorize(principal, &Action::RevokeAnyToken).is_allowed() {
        return Err(forbidden("revoking tokens"));
    }
    tokens::revoke(conn, token_id, by, now).await?;
    Ok(())
}

/// A Station Worker token got on request, with the Worker and the Station it is for.
#[derive(Debug)]
pub struct WorkerToken {
    pub token: CreatedToken,
    pub station_id: Uuid,
    pub floor_revision_id: Uuid,
}

/// `CreateStationWorkerToken` (ADR-0024): for the Service Account that serves the Station's Floor, a new `read,
/// work` token of the Station Worker it made for the Station, made now if there is none, that expires after
/// `WORKER_TOKEN_TTL`. `404` for an unknown Station; `409` when the Worker it made was deactivated, which an admin
/// undoes, not this.
pub async fn create_station_worker_token(
    conn: &mut PgConnection,
    keys: &Keys,
    principal: &Principal,
    station_id: Uuid,
    now: OffsetDateTime,
) -> Result<WorkerToken, ApiError> {
    let station = floors::get_station(conn, station_id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    let floor = floors::floor_of_revision(conn, station.floor_revision_id)
        .await?
        .ok_or_else(ApiError::internal)?;
    let serves_floor = app_grants::holds(conn, principal, floor, Purpose::Serves).await?;
    if !policy::authorize(
        principal,
        &Action::CreateStationWorkerToken { serves_floor },
    )
    .is_allowed()
    {
        return Err(forbidden("getting Station Worker tokens for this Station"));
    }
    let by = principal.actor_ref().ok_or_else(ApiError::internal)?;
    // one Worker per serving account and Station, even when two requests come at once
    if Locks::new().stations(conn, &[station_id]).await? == 0 {
        return Err(ApiError::not_found());
    }
    let worker = match accounts::station_worker_made_by(conn, station_id, by).await? {
        Some(w) if w.status == "active" => w.id,
        Some(_) => {
            return Err(ApiError::conflict(
                "The Station Worker this account made for the Station is deactivated.",
            ));
        }
        None => {
            let id = new_id();
            let name = format!("station-worker {station_id} {}", by.id());
            accounts::insert_service_account(conn, id, &name, Some(station_id), None, by, now)
                .await
                .map_err(|e| {
                    if accounts::is_unique_violation(&e) {
                        ApiError::conflict(format!("A Service Account named {name:?} exists."))
                    } else {
                        e.into()
                    }
                })?;
            id
        }
    };
    let input = NewToken {
        name: format!("station worker token for {}", station.name),
        scopes: vec![Scope::Read, Scope::Work],
        expires_at: Some(now + WORKER_TOKEN_TTL),
    };
    // the scopes are Matara's own choice, the ceiling of a Station Worker: no ceiling check against the caller's
    let token = insert(conn, keys, by, Holder::ServiceAccount(worker), &input, now).await?;
    Ok(WorkerToken {
        token,
        station_id,
        floor_revision_id: station.floor_revision_id,
    })
}
