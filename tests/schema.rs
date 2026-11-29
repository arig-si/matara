//! SPEC §2: the migration holds the whole schema; ADR-0003: migrations are embedded, forward-only, idempotent.

mod support;

use matara::store;
use sqlx::Row;
use support::{
    fixtures::{floor_with_station, insert_user},
    pg::TestDb,
};
use uuid::Uuid;

const TABLES: &[&str] = &[
    "users",
    "password_credentials",
    "external_identities",
    "sessions",
    "oidc_login_attempts",
    "service_accounts",
    "api_tokens",
    "floors",
    "floor_revisions",
    "station_groups",
    "stations",
    "outcomes",
    "work_items",
    "work_item_verifies",
    "rejections",
    "attachments",
    "spend_reports",
    "transcript_parts",
    "history_seq",
    "history_events",
    "idempotency_keys",
];

const INDEXES: &[&str] = &[
    "users_one_owner",
    "users_name",
    "users_role",
    "password_credentials_login_email",
    "external_identities_user",
    "sessions_refresh",
    "sessions_user",
    "sessions_provider_sid",
    "sessions_external_identity",
    "service_accounts_station",
    "api_tokens_user",
    "api_tokens_sa",
    "floors_name",
    "floor_revisions_from",
    "station_groups_one_top",
    "station_groups_children",
    "stations_group",
    "outcomes_name",
    "work_items_order_created",
    "work_items_tree",
    "work_items_path",
    "work_items_parent",
    "work_items_supplier_state",
    "work_items_customer",
    "work_items_outcome",
    "work_item_verifies_verified",
    "rejections_item",
    "rejections_at",
    "attachments_item",
    "spend_reports_item",
    "spend_reports_at",
    "transcript_parts_item",
    "history_events_order",
    "history_events_item",
    "idempotency_keys_expiry",
];

async fn names(db: &TestDb, sql: &'static str) -> Vec<String> {
    sqlx::query_scalar(sql).fetch_all(&db.pool).await.unwrap()
}

async fn exec(db: &TestDb, sql: &str) -> Result<(), sqlx::Error> {
    sqlx::query(sqlx::AssertSqlSafe(sql.to_owned()))
        .execute(&db.pool)
        .await
        .map(|_| ())
}

fn db_error_code(e: &sqlx::Error) -> String {
    e.as_database_error()
        .and_then(|d| d.code())
        .map(|c| c.into_owned())
        .unwrap_or_default()
}

#[tokio::test]
async fn spec_2_every_table_and_index_exists() {
    let db = TestDb::new().await;
    let tables = names(
        &db,
        "SELECT tablename::text FROM pg_tables WHERE schemaname = 'public'",
    )
    .await;
    for t in TABLES {
        assert!(tables.iter().any(|x| x == t), "table {t} missing");
    }
    let indexes = names(
        &db,
        "SELECT indexname::text FROM pg_indexes WHERE schemaname = 'public'",
    )
    .await;
    for i in INDEXES {
        assert!(indexes.iter().any(|x| x == i), "index {i} missing");
    }
}

#[tokio::test]
async fn spec_2_4_history_seq_starts_at_zero_and_is_a_single_row() {
    let db = TestDb::new().await;
    let (id, last): (i16, i64) = sqlx::query_as("SELECT id, last FROM history_seq")
        .fetch_one(&db.pool)
        .await
        .unwrap();
    assert_eq!((id, last), (1, 0));
    let e = exec(&db, "INSERT INTO history_seq (id, last) VALUES (2, 0)")
        .await
        .unwrap_err();
    assert_eq!(db_error_code(&e), "23514", "check constraint id = 1");
}

#[tokio::test]
async fn migrations_run_twice_without_change() {
    let db = TestDb::empty().await;
    store::migrate(&db.pool).await.unwrap();
    let n1: i64 = sqlx::query_scalar("SELECT count(*) FROM _sqlx_migrations")
        .fetch_one(&db.pool)
        .await
        .unwrap();
    store::migrate(&db.pool).await.unwrap();
    let n2: i64 = sqlx::query_scalar("SELECT count(*) FROM _sqlx_migrations")
        .fetch_one(&db.pool)
        .await
        .unwrap();
    let all = i64::try_from(store::MIGRATOR.migrations.len()).unwrap();
    assert_eq!((n1, n2), (all, all));
}

