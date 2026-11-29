//! Postgres access (ADR-0003): runtime-checked sqlx queries only, one module per aggregate, each function takes
//! `&mut PgConnection` so the caller (`app`) owns the transaction.

pub mod accounts;
pub mod files;
pub mod floors;
pub mod grants;
pub mod history;
pub mod idempotency;
pub mod keyset;
pub mod outcomes;
pub mod page;
pub mod questions;
pub mod repositories;
pub mod responding;
pub mod sessions;
pub mod skills;
pub mod tokens;
pub mod visibility;
pub mod work;

use crate::config::Config;
use sqlx::{
    PgPool,
    postgres::{PgConnectOptions, PgPoolOptions},
};
use std::{str::FromStr, time::Duration};

/// Embedded, forward-only migrations (`migrations/NNNN_name.sql`), compiled in; building needs no database.
pub static MIGRATOR: sqlx::migrate::Migrator = sqlx::migrate!();

pub async fn connect(config: &Config) -> Result<PgPool, sqlx::Error> {
    let opts = PgConnectOptions::from_str(config.database_url.expose())?;
    PgPoolOptions::new()
        .max_connections(config.db_max_connections)
        .acquire_timeout(Duration::from_secs(10))
        .connect_with(opts)
        .await
}

/// Apply every pending migration (sqlx takes an advisory lock, so concurrent boots are safe).
pub async fn migrate(pool: &PgPool) -> Result<(), sqlx::migrate::MigrateError> {
    MIGRATOR.run(pool).await
}
