//! Sessions (ADR-0008): password sign-in with its throttle, cookie values, CSRF tokens, resolving a request's
//! cookies to a Session (with inline refresh, rotation, reuse detection and the OIDC refresh grant), sign-out.

use crate::{
    config::Config,
    crypto::{self, Keys},
    domain::{
        ids::{Uuid, new_id},
        principal::{Actor, Credential, Principal, Role},
    },
    http::problem::ApiError,
    oidc::{OidcProvider, claims::OidcError},
    store::sessions::{self, NewSession, SessionRow},
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD as B64};
use sqlx::PgPool;
use time::{Duration, OffsetDateTime};

/// What a use case needs; built from the application state by the http layer.
#[derive(Clone, Copy)]
pub struct Ctx<'a> {
    pub pool: &'a PgPool,
    pub keys: &'a Keys,
    pub config: &'a Config,
    pub oidc: Option<&'a OidcProvider>,
}

/// The values of the two Session cookies of a new or rotated Session.
#[derive(Debug, Clone)]
pub struct Issued {
    pub session_id: Uuid,
    pub access: String,
    pub access_expires_at: OffsetDateTime,
    pub refresh: String,
    pub absolute_expires_at: OffsetDateTime,
}

fn to_std(d: std::time::Duration) -> Duration {
    Duration::seconds(i64::try_from(d.as_secs()).unwrap_or(i64::MAX / 4))
}

/// `base64url(session_id ‖ expires_at) "." base64url(HMAC)` (ADR-0008).
pub fn access_value(keys: &Keys, id: Uuid, expires_at: OffsetDateTime) -> String {
    let mut data = id.as_bytes().to_vec();
    data.extend_from_slice(&expires_at.unix_timestamp().to_be_bytes());
    format!(
        "{}.{}",
        B64.encode(&data),
        B64.encode(keys.sign_cookie(&data))
    )
}

/// The Session id and expiry of a validly signed access cookie.
pub fn parse_access(keys: &Keys, value: &str) -> Option<(Uuid, OffsetDateTime)> {
    let (data, sig) = value.split_once('.')?;
    let (data, sig) = (B64.decode(data).ok()?, B64.decode(sig).ok()?);
    if data.len() != 24 || !keys.verify_cookie(&data, &sig) {
        return None;
    }
    let id = Uuid::from_slice(&data[..16]).ok()?;
    let exp = i64::from_be_bytes(data[16..].try_into().ok()?);
    Some((id, OffsetDateTime::from_unix_timestamp(exp).ok()?))
}

// ---------------------------------------------------------------- CSRF

/// The CSRF token of a Session: `HMAC(k_csrf, "session:" ‖ id)`.
pub fn session_csrf(keys: &Keys, id: Uuid) -> String {
    B64.encode(keys.csrf(&[b"session:".as_slice(), id.as_bytes()].concat()))
}

pub fn verify_session_csrf(keys: &Keys, id: Uuid, token: &str) -> bool {
    B64.decode(token)
        .is_ok_and(|sig| keys.verify_csrf(&[b"session:".as_slice(), id.as_bytes()].concat(), &sig))
}

/// A pre-session: a signed cookie value holding a random nonce; its CSRF token is `HMAC(k_csrf, "pre:" ‖ nonce)`.
pub fn new_presession(keys: &Keys) -> String {
    let nonce = crypto::random_bytes::<16>();
    format!(
        "{}.{}",
        B64.encode(nonce),
        B64.encode(keys.sign_cookie(&[b"pre:".as_slice(), &nonce].concat()))
    )
}

fn presession_nonce(keys: &Keys, value: &str) -> Option<Vec<u8>> {
    let (nonce, sig) = value.split_once('.')?;
    let (nonce, sig) = (B64.decode(nonce).ok()?, B64.decode(sig).ok()?);
    keys.verify_cookie(&[b"pre:".as_slice(), &nonce].concat(), &sig)
        .then_some(nonce)
}

pub fn presession_csrf(keys: &Keys, value: &str) -> Option<String> {
    let nonce = presession_nonce(keys, value)?;
    Some(B64.encode(keys.csrf(&[b"csrf:".as_slice(), &nonce].concat())))
}

pub fn verify_presession_csrf(keys: &Keys, value: &str, token: &str) -> bool {
    let (Some(nonce), Ok(sig)) = (presession_nonce(keys, value), B64.decode(token)) else {
        return false;
    };
    keys.verify_csrf(&[b"csrf:".as_slice(), &nonce].concat(), &sig)
}

// ---------------------------------------------------------------- creating Sessions

/// What an OIDC Session stores besides the identity.
pub struct OidcSession<'a> {
    pub identity_id: Uuid,
    pub sid: Option<&'a str>,
    pub provider_refresh_token: Option<&'a str>,
    pub id_token: Option<&'a str>,
}

