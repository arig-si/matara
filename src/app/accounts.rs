//! Users, passwords and Service Accounts (SPEC §5.2): validation, authorization and the owner rules.

use crate::{
    app::tx::Locks,
    domain::{
        error::{FieldCode, FieldError},
        ids::{Uuid, new_id},
        policy::{self, Action},
        principal::{Actor, Principal, Role},
        text,
    },
    http::problem::ApiError,
    store::accounts::{self, ServiceAccountRow, UserChange, UserRow},
};
use sqlx::PgConnection;
use time::OffsetDateTime;

pub const PASSWORD_MAX: usize = 1024;

fn forbidden(what: &str) -> ApiError {
    ApiError::forbidden(format!("The credential does not allow {what}."))
}

/// The role named by a request: `owner` is refused where it cannot be set.
pub fn parse_role(pointer: &str, value: &str) -> Result<Role, FieldError> {
    Role::parse(value).ok_or_else(|| {
        FieldError::invalid_format(pointer, "role must be one of owner, admin, member, viewer")
    })
}

pub fn check_password(password: &str, min_len: usize) -> Result<(), FieldError> {
    let n = text::char_len(password);
    if n < min_len {
        return Err(FieldError::out_of_range(
            "/password",
            format!("password must be at least {min_len} characters"),
        ));
    }
    if n > PASSWORD_MAX {
        return Err(FieldError::too_long("/password", "password", PASSWORD_MAX));
    }
    Ok(())
}

fn check_email(email: &str) -> Result<(), FieldError> {
    text::required("/email", "email", email, text::EMAIL_MAX)
}

/// A request to create a User, as the client stated it.
#[derive(Debug, Clone)]
pub struct NewUser {
    pub name: String,
    pub email: Option<String>,
    pub role: String,
    pub password: Option<String>,
}

/// A request that passed validation.
#[derive(Debug, Clone)]
pub struct ValidUser {
    pub name: String,
    pub email: Option<String>,
    pub role: Role,
    pub password: Option<String>,
}

pub fn validate_new_user(input: NewUser, password_min: usize) -> Result<ValidUser, ApiError> {
    let mut errors = Vec::new();
    if let Err(e) = text::required("/name", "name", &input.name, text::NAME_MAX) {
        errors.push(e);
    }
    if let Some(email) = &input.email
        && let Err(e) = check_email(email)
    {
        errors.push(e);
    }
    let role = match parse_role("/role", &input.role) {
        Ok(Role::Owner) => {
            errors.push(FieldError::new(
                "/role",
                FieldCode::NotAllowed,
                "the Owner exists once; hand ownership over with a role change",
            ));
            None
        }
        Ok(r) => Some(r),
        Err(e) => {
            errors.push(e);
            None
        }
    };
    if let Some(p) = &input.password {
        if input.email.is_none() {
            errors.push(FieldError::new(
                "/password",
                FieldCode::NotAllowed,
                "a password needs an email: it is the sign-in name",
            ));
        }
        if let Err(e) = check_password(p, password_min) {
            errors.push(e);
        }
    }
    match role {
        Some(role) if errors.is_empty() => Ok(ValidUser {
            name: input.name,
            email: input.email,
            role,
            password: input.password,
        }),
        _ => Err(ApiError::invalid_field(errors)),
    }
}

fn email_taken() -> ApiError {
    ApiError::conflict("Another User with a password already signs in with this email.")
}

/// `CreateUser`; `phc` is the Argon2id hash of the validated password.
pub async fn create_user(
    conn: &mut PgConnection,
    principal: &Principal,
    user: &ValidUser,
    phc: Option<&str>,
    now: OffsetDateTime,
) -> Result<UserRow, ApiError> {
    if !policy::authorize(principal, &Action::CreateUser).is_allowed() {
        return Err(forbidden("creating Users"));
    }
    let by = principal.actor_ref().ok_or_else(ApiError::internal)?;
    let id = new_id();
    accounts::insert_user(
        conn,
        id,
        &user.name,
        user.email.as_deref(),
        user.role,
        by,
        now,
    )
    .await?;
    if let (Some(phc), Some(email)) = (phc, &user.email) {
        accounts::upsert_password_credential(conn, new_id(), id, email, phc, now)
            .await
            .map_err(|e| {
                if accounts::is_unique_violation(&e) {
                    email_taken()
                } else {
                    e.into()
                }
            })?;
    }
    accounts::get_user(conn, id)
        .await?
        .ok_or_else(ApiError::internal)
}

