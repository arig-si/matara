//! Extractors whose rejections are Problems: `Json`, `IdempotencyKey`, `Page`.

use super::problem::ApiError;
use crate::domain::{
    error::{Code, FieldCode, FieldError},
    nano::OUT_OF_RANGE_MSG,
    text::IDEMPOTENCY_KEY_MAX,
};
use axum::{
    body::Bytes,
    extract::{FromRequest, FromRequestParts, Request},
    http::{HeaderValue, StatusCode, header, request::Parts},
    response::{IntoResponse, Response},
};
use serde::{Serialize, de::DeserializeOwned};

/// JSON request body (strict) and JSON response.
///
/// Request: `Content-Type: application/json` (else 415), body at most the configured limit (else 413), a JSON
/// object (else 400 `invalid_body`), then serde with the path of the failing field (422 `invalid_field`).
pub struct Json<T>(pub T);

impl<S: Send + Sync, T: DeserializeOwned> FromRequest<S> for Json<T> {
    type Rejection = ApiError;

    async fn from_request(req: Request, state: &S) -> Result<Self, ApiError> {
        if !is_json_content_type(req.headers().get(header::CONTENT_TYPE)) {
            let has_type = req.headers().contains_key(header::CONTENT_TYPE);
            let has_body = !axum::body::HttpBody::is_end_stream(req.body());
            return Err(if has_type || has_body {
                ApiError::new(
                    Code::UnsupportedMediaType,
                    "The request body must be sent with Content-Type: application/json.",
                )
            } else {
                ApiError::new(Code::InvalidBody, "A JSON object body is required.")
            });
        }
        let bytes = Bytes::from_request(req, state).await.map_err(|rej| {
            if rej.status() == StatusCode::PAYLOAD_TOO_LARGE {
                ApiError::new(
                    Code::PayloadTooLarge,
                    "The request body is larger than the configured limit.",
                )
            } else {
                ApiError::new(Code::InvalidBody, "The request body could not be read.")
            }
        })?;
        parse_json(&bytes).map(Json)
    }
}

impl<T: Serialize> IntoResponse for Json<T> {
    fn into_response(self) -> Response {
        match serde_json::to_vec(&self.0) {
            Ok(bytes) => {
                let mut r = Response::new(axum::body::Body::from(bytes));
                r.headers_mut().insert(
                    header::CONTENT_TYPE,
                    HeaderValue::from_static("application/json"),
                );
                r
            }
            Err(e) => {
                tracing::error!(error = %e, "response serialization failed");
                ApiError::internal().into_response()
            }
        }
    }
}

fn is_json_content_type(v: Option<&HeaderValue>) -> bool {
    let Some(v) = v.and_then(|v| v.to_str().ok()) else {
        return false;
    };
    let essence = v
        .split(';')
        .next()
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    essence == "application/json"
        || (essence.starts_with("application/") && essence.ends_with("+json"))
}

/// Parse a JSON object into `T`, locating data errors by JSON Pointer.
pub fn parse_json<T: DeserializeOwned>(bytes: &[u8]) -> Result<T, ApiError> {
    match bytes.iter().find(|b| !b.is_ascii_whitespace()) {
        None => {
            return Err(ApiError::new(
                Code::InvalidBody,
                "A JSON object body is required.",
            ));
        }
        Some(b'{') => {}
        Some(_) => {
            return Err(ApiError::new(
                Code::InvalidBody,
                "The request body must be a JSON object.",
            ));
        }
    }
    let mut de = serde_json::Deserializer::from_slice(bytes);
    let value: T = serde_path_to_error::deserialize(&mut de).map_err(map_serde_error)?;
    de.end().map_err(|e| {
        ApiError::new(
            Code::InvalidBody,
            format!("The request body is not valid JSON: {}.", e),
        )
    })?;
    Ok(value)
}