fn aad(id: Uuid, what: &str) -> Vec<u8> {
    [what.as_bytes(), id.as_bytes()].concat()
}

/// Insert a Session on `conn` (the caller's transaction) and return its cookie values.
pub async fn create(
    conn: &mut sqlx::PgConnection,
    ctx: &Ctx<'_>,
    user_id: Uuid,
    oidc: Option<OidcSession<'_>>,
    now: OffsetDateTime,
) -> Result<Issued, ApiError> {
    let id = new_id();
    let absolute = now + to_std(ctx.config.session_absolute_ttl);
    let expires = (now + to_std(ctx.config.session_access_ttl)).min(absolute);
    let refresh = B64.encode(crypto::random_bytes::<32>());
    let hash = ctx.keys.hash_refresh_token(&refresh);
    let prt = oidc
        .as_ref()
        .and_then(|o| o.provider_refresh_token)
        .map(|t| {
            ctx.keys
                .encrypt(t.as_bytes(), &aad(id, "provider_refresh_token"))
        });
    let hint = oidc
        .as_ref()
        .and_then(|o| o.id_token)
        .map(|t| ctx.keys.encrypt(t.as_bytes(), &aad(id, "id_token_hint")));
    sessions::insert(
        conn,
        &NewSession {
            id,
            user_id,
            external_identity_id: oidc.as_ref().map(|o| o.identity_id),
            provider_sid: oidc.as_ref().and_then(|o| o.sid),
            provider_refresh_token: prt.as_deref(),
            id_token_hint: hint.as_deref(),
            refresh_token_hash: &hash,
            expires_at: expires,
            absolute_expires_at: absolute,
            now,
        },
    )
    .await?;
    Ok(Issued {
        session_id: id,
        access: access_value(ctx.keys, id, expires),
        access_expires_at: expires,
        refresh,
        absolute_expires_at: absolute,
    })
}

// ---------------------------------------------------------------- password sign-in

pub enum PasswordSignIn {
    Signed(Issued),
    Failed,
    Throttled,
}

/// Password sign-in by the email of a Password Credential (matched on `login_email`, the lower-cased email).
/// Every failure looks the same; an unknown email still costs a hash verification.
pub async fn password_sign_in(
    ctx: &Ctx<'_>,
    email: &str,
    password: &str,
    now: OffsetDateTime,
) -> Result<PasswordSignIn, ApiError> {
    let login = email.trim().to_lowercase();
    if login.is_empty()
        || login.chars().count() > 320
        || password.len() > crate::config::PASSWORD_MAX_LENGTH
    {
        return Ok(PasswordSignIn::Failed);
    }
    let mut conn = ctx.pool.acquire().await?;
    if sessions::record_attempt(&mut conn, &login, now).await?
        > i64::from(ctx.config.signin_max_attempts)
    {
        return Ok(PasswordSignIn::Throttled);
    }
    let cred = sessions::credential_by_email(&mut conn, &login).await?;
    let (hash, pw) = (
        cred.as_ref().map(|c| c.password_hash.clone()),
        password.to_owned(),
    );
    let ok = tokio::task::spawn_blocking(move || crypto::verify_password(hash.as_deref(), &pw))
        .await
        .map_err(|_| ApiError::internal())?;
    match cred {
        Some(c) if ok && c.user_status == "active" => {
            sessions::forget_attempt(&mut conn, &login, now).await?;
            let issued = create(&mut conn, ctx, c.user_id, None, now).await?;
            Ok(PasswordSignIn::Signed(issued))
        }
        _ => Ok(PasswordSignIn::Failed),
    }
}

// ---------------------------------------------------------------- resolving cookies

/// A live Session and its User.
#[derive(Debug, Clone)]
pub struct Authenticated {
    pub principal: Principal,
    pub session: SessionRow,
}

fn usable(row: &SessionRow, now: OffsetDateTime) -> bool {
    row.revoked_at.is_none() && now < row.absolute_expires_at && row.user_status == "active"
}

fn authenticated(row: SessionRow) -> Option<Authenticated> {
    let role = Role::parse(&row.user_role)?;
    Some(Authenticated {
        principal: Principal {
            actor: Actor::User {
                id: row.user_id,
                role,
            },
            credential: Credential::Session { id: row.id },
        },
        session: row,
    })
}

/// The live Session behind a signed access cookie, for a WebSocket upgrade (ADR-0011): a socket cannot refresh, so
/// an access cookie past its expiry still counts while the Session row is live (not revoked, before its absolute
/// expiry, its User active). `None` when the cookie is unsigned or the Session is not live.
pub async fn for_socket(
    pool: &PgPool,
    keys: &Keys,
    access: &str,
    now: OffsetDateTime,
) -> Result<Option<Authenticated>, ApiError> {
    let Some((id, _)) = parse_access(keys, access) else {
        return Ok(None);
    };
    let mut conn = pool.acquire().await?;
    let row = sessions::get(&mut conn, id)
        .await?
        .filter(|r| usable(r, now));
    Ok(row.and_then(authenticated))
}

