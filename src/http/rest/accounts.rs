//! Users, Service Accounts and API Tokens (SPEC §5.2), except `GET /me` (`me.rs`).

use super::{
    common::{
        Filters, IDEMPOTENCY_KEY_DOC, PageParams, Patch, ReadErrors, WriteErrors, allow,
        no_content, now, path_id, reply, write,
    },
    me::{ServiceAccountOut, UserOut},
};
use crate::{
    app::{
        accounts as app_accounts,
        accounts::{NewServiceAccount, NewUser, UserPatch},
        grants as app_grants,
        tokens::{self, NewToken},
    },
    crypto,
    domain::{
        error::{FieldCode, FieldError},
        grant::Purpose,
        ids::Uuid,
        policy::{Action, Read},
        principal::{Actor, Principal, Scope},
        time as wire_time,
    },
    http::{
        AppState, IdempotentReply,
        auth::Authed,
        extract::{IdempotencyKey, Json, Page},
        problem::ApiError,
    },
    page_schema,
    store::{
        accounts,
        page::Paged,
        tokens::{Holder, TokenRow},
    },
};
use axum::extract::{Path, State};
use serde::{Deserialize, Serialize};
use sqlx::PgConnection;
use time::OffsetDateTime;
use utoipa::{IntoParams, ToSchema};
use utoipa_axum::{router::OpenApiRouter, routes};

pub fn router() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(list_users, create_user))
        .routes(routes!(get_user, update_user))
        .routes(routes!(set_user_password))
        .routes(routes!(list_service_accounts, create_service_account))
        .routes(routes!(get_service_account))
        .routes(routes!(
            list_service_account_tokens,
            create_service_account_token
        ))
        .routes(routes!(list_my_tokens, create_my_token))
        .routes(routes!(revoke_my_token))
        .routes(routes!(revoke_api_token))
        .routes(routes!(create_station_worker_token))
        .routes(routes!(
            get_floor_grant,
            put_floor_grant,
            delete_floor_grant
        ))
}

page_schema!(UserPage, UserOut);
page_schema!(ServiceAccountPage, ServiceAccountOut);
page_schema!(ApiTokenPage, ApiTokenOut);

async fn user_out(conn: &mut PgConnection, row: accounts::UserRow) -> Result<UserOut, ApiError> {
    let identities = accounts::external_identities(conn, row.id).await?;
    Ok(UserOut::new(row, identities))
}

async fn hash(password: Option<String>) -> Result<Option<String>, ApiError> {
    match password {
        None => Ok(None),
        Some(p) => tokio::task::spawn_blocking(move || crypto::hash_password(&p))
            .await
            .map(Some)
            .map_err(|_| ApiError::internal()),
    }
}

// ---------------------------------------------------------------- Users

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
struct UserFilter {
    /// Only Users with this role.
    role: Option<String>,
}

