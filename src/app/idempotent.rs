//! The idempotency wrapper (ADR-0006): exactly-once effects per (Actor, key).

use super::tx;
use crate::{
    crypto::Keys,
    domain::error::Code,
    http::problem::ApiError,
    store::idempotency::{self, Claim, StoredResponse},
};
use futures_util::future::BoxFuture;
use serde_json::Value;
use sqlx::{Connection, PgConnection, PgPool};
use std::{sync::Arc, time::Duration};
use time::OffsetDateTime;

/// What the caller identified: who, which key, and what was asked.
#[derive(Debug, Clone)]
pub struct IdempotencyRequest {
    /// Keys the fingerprint and seal the stored response.
    pub keys: Arc<Keys>,
    pub actor_key: String,
    pub key: String,
    pub fingerprint: Vec<u8>,
}

impl IdempotencyRequest {
    pub fn new(
        keys: Arc<Keys>,
        actor_key: impl Into<String>,
        key: impl Into<String>,
        method: &str,
        route: &str,
        body: &[u8],
    ) -> Self {
        let fingerprint = fingerprint(&keys, method, route, body);
        IdempotencyRequest {
            keys,
            actor_key: actor_key.into(),
            key: key.into(),
            fingerprint,
        }
    }
}

/// HMAC-SHA256, under a key derived from `MATARA_SECRET_KEY`, of
/// `method \n route template with path params \n canonical JSON body` (keys sorted, no whitespace); raw bytes when
/// the body is not JSON. Keyed, because bodies carry passwords: the stored value is useless without the key.
pub fn fingerprint(keys: &Keys, method: &str, route: &str, body: &[u8]) -> Vec<u8> {
    let canonical = serde_json::from_slice::<Value>(body)
        .ok()
        .and_then(|v| serde_json::to_vec(&v).ok())
        .unwrap_or_else(|| body.to_vec());
    let mut data = Vec::with_capacity(method.len() + route.len() + canonical.len() + 2);
    data.extend_from_slice(method.as_bytes());
    data.push(b'\n');
    data.extend_from_slice(route.as_bytes());
    data.push(b'\n');
    data.extend_from_slice(&canonical);
    keys.idempotency_fingerprint(&data).to_vec()
}

/// The result of a successful action: a status and a JSON body.
pub type Stored = StoredResponse;

#[derive(Debug, Clone, PartialEq)]
pub struct Outcome {
    pub response: Stored,
    /// True when this is the stored first result (`Idempotent-Replayed: true`).
    pub replayed: bool,
}

/// Run `action` at most once per (Actor, key).
///
/// In one transaction: claim the key (a concurrent duplicate waits here); a repeat with the same fingerprint
/// replays the stored response, with another fingerprint is `422 idempotency_key_reused`. The action runs under a
/// SAVEPOINT. Success stores the response. A refusal (4xx) rolls the action back but stores the Problem, so a
/// retry returns the same refusal. A 5xx rolls back everything, key included, so the client may retry.
pub async fn idempotent<F>(
    pool: &PgPool,
    ttl: Duration,
    request: &IdempotencyRequest,
    action: F,
) -> Result<Outcome, ApiError>
where
    F: for<'c> Fn(&'c mut PgConnection) -> BoxFuture<'c, Result<Stored, ApiError>>
        + Send
        + Sync
        + 'static,
{
    let request = Arc::new(request.clone());
    let action = Arc::new(action);
    tx::run(pool, move |conn| {
        let (request, action) = (request.clone(), action.clone());
        Box::pin(async move {
            let now = OffsetDateTime::now_utc();
            let claim = idempotency::claim(
                conn,
                &request.keys,
                &request.actor_key,
                &request.key,
                &request.fingerprint,
                now,
                now + ttl,
            )
            .await?;
            match claim {
                Claim::Reused => Err(ApiError::new(
                    Code::IdempotencyKeyReused,
                    "This Idempotency-Key was used with a different request.",
                )),
                Claim::Replay(stored) if stored.status >= 400 => Ok(Err(replayed(
                    ApiError::from_stored(stored.status, stored.body),
                ))),
                Claim::Replay(stored) => Ok(Ok(Outcome {
                    response: stored,
                    replayed: true,
                })),
                Claim::Fresh => {
                    let mut savepoint = conn.begin().await?;
                    match action(&mut savepoint).await {
                        Ok(response) => {
                            savepoint.commit().await?;
                            idempotency::complete(
                                conn,
                                &request.keys,
                                &request.actor_key,
                                &request.key,
                                &response,
                            )
                            .await?;
                            Ok(Ok(Outcome {
                                response,
                                replayed: false,
                            }))
                        }
                        Err(e) if e.status < 500 && !e.retryable => {
                            savepoint.rollback().await?;
                            let refusal = StoredResponse {
                                status: e.status,
                                body: Some(e.body()),
                            };
                            idempotency::complete(
                                conn,
                                &request.keys,
                                &request.actor_key,
                                &request.key,
                                &refusal,
                            )
                            .await?;
                            // The transaction must commit although the action refused: the refusal travels
                            // as a value out of `tx::run` and becomes the error afterwards.
                            Ok(Err(e))
                        }
                        Err(e) => Err(e),
                    }
                }
            }
        })
    })
    .await?
}

fn replayed(e: ApiError) -> ApiError {
    e.with_header(
        axum::http::HeaderName::from_static("idempotent-replayed"),
        "true",
    )
}
