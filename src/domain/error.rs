//! Error vocabulary shared by every layer: the closed list of Problem codes (SPEC §1.3) and field errors.
//! Rendering to HTTP lives in `http::problem`.

use std::fmt;

/// The closed list of error codes (SPEC §1.3).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Code {
    InvalidBody,
    InvalidCursor,
    IdempotencyKeyRequired,
    WebsocketUpgradeRequired,
    Unauthorized,
    Forbidden,
    NotFound,
    MethodNotAllowed,
    NotAcceptable,
    InvalidState,
    RevisionFrozen,
    Conflict,
    PayloadTooLarge,
    UnsupportedMediaType,
    InvalidField,
    IdempotencyKeyReused,
    InternalError,
    Unavailable,
}

impl Code {
    pub const ALL: [Code; 18] = [
        Code::InvalidBody,
        Code::InvalidCursor,
        Code::IdempotencyKeyRequired,
        Code::WebsocketUpgradeRequired,
        Code::Unauthorized,
        Code::Forbidden,
        Code::NotFound,
        Code::MethodNotAllowed,
        Code::NotAcceptable,
        Code::InvalidState,
        Code::RevisionFrozen,
        Code::Conflict,
        Code::PayloadTooLarge,
        Code::UnsupportedMediaType,
        Code::InvalidField,
        Code::IdempotencyKeyReused,
        Code::InternalError,
        Code::Unavailable,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Code::InvalidBody => "invalid_body",
            Code::InvalidCursor => "invalid_cursor",
            Code::IdempotencyKeyRequired => "idempotency_key_required",
            Code::WebsocketUpgradeRequired => "websocket_upgrade_required",
            Code::Unauthorized => "unauthorized",
            Code::Forbidden => "forbidden",
            Code::NotFound => "not_found",
            Code::MethodNotAllowed => "method_not_allowed",
            Code::NotAcceptable => "not_acceptable",
            Code::InvalidState => "invalid_state",
            Code::RevisionFrozen => "revision_frozen",
            Code::Conflict => "conflict",
            Code::PayloadTooLarge => "payload_too_large",
            Code::UnsupportedMediaType => "unsupported_media_type",
            Code::InvalidField => "invalid_field",
            Code::IdempotencyKeyReused => "idempotency_key_reused",
            Code::InternalError => "internal_error",
            Code::Unavailable => "unavailable",
        }
    }

    pub fn status(self) -> u16 {
        match self {
            Code::InvalidBody
            | Code::InvalidCursor
            | Code::IdempotencyKeyRequired
            | Code::WebsocketUpgradeRequired => 400,
            Code::Unauthorized => 401,
            Code::Forbidden => 403,
            Code::NotFound => 404,
            Code::MethodNotAllowed => 405,
            Code::NotAcceptable => 406,
            Code::InvalidState | Code::RevisionFrozen | Code::Conflict => 409,
            Code::PayloadTooLarge => 413,
            Code::UnsupportedMediaType => 415,
            Code::InvalidField | Code::IdempotencyKeyReused => 422,
            Code::InternalError => 500,
            Code::Unavailable => 503,
        }
    }

    /// Short human title of the Problem.
    pub fn title(self) -> &'static str {
        match self {
            Code::InvalidBody => "Invalid request body",
            Code::InvalidCursor => "Invalid cursor",
            Code::IdempotencyKeyRequired => "Idempotency-Key required",
            Code::WebsocketUpgradeRequired => "WebSocket upgrade required",
            Code::Unauthorized => "Unauthorized",
            Code::Forbidden => "Forbidden",
            Code::NotFound => "Not found",
            Code::MethodNotAllowed => "Method not allowed",
            Code::NotAcceptable => "Not acceptable",
            Code::InvalidState => "Invalid state",
            Code::RevisionFrozen => "Floor Revision is frozen",
            Code::Conflict => "Conflict",
            Code::PayloadTooLarge => "Payload too large",
            Code::UnsupportedMediaType => "Unsupported media type",
            Code::InvalidField => "Invalid field",
            Code::IdempotencyKeyReused => "Idempotency-Key reused",
            Code::InternalError => "Internal error",
            Code::Unavailable => "Service unavailable",
        }
    }

    /// The code for a status some layer produced outside our handlers. Statuses the closed list does not know
    /// become the nearest listed code: other 4xx are `invalid_body`, anything else `internal_error`.
    pub fn from_status(status: u16) -> Code {
        match status {
            401 => Code::Unauthorized,
            403 => Code::Forbidden,
            404 => Code::NotFound,
            405 => Code::MethodNotAllowed,
            406 => Code::NotAcceptable,
            409 => Code::Conflict,
            413 => Code::PayloadTooLarge,
            415 => Code::UnsupportedMediaType,
            422 => Code::InvalidField,
            503 => Code::Unavailable,
            400..=499 => Code::InvalidBody,
            _ => Code::InternalError,
        }
    }
}