fn map_serde_error(err: serde_path_to_error::Error<serde_json::Error>) -> ApiError {
    use serde_json::error::Category;
    let path = err.path().clone();
    let inner = err.into_inner();
    if inner.classify() != Category::Data {
        return ApiError::new(
            Code::InvalidBody,
            format!("The request body is not valid JSON: {}.", inner),
        );
    }
    // serde_json appends " at line L column C" to data errors; the line is of no use to a client.
    let full = inner.to_string();
    let msg = full
        .rsplit_once(" at line ")
        .map_or(full.as_str(), |(m, _)| m);
    let parent = pointer_of(&path);
    let field_error = if let Some(name) = quoted_after(msg, "missing field `") {
        FieldError::new(
            format!("{parent}/{}", escape(&name)),
            FieldCode::Required,
            format!("{name} is required"),
        )
    } else if let Some(name) = quoted_after(msg, "unknown field `") {
        // serde_path_to_error already ends the path with the unknown key.
        let own = format!("/{}", escape(&name));
        let pointer = if parent.ends_with(&own) {
            parent.clone()
        } else {
            format!("{parent}{own}")
        };
        FieldError::new(
            pointer,
            FieldCode::UnknownField,
            format!("{name} is not a known field"),
        )
    } else if msg.contains(OUT_OF_RANGE_MSG) {
        FieldError::out_of_range(&parent, msg.to_owned())
    } else {
        FieldError::invalid_format(&parent, msg.to_owned())
    };
    ApiError::field(field_error)
}

fn quoted_after(msg: &str, prefix: &str) -> Option<String> {
    let rest = msg.strip_prefix(prefix)?;
    Some(rest.split_once('`')?.0.to_owned())
}

fn escape(segment: &str) -> String {
    segment.replace('~', "~0").replace('/', "~1")
}

fn pointer_of(path: &serde_path_to_error::Path) -> String {
    use serde_path_to_error::Segment;
    path.iter()
        .filter_map(|s| match s {
            Segment::Seq { index } => Some(format!("/{index}")),
            Segment::Map { key } => Some(format!("/{}", escape(key))),
            Segment::Enum { .. } | Segment::Unknown => None,
        })
        .collect()
}

/// The `Idempotency-Key` header: present, at most 255 characters, printable ASCII (0x21 to 0x7E).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IdempotencyKey(pub String);

pub const IDEMPOTENCY_HEADER: &str = "Idempotency-Key";

impl IdempotencyKey {
    /// A key from `value`, named `pointer` in errors: printable ASCII without spaces, at most 255 characters.
    pub fn parse(value: &str, pointer: &str) -> Result<Self, ApiError> {
        if value.is_empty() || !value.bytes().all(|b| (0x21..=0x7e).contains(&b)) {
            return Err(ApiError::field(FieldError::new(
                pointer,
                FieldCode::InvalidFormat,
                format!("{pointer} must be printable ASCII without spaces"),
            )));
        }
        if value.len() > IDEMPOTENCY_KEY_MAX {
            return Err(ApiError::field(FieldError::too_long(
                pointer,
                pointer,
                IDEMPOTENCY_KEY_MAX,
            )));
        }
        Ok(IdempotencyKey(value.to_owned()))
    }
}

impl<S: Send + Sync> FromRequestParts<S> for IdempotencyKey {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self, ApiError> {
        let Some(v) = parts.headers.get(IDEMPOTENCY_HEADER) else {
            return Err(ApiError::new(
                Code::IdempotencyKeyRequired,
                "Writing requests must carry an Idempotency-Key header.",
            ));
        };
        let s = v.to_str().unwrap_or("");
        IdempotencyKey::parse(s, IDEMPOTENCY_HEADER)
    }
}

pub const DEFAULT_LIMIT: u32 = 50;
pub const MAX_LIMIT: u32 = 200;

/// `limit` (1 to 200, default 50) and `after` (opaque cursor) of every collection (SPEC §1.4, ADR-0005).
/// Other query parameters are the collection's filters; the cursor binds them (`store::page::filter_hash`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Page {
    pub limit: u32,
    pub after: Option<String>,
}

impl Page {
    pub fn parse(query: Option<&str>) -> Result<Page, ApiError> {
        let mut limit = DEFAULT_LIMIT;
        let mut after = None;
        let pairs: Vec<(String, String)> = serde_urlencoded::from_str(query.unwrap_or(""))
            .map_err(|_| {
                ApiError::field(FieldError::invalid_format(
                    "query",
                    "The query string is not valid.",
                ))
            })?;
        for (k, v) in pairs {
            match k.as_str() {
                "limit" => {
                    limit = match v.parse::<i64>() {
                        Ok(n) if (1..=i64::from(MAX_LIMIT)).contains(&n) => n as u32,
                        Ok(_) => {
                            return Err(ApiError::field(FieldError::out_of_range(
                                "limit",
                                format!("limit must be between 1 and {MAX_LIMIT}"),
                            )));
                        }
                        Err(_) => {
                            return Err(ApiError::field(FieldError::invalid_format(
                                "limit",
                                "limit must be a whole number",
                            )));
                        }
                    }
                }
                "after" => after = Some(v),
                _ => {}
            }
        }
        Ok(Page { limit, after })
    }
}

