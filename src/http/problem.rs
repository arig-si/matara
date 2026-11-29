//! RFC 9457 Problem as the one error format (SPEC §1.3).
//!
//! `ApiError` is the only way a handler fails. Everything that is not already a Problem (axum's own rejections,
//! the router's 404/405, timeouts, panics) is mapped to it by `finish_problems` and the fallback handlers; nothing
//! outside this module builds an error body.

use crate::domain::error::{Code, FieldCode, FieldError};
use axum::{
    body::Body,
    extract::Request,
    http::{HeaderName, HeaderValue, StatusCode, header},
    middleware::Next,
    response::{IntoResponse, Response},
};
use serde_json::{Map, Value, json};
use std::sync::Arc;

pub const PROBLEM_CONTENT_TYPE: &str = "application/problem+json";

/// The error of every handler. Boxed so `Result<_, ApiError>` stays small.
#[derive(Debug, Clone)]
pub struct ApiError(Box<Problem>);

impl std::ops::Deref for ApiError {
    type Target = Problem;
    fn deref(&self) -> &Problem {
        &self.0
    }
}

impl std::ops::DerefMut for ApiError {
    fn deref_mut(&mut self) -> &mut Problem {
        &mut self.0
    }
}

#[derive(Debug, Clone)]
pub struct Problem {
    pub code: Code,
    pub status: u16,
    pub detail: String,
    pub errors: Vec<FieldError>,
    /// Extension members of the Problem (for example `checks` on `/readyz`).
    pub extensions: Map<String, Value>,
    pub headers: Vec<(HeaderName, HeaderValue)>,
    /// SQLSTATE 40P01 or 40001: `app::tx::run` retries the whole transaction.
    pub retryable: bool,
    /// A stored Problem body replayed from the idempotency store.
    stored: Option<Value>,
}

impl ApiError {
    pub fn new(code: Code, detail: impl Into<String>) -> Self {
        ApiError(Box::new(Problem {
            code,
            status: code.status(),
            detail: detail.into(),
            errors: Vec::new(),
            extensions: Map::new(),
            headers: Vec::new(),
            retryable: false,
            stored: None,
        }))
    }

    pub fn not_found() -> Self {
        Self::new(Code::NotFound, "No such resource.")
    }

    pub fn unauthorized() -> Self {
        Self::new(
            Code::Unauthorized,
            "Authentication is required or the credential is not valid.",
        )
        .with_header(header::WWW_AUTHENTICATE, "Bearer")
    }

    pub fn forbidden(detail: impl Into<String>) -> Self {
        Self::new(Code::Forbidden, detail)
    }

    pub fn conflict(detail: impl Into<String>) -> Self {
        Self::new(Code::Conflict, detail)
    }

    pub fn invalid_state(detail: impl Into<String>) -> Self {
        Self::new(Code::InvalidState, detail)
    }

    pub fn invalid_cursor() -> Self {
        Self::new(
            Code::InvalidCursor,
            "The cursor is malformed or does not belong to this request's filters.",
        )
    }

    pub fn unavailable(detail: impl Into<String>) -> Self {
        Self::new(Code::Unavailable, detail)
    }

    /// A bug or an unexpected failure. The detail is generic; the cause goes to the log by the caller.
    pub fn internal() -> Self {
        Self::new(Code::InternalError, "An internal error occurred.")
    }

    pub fn invalid_field(errors: Vec<FieldError>) -> Self {
        let detail = match errors.as_slice() {
            [one] => one.detail.clone(),
            _ => "One or more fields are invalid.".to_owned(),
        };
        let mut e = Self::new(Code::InvalidField, detail);
        e.errors = errors;
        e
    }

    pub fn field(error: FieldError) -> Self {
        Self::invalid_field(vec![error])
    }

    pub fn with_header(mut self, name: HeaderName, value: &str) -> Self {
        if let Ok(v) = HeaderValue::from_str(value) {
            self.headers.push((name, v));
        }
        self
    }

    pub fn with_extension(mut self, name: &str, value: Value) -> Self {
        self.extensions.insert(name.to_owned(), value);
        self
    }

