//! The Session layer of the page routes: cookies to Session (refreshing and rotating inline), new cookies
//! on the way out, and the extractor of handlers that need a Session.

use super::{AppState, PageError, cookie, ctx, encode_query, see_other};
use crate::app::sessions::{self, Authenticated, Issued, Resolution};
use axum::{
    extract::{FromRequestParts, Request, State},
    http::{HeaderMap, header, request::Parts},
    middleware::Next,
    response::{IntoResponse, Response},
};
use std::sync::Arc;
use time::OffsetDateTime;

pub const ACCESS: &str = "__Host-matara_access";
pub const REFRESH: &str = "__Host-matara_refresh";
/// Holds the `state` of the login attempt this browser started.
pub const OIDC_STATE: &str = "__Host-matara_oidc";
pub const PRESESSION: &str = "__Host-matara_presession";

/// The live Session of the request, if any (a request extension set by `session_layer`).
#[derive(Clone)]
pub struct PageSession {
    pub auth: Option<Arc<Authenticated>>,
    /// The provider is down for the refresh this Session needs: pages that need the Session answer 503,
    /// the others (sign-in, sign-out) work.
    pub provider_down: bool,
}

pub fn cookie_value<'a>(headers: &'a HeaderMap, name: &str) -> Option<&'a str> {
    headers
        .get_all(header::COOKIE)
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|v| v.split(';'))
        .filter_map(|c| c.trim().split_once('='))
        .find(|(k, _)| *k == name)
        .map(|(_, v)| v)
}

/// Append the Session cookies of a new or rotated Session.
pub fn set_session_cookies(resp: &mut Response, issued: &Issued, now: OffsetDateTime) {
    let h = resp.headers_mut();
    h.append(
        header::SET_COOKIE,
        cookie(
            ACCESS,
            &issued.access,
            (issued.access_expires_at - now).whole_seconds(),
        ),
    );
    h.append(
        header::SET_COOKIE,
        cookie(
            REFRESH,
            &issued.refresh,
            (issued.absolute_expires_at - now).whole_seconds(),
        ),
    );
}

pub fn clear_session_cookies(resp: &mut Response) {
    let h = resp.headers_mut();
    h.append(header::SET_COOKIE, cookie(ACCESS, "", 0));
    h.append(header::SET_COOKIE, cookie(REFRESH, "", 0));
}

fn sets_session_cookie(resp: &Response) -> bool {
    resp.headers().get_all(header::SET_COOKIE).iter().any(|v| {
        v.to_str()
            .is_ok_and(|s| s.starts_with(&format!("{ACCESS}=")))
    })
}

pub async fn session_layer(
    State(state): State<AppState>,
    mut req: Request,
    next: Next,
) -> Response {
    let now = OffsetDateTime::now_utc();
    let (access, refresh) = (
        cookie_value(req.headers(), ACCESS).map(str::to_owned),
        cookie_value(req.headers(), REFRESH).map(str::to_owned),
    );
    let resolution = if access.is_none() && refresh.is_none() {
        Resolution::Anonymous { clear: false }
    } else {
        match sessions::resolve(&ctx(&state), access.as_deref(), refresh.as_deref(), now).await {
            Ok(r) => r,
            Err(e) => {
                tracing::error!(error = ?e.detail, "session lookup failed");
                return PageError::internal().into_response();
            }
        }
    };
    match resolution {
        Resolution::Unavailable(auth) => {
            req.extensions_mut().insert(PageSession {
                auth: Some(Arc::new(*auth)),
                provider_down: true,
            });
            next.run(req).await
        }
        Resolution::Valid { auth, issued } => {
            req.extensions_mut().insert(PageSession {
                auth: Some(Arc::new(*auth)),
                provider_down: false,
            });
            let mut resp = next.run(req).await;
            if let Some(i) = issued
                && !sets_session_cookie(&resp)
            {
                set_session_cookies(&mut resp, &i, now);
            }
            resp
        }
        Resolution::Anonymous { clear } => {
            req.extensions_mut().insert(PageSession {
                auth: None,
                provider_down: false,
            });
            let mut resp = next.run(req).await;
            if clear && !sets_session_cookie(&resp) {
                clear_session_cookies(&mut resp);
            }
            resp
        }
    }
}

/// A handler that needs a Session; without one the browser goes to sign-in and back.
pub struct RequiredSession(pub Arc<Authenticated>);

impl FromRequestParts<AppState> for RequiredSession {
    type Rejection = Response;

    async fn from_request_parts(parts: &mut Parts, _: &AppState) -> Result<Self, Response> {
        match parts.extensions.get::<PageSession>() {
            Some(PageSession {
                auth: Some(_),
                provider_down: true,
            }) => Err(PageError::unavailable().into_response()),
            Some(PageSession { auth: Some(a), .. }) => Ok(RequiredSession(a.clone())),
            _ => {
                let back = parts
                    .uri
                    .path_and_query()
                    .map_or("/account", |p| p.as_str());
                Err(see_other(&format!(
                    "/auth/sign-in?return_to={}",
                    encode_query(back)
                )))
            }
        }
    }
}

/// The Session of the request, if there is one.
pub struct OptionalSession(pub Option<Arc<Authenticated>>);

impl FromRequestParts<AppState> for OptionalSession {
    type Rejection = std::convert::Infallible;

    async fn from_request_parts(parts: &mut Parts, _: &AppState) -> Result<Self, Self::Rejection> {
        Ok(OptionalSession(
            parts
                .extensions
                .get::<PageSession>()
                .filter(|p| !p.provider_down)
                .and_then(|p| p.auth.clone()),
        ))
    }
}
