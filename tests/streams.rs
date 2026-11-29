//! S7 and S8: the History list, the SSE stream and the WebSocket over a real listener and database
//! (SPEC §5.5, §6; ADR-0010, ADR-0011). Tokens are minted through the fixtures.

mod support;

use axum::{
    body::Body,
    http::{Method, Request},
};
use futures_util::{SinkExt, StreamExt};
use http_body_util::BodyExt;
use matara::{domain::principal::Scope, store::tokens::Holder};
use serde_json::{Value, json};
use std::time::Duration;
use support::{
    app::TestApp,
    fixtures::{floor_with_station, insert_user_with, mint_token},
};
use tokio::time::timeout;
use tokio_tungstenite::tungstenite::{self, Message, client::IntoClientRequest};
use uuid::Uuid;

const ALL: [Scope; 5] = [
    Scope::Read,
    Scope::Work,
    Scope::OutcomesWrite,
    Scope::FloorsWrite,
    Scope::Admin,
];

async fn submit(app: &TestApp, admin: &str, floor: Uuid, key: &str) -> String {
    let r = app
        .request(
            Method::POST,
            "/rest/v1/work_orders",
            &[
                ("authorization", &format!("Bearer {admin}")),
                ("idempotency-key", key),
                ("content-type", "application/json"),
            ],
            Some(
                &json!({"floor_id": floor, "title": "t", "request": "r", "budget_nano": "1000000"})
                    .to_string(),
            ),
        )
        .await;
    assert_eq!(r.status, 201, "{}", String::from_utf8_lossy(&r.body));
    r.json()["id"].as_str().unwrap().to_owned()
}

struct Ctx {
    app: TestApp,
    addr: String,
    admin: String,
    viewer: String,
    wo: String,
    floor: Uuid,
}

impl Ctx {
    async fn new() -> Ctx {
        let app = TestApp::with(Default::default(), |c| {
            c.ws_auth_recheck_interval = Duration::from_millis(300);
            c.sse_heartbeat_interval = Duration::from_millis(400);
            c.ws_max_subscriptions = 2;
        })
        .await;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap().to_string();
        let router = app.router.clone();
        tokio::spawn(async move { axum::serve(listener, router).await });
        let mint = |role: &'static str| {
            let app = &app;
            async move {
                let id = insert_user_with(&app.db, role, "active").await;
                mint_token(&app.db, &app.state.keys, Holder::User(id), &ALL, None)
                    .await
                    .secret
            }
        };
        let (admin, viewer) = (mint("admin").await, mint("viewer").await);
        let (floor, ..) = floor_with_station(&app.db).await;
        let wo = submit(&app, &admin, floor, "submit").await;
        Ctx {
            app,
            addr,
            admin,
            viewer,
            wo,
            floor,
        }
    }

    /// Write one `budget_changed` event.
    async fn write(&self, key: &str) {
        let r = self
            .app
            .request(
                Method::POST,
                &format!("/rest/v1/work_items/{}/budget_changes", self.wo),
                &[
                    ("authorization", &format!("Bearer {}", self.admin)),
                    ("idempotency-key", key),
                    ("content-type", "application/json"),
                ],
                Some(r#"{"delta_nano":"1"}"#),
            )
            .await;
        assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    }

    async fn writers(
        self: &std::sync::Arc<Self>,
        tasks: usize,
        each: usize,
    ) -> tokio::task::JoinSet<()> {
        let mut set = tokio::task::JoinSet::new();
        for t in 0..tasks {
            let c = self.clone();
            set.spawn(async move {
                for i in 0..each {
                    c.write(&format!("w-{t}-{i}-{}", Uuid::now_v7())).await;
                    tokio::time::sleep(Duration::from_millis(5)).await;
                }
            });
        }
        set
    }

    async fn seqs(&self) -> Vec<i64> {
        sqlx::query_scalar("SELECT seq FROM history_events WHERE work_order_id = $1 ORDER BY seq")
            .bind(self.wo.parse::<Uuid>().unwrap())
            .fetch_all(&self.app.db.pool)
            .await
            .unwrap()
    }

    /// Open the SSE stream in-process; frames come as they are produced.
    async fn sse(
        &self,
        token: &str,
        cursor: Option<&str>,
        query: &str,
    ) -> axum::response::Response {
        let mut b = Request::get(format!(
            "/rest/v1/work_orders/{}/history/stream{query}",
            self.wo
        ))
        .header("authorization", format!("Bearer {token}"))
        .header("accept", "text/event-stream");
        if let Some(c) = cursor {
            b = b.header("last-event-id", c);
        }
        tower::ServiceExt::oneshot(self.app.router.clone(), b.body(Body::empty()).unwrap())
            .await
            .unwrap()
    }
}