    /// A Problem read back from the idempotency store (status ≥ 400): rendered as it was first returned.
    pub fn from_stored(status: u16, body: Option<Value>) -> Self {
        let code = body
            .as_ref()
            .and_then(|b| b.get("code"))
            .and_then(Value::as_str)
            .and_then(|c| Code::ALL.into_iter().find(|k| k.as_str() == c))
            .unwrap_or_else(|| Code::from_status(status));
        let mut e = Self::new(code, "");
        e.status = status;
        e.stored = body;
        e
    }

    /// The Problem body without `instance`, as stored by the idempotency store.
    pub fn body(&self) -> Value {
        if let Some(b) = &self.stored {
            return b.clone();
        }
        let mut m = Map::new();
        m.insert("type".into(), json!(format!("/problems/{}", self.code)));
        m.insert("title".into(), json!(self.code.title()));
        m.insert("status".into(), json!(self.status));
        m.insert("code".into(), json!(self.code.as_str()));
        m.insert("detail".into(), json!(self.detail));
        if !self.errors.is_empty() {
            let errors: Vec<Value> = self.errors.iter().map(field_error_json).collect();
            m.insert("errors".into(), Value::Array(errors));
        }
        for (k, v) in &self.extensions {
            m.entry(k.clone()).or_insert_with(|| v.clone());
        }
        Value::Object(m)
    }

    fn render(&self, instance: Option<&str>) -> Response {
        let mut body = self.body();
        if let (Some(i), Value::Object(m)) = (instance, &mut body) {
            m.insert("instance".into(), json!(i));
        }
        let bytes = serde_json::to_vec(&body).unwrap_or_default();
        let mut resp = Response::new(Body::from(bytes));
        *resp.status_mut() =
            StatusCode::from_u16(self.status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
        resp.headers_mut().insert(
            header::CONTENT_TYPE,
            HeaderValue::from_static(PROBLEM_CONTENT_TYPE),
        );
        for (k, v) in &self.headers {
            resp.headers_mut().append(k.clone(), v.clone());
        }
        resp
    }
}

fn field_error_json(e: &FieldError) -> Value {
    let mut m = Map::new();
    m.insert("pointer".into(), json!(e.pointer));
    m.insert("code".into(), json!(e.code.as_str()));
    m.insert("detail".into(), json!(e.detail));
    if let Some(l) = e.limit {
        m.insert("limit".into(), json!(l));
    }
    Value::Object(m)
}

/// Marks a response that `finish_problems` still has to give an `instance`.
#[derive(Clone)]
struct PendingProblem(Arc<ApiError>);

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let mut resp = self.render(None);
        resp.extensions_mut().insert(PendingProblem(Arc::new(self)));
        resp
    }
}

impl std::fmt::Display for ApiError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{} ({}): {}", self.code, self.status, self.detail)
    }
}

impl std::error::Error for ApiError {}

impl From<sqlx::Error> for ApiError {
    fn from(e: sqlx::Error) -> Self {
        let sqlstate = e
            .as_database_error()
            .and_then(|d| d.code())
            .map(|c| c.into_owned());
        let retryable = matches!(sqlstate.as_deref(), Some("40P01" | "40001"));
        let unreachable = matches!(
            e,
            sqlx::Error::PoolTimedOut
                | sqlx::Error::PoolClosed
                | sqlx::Error::Io(_)
                | sqlx::Error::Tls(_)
        );
        if unreachable {
            tracing::error!(error = %e, "database unavailable");
            return ApiError::unavailable("The database is not reachable.");
        }
        if !retryable {
            tracing::error!(error = %e, sqlstate = sqlstate.as_deref().unwrap_or(""), "database error");
        }
        let mut e = ApiError::internal();
        e.retryable = retryable;
        e
    }
}

/// Router fallback: unknown route.
pub async fn not_found() -> ApiError {
    ApiError::not_found()
}

/// Map the panic payload of `CatchPanicLayer` to a 500 Problem; the details only go to the log.
pub fn panic_response(payload: Box<dyn std::any::Any + Send + 'static>) -> Response {
    let what = payload
        .downcast_ref::<&str>()
        .map(|s| (*s).to_owned())
        .or_else(|| payload.downcast_ref::<String>().cloned())
        .unwrap_or_else(|| "non-string panic payload".to_owned());
    tracing::error!(panic = %what, "handler panicked");
    ApiError::internal().into_response()
}