pub enum Resolution {
    /// A live Session; `issued` holds new cookie values when it was refreshed on the way.
    Valid {
        auth: Box<Authenticated>,
        issued: Option<Issued>,
    },
    /// No live Session; `clear` when stale cookies should be removed.
    Anonymous { clear: bool },
    /// The provider could not be reached (or said "try later") for the refresh grant; the Session is kept.
    Unavailable(Box<Authenticated>),
}

/// The Session behind a request's cookies. The access cookie only saves the refresh round: the Session row is
/// read every time, so revocation and deactivation act at once.
pub async fn resolve(
    ctx: &Ctx<'_>,
    access: Option<&str>,
    refresh: Option<&str>,
    now: OffsetDateTime,
) -> Result<Resolution, ApiError> {
    let mut conn = ctx.pool.acquire().await?;
    if let Some((id, exp)) = access.and_then(|a| parse_access(ctx.keys, a))
        && exp > now
    {
        let row = sessions::get(&mut conn, id)
            .await?
            .filter(|r| usable(r, now));
        return Ok(match row.and_then(authenticated) {
            Some(auth) => Resolution::Valid {
                auth: Box::new(auth),
                issued: None,
            },
            None => Resolution::Anonymous { clear: true },
        });
    }
    let Some(refresh) = refresh else {
        return Ok(Resolution::Anonymous {
            clear: access.is_some(),
        });
    };
    let hash = ctx.keys.hash_refresh_token(refresh);
    let Some(row) = sessions::find_by_refresh(&mut conn, &hash).await? else {
        return Ok(Resolution::Anonymous { clear: true });
    };
    if row.refresh_token_hash != hash {
        // a token that was already rotated out, presented after the rotation: somebody holds a stolen copy
        tracing::warn!(session_id = %row.id, "rotated refresh token reused; Session revoked");
        sessions::revoke(&mut conn, row.id, now).await?;
        return Ok(Resolution::Anonymous { clear: true });
    }
    drop(conn);
    // Refreshes of one Session run one at a time. A request that found its token current but had to wait for
    // the lock lost a race with a parallel request of the same browser: not a theft, and the winner sets the cookies.
    let mut tx = ctx.pool.begin().await?;
    let Some(row) = sessions::get_for_update(&mut tx, row.id).await? else {
        return Ok(Resolution::Anonymous { clear: true });
    };
    if !usable(&row, now) {
        return Ok(Resolution::Anonymous { clear: true });
    }
    if row.refresh_token_hash != hash {
        tx.commit().await?;
        return Ok(match authenticated(row) {
            Some(auth) => Resolution::Valid {
                auth: Box::new(auth),
                issued: None,
            },
            None => Resolution::Anonymous { clear: true },
        });
    }
    let mut new_provider_token = None;
    if row.method == "oidc" {
        match provider_refresh(ctx, &mut tx, &row).await? {
            Ok(t) => new_provider_token = t,
            Err(RefreshFailure::Unavailable) => {
                return Ok(match authenticated(row) {
                    Some(auth) => Resolution::Unavailable(Box::new(auth)),
                    None => Resolution::Anonymous { clear: true },
                });
            }
            Err(RefreshFailure::Ended) => {
                sessions::revoke(&mut tx, row.id, now).await?;
                tx.commit().await?;
                return Ok(Resolution::Anonymous { clear: true });
            }
        }
    }
    let new_refresh = B64.encode(crypto::random_bytes::<32>());
    let new_hash = ctx.keys.hash_refresh_token(&new_refresh);
    let expires = (now + to_std(ctx.config.session_access_ttl)).min(row.absolute_expires_at);
    let sealed = new_provider_token.as_deref().map(|t| {
        ctx.keys
            .encrypt(t.as_bytes(), &aad(row.id, "provider_refresh_token"))
    });
    sessions::rotate(
        &mut tx,
        row.id,
        &hash,
        &new_hash,
        expires,
        sealed.as_deref(),
        now,
    )
    .await?;
    tx.commit().await?;
    let issued = Issued {
        session_id: row.id,
        access: access_value(ctx.keys, row.id, expires),
        access_expires_at: expires,
        refresh: new_refresh,
        absolute_expires_at: row.absolute_expires_at,
    };
    Ok(match authenticated(row) {
        Some(auth) => Resolution::Valid {
            auth: Box::new(auth),
            issued: Some(issued),
        },
        None => Resolution::Anonymous { clear: true },
    })
}