#[tokio::test]
async fn a_changed_shipped_migration_is_refused() {
    // ADR-0003: sqlx refuses a checksum mismatch; the readiness check relies on the same checksums.
    let db = TestDb::new().await;
    exec(
        &db,
        "UPDATE _sqlx_migrations SET checksum = '\\x00'::bytea WHERE version = 1",
    )
    .await
    .unwrap();
    let err = store::migrate(&db.pool).await.unwrap_err();
    assert!(err.to_string().contains("modified"), "{err}");
}

#[tokio::test]
async fn spec_2_1_at_most_one_owner() {
    let db = TestDb::new().await;
    insert_user(&db, "owner").await.unwrap();
    insert_user(&db, "admin").await.unwrap();
    insert_user(&db, "admin").await.unwrap();
    let e = insert_user(&db, "owner").await.unwrap_err();
    assert_eq!(db_error_code(&e), "23505");
    let e = insert_user(&db, "root").await.unwrap_err();
    assert_eq!(db_error_code(&e), "23514", "role is a CHECKed enum");
}

#[tokio::test]
async fn spec_1_2_text_limits_are_mirrored_in_the_schema() {
    let db = TestDb::new().await;
    let long = "x".repeat(201);
    let e = exec(
        &db,
        &format!("INSERT INTO users (id, name, role, created_at, updated_at) VALUES ('{}', '{long}', 'viewer', now(), now())", Uuid::now_v7()),
    )
    .await
    .unwrap_err();
    assert_eq!(db_error_code(&e), "23514");
    // 200 multi-byte characters are fine: limits count characters, not bytes
    let ok = "é".repeat(200);
    exec(
        &db,
        &format!("INSERT INTO users (id, name, role, created_at, updated_at) VALUES ('{}', '{ok}', 'viewer', now(), now())", Uuid::now_v7()),
    )
    .await
    .unwrap();
}

#[tokio::test]
async fn spec_2_2_floor_structure_constraints() {
    let db = TestDb::new().await;
    let (_, rev, group, station) = floor_with_station(&db).await;

    // a second top group in the same Revision
    let e = exec(&db, &format!("INSERT INTO station_groups (id, floor_revision_id, name, created_at, updated_at) VALUES ('{}', '{rev}', 'other', now(), now())", Uuid::now_v7())).await.unwrap_err();
    assert_eq!(db_error_code(&e), "23505", "station_groups_one_top");

    // a key must match ^[a-z][a-z0-9-]*$
    let e = exec(&db, &format!("INSERT INTO stations (id, group_id, floor_revision_id, name, created_at, updated_at) VALUES ('{}', '{group}', '{rev}', 'Bad_Name', now(), now())", Uuid::now_v7())).await.unwrap_err();
    assert_eq!(db_error_code(&e), "23514");

    // names are unique within a Revision
    let e = exec(&db, &format!("INSERT INTO stations (id, group_id, floor_revision_id, name, created_at, updated_at) VALUES ('{}', '{group}', '{rev}', 'a', now(), now())", Uuid::now_v7())).await.unwrap_err();
    assert_eq!(db_error_code(&e), "23505");

    // the root Station of a group must belong to that group (composite FK)
    let child = Uuid::now_v7();
    exec(&db, &format!("INSERT INTO station_groups (id, floor_revision_id, name, parent_group_id, created_at, updated_at) VALUES ('{child}', '{rev}', 'child', '{group}', now(), now())")).await.unwrap();
    let e = exec(
        &db,
        &format!("UPDATE station_groups SET root_station_id = '{station}' WHERE id = '{child}'"),
    )
    .await
    .unwrap_err();
    assert_eq!(db_error_code(&e), "23503");
    exec(
        &db,
        &format!("UPDATE station_groups SET root_station_id = '{station}' WHERE id = '{group}'"),
    )
    .await
    .unwrap();
}

#[tokio::test]
async fn spec_2_2_deferred_references_must_hold_at_commit() {
    let db = TestDb::new().await;
    let mut tx = db.pool.begin().await.unwrap();
    sqlx::query("INSERT INTO floors (id, name, default_revision_id, created_by_kind, created_by_id, created_at, updated_at) VALUES ($1, 'f', $2, 'user', $1, now(), now())")
        .bind(Uuid::now_v7()).bind(Uuid::now_v7()).execute(&mut *tx).await.unwrap();
    let e = tx.commit().await.unwrap_err();
    assert_eq!(
        db_error_code(&e),
        "23503",
        "default_revision_id points nowhere"
    );
}

