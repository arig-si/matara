use super::{
    common::{
        Filters, IDEMPOTENCY_KEY_DOC, PageParams, ReadErrors, WriteErrors, now, path_id, reply,
        write,
    },
    work::{Channel, read_work},
};
use crate::{
    app::questions::{self as app, AskIn},
    domain::{
        error::{FieldCode, FieldError},
        ids::{Uuid, parse_id},
        principal::Principal,
        question::QuestionState,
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
        page::Paged,
        questions::{self as store, QuestionRow},
        work as work_store,
    },
};
use axum::extract::{Path, State};
use serde::{Deserialize, Serialize};
use utoipa::{IntoParams, ToSchema};
use utoipa_axum::{router::OpenApiRouter, routes};

pub fn router() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(list_questions, ask_question))
        .routes(routes!(get_question, answer_question))
}

#[derive(Debug, Serialize, ToSchema)]
pub struct QuestionActorOut {
    /// `station`, `user` or `service_account`.
    pub kind: &'static str,
    pub id: String,
    pub name: String,
    /// The Station Worker that acted for the Station, when one did.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub service_account_id: Option<String>,
}

#[derive(Debug, Serialize, ToSchema)]
pub struct QuestionOut {
    pub id: String,
    /// Always `question`.
    pub kind: &'static str,
    /// The Work Item the Question is about.
    pub work_item_id: String,
    pub work_order_id: String,
    /// The supplier of a Work Item, acting through a Station Worker.
    pub asked_by: QuestionActorOut,
    /// That item's customer (a Station, or for a Work Order a User or Service Account), or the supplier of a
    /// child item the asking Station requested.
    pub asked_to: QuestionActorOut,
    pub text: String,
    /// The asker cannot continue until it is answered. Matara only records it.
    pub wait: bool,
    /// The Question this one forwards to the asking Station's own customer.
    pub regarding_id: Option<String>,
    /// `open`, `answered` or `closed` (its item was accepted or cancelled before it was answered).
    pub state: String,
    pub answer: Option<String>,
    pub answered_by: Option<QuestionActorOut>,
    pub answered_at: Option<String>,
    pub closed_at: Option<String>,
    pub created_at: String,
    pub updated_at: String,
}

fn kind_of(k: &str) -> &'static str {
    match k {
        "station" => "station",
        "service_account" => "service_account",
        _ => "user",
    }
}

impl From<QuestionRow> for QuestionOut {
    fn from(r: QuestionRow) -> Self {
        let s = |u: Uuid| u.to_string();
        let asked_to = r
            .asked_to_station_id
            .or(r.asked_to_user_id)
            .or(r.asked_to_service_account_id)
            .unwrap_or_else(Uuid::nil);
        let answered_by = match (
            r.answered_by_station_id,
            &r.answered_by_kind,
            r.answered_by_id,
        ) {
            (Some(st), _, by) => Some(QuestionActorOut {
                kind: "station",
                id: s(st),
                name: r.answered_by_name.clone().unwrap_or_default(),
                service_account_id: by.map(s),
            }),
            (None, Some(k), Some(by)) => Some(QuestionActorOut {
                kind: kind_of(k),
                id: s(by),
                name: r.answered_by_name.clone().unwrap_or_default(),
                service_account_id: None,
            }),
            _ => None,
        };
        QuestionOut {
            id: s(r.id),
            kind: "question",
            work_item_id: s(r.work_item_id),
            work_order_id: s(r.work_order_id),
            asked_by: QuestionActorOut {
                kind: "station",
                id: s(r.asked_by_station_id),
                name: r.asked_by_name,
                service_account_id: Some(s(r.asked_by_service_account_id)),
            },
            asked_to: QuestionActorOut {
                kind: kind_of(&r.asked_to_kind),
                id: s(asked_to),
                name: r.asked_to_name,
                service_account_id: None,
            },
            text: r.text,
            wait: r.wait,
            regarding_id: r.regarding_id.map(s),
            state: r.state,
            answer: r.answer,
            answered_by,
            answered_at: r.answered_at.map(wire_time::format),
            closed_at: r.closed_at.map(wire_time::format),
            created_at: wire_time::format(r.created_at),
            updated_at: wire_time::format(r.updated_at),
        }
    }
}

page_schema!(QuestionPage, QuestionOut);

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
struct QuestionFilterParams {
    /// `open`, `answered` or `closed`.
    state: Option<String>,
}

