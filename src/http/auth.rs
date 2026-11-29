//! Authentication of REST requests (SPEC §1.6, domain §7.7): `Authorization: Bearer <API Token>` only.
//!
//! `Authed` is the first extractor of every REST handler except `GET /openapi.json`. It reads no cookie, ever, so
//! a Session cookie (alone or beside a bad token) is a `401` on `/rest/v1`.

use super::{AppState, problem::ApiError};
use crate::{app::auth, domain::principal::Principal};
use axum::{
    extract::FromRequestParts,
    http::{header, request::Parts},
};
use time::OffsetDateTime;

/// The authenticated Principal of the request.
#[derive(Debug, Clone)]
pub struct Authed(pub Principal);

impl FromRequestParts<AppState> for Authed {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, ApiError> {
        let token = bearer(parts).ok_or_else(ApiError::unauthorized)?;
        let principal =
            auth::authenticate_token(&state.pool, &state.keys, token, OffsetDateTime::now_utc())
                .await?;
        Ok(Authed(principal))
    }
}

/// The token of a well-formed `Authorization: Bearer <token>` header (scheme case-insensitive, one space).
fn bearer(parts: &Parts) -> Option<&str> {
    let value = parts.headers.get(header::AUTHORIZATION)?.to_str().ok()?;
    let (scheme, token) = value.split_once(' ')?;
    (scheme.eq_ignore_ascii_case("bearer") && !token.is_empty() && !token.contains(' '))
        .then_some(token)
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::http::Request;

    fn parts(auth: Option<&str>) -> Parts {
        let mut b = Request::builder().uri("/rest/v1/me");
        if let Some(a) = auth {
            b = b.header(header::AUTHORIZATION, a);
        }
        b.body(()).unwrap().into_parts().0
    }

    #[test]
    fn bearer_header_forms() {
        assert_eq!(bearer(&parts(Some("Bearer abc"))), Some("abc"));
        assert_eq!(bearer(&parts(Some("bearer abc"))), Some("abc"));
        assert_eq!(bearer(&parts(Some("Bearer"))), None);
        assert_eq!(bearer(&parts(Some("Bearer "))), None);
        assert_eq!(bearer(&parts(Some("Basic abc"))), None);
        assert_eq!(bearer(&parts(Some("Bearer a b"))), None);
        assert_eq!(bearer(&parts(None)), None);
    }

    #[test]
    fn a_cookie_is_not_a_credential() {
        let (p, ()) = Request::builder()
            .header(header::COOKIE, "__Host-matara_access=x")
            .body(())
            .unwrap()
            .into_parts();
        assert_eq!(bearer(&p), None);
    }
}