/// Read SSE frames from `resp` until `stop` says so or `limit` passes.
async fn frames(
    resp: axum::response::Response,
    limit: Duration,
    mut stop: impl FnMut(&[Value]) -> bool,
) -> Vec<Value> {
    let mut body = resp.into_body();
    let mut buf = String::new();
    let mut out: Vec<Value> = Vec::new();
    let end = tokio::time::Instant::now() + limit;
    while tokio::time::Instant::now() < end {
        let Ok(Some(Ok(f))) = timeout(end - tokio::time::Instant::now(), body.frame()).await else {
            break;
        };
        if let Some(d) = f.data_ref() {
            buf.push_str(&String::from_utf8_lossy(d));
        }
        while let Some(i) = buf.find("\n\n") {
            let raw: String = buf.drain(..i + 2).collect();
            let mut m = serde_json::Map::new();
            for line in raw.lines() {
                if let Some(c) = line.strip_prefix(':') {
                    m.insert("comment".into(), json!(c.trim()));
                } else if let Some((k, v)) = line.split_once(':') {
                    let v = v.trim_start();
                    m.insert(
                        k.into(),
                        if k == "data" {
                            serde_json::from_str(v).unwrap()
                        } else {
                            json!(v)
                        },
                    );
                }
            }
            out.push(Value::Object(m));
        }
        if stop(&out) {
            break;
        }
    }
    out
}

fn history_ids(fr: &[Value]) -> Vec<i64> {
    fr.iter()
        .filter(|f| f["event"] == "history_event")
        .map(|f| f["id"].as_str().unwrap().parse().unwrap())
        .collect()
}

// ---------------------------------------------------------------- S7: list

#[tokio::test]
async fn the_history_list_is_ordered_filtered_and_paged() {
    let c = Ctx::new().await;
    for i in 0..5 {
        c.write(&format!("k{i}")).await;
    }
    let all = c.seqs().await;
    assert_eq!(all.len(), 6);
    let get = |q: String| {
        let (c, t) = (&c, c.admin.clone());
        async move {
            c.app
                .get_as(&format!("/rest/v1/work_orders/{}/history{q}", c.wo), &t)
                .await
        }
    };
    let r = get("?limit=4".into()).await;
    assert_eq!(r.status, 200);
    let j = r.json();
    let seqs = |j: &Value| {
        j["data"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| e["seq"].as_i64().unwrap())
            .collect::<Vec<_>>()
    };
    assert_eq!(seqs(&j), all[..4]);
    assert_eq!(j["data"][0]["kind"], "submitted");
    let next = j["next_cursor"].as_str().unwrap();
    let r2 = get(format!("?limit=4&after={next}")).await.json();
    assert_eq!(seqs(&r2), all[4..]);
    assert!(r2["next_cursor"].is_null());
    // a cursor belongs to its filters
    let bad = get(format!("?limit=4&after={next}&kind=submitted")).await;
    assert_eq!(
        (bad.status.as_u16(), bad.json()["code"].clone()),
        (400, json!("invalid_cursor"))
    );
    // bounds and direction
    let mid = all[2];
    assert_eq!(
        seqs(&get(format!("?after_seq={mid}")).await.json()),
        all[3..]
    );
    let desc: Vec<i64> = all[..2].iter().rev().copied().collect();
    assert_eq!(seqs(&get(format!("?before_seq={mid}")).await.json()), desc);
    assert_eq!(
        seqs(
            &get(format!("?after_seq={}&before_seq={}", all[0], all[4]))
                .await
                .json()
        ),
        all[1..4]
    );
    let only = get("?kind=submitted&kind=budget_changed&limit=200".into())
        .await
        .json();
    assert_eq!(seqs(&only), all);
    assert_eq!(seqs(&get("?kind=submitted".into()).await.json()), all[..1]);
    assert_eq!(get("?kind=bogus".into()).await.status, 422);
    // paging descending is stable too
    let d1 = get(format!("?before_seq={}&limit=2", all[5])).await.json();
    let d2 = get(format!(
        "?before_seq={}&limit=2&after={}",
        all[5],
        d1["next_cursor"].as_str().unwrap()
    ))
    .await
    .json();
    assert_eq!(
        [seqs(&d1), seqs(&d2)].concat(),
        vec![all[4], all[3], all[2], all[1]]
    );
    // unknown Work Order: 404
    let r = c
        .app
        .get_as(
            &format!("/rest/v1/work_orders/{}/history", Uuid::now_v7()),
            &c.admin,
        )
        .await;
    assert_eq!(r.status, 404);
}

