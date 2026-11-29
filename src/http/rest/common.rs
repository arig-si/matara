//! Helpers the REST modules share: nullable PATCH fields, path ids, query filters, authorization refusals and the
//! idempotent write wrapper.

use crate::{
    app::idempotent::{IdempotencyRequest, Stored, idempotent},
    domain::{
        error::{FieldCode, FieldError},
        ids::{Uuid, parse_id},
        policy::{self, Action},
        principal::Principal,
    },
    http::{AppState, IdempotentReply, extract::IdempotencyKey, problem::ApiError},
};
use axum::{extract::FromRequestParts, http::request::Parts};
use futures_util::future::BoxFuture;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use sqlx::PgConnection;
use utoipa::IntoParams;

/// A PATCH field: absent (leave), `null` (clear, where allowed) or a value.
#[derive(Debug, Clone, Default, PartialEq)]
pub enum Patch<T> {
    #[default]
    Absent,
    Null,
    Value(T),
}

impl<'de, T: Deserialize<'de>> Deserialize<'de> for Patch<T> {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        Ok(match Option::<T>::deserialize(d)? {
            Some(v) => Patch::Value(v),
            None => Patch::Null,
        })
    }
}

impl<T: Serialize> Serialize for Patch<T> {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        match self {
            Patch::Value(v) => v.serialize(s),
            Patch::Absent | Patch::Null => s.serialize_none(),
        }
    }
}

impl<T> Patch<T> {
    pub fn is_absent(&self) -> bool {
        matches!(self, Patch::Absent)
    }

    /// For a field that cannot be cleared: `null` is refused.
    pub fn required(self, pointer: &str, field: &str) -> Result<Option<T>, FieldError> {
        match self {
            Patch::Absent => Ok(None),
            Patch::Value(v) => Ok(Some(v)),
            Patch::Null => Err(FieldError::new(
                pointer,
                FieldCode::NotAllowed,
                format!("{field} cannot be null"),
            )),
        }
    }

    /// For a nullable field: `Some(None)` clears.
    pub fn nullable(self) -> Option<Option<T>> {
        match self {
            Patch::Absent => None,
            Patch::Null => Some(None),
            Patch::Value(v) => Some(Some(v)),
        }
    }
}

/// A path id; anything that is not an id names no record: `404`.
pub fn path_id(s: &str) -> Result<Uuid, ApiError> {
    parse_id(s).ok_or_else(ApiError::not_found)
}

/// `403 forbidden` unless the policy allows `action`.
pub fn allow(principal: &Principal, action: &Action, what: &str) -> Result<(), ApiError> {
    if policy::authorize(principal, action).is_allowed() {
        Ok(())
    } else {
        Err(ApiError::forbidden(format!(
            "The credential does not allow {what}."
        )))
    }
}

/// The query parameters of a collection other than `limit` and `after`: its filters.
pub struct Filters(Vec<(String, String)>);

impl<S: Send + Sync> FromRequestParts<S> for Filters {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self, ApiError> {
        let pairs: Vec<(String, String)> =
            serde_urlencoded::from_str(parts.uri.query().unwrap_or("")).map_err(|_| {
                ApiError::field(FieldError::invalid_format(
                    "query",
                    "The query string is not valid.",
                ))
            })?;
        Ok(Filters(pairs))
    }
}

impl Filters {
    fn get(&self, name: &str) -> Option<&str> {
        self.0
            .iter()
            .rev()
            .find(|(k, _)| k == name)
            .map(|(_, v)| v.as_str())
    }

    pub fn id(&self, name: &str) -> Result<Option<Uuid>, ApiError> {
        self.get(name)
            .map(|v| {
                parse_id(v).ok_or_else(|| {
                    ApiError::field(FieldError::invalid_format(
                        name,
                        format!("{name} must be an id"),
                    ))
                })
            })
            .transpose()
    }

    pub fn bool(&self, name: &str) -> Result<Option<bool>, ApiError> {
        self.get(name)
            .map(|v| match v {
                "true" => Ok(true),
                "false" => Ok(false),
                _ => Err(ApiError::field(FieldError::invalid_format(
                    name,
                    format!("{name} must be true or false"),
                ))),
            })
            .transpose()
    }

    pub fn text(&self, name: &str) -> Option<&str> {
        self.get(name)
    }
}

/// `limit` and `after` of every collection, for the OpenAPI document.
#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
pub struct PageParams {
    /// Page size, 1 to 200 (default 50).
    pub limit: Option<u32>,
    /// The `next_cursor` of the previous page.
    pub after: Option<String>,
}

/// A stored response of status `status` with `body` as JSON.
pub fn reply<T: Serialize>(status: u16, body: &T) -> Result<Stored, ApiError> {
    Ok(Stored {
        status,
        body: Some(serde_json::to_value(body).map_err(|_| ApiError::internal())?),
    })
}

pub fn no_content() -> Stored {
    Stored {
        status: 204,
        body: None,
    }
}