/// Users.
///
/// Ordered by `name`, then `id`.
#[utoipa::path(
    get, path = "/users", tag = "accounts", operation_id = "listUsers",
    security(("bearer" = [])),
    params(PageParams, UserFilter),
    responses((status = 200, description = "A page of Users, ordered by name, then id", body = UserPage), ReadErrors)
)]
pub async fn list_users(
    State(state): State<AppState>,
    Authed(p): Authed,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<UserOut>>, ApiError> {
    allow(&p, &Action::Read(Read::Users), "reading Users")?;
    let role = filters
        .text("role")
        .map(|r| {
            crate::domain::principal::Role::parse(r).ok_or_else(|| {
                ApiError::field(FieldError::invalid_format(
                    "role",
                    "role is not a known role",
                ))
            })
        })
        .transpose()?;
    let mut conn = state.pool.acquire().await?;
    let rows = accounts::list_users(&mut conn, role, &page).await?;
    let ids: Vec<Uuid> = rows.data.iter().map(|r| r.id).collect();
    let mut identities = accounts::external_identities_of(&mut conn, &ids).await?;
    let data = rows
        .data
        .into_iter()
        .map(|row| {
            let (mine, rest): (Vec<_>, Vec<_>) = std::mem::take(&mut identities)
                .into_iter()
                .partition(|(u, _)| *u == row.id);
            identities = rest;
            UserOut::new(row, mine.into_iter().map(|(_, i)| i).collect())
        })
        .collect();
    Ok(Json(Paged {
        data,
        next_cursor: rows.next_cursor,
    }))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateUserBody {
    pub name: String,
    pub email: Option<String>,
    /// `admin`, `member` or `viewer`; `owner` is refused (hand ownership over with a role change).
    pub role: String,
    /// Needs `email`; at least `MATARA_PASSWORD_MIN_LENGTH` and at most 1024 characters.
    pub password: Option<String>,
}

/// Create a User.
#[utoipa::path(
    post, path = "/users", tag = "accounts", operation_id = "createUser",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CreateUserBody,
    responses((status = 201, description = "The User created", body = UserOut), WriteErrors)
)]
pub async fn create_user(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<CreateUserBody>,
) -> Result<IdempotentReply, ApiError> {
    // ADR-0006: the key is claimed first; authorization, validation and hashing run only for a fresh key
    let principal = p.clone();
    let min = state.config.password_min_length;
    let input = NewUser {
        name: body.name.clone(),
        email: body.email.clone(),
        role: body.role.clone(),
        password: body.password.clone(),
    };
    write(&state, &p, key, "POST", "/users", &body, move |conn| {
        let (principal, input) = (principal.clone(), input.clone());
        Box::pin(async move {
            allow(&principal, &Action::CreateUser, "creating Users")?;
            let valid = app_accounts::validate_new_user(input, min)?;
            let phc = hash(valid.password.clone()).await?;
            let row =
                app_accounts::create_user(conn, &principal, &valid, phc.as_deref(), now()).await?;
            reply(201, &user_out(conn, row).await?)
        })
    })
    .await
}

/// A User.
#[utoipa::path(
    get, path = "/users/{id}", tag = "accounts", operation_id = "getUser",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "User id")),
    responses((status = 200, description = "The User", body = UserOut), ReadErrors)
)]
pub async fn get_user(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
) -> Result<Json<UserOut>, ApiError> {
    allow(&p, &Action::Read(Read::Users), "reading Users")?;
    let mut conn = state.pool.acquire().await?;
    let row = accounts::get_user(&mut conn, path_id(&id)?)
        .await?
        .ok_or_else(ApiError::not_found)?;
    Ok(Json(user_out(&mut conn, row).await?))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct UpdateUserBody {
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub name: Patch<String>,
    /// `null` clears the email (refused while the User has a password).
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub email: Patch<String>,
    /// `owner` hands ownership over (Owner only): the previous Owner becomes `admin`.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub role: Patch<String>,
}

/// Change a User's name, email or role. At least one field.
#[utoipa::path(
    patch, path = "/users/{id}", tag = "accounts", operation_id = "updateUser",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "User id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = UpdateUserBody,
    responses((status = 200, description = "The User changed", body = UserOut), WriteErrors)
)]
pub async fn update_user(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<UpdateUserBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let b = body.clone();
    write(
        &state,
        &p,
        key,
        "PATCH",
        &format!("/users/{id}"),
        &body,
        move |conn| {
            let (principal, b) = (principal.clone(), b.clone());
            Box::pin(async move {
                let mut errors = Vec::new();
                let mut take = |r: Result<Option<String>, FieldError>| {
                    r.unwrap_or_else(|e| {
                        errors.push(e);
                        None
                    })
                };
                let patch = UserPatch {
                    name: take(b.name.required("/name", "name")),
                    email: b.email.nullable(),
                    role: take(b.role.required("/role", "role")),
                };
                if !errors.is_empty() {
                    return Err(ApiError::invalid_field(errors));
                }
                let row = app_accounts::update_user(conn, &principal, id, &patch, now()).await?;
                reply(200, &user_out(conn, row).await?)
            })
        },
    )
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct SetPasswordBody {
    pub password: String,
}

/// Set a User's password (needs an email); ends the User's password Sessions.
#[utoipa::path(
    put, path = "/users/{id}/password", tag = "accounts", operation_id = "setUserPassword",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "User id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = SetPasswordBody,
    responses((status = 204, description = "The password is set"), WriteErrors)
)]
pub async fn set_user_password(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<SetPasswordBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let min = state.config.password_min_length;
    let password = body.password.clone();
    write(
        &state,
        &p,
        key,
        "PUT",
        &format!("/users/{id}/password"),
        &body,
        move |conn| {
            let (principal, password) = (principal.clone(), password.clone());
            Box::pin(async move {
                allow(&principal, &Action::SetPassword, "setting passwords")?;
                app_accounts::check_password(&password, min).map_err(ApiError::field)?;
                let phc = hash(Some(password)).await?.unwrap_or_default();
                app_accounts::set_password(conn, &principal, id, &phc, now()).await?;
                Ok(no_content())
            })
        },
    )
    .await
}

