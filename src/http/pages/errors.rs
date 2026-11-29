//! Error pages, the "wrong place" page, content negotiation between HTML and Problems, and the security
//! headers of every HTML response (SPEC §7.1 to §7.3).

use super::{AppState, Ui, html};
use crate::{domain::error::Code, http::problem::ApiError};
use askama::Template;
use axum::{
    extract::{Request, State},
    http::{HeaderName, HeaderValue, Method, StatusCode, header},
    middleware::Next,
    response::{IntoResponse, Response},
};

#[derive(Template)]
#[template(path = "error.html")]
struct ErrorPage {
    ui: Ui,
    status: u16,
    title: &'static str,
    message: String,
}

#[derive(Template)]
#[template(path = "wrong_place.html")]
struct WrongPlace {
    ui: Ui,
}

/// An error on a page route. Never a stack trace, never a detail of the cause.
#[derive(Debug)]
pub struct PageError {
    pub status: StatusCode,
    pub message: String,
}

impl PageError {
    pub fn new(status: StatusCode, message: impl Into<String>) -> Self {
        PageError {
            status,
            message: message.into(),
        }
    }
    pub fn bad_request(m: impl Into<String>) -> Self {
        Self::new(StatusCode::BAD_REQUEST, m)
    }
    pub fn forbidden(m: impl Into<String>) -> Self {
        Self::new(StatusCode::FORBIDDEN, m)
    }
    pub fn not_found() -> Self {
        Self::new(StatusCode::NOT_FOUND, "There is nothing at this address.")
    }
    pub fn internal() -> Self {
        Self::new(
            StatusCode::INTERNAL_SERVER_ERROR,
            "Something went wrong on our side. Try again later.",
        )
    }
    pub fn unavailable() -> Self {
        Self::new(
            StatusCode::SERVICE_UNAVAILABLE,
            "The service is not available right now. Try again shortly.",
        )
    }
    /// A use case's error shown as a page.
    pub fn from_api(e: &ApiError) -> Self {
        let status = StatusCode::from_u16(e.status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
        if status.is_server_error() {
            return Self::internal();
        }
        let detail = if e.errors.is_empty() {
            e.detail.clone()
        } else {
            e.errors
                .iter()
                .map(|f| f.detail.as_str())
                .collect::<Vec<_>>()
                .join(" ")
        };
        Self::new(status, detail)
    }
}

fn title(status: StatusCode) -> &'static str {
    match status.as_u16() {
        400 => "Bad request",
        401 => "Sign in required",
        403 => "Not allowed",
        404 => "Not found",
        409 => "Conflict",
        422 => "Check your input",
        429 => "Too many attempts",
        503 => "Unavailable",
        _ => "Something went wrong",
    }
}

impl IntoResponse for PageError {
    fn into_response(self) -> Response {
        html(
            self.status,
            &ErrorPage {
                ui: Ui::new(false, String::new()),
                status: self.status.as_u16(),
                title: title(self.status),
                message: self.message,
            },
        )
    }
}

/// `true` when the highest-quality range of `Accept` is `text/html` (browsers), not JSON or a wildcard.
pub fn prefers(accept: Option<&str>, media: &[&str]) -> bool {
    let mut best: Option<(f32, usize, String)> = None;
    for (i, range) in accept.unwrap_or("").split(',').enumerate() {
        let mut parts = range.split(';');
        let m = parts.next().unwrap_or("").trim().to_ascii_lowercase();
        let q = parts
            .filter_map(|p| {
                p.trim()
                    .strip_prefix("q=")
                    .and_then(|q| q.trim().parse::<f32>().ok())
            })
            .next_back()
            .unwrap_or(1.0);
        if m.is_empty() || q <= 0.0 {
            continue;
        }
        if best.as_ref().is_none_or(|(bq, _, _)| q > *bq) {
            best = Some((q, i, m));
        }
    }
    best.is_some_and(|(_, _, m)| media.contains(&m.as_str()))
}

const HTML: [&str; 2] = ["text/html", "application/xhtml+xml"];
const JSON: [&str; 2] = ["application/json", "application/problem+json"];

fn content_type_is_html(resp: &Response) -> bool {
    resp.headers()
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|c| c.starts_with("text/html"))
}

