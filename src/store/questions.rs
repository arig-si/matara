use crate::{
    domain::{
        ids::Uuid,
        principal::{ActorRef, Principal},
        question::Party,
        time as wire_time,
    },
    http::{extract::Page, problem::ApiError},
    store::{
        keyset,
        page::{self, Paged},
        visibility::work_item_filter,
    },
};
use serde_json::json;
use sqlx::{AssertSqlSafe, FromRow, PgConnection};
use time::OffsetDateTime;

#[derive(Debug, Clone, FromRow)]
pub struct QuestionRow {
    pub id: Uuid,
    pub work_item_id: Uuid,
    pub work_order_id: Uuid,
    pub asked_by_station_id: Uuid,
    pub asked_by_service_account_id: Uuid,
    pub asked_by_name: String,
    pub asked_to_kind: String,
    pub asked_to_station_id: Option<Uuid>,
    pub asked_to_user_id: Option<Uuid>,
    pub asked_to_service_account_id: Option<Uuid>,
    pub asked_to_name: String,
    pub text: String,
    pub wait: bool,
    pub regarding_id: Option<Uuid>,
    pub state: String,
    pub answer: Option<String>,
    pub answered_by_kind: Option<String>,
    pub answered_by_id: Option<Uuid>,
    pub answered_by_station_id: Option<Uuid>,
    pub answered_by_name: Option<String>,
    pub answered_at: Option<OffsetDateTime>,
    pub closed_at: Option<OffsetDateTime>,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

impl QuestionRow {
    pub fn asked_to(&self) -> Option<Party> {
        let id = self
            .asked_to_station_id
            .or(self.asked_to_user_id)
            .or(self.asked_to_service_account_id)?;
        Party::from_parts(&self.asked_to_kind, id)
    }
}

const SELECT: &str = "SELECT q.id, q.work_item_id, q.work_order_id, q.asked_by_station_id, \
    q.asked_by_service_account_id, COALESCE(sb.name, '') AS asked_by_name, q.asked_to_kind, q.asked_to_station_id, \
    q.asked_to_user_id, q.asked_to_service_account_id, COALESCE(st.name, ut.name, at.name, '') AS asked_to_name, \
    q.text, q.wait, q.regarding_id, q.state, q.answer, q.answered_by_kind, q.answered_by_id, \
    q.answered_by_station_id, \
    CASE WHEN q.answered_by_station_id IS NOT NULL THEN sa_st.name \
         WHEN q.answered_by_kind = 'user' THEN ua.name \
         WHEN q.answered_by_kind = 'service_account' THEN saa.name END AS answered_by_name, \
    q.answered_at, q.closed_at, q.created_at, q.updated_at \
    FROM questions q JOIN work_items w ON w.id = q.work_item_id \
    LEFT JOIN stations sb ON sb.id = q.asked_by_station_id \
    LEFT JOIN stations st ON st.id = q.asked_to_station_id \
    LEFT JOIN users ut ON ut.id = q.asked_to_user_id \
    LEFT JOIN service_accounts at ON at.id = q.asked_to_service_account_id \
    LEFT JOIN stations sa_st ON sa_st.id = q.answered_by_station_id \
    LEFT JOIN users ua ON q.answered_by_kind = 'user' AND ua.id = q.answered_by_id \
    LEFT JOIN service_accounts saa ON q.answered_by_kind = 'service_account' AND saa.id = q.answered_by_id ";

pub struct NewQuestion<'a> {
    pub id: Uuid,
    pub work_item_id: Uuid,
    pub work_order_id: Uuid,
    pub asked_by_station_id: Uuid,
    pub asked_by_service_account_id: Uuid,
    pub asked_to: Party,
    pub text: &'a str,
    pub wait: bool,
    pub regarding_id: Option<Uuid>,
    pub at: OffsetDateTime,
}