#[tokio::test]
async fn spec_2_3_work_item_shape_constraints() {
    let db = TestDb::new().await;
    let (floor, rev, _, station) = floor_with_station(&db).await;
    let user = insert_user(&db, "member").await.unwrap();
    let wo = Uuid::now_v7();
    let insert_wo = format!(
        "INSERT INTO work_items (id, work_order_id, depth, path, title, request, supplying_station_id, budget_nano, state,
           state_changed_at, floor_id, floor_revision_id, submitted_by_user_id, created_at, updated_at, wanted, wanted_since)
         VALUES ('{wo}', '{wo}', 0, ARRAY['{wo}']::uuid[], 't', 'r', '{station}', {{budget}}, 'in_work', now(), '{floor}', '{rev}', '{user}', now(), now(), 'running', now())"
    );
    let e = exec(&db, &insert_wo.replace("{budget}", "0"))
        .await
        .unwrap_err();
    assert_eq!(db_error_code(&e), "23514", "budget_nano > 0");
    exec(&db, &insert_wo.replace("{budget}", "9223372036854775807"))
        .await
        .unwrap();

    // a child cannot carry Work Order fields; a Work Order needs exactly one submitter
    let child = Uuid::now_v7();
    let e = exec(&db, &format!(
        "INSERT INTO work_items (id, work_order_id, parent_id, depth, path, title, request, customer_station_id, supplying_station_id,
           budget_nano, state, state_changed_at, due_on, created_at, updated_at, wanted, wanted_since)
         VALUES ('{child}', '{wo}', '{wo}', 1, ARRAY['{wo}','{child}']::uuid[], 't', 'r', '{station}', '{station}', 1, 'in_work', now(), '2026-01-01', now(), now(), 'running', now())")).await.unwrap_err();
    assert_eq!(db_error_code(&e), "23514");

    // spent can never be below own spend
    let e = exec(
        &db,
        &format!("UPDATE work_items SET own_spend_nano = 5, spent_nano = 4 WHERE id = '{wo}'"),
    )
    .await
    .unwrap_err();
    assert_eq!(db_error_code(&e), "23514");
}

#[tokio::test]
async fn spec_2_3_service_account_station_and_role_go_together() {
    let db = TestDb::new().await;
    let (_, _, _, station) = floor_with_station(&db).await;
    let ins = |extra: &str| {
        format!(
            "INSERT INTO service_accounts (id, name, {extra}, created_by_kind, created_by_id, created_at, updated_at) VALUES ('{}', '{}', {{v}}, 'user', '{}', now(), now())",
            Uuid::now_v7(),
            Uuid::now_v7(),
            Uuid::now_v7()
        )
    };
    exec(&db, &ins("role").replace("{v}", "'admin'"))
        .await
        .unwrap();
    exec(
        &db,
        &ins("station_id").replace("{v}", &format!("'{station}'")),
    )
    .await
    .unwrap();
    let e = exec(&db, &ins("role").replace("{v}", "NULL"))
        .await
        .unwrap_err();
    assert_eq!(db_error_code(&e), "23514", "neither station nor role");
}

#[tokio::test]
async fn spec_2_3_api_token_scopes_are_a_closed_set() {
    let db = TestDb::new().await;
    let user = insert_user(&db, "member").await.unwrap();
    let ins = |scopes: &str| {
        format!(
            "INSERT INTO api_tokens (id, user_id, name, scopes, prefix, secret_hash, created_by_kind, created_by_id, created_at, updated_at) VALUES ('{}', '{user}', 'n', {scopes}, '{}', '\\x00', 'user', '{user}', now(), now())",
            Uuid::now_v7(),
            &Uuid::now_v7().simple().to_string()[..16]
        )
    };
    exec(&db, &ins("ARRAY['read','work']")).await.unwrap();
    for bad in ["ARRAY['root']", "ARRAY[]::text[]"] {
        let e = exec(&db, &ins(bad)).await.unwrap_err();
        assert_eq!(db_error_code(&e), "23514", "{bad}");
    }
}

