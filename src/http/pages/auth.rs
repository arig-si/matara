//! Sign-in, sign-out, signed-out and the OIDC routes (SPEC §7.1).

use super::{
    Form, OptionalSession, PageError, PageSession, Ui, ctx, encode_query, html, origin_ok,
    safe_return_to, see_other,
    session::{OIDC_STATE, PRESESSION, clear_session_cookies, cookie_value, set_session_cookies},
};
use crate::{
    app::{
        oidc::{self, Completed, LoginError, Purpose},
        sessions::{self, PasswordSignIn},
    },
    http::AppState,
};
use askama::Template;
use axum::{
    body::Bytes,
    extract::{Extension, Query, State},
    http::{HeaderMap, StatusCode, header},
    response::{IntoResponse, Response},
};
use serde::Deserialize;
use time::OffsetDateTime;

#[derive(Template)]
#[template(path = "sign_in.html")]
struct SignIn {
    ui: Ui,
    error: Option<String>,
    password_enabled: bool,
    oidc_label: Option<String>,
    return_to: Option<String>,
    return_to_query: Option<String>,
}

#[derive(Template)]
#[template(path = "signed_out.html")]
struct SignedOut {
    ui: Ui,
}

#[derive(Deserialize)]
pub struct SignInQuery {
    return_to: Option<String>,
}

fn sign_in_page_html(
    state: &AppState,
    csrf: String,
    return_to: Option<&str>,
    error: Option<&str>,
    status: StatusCode,
) -> Response {
    let return_to = return_to.and_then(safe_return_to);
    html(
        status,
        &SignIn {
            ui: Ui::new(false, csrf),
            error: error.map(str::to_owned),
            password_enabled: state.config.password_enabled,
            oidc_label: state.config.oidc.as_ref().map(|o| o.display_name.clone()),
            return_to: return_to.map(str::to_owned),
            return_to_query: return_to.map(encode_query),
        },
    )
}

pub async fn sign_in_page(
    State(state): State<AppState>,
    OptionalSession(session): OptionalSession,
    headers: HeaderMap,
    Query(q): Query<SignInQuery>,
) -> Response {
    if session.is_some() {
        return see_other(
            q.return_to
                .as_deref()
                .and_then(safe_return_to)
                .unwrap_or("/account"),
        );
    }
    let existing = cookie_value(&headers, PRESESSION)
        .and_then(|v| sessions::presession_csrf(&state.keys, v).map(|c| (v.to_owned(), c)));
    let (value, csrf, fresh) = match existing {
        Some((v, c)) => (v, c, false),
        None => {
            let v = sessions::new_presession(&state.keys);
            let c = sessions::presession_csrf(&state.keys, &v).unwrap_or_default();
            (v, c, true)
        }
    };
    let mut resp = sign_in_page_html(&state, csrf, q.return_to.as_deref(), None, StatusCode::OK);
    if fresh {
        resp.headers_mut()
            .append(header::SET_COOKIE, super::cookie(PRESESSION, &value, 3600));
    }
    resp
}

pub async fn sign_in(State(state): State<AppState>, headers: HeaderMap, body: Bytes) -> Response {
    if !state.config.password_enabled {
        return PageError::not_found().into_response();
    }
    if !origin_ok(&headers, &state.config.base_url) {
        return PageError::forbidden("The request did not come from this site.").into_response();
    }
    let form = Form::parse(&body);
    let presession = cookie_value(&headers, PRESESSION)
        .unwrap_or_default()
        .to_owned();
    if !sessions::verify_presession_csrf(&state.keys, &presession, form.get("csrf")) {
        return PageError::forbidden("The form expired. Reload the sign-in page and try again.")
            .into_response();
    }
    let now = OffsetDateTime::now_utc();
    let return_to = Some(form.get("return_to")).filter(|r| !r.is_empty());
    match sessions::password_sign_in(&ctx(&state), form.get("email"), form.get("password"), now)
        .await
    {
        Ok(PasswordSignIn::Signed(issued)) => {
            let mut resp = see_other(return_to.and_then(safe_return_to).unwrap_or("/account"));
            set_session_cookies(&mut resp, &issued, now);
            resp
        }
        Ok(PasswordSignIn::Failed) => {
            let csrf = sessions::presession_csrf(&state.keys, &presession).unwrap_or_default();
            sign_in_page_html(
                &state,
                csrf,
                return_to,
                Some("The email or the password is wrong."),
                StatusCode::UNAUTHORIZED,
            )
        }
        Ok(PasswordSignIn::Throttled) => PageError::new(
            StatusCode::TOO_MANY_REQUESTS,
            "Too many failed sign-ins for this email. Try again in a few minutes.",
        )
        .into_response(),
        Err(e) => {
            tracing::error!(error = ?e.detail, "password sign-in failed");
            PageError::internal().into_response()
        }
    }
}

pub async fn signed_out() -> Response {
    html(
        StatusCode::OK,
        &SignedOut {
            ui: Ui::new(false, String::new()),
        },
    )
}

