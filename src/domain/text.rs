//! Text limits (SPEC §1.2, counted in Unicode code points, never truncated) and the Station/Group `Key`.

use super::error::FieldError;

pub const TITLE_MAX: usize = 1_000;
pub const LONG_TEXT_MAX: usize = 100_000;
pub const NAME_MAX: usize = 200;
pub const KEY_MAX: usize = 64;
pub const URL_MAX: usize = 2_048;
pub const EMAIL_MAX: usize = 320;
pub const IDEMPOTENCY_KEY_MAX: usize = 255;
pub const MAX_ATTACHMENTS_PER_CALL: usize = 100;

/// Code points, not bytes.
pub fn char_len(s: &str) -> usize {
    s.chars().count()
}

/// A required text: non-empty (whitespace is content, no trimming) and at most `max` code points.
pub fn required(pointer: &str, field: &str, value: &str, max: usize) -> Result<(), FieldError> {
    if value.is_empty() {
        return Err(FieldError::required(pointer, field));
    }
    optional(pointer, field, value, max)
}

/// An optional text that is present: at most `max` code points (empty is allowed).
pub fn optional(pointer: &str, field: &str, value: &str, max: usize) -> Result<(), FieldError> {
    if char_len(value) > max {
        return Err(FieldError::too_long(pointer, field, max));
    }
    Ok(())
}

/// A Station or Station Group key: `^[a-z][a-z0-9-]*$`, 1 to 64 characters.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Key(String);

impl Key {
    pub fn parse(pointer: &str, field: &str, value: &str) -> Result<Key, FieldError> {
        if value.is_empty() {
            return Err(FieldError::required(pointer, field));
        }
        if char_len(value) > KEY_MAX {
            return Err(FieldError::too_long(pointer, field, KEY_MAX));
        }
        let mut bytes = value.bytes();
        let first_ok = bytes.next().is_some_and(|b| b.is_ascii_lowercase());
        let rest_ok = bytes.all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-');
        if first_ok && rest_ok {
            Ok(Key(value.to_owned()))
        } else {
            Err(FieldError::invalid_format(
                pointer,
                format!("{field} must match ^[a-z][a-z0-9-]*$"),
            ))
        }
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// An absolute `http` or `https` URL of at most 2,048 code points (Attachment URL, OIDC issuer rules differ).
pub fn http_url(pointer: &str, field: &str, value: &str) -> Result<(), FieldError> {
    required(pointer, field, value, URL_MAX)?;
    let rest = value
        .strip_prefix("https://")
        .or_else(|| value.strip_prefix("http://"));
    match rest {
        Some(r)
            if !r.is_empty() && !r.starts_with('/') && !value.chars().any(char::is_whitespace) =>
        {
            Ok(())
        }
        _ => Err(FieldError::invalid_format(
            pointer,
            format!("{field} must be an absolute http or https URL"),
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::error::FieldCode;

    #[test]
    fn limits_count_code_points_not_bytes() {
        let s = "é".repeat(200);
        assert!(optional("/name", "name", &s, NAME_MAX).is_ok());
        let s = "é".repeat(201);
        let e = optional("/name", "name", &s, NAME_MAX).unwrap_err();
        assert_eq!(e.code, FieldCode::TooLong);
        assert_eq!(e.limit, Some(200));
        assert_eq!(e.detail, "name must be at most 200 characters");
    }

    #[test]
    fn required_rejects_empty_but_not_whitespace() {
        assert_eq!(
            required("/t", "title", "", 10).unwrap_err().code,
            FieldCode::Required
        );
        assert!(required("/t", "title", "  ", 10).is_ok());
    }

    #[test]
    fn key_pattern() {
        for ok in ["a", "station-1", "a0-b"] {
            assert!(Key::parse("/key", "key", ok).is_ok(), "{ok}");
        }
        for bad in ["", "A", "1a", "-a", "a_b", "a b", "ä"] {
            assert!(Key::parse("/key", "key", bad).is_err(), "{bad}");
        }
        assert!(Key::parse("/key", "key", &"a".repeat(64)).is_ok());
        assert_eq!(
            Key::parse("/key", "key", &"a".repeat(65)).unwrap_err().code,
            FieldCode::TooLong
        );
    }

    #[test]
    fn urls_are_absolute_http() {
        assert!(http_url("/u", "url", "https://example.com/x").is_ok());
        assert!(http_url("/u", "url", "http://example.com").is_ok());
        for bad in [
            "ftp://x",
            "example.com",
            "https://",
            "/x",
            "https:///x",
            "https://a b",
        ] {
            assert!(http_url("/u", "url", bad).is_err(), "{bad}");
        }
    }
}