// ---------------------------------------------------------------- S7: SSE

#[tokio::test]
async fn sse_frames_cursors_errors_and_headers() {
    let c = Ctx::new().await;
    for i in 0..3 {
        c.write(&format!("k{i}")).await;
    }
    let all = c.seqs().await;
    let resp = c.sse(&c.viewer, None, "").await;
    assert_eq!(resp.status(), 200);
    assert!(
        resp.headers()["content-type"]
            .to_str()
            .unwrap()
            .starts_with("text/event-stream")
    );
    assert!(
        resp.headers()["cache-control"]
            .to_str()
            .unwrap()
            .contains("no-store")
    );
    assert_eq!(resp.headers()["x-accel-buffering"], "no");
    let fr = frames(resp, Duration::from_secs(5), |f| {
        history_ids(f).len() >= all.len()
    })
    .await;
    assert_eq!(history_ids(&fr), all);
    assert!(fr.iter().any(|f| f["retry"] == "3000"));
    assert_eq!(
        fr.iter().find(|f| f["event"] == "history_event").unwrap()["data"]["kind"],
        "submitted"
    );
    // the header wins over the query; a cursor above the max waits
    let fr = frames(
        c.sse(
            &c.admin,
            Some(&all[1].to_string()),
            &format!("?after_seq={}", all[0]),
        )
        .await,
        Duration::from_secs(5),
        |f| history_ids(f).len() >= 2,
    )
    .await;
    assert_eq!(history_ids(&fr), all[2..]);
    let fr = frames(
        c.sse(&c.admin, None, "?after_seq=99999999").await,
        Duration::from_millis(1200),
        |_| false,
    )
    .await;
    assert!(history_ids(&fr).is_empty());
    assert!(
        fr.iter().any(|f| f["comment"] == "heartbeat"),
        "heartbeat every 400 ms here"
    );
    // errors are Problems before the stream starts
    for (cursor, q) in [(None, "?after_seq=abc"), (Some("-1"), "")] {
        let r = c.sse(&c.admin, cursor, q).await;
        assert_eq!(r.status(), 422);
    }
    let r = tower::ServiceExt::oneshot(
        c.app.router.clone(),
        Request::get(format!("/rest/v1/work_orders/{}/history/stream", c.wo))
            .body(Body::empty())
            .unwrap(),
    )
    .await
    .unwrap();
    assert_eq!(r.status(), 401);
    let r = c.sse(&c.admin, None, "").await;
    assert_eq!(r.status(), 200);
    let scoped = {
        let id = insert_user_with(&c.app.db, "member", "active").await;
        mint_token(
            &c.app.db,
            &c.app.state.keys,
            Holder::User(id),
            &[Scope::Work],
            None,
        )
        .await
        .secret
    };
    assert_eq!(c.sse(&scoped, None, "").await.status(), 403);
    // the stream is in the served OpenAPI document
    let doc = c.app.get("/rest/v1/openapi.json").await.json();
    let op = &doc["paths"]["/work_orders/{id}/history/stream"]["get"];
    assert_eq!(op["operationId"], "streamWorkOrderHistory");
    assert!(op["responses"]["200"]["content"]["text/event-stream"].is_object());
    assert_eq!(
        doc["paths"]["/work_orders/{id}/history"]["get"]["operationId"],
        "listWorkOrderHistory"
    );
}