enum RefreshFailure {
    /// Refused, no refresh token, or the ID token failed its checks: the Session ends.
    Ended,
    Unavailable,
}

/// The provider's refresh grant for an `oidc` Session, with the ID token re-validated (nonce not required).
/// `Ok(Ok(new refresh token))`, `Ok(Err(RefreshFailure::Ended))` the Session must end, `Ok(Err(RefreshFailure::Unavailable))` the provider is down.
async fn provider_refresh(
    ctx: &Ctx<'_>,
    conn: &mut sqlx::PgConnection,
    row: &SessionRow,
) -> Result<Result<Option<String>, RefreshFailure>, ApiError> {
    let (Some(provider), Some(sealed), Some(identity)) = (
        ctx.oidc,
        row.provider_refresh_token.as_deref(),
        row.external_identity_id,
    ) else {
        return Ok(Err(RefreshFailure::Ended));
    };
    let Some(token) = ctx
        .keys
        .decrypt(sealed, &aad(row.id, "provider_refresh_token"))
        .and_then(|b| String::from_utf8(b).ok())
    else {
        return Ok(Err(RefreshFailure::Ended));
    };
    let set = match provider.refresh(&token).await {
        Ok(s) => s,
        Err(OidcError::Unavailable(why)) => {
            tracing::warn!(%why, "OIDC refresh: provider unavailable");
            return Ok(Err(RefreshFailure::Unavailable));
        }
        Err(e) => {
            tracing::info!(error = %e, session_id = %row.id, "OIDC refresh refused; Session ends");
            return Ok(Err(RefreshFailure::Ended));
        }
    };
    if let Some(id_token) = set.id_token {
        let subject = sessions::identity_subject(conn, identity).await?;
        match provider.validate_id_token(&id_token, None).await {
            Ok(c) if Some(&c.subject) == subject.as_ref() => {}
            Ok(_) => return Ok(Err(RefreshFailure::Ended)),
            Err(OidcError::Unavailable(_)) => return Ok(Err(RefreshFailure::Unavailable)),
            Err(e) => {
                tracing::info!(error = %e, session_id = %row.id, "OIDC refresh: ID token refused; Session ends");
                return Ok(Err(RefreshFailure::Ended));
            }
        }
    }
    Ok(Ok(set.refresh_token.filter(|n| *n != token)))
}

// ---------------------------------------------------------------- sign-out

/// Revoke the Session. For an `oidc` Session with an `end_session_endpoint` the URL to send the browser to.
pub async fn sign_out(
    ctx: &Ctx<'_>,
    session: &SessionRow,
    now: OffsetDateTime,
) -> Result<Option<String>, ApiError> {
    let mut conn = ctx.pool.acquire().await?;
    sessions::revoke(&mut conn, session.id, now).await?;
    let (Some(provider), Some(sealed)) = (ctx.oidc, session.id_token_hint.as_deref()) else {
        return Ok(None);
    };
    let hint = ctx
        .keys
        .decrypt(sealed, &aad(session.id, "id_token_hint"))
        .and_then(|b| String::from_utf8(b).ok());
    Ok(hint.and_then(|h| {
        provider.end_session_url(&h, &format!("{}/auth/signed-out", ctx.config.base_url))
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn keys() -> Keys {
        Keys::derive(&[7u8; 32])
    }

    #[test]
    fn access_cookie_round_trip_and_tamper() {
        let (k, id) = (keys(), new_id());
        let exp = OffsetDateTime::from_unix_timestamp(2_000_000_000).unwrap();
        let v = access_value(&k, id, exp);
        assert_eq!(parse_access(&k, &v), Some((id, exp)));
        let other = Keys::derive(&[8u8; 32]);
        assert_eq!(parse_access(&other, &v), None);
        let (d, s) = v.split_once('.').unwrap();
        assert_eq!(parse_access(&k, &format!("{s}.{d}")), None);
        assert_eq!(parse_access(&k, "garbage"), None);
    }

    #[test]
    fn csrf_tokens_bind_to_their_session_or_presession() {
        let (k, id) = (keys(), new_id());
        let t = session_csrf(&k, id);
        assert!(verify_session_csrf(&k, id, &t));
        assert!(!verify_session_csrf(&k, new_id(), &t));
        assert!(!verify_session_csrf(&k, id, "forged"));
        let pre = new_presession(&k);
        let c = presession_csrf(&k, &pre).unwrap();
        assert!(verify_presession_csrf(&k, &pre, &c));
        assert!(!verify_presession_csrf(&k, &pre, &t));
        assert!(!verify_presession_csrf(&k, &new_presession(&k), &c));
        assert!(presession_csrf(&k, "x.y").is_none());
    }
}
