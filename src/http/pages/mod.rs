//! The server-side pages (SPEC §7): askama templates, Session cookies, CSRF and Origin checks, security
//! headers, error pages and content negotiation. Cookies apply here only; `/rest/v1` never reads them.

mod account;
mod auth;
mod errors;
pub mod session;

pub use errors::{PageError, negotiate};
pub use session::{OptionalSession, PageSession, RequiredSession, session_layer};

use super::AppState;
use crate::app::sessions::Ctx;
use askama::Template;
use axum::{
    Router,
    body::Bytes,
    http::{HeaderMap, HeaderValue, StatusCode, header},
    middleware,
    response::{IntoResponse, Redirect, Response},
    routing::{get, post},
};

pub fn router(state: &AppState) -> Router<AppState> {
    Router::new()
        .route("/auth/sign-in", get(auth::sign_in_page).post(auth::sign_in))
        .route("/auth/sign-out", post(auth::sign_out))
        .route("/auth/signed-out", get(auth::signed_out))
        .route("/auth/oidc/start", get(auth::oidc_start))
        .route("/auth/oidc/callback", get(auth::oidc_callback))
        .route("/account", get(account::account))
        .route("/account/tokens/new", get(account::token_new))
        .route("/account/tokens", post(account::token_create))
        .route("/account/tokens/{id}/revoke", post(account::token_revoke))
        .layer(middleware::from_fn_with_state(state.clone(), session_layer))
        // assets need no Session (and no database)
        .route("/assets/{*path}", get(super::assets::serve))
}

/// What every page template needs.
pub struct Ui {
    pub css: String,
    pub js: String,
    pub signed_in: bool,
    /// The CSRF token of the page's forms.
    pub csrf: String,
}

impl Ui {
    pub fn new(signed_in: bool, csrf: String) -> Ui {
        Ui {
            css: super::assets::url("matara.css"),
            js: super::assets::url("copy.js"),
            signed_in,
            csrf,
        }
    }
}

pub fn ctx(state: &AppState) -> Ctx<'_> {
    Ctx {
        pool: &state.pool,
        keys: &state.keys,
        config: &state.config,
        oidc: state.oidc.as_deref(),
    }
}

/// An HTML response from a template.
pub fn html<T: Template>(status: StatusCode, t: &T) -> Response {
    match t.render() {
        Ok(body) => (
            status,
            [(
                header::CONTENT_TYPE,
                HeaderValue::from_static("text/html; charset=utf-8"),
            )],
            body,
        )
            .into_response(),
        Err(e) => {
            tracing::error!(error = %e, "template failed");
            PageError::internal().into_response()
        }
    }
}

pub fn see_other(to: &str) -> Response {
    Redirect::to(to).into_response()
}

/// A same-origin path (`/x`, not `//x`, no backslash or control characters), else `None`.
pub fn safe_return_to(v: &str) -> Option<&str> {
    let ok = v.starts_with('/')
        && !v.starts_with("//")
        && !v.contains('\\')
        && !v.chars().any(char::is_control)
        && v.len() <= 2048;
    ok.then_some(v)
}

/// `Origin` must be present and equal the origin of `MATARA_BASE_URL` (SPEC §7.1).
pub fn origin_ok(headers: &HeaderMap, base_url: &str) -> bool {
    headers
        .get(header::ORIGIN)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|o| o == base_url.trim_end_matches('/'))
}

/// A urlencoded form body as ordered pairs.
pub struct Form(pub Vec<(String, String)>);

impl Form {
    pub fn parse(body: &Bytes) -> Form {
        Form(serde_urlencoded::from_bytes(body).unwrap_or_default())
    }
    pub fn get(&self, name: &str) -> &str {
        self.0
            .iter()
            .find(|(k, _)| k == name)
            .map_or("", |(_, v)| v.as_str())
    }
    pub fn all(&self, name: &str) -> Vec<&str> {
        self.0
            .iter()
            .filter(|(k, _)| k == name)
            .map(|(_, v)| v.as_str())
            .collect()
    }
}

/// `Set-Cookie` lines (SPEC §7.1): `HttpOnly; Secure; SameSite=Lax; Path=/`.
pub fn cookie(name: &str, value: &str, max_age_secs: i64) -> HeaderValue {
    HeaderValue::from_str(&format!(
        "{name}={value}; Path=/; Max-Age={}; HttpOnly; Secure; SameSite=Lax",
        max_age_secs.max(0)
    ))
    .expect("cookie values are base64url")
}

pub fn encode_query(v: &str) -> String {
    serde_urlencoded::to_string([("", v)])
        .unwrap_or_default()
        .trim_start_matches('=')
        .to_owned()
}
