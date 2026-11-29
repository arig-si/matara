//! Bootstrap Owner (domain §7.6.2): at boot, when no Owner exists, create the User of
//! `MATARA_BOOTSTRAP_ADMIN_EMAIL` with `MATARA_BOOTSTRAP_ADMIN_PASSWORD` as the Owner. Once an Owner exists the
//! variables are ignored; `users.email` keeps the email as given, `login_email` is its lower-cased form; this never makes a second Owner (the partial unique index `users_one_owner` decides).
//!
//! The Owner's first API Token (ADR-0025): `matara owner-token`, run where the engine runs, makes a named token of
//! the Owner once and leaves it alone afterwards.

use crate::{
    app::{tokens as app_tokens, tx},
    config::Config,
    crypto::{self, Keys},
    domain::{
        ids::{Uuid, new_id},
        principal::ActorRef,
        text,
    },
    http::problem::ApiError,
    store::{accounts, tokens},
};
use sqlx::PgPool;
use std::sync::Arc;
use time::OffsetDateTime;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Bootstrap {
    /// No bootstrap variables are configured.
    NotConfigured,
    /// An Owner exists already; the variables were ignored.
    OwnerExists,
    Created,
}

pub async fn ensure_owner(pool: &PgPool, config: &Config) -> Result<Bootstrap, ApiError> {
    let Some((email, password)) = &config.bootstrap_admin_password else {
        return Ok(Bootstrap::NotConfigured);
    };
    let (email, password) = (email.clone(), password.expose().to_owned());
    // hashing is slow: do it once, before the transaction, and only when it is needed
    let needed = {
        let mut conn = pool.acquire().await?;
        !accounts::owner_exists(&mut conn).await?
    };
    if !needed {
        return Ok(Bootstrap::OwnerExists);
    }
    let phc = tokio::task::spawn_blocking(move || crypto::hash_password(&password))
        .await
        .map_err(|_| ApiError::internal())?;
    let name = owner_name(&email);
    tx::run(pool, move |conn| {
        let (email, phc, name) = (email.clone(), phc.clone(), name.clone());
        Box::pin(async move {
            let now = OffsetDateTime::now_utc();
            let id = new_id();
            if !accounts::insert_owner(conn, id, &name, &email, now).await? {
                return Ok(Bootstrap::OwnerExists);
            }
            accounts::insert_password_credential(conn, new_id(), id, &email, &phc, now).await?;
            Ok(Bootstrap::Created)
        })
    })
    .await
}

/// The Owner's name: the part of the email before `@`, within the name limit.
fn owner_name(email: &str) -> String {
    let local = email
        .split('@')
        .next()
        .filter(|s| !s.is_empty())
        .unwrap_or("owner");
    local.chars().take(text::NAME_MAX).collect()
}

/// The token name `owner_token` takes, checked before anything is touched: what a token's name may be.
pub fn check_token_name(name: &str) -> Result<(), String> {
    text::required("/name", "name", name, text::NAME_MAX)
        .map_err(|e| format!("--name: {}", e.detail))
}

/// What `owner_token` did.
#[derive(Debug)]
pub enum OwnerToken {
    /// The Owner had no usable token of that name: one was made.
    Created(app_tokens::CreatedToken),
    /// The Owner has a usable token of that name already; nothing was made or changed.
    Exists { id: Uuid },
    /// Asked to replace, and the Owner had usable tokens of that name: those (`revoked`) were revoked and one was made.
    Replaced {
        token: app_tokens::CreatedToken,
        revoked: Vec<Uuid>,
    },
}

/// The Owner's token named `name` (ADR-0025): made when the Owner has no usable (unrevoked, unexpired) token of that
/// name, otherwise left alone, unless `replace`, which revokes those and makes a new one. `409` when there is no Owner
/// yet. The Owner's row is locked, so two runs at once make one token.
pub async fn owner_token(
    pool: &PgPool,
    keys: Arc<Keys>,
    name: &str,
    replace: bool,
) -> Result<OwnerToken, ApiError> {
    let name = name.to_owned();
    tx::run(pool, move |conn| {
        let (keys, name) = (keys.clone(), name.clone());
        Box::pin(async move {
            let now = OffsetDateTime::now_utc();
            let owner = accounts::lock_owner(conn).await?.ok_or_else(|| {
                ApiError::conflict(
                    "There is no Owner yet: set MATARA_BOOTSTRAP_ADMIN_EMAIL and MATARA_BOOTSTRAP_ADMIN_PASSWORD.",
                )
            })?;
            let usable = tokens::usable_of_user_named(conn, owner, &name, now).await?;
            match usable.first() {
                Some(&id) if !replace => return Ok(OwnerToken::Exists { id }),
                _ => {}
            }
            for &id in &usable {
                tokens::revoke(conn, id, ActorRef::User(owner), now).await?;
            }
            let token = app_tokens::create_for_owner(conn, &keys, owner, &name, now).await?;
            Ok(if usable.is_empty() {
                OwnerToken::Created(token)
            } else {
                OwnerToken::Replaced {
                    token,
                    revoked: usable,
                }
            })
        })
    })
    .await
}