#[tokio::test]
async fn spec_2_3_spend_reports_and_history_are_append_only() {
    let db = TestDb::new().await;
    let (floor, rev, _, station) = floor_with_station(&db).await;
    let user = insert_user(&db, "member").await.unwrap();
    let sa = Uuid::now_v7();
    exec(&db, &format!("INSERT INTO service_accounts (id, name, station_id, created_by_kind, created_by_id, created_at, updated_at) VALUES ('{sa}', 'w', '{station}', 'user', '{user}', now(), now())")).await.unwrap();
    let wo = Uuid::now_v7();
    exec(&db, &format!("INSERT INTO work_items (id, work_order_id, depth, path, title, request, supplying_station_id, budget_nano, state, state_changed_at, floor_id, floor_revision_id, submitted_by_user_id, created_at, updated_at, wanted, wanted_since) VALUES ('{wo}', '{wo}', 0, ARRAY['{wo}']::uuid[], 't', 'r', '{station}', 10, 'in_work', now(), '{floor}', '{rev}', '{user}', now(), now(), 'running', now())")).await.unwrap();
    exec(&db, &format!("INSERT INTO spend_reports (id, work_item_id, amount_nano, service_account_id, at, created_at, updated_at) VALUES ('{}', '{wo}', 1, '{sa}', now(), now(), now())", Uuid::now_v7())).await.unwrap();
    exec(&db, &format!("INSERT INTO history_events (seq, at, kind, actor_kind, actor_name, work_order_id, work_item_id, attempt) VALUES (1, now(), 'accepted', 'system', 'Matara', '{wo}', '{wo}', 1)")).await.unwrap();
    for sql in [
        "UPDATE spend_reports SET amount_nano = 2",
        "DELETE FROM spend_reports",
        "UPDATE history_events SET attempt = 2",
        "DELETE FROM history_events",
    ] {
        let e = exec(&db, sql).await.unwrap_err();
        assert!(e.to_string().contains("append-only"), "{sql}: {e}");
    }
    let n: i64 = sqlx::query("SELECT count(*) FROM history_events")
        .fetch_one(&db.pool)
        .await
        .unwrap()
        .get(0);
    assert_eq!(n, 1);
    // an actor_kind must come with its id column
    let e = exec(&db, &format!("INSERT INTO history_events (seq, at, kind, actor_kind, actor_name, work_order_id, work_item_id, attempt) VALUES (2, now(), 'accepted', 'user', 'x', '{wo}', '{wo}', 1)")).await.unwrap_err();
    assert_eq!(db_error_code(&e), "23514");
}

