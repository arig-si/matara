use super::{run, tx::Locks};
use crate::{
    app::work::{event_actor, finished, question_event},
    domain::{
        error::{FieldCode, FieldError},
        ids::{Uuid, new_id},
        policy::{self, Action},
        principal::{Actor, Principal},
        question::{self, Direction, Party, QuestionState},
        text,
    },
    http::problem::ApiError,
    store::{
        questions::{self as store, NewQuestion, QuestionRow},
        work::{self as work_store, ItemRow},
    },
};
use serde_json::{Value, json};
use sqlx::PgConnection;
use time::OffsetDateTime;

fn allow(p: &Principal, a: &Action, what: &str) -> Result<(), ApiError> {
    if policy::authorize(p, a).is_allowed() {
        Ok(())
    } else {
        Err(ApiError::forbidden(format!(
            "The credential does not allow {what}."
        )))
    }
}

fn field(pointer: &str, code: FieldCode, detail: &str) -> ApiError {
    ApiError::field(FieldError::new(pointer, code, detail))
}

fn party_json(p: Party) -> Value {
    json!({"kind": p.kind(), "id": p.id().to_string()})
}

async fn item(conn: &mut PgConnection, id: Uuid) -> Result<ItemRow, ApiError> {
    work_store::get_item(conn, id)
        .await?
        .ok_or_else(ApiError::internal)
}

fn asked_party(dir: Direction, it: &ItemRow) -> Option<Party> {
    match dir {
        Direction::ToSupplier => Some(Party::Station(it.supplying_station_id)),
        Direction::ToCustomer => match it.customer_station_id {
            Some(s) => Some(Party::Station(s)),
            None => question::work_order_party(
                it.customer_user_id,
                it.submitted_by_user_id,
                it.submitted_by_service_account_id,
            ),
        },
    }
}

#[derive(Debug, Clone)]
pub struct AskIn {
    pub text: String,
    pub wait: bool,
    pub regarding_id: Option<Uuid>,
}

pub async fn ask(
    conn: &mut PgConnection,
    p: &Principal,
    item_id: Uuid,
    i: &AskIn,
    at: OffsetDateTime,
) -> Result<QuestionRow, ApiError> {
    let it = work_store::get_visible(conn, p, item_id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    allow(
        p,
        &Action::AskQuestion {
            supplier: it.supplying_station_id,
            customer_station: it.customer_station_id,
        },
        "asking Questions about this Work Item",
    )?;
    text::required("/text", "text", &i.text, question::TEXT_MAX).map_err(ApiError::field)?;
    let Actor::StationWorker {
        station_id,
        service_account_id,
        ..
    } = p.actor
    else {
        return Err(ApiError::internal());
    };
    let dir = question::direction(station_id, it.supplying_station_id, it.customer_station_id)
        .ok_or_else(ApiError::internal)?;
    let asked_to = asked_party(dir, &it).ok_or_else(ApiError::internal)?;
    if let Some(r) = i.regarding_id {
        let found = store::get(conn, r).await?.is_some_and(|q| {
            q.work_order_id == it.work_order_id && q.asked_to() == Some(Party::Station(station_id))
        });
        if !found {
            return Err(field(
                "/regarding_id",
                FieldCode::InvalidReference,
                "not a Question of this Work Order asked to this Station",
            ));
        }
        if dir != Direction::ToCustomer {
            return Err(field(
                "/regarding_id",
                FieldCode::NotAllowed,
                "a Question is forwarded only to the asking Station's own customer",
            ));
        }
    }
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[it.work_order_id]).await?;
    let it = item(conn, item_id).await?;
    finished(&it)?;
    if let Some(r) = i.regarding_id {
        let forwarded = store::get(conn, r).await?.ok_or_else(ApiError::internal)?;
        if forwarded.state != QuestionState::Open.as_str() {
            let mut e = ApiError::invalid_state("The forwarded Question is no longer open.");
            e.errors.push(FieldError::new(
                "/regarding_id",
                FieldCode::NotAllowed,
                "the forwarded Question is no longer open",
            ));
            return Err(e);
        }
    }
    let id = new_id();
    store::insert(
        conn,
        &NewQuestion {
            id,
            work_item_id: it.id,
            work_order_id: it.work_order_id,
            asked_by_station_id: station_id,
            asked_by_service_account_id: service_account_id,
            asked_to,
            text: &i.text,
            wait: i.wait,
            regarding_id: i.regarding_id,
            at,
        },
    )
    .await?;
    let mut e = question_event(at, "question_asked", &actor, &it);
    if let Party::Station(s) = asked_to {
        e.target_station_id = Some(s);
    }
    e.detail = json!({
        "question_id": id.to_string(), "text": i.text, "wait": i.wait, "asked_to": party_json(asked_to),
        "regarding_id": i.regarding_id.map(|r| r.to_string()),
    });
    run::append(conn, &mut locks, &[e]).await?;
    store::get(conn, id).await?.ok_or_else(ApiError::internal)
}

pub async fn answer(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    answer: &str,
    at: OffsetDateTime,
) -> Result<QuestionRow, ApiError> {
    let q = store::get_visible(conn, p, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    let asked = q.asked_to().ok_or_else(ApiError::internal)?;
    allow(
        p,
        &Action::AnswerQuestion { asked },
        "answering this Question",
    )?;
    text::required("/answer", "answer", answer, question::TEXT_MAX).map_err(ApiError::field)?;
    let by = p.actor_ref().ok_or_else(ApiError::internal)?;
    let by_station = match p.actor {
        Actor::StationWorker { station_id, .. } => Some(station_id),
        _ => None,
    };
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[q.work_order_id]).await?;
    let q = store::get(conn, id).await?.ok_or_else(ApiError::internal)?;
    if q.state != QuestionState::Open.as_str() {
        return Err(ApiError::invalid_state(format!(
            "The Question is {}; it is answered once.",
            q.state
        )));
    }
    store::set_answer(conn, id, answer, by, by_station, at).await?;
    let it = item(conn, q.work_item_id).await?;
    let mut e = question_event(at, "question_answered", &actor, &it);
    e.target_station_id = Some(q.asked_by_station_id);
    e.detail = json!({"question_id": id.to_string(), "answer": answer});
    run::append(conn, &mut locks, &[e]).await?;
    store::get(conn, id).await?.ok_or_else(ApiError::internal)
}
