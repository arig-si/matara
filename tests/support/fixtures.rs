//! Rows the integration tests need, inserted with plain SQL.

use super::pg::TestDb;
use uuid::Uuid;

pub async fn insert_user(db: &TestDb, role: &str) -> Result<Uuid, sqlx::Error> {
    let id = Uuid::now_v7();
    sqlx::query("INSERT INTO users (id, name, role, created_at, updated_at) VALUES ($1, 'n', $2, now(), now())")
        .bind(id)
        .bind(role)
        .execute(&db.pool)
        .await?;
    Ok(id)
}

/// Floors, a Revision, a group and a Station, inserted in one transaction (the circular references are deferred).
pub async fn floor_with_station(db: &TestDb) -> (Uuid, Uuid, Uuid, Uuid) {
    let (floor, rev, group, station) = (
        Uuid::now_v7(),
        Uuid::now_v7(),
        Uuid::now_v7(),
        Uuid::now_v7(),
    );
    let mut tx = db.pool.begin().await.unwrap();
    for (sql, id) in [(
        "INSERT INTO floors (id, name, default_revision_id, created_by_kind, created_by_id, created_at, updated_at) VALUES ($1, 'f', $2, 'user', $1, now(), now())",
        floor,
    )] {
        sqlx::query(sql)
            .bind(id)
            .bind(rev)
            .execute(&mut *tx)
            .await
            .unwrap();
    }
    sqlx::query("INSERT INTO floor_revisions (id, floor_id, number, top_group_id, created_by_kind, created_by_id, created_at, updated_at) VALUES ($1, $2, 1, $3, 'user', $2, now(), now())")
        .bind(rev).bind(floor).bind(group).execute(&mut *tx).await.unwrap();
    sqlx::query("INSERT INTO station_groups (id, floor_revision_id, name, root_station_id, created_at, updated_at) VALUES ($1, $2, 'top', $3, now(), now())")
        .bind(group).bind(rev).bind(station).execute(&mut *tx).await.unwrap();
    sqlx::query("INSERT INTO stations (id, group_id, floor_revision_id, name, created_at, updated_at) VALUES ($1, $2, $3, 'a', now(), now())")
        .bind(station).bind(group).bind(rev).execute(&mut *tx).await.unwrap();
    tx.commit().await.unwrap();
    (floor, rev, group, station)
}

// ---------------------------------------------------------------- accounts and tokens (S1)

use matara::{
    crypto::Keys,
    domain::{
        ids::new_id,
        principal::{ActorRef, Scope},
    },
    store::tokens::{self, Holder, NewTokenRow},
};
use time::OffsetDateTime;

/// A User with a name, a role and a status (`active` or `deactivated`).
pub async fn insert_user_with(db: &TestDb, role: &str, status: &str) -> Uuid {
    let id = Uuid::now_v7();
    sqlx::query("INSERT INTO users (id, name, role, status, created_at, updated_at) VALUES ($1, 'u', $2, $3, now(), now())")
        .bind(id)
        .bind(role)
        .bind(status)
        .execute(&db.pool)
        .await
        .unwrap();
    id
}

/// A Service Account: a Station Worker when `station` is set, else with `role`. Created by `created_by`.
pub async fn insert_service_account(
    db: &TestDb,
    station: Option<Uuid>,
    role: Option<&str>,
    status: &str,
    created_by: Uuid,
) -> Uuid {
    let id = Uuid::now_v7();
    sqlx::query("INSERT INTO service_accounts (id, name, station_id, role, status, created_by_kind, created_by_id, created_at, updated_at) VALUES ($1, $2, $3, $4, $5, 'user', $6, now(), now())")
        .bind(id)
        .bind(format!("sa-{id}"))
        .bind(station)
        .bind(role)
        .bind(status)
        .bind(created_by)
        .execute(&db.pool)
        .await
        .unwrap();
    id
}

pub struct Minted {
    pub id: Uuid,
    pub secret: String,
}

/// Mint an API Token for any holder, the way `app::tokens` stores it (hash only). For tests that need a token
/// before the sign-in flow exists.
pub async fn mint_token(
    db: &TestDb,
    keys: &Keys,
    holder: Holder,
    scopes: &[Scope],
    expires_at: Option<OffsetDateTime>,
) -> Minted {
    let generated = matara::crypto::generate_token();
    let id = new_id();
    let mut conn = db.pool.acquire().await.unwrap();
    tokens::insert(
        &mut conn,
        &NewTokenRow {
            id,
            holder,
            name: "fixture",
            scopes,
            prefix: &generated.prefix,
            secret_hash: &keys.hash_token(&generated.secret),
            expires_at,
            created_by: ActorRef::User(holder.id()),
            now: OffsetDateTime::now_utc(),
        },
    )
    .await
    .unwrap();
    Minted {
        id,
        secret: generated.secret,
    }
}
