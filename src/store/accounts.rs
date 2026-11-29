//! Users, Password Credentials, External Identities (reads) and Service Accounts. S1 reads for `/me` and
//! authentication and writes only the bootstrap Owner; S2 adds the rest.

use crate::{
    domain::{
        ids::Uuid,
        principal::{ActorRef, Role},
    },
    http::{extract::Page, problem::ApiError},
    store::{
        keyset,
        page::{self, Paged},
    },
};
use serde_json::json;
use sqlx::{FromRow, PgConnection};
use time::OffsetDateTime;

/// Whether a database error is a foreign-key violation (a referenced row is gone or still referenced).
pub fn is_fk_violation(e: &sqlx::Error) -> bool {
    e.as_database_error()
        .is_some_and(|d| d.code().as_deref() == Some("23503"))
}

/// Whether a database error is a unique-constraint violation (a name or login email taken).
pub fn is_unique_violation(e: &sqlx::Error) -> bool {
    e.as_database_error()
        .is_some_and(|d| d.code().as_deref() == Some("23505"))
}

#[derive(Debug, Clone, FromRow)]
pub struct UserRow {
    pub id: Uuid,
    pub name: String,
    pub email: Option<String>,
    pub role: String,
    pub status: String,
    pub has_password: bool,
    pub created_by_kind: Option<String>,
    pub created_by_id: Option<Uuid>,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

impl UserRow {
    pub fn role(&self) -> Option<Role> {
        Role::parse(&self.role)
    }
    pub fn created_by(&self) -> Option<ActorRef> {
        ActorRef::from_parts(self.created_by_kind.as_deref()?, self.created_by_id?)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, FromRow)]
pub struct ExternalIdentityRow {
    pub issuer: String,
    pub subject: String,
    pub last_login_at: OffsetDateTime,
}

macro_rules! select_users {
    ($tail:literal) => {
        concat!(
            "SELECT u.id, u.name, u.email, u.role, u.status, u.created_by_kind, u.created_by_id, u.created_at, \
                    u.updated_at, EXISTS (SELECT 1 FROM password_credentials p WHERE p.user_id = u.id) AS has_password \
             FROM users u ",
            $tail
        )
    };
}

pub async fn get_user(conn: &mut PgConnection, id: Uuid) -> Result<Option<UserRow>, sqlx::Error> {
    sqlx::query_as(select_users!("WHERE u.id = $1"))
        .bind(id)
        .fetch_optional(conn)
        .await
}

/// Users by `name, id`, optionally of one role.
pub async fn list_users(
    conn: &mut PgConnection,
    role: Option<Role>,
    page: &Page,
) -> Result<Paged<UserRow>, ApiError> {
    let role = role.map(Role::as_str);
    let filters: Vec<(&str, &str)> = role.map(|r| ("role", r)).into_iter().collect();
    let filter = page::filter_hash("name_id", &filters);
    let after = keyset::name_id(page::after(page, &filter)?)?;
    let (after_name, after_id) = after.unzip();
    let rows: Vec<UserRow> = sqlx::query_as(select_users!(
        "WHERE ($1::text IS NULL OR u.role = $1) AND ($2::text IS NULL OR (u.name, u.id) > ($2, $3)) \
         ORDER BY u.name, u.id LIMIT $4"
    ))
    .bind(role)
    .bind(after_name)
    .bind(after_id)
    .bind(page::fetch_size(page.limit))
    .fetch_all(conn)
    .await?;
    Ok(page::finish(rows, page.limit, &filter, |r| {
        vec![json!(r.name), json!(r.id.to_string())]
    }))
}

/// Lock the given User rows in ascending id order (the order that cannot deadlock).
pub async fn lock_users(conn: &mut PgConnection, ids: &[Uuid]) -> Result<(), sqlx::Error> {
    sqlx::query("SELECT id FROM users WHERE id = ANY($1) ORDER BY id FOR UPDATE")
        .bind(ids)
        .fetch_all(conn)
        .await?;
    Ok(())
}

pub async fn insert_user(
    conn: &mut PgConnection,
    id: Uuid,
    name: &str,
    email: Option<&str>,
    role: Role,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO users (id, name, email, role, created_by_kind, created_by_id, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $7)",
    )
    .bind(id)
    .bind(name)
    .bind(email)
    .bind(role.as_str())
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

/// What a User change sets. `email: Some(None)` clears the email.
#[derive(Debug, Default, Clone)]
pub struct UserChange<'a> {
    pub name: Option<&'a str>,
    pub email: Option<Option<&'a str>>,
    pub role: Option<Role>,
}