// ---------------------------------------------------------------- Service Accounts

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
struct ServiceAccountFilter {
    /// Only Station Workers of this Station.
    station_id: Option<String>,
}

/// Service Accounts.
///
/// Ordered by `name`, then `id`.
#[utoipa::path(
    get, path = "/service_accounts", tag = "accounts", operation_id = "listServiceAccounts",
    security(("bearer" = [])),
    params(PageParams, ServiceAccountFilter),
    responses((status = 200, description = "A page of Service Accounts, ordered by name, then id", body = ServiceAccountPage), ReadErrors)
)]
pub async fn list_service_accounts(
    State(state): State<AppState>,
    Authed(p): Authed,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<ServiceAccountOut>>, ApiError> {
    allow(&p, &Action::ReadServiceAccounts, "reading Service Accounts")?;
    let station = filters.id("station_id")?;
    let mut conn = state.pool.acquire().await?;
    let rows = accounts::list_service_accounts(&mut conn, station, &page).await?;
    Ok(Json(Paged {
        data: rows.data.into_iter().map(Into::into).collect(),
        next_cursor: rows.next_cursor,
    }))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateServiceAccountBody {
    pub name: String,
    /// Makes a Station Worker of this Station. Exactly one of `station_id` and `role`.
    #[schema(value_type = Option<String>, format = "uuid")]
    pub station_id: Option<Uuid>,
    /// `admin`, `member` or `viewer`.
    pub role: Option<String>,
}

/// Create a Service Account.
#[utoipa::path(
    post, path = "/service_accounts", tag = "accounts", operation_id = "createServiceAccount",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CreateServiceAccountBody,
    responses((status = 201, description = "The Service Account created", body = ServiceAccountOut), WriteErrors)
)]
pub async fn create_service_account(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<CreateServiceAccountBody>,
) -> Result<IdempotentReply, ApiError> {
    let input = NewServiceAccount {
        name: body.name.clone(),
        station_id: body.station_id,
        role: body.role.clone(),
    };
    let principal = p.clone();
    write(
        &state,
        &p,
        key,
        "POST",
        "/service_accounts",
        &body,
        move |conn| {
            let (principal, input) = (principal.clone(), input.clone());
            Box::pin(async move {
                let row =
                    app_accounts::create_service_account(conn, &principal, &input, now()).await?;
                reply(201, &ServiceAccountOut::from(row))
            })
        },
    )
    .await
}

/// A Service Account.
#[utoipa::path(
    get, path = "/service_accounts/{id}", tag = "accounts", operation_id = "getServiceAccount",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Service Account id")),
    responses((status = 200, description = "The Service Account", body = ServiceAccountOut), ReadErrors)
)]
pub async fn get_service_account(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
) -> Result<Json<ServiceAccountOut>, ApiError> {
    allow(&p, &Action::ReadServiceAccounts, "reading Service Accounts")?;
    let mut conn = state.pool.acquire().await?;
    let row = accounts::get_service_account(&mut conn, path_id(&id)?)
        .await?
        .ok_or_else(ApiError::not_found)?;
    Ok(Json(row.into()))
}

// ---------------------------------------------------------------- API Tokens

#[derive(Debug, Serialize, ToSchema)]
pub struct HolderOut {
    /// `user` or `service_account`.
    pub kind: &'static str,
    pub id: String,
}