pub async fn sign_out(
    State(state): State<AppState>,
    Extension(page): Extension<PageSession>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if !origin_ok(&headers, &state.config.base_url) {
        return PageError::forbidden("The request did not come from this site.").into_response();
    }
    // signing out never needs the provider, even when it is down
    let Some(auth) = page.auth else {
        let mut resp = see_other("/auth/signed-out");
        clear_session_cookies(&mut resp);
        return resp;
    };
    if !sessions::verify_session_csrf(&state.keys, auth.session.id, Form::parse(&body).get("csrf"))
    {
        return PageError::forbidden("The form expired. Reload the page and try again.")
            .into_response();
    }
    match sessions::sign_out(&ctx(&state), &auth.session, OffsetDateTime::now_utc()).await {
        Ok(to) => {
            let mut resp = see_other(to.as_deref().unwrap_or("/auth/signed-out"));
            clear_session_cookies(&mut resp);
            resp
        }
        Err(e) => {
            tracing::error!(error = ?e.detail, "sign-out failed");
            PageError::internal().into_response()
        }
    }
}

#[derive(Deserialize)]
pub struct StartQuery {
    purpose: Option<String>,
    return_to: Option<String>,
}

pub async fn oidc_start(
    State(state): State<AppState>,
    OptionalSession(session): OptionalSession,
    Query(q): Query<StartQuery>,
) -> Response {
    let Some(provider) = state.oidc.as_deref() else {
        return PageError::not_found().into_response();
    };
    let purpose = match q.purpose.as_deref() {
        None | Some("sign_in") => Purpose::SignIn,
        Some("link") => Purpose::Link,
        Some(_) => return PageError::bad_request("Unknown sign-in purpose.").into_response(),
    };
    let return_to = q.return_to.as_deref().and_then(safe_return_to);
    let link_user = match (purpose, &session) {
        (Purpose::Link, None) => {
            return see_other(&format!(
                "/auth/sign-in?return_to={}",
                encode_query("/account")
            ));
        }
        (Purpose::Link, Some(a)) => Some(a.session.user_id),
        (Purpose::SignIn, _) => None,
    };
    match oidc::start(
        &ctx(&state),
        provider,
        purpose,
        link_user,
        return_to,
        OffsetDateTime::now_utc(),
    )
    .await
    {
        Ok((url, st)) => {
            let mut resp = see_other(&url);
            resp.headers_mut()
                .append(header::SET_COOKIE, super::cookie(OIDC_STATE, &st, 600));
            resp
        }
        Err(e) => login_error(e).into_response(),
    }
}

fn login_error(e: LoginError) -> PageError {
    match e {
        LoginError::BadRequest(m) => PageError::bad_request(m),
        LoginError::Forbidden(m) => PageError::forbidden(m),
        LoginError::Conflict(m) => PageError::new(StatusCode::CONFLICT, m),
        LoginError::Unavailable => PageError::unavailable(),
        LoginError::Internal(e) => {
            tracing::error!(error = ?e.detail, "OIDC login failed");
            PageError::internal()
        }
    }
}

#[derive(Deserialize)]
pub struct CallbackQuery {
    code: Option<String>,
    state: Option<String>,
    error: Option<String>,
}

pub async fn oidc_callback(
    State(state): State<AppState>,
    OptionalSession(session): OptionalSession,
    headers: HeaderMap,
    Query(q): Query<CallbackQuery>,
) -> Response {
    let Some(provider) = state.oidc.as_deref() else {
        return PageError::not_found().into_response();
    };
    if let Some(e) = &q.error {
        tracing::info!(error = %e, "the OIDC provider reported an error");
        return PageError::bad_request("The provider did not complete the sign-in.")
            .into_response();
    }
    let (Some(code), Some(st)) = (q.code.as_deref(), q.state.as_deref()) else {
        return PageError::bad_request("The sign-in response is incomplete.").into_response();
    };
    // the attempt belongs to the browser that started it (login CSRF)
    if cookie_value(&headers, OIDC_STATE) != Some(st) {
        return PageError::bad_request("The sign-in attempt is unknown, expired or already used.")
            .into_response();
    }
    let now = OffsetDateTime::now_utc();
    let user = session.as_ref().map(|a| a.session.user_id);
    let mut resp = match oidc::callback(&ctx(&state), provider, code, st, user, now).await {
        Ok(Completed::SignedIn { issued, return_to }) => {
            let mut resp = see_other(
                return_to
                    .as_deref()
                    .and_then(safe_return_to)
                    .unwrap_or("/account"),
            );
            set_session_cookies(&mut resp, &issued, now);
            resp
        }
        Ok(Completed::Linked { return_to }) => see_other(
            return_to
                .as_deref()
                .and_then(safe_return_to)
                .unwrap_or("/account"),
        ),
        Err(e) => login_error(e).into_response(),
    };
    resp.headers_mut()
        .append(header::SET_COOKIE, super::cookie(OIDC_STATE, "", 0));
    resp
}
