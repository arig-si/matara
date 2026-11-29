use super::{
    common::{
        Filters, IDEMPOTENCY_KEY_DOC, PageParams, ReadErrors, WriteErrors, now, path_id, reply,
        write,
    },
    work::read_work,
};
use crate::{
    app::repositories as app,
    domain::time as wire_time,
    http::{
        AppState, IdempotentReply,
        auth::Authed,
        extract::{IdempotencyKey, Json, Page},
        problem::ApiError,
    },
    page_schema,
    store::{
        page::Paged,
        repositories::{self as store, RepositoryRow},
        work as work_store,
    },
};
use axum::extract::{Path, State};
use serde::{Deserialize, Serialize};
use utoipa::{IntoParams, ToSchema};
use utoipa_axum::{router::OpenApiRouter, routes};

pub fn router() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(create_repository))
        .routes(routes!(list_repositories))
}

#[derive(Debug, Serialize, ToSchema)]
pub struct RepositoryOut {
    pub id: String,
    /// Always `repository`.
    pub kind: &'static str,
    pub work_order_id: String,
    /// Unique in the Work Order: letters, digits, `-` and `_`, starting with a letter or digit, at most 63.
    pub name: String,
    /// Part of what the Work Order delivers.
    pub deliverable: bool,
    pub created_at: String,
}

impl From<RepositoryRow> for RepositoryOut {
    fn from(r: RepositoryRow) -> Self {
        RepositoryOut {
            id: r.id.to_string(),
            kind: "repository",
            work_order_id: r.work_order_id.to_string(),
            name: r.name,
            deliverable: r.deliverable,
            created_at: wire_time::format(r.created_at),
        }
    }
}

page_schema!(RepositoryPage, RepositoryOut);

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateRepositoryBody {
    /// Letters, digits, `-` and `_`, starting with a letter or digit, at most 63 characters; unique in the Work Order.
    #[serde(default)]
    pub name: String,
    /// Part of what the Work Order delivers. Default `false`.
    #[serde(default)]
    pub deliverable: bool,
}

/// Create a Repository in a Work Item's Work Order.
///
/// By a Worker of the item's supplying Station, until the item is accepted or cancelled (then 409 `invalid_state`). Matara keeps
/// the record only; the content lives in the Floor's git service. A name the Work Order already has is 409
/// `conflict`. Writes `repository_created` on the Work Item.
#[utoipa::path(
    post, path = "/work_items/{id}/repositories", tag = "repositories", operation_id = "createRepository",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Work Item id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CreateRepositoryBody,
    responses((status = 201, description = "The Repository created", body = RepositoryOut), WriteErrors)
)]
pub async fn create_repository(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<CreateRepositoryBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let b = body.clone();
    write(
        &state,
        &p,
        key,
        "POST",
        &format!("/work_items/{id}/repositories"),
        &body,
        move |conn| {
            let (principal, b) = (principal.clone(), b.clone());
            Box::pin(async move {
                let row = app::create(conn, &principal, id, &b.name, b.deliverable, now()).await?;
                reply(201, &RepositoryOut::from(row))
            })
        },
    )
    .await
}

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
struct RepositoryFilterParams {
    /// `true` or `false`.
    deliverable: Option<bool>,
}

/// A Work Order's Repositories.
///
/// Ordered by `name`, then `id`. Readable by whoever may read the Work Order.
#[utoipa::path(
    get, path = "/work_orders/{id}/repositories", tag = "repositories", operation_id = "listRepositories",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Work Order id"), PageParams, RepositoryFilterParams),
    responses((status = 200, description = "A page of Repositories, ordered by name, then id", body = RepositoryPage), ReadErrors)
)]
pub async fn list_repositories(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<RepositoryOut>>, ApiError> {
    read_work(&p)?;
    let id = path_id(&id)?;
    let deliverable = filters.bool("deliverable")?;
    let mut conn = state.pool.acquire().await?;
    work_store::get_readable_work_order(&mut conn, &p, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    let rows = store::list_for_work_order(&mut conn, id, deliverable, &page).await?;
    Ok(Json(Paged {
        data: rows.data.into_iter().map(Into::into).collect(),
        next_cursor: rows.next_cursor,
    }))
}