#[derive(Debug, Serialize, ToSchema)]
pub struct ApiTokenOut {
    pub id: String,
    /// Always `api_token`.
    pub kind: &'static str,
    pub holder: HolderOut,
    pub name: String,
    /// The first 16 characters of the token, to recognise it by.
    pub prefix: String,
    /// Sorted.
    pub scopes: Vec<String>,
    pub expires_at: Option<String>,
    pub revoked_at: Option<String>,
    pub last_used_at: Option<String>,
    /// The whole token: present only in the response that creates it, never again.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub secret: Option<String>,
    pub created_at: String,
    pub updated_at: String,
}

impl ApiTokenOut {
    fn new(row: TokenRow, secret: Option<String>) -> ApiTokenOut {
        let holder = match row.holder() {
            Some(Holder::User(id)) => HolderOut {
                kind: "user",
                id: id.to_string(),
            },
            Some(Holder::ServiceAccount(id)) => HolderOut {
                kind: "service_account",
                id: id.to_string(),
            },
            None => HolderOut {
                kind: "user",
                id: String::new(),
            },
        };
        let mut scopes: Vec<String> = row.scopes.clone();
        scopes.sort();
        ApiTokenOut {
            id: row.id.to_string(),
            kind: "api_token",
            holder,
            name: row.name,
            prefix: row.prefix,
            scopes,
            expires_at: row.expires_at.map(wire_time::format),
            revoked_at: row.revoked_at.map(wire_time::format),
            last_used_at: row.last_used_at.map(wire_time::format),
            secret,
            created_at: wire_time::format(row.created_at),
            updated_at: wire_time::format(row.updated_at),
        }
    }
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateTokenBody {
    pub name: String,
    /// At least one, no duplicates: `read`, `work`, `outcomes:write`, `floors:write`, `admin`; and, for a Service
    /// Account granted a Floor for that purpose (ADR-0024), `runs:report` (runs) or `stations:serve` (serves).
    pub scopes: Vec<String>,
    /// RFC 3339; must be in the future.
    pub expires_at: Option<String>,
}

fn parse_new_token(body: &CreateTokenBody) -> Result<NewToken, ApiError> {
    let mut errors = Vec::new();
    let mut scopes = Vec::new();
    for (i, s) in body.scopes.iter().enumerate() {
        match Scope::parse(s) {
            Some(sc) if scopes.contains(&sc) => errors.push(FieldError::invalid_format(
                &format!("/scopes/{i}"),
                "scopes must be unique",
            )),
            Some(sc) => scopes.push(sc),
            None => errors.push(FieldError::invalid_format(
                &format!("/scopes/{i}"),
                "not a known scope",
            )),
        }
    }
    scopes.sort();
    let expires_at = match &body.expires_at {
        None => None,
        Some(t) => match OffsetDateTime::parse(t, &time::format_description::well_known::Rfc3339) {
            Ok(t) => Some(t),
            Err(_) => {
                errors.push(FieldError::invalid_format(
                    "/expires_at",
                    "expires_at must be an RFC 3339 timestamp",
                ));
                None
            }
        },
    };
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    Ok(NewToken {
        name: body.name.clone(),
        scopes,
        expires_at,
    })
}

async fn page_tokens(
    state: &AppState,
    holder: Holder,
    page: &Page,
) -> Result<Json<Paged<ApiTokenOut>>, ApiError> {
    let mut conn = state.pool.acquire().await?;
    let rows = crate::store::tokens::list(&mut conn, holder, page).await?;
    Ok(Json(Paged {
        data: rows
            .data
            .into_iter()
            .map(|r| ApiTokenOut::new(r, None))
            .collect(),
        next_cursor: rows.next_cursor,
    }))
}

/// The calling User's personal API Tokens.
///
/// Ordered newest first: `created_at` descending, then `id` descending.
#[utoipa::path(
    get, path = "/me/api_tokens", tag = "accounts", operation_id = "listMyTokens",
    security(("bearer" = [])),
    params(PageParams),
    responses((status = 200, description = "A page of the caller's tokens, newest first", body = ApiTokenPage), ReadErrors)
)]
pub async fn list_my_tokens(
    State(state): State<AppState>,
    Authed(p): Authed,
    page: Page,
) -> Result<Json<Paged<ApiTokenOut>>, ApiError> {
    allow(&p, &Action::ListOwnTokens, "listing personal tokens")?;
    let Actor::User { id, .. } = p.actor else {
        return Err(ApiError::forbidden("Only a User has personal tokens."));
    };
    page_tokens(&state, Holder::User(id), &page).await
}