/// Run a write once per (Actor, Idempotency-Key). `route` names the resource with its ids; `body` is what the
/// client sent, re-serialised from its typed form (its canonical JSON is part of the fingerprint; the types refuse
/// unknown fields, so nothing the client sent is lost). Authorization and validation belong inside `action`: the
/// key is claimed first (ADR-0006), so a replay is answered without them and refusals are stored.
pub async fn write<F>(
    state: &AppState,
    principal: &Principal,
    key: IdempotencyKey,
    method: &str,
    route: &str,
    body: &impl Serialize,
    action: F,
) -> Result<IdempotentReply, ApiError>
where
    F: for<'c> Fn(&'c mut PgConnection) -> BoxFuture<'c, Result<Stored, ApiError>>
        + Send
        + Sync
        + 'static,
{
    let actor_key = principal.actor_key().ok_or_else(ApiError::internal)?;
    let bytes = serde_json::to_vec(body).map_err(|_| ApiError::internal())?;
    let request =
        IdempotencyRequest::new(state.keys.clone(), actor_key, key.0, method, route, &bytes);
    let outcome = idempotent(&state.pool, state.config.idempotency_ttl, &request, action).await?;
    Ok(IdempotentReply(outcome))
}

/// Errors every operation can return; documented on each one.
#[derive(utoipa::IntoResponses)]
#[allow(dead_code)]
pub enum ReadErrors {
    /// No valid API Token.
    #[response(status = 401, content_type = "application/problem+json")]
    Unauthorized(#[to_schema] ProblemDoc),
    /// The credential does not allow this.
    #[response(status = 403, content_type = "application/problem+json")]
    Forbidden(#[to_schema] ProblemDoc),
    /// Unknown id, or not readable.
    #[response(status = 404, content_type = "application/problem+json")]
    NotFound(#[to_schema] ProblemDoc),
    /// `after` is malformed or belongs to other filters (`invalid_cursor`).
    #[response(status = 400, content_type = "application/problem+json")]
    BadCursor(#[to_schema] ProblemDoc),
    /// Invalid `limit`, filter or other parameter.
    #[response(status = 422, content_type = "application/problem+json")]
    Invalid(#[to_schema] ProblemDoc),
}

/// Errors every write can return, besides those of `ReadErrors`.
#[derive(utoipa::IntoResponses)]
#[allow(dead_code)]
pub enum WriteErrors {
    /// Body not valid JSON, or `Idempotency-Key` missing.
    #[response(status = 400, content_type = "application/problem+json")]
    BadRequest(#[to_schema] ProblemDoc),
    /// No valid API Token.
    #[response(status = 401, content_type = "application/problem+json")]
    Unauthorized(#[to_schema] ProblemDoc),
    /// The credential does not allow this.
    #[response(status = 403, content_type = "application/problem+json")]
    Forbidden(#[to_schema] ProblemDoc),
    /// Unknown id, or not readable.
    #[response(status = 404, content_type = "application/problem+json")]
    NotFound(#[to_schema] ProblemDoc),
    /// A precondition failed: `invalid_state`, `revision_frozen` or `conflict`.
    #[response(status = 409, content_type = "application/problem+json")]
    Conflict(#[to_schema] ProblemDoc),
    /// Body over the limit.
    #[response(status = 413, content_type = "application/problem+json")]
    TooLarge(#[to_schema] ProblemDoc),
    /// Body without a JSON content type.
    #[response(status = 415, content_type = "application/problem+json")]
    UnsupportedMediaType(#[to_schema] ProblemDoc),
    /// A field is invalid, or the Idempotency-Key was reused with another request.
    #[response(status = 422, content_type = "application/problem+json")]
    Invalid(#[to_schema] ProblemDoc),
}

/// The shape of every error body (RFC 9457 Problem).
#[derive(Serialize, utoipa::ToSchema)]
#[allow(dead_code)]
pub struct ProblemDoc {
    #[serde(rename = "type")]
    pub type_: String,
    pub title: String,
    pub status: u16,
    /// Stable error code, as listed in the API description.
    pub code: String,
    pub detail: String,
    pub instance: Option<String>,
    pub errors: Option<Vec<serde_json::Value>>,
}

/// A page of a collection, for the OpenAPI document: `page_schema!(UserPage, UserOut)`.
#[macro_export]
macro_rules! page_schema {
    ($name:ident, $item:ty) => {
        #[derive(serde::Serialize, utoipa::ToSchema)]
        #[allow(dead_code)]
        pub struct $name {
            pub data: Vec<$item>,
            /// Pass as `after` for the next page; `null` on the last.
            pub next_cursor: Option<String>,
        }
    };
}

pub const IDEMPOTENCY_KEY_DOC: &str = "A client-chosen key (printable ASCII, at most 255 characters); a repeat with the same request returns the first response.";

pub fn now() -> time::OffsetDateTime {
    time::OffsetDateTime::now_utc()
}
