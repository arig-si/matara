//! SPEC §1.4 / ADR-0005: keyset pagination against a real table.

mod support;

use matara::{
    http::extract::Page,
    store::page::{self, Paged},
};
use serde_json::json;
use support::pg::TestDb;
use uuid::Uuid;

#[derive(Debug, sqlx::FromRow, serde::Serialize)]
struct Row {
    id: Uuid,
    name: String,
}

const ORDER: &str = "name_asc_id_asc";

/// Outcomes ordered by `name, id`: the shape every collection has (a total order ending in `id`).
async fn list(
    db: &TestDb,
    query: Option<&str>,
    prefix: Option<&str>,
) -> Result<Paged<Row>, matara::http::problem::ApiError> {
    let p = Page::parse(query)?;
    let filters: Vec<(&str, &str)> = prefix.map(|v| ("prefix", v)).into_iter().collect();
    let f = page::filter_hash(ORDER, &filters);
    let after = page::after(&p, &f)?;
    let (after_name, after_id) = match after.as_deref() {
        Some([n, i]) => (
            Some(n.as_str().unwrap_or_default().to_owned()),
            i.as_str().and_then(|s| s.parse::<Uuid>().ok()),
        ),
        Some(_) => return Err(matara::http::problem::ApiError::invalid_cursor()),
        None => (None, None),
    };
    let rows: Vec<Row> = sqlx::query_as(
        "SELECT id, name FROM outcomes
         WHERE ($1::text IS NULL OR name LIKE $1 || '%')
           AND ($2::text IS NULL OR (name, id) > ($2, $3))
         ORDER BY name, id LIMIT $4",
    )
    .bind(prefix)
    .bind(&after_name)
    .bind(after_id)
    .bind(page::fetch_size(p.limit))
    .fetch_all(&db.pool)
    .await?;
    Ok(page::finish(rows, p.limit, &f, |r| {
        vec![json!(r.name), json!(r.id.to_string())]
    }))
}

async fn seed(db: &TestDb, names: &[&str]) {
    for n in names {
        sqlx::query("INSERT INTO outcomes (id, name, created_by_kind, created_by_id, created_at, updated_at) VALUES ($1, $2, 'user', $1, now(), now())")
            .bind(Uuid::now_v7())
            .bind(*n)
            .execute(&db.pool)
            .await
            .unwrap();
    }
}

#[tokio::test]
async fn walking_the_cursors_yields_every_row_once_in_the_documented_order_even_with_ties() {
    let db = TestDb::new().await;
    // many equal names: only `id` breaks the ties
    let mut names = vec!["dup"; 7];
    names.extend(["a", "b", "c", "zz"]);
    seed(&db, &names).await;
    let mut seen = Vec::new();
    let mut query = "limit=3".to_owned();
    let mut pages = 0;
    loop {
        let p = list(&db, Some(&query), None).await.unwrap();
        assert!(p.data.len() <= 3);
        seen.extend(p.data);
        pages += 1;
        match p.next_cursor {
            Some(c) => query = format!("limit=3&after={c}"),
            None => break,
        }
    }
    assert_eq!(pages, 4);
    assert_eq!(seen.len(), 11);
    let keys: Vec<_> = seen.iter().map(|r| (r.name.clone(), r.id)).collect();
    let mut sorted = keys.clone();
    sorted.sort();
    sorted.dedup();
    assert_eq!(keys, sorted, "ordered by (name, id), no row twice");
}

#[tokio::test]
async fn rows_added_between_pages_do_not_shift_the_walk() {
    let db = TestDb::new().await;
    seed(&db, &["b", "d", "f"]).await;
    let first = list(&db, Some("limit=2"), None).await.unwrap();
    assert_eq!(
        first
            .data
            .iter()
            .map(|r| r.name.as_str())
            .collect::<Vec<_>>(),
        ["b", "d"]
    );
    seed(&db, &["a", "c"]).await; // an offset would now repeat "d"
    let second = list(
        &db,
        Some(&format!("limit=2&after={}", first.next_cursor.unwrap())),
        None,
    )
    .await
    .unwrap();
    assert_eq!(
        second
            .data
            .iter()
            .map(|r| r.name.as_str())
            .collect::<Vec<_>>(),
        ["f"]
    );
    assert!(second.next_cursor.is_none());
}

#[tokio::test]
async fn a_cursor_from_other_filters_is_400_invalid_cursor() {
    let db = TestDb::new().await;
    seed(&db, &["a1", "a2", "a3", "b1"]).await;
    let first = list(&db, Some("limit=1"), Some("a")).await.unwrap();
    let cursor = first.next_cursor.unwrap();
    let e = list(&db, Some(&format!("limit=1&after={cursor}")), Some("b"))
        .await
        .unwrap_err();
    assert_eq!((e.status, e.code.as_str()), (400, "invalid_cursor"));
    let e = list(&db, Some(&format!("limit=1&after={cursor}")), None)
        .await
        .unwrap_err();
    assert_eq!(e.status, 400);
    let e = list(&db, Some("after=garbage"), None).await.unwrap_err();
    assert_eq!(e.status, 400);
    // and it works with the same filter
    assert!(
        list(&db, Some(&format!("limit=1&after={cursor}")), Some("a"))
            .await
            .is_ok()
    );
}

#[tokio::test]
async fn an_exact_multiple_of_the_limit_ends_without_an_empty_extra_page() {
    let db = TestDb::new().await;
    seed(&db, &["a", "b", "c", "d"]).await;
    let first = list(&db, Some("limit=2"), None).await.unwrap();
    let second = list(
        &db,
        Some(&format!("limit=2&after={}", first.next_cursor.unwrap())),
        None,
    )
    .await
    .unwrap();
    assert_eq!(second.data.len(), 2);
    assert!(second.next_cursor.is_none());
    let empty = list(&TestDb::new().await, None, None).await.unwrap();
    assert!(empty.data.is_empty() && empty.next_cursor.is_none());
}