pub async fn update_user(
    conn: &mut PgConnection,
    id: Uuid,
    c: &UserChange<'_>,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE users SET name = COALESCE($2, name), email = CASE WHEN $3 THEN $4 ELSE email END, \
                role = COALESCE($5, role), updated_by_kind = $6, updated_by_id = $7, updated_at = $8 WHERE id = $1",
    )
    .bind(id)
    .bind(c.name)
    .bind(c.email.is_some())
    .bind(c.email.flatten())
    .bind(c.role.map(Role::as_str))
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

/// Keep the Password Credential's `login_email` equal to the User's lower-cased email (SPEC §2.1). A clash with
/// another credential is a unique violation.
pub async fn sync_login_email(
    conn: &mut PgConnection,
    user_id: Uuid,
    email: &str,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE password_credentials SET login_email = lower($2), updated_at = $3 WHERE user_id = $1",
    )
    .bind(user_id)
    .bind(email)
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

/// Create or replace the User's Password Credential. A `login_email` clash is a unique violation.
pub async fn upsert_password_credential(
    conn: &mut PgConnection,
    id: Uuid,
    user_id: Uuid,
    email: &str,
    password_hash: &str,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO password_credentials (id, user_id, login_email, password_hash, changed_at, created_at, updated_at) \
         VALUES ($1, $2, lower($3), $4, $5, $5, $5) \
         ON CONFLICT (user_id) DO UPDATE SET login_email = excluded.login_email, \
            password_hash = excluded.password_hash, changed_at = excluded.changed_at, updated_at = excluded.updated_at",
    )
    .bind(id)
    .bind(user_id)
    .bind(email)
    .bind(password_hash)
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

/// Revoke the User's password Sessions (a new password ends the old sign-ins).
pub async fn revoke_password_sessions(
    conn: &mut PgConnection,
    user_id: Uuid,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE sessions SET revoked_at = $2, updated_at = $2 \
         WHERE user_id = $1 AND method = 'password' AND revoked_at IS NULL",
    )
    .bind(user_id)
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn has_password(conn: &mut PgConnection, user_id: Uuid) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM password_credentials WHERE user_id = $1)")
        .bind(user_id)
        .fetch_one(conn)
        .await
}

/// A User's External Identities, ordered by issuer, subject.
pub async fn external_identities(
    conn: &mut PgConnection,
    user_id: Uuid,
) -> Result<Vec<ExternalIdentityRow>, sqlx::Error> {
    sqlx::query_as(
        "SELECT issuer, subject, last_login_at FROM external_identities WHERE user_id = $1 ORDER BY issuer, subject",
    )
    .bind(user_id)
    .fetch_all(conn)
    .await
}

/// External Identities of many Users at once, by issuer, subject within each User.
pub async fn external_identities_of(
    conn: &mut PgConnection,
    user_ids: &[Uuid],
) -> Result<Vec<(Uuid, ExternalIdentityRow)>, sqlx::Error> {
    let rows: Vec<(Uuid, String, String, OffsetDateTime)> = sqlx::query_as(
        "SELECT user_id, issuer, subject, last_login_at FROM external_identities WHERE user_id = ANY($1) \
         ORDER BY user_id, issuer, subject",
    )
    .bind(user_ids)
    .fetch_all(conn)
    .await?;
    Ok(rows
        .into_iter()
        .map(|(u, issuer, subject, last_login_at)| {
            (
                u,
                ExternalIdentityRow {
                    issuer,
                    subject,
                    last_login_at,
                },
            )
        })
        .collect())
}

#[derive(Debug, Clone, FromRow)]
pub struct ServiceAccountRow {
    pub id: Uuid,
    pub name: String,
    pub station_id: Option<Uuid>,
    pub role: Option<String>,
    pub status: String,
    pub created_by_kind: String,
    pub created_by_id: Uuid,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

pub async fn get_service_account(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<Option<ServiceAccountRow>, sqlx::Error> {
    sqlx::query_as(
        "SELECT id, name, station_id, role, status, created_by_kind, created_by_id, created_at, updated_at \
         FROM service_accounts WHERE id = $1",
    )
    .bind(id)
    .fetch_optional(conn)
    .await
}

pub async fn owner_exists(conn: &mut PgConnection) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM users WHERE role = 'owner')")
        .fetch_one(conn)
        .await
}