/// Create a personal API Token for the calling User. The response carries the `secret` once.
#[utoipa::path(
    post, path = "/me/api_tokens", tag = "accounts", operation_id = "createMyToken",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CreateTokenBody,
    responses((status = 201, description = "The token, with its secret", body = ApiTokenOut), WriteErrors)
)]
pub async fn create_my_token(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<CreateTokenBody>,
) -> Result<IdempotentReply, ApiError> {
    let (principal, keys, b) = (p.clone(), state.keys.clone(), body.clone());
    write(
        &state,
        &p,
        key,
        "POST",
        "/me/api_tokens",
        &body,
        move |conn| {
            let (principal, b, keys) = (principal.clone(), b.clone(), keys.clone());
            Box::pin(async move {
                allow(
                    &principal,
                    &Action::CreateOwnToken,
                    "creating a personal token",
                )?;
                let input = parse_new_token(&b)?;
                let t = tokens::create_own(conn, &keys, &principal, &input, now()).await?;
                reply(201, &ApiTokenOut::new(t.row, Some(t.secret)))
            })
        },
    )
    .await
}

/// Revoke one of the calling User's own tokens (revoking twice is fine). Another holder's token is 404.
#[utoipa::path(
    delete, path = "/me/api_tokens/{id}", tag = "accounts", operation_id = "revokeMyToken",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "API Token id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    responses((status = 204, description = "The token is revoked"), WriteErrors)
)]
pub async fn revoke_my_token(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    revoke(state, p, key, id, true).await
}

/// Revoke any API Token (admin+), or one's own.
#[utoipa::path(
    delete, path = "/api_tokens/{id}", tag = "accounts", operation_id = "revokeApiToken",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "API Token id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    responses((status = 204, description = "The token is revoked"), WriteErrors)
)]
pub async fn revoke_api_token(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    revoke(state, p, key, id, false).await
}

async fn revoke(
    state: AppState,
    p: Principal,
    key: IdempotencyKey,
    id: Uuid,
    mine: bool,
) -> Result<IdempotentReply, ApiError> {
    let (route, principal) = if mine {
        (format!("/me/api_tokens/{id}"), p.clone())
    } else {
        (format!("/api_tokens/{id}"), p.clone())
    };
    write(&state, &p, key, "DELETE", &route, &(), move |conn| {
        let principal = principal.clone();
        Box::pin(async move {
            if mine {
                tokens::revoke_own(conn, &principal, id, now()).await?;
            } else {
                tokens::revoke(conn, &principal, id, now()).await?;
            }
            Ok(no_content())
        })
    })
    .await
}

/// A Service Account's API Tokens (admin+).
///
/// Ordered newest first: `created_at` descending, then `id` descending.
#[utoipa::path(
    get, path = "/service_accounts/{id}/api_tokens", tag = "accounts", operation_id = "listServiceAccountTokens",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Service Account id"), PageParams),
    responses((status = 200, description = "A page of the account's tokens, newest first", body = ApiTokenPage), ReadErrors)
)]
pub async fn list_service_account_tokens(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
    page: Page,
) -> Result<Json<Paged<ApiTokenOut>>, ApiError> {
    let id = path_id(&id)?;
    allow(
        &p,
        &Action::ReadServiceAccounts,
        "reading Service Accounts' tokens",
    )?;
    {
        let mut conn = state.pool.acquire().await?;
        if accounts::get_service_account(&mut conn, id)
            .await?
            .is_none()
        {
            return Err(ApiError::not_found());
        }
    }
    page_tokens(&state, Holder::ServiceAccount(id), &page).await
}