/// 0013 starts what was queued under the limits it removes, with the History Event the start would have written.
#[tokio::test]
async fn migration_0013_starts_queued_items_and_drops_the_limits() {
    let db = TestDb::new().await;
    let (floor, rev, _, station) = floor_with_station(&db).await;
    let user = insert_user(&db, "member").await.unwrap();
    // put the schema back to where 0013 finds it
    sqlx::raw_sql(
        "ALTER TABLE work_items DROP CONSTRAINT work_items_state_check;
         ALTER TABLE work_items ADD CONSTRAINT work_items_state_check CHECK (state IN ('queued_for_handoff',
           'in_handoff','pushed_back','queued_for_work','in_work','in_review','paused','accepted','cancelled'));
         ALTER TABLE stations ADD COLUMN work_limit int, ADD COLUMN handoff_limit int NOT NULL DEFAULT 1;",
    )
    .execute(&db.pool)
    .await
    .unwrap();
    let ids: Vec<(Uuid, &str)> = ["queued_for_handoff", "in_work", "queued_for_work"]
        .into_iter()
        .map(|s| (Uuid::now_v7(), s))
        .collect();
    for (i, (id, state)) in ids.iter().enumerate() {
        exec(&db, &format!(
            "INSERT INTO work_items (id, work_order_id, depth, path, title, request, supplying_station_id, budget_nano, state,
               attempt, state_changed_at, floor_id, floor_revision_id, submitted_by_user_id, created_at, updated_at, wanted, wanted_since)
             VALUES ('{id}', '{id}', 0, ARRAY['{id}']::uuid[], 't', 'r', '{station}', 10, '{state}', {attempt}, now(),
               '{floor}', '{rev}', '{user}', now() + interval '{i} seconds', now(), 'running', now())",
            attempt = i + 1,
        ))
        .await
        .unwrap();
    }
    exec(&db, "UPDATE history_seq SET last = 40 WHERE id = 1")
        .await
        .unwrap();

    sqlx::raw_sql(include_str!("../migrations/0013_no_limits.sql"))
        .execute(&db.pool)
        .await
        .unwrap();

    let states: Vec<(Uuid, String)> =
        sqlx::query_as("SELECT id, state FROM work_items ORDER BY created_at")
            .fetch_all(&db.pool)
            .await
            .unwrap();
    assert_eq!(
        states,
        [
            (ids[0].0, "in_handoff".to_owned()),
            (ids[1].0, "in_work".to_owned()),
            (ids[2].0, "in_work".to_owned())
        ]
    );
    type Event = (i64, String, String, Uuid, Uuid, String, String, i32);
    let events: Vec<Event> = sqlx::query_as(
        "SELECT seq, kind, actor_kind, work_item_id, target_station_id, from_state, to_state, attempt \
         FROM history_events ORDER BY seq",
    )
    .fetch_all(&db.pool)
    .await
    .unwrap();
    let ev = |seq, kind: &str, id, from: &str, to: &str, attempt| {
        (
            seq,
            kind.to_owned(),
            "system".to_owned(),
            id,
            station,
            from.to_owned(),
            to.to_owned(),
            attempt,
        )
    };
    assert_eq!(
        events,
        [
            ev(
                41,
                "handoff_started",
                ids[0].0,
                "queued_for_handoff",
                "in_handoff",
                1
            ),
            ev(42, "started", ids[2].0, "queued_for_work", "in_work", 3),
        ]
    );
    let last: i64 = sqlx::query_scalar("SELECT last FROM history_seq WHERE id = 1")
        .fetch_one(&db.pool)
        .await
        .unwrap();
    assert_eq!(last, 42);
    let columns = names(
        &db,
        "SELECT column_name::text FROM information_schema.columns WHERE table_name = 'stations'",
    )
    .await;
    assert!(
        !columns.iter().any(|c| c.ends_with("_limit")),
        "{columns:?}"
    );
    let e = exec(
        &db,
        &format!(
            "UPDATE work_items SET state = 'queued_for_work' WHERE id = '{}'",
            ids[1].0
        ),
    )
    .await
    .unwrap_err();
    assert_eq!(db_error_code(&e), "23514");
}