impl fmt::Display for Code {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// Sub-codes of `invalid_field` (SPEC §1.3).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum FieldCode {
    Required,
    TooLong,
    InvalidFormat,
    OutOfRange,
    UnknownField,
    NotAllowed,
    InvalidReference,
    ScopeExceedsHolder,
}

impl FieldCode {
    pub const ALL: [FieldCode; 8] = [
        FieldCode::Required,
        FieldCode::TooLong,
        FieldCode::InvalidFormat,
        FieldCode::OutOfRange,
        FieldCode::UnknownField,
        FieldCode::NotAllowed,
        FieldCode::InvalidReference,
        FieldCode::ScopeExceedsHolder,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            FieldCode::Required => "required",
            FieldCode::TooLong => "too_long",
            FieldCode::InvalidFormat => "invalid_format",
            FieldCode::OutOfRange => "out_of_range",
            FieldCode::UnknownField => "unknown_field",
            FieldCode::NotAllowed => "not_allowed",
            FieldCode::InvalidReference => "invalid_reference",
            FieldCode::ScopeExceedsHolder => "scope_exceeds_holder",
        }
    }
}

/// One entry of a Problem's `errors[]`. `pointer` is a JSON Pointer, or a query/header parameter name.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FieldError {
    pub pointer: String,
    pub code: FieldCode,
    pub detail: String,
    pub limit: Option<usize>,
}

impl FieldError {
    pub fn new(pointer: impl Into<String>, code: FieldCode, detail: impl Into<String>) -> Self {
        FieldError {
            pointer: pointer.into(),
            code,
            detail: detail.into(),
            limit: None,
        }
    }

    pub fn required(pointer: &str, field: &str) -> Self {
        Self::new(pointer, FieldCode::Required, format!("{field} is required"))
    }

    pub fn too_long(pointer: &str, field: &str, limit: usize) -> Self {
        FieldError {
            limit: Some(limit),
            ..Self::new(
                pointer,
                FieldCode::TooLong,
                format!("{field} must be at most {limit} characters"),
            )
        }
    }

    pub fn invalid_format(pointer: &str, detail: impl Into<String>) -> Self {
        Self::new(pointer, FieldCode::InvalidFormat, detail)
    }

    pub fn out_of_range(pointer: &str, detail: impl Into<String>) -> Self {
        Self::new(pointer, FieldCode::OutOfRange, detail)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_code_has_a_distinct_name_and_a_known_status() {
        let mut names: Vec<_> = Code::ALL.iter().map(|c| c.as_str()).collect();
        names.sort_unstable();
        names.dedup();
        assert_eq!(names.len(), Code::ALL.len());
        for c in Code::ALL {
            assert!((400..600).contains(&c.status()), "{c}");
        }
    }

    #[test]
    fn statuses_match_spec_table() {
        assert_eq!(Code::InvalidCursor.status(), 400);
        assert_eq!(Code::IdempotencyKeyReused.status(), 422);
        assert_eq!(Code::PayloadTooLarge.status(), 413);
        assert_eq!(Code::RevisionFrozen.status(), 409);
        assert_eq!(Code::Unavailable.status(), 503);
    }
}