/// A Work Item's Questions.
///
/// Ordered by `created_at`, then `id`. Readable by whoever may read the Work Item.
#[utoipa::path(
    get, path = "/work_items/{id}/questions", tag = "questions", operation_id = "listQuestions",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Work Item id"), PageParams, QuestionFilterParams),
    responses((status = 200, description = "A page of Questions, ordered by created_at, then id", body = QuestionPage), ReadErrors)
)]
pub async fn list_questions(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<QuestionOut>>, ApiError> {
    read_work(&p)?;
    let id = path_id(&id)?;
    let st = match filters.text("state") {
        None => None,
        Some(v) if QuestionState::parse(v).is_some() => Some(v.to_owned()),
        Some(_) => {
            return Err(ApiError::field(FieldError::invalid_format(
                "state",
                "state must be open, answered or closed",
            )));
        }
    };
    let mut conn = state.pool.acquire().await?;
    work_store::get_visible(&mut conn, &p, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    let rows = store::list_for_item(&mut conn, id, st.as_deref(), &page).await?;
    Ok(Json(Paged {
        data: rows.data.into_iter().map(Into::into).collect(),
        next_cursor: rows.next_cursor,
    }))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AskBody {
    /// At most 20,000 characters.
    #[serde(default)]
    pub text: String,
    /// The asker cannot continue until it is answered. Default `false`.
    #[serde(default)]
    pub wait: bool,
    /// A Question asked to the asking Station that this one forwards to that Station's own customer.
    pub regarding_id: Option<String>,
}

/// Ask a Question about a Work Item.
///
/// By the Station Worker of the item's supplier, to the item's customer (a Station, or for a Work Order its
/// `customer` User, else whoever submitted it), or by the Station Worker of the item's customer Station, to the
/// item's supplier. Refused with 409 `invalid_state` once the item is accepted or cancelled. Writes `question_asked`.
#[utoipa::path(
    post, path = "/work_items/{id}/questions", tag = "questions", operation_id = "askQuestion",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Work Item id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = AskBody,
    responses((status = 201, description = "The Question asked", body = QuestionOut), WriteErrors)
)]
pub async fn ask_question(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<AskBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let regarding_id = body
        .regarding_id
        .as_deref()
        .map(|s| {
            parse_id(s).ok_or_else(|| {
                ApiError::field(FieldError::new(
                    "/regarding_id",
                    FieldCode::InvalidReference,
                    "/regarding_id does not name a record",
                ))
            })
        })
        .transpose()?;
    let input = AskIn {
        text: body.text.clone(),
        wait: body.wait,
        regarding_id,
    };
    let principal = p.clone();
    write(
        &state,
        &p,
        key,
        "POST",
        &format!("/work_items/{id}/questions"),
        &body,
        move |conn| {
            let (principal, input) = (principal.clone(), input.clone());
            Box::pin(async move {
                let row = app::ask(conn, &principal, id, &input, now()).await?;
                reply(201, &QuestionOut::from(row))
            })
        },
    )
    .await
}

/// A Question.
#[utoipa::path(
    get, path = "/questions/{id}", tag = "questions", operation_id = "getQuestion",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Question id")),
    responses((status = 200, description = "The Question", body = QuestionOut), ReadErrors)
)]
pub async fn get_question(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
) -> Result<Json<QuestionOut>, ApiError> {
    read_work(&p)?;
    let mut conn = state.pool.acquire().await?;
    let row = store::get_visible(&mut conn, &p, path_id(&id)?)
        .await?
        .ok_or_else(ApiError::not_found)?;
    Ok(Json(row.into()))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AnswerBody {
    /// At most 20,000 characters.
    #[serde(default)]
    pub answer: String,
}

/// Answer a Question.
///
/// By the Actor asked: a Worker of the Station asked, or the User or Service Account asked. A Question is answered
/// once: an answered or closed one is refused with 409 `invalid_state`. Writes `question_answered`.
#[utoipa::path(
    patch, path = "/questions/{id}", tag = "questions", operation_id = "answerQuestion",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Question id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = AnswerBody,
    responses((status = 200, description = "The Question answered", body = QuestionOut), WriteErrors)
)]
pub async fn answer_question(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<AnswerBody>,
) -> Result<IdempotentReply, ApiError> {
    answer_cmd(&state, &p, key, Channel::Rest, path_id(&id)?, body).await
}

pub async fn answer_cmd(
    state: &AppState,
    p: &Principal,
    key: IdempotencyKey,
    ch: Channel,
    id: Uuid,
    body: AnswerBody,
) -> Result<IdempotentReply, ApiError> {
    let answer = body.answer.clone();
    let principal = p.clone();
    let (method, route) = ch.route(
        "PATCH",
        format!("/questions/{id}"),
        &format!("answer_question {id}"),
    );
    write(state, p, key, method, &route, &body, move |conn| {
        let (principal, answer) = (principal.clone(), answer.clone());
        Box::pin(async move {
            let row = app::answer(conn, &principal, id, &answer, now()).await?;
            reply(200, &QuestionOut::from(row))
        })
    })
    .await
}