#[tokio::test]
async fn sse_reconnect_from_every_cursor_under_concurrent_writers() {
    let c = std::sync::Arc::new(Ctx::new().await);
    let mut set = c.writers(4, 8).await;
    // live: one stream from 0 while the writers run
    let live = {
        let c = c.clone();
        tokio::spawn(async move {
            frames(
                c.sse(&c.admin, Some("0"), "").await,
                Duration::from_secs(30),
                |f| history_ids(f).len() >= 33,
            )
            .await
        })
    };
    // reconnecting readers: connect, read a few, drop, reconnect from the last seq processed
    let mut seen: Vec<i64> = Vec::new();
    let mut cursor = 0_i64;
    for _ in 0..200 {
        let fr = frames(
            c.sse(&c.admin, Some(&cursor.to_string()), "").await,
            Duration::from_millis(600),
            |f| history_ids(f).len() >= 3,
        )
        .await;
        for id in history_ids(&fr) {
            seen.push(id);
            cursor = id;
        }
        if seen.len() >= 33 {
            break;
        }
    }
    while set.join_next().await.is_some() {}
    let all = c.seqs().await;
    assert_eq!(all.len(), 33);
    assert_eq!(seen, all, "reconnecting yields every event once, in order");
    assert_eq!(
        history_ids(&live.await.unwrap()),
        all,
        "the live stream too"
    );
    // from every cursor: exactly the events after it
    for (i, cur) in std::iter::once(0).chain(all.iter().copied()).enumerate() {
        let want = &all[i..];
        let fr = frames(
            c.sse(&c.admin, Some(&cur.to_string()), "").await,
            Duration::from_secs(5),
            |f| history_ids(f).len() >= want.len(),
        )
        .await;
        assert_eq!(history_ids(&fr), want, "from cursor {cur}");
    }
}

#[tokio::test]
async fn sse_ends_with_closing_when_the_token_is_revoked() {
    let c = Ctx::new().await;
    let (id, secret, uid) = {
        let uid = insert_user_with(&c.app.db, "admin", "active").await;
        let m = mint_token(&c.app.db, &c.app.state.keys, Holder::User(uid), &ALL, None).await;
        (m.id, m.secret, uid)
    };
    let resp = c.sse(&secret, None, "").await;
    let pool = c.app.db.pool.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(500)).await;
        let mut conn = pool.acquire().await.unwrap();
        matara::store::tokens::revoke(
            &mut conn,
            id,
            matara::domain::principal::ActorRef::User(uid),
            time::OffsetDateTime::now_utc(),
        )
        .await
        .unwrap();
    });
    let fr = frames(resp, Duration::from_secs(10), |f| {
        f.iter().any(|x| x["event"] == "closing")
    })
    .await;
    let closing = fr
        .iter()
        .find(|f| f["event"] == "closing")
        .expect("closing frame");
    assert_eq!(closing["data"]["reason"], "token_revoked");
}

// ---------------------------------------------------------------- S8: WebSocket

type Ws =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