/// 0015 works out `wanted` of the items that exist (ADR-0022): from the State, and the open Question the supplier
/// waits on; `actual` stays unreported.
#[tokio::test]
async fn migration_0015_works_out_wanted_of_existing_items() {
    let db = TestDb::new().await;
    let (floor, rev, _, station) = floor_with_station(&db).await;
    let user = insert_user(&db, "member").await.unwrap();
    // put the schema back to where 0015 finds it
    sqlx::raw_sql(
        "ALTER TABLE work_items DROP COLUMN wanted, DROP COLUMN wanted_question_id, DROP COLUMN wanted_since,
           DROP COLUMN actual, DROP COLUMN actual_waiting_for, DROP COLUMN actual_reason, DROP COLUMN actual_since;",
    )
    .execute(&db.pool)
    .await
    .unwrap();
    let sa = Uuid::now_v7();
    exec(&db, &format!("INSERT INTO service_accounts (id, name, station_id, created_by_kind, created_by_id, created_at, updated_at) VALUES ('{sa}', 'w', '{station}', 'user', '{user}', now(), now())")).await.unwrap();
    let items: Vec<(Uuid, &str)> = [
        "in_handoff",
        "in_work",
        "in_work",
        "pushed_back",
        "in_review",
        "paused",
        "accepted",
        "cancelled",
    ]
    .into_iter()
    .map(|s| (Uuid::now_v7(), s))
    .collect();
    for (id, state) in &items {
        exec(&db, &format!(
            "INSERT INTO work_items (id, work_order_id, depth, path, title, request, supplying_station_id, budget_nano, state,
               state_changed_at, floor_id, floor_revision_id, submitted_by_user_id, created_at, updated_at)
             VALUES ('{id}', '{id}', 0, ARRAY['{id}']::uuid[], 't', 'r', '{station}', 10, '{state}', now() - interval '1 hour',
               '{floor}', '{rev}', '{user}', now(), now())"))
        .await
        .unwrap();
    }
    // the second in_work item waits on its supplier's Question; the first has one it does not wait on
    let q = Uuid::now_v7();
    for (qid, item, wait) in [(q, items[2].0, true), (Uuid::now_v7(), items[1].0, false)] {
        exec(&db, &format!(
            "INSERT INTO questions (id, work_item_id, work_order_id, asked_by_station_id, asked_by_service_account_id,
               asked_to_kind, asked_to_user_id, text, wait, state, created_at, updated_at)
             VALUES ('{qid}', '{item}', '{item}', '{station}', '{sa}', 'user', '{user}', 'q', {wait}, 'open', now(), now())"))
        .await
        .unwrap();
    }

    sqlx::raw_sql(include_str!("../migrations/0015_run_record.sql"))
        .execute(&db.pool)
        .await
        .unwrap();

    type Row = (Uuid, String, Option<Uuid>, Option<String>, bool);
    let rows: Vec<Row> = sqlx::query_as(
        "SELECT id, wanted, wanted_question_id, actual, wanted_since > state_changed_at FROM work_items",
    )
    .fetch_all(&db.pool)
    .await
    .unwrap();
    let of = |id: Uuid| rows.iter().find(|r| r.0 == id).unwrap();
    let expect = [
        "running", "running", "idle", "idle", "idle", "idle", "stopped", "stopped",
    ];
    for ((id, state), want) in items.iter().zip(expect) {
        let r = of(*id);
        assert_eq!(r.1, want, "{state}");
        assert_eq!(r.3, None, "{state}: actual is not reported yet");
    }
    assert_eq!(of(items[2].0).2, Some(q));
    assert!(of(items[2].0).4, "idle since the Question was asked");
    assert_eq!(of(items[1].0).2, None);
    assert!(!of(items[1].0).4);
    let e = exec(
        &db,
        &format!(
            "UPDATE work_items SET actual = 'waiting', actual_since = now() WHERE id = '{}'",
            items[0].0
        ),
    )
    .await
    .unwrap_err();
    assert_eq!(db_error_code(&e), "23514", "waiting needs waiting_for");
}

/// 0018 renames the `actual` value `idle` to `suspended` (ADR-0023) in the rows that exist, and starts the crashes
/// at 0.
#[tokio::test]
async fn migration_0018_renames_actual_idle_to_suspended() {
    let db = TestDb::new().await;
    let (floor, rev, _, station) = floor_with_station(&db).await;
    let user = insert_user(&db, "member").await.unwrap();
    // put the schema back to where 0018 finds it
    sqlx::raw_sql(
        "ALTER TABLE work_items DROP CONSTRAINT work_items_actual_check, DROP COLUMN actual_crashes;
         ALTER TABLE work_items ADD CONSTRAINT work_items_actual_check
           CHECK (actual IN ('running','waiting','idle','stopped','crashed'));",
    )
    .execute(&db.pool)
    .await
    .unwrap();
    let cases = [
        ("idle", "suspended"),
        ("running", "running"),
        ("crashed", "crashed"),
    ];
    let mut ids = Vec::new();
    for (actual, _) in cases {
        let id = Uuid::now_v7();
        exec(&db, &format!(
            "INSERT INTO work_items (id, work_order_id, depth, path, title, request, supplying_station_id, budget_nano, state,
               state_changed_at, floor_id, floor_revision_id, submitted_by_user_id, created_at, updated_at,
               wanted, wanted_since, actual, actual_since)
             VALUES ('{id}', '{id}', 0, ARRAY['{id}']::uuid[], 't', 'r', '{station}', 10, 'in_work', now(),
               '{floor}', '{rev}', '{user}', now(), now(), 'running', now(), '{actual}', now())"))
        .await
        .unwrap();
        ids.push(id);
    }

    sqlx::raw_sql(include_str!("../migrations/0018_actual_infrastructure.sql"))
        .execute(&db.pool)
        .await
        .unwrap();

    let rows: Vec<(Uuid, String, i32)> =
        sqlx::query_as("SELECT id, actual, actual_crashes FROM work_items")
            .fetch_all(&db.pool)
            .await
            .unwrap();
    for (id, (_, want)) in ids.iter().zip(cases) {
        let r = rows.iter().find(|r| r.0 == *id).unwrap();
        assert_eq!(r.1, want);
        assert_eq!(r.2, 0);
    }
    let e = exec(
        &db,
        &format!(
            "UPDATE work_items SET actual = 'idle' WHERE id = '{}'",
            ids[0]
        ),
    )
    .await
    .unwrap_err();
    assert_eq!(
        db_error_code(&e),
        "23514",
        "idle is no stored value any more"
    );
}

/// 0019 works out `wanted_reason` and the hold of the items that exist (ADR-0023): a `gave_up` session on an open item
/// holds it, the crashes counted so far are not held against it.
#[tokio::test]
async fn migration_0019_holds_open_items_whose_session_gave_up() {
    let db = TestDb::new().await;
    let (floor, rev, _, station) = floor_with_station(&db).await;
    let user = insert_user(&db, "member").await.unwrap();
    sqlx::raw_sql(
        "ALTER TABLE work_items DROP COLUMN wanted_reason, DROP COLUMN held_kind, DROP COLUMN held_detail,
           DROP COLUMN held_cleared_at, DROP COLUMN held_crash_base;",
    )
    .execute(&db.pool)
    .await
    .unwrap();
    // (state, wanted before, session status, crashes, wanted after, reason after, held)
    let cases = [
        (
            "in_work",
            "running",
            Some("gave_up"),
            0,
            "idle",
            Some("held_gave_up"),
            true,
        ),
        (
            "in_handoff",
            "running",
            Some("gave_up"),
            0,
            "idle",
            Some("held_gave_up"),
            true,
        ),
        (
            "in_work",
            "running",
            Some("idle"),
            5,
            "running",
            None,
            false,
        ),
        ("in_work", "running", None, 0, "running", None, false),
        (
            "in_review",
            "idle",
            Some("gave_up"),
            0,
            "idle",
            Some("customer"),
            true,
        ),
        ("paused", "idle", None, 0, "idle", Some("budget"), false),
        (
            "accepted",
            "stopped",
            Some("gave_up"),
            0,
            "stopped",
            None,
            false,
        ),
    ];
    let mut ids = Vec::new();
    for (state, wanted, session, crashes, ..) in cases {
        let id = Uuid::now_v7();
        let (status, since, reason) = match session {
            Some("gave_up") => ("'gave_up'", "now()", "'no more'"),
            Some(_) => ("'idle'", "now()", "NULL"),
            None => ("NULL", "NULL", "NULL"),
        };
        exec(&db, &format!(
            "INSERT INTO work_items (id, work_order_id, depth, path, title, request, supplying_station_id, budget_nano, state,
               state_changed_at, floor_id, floor_revision_id, submitted_by_user_id, created_at, updated_at,
               wanted, wanted_since, actual_crashes, session_status, session_since, session_reason)
             VALUES ('{id}', '{id}', 0, ARRAY['{id}']::uuid[], 't', 'r', '{station}', 10, '{state}', now(),
               '{floor}', '{rev}', '{user}', now(), now(), '{wanted}', now(), {crashes}, {status}, {since}, {reason})"))
        .await
        .unwrap();
        ids.push(id);
    }

    sqlx::raw_sql(include_str!("../migrations/0019_hold.sql"))
        .execute(&db.pool)
        .await
        .unwrap();

    for (id, (state, _, _, crashes, want, reason, held)) in ids.iter().zip(cases) {
        let r: (String, Option<String>, Option<String>, Option<String>, i32) = sqlx::query_as(
            "SELECT wanted, wanted_reason, held_kind, held_detail, held_crash_base FROM work_items WHERE id = $1",
        )
        .bind(id)
        .fetch_one(&db.pool)
        .await
        .unwrap();
        assert_eq!(r.0, want, "{state}");
        assert_eq!(r.1.as_deref(), reason, "{state}");
        assert_eq!(r.2.is_some(), held, "{state}: held");
        assert_eq!(r.4, crashes, "{state}: the crashes so far are the base");
        if r.2.is_some() {
            assert_eq!(r.3.as_deref(), Some("no more"), "{state}");
        }
    }
    let e = exec(
        &db,
        &format!(
            "UPDATE work_items SET held_kind = 'gave_up' WHERE id = '{}'",
            ids[3]
        ),
    )
    .await
    .unwrap_err();
    assert_eq!(db_error_code(&e), "23514", "a hold needs its text");
}
