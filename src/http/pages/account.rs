//! The account page and personal API Tokens (SPEC §7.1).

use super::{Form, PageError, RequiredSession, Ui, html, origin_ok, see_other};
use crate::{
    app::{
        sessions::verify_session_csrf,
        tokens::{self, NewToken},
        tx,
    },
    domain::{
        ids::parse_id,
        policy,
        principal::{Actor, Scope},
        time as wire_time,
    },
    http::{AppState, extract::Page},
    store::{accounts, tokens as store_tokens},
};
use askama::Template;
use axum::{
    body::Bytes,
    extract::{Path, State},
    http::{HeaderMap, HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
};
use time::{OffsetDateTime, PrimitiveDateTime, macros::format_description};

struct IdentityView {
    issuer: String,
    subject: String,
    last_login: String,
}

struct TokenView {
    id: String,
    name: String,
    prefix: String,
    scopes: String,
    expires: String,
    last_used: String,
    revoked: bool,
}

struct ScopeBox {
    value: &'static str,
    checked: bool,
}

#[derive(Template)]
#[template(path = "account.html")]
struct AccountPage {
    ui: Ui,
    notice: Option<String>,
    name: String,
    email: Option<String>,
    role: String,
    identities: Vec<IdentityView>,
    oidc_label: Option<String>,
    tokens: Vec<TokenView>,
}

#[derive(Template)]
#[template(path = "token_new.html")]
struct TokenNew {
    ui: Ui,
    error: Option<String>,
    name: String,
    expires_at: String,
    scopes: Vec<ScopeBox>,
}

#[derive(Template)]
#[template(path = "token_created.html")]
struct TokenCreated {
    ui: Ui,
    name: String,
    secret: String,
}

fn never_cache(mut resp: Response) -> Response {
    resp.headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    resp
}

pub async fn account(
    State(state): State<AppState>,
    RequiredSession(auth): RequiredSession,
) -> Response {
    match build_account(&state, &auth).await {
        Ok(p) => never_cache(html(StatusCode::OK, &p)),
        Err(e) => {
            tracing::error!(error = ?e.detail, "account page failed");
            PageError::internal().into_response()
        }
    }
}

async fn build_account(
    state: &AppState,
    auth: &crate::app::sessions::Authenticated,
) -> Result<AccountPage, crate::http::problem::ApiError> {
    let user_id = auth.session.user_id;
    let mut conn = state.pool.acquire().await?;
    let user = accounts::get_user(&mut conn, user_id)
        .await?
        .ok_or_else(crate::http::problem::ApiError::internal)?;
    let identities = accounts::external_identities(&mut conn, user_id)
        .await?
        .into_iter()
        .map(|i| IdentityView {
            issuer: i.issuer,
            subject: i.subject,
            last_login: wire_time::format(i.last_login_at),
        })
        .collect();
    let page = Page {
        limit: 200,
        after: None,
    };
    let rows = store_tokens::list(&mut conn, store_tokens::Holder::User(user_id), &page).await?;
    let tokens = rows
        .data
        .into_iter()
        .map(|t| TokenView {
            scopes: t.scopes.join(", "),
            expires: t
                .expires_at
                .map_or_else(|| "never".into(), wire_time::format),
            last_used: t
                .last_used_at
                .map_or_else(|| "never".into(), wire_time::format),
            revoked: t.revoked_at.is_some(),
            id: t.id.to_string(),
            name: t.name,
            prefix: t.prefix,
        })
        .collect();
    Ok(AccountPage {
        ui: Ui::new(
            true,
            crate::app::sessions::session_csrf(&state.keys, auth.session.id),
        ),
        notice: None,
        name: user.name,
        email: user.email,
        role: user.role,
        identities,
        oidc_label: state.config.oidc.as_ref().map(|o| o.display_name.clone()),
        tokens,
    })
}

fn scope_boxes(actor: &Actor, chosen: &[Scope]) -> Vec<ScopeBox> {
    policy::scope_ceiling(actor)
        .into_iter()
        .map(|s| ScopeBox {
            value: s.as_str(),
            checked: chosen.contains(&s),
        })
        .collect()
}

fn token_form(
    state: &AppState,
    auth: &crate::app::sessions::Authenticated,
    error: Option<String>,
    name: &str,
    expires_at: &str,
    chosen: &[Scope],
    status: StatusCode,
) -> Response {
    never_cache(html(
        status,
        &TokenNew {
            ui: Ui::new(
                true,
                crate::app::sessions::session_csrf(&state.keys, auth.session.id),
            ),
            error,
            name: name.to_owned(),
            expires_at: expires_at.to_owned(),
            scopes: scope_boxes(&auth.principal.actor, chosen),
        },
    ))
}

pub async fn token_new(
    State(state): State<AppState>,
    RequiredSession(auth): RequiredSession,
) -> Response {
    token_form(&state, &auth, None, "", "", &[Scope::Read], StatusCode::OK)
}

/// `2030-01-31T12:00:00Z` (RFC 3339), `2030-01-31T12:00` or `2030-01-31` (both UTC).
fn parse_expiry(v: &str) -> Option<OffsetDateTime> {
    use time::format_description::well_known::Rfc3339;
    if let Ok(t) = OffsetDateTime::parse(v, &Rfc3339) {
        return Some(t);
    }
    let local = PrimitiveDateTime::parse(
        v,
        format_description!("[year]-[month]-[day]T[hour]:[minute]"),
    )
    .ok()
    .or_else(|| {
        PrimitiveDateTime::parse(
            v,
            format_description!("[year]-[month]-[day]T[hour]:[minute]:[second]"),
        )
        .ok()
    })
    .or_else(|| {
        time::Date::parse(v, format_description!("[year]-[month]-[day]"))
            .ok()
            .map(|d| d.midnight())
    })?;
    Some(local.assume_utc())
}

pub async fn token_create(
    State(state): State<AppState>,
    RequiredSession(auth): RequiredSession,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if !origin_ok(&headers, &state.config.base_url) {
        return PageError::forbidden("The request did not come from this site.").into_response();
    }
    let form = Form::parse(&body);
    if !verify_session_csrf(&state.keys, auth.session.id, form.get("csrf")) {
        return PageError::forbidden("The form expired. Reload the page and try again.")
            .into_response();
    }
    let (name, expires_raw) = (form.get("name").trim(), form.get("expires_at").trim());
    let scopes: Vec<Scope> = form
        .all("scopes")
        .into_iter()
        .filter_map(Scope::parse)
        .collect();
    let retry = |msg: &str, status| {
        token_form(
            &state,
            &auth,
            Some(msg.to_owned()),
            name,
            expires_raw,
            &scopes,
            status,
        )
    };
    if form.all("scopes").len() != scopes.len() {
        return retry("Unknown scope.", StatusCode::UNPROCESSABLE_ENTITY);
    }
    let expires_at = if expires_raw.is_empty() {
        None
    } else {
        match parse_expiry(expires_raw) {
            Some(t) => Some(t),
            None => {
                return retry(
                    "The expiry is not a date and time (for example 2030-01-31T12:00).",
                    StatusCode::UNPROCESSABLE_ENTITY,
                );
            }
        }
    };
    let input = NewToken {
        name: name.to_owned(),
        scopes: scopes.clone(),
        expires_at,
    };
    let (keys, principal, now) = (
        state.keys.clone(),
        auth.principal.clone(),
        OffsetDateTime::now_utc(),
    );
    let created = tx::run(&state.pool, move |conn| {
        let (keys, principal, input) = (keys.clone(), principal.clone(), input.clone());
        Box::pin(async move { tokens::create_own(conn, &keys, &principal, &input, now).await })
    })
    .await;
    match created {
        Ok(c) => never_cache(html(
            StatusCode::OK,
            &TokenCreated {
                ui: Ui::new(
                    true,
                    crate::app::sessions::session_csrf(&state.keys, auth.session.id),
                ),
                name: c.row.name,
                secret: c.secret,
            },
        )),
        Err(e) if e.status < 500 => {
            let page = PageError::from_api(&e);
            retry(&page.message, page.status)
        }
        Err(e) => {
            tracing::error!(error = ?e.detail, "personal token creation failed");
            PageError::internal().into_response()
        }
    }
}

pub async fn token_revoke(
    State(state): State<AppState>,
    RequiredSession(auth): RequiredSession,
    Path(id): Path<String>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if !origin_ok(&headers, &state.config.base_url) {
        return PageError::forbidden("The request did not come from this site.").into_response();
    }
    if !verify_session_csrf(&state.keys, auth.session.id, Form::parse(&body).get("csrf")) {
        return PageError::forbidden("The form expired. Reload the page and try again.")
            .into_response();
    }
    let Some(token_id) = parse_id(&id) else {
        return PageError::not_found().into_response();
    };
    let (principal, now) = (auth.principal.clone(), OffsetDateTime::now_utc());
    let done = tx::run(&state.pool, move |conn| {
        let principal = principal.clone();
        Box::pin(async move { tokens::revoke_own(conn, &principal, token_id, now).await })
    })
    .await;
    match done {
        Ok(()) => see_other("/account"),
        Err(e) if e.status < 500 => PageError::from_api(&e).into_response(),
        Err(e) => {
            tracing::error!(error = ?e.detail, "token revoke failed");
            PageError::internal().into_response()
        }
    }
}
