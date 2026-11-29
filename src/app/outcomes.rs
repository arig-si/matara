//! Outcomes (SPEC §5.4): create and change need `member+` and `outcomes:write`.

use crate::{
    domain::{
        ids::{Uuid, new_id},
        policy::{self, Action},
        principal::Principal,
        text,
    },
    http::problem::ApiError,
    store::outcomes::{self, Change, OutcomeRow},
};
use sqlx::PgConnection;
use time::OffsetDateTime;

const NOW_MAX: usize = 200;

fn check(
    errors: &mut Vec<crate::domain::error::FieldError>,
    r: Result<(), crate::domain::error::FieldError>,
) {
    if let Err(e) = r {
        errors.push(e);
    }
}

pub async fn create(
    conn: &mut PgConnection,
    principal: &Principal,
    name: &str,
    now_text: Option<&str>,
    description: Option<&str>,
    at: OffsetDateTime,
) -> Result<OutcomeRow, ApiError> {
    if !policy::authorize(principal, &Action::CreateOutcome).is_allowed() {
        return Err(ApiError::forbidden(
            "The credential does not allow creating Outcomes.",
        ));
    }
    let by = principal.actor_ref().ok_or_else(ApiError::internal)?;
    let mut errors = Vec::new();
    check(
        &mut errors,
        text::required("/name", "name", name, text::NAME_MAX),
    );
    if let Some(n) = now_text {
        check(&mut errors, text::optional("/now", "now", n, NOW_MAX));
    }
    if let Some(d) = description {
        check(
            &mut errors,
            text::optional("/description", "description", d, text::LONG_TEXT_MAX),
        );
    }
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    let id = new_id();
    outcomes::insert(conn, id, name, now_text, description, by, at).await?;
    outcomes::get(conn, id)
        .await?
        .ok_or_else(ApiError::internal)
}

pub async fn update(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
    c: &Change<'_>,
    at: OffsetDateTime,
) -> Result<OutcomeRow, ApiError> {
    if !policy::authorize(principal, &Action::ChangeOutcome).is_allowed() {
        return Err(ApiError::forbidden(
            "The credential does not allow changing Outcomes.",
        ));
    }
    let by = principal.actor_ref().ok_or_else(ApiError::internal)?;
    let mut errors = Vec::new();
    if let Some(n) = c.name {
        check(
            &mut errors,
            text::required("/name", "name", n, text::NAME_MAX),
        );
    }
    if let Some(Some(n)) = c.now {
        check(&mut errors, text::optional("/now", "now", n, NOW_MAX));
    }
    if let Some(Some(d)) = c.description {
        check(
            &mut errors,
            text::optional("/description", "description", d, text::LONG_TEXT_MAX),
        );
    }
    if c.name.is_none() && c.now.is_none() && c.description.is_none() {
        errors.push(crate::domain::error::FieldError::new(
            "",
            crate::domain::error::FieldCode::Required,
            "at least one of name, now, description is required",
        ));
    }
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    if outcomes::get(conn, id).await?.is_none() {
        return Err(ApiError::not_found());
    }
    outcomes::update(conn, id, c, by, at).await?;
    outcomes::get(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)
}