pub async fn insert(conn: &mut PgConnection, n: &NewQuestion<'_>) -> Result<(), sqlx::Error> {
    let pick = |want: &str| (n.asked_to.kind() == want).then_some(n.asked_to.id());
    sqlx::query(
        "INSERT INTO questions (id, work_item_id, work_order_id, asked_by_station_id, asked_by_service_account_id, \
            asked_to_kind, asked_to_station_id, asked_to_user_id, asked_to_service_account_id, text, wait, \
            regarding_id, state, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, 'open', $13, $13)",
    )
    .bind(n.id)
    .bind(n.work_item_id)
    .bind(n.work_order_id)
    .bind(n.asked_by_station_id)
    .bind(n.asked_by_service_account_id)
    .bind(n.asked_to.kind())
    .bind(pick("station"))
    .bind(pick("user"))
    .bind(pick("service_account"))
    .bind(n.text)
    .bind(n.wait)
    .bind(n.regarding_id)
    .bind(n.at)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn get(conn: &mut PgConnection, id: Uuid) -> Result<Option<QuestionRow>, sqlx::Error> {
    sqlx::query_as(AssertSqlSafe(format!("{SELECT}WHERE q.id = $1")))
        .bind(id)
        .fetch_optional(conn)
        .await
}

pub async fn get_visible(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
) -> Result<Option<QuestionRow>, sqlx::Error> {
    let f = work_item_filter(principal, "w", 2);
    let mut q = sqlx::query_as(AssertSqlSafe(format!(
        "{SELECT}WHERE q.id = $1 AND {}",
        f.sql
    )))
    .bind(id);
    for v in &f.values {
        q = q.bind(*v);
    }
    q.fetch_optional(conn).await
}

pub async fn list_for_item(
    conn: &mut PgConnection,
    work_item_id: Uuid,
    state: Option<&str>,
    page: &Page,
) -> Result<Paged<QuestionRow>, ApiError> {
    let item = work_item_id.to_string();
    let mut pairs: Vec<(&str, &str)> = vec![("work_item_id", item.as_str())];
    if let Some(s) = state {
        pairs.push(("state", s));
    }
    let filter = page::filter_hash("created_at_id", &pairs);
    let (after_at, after_id) = keyset::name_id(page::after(page, &filter)?)?.unzip();
    let rows: Vec<QuestionRow> = sqlx::query_as(AssertSqlSafe(format!(
        "{SELECT}WHERE q.work_item_id = $1 AND ($2::text IS NULL OR q.state = $2) \
           AND ($3::text IS NULL OR (q.created_at, q.id) > ($3::timestamptz, $4)) \
         ORDER BY q.created_at, q.id LIMIT $5"
    )))
    .bind(work_item_id)
    .bind(state)
    .bind(after_at)
    .bind(after_id)
    .bind(page::fetch_size(page.limit))
    .fetch_all(conn)
    .await?;
    Ok(page::finish(rows, page.limit, &filter, |r| {
        vec![
            json!(wire_time::format(r.created_at)),
            json!(r.id.to_string()),
        ]
    }))
}

pub async fn set_answer(
    conn: &mut PgConnection,
    id: Uuid,
    answer: &str,
    by: ActorRef,
    by_station: Option<Uuid>,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE questions SET state = 'answered', answer = $2, answered_by_kind = $3, answered_by_id = $4, \
                answered_by_station_id = $5, answered_at = $6, updated_at = $6 WHERE id = $1 AND state = 'open'",
    )
    .bind(id)
    .bind(answer)
    .bind(by.kind())
    .bind(by.id())
    .bind(by_station)
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn close_open(
    conn: &mut PgConnection,
    work_item_id: Uuid,
    at: OffsetDateTime,
) -> Result<Vec<Uuid>, sqlx::Error> {
    let mut ids: Vec<(Uuid, OffsetDateTime)> = sqlx::query_as(
        "UPDATE questions SET state = 'closed', closed_at = $2, updated_at = $2 \
         WHERE work_item_id = $1 AND state = 'open' RETURNING id, created_at",
    )
    .bind(work_item_id)
    .bind(at)
    .fetch_all(conn)
    .await?;
    ids.sort_by_key(|(id, created)| (*created, *id));
    Ok(ids.into_iter().map(|(id, _)| id).collect())
}