/// Create an API Token for a Service Account, within that account's rights. The response carries the `secret` once.
#[utoipa::path(
    post, path = "/service_accounts/{id}/api_tokens", tag = "accounts", operation_id = "createServiceAccountToken",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Service Account id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CreateTokenBody,
    responses((status = 201, description = "The token, with its secret", body = ApiTokenOut), WriteErrors)
)]
pub async fn create_service_account_token(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<CreateTokenBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let (principal, keys, b) = (p.clone(), state.keys.clone(), body.clone());
    write(
        &state,
        &p,
        key,
        "POST",
        &format!("/service_accounts/{id}/api_tokens"),
        &body,
        move |conn| {
            let (principal, b, keys) = (principal.clone(), b.clone(), keys.clone());
            Box::pin(async move {
                allow(
                    &principal,
                    &Action::CreateServiceAccountToken,
                    "creating Service Account tokens",
                )?;
                let input = parse_new_token(&b)?;
                let t =
                    tokens::create_for_service_account(conn, &keys, &principal, id, &input, now())
                        .await?;
                reply(201, &ApiTokenOut::new(t.row, Some(t.secret)))
            })
        },
    )
    .await
}

// ---------------------------------------------------------------- Floor grants (ADR-0024)

#[derive(Debug, Serialize, ToSchema)]
pub struct FloorGrantOut {
    /// Always `floor_grant`.
    pub kind: &'static str,
    pub service_account_id: String,
    pub floor_id: String,
    /// `runs` (it runs the Floor's Stations: reads `GET /floors/{id}/runs` and reports `actual` with scope
    /// `runs:report`) or `serves` (it serves the Floor's runners: gets Station Worker tokens with scope
    /// `stations:serve`).
    pub purpose: String,
    pub created_by_id: String,
    pub created_at: String,
    pub updated_at: String,
}

impl From<app_grants::GrantRow> for FloorGrantOut {
    fn from(r: app_grants::GrantRow) -> Self {
        FloorGrantOut {
            kind: "floor_grant",
            service_account_id: r.service_account_id.to_string(),
            floor_id: r.floor_id.to_string(),
            purpose: r.purpose,
            created_by_id: r.created_by_id.to_string(),
            created_at: wire_time::format(r.created_at),
            updated_at: wire_time::format(r.updated_at),
        }
    }
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct FloorGrantBody {
    /// `runs` or `serves`.
    pub purpose: String,
}

const GRANT_PARAMS_DOC: &str = "Floor id";

/// A Service Account's grant of a Floor (admin+).
#[utoipa::path(
    get, path = "/service_accounts/{id}/floor_grants/{floor_id}", tag = "accounts", operation_id = "getFloorGrant",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Service Account id"),
           ("floor_id" = String, Path, description = GRANT_PARAMS_DOC)),
    responses((status = 200, description = "The grant", body = FloorGrantOut), ReadErrors)
)]
pub async fn get_floor_grant(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path((id, floor_id)): Path<(String, String)>,
) -> Result<Json<FloorGrantOut>, ApiError> {
    let (id, floor_id) = (path_id(&id)?, path_id(&floor_id)?);
    let mut conn = state.pool.acquire().await?;
    Ok(Json(
        app_grants::get(&mut conn, &p, id, floor_id).await?.into(),
    ))
}

/// Grant a Service Account a Floor (admin+).
///
/// The account then connects as the infrastructure of that Floor with its own identity (ADR-0024): `runs` lets it
/// report `actual` of the Floor's Work Items (scope `runs:report`), `serves` lets it get Station Worker tokens for the
/// Floor's Stations (scope `stations:serve`); the account's tokens may then carry that scope. One grant per account
/// and Floor: granting again changes the purpose. Only a Service Account with a role, active, is granted a Floor
/// (`409` for a Station Worker or a deactivated account).
#[utoipa::path(
    put, path = "/service_accounts/{id}/floor_grants/{floor_id}", tag = "accounts", operation_id = "putFloorGrant",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Service Account id"),
           ("floor_id" = String, Path, description = GRANT_PARAMS_DOC),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = FloorGrantBody,
    responses((status = 200, description = "The grant as it now is", body = FloorGrantOut), WriteErrors)
)]
pub async fn put_floor_grant(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path((id, floor_id)): Path<(String, String)>,
    Json(body): Json<FloorGrantBody>,
) -> Result<IdempotentReply, ApiError> {
    let (id, floor_id) = (path_id(&id)?, path_id(&floor_id)?);
    let (principal, purpose) = (p.clone(), body.purpose.clone());
    write(
        &state,
        &p,
        key,
        "PUT",
        &format!("/service_accounts/{id}/floor_grants/{floor_id}"),
        &body,
        move |conn| {
            let (principal, purpose) = (principal.clone(), purpose.clone());
            Box::pin(async move {
                allow(&principal, &Action::ManageFloorGrants, "granting Floors")?;
                let purpose = Purpose::parse(&purpose).ok_or_else(|| {
                    ApiError::field(FieldError::new(
                        "/purpose",
                        FieldCode::InvalidFormat,
                        "purpose must be runs or serves",
                    ))
                })?;
                let row = app_grants::put(conn, &principal, id, floor_id, purpose, now()).await?;
                reply(200, &FloorGrantOut::from(row))
            })
        },
    )
    .await
}

