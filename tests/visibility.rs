//! SPEC §3.3 / domain §8.2: the Station Worker read rule as SQL, run against real rows.

mod support;

use matara::{
    domain::{
        ids::new_id,
        principal::{Actor, Credential, Principal, Role, Scope},
    },
    store::visibility::work_item_filter,
};
use sqlx::AssertSqlSafe;
use support::{fixtures::floor_with_station, pg::TestDb};
use uuid::Uuid;

async fn station(db: &TestDb, rev: Uuid, group: Uuid, name: &str) -> Uuid {
    let id = Uuid::now_v7();
    sqlx::query("INSERT INTO stations (id, group_id, floor_revision_id, name, created_at, updated_at) VALUES ($1, $2, $3, $4, now(), now())")
        .bind(id).bind(group).bind(rev).bind(name).execute(&db.pool).await.unwrap();
    id
}

#[allow(clippy::too_many_arguments)]
async fn item(
    db: &TestDb,
    root: Option<(Uuid, Uuid, Uuid)>, // (work_order_id, parent_id, customer Station) for a child
    floor: Uuid,
    rev: Uuid,
    supplier: Uuid,
    user: Uuid,
) -> Uuid {
    let id = root.map_or_else(Uuid::now_v7, |_| Uuid::now_v7());
    let (order, parent, customer) =
        root.map_or((id, None, None), |(o, p, r)| (o, Some(p), Some(r)));
    sqlx::query(
        "INSERT INTO work_items (id, work_order_id, parent_id, depth, path, title, request, customer_station_id, \
         supplying_station_id, budget_nano, state, state_changed_at, floor_id, floor_revision_id, submitted_by_user_id, \
         created_at, updated_at, wanted, wanted_since) \
         VALUES ($1, $2, $3, $4, ARRAY[$1]::uuid[], 't', 'r', $5, $6, 1, 'in_work', now(), $7, $8, $9, now(), now(), 'running', now())",
    )
    .bind(id).bind(order).bind(parent).bind(i32::from(parent.is_some())).bind(customer).bind(supplier)
    .bind(parent.is_none().then_some(floor)).bind(parent.is_none().then_some(rev)).bind(parent.is_none().then_some(user))
    .execute(&db.pool).await.unwrap();
    id
}

fn worker(station: Uuid) -> Principal {
    Principal {
        actor: Actor::StationWorker {
            service_account_id: new_id(),
            station_id: station,
            floor_revision_id: new_id(),
        },
        credential: Credential::Token {
            id: new_id(),
            scopes: vec![],
        },
    }
}

async fn readable(db: &TestDb, p: &Principal) -> Vec<Uuid> {
    let f = work_item_filter(p, "w", 1);
    let sql = format!(
        "SELECT w.id FROM work_items w WHERE {} ORDER BY w.id",
        f.sql
    );
    let mut q = sqlx::query_scalar::<_, Uuid>(AssertSqlSafe(sql));
    for v in &f.values {
        q = q.bind(*v);
    }
    q.fetch_all(&db.pool).await.unwrap()
}

#[tokio::test]
async fn station_workers_read_what_they_supply_request_or_verify_and_nothing_else() {
    let db = TestDb::new().await;
    let (floor, rev, group, a) = floor_with_station(&db).await;
    let (b, c, d) = (
        station(&db, rev, group, "b").await,
        station(&db, rev, group, "c").await,
        station(&db, rev, group, "d").await,
    );
    let user = support::fixtures::insert_user(&db, "member").await.unwrap();
    // order (A supplies) → c1 (A requests, B supplies) and c2 (A requests, C supplies); c1 verifies c2
    let order = item(&db, None, floor, rev, a, user).await;
    let c1 = item(&db, Some((order, order, a)), floor, rev, b, user).await;
    let c2 = item(&db, Some((order, order, a)), floor, rev, c, user).await;
    sqlx::query("INSERT INTO work_item_verifies (verifier_id, verified_id) VALUES ($1, $2)")
        .bind(c1)
        .bind(c2)
        .execute(&db.pool)
        .await
        .unwrap();

    let sorted = |mut v: Vec<Uuid>| {
        v.sort();
        v
    };
    assert_eq!(
        readable(&db, &worker(a)).await,
        sorted(vec![order, c1, c2]),
        "A supplies the order, requested both"
    );
    assert_eq!(
        readable(&db, &worker(b)).await,
        sorted(vec![c1, c2]),
        "B supplies c1, which verifies c2"
    );
    assert_eq!(
        readable(&db, &worker(c)).await,
        vec![c2],
        "C supplies c2 only; verifying is one way"
    );
    assert!(readable(&db, &worker(d)).await.is_empty());

    // viewer+ Users and Service Accounts, and the System, read everything
    for actor in [
        Actor::User {
            id: new_id(),
            role: Role::Viewer,
        },
        Actor::ServiceAccount {
            id: new_id(),
            role: Role::Member,
        },
        Actor::System,
    ] {
        let p = Principal {
            actor,
            credential: Credential::Session { id: new_id() },
        };
        assert_eq!(readable(&db, &p).await, sorted(vec![order, c1, c2]));
    }
}

#[tokio::test]
async fn a_station_worker_reads_the_work_order_of_an_item_it_reads_and_nothing_more_of_the_tree() {
    let db = TestDb::new().await;
    let (floor, rev, group, a) = floor_with_station(&db).await;
    let (b, c, d) = (
        station(&db, rev, group, "b").await,
        station(&db, rev, group, "c").await,
        station(&db, rev, group, "d").await,
    );
    let user = support::fixtures::insert_user(&db, "member").await.unwrap();
    let order = item(&db, None, floor, rev, a, user).await;
    let c1 = item(&db, Some((order, order, a)), floor, rev, b, user).await;
    let c2 = item(&db, Some((order, order, a)), floor, rev, c, user).await;
    let other = item(&db, None, floor, rev, a, user).await;
    let mut conn = db.pool.acquire().await.unwrap();
    let worker = |station: Uuid| {
        let mut p = worker(station);
        p.credential = Credential::Token {
            id: new_id(),
            scopes: vec![Scope::Read],
        };
        p
    };
    let read = |p: Principal, id: Uuid| {
        let pool = db.pool.clone();
        async move {
            let mut conn = pool.acquire().await.unwrap();
            matara::store::work::get_readable_work_order(&mut conn, &p, id)
                .await
                .unwrap()
                .map(|r| r.id)
        }
    };
    assert_eq!(
        read(worker(b), order).await,
        Some(order),
        "B supplies c1 of the order"
    );
    assert_eq!(read(worker(c), order).await, Some(order));
    assert_eq!(
        read(worker(b), other).await,
        None,
        "B reads no item of the other order"
    );
    assert_eq!(
        read(worker(d), order).await,
        None,
        "D reads no item of the order"
    );
    assert_eq!(
        read(worker(b), c1).await,
        None,
        "a child is not a Work Order"
    );
    let sibling = matara::store::work::get_visible(&mut conn, &worker(b), c2)
        .await
        .unwrap();
    assert!(sibling.is_none(), "the sibling c2 stays unreadable to B");
    assert!(
        !readable(&db, &worker(b)).await.contains(&order),
        "lists are unchanged"
    );
}
