//! Outcomes (SPEC §5.4).

use super::common::{
    IDEMPOTENCY_KEY_DOC, PageParams, Patch, ReadErrors, WriteErrors, allow, now, path_id, reply,
    write,
};
use crate::{
    app::outcomes as app,
    domain::{
        error::FieldError,
        policy::{Action, Read},
        time as wire_time,
    },
    http::{
        AppState, IdempotentReply,
        auth::Authed,
        extract::{IdempotencyKey, Json, Page},
        problem::ApiError,
    },
    page_schema,
    store::{
        outcomes::{self, Change, OutcomeRow},
        page::Paged,
    },
};
use axum::extract::{Path, State};
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;
use utoipa_axum::{router::OpenApiRouter, routes};

pub fn router() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(list_outcomes, create_outcome))
        .routes(routes!(get_outcome, update_outcome))
}

#[derive(Debug, Serialize, ToSchema)]
pub struct OutcomeOut {
    pub id: String,
    /// Always `outcome`.
    pub kind: &'static str,
    pub name: String,
    /// Where it stands now (at most 200 characters).
    pub now: Option<String>,
    pub description: Option<String>,
    pub created_at: String,
    pub updated_at: String,
}

impl From<OutcomeRow> for OutcomeOut {
    fn from(r: OutcomeRow) -> Self {
        OutcomeOut {
            id: r.id.to_string(),
            kind: "outcome",
            name: r.name,
            now: r.now,
            description: r.description,
            created_at: wire_time::format(r.created_at),
            updated_at: wire_time::format(r.updated_at),
        }
    }
}

page_schema!(OutcomePage, OutcomeOut);

/// Outcomes.
///
/// Ordered by `name`, then `id`.
#[utoipa::path(
    get, path = "/outcomes", tag = "outcomes", operation_id = "listOutcomes",
    security(("bearer" = [])), params(PageParams),
    responses((status = 200, description = "A page of Outcomes, ordered by name, then id", body = OutcomePage), ReadErrors)
)]
pub async fn list_outcomes(
    State(state): State<AppState>,
    Authed(p): Authed,
    page: Page,
) -> Result<Json<Paged<OutcomeOut>>, ApiError> {
    allow(&p, &Action::Read(Read::Outcomes), "reading Outcomes")?;
    let mut conn = state.pool.acquire().await?;
    let rows = outcomes::list(&mut conn, &page).await?;
    Ok(Json(Paged {
        data: rows.data.into_iter().map(Into::into).collect(),
        next_cursor: rows.next_cursor,
    }))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateOutcomeBody {
    /// At most 200 characters.
    pub name: String,
    /// At most 200 characters.
    pub now: Option<String>,
    /// At most 100,000 characters.
    pub description: Option<String>,
}

/// Create an Outcome.
#[utoipa::path(
    post, path = "/outcomes", tag = "outcomes", operation_id = "createOutcome",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CreateOutcomeBody,
    responses((status = 201, description = "The Outcome created", body = OutcomeOut), WriteErrors)
)]
pub async fn create_outcome(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<CreateOutcomeBody>,
) -> Result<IdempotentReply, ApiError> {
    let principal = p.clone();
    let b = body.clone();
    write(&state, &p, key, "POST", "/outcomes", &body, move |conn| {
        let (principal, b) = (principal.clone(), b.clone());
        Box::pin(async move {
            let row = app::create(
                conn,
                &principal,
                &b.name,
                b.now.as_deref(),
                b.description.as_deref(),
                now(),
            )
            .await?;
            reply(201, &OutcomeOut::from(row))
        })
    })
    .await
}

/// An Outcome.
#[utoipa::path(
    get, path = "/outcomes/{id}", tag = "outcomes", operation_id = "getOutcome",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Outcome id")),
    responses((status = 200, description = "The Outcome", body = OutcomeOut), ReadErrors)
)]
pub async fn get_outcome(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
) -> Result<Json<OutcomeOut>, ApiError> {
    allow(&p, &Action::Read(Read::Outcomes), "reading Outcomes")?;
    let mut conn = state.pool.acquire().await?;
    let row = outcomes::get(&mut conn, path_id(&id)?)
        .await?
        .ok_or_else(ApiError::not_found)?;
    Ok(Json(row.into()))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct UpdateOutcomeBody {
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub name: Patch<String>,
    /// `null` clears.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub now: Patch<String>,
    /// `null` clears.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub description: Patch<String>,
}

/// Change an Outcome; at least one field.
#[utoipa::path(
    patch, path = "/outcomes/{id}", tag = "outcomes", operation_id = "updateOutcome",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Outcome id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = UpdateOutcomeBody,
    responses((status = 200, description = "The Outcome changed", body = OutcomeOut), WriteErrors)
)]
pub async fn update_outcome(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<UpdateOutcomeBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let b = body.clone();
    write(
        &state,
        &p,
        key,
        "PATCH",
        &format!("/outcomes/{id}"),
        &body,
        move |conn| {
            let (principal, b) = (principal.clone(), b.clone());
            Box::pin(async move {
                let name: Result<Option<String>, FieldError> = b.name.required("/name", "name");
                let name = name.map_err(ApiError::field)?;
                let (now_text, description) = (b.now.nullable(), b.description.nullable());
                let change = Change {
                    name: name.as_deref(),
                    now: now_text.as_ref().map(|v| v.as_deref()),
                    description: description.as_ref().map(|v| v.as_deref()),
                };
                let row = app::update(conn, &principal, id, &change, now()).await?;
                reply(200, &OutcomeOut::from(row))
            })
        },
    )
    .await
}
