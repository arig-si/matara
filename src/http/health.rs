//! `/healthz` (process is serving, no database access) and `/readyz` (database, migrations, OIDC hook).

use super::{AppState, extract::Json, problem::ApiError};
use crate::store::MIGRATOR;
use axum::{
    extract::State,
    http::StatusCode,
    response::{IntoResponse, Response},
};
use futures_util::future::BoxFuture;
use serde_json::{Map, Value, json};
use sqlx::PgPool;
use std::{sync::Arc, time::Duration};

/// No single check may hold `/readyz` longer than this.
const CHECK_TIMEOUT: Duration = Duration::from_secs(2);

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CheckStatus {
    Ok,
    /// The feature is off (for example OIDC); does not make the instance unready.
    Disabled,
    Failed(String),
}

impl CheckStatus {
    fn label(&self) -> &'static str {
        match self {
            CheckStatus::Ok => "ok",
            CheckStatus::Disabled => "disabled",
            CheckStatus::Failed(_) => "failed",
        }
    }
    fn is_ready(&self) -> bool {
        !matches!(self, CheckStatus::Failed(_))
    }
}

/// A readiness check registered in `AppState` (S4 registers the OIDC one).
pub trait ReadinessCheck: Send + Sync {
    fn name(&self) -> &'static str;
    fn check(&self) -> BoxFuture<'_, CheckStatus>;
}

/// The OIDC check until S4: OIDC is not running, so it is `disabled`.
pub struct OidcDisabled;

impl ReadinessCheck for OidcDisabled {
    fn name(&self) -> &'static str {
        "oidc"
    }
    fn check(&self) -> BoxFuture<'_, CheckStatus> {
        Box::pin(async { CheckStatus::Disabled })
    }
}

pub async fn healthz() -> Json<Value> {
    Json(json!({"status": "ok"}))
}

pub async fn readyz(State(state): State<AppState>) -> Response {
    let mut checks = Map::new();
    let mut ready = true;
    let mut record = |name: &str, status: CheckStatus| {
        ready &= status.is_ready();
        if let CheckStatus::Failed(why) = &status {
            tracing::warn!(check = name, reason = %why, "readiness check failed");
        }
        checks.insert(name.to_owned(), json!(status.label()));
    };
    record("database", database(&state.pool).await);
    let migrations = tokio::time::timeout(CHECK_TIMEOUT, migrations(&state.pool))
        .await
        .unwrap_or_else(|_| CheckStatus::Failed("timed out".to_owned()));
    record("migrations", migrations);
    for c in state.readiness.iter() {
        let status = tokio::time::timeout(CHECK_TIMEOUT, c.check())
            .await
            .unwrap_or_else(|_| CheckStatus::Failed("timed out".to_owned()));
        record(c.name(), status);
    }
    if ready {
        (
            StatusCode::OK,
            Json(json!({"status": "ready", "checks": checks})),
        )
            .into_response()
    } else {
        ApiError::unavailable("The instance is not ready.")
            .with_extension("checks", Value::Object(checks))
            .into_response()
    }
}

async fn database(pool: &PgPool) -> CheckStatus {
    let q = sqlx::query_scalar::<_, i32>("SELECT 1").fetch_one(pool);
    match tokio::time::timeout(Duration::from_secs(1), q).await {
        Ok(Ok(_)) => CheckStatus::Ok,
        Ok(Err(e)) => CheckStatus::Failed(e.to_string()),
        Err(_) => CheckStatus::Failed("timed out after 1s".to_owned()),
    }
}

/// Every embedded migration applied with its checksum, and none applied that this binary does not know.
async fn migrations(pool: &PgPool) -> CheckStatus {
    let rows = sqlx::query_as::<_, (i64, bool, Vec<u8>)>(
        "SELECT version, success, checksum FROM _sqlx_migrations",
    )
    .fetch_all(pool)
    .await;
    let applied = match rows {
        Ok(r) => r,
        Err(e) => return CheckStatus::Failed(format!("cannot read _sqlx_migrations: {e}")),
    };
    for m in MIGRATOR
        .iter()
        .filter(|m| m.migration_type.is_up_migration())
    {
        match applied.iter().find(|(v, _, _)| *v == m.version) {
            Some((_, true, sum)) if sum.as_slice() == m.checksum.as_ref() => {}
            Some(_) => {
                return CheckStatus::Failed(format!("migration {} failed or changed", m.version));
            }
            None => return CheckStatus::Failed(format!("migration {} not applied", m.version)),
        }
    }
    for (v, _, _) in &applied {
        if !MIGRATOR.iter().any(|m| m.version == *v) {
            return CheckStatus::Failed(format!("unknown migration {v} applied"));
        }
    }
    CheckStatus::Ok
}

pub fn default_checks() -> Arc<Vec<Arc<dyn ReadinessCheck>>> {
    Arc::new(vec![Arc::new(OidcDisabled)])
}