/// Content negotiation and security headers, outside every route:
/// - browsers opening `/`, `/rest/v1`, `/rest/v1/` or `/websocket/v1` get the "wrong place" page;
/// - an unknown path gets an HTML 404 for a browser (never under the API prefixes);
/// - an error page goes out as a Problem when `Accept` prefers JSON;
/// - every HTML response carries the CSP, `nosniff` and `Referrer-Policy`.
pub async fn negotiate(State(state): State<AppState>, req: Request, next: Next) -> Response {
    let accept = req
        .headers()
        .get(header::ACCEPT)
        .and_then(|v| v.to_str().ok())
        .map(str::to_owned);
    let (html_wanted, json_wanted) = (
        prefers(accept.as_deref(), &HTML),
        prefers(accept.as_deref(), &JSON),
    );
    let path = req.uri().path().to_owned();
    let upgrade = req.headers().contains_key(header::UPGRADE);
    let mut resp =
        if html_wanted && req.method() == Method::GET && wrong_place_path(&path, upgrade).is_some()
        {
            let status = wrong_place_path(&path, upgrade).unwrap_or(StatusCode::NOT_FOUND);
            html(
                status,
                &WrongPlace {
                    ui: Ui::new(false, String::new()),
                },
            )
        } else {
            let resp = next.run(req).await;
            let api = path.starts_with("/rest/") || path.starts_with("/websocket/");
            if html_wanted
                && !api
                && resp.status() == StatusCode::NOT_FOUND
                && !content_type_is_html(&resp)
            {
                PageError::not_found().into_response()
            } else if json_wanted
                && content_type_is_html(&resp)
                && resp.status().is_client_error() | resp.status().is_server_error()
            {
                let code = Code::from_status(resp.status().as_u16());
                ApiError::new(code, code.title()).into_response()
            } else {
                resp
            }
        };
    if content_type_is_html(&resp) {
        security_headers(&state, &mut resp);
    }
    resp
}

/// The status of the wrong-place page for a path, or `None` when the path is not one.
fn wrong_place_path(path: &str, upgrade: bool) -> Option<StatusCode> {
    match path {
        "/" => Some(StatusCode::OK),
        "/rest/v1" | "/rest/v1/" => Some(StatusCode::NOT_FOUND),
        "/websocket/v1" if !upgrade => Some(StatusCode::NOT_FOUND),
        _ => None,
    }
}

fn origin(url: &str) -> String {
    let rest = url.split_once("://").map_or(url, |(_, r)| r);
    let scheme = url.split_once("://").map_or("https", |(s, _)| s);
    format!("{scheme}://{}", rest.split('/').next().unwrap_or(""))
}

fn security_headers(state: &AppState, resp: &mut Response) {
    let mut form_action = String::from("'self'");
    if let Some(o) = &state.config.oidc {
        let mut origins = vec![origin(&o.issuer)];
        if let Some(p) = &state.oidc {
            origins.extend(p.provider_origins());
        }
        origins.dedup();
        for origin in origins {
            if !form_action.contains(&origin) {
                form_action.push(' ');
                form_action.push_str(&origin);
            }
        }
    }
    let csp = format!("default-src 'self'; frame-ancestors 'none'; form-action {form_action}");
    let h = resp.headers_mut();
    if let Ok(v) = HeaderValue::from_str(&csp) {
        h.insert(HeaderName::from_static("content-security-policy"), v);
    }
    h.insert(
        HeaderName::from_static("x-content-type-options"),
        HeaderValue::from_static("nosniff"),
    );
    h.insert(
        HeaderName::from_static("referrer-policy"),
        HeaderValue::from_static("same-origin"),
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accept_preference() {
        let browser = Some("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8");
        assert!(prefers(browser, &HTML) && !prefers(browser, &JSON));
        assert!(prefers(Some("application/json"), &JSON));
        assert!(!prefers(Some("*/*"), &HTML) && !prefers(None, &HTML));
        assert!(prefers(Some("application/json, text/html;q=0.5"), &JSON));
        assert!(!prefers(Some("text/html;q=0"), &HTML));
    }

    #[test]
    fn wrong_place_paths() {
        assert_eq!(wrong_place_path("/", false), Some(StatusCode::OK));
        assert_eq!(
            wrong_place_path("/rest/v1/", false),
            Some(StatusCode::NOT_FOUND)
        );
        assert_eq!(wrong_place_path("/websocket/v1", true), None);
        assert_eq!(wrong_place_path("/rest/v1/me", false), None);
    }
}
