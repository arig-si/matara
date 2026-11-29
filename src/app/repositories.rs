use super::{run, tx::Locks};
use crate::{
    app::work::{ev, event_actor},
    domain::{
        error::{FieldCode, FieldError},
        ids::{Uuid, new_id},
        policy::{self, Action},
        principal::Principal,
        repository,
    },
    http::problem::ApiError,
    store::{
        repositories::{self as store, NewRepository, RepositoryRow},
        work as work_store,
    },
};
use serde_json::json;
use sqlx::PgConnection;
use time::OffsetDateTime;

pub async fn create(
    conn: &mut PgConnection,
    p: &Principal,
    item_id: Uuid,
    name: &str,
    deliverable: bool,
    at: OffsetDateTime,
) -> Result<RepositoryRow, ApiError> {
    let it = work_store::get_visible(conn, p, item_id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    if !policy::authorize(
        p,
        &Action::CreateRepository {
            supplier: it.supplying_station_id,
        },
    )
    .is_allowed()
    {
        return Err(ApiError::forbidden(
            "The credential does not allow creating Repositories for this Work Item.",
        ));
    }
    repository::check_name("/name", name).map_err(ApiError::field)?;
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[it.work_order_id]).await?;
    let it = work_store::get_item(conn, item_id)
        .await?
        .ok_or_else(ApiError::internal)?;
    crate::app::work::finished(&it)?;
    if store::named(conn, it.work_order_id, name).await?.is_some() {
        let detail = format!("The Work Order already has a Repository named {name}.");
        let mut e = ApiError::conflict(&detail);
        e.errors
            .push(FieldError::new("/name", FieldCode::NotAllowed, detail));
        return Err(e);
    }
    let id = new_id();
    store::insert(
        conn,
        &NewRepository {
            id,
            work_order_id: it.work_order_id,
            name,
            deliverable,
            at,
        },
    )
    .await?;
    let mut e = ev(at, "repository_created", &actor, &it);
    e.detail = json!({"repository_id": id.to_string(), "name": name, "deliverable": deliverable});
    run::append(conn, &mut locks, &[e]).await?;
    store::get(conn, id).await?.ok_or_else(ApiError::internal)
}