/// A request to change a User.
#[derive(Debug, Clone, Default)]
pub struct UserPatch {
    pub name: Option<String>,
    pub email: Option<Option<String>>,
    pub role: Option<String>,
}

/// `ChangeUser`: name, email, role; the Owner's hand-over included.
pub async fn update_user(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
    patch: &UserPatch,
    now: OffsetDateTime,
) -> Result<UserRow, ApiError> {
    let by = principal.actor_ref().ok_or_else(ApiError::internal)?;
    // a caller that cannot change Users learns that before anything about its fields
    if !policy::is_admin(&principal.actor) {
        return Err(forbidden("changing Users"));
    }
    let mut errors = Vec::new();
    if let Some(n) = &patch.name
        && let Err(e) = text::required("/name", "name", n, text::NAME_MAX)
    {
        errors.push(e);
    }
    if let Some(Some(e)) = &patch.email
        && let Err(e) = check_email(e)
    {
        errors.push(e);
    }
    let new_role = match patch.role.as_deref().map(|r| parse_role("/role", r)) {
        Some(Ok(r)) => Some(r),
        Some(Err(e)) => {
            errors.push(e);
            None
        }
        None => None,
    };
    if patch.name.is_none() && patch.email.is_none() && patch.role.is_none() {
        errors.push(FieldError::new(
            "",
            FieldCode::Required,
            "at least one of name, email, role is required",
        ));
    }
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    let mut lock = vec![id];
    if let Actor::User { id: me, .. } = principal.actor {
        lock.push(me);
    }
    lock.sort_unstable();
    lock.dedup();
    accounts::lock_users(conn, &lock).await?;
    let target = accounts::get_user(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    // the caller's role was read when the request began: under the lock it may have changed (a hand-over that
    // committed meanwhile), and a User that is no longer the Owner cannot hand ownership over
    if let Actor::User { id: me, role } = principal.actor
        && role == Role::Owner
        && me != id
        && accounts::get_user(conn, me).await?.and_then(|u| u.role()) != Some(Role::Owner)
        && patch.role.as_deref() == Some("owner")
    {
        return Err(forbidden("handing over ownership"));
    }
    let target_role = target.role().ok_or_else(ApiError::internal)?;
    if !policy::authorize(
        principal,
        &Action::ChangeUser {
            target_role,
            // naming the role the User has already changes nothing, so it needs no more right than a name change
            new_role: new_role.filter(|r| *r != target_role),
        },
    )
    .is_allowed()
    {
        return Err(forbidden("changing this User"));
    }

    let mut role_change = None;
    match new_role {
        Some(Role::Owner) if target_role == Role::Owner => {} // already the Owner: nothing to hand over
        Some(Role::Owner) => {
            let Actor::User { id: me, .. } = principal.actor else {
                return Err(forbidden("handing over ownership"));
            };
            if target.status != "active" {
                return Err(ApiError::conflict(
                    "Ownership cannot be handed to a deactivated User.",
                ));
            }
            // one transaction; the old Owner steps down first (at most one Owner at any time)
            accounts::update_user(
                conn,
                me,
                &UserChange {
                    role: Some(Role::Admin),
                    ..UserChange::default()
                },
                by,
                now,
            )
            .await?;
            role_change = Some(Role::Owner);
        }
        Some(_) if target_role == Role::Owner => {
            return Err(ApiError::conflict(
                "The Owner's role changes only by handing ownership to another User.",
            ));
        }
        Some(r) if r != target_role => role_change = Some(r),
        _ => {}
    }

    let email = patch.email.as_ref().map(|e| e.as_deref());
    if let Some(email) = email {
        // the email is the password sign-in name: whoever may change it may take the account over
        if !policy::authorize(principal, &Action::ChangeCredentials { target_role }).is_allowed() {
            return Err(forbidden("changing the email of this User"));
        }
        let credentialed = accounts::has_password(conn, id).await?;
        match (credentialed, email) {
            (true, None) => {
                return Err(ApiError::conflict(
                    "A User with a password needs an email: remove the password first.",
                ));
            }
            (true, Some(e)) => {
                accounts::sync_login_email(conn, id, e, now)
                    .await
                    .map_err(|err| {
                        if accounts::is_unique_violation(&err) {
                            email_taken()
                        } else {
                            err.into()
                        }
                    })?;
            }
            (false, _) => {}
        }
    }
    accounts::update_user(
        conn,
        id,
        &UserChange {
            name: patch.name.as_deref(),
            email,
            role: role_change,
        },
        by,
        now,
    )
    .await?;
    accounts::get_user(conn, id)
        .await?
        .ok_or_else(ApiError::internal)
}

/// `SetPassword`: needs an email; ends the User's password Sessions.
pub async fn set_password(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
    phc: &str,
    now: OffsetDateTime,
) -> Result<(), ApiError> {
    if !policy::authorize(principal, &Action::SetPassword).is_allowed() {
        return Err(forbidden("setting passwords"));
    }
    accounts::lock_users(conn, &[id]).await?;
    let user = accounts::get_user(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    let target_role = user.role().ok_or_else(ApiError::internal)?;
    if !policy::authorize(principal, &Action::ChangeCredentials { target_role }).is_allowed() {
        return Err(forbidden("setting the password of this User"));
    }
    let Some(email) = user.email else {
        return Err(ApiError::conflict(
            "The User has no email, which password sign-in needs.",
        ));
    };
    accounts::upsert_password_credential(conn, new_id(), id, &email, phc, now)
        .await
        .map_err(|e| {
            if accounts::is_unique_violation(&e) {
                email_taken()
            } else {
                e.into()
            }
        })?;
    accounts::revoke_password_sessions(conn, id, now).await?;
    Ok(())
}

/// A request to create a Service Account.
#[derive(Debug, Clone)]
pub struct NewServiceAccount {
    pub name: String,
    pub station_id: Option<Uuid>,
    pub role: Option<String>,
}

/// `CreateServiceAccount`: a Station Worker (`station_id`) or a role account, exactly one.
pub async fn create_service_account(
    conn: &mut PgConnection,
    principal: &Principal,
    input: &NewServiceAccount,
    now: OffsetDateTime,
) -> Result<ServiceAccountRow, ApiError> {
    if !policy::authorize(principal, &Action::CreateServiceAccount).is_allowed() {
        return Err(forbidden("creating Service Accounts"));
    }
    let by = principal.actor_ref().ok_or_else(ApiError::internal)?;
    let mut errors = Vec::new();
    if let Err(e) = text::required("/name", "name", &input.name, text::NAME_MAX) {
        errors.push(e);
    }
    let mut role = None;
    match (&input.station_id, &input.role) {
        (Some(_), Some(_)) => errors.push(FieldError::new(
            "/station_id",
            FieldCode::NotAllowed,
            "give either station_id (a Station Worker) or role, not both",
        )),
        (None, None) => errors.push(FieldError::new(
            "/role",
            FieldCode::Required,
            "give station_id (a Station Worker) or role",
        )),
        (None, Some(r)) => match parse_role("/role", r) {
            Ok(Role::Owner) => errors.push(FieldError::new(
                "/role",
                FieldCode::NotAllowed,
                "a Service Account is never the Owner",
            )),
            Ok(r) => role = Some(r),
            Err(e) => errors.push(e),
        },
        (Some(_), None) => {}
    }
    // the Station row is locked (ADR-0003), so it cannot be deleted before this account exists, and a delete
    // that came first is seen here
    if errors.is_empty()
        && let Some(station) = input.station_id
        && Locks::new().stations(conn, &[station]).await? == 0
    {
        errors.push(FieldError::new(
            "/station_id",
            FieldCode::InvalidReference,
            "no such Station",
        ));
    }
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    let id = new_id();
    accounts::insert_service_account(conn, id, &input.name, input.station_id, role, by, now)
        .await
        .map_err(|e| {
            if accounts::is_unique_violation(&e) {
                ApiError::conflict("A Service Account with this name exists.")
            } else if accounts::is_fk_violation(&e) {
                ApiError::field(FieldError::new(
                    "/station_id",
                    FieldCode::InvalidReference,
                    "no such Station",
                ))
            } else {
                e.into()
            }
        })?;
    accounts::get_service_account(conn, id)
        .await?
        .ok_or_else(ApiError::internal)
}