impl<S: Send + Sync> FromRequestParts<S> for Page {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self, ApiError> {
        Page::parse(parts.uri.query())
    }
}

/// `Accept` check for the REST API: JSON (or a wildcard) must be acceptable (406 otherwise).
pub fn accepts_json(accept: Option<&str>, also: &[&str]) -> bool {
    let Some(accept) = accept else { return true };
    accept.split(',').any(|range| {
        let mut parts = range.split(';');
        let media = parts.next().unwrap_or("").trim().to_ascii_lowercase();
        let q_zero = parts.any(|p| {
            p.trim()
                .strip_prefix("q=")
                .is_some_and(|q| q.trim().parse::<f32>().is_ok_and(|q| q <= 0.0))
        });
        !q_zero
            && (matches!(
                media.as_str(),
                "*/*" | "application/*" | "application/json" | "application/problem+json"
            ) || also.contains(&media.as_str()))
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::nano::Nano;
    use serde::Deserialize;

    #[derive(Deserialize, Debug)]
    #[serde(deny_unknown_fields)]
    struct Body {
        #[allow(dead_code)]
        title: String,
        #[allow(dead_code)]
        amount_nano: Option<Nano>,
        #[allow(dead_code)]
        items: Option<Vec<Item>>,
    }
    #[derive(Deserialize, Debug)]
    #[serde(deny_unknown_fields)]
    struct Item {
        #[allow(dead_code)]
        label: String,
    }

    fn err(body: &str) -> ApiError {
        parse_json::<Body>(body.as_bytes()).unwrap_err()
    }

    #[test]
    fn syntax_errors_and_non_objects_are_invalid_body() {
        for b in [
            "",
            "   ",
            "[1]",
            "\"x\"",
            "{\"title\":",
            "{\"title\": \"a\"} x",
            "{'a':1}",
        ] {
            let e = err(b);
            assert_eq!((e.code, e.status), (Code::InvalidBody, 400), "{b:?}");
        }
    }

    #[test]
    fn data_errors_are_located_by_pointer() {
        let e = err(r#"{"title":"a","items":[{"label":"x"},{"lab":"y"}]}"#);
        assert_eq!(e.code, Code::InvalidField);
        assert_eq!(e.errors[0].pointer, "/items/1/lab");
        assert_eq!(e.errors[0].code, FieldCode::UnknownField);

        let e = err(r#"{"items":[]}"#);
        assert_eq!(
            (e.errors[0].pointer.as_str(), e.errors[0].code),
            ("/title", FieldCode::Required)
        );

        let e = err(r#"{"title":7}"#);
        assert_eq!(
            (e.errors[0].pointer.as_str(), e.errors[0].code),
            ("/title", FieldCode::InvalidFormat)
        );

        let e = err(r#"{"title":"a","amount_nano":1.5}"#);
        assert_eq!(
            (e.errors[0].pointer.as_str(), e.errors[0].code),
            ("/amount_nano", FieldCode::InvalidFormat)
        );

        let e = err(r#"{"title":"a","amount_nano":"99999999999999999999"}"#);
        assert_eq!(e.errors[0].code, FieldCode::OutOfRange);
    }

    #[test]
    fn pointers_escape_tilde_and_slash() {
        assert_eq!(escape("a/b~c"), "a~1b~0c");
    }

    #[test]
    fn page_defaults_and_bounds() {
        assert_eq!(
            Page::parse(None).unwrap(),
            Page {
                limit: 50,
                after: None
            }
        );
        let p = Page::parse(Some("limit=200&after=abc&status=queued")).unwrap();
        assert_eq!((p.limit, p.after.as_deref()), (200, Some("abc")));
        for bad in ["limit=0", "limit=201", "limit=-1", "limit=x", "limit="] {
            let e = Page::parse(Some(bad)).unwrap_err();
            assert_eq!(e.status, 422, "{bad}");
            assert_eq!(e.errors[0].pointer, "limit");
        }
    }

    #[test]
    fn accept_negotiation() {
        assert!(accepts_json(None, &[]));
        assert!(accepts_json(Some("*/*"), &[]));
        assert!(accepts_json(Some("text/html, application/json;q=0.5"), &[]));
        assert!(accepts_json(Some("application/problem+json"), &[]));
        assert!(!accepts_json(Some("text/html"), &[]));
        assert!(!accepts_json(Some("application/json;q=0"), &[]));
        assert!(accepts_json(
            Some("text/event-stream"),
            &["text/event-stream"]
        ));
    }
}
