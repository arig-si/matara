//! ID token claim checks (ADR-0008, SPEC §7.1) and the role map. Pure: no I/O, no provider names.

use crate::domain::principal::Role;
use serde_json::{Map, Value};

/// Why an ID token or a provider answer is refused. The text is for the log, never for the page.
#[derive(Debug, thiserror::Error)]
pub enum OidcError {
    #[error("the provider is not available: {0}")]
    Unavailable(String),
    #[error("the provider refused the request: {0}")]
    Refused(String),
    #[error("invalid ID token: {0}")]
    Invalid(String),
}

fn invalid(why: impl Into<String>) -> OidcError {
    OidcError::Invalid(why.into())
}

/// The verified claims of an ID token.
#[derive(Debug, Clone)]
pub struct IdClaims {
    pub subject: String,
    pub sid: Option<String>,
    pub name: Option<String>,
    pub preferred_username: Option<String>,
    pub email: Option<String>,
    pub raw: Map<String, Value>,
}

pub struct Expect<'a> {
    pub issuer: &'a str,
    pub client_id: &'a str,
    /// `None` on a refresh (the nonce is not required then).
    pub nonce: Option<&'a str>,
    pub now: i64,
    pub skew: i64,
}

fn text(m: &Map<String, Value>, k: &str) -> Option<String> {
    m.get(k)
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
}

/// The checks after the signature: `iss` byte for byte, `aud` contains the client id, `azp` equals it when there
/// are several audiences (and when present at all), `exp` and `iat` within the skew, `nonce`, a usable `sub`.
pub fn check(raw: Map<String, Value>, e: &Expect<'_>) -> Result<IdClaims, OidcError> {
    if raw.get("iss").and_then(Value::as_str) != Some(e.issuer) {
        return Err(invalid("iss"));
    }
    let auds: Vec<&str> = match raw.get("aud") {
        Some(Value::String(s)) => vec![s.as_str()],
        Some(Value::Array(a)) => a.iter().filter_map(Value::as_str).collect(),
        _ => return Err(invalid("aud missing")),
    };
    if !auds.contains(&e.client_id) {
        return Err(invalid("aud"));
    }
    match raw.get("azp") {
        Some(Value::String(a)) if a == e.client_id => {}
        None if auds.len() == 1 => {}
        _ => return Err(invalid("azp")),
    }
    let exp = raw
        .get("exp")
        .and_then(Value::as_i64)
        .ok_or_else(|| invalid("exp missing"))?;
    if exp <= e.now - e.skew {
        return Err(invalid("expired"));
    }
    let iat = raw
        .get("iat")
        .and_then(Value::as_i64)
        .ok_or_else(|| invalid("iat missing"))?;
    if iat > e.now + e.skew {
        return Err(invalid("iat in the future"));
    }
    if let Some(want) = e.nonce
        && raw.get("nonce").and_then(Value::as_str) != Some(want)
    {
        return Err(invalid("nonce"));
    }
    let subject = text(&raw, "sub").ok_or_else(|| invalid("sub missing"))?;
    if subject.chars().count() > 255 {
        return Err(invalid("sub too long"));
    }
    Ok(IdClaims {
        sid: text(&raw, "sid"),
        name: text(&raw, "name"),
        preferred_username: text(&raw, "preferred_username"),
        email: text(&raw, "email"),
        subject,
        raw,
    })
}

/// The role the role map gives these claims: the highest mapped value of the role claim, else `default`.
/// `None` when no role claim is configured (the role is not managed by the provider then).
pub fn mapped_role(
    claims: &IdClaims,
    role_claim: Option<&str>,
    role_map: &[(String, Role)],
    default: Role,
) -> Option<Role> {
    let claim = role_claim?;
    let values: Vec<&str> = match claims.raw.get(claim) {
        Some(Value::String(s)) => vec![s.as_str()],
        Some(Value::Array(a)) => a.iter().filter_map(Value::as_str).collect(),
        _ => Vec::new(),
    };
    Some(
        values
            .iter()
            .filter_map(|v| role_map.iter().find(|(k, _)| k == v).map(|(_, r)| *r))
            .max()
            .unwrap_or(default),
    )
}

/// `name` claim, else `preferred_username`, else `sub`, cut to the name limit.
pub fn display_name(claims: &IdClaims) -> String {
    let n = claims
        .name
        .clone()
        .or_else(|| claims.preferred_username.clone())
        .unwrap_or_else(|| claims.subject.clone());
    n.chars().take(crate::domain::text::NAME_MAX).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn base() -> Map<String, Value> {
        json!({"iss": "https://i", "sub": "s", "aud": "c", "exp": 1000, "iat": 900, "nonce": "n"})
            .as_object()
            .unwrap()
            .clone()
    }
    fn expect() -> Expect<'static> {
        Expect {
            issuer: "https://i",
            client_id: "c",
            nonce: Some("n"),
            now: 950,
            skew: 60,
        }
    }
    fn with(k: &str, v: Value) -> Map<String, Value> {
        let mut m = base();
        if v.is_null() {
            m.remove(k);
        } else {
            m.insert(k.into(), v);
        }
        m
    }

    #[test]
    fn a_good_token_passes_and_each_defect_fails() {
        assert!(check(base(), &expect()).is_ok());
        for (k, v) in [
            ("iss", json!("https://j")),
            ("iss", json!("https://i/")),
            ("aud", json!("d")),
            ("aud", json!(["c", "d"])),
            ("aud", Value::Null),
            ("azp", json!("d")),
            ("nonce", json!("x")),
            ("nonce", Value::Null),
            ("exp", json!(800)),
            ("iat", json!(2000)),
            ("exp", Value::Null),
            ("iat", Value::Null),
            ("sub", Value::Null),
            ("sub", json!("")),
        ] {
            assert!(check(with(k, v.clone()), &expect()).is_err(), "{k}={v}");
        }
        let mut m = with("aud", json!(["c", "d"]));
        m.insert("azp".into(), json!("c"));
        assert!(check(m, &expect()).is_ok());
    }

    #[test]
    fn skew_and_refresh_nonce() {
        assert!(
            check(with("exp", json!(900)), &expect()).is_ok(),
            "within the skew"
        );
        let mut e = expect();
        e.nonce = None;
        assert!(check(with("nonce", Value::Null), &e).is_ok());
    }

    #[test]
    fn role_map_takes_the_highest_and_falls_back() {
        let map = vec![
            ("staff".to_owned(), Role::Member),
            ("ops".to_owned(), Role::Admin),
        ];
        let mut m = base();
        m.insert("roles".into(), json!(["staff", "ops", "x"]));
        let c = check(m, &expect()).unwrap();
        assert_eq!(
            mapped_role(&c, Some("roles"), &map, Role::Viewer),
            Some(Role::Admin)
        );
        assert_eq!(
            mapped_role(&c, Some("other"), &map, Role::Viewer),
            Some(Role::Viewer)
        );
        assert_eq!(mapped_role(&c, None, &map, Role::Viewer), None);
    }
}