async fn connect(
    c: &Ctx,
    headers: &[(&'static str, &str)],
    protocols: Option<&str>,
) -> Result<(Ws, tungstenite::handshake::client::Response), tungstenite::Error> {
    let mut req = format!("ws://{}/websocket/v1", c.addr)
        .into_client_request()
        .unwrap();
    for (k, v) in headers {
        req.headers_mut().insert(*k, v.parse().unwrap());
    }
    if let Some(p) = protocols {
        req.headers_mut()
            .insert("sec-websocket-protocol", p.parse().unwrap());
    }
    tokio_tungstenite::connect_async(req).await
}

async fn open(c: &Ctx, token: &str) -> Ws {
    connect(c, &[("authorization", &format!("Bearer {token}"))], None)
        .await
        .unwrap()
        .0
}

async fn send(ws: &mut Ws, v: Value) {
    ws.send(Message::text(v.to_string())).await.unwrap();
}

async fn recv(ws: &mut Ws) -> Value {
    loop {
        match timeout(Duration::from_secs(10), ws.next())
            .await
            .expect("a message in time")
        {
            Some(Ok(Message::Text(t))) => return serde_json::from_str(t.as_str()).unwrap(),
            Some(Ok(Message::Ping(_) | Message::Pong(_))) => {}
            other => panic!("unexpected {other:?}"),
        }
    }
}

async fn recv_until(ws: &mut Ws, pred: impl Fn(&Value) -> bool) -> Value {
    loop {
        let m = recv(ws).await;
        if pred(&m) {
            return m;
        }
    }
}

async fn events(ws: &mut Ws, n: usize, within: Duration) -> Vec<i64> {
    let mut out = Vec::new();
    let end = tokio::time::Instant::now() + within;
    while out.len() < n && tokio::time::Instant::now() < end {
        let Ok(m) = timeout(end - tokio::time::Instant::now(), recv(ws)).await else {
            break;
        };
        if m["type"] == "history_event" {
            out.push(m["event"]["seq"].as_i64().unwrap());
        }
    }
    out
}

fn status_of(e: tungstenite::Error) -> u16 {
    match e {
        tungstenite::Error::Http(r) => r.status().as_u16(),
        other => panic!("not an HTTP refusal: {other:?}"),
    }
}

#[tokio::test]
async fn upgrade_auth_forms_and_refusals() {
    let c = Ctx::new().await;
    // a plain GET is 400 websocket_upgrade_required
    let r = c.app.get_as("/websocket/v1", &c.admin).await;
    assert_eq!(
        (r.status.as_u16(), r.json()["code"].clone()),
        (400, json!("websocket_upgrade_required"))
    );
    // no credential, a bad token: 401 before the upgrade
    assert_eq!(status_of(connect(&c, &[], None).await.unwrap_err()), 401);
    assert_eq!(
        status_of(
            connect(&c, &[("authorization", "Bearer mtr_bad")], None)
                .await
                .unwrap_err()
        ),
        401
    );
    // Bearer
    let mut ws = open(&c, &c.admin).await;
    send(&mut ws, json!({"type": "ping", "id": "p"})).await;
    assert_eq!(recv(&mut ws).await, json!({"type": "pong", "id": "p"}));
    // subprotocol form: matara.v1 is echoed, the token never
    let (mut ws, resp) = connect(
        &c,
        &[],
        Some(&format!("matara.v1, matara.bearer.{}", c.admin)),
    )
    .await
    .unwrap();
    assert_eq!(resp.headers()["sec-websocket-protocol"], "matara.v1");
    send(&mut ws, json!({"type": "ping"})).await;
    assert_eq!(recv(&mut ws).await["type"], "pong");
    // an invalid subprotocol token is 401 even beside a cookie; a cookie needs the exact Origin
    let base = "http://localhost:8080";
    let _ = base;
    assert_eq!(
        status_of(
            connect(
                &c,
                &[("cookie", "__Host-matara_access=x")],
                Some("matara.v1, matara.bearer.mtr_bad")
            )
            .await
            .unwrap_err()
        ),
        401
    );
    for origin in [
        None,
        Some("https://evil.example"),
        Some("http://localhost:8080.evil.example"),
    ] {
        let mut h = vec![("cookie", "__Host-matara_access=x")];
        if let Some(o) = origin {
            h.push(("origin", o));
        }
        assert_eq!(
            status_of(connect(&c, &h, None).await.unwrap_err()),
            403,
            "{origin:?}"
        );
    }
}

#[tokio::test]
async fn subscribe_resume_unsubscribe_limits_and_bad_messages() {
    let c = Ctx::new().await;
    for i in 0..3 {
        c.write(&format!("k{i}")).await;
    }
    let all = c.seqs().await;
    let mut ws = open(&c, &c.viewer).await;
    send(
        &mut ws,
        json!({"type": "subscribe", "id": "s1", "work_order_id": c.wo}),
    )
    .await;
    let sub = recv(&mut ws).await;
    assert_eq!(
        sub,
        json!({"type": "subscribed", "id": "s1", "work_order_id": c.wo, "last_seq": all[3]})
    );
    assert_eq!(events(&mut ws, 4, Duration::from_secs(5)).await, all);
    // resume
    let mut ws2 = open(&c, &c.viewer).await;
    send(
        &mut ws2,
        json!({"type": "subscribe", "id": "s", "work_order_id": c.wo, "after_seq": all[1]}),
    )
    .await;
    assert_eq!(recv(&mut ws2).await["type"], "subscribed");
    assert_eq!(events(&mut ws2, 2, Duration::from_secs(5)).await, all[2..]);
    // live
    c.write("live").await;
    assert_eq!(events(&mut ws2, 1, Duration::from_secs(5)).await.len(), 1);
    // unknown Work Order: error 404 for that id; the subscription limit (2) is a 422
    send(
        &mut ws,
        json!({"type": "subscribe", "id": "x", "work_order_id": Uuid::now_v7().to_string()}),
    )
    .await;
    let e = recv_until(&mut ws, |m| m["type"] == "error").await;
    assert_eq!(
        (e["id"].clone(), e["error"]["code"].clone()),
        (json!("x"), json!("not_found"))
    );
    // unsubscribe is acknowledged and stops delivery
    send(
        &mut ws,
        json!({"type": "unsubscribe", "id": "u", "work_order_id": c.wo}),
    )
    .await;
    assert_eq!(
        recv_until(&mut ws, |m| m["type"] == "unsubscribed").await["work_order_id"],
        json!(c.wo)
    );
    c.write("after-unsub").await;
    assert!(
        events(&mut ws, 1, Duration::from_millis(800))
            .await
            .is_empty()
    );
    // bad messages keep the connection open
    ws.send(Message::text("{nope")).await.unwrap();
    let e = recv(&mut ws).await;
    assert_eq!(
        (
            e["type"].clone(),
            e["error"]["code"].clone(),
            e["error"]["status"].clone()
        ),
        (json!("error"), json!("invalid_body"), json!(400))
    );
    send(&mut ws, json!({"type": "teleport"})).await;
    assert_eq!(recv(&mut ws).await["error"]["code"], "invalid_body");
    send(&mut ws, json!({"type": "subscribe", "id": "bad"})).await;
    assert_eq!(recv(&mut ws).await["error"]["status"], 422);
    send(&mut ws, json!({"type": "ping", "id": "still"})).await;
    assert_eq!(recv(&mut ws).await["id"], "still");
    // binary closes with 1003
    ws.send(Message::binary(vec![0u8, 1])).await.unwrap();
    loop {
        match timeout(Duration::from_secs(5), ws.next()).await.unwrap() {
            Some(Ok(Message::Close(Some(f)))) => {
                assert_eq!(u16::from(f.code), 1003);
                break;
            }
            Some(Ok(_)) => {}
            other => panic!("expected a close frame, got {other:?}"),
        }
    }
    // the limit
    let mut ws3 = open(&c, &c.admin).await;
    let others = [
        submit(&c.app, &c.admin, c.floor, "o1").await,
        submit(&c.app, &c.admin, c.floor, "o2").await,
    ];
    for (id, wo, expect) in [
        ("l0", &c.wo, "subscribed"),
        ("l1", &others[0], "subscribed"),
        ("l2", &others[1], "error"),
        ("l3", &c.wo, "subscribed"),
    ] {
        send(
            &mut ws3,
            json!({"type": "subscribe", "id": id, "work_order_id": wo}),
        )
        .await;
        let m = recv_until(&mut ws3, |m| m["id"] == json!(id)).await;
        assert_eq!(m["type"], expect, "{id}");
        if expect == "error" {
            assert_eq!(m["error"]["status"], 422);
        }
    }
}

#[tokio::test]
async fn ws_reconnect_from_every_cursor_under_concurrent_writers() {
    let c = std::sync::Arc::new(Ctx::new().await);
    let mut set = c.writers(4, 8).await;
    let mut seen: Vec<i64> = Vec::new();
    let mut cursor = 0_i64;
    for _ in 0..200 {
        let mut ws = open(&c, &c.admin).await;
        send(
            &mut ws,
            json!({"type": "subscribe", "id": "s", "work_order_id": c.wo, "after_seq": cursor}),
        )
        .await;
        for seq in events(&mut ws, 3, Duration::from_millis(600)).await {
            seen.push(seq);
            cursor = seq;
        }
        if seen.len() >= 33 {
            break;
        }
    }
    while set.join_next().await.is_some() {}
    let all = c.seqs().await;
    assert_eq!(seen, all);
    for (i, cur) in std::iter::once(0)
        .chain(all.iter().copied())
        .enumerate()
        .step_by(4)
    {
        let mut ws = open(&c, &c.admin).await;
        send(
            &mut ws,
            json!({"type": "subscribe", "id": "s", "work_order_id": c.wo, "after_seq": cur}),
        )
        .await;
        assert_eq!(
            events(&mut ws, all.len() - i, Duration::from_secs(5)).await,
            all[i..],
            "from cursor {cur}"
        );
    }
}

#[tokio::test]
async fn commands_share_rests_authorization_idempotency_and_errors() {
    let c = Ctx::new().await;
    let mut ws = open(&c, &c.admin).await;
    let cmd = |id: &str, key: Option<&str>, extra: Value| {
        let mut m = json!({"type": "command", "id": id, "action": "change_budget", "work_item_id": c.wo, "delta_nano": "5"});
        if let Some(k) = key {
            m["idempotency_key"] = json!(k);
        }
        for (k, v) in extra.as_object().unwrap() {
            m[k] = v.clone();
        }
        m
    };
    // a key is required
    send(&mut ws, cmd("nk", None, json!({}))).await;
    assert_eq!(
        recv(&mut ws).await["error"]["code"],
        "idempotency_key_required"
    );
    // the result is the item as REST returns it; a replay returns the same once
    send(&mut ws, cmd("a", Some("k1"), json!({}))).await;
    let r1 = recv(&mut ws).await;
    assert_eq!(r1["type"], "result");
    assert_eq!(r1["data"]["budget_nano"], "1000005");
    send(&mut ws, cmd("b", Some("k1"), json!({}))).await;
    let r2 = recv(&mut ws).await;
    assert_eq!(r1["data"], r2["data"]);
    send(&mut ws, cmd("c", Some("k1"), json!({"delta_nano": "6"}))).await;
    assert_eq!(
        recv(&mut ws).await["error"]["code"],
        "idempotency_key_reused"
    );
    let rest = c
        .app
        .get_as(&format!("/rest/v1/work_items/{}", c.wo), &c.admin)
        .await
        .json();
    assert_eq!(rest["budget_nano"], "1000005");
    assert_eq!(r1["data"], rest);
    let n: i64 =
        sqlx::query_scalar("SELECT count(*) FROM history_events WHERE kind = 'budget_changed'")
            .fetch_one(&c.app.db.pool)
            .await
            .unwrap();
    assert_eq!(n, 1);
    // change_work_order
    send(
        &mut ws,
        json!({"type": "command", "id": "w", "idempotency_key": "k2", "action": "change_work_order", "work_order_id": c.wo, "changes": {"due_on": "2032-05-06"}}),
    )
    .await;
    assert_eq!(recv(&mut ws).await["data"]["due_on"], "2032-05-06");
    // accept of an in_work item: 409 as REST; unknown item: 404; reject: 409
    send(
        &mut ws,
        json!({"type": "command", "id": "ac", "idempotency_key": "k3", "action": "accept", "work_item_id": c.wo}),
    )
    .await;
    let e = recv(&mut ws).await;
    assert_eq!(
        (e["error"]["code"].clone(), e["error"]["status"].clone()),
        (json!("invalid_state"), json!(409))
    );
    send(
        &mut ws,
        json!({"type": "command", "id": "nf", "idempotency_key": "k4", "action": "accept", "work_item_id": Uuid::now_v7().to_string()}),
    )
    .await;
    assert_eq!(recv(&mut ws).await["error"]["code"], "not_found");
    send(
        &mut ws,
        json!({"type": "command", "id": "rj", "idempotency_key": "k5", "action": "reject", "work_item_id": c.wo, "reason": "no"}),
    )
    .await;
    assert_eq!(recv(&mut ws).await["error"]["code"], "invalid_state");
    send(
        &mut ws,
        json!({"type": "command", "id": "am", "idempotency_key": "k6", "action": "amend", "work_item_id": c.wo}),
    )
    .await;
    assert_eq!(recv(&mut ws).await["error"]["code"], "invalid_field");
    send(
        &mut ws,
        json!({"type": "command", "id": "am2", "idempotency_key": "k7", "action": "amend", "work_item_id": c.wo, "reply": "r", "title": "t2"}),
    )
    .await;
    assert_eq!(recv(&mut ws).await["error"]["code"], "invalid_state");
    // a viewer: 403 with the same code REST gives
    let mut v = open(&c, &c.viewer).await;
    send(&mut v, cmd("v", Some("kv"), json!({}))).await;
    let e = recv(&mut v).await;
    assert_eq!(
        (e["error"]["code"].clone(), e["error"]["status"].clone()),
        (json!("forbidden"), json!(403))
    );
    send(
        &mut v,
        json!({"type": "command", "id": "x", "idempotency_key": "kx", "action": "return", "work_item_id": c.wo}),
    )
    .await;
    assert_eq!(recv(&mut v).await["type"], "error");
}

#[tokio::test]
async fn the_cancel_command_cancels_as_rest_does_and_its_event_is_delivered() {
    let c = Ctx::new().await;
    let mut ws = open(&c, &c.admin).await;
    send(
        &mut ws,
        json!({"type": "subscribe", "id": "s", "work_order_id": c.wo, "after_seq": 0}),
    )
    .await;
    recv_until(&mut ws, |m| m["type"] == "subscribed").await;
    // a viewer may not: 403 as REST
    let mut v = open(&c, &c.viewer).await;
    send(
        &mut v,
        json!({"type": "command", "id": "v", "idempotency_key": "kv", "action": "cancel", "work_item_id": c.wo}),
    )
    .await;
    assert_eq!(recv(&mut v).await["error"]["code"], "forbidden");
    let cmd = json!({"type": "command", "id": "x", "idempotency_key": "k1", "action": "cancel", "work_item_id": c.wo, "reason": "stop"});
    send(&mut ws, cmd.clone()).await;
    let r = recv_until(&mut ws, |m| m["type"] == "result").await;
    assert_eq!(r["data"]["state"], "cancelled");
    let rest = c
        .app
        .get_as(&format!("/rest/v1/work_items/{}", c.wo), &c.admin)
        .await
        .json();
    assert_eq!(r["data"], rest);
    // a replay returns the same; a second cancel is refused as REST refuses it
    send(&mut ws, cmd).await;
    let r2 = recv_until(&mut ws, |m| m["type"] == "result").await;
    assert_eq!(r["data"], r2["data"]);
    send(
        &mut ws,
        json!({"type": "command", "id": "y", "idempotency_key": "k2", "action": "cancel", "work_item_id": c.wo}),
    )
    .await;
    let e = recv_until(&mut ws, |m| m["type"] == "error").await;
    assert_eq!(
        (e["error"]["code"].clone(), e["error"]["status"].clone()),
        (json!("invalid_state"), json!(409))
    );
    // the event reaches a subscriber
    let mut sub = open(&c, &c.admin).await;
    send(
        &mut sub,
        json!({"type": "subscribe", "id": "s", "work_order_id": c.wo, "after_seq": 0}),
    )
    .await;
    let ev = recv_until(&mut sub, |m| m["event"]["kind"] == "cancelled").await;
    assert_eq!(
        (
            ev["event"]["to_state"].clone(),
            ev["event"]["detail"].clone()
        ),
        (
            json!("cancelled"),
            json!({"reason": "stop", "cancelled_with": c.wo})
        )
    );
}

#[tokio::test]
async fn a_revoked_token_gets_closing_and_close_code_4401() {
    let c = Ctx::new().await;
    let (m, uid) = {
        let uid = insert_user_with(&c.app.db, "admin", "active").await;
        (
            mint_token(&c.app.db, &c.app.state.keys, Holder::User(uid), &ALL, None).await,
            uid,
        )
    };
    let mut ws = open(&c, &m.secret).await;
    send(&mut ws, json!({"type": "ping"})).await;
    recv(&mut ws).await;
    let mut conn = c.app.db.pool.acquire().await.unwrap();
    matara::store::tokens::revoke(
        &mut conn,
        m.id,
        matara::domain::principal::ActorRef::User(uid),
        time::OffsetDateTime::now_utc(),
    )
    .await
    .unwrap();
    let closing = recv_until(&mut ws, |m| m["type"] == "closing").await;
    assert_eq!(closing["reason"], "token_revoked");
    loop {
        match timeout(Duration::from_secs(5), ws.next()).await.unwrap() {
            Some(Ok(Message::Close(Some(f)))) => {
                assert_eq!(u16::from(f.code), 4401);
                break;
            }
            Some(Ok(_)) => {}
            other => panic!("expected a close frame, got {other:?}"),
        }
    }
}