/// Outermost-but-one middleware. It (1) gives every Problem its `instance` (the request path) and
/// (2) turns any other error response (axum's 405 and rejections, a bare 4xx/5xx) into a Problem.
pub async fn finish_problems(req: Request, next: Next) -> Response {
    let path = req.uri().path().to_owned();
    let resp = next.run(req).await;
    if let Some(PendingProblem(p)) = resp.extensions().get::<PendingProblem>().cloned() {
        let mut out = p.render(Some(&path));
        copy_other_headers(resp.headers(), out.headers_mut());
        return out;
    }
    let status = resp.status();
    if !(status.is_client_error() || status.is_server_error()) || is_page_or_problem(&resp) {
        return resp;
    }
    let code = Code::from_status(status.as_u16());
    // The status becomes the one of the code, so the Problem's `status` and `code` always agree with SPEC §1.3.
    let err = ApiError::new(code, code.title());
    let mut out = err.render(Some(&path));
    copy_other_headers(resp.headers(), out.headers_mut());
    out
}

fn is_page_or_problem(resp: &Response) -> bool {
    resp.headers()
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|ct| ct.starts_with(PROBLEM_CONTENT_TYPE) || ct.starts_with("text/html"))
}

/// Keep headers such as `Allow` and `X-Request-Id` set by inner layers.
fn copy_other_headers(from: &axum::http::HeaderMap, to: &mut axum::http::HeaderMap) {
    for (k, v) in from {
        if k != header::CONTENT_TYPE && k != header::CONTENT_LENGTH && !to.contains_key(k) {
            to.append(k.clone(), v.clone());
        }
    }
}

/// Shape of a Problem for the OpenAPI document (`components.schemas.Problem`).
pub fn problem_schema() -> Value {
    let codes: Vec<&str> = Code::ALL.iter().map(|c| c.as_str()).collect();
    let sub: Vec<&str> = FieldCode::ALL.iter().map(|c| c.as_str()).collect();
    json!({
        "type": "object",
        "description": "RFC 9457 problem details. The `code` is stable; `detail` is for humans.",
        "required": ["type", "title", "status", "code", "detail"],
        "properties": {
            "type": {"type": "string", "description": "Relative URI `/problems/<code>`."},
            "title": {"type": "string"},
            "status": {"type": "integer", "format": "int32"},
            "code": {"type": "string", "enum": codes},
            "detail": {"type": "string"},
            "instance": {"type": "string", "description": "The request path."},
            "errors": {
                "type": "array",
                "description": "Field errors of an `invalid_field` problem.",
                "items": {
                    "type": "object",
                    "required": ["pointer", "code", "detail"],
                    "properties": {
                        "pointer": {"type": "string", "description": "JSON Pointer, or a query or header parameter name."},
                        "code": {"type": "string", "enum": sub},
                        "detail": {"type": "string"},
                        "limit": {"type": "integer", "description": "The limit that was exceeded, for `too_long`."}
                    }
                }
            }
        },
        "additionalProperties": true
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn body_has_the_spec_members() {
        let e = ApiError::field(FieldError::too_long("/title", "title", 1000));
        let b = e.body();
        assert_eq!(b["type"], "/problems/invalid_field");
        assert_eq!(b["status"], 422);
        assert_eq!(b["code"], "invalid_field");
        assert_eq!(b["errors"][0]["pointer"], "/title");
        assert_eq!(b["errors"][0]["limit"], 1000);
        assert!(b.get("instance").is_none());
    }

    #[test]
    fn stored_problems_render_as_first_returned() {
        let first = ApiError::conflict("name taken");
        let again = ApiError::from_stored(409, Some(first.body()));
        assert_eq!(again.body(), first.body());
        assert_eq!(again.code, Code::Conflict);
    }

    #[test]
    fn schema_lists_every_code() {
        let s = problem_schema();
        let codes = s["properties"]["code"]["enum"].as_array().unwrap();
        assert_eq!(codes.len(), Code::ALL.len());
    }
}