/// Take a Service Account's grant of a Floor back (admin+); taking back a grant that does not exist is fine.
///
/// It takes effect at once: what the grant allowed is refused from the next request on, with any token.
#[utoipa::path(
    delete, path = "/service_accounts/{id}/floor_grants/{floor_id}", tag = "accounts", operation_id = "deleteFloorGrant",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Service Account id"),
           ("floor_id" = String, Path, description = GRANT_PARAMS_DOC),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    responses((status = 204, description = "The account has no grant of the Floor"), WriteErrors)
)]
pub async fn delete_floor_grant(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path((id, floor_id)): Path<(String, String)>,
) -> Result<IdempotentReply, ApiError> {
    let (id, floor_id) = (path_id(&id)?, path_id(&floor_id)?);
    let principal = p.clone();
    write(
        &state,
        &p,
        key,
        "DELETE",
        &format!("/service_accounts/{id}/floor_grants/{floor_id}"),
        &(),
        move |conn| {
            let principal = principal.clone();
            Box::pin(async move {
                app_grants::delete(conn, &principal, id, floor_id).await?;
                Ok(no_content())
            })
        },
    )
    .await
}

// ---------------------------------------------------------------- Station Worker tokens on request (ADR-0024)

#[derive(Debug, Serialize, ToSchema)]
pub struct WorkerTokenOut {
    #[serde(flatten)]
    pub token: ApiTokenOut,
    pub station_id: String,
    pub floor_revision_id: String,
}

/// Get a short-lived token of a Station's Worker, for the Service Account that serves the Station's Floor.
///
/// For floor-services, which acts for the runners of every Station of its Floor, of any Revision (ADR-0024): with a
/// token of scope `stations:serve` of an account granted the Floor to serve it. Matara uses the Station Worker this
/// account made for the Station, or makes one (`holder.id` is its Service Account; History names it, as any Station
/// Worker), and returns a new token of `read` and `work` that expires 24 hours after it is made (`expires_at`). Ask
/// again before it runs out, or after a `401`. A grant of another Floor, a runs grant or a token without
/// `stations:serve` is `403`; `409` when the Worker the account made was deactivated. No body.
#[utoipa::path(
    post, path = "/stations/{id}/worker_tokens", tag = "accounts", operation_id = "createStationWorkerToken",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Station id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    responses((status = 201, description = "The token, with its secret and expiry", body = WorkerTokenOut), WriteErrors)
)]
pub async fn create_station_worker_token(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let (principal, keys) = (p.clone(), state.keys.clone());
    write(
        &state,
        &p,
        key,
        "POST",
        &format!("/stations/{id}/worker_tokens"),
        &(),
        move |conn| {
            let (principal, keys) = (principal.clone(), keys.clone());
            Box::pin(async move {
                let w =
                    tokens::create_station_worker_token(conn, &keys, &principal, id, now()).await?;
                reply(
                    201,
                    &WorkerTokenOut {
                        token: ApiTokenOut::new(w.token.row, Some(w.token.secret)),
                        station_id: w.station_id.to_string(),
                        floor_revision_id: w.floor_revision_id.to_string(),
                    },
                )
            })
        },
    )
    .await
}
