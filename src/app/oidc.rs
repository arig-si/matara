//! OIDC sign-in and linking (SPEC §7.1, ADR-0008): the login attempt, the callback, just-in-time Users, the role
//! map, bootstrap by `(iss, sub)`. Identities are found by `(iss, sub)` only; the email is never used to link.

use super::sessions::{self, Ctx, Issued, OidcSession};
use crate::{
    crypto,
    domain::{
        ids::{Uuid, new_id},
        principal::Role,
    },
    http::problem::ApiError,
    oidc::{
        OidcProvider,
        claims::{self, IdClaims, OidcError},
    },
    store::{accounts, sessions as store},
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD as B64};
use sha2::{Digest, Sha256};
use time::OffsetDateTime;

/// Why a login attempt ends in an error page.
#[derive(Debug)]
pub enum LoginError {
    /// 400: unknown, expired or used attempt; the provider's `error`; a refused ID token or code.
    BadRequest(&'static str),
    /// 403: the User is deactivated, or the Session is not the linking User's.
    Forbidden(&'static str),
    /// 409.
    Conflict(&'static str),
    /// 503: OIDC is not ready.
    Unavailable,
    Internal(ApiError),
}

impl From<ApiError> for LoginError {
    fn from(e: ApiError) -> Self {
        LoginError::Internal(e)
    }
}
impl From<sqlx::Error> for LoginError {
    fn from(e: sqlx::Error) -> Self {
        LoginError::Internal(e.into())
    }
}

fn provider_error(e: OidcError) -> LoginError {
    match e {
        OidcError::Unavailable(why) => {
            tracing::warn!(%why, "OIDC provider unavailable");
            LoginError::Unavailable
        }
        e => {
            tracing::info!(error = %e, "OIDC login refused");
            LoginError::BadRequest("The sign-in could not be completed.")
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Purpose {
    SignIn,
    Link,
}

impl Purpose {
    pub fn as_str(self) -> &'static str {
        match self {
            Purpose::SignIn => "sign_in",
            Purpose::Link => "link",
        }
    }
}

/// Store a login attempt; the provider URL to send the browser to and the `state` (the browser keeps it in a cookie,
/// so a callback can only finish in the browser that started it).
pub async fn start(
    ctx: &Ctx<'_>,
    provider: &OidcProvider,
    purpose: Purpose,
    link_user: Option<Uuid>,
    return_to: Option<&str>,
    now: OffsetDateTime,
) -> Result<(String, String), LoginError> {
    let state = B64.encode(crypto::random_bytes::<32>());
    let nonce = B64.encode(crypto::random_bytes::<32>());
    let verifier = B64.encode(crypto::random_bytes::<32>());
    let challenge = B64.encode(Sha256::digest(verifier.as_bytes()));
    let url = provider
        .authorize_url(&state, &nonce, &challenge)
        .map_err(provider_error)?;
    let mut conn = ctx.pool.acquire().await?;
    store::insert_attempt(
        &mut conn,
        &store::NewAttempt {
            state: &state,
            nonce: &nonce,
            pkce_verifier: &verifier,
            purpose: purpose.as_str(),
            link_user_id: link_user,
            return_to,
            now,
        },
    )
    .await?;
    Ok((url, state))
}

pub enum Completed {
    SignedIn {
        issued: Issued,
        return_to: Option<String>,
    },
    Linked {
        return_to: Option<String>,
    },
}

/// The callback: consume the attempt, exchange the code, validate the ID token, then sign in or link.
/// `session_user` is the User of the browser's current Session, if any.
pub async fn callback(
    ctx: &Ctx<'_>,
    provider: &OidcProvider,
    code: &str,
    state: &str,
    session_user: Option<Uuid>,
    now: OffsetDateTime,
) -> Result<Completed, LoginError> {
    let attempt = {
        let mut conn = ctx.pool.acquire().await?;
        store::take_attempt(&mut conn, state, now).await?
    }
    .ok_or(LoginError::BadRequest(
        "The sign-in attempt is unknown, expired or already used.",
    ))?;
    let tokens = provider
        .exchange_code(code, &attempt.pkce_verifier)
        .await
        .map_err(provider_error)?;
    let id_token = tokens
        .id_token
        .as_deref()
        .ok_or(LoginError::BadRequest("The provider sent no ID token."))?;
    let claims = provider
        .validate_id_token(id_token, Some(&attempt.nonce))
        .await
        .map_err(provider_error)?;
    let issuer = provider.config().issuer.clone();
    if attempt.purpose == "link" {
        let user = attempt.link_user_id.filter(|u| Some(*u) == session_user);
        let user = user.ok_or(LoginError::Forbidden(
            "Sign in again before linking an identity.",
        ))?;
        link(ctx, user, &issuer, &claims, now).await?;
        return Ok(Completed::Linked {
            return_to: attempt.return_to,
        });
    }
    let mut tx = ctx.pool.begin().await?;
    let (user_id, identity_id) =
        sign_in_identity(&mut tx, ctx, provider, &issuer, &claims, now).await?;
    let issued = sessions::create(
        &mut tx,
        ctx,
        user_id,
        Some(OidcSession {
            identity_id,
            sid: claims.sid.as_deref().filter(|s| s.chars().count() <= 255),
            provider_refresh_token: tokens.refresh_token.as_deref(),
            id_token: Some(id_token),
        }),
        now,
    )
    .await?;
    tx.commit().await?;
    Ok(Completed::SignedIn {
        issued,
        return_to: attempt.return_to,
    })
}

fn email_of(c: &IdClaims) -> Option<&str> {
    c.email.as_deref().filter(|e| e.chars().count() <= 320)
}

/// `(user id, identity id)` of the identity `(issuer, sub)`: found, bootstrapped as Owner, or created just in time.
async fn sign_in_identity(
    conn: &mut sqlx::PgConnection,
    ctx: &Ctx<'_>,
    provider: &OidcProvider,
    issuer: &str,
    c: &IdClaims,
    now: OffsetDateTime,
) -> Result<(Uuid, Uuid), LoginError> {
    let raw = serde_json::Value::Object(c.raw.clone());
    let cfg = provider.config();
    let (user_id, identity_id) = if let Some(i) =
        store::find_identity(conn, issuer, &c.subject).await?
    {
        let user = accounts::get_user(conn, i.user_id)
            .await?
            .ok_or_else(ApiError::internal)?;
        if user.status != "active" {
            return Err(LoginError::Forbidden("This account is deactivated."));
        }
        store::touch_identity(conn, i.id, &raw, now).await?;
        (i.user_id, i.id)
    } else {
        let user_id = new_id();
        let name = claims::display_name(c);
        let bootstrap = ctx
            .config
            .bootstrap_admin_oidc
            .as_ref()
            .is_some_and(|(iss, sub)| iss == issuer && *sub == c.subject);
        let owner =
            bootstrap && store::insert_owner(conn, user_id, &name, email_of(c), now).await?;
        if !owner {
            let role = ctx.config.default_role;
            store::insert_user(conn, user_id, &name, email_of(c), role.as_str(), now).await?;
        }
        let identity_id = new_id();
        store::insert_identity(conn, identity_id, user_id, issuer, &c.subject, &raw, now).await?;
        (user_id, identity_id)
    };
    // the role map rules every sign-in, except the Owner's role (never changed this way)
    if let Some(role) = claims::mapped_role(
        c,
        cfg.role_claim.as_deref(),
        &cfg.role_map,
        ctx.config.default_role,
    ) && role != Role::Owner
    {
        store::set_role_unless_owner(conn, user_id, role.as_str(), now).await?;
    }
    Ok((user_id, identity_id))
}

async fn link(
    ctx: &Ctx<'_>,
    user: Uuid,
    issuer: &str,
    c: &IdClaims,
    now: OffsetDateTime,
) -> Result<(), LoginError> {
    let raw = serde_json::Value::Object(c.raw.clone());
    let mut conn = ctx.pool.acquire().await?;
    match store::find_identity(&mut conn, issuer, &c.subject).await? {
        None => {
            store::insert_identity(&mut conn, new_id(), user, issuer, &c.subject, &raw, now).await?
        }
        Some(i) if i.user_id == user => store::touch_identity(&mut conn, i.id, &raw, now).await?,
        Some(_) => {
            return Err(LoginError::Conflict(
                "That identity is linked to another account.",
            ));
        }
    }
    Ok(())
}