/// Lock the Owner's row and return its id, when there is one. The role is checked under the lock (a hand-over
/// that commits while this waits leaves the former Owner out), so the id is the Owner's until the transaction ends.
pub async fn lock_owner(conn: &mut PgConnection) -> Result<Option<Uuid>, sqlx::Error> {
    sqlx::query_scalar("SELECT id FROM users WHERE role = 'owner' FOR UPDATE")
        .fetch_optional(conn)
        .await
}

/// Insert the Owner. `false` when an Owner exists already (the partial unique index `users_one_owner` decides, so a
/// concurrent bootstrap cannot make a second one).
pub async fn insert_owner(
    conn: &mut PgConnection,
    id: Uuid,
    name: &str,
    email: &str,
    now: OffsetDateTime,
) -> Result<bool, sqlx::Error> {
    let done = sqlx::query(
        "INSERT INTO users (id, name, email, role, created_at, updated_at) VALUES ($1, $2, $3, 'owner', $4, $4) \
         ON CONFLICT ((true)) WHERE role = 'owner' DO NOTHING",
    )
    .bind(id)
    .bind(name)
    .bind(email)
    .bind(now)
    .execute(conn)
    .await?;
    Ok(done.rows_affected() == 1)
}

/// `login_email` is the lower-cased form of `users.email`, used for sign-in lookup; `users.email` itself keeps the
/// email as given (a profile attribute). The lower-casing happens here, in SQL, so no caller can forget it (SPEC §2.1).
pub async fn insert_password_credential(
    conn: &mut PgConnection,
    id: Uuid,
    user_id: Uuid,
    login_email: &str,
    password_hash: &str,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO password_credentials (id, user_id, login_email, password_hash, changed_at, created_at, updated_at) \
         VALUES ($1, $2, lower($3), $4, $5, $5, $5)",
    )
    .bind(id)
    .bind(user_id)
    .bind(login_email)
    .bind(password_hash)
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn insert_service_account(
    conn: &mut PgConnection,
    id: Uuid,
    name: &str,
    station_id: Option<Uuid>,
    role: Option<Role>,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO service_accounts (id, name, station_id, role, created_by_kind, created_by_id, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $7)",
    )
    .bind(id)
    .bind(name)
    .bind(station_id)
    .bind(role.map(Role::as_str))
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

/// Service Accounts by `name, id`, optionally those bound to one Station.
pub async fn list_service_accounts(
    conn: &mut PgConnection,
    station_id: Option<Uuid>,
    page: &Page,
) -> Result<Paged<ServiceAccountRow>, ApiError> {
    let station = station_id.map(|s| s.to_string());
    let filters: Vec<(&str, &str)> = station
        .as_deref()
        .map(|s| ("station_id", s))
        .into_iter()
        .collect();
    let filter = page::filter_hash("name_id", &filters);
    let (after_name, after_id) = keyset::name_id(page::after(page, &filter)?)?.unzip();
    let rows: Vec<ServiceAccountRow> = sqlx::query_as(
        "SELECT id, name, station_id, role, status, created_by_kind, created_by_id, created_at, updated_at \
         FROM service_accounts WHERE ($1::uuid IS NULL OR station_id = $1) \
         AND ($2::text IS NULL OR (name, id) > ($2, $3)) ORDER BY name, id LIMIT $4",
    )
        .bind(station_id)
        .bind(after_name)
        .bind(after_id)
        .bind(page::fetch_size(page.limit))
        .fetch_all(conn)
        .await?;
    Ok(page::finish(rows, page.limit, &filter, |r| {
        vec![json!(r.name), json!(r.id.to_string())]
    }))
}

pub async fn station_exists(conn: &mut PgConnection, id: Uuid) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM stations WHERE id = $1)")
        .bind(id)
        .fetch_one(conn)
        .await
}

/// The Station Worker of `station_id` that `by` made, the active one first, then the oldest (ADR-0024).
pub async fn station_worker_made_by(
    conn: &mut PgConnection,
    station_id: Uuid,
    by: ActorRef,
) -> Result<Option<ServiceAccountRow>, sqlx::Error> {
    sqlx::query_as(
        "SELECT id, name, station_id, role, status, created_by_kind, created_by_id, created_at, updated_at \
         FROM service_accounts WHERE station_id = $1 AND created_by_kind = $2 AND created_by_id = $3 \
         ORDER BY (status = 'active') DESC, created_at, id LIMIT 1",
    )
    .bind(station_id)
    .bind(by.kind())
    .bind(by.id())
    .fetch_optional(conn)
    .await
}
