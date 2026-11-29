mod support;

use axum::{
    body::Body,
    http::{Method, Request},
};
use matara::{domain::file::hex, domain::principal::Scope, store::tokens::Holder};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::sync::atomic::{AtomicU32, Ordering};
use support::{
    app::{Reply, TestApp},
    fixtures::{insert_service_account, insert_user_with, mint_token},
    s3::{self, FakeS3},
};
use uuid::Uuid;

const ALL: [Scope; 5] = [
    Scope::Read,
    Scope::Work,
    Scope::OutcomesWrite,
    Scope::FloorsWrite,
    Scope::Admin,
];
const RW: [Scope; 2] = [Scope::Read, Scope::Work];
const MAX: u64 = 4096;

struct Ctx {
    app: TestApp,
    s3: Option<FakeS3>,
    n: AtomicU32,
    owner: Uuid,
    admin: String,
    member: String,
    viewer: String,
}

struct Floor {
    id: String,
    rev: String,
    root: String,
    other: String,
    root_w: String,
    other_w: String,
}

fn sha(b: &[u8]) -> String {
    hex(&Sha256::digest(b))
}

fn tgz(files: &[(&str, &[u8])]) -> Vec<u8> {
    let mut b = tar::Builder::new(flate2::write::GzEncoder::new(
        Vec::new(),
        flate2::Compression::default(),
    ));
    for (path, bytes) in files {
        let mut h = tar::Header::new_gnu();
        h.set_size(bytes.len() as u64);
        h.set_mode(if path.ends_with(".sh") { 0o755 } else { 0o644 });
        b.append_data(&mut h, path, *bytes).unwrap();
    }
    b.into_inner().unwrap().finish().unwrap()
}

fn escaping_tgz() -> Vec<u8> {
    let mut t = tar::Builder::new(Vec::new());
    let mut h = tar::Header::new_gnu();
    h.set_size(9);
    h.set_mode(0o644);
    t.append_data(&mut h, "SKILL.md", &b"# Escape\n"[..])
        .unwrap();
    let mut h = tar::Header::new_gnu();
    h.as_gnu_mut().unwrap().name[..8].copy_from_slice(b"../evil\0");
    h.set_size(1);
    h.set_mode(0o644);
    h.set_cksum();
    t.append(&h, &b"x"[..]).unwrap();
    let mut gz = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    std::io::Write::write_all(&mut gz, &t.into_inner().unwrap()).unwrap();
    gz.finish().unwrap()
}

fn s(v: &Value) -> &str {
    v.as_str().unwrap()
}

fn problem(r: &Reply, status: u16, code: &str) -> Value {
    assert_eq!(r.status, status, "{}", String::from_utf8_lossy(&r.body));
    let j = r.json();
    assert_eq!(j["code"], code, "{j}");
    j
}

fn field(r: &Reply, pointer: &str, sub: &str) {
    let j = problem(r, 422, "invalid_field");
    let hit = j["errors"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["pointer"] == pointer)
        .unwrap_or_else(|| panic!("no error at {pointer}: {j}"));
    assert_eq!(hit["code"], sub, "{j}");
}

impl Ctx {
    async fn new(storage: bool) -> Ctx {
        let running = if storage {
            Some(s3::start().await)
        } else {
            None
        };
        let cfg = running.as_ref().map(|r| r.config.clone());
        let app = TestApp::with(Default::default(), move |c| {
            c.storage = cfg;
            c.file_max_bytes = MAX;
        })
        .await;
        let owner = insert_user_with(&app.db, "owner", "active").await;
        let mut tokens = Vec::new();
        for (role, scopes) in [
            ("admin", &ALL[..]),
            ("member", &ALL[..]),
            ("viewer", &[Scope::Read][..]),
        ] {
            let id = insert_user_with(&app.db, role, "active").await;
            tokens.push(
                mint_token(&app.db, &app.state.keys, Holder::User(id), scopes, None)
                    .await
                    .secret,
            );
        }
        let viewer = tokens.pop().unwrap();
        let member = tokens.pop().unwrap();
        let admin = tokens.pop().unwrap();
        Ctx {
            app,
            s3: running.map(|r| r.fake),
            n: AtomicU32::new(0),
            owner,
            admin,
            member,
            viewer,
        }
    }

    fn key(&self) -> String {
        format!("k-{}", self.n.fetch_add(1, Ordering::SeqCst))
    }

    async fn call(&self, method: Method, path: &str, t: &str, body: Option<Value>) -> Reply {
        let auth = format!("Bearer {t}");
        let key = self.key();
        let mut h = vec![("authorization", auth.as_str())];
        if method != Method::GET {
            h.push(("idempotency-key", key.as_str()));
        }
        if body.is_some() {
            h.push(("content-type", "application/json"));
        }
        let b = body.map(|b| b.to_string());
        self.app
            .request(method, &format!("/rest/v1{path}"), &h, b.as_deref())
            .await
    }

    async fn get(&self, p: &str, t: &str) -> Reply {
        self.call(Method::GET, p, t, None).await
    }
    async fn post(&self, p: &str, t: &str, b: Value) -> Reply {
        self.call(Method::POST, p, t, Some(b)).await
    }
    async fn patch(&self, p: &str, t: &str, b: Value) -> Reply {
        self.call(Method::PATCH, p, t, Some(b)).await
    }

    fn ok(&self, r: Reply, status: u16) -> Value {
        assert_eq!(r.status, status, "{}", String::from_utf8_lossy(&r.body));
        r.json()
    }

    async fn made(&self, p: &str, t: &str, b: Value) -> Value {
        let r = self.post(p, t, b).await;
        self.ok(r, 201)
    }

    async fn commit(&self, item: &Value, supplier: &str) {
        let r = self
            .post(
                &format!("/work_items/{}/commit", s(&item["id"])),
                supplier,
                json!({"understanding": "understood"}),
            )
            .await;
        self.ok(r, 200);
    }

    async fn upload_with(
        &self,
        floor: &str,
        hash: &str,
        t: &str,
        bytes: &[u8],
        headers: &[(&str, &str)],
    ) -> Reply {
        let mut b = Request::builder()
            .method(Method::PUT)
            .uri(format!("/rest/v1/floors/{floor}/files/{hash}"))
            .header("authorization", format!("Bearer {t}"))
            .header("content-length", bytes.len().to_string());
        let mut keyed = false;
        for (k, v) in headers {
            keyed |= k.eq_ignore_ascii_case("idempotency-key");
            b = b.header(*k, *v);
        }
        if !keyed {
            b = b.header("idempotency-key", self.key());
        }
        self.app
            .send(b.body(Body::from(bytes.to_vec())).unwrap())
            .await
    }

    async fn upload(&self, floor: &str, t: &str, bytes: &[u8], ct: &str) -> Reply {
        self.upload_with(floor, &sha(bytes), t, bytes, &[("content-type", ct)])
            .await
    }

    async fn content(&self, floor: &str, hash: &str, t: &str) -> Reply {
        self.app
            .request(
                Method::GET,
                &format!("/rest/v1/floors/{floor}/files/{hash}/content"),
                &[
                    ("authorization", &format!("Bearer {t}")),
                    ("accept", "application/octet-stream"),
                ],
                None,
            )
            .await
    }

    async fn worker(&self, station: &str) -> String {
        let sid = insert_service_account(
            &self.app.db,
            Some(station.parse().unwrap()),
            None,
            "active",
            self.owner,
        )
        .await;
        mint_token(
            &self.app.db,
            &self.app.state.keys,
            Holder::ServiceAccount(sid),
            &RW,
            None,
        )
        .await
        .secret
    }

    async fn floor(&self) -> Floor {
        let a = &self.admin;
        let f = self
            .made(
                "/floors",
                a,
                json!({"name": format!("f-{}", Uuid::now_v7()), "top_group_name": "top"}),
            )
            .await;
        let rev = s(&f["default_revision_id"]).to_owned();
        let tree = self.ok(self.get(&format!("/floor_revisions/{rev}"), a).await, 200);
        let top = s(&tree["top_group_id"]).to_owned();
        let root = self
            .made("/stations", a, json!({"name": "root", "group_id": top}))
            .await;
        let other = self
            .made("/stations", a, json!({"name": "other", "group_id": top}))
            .await;
        let (root, other) = (s(&root["id"]).to_owned(), s(&other["id"]).to_owned());
        Floor {
            id: s(&f["id"]).to_owned(),
            rev,
            root_w: self.worker(&root).await,
            other_w: self.worker(&other).await,
            root,
            other,
        }
    }

    async fn archive(&self, fl: &Floor, bytes: &[u8]) -> String {
        let r = self
            .upload(&fl.id, &self.admin, bytes, "application/gzip")
            .await;
        assert!(matches!(r.status.as_u16(), 200 | 201), "{:?}", r.json());
        sha(bytes)
    }

    async fn skill(&self, fl: &Floor, name: &str, files: &[(&str, &[u8])]) -> Value {
        let archive = self.archive(fl, &tgz(files)).await;
        self.made(
            "/skills",
            &self.admin,
            json!({"floor_revision_id": fl.rev, "name": name, "archive_sha256": archive}),
        )
        .await
    }

    async fn events(&self, wo: &str) -> Vec<(String, Value)> {
        sqlx::query_as(
            "SELECT kind, detail FROM history_events WHERE work_order_id = $1 ORDER BY seq",
        )
        .bind(wo.parse::<Uuid>().unwrap())
        .fetch_all(&self.app.db.pool)
        .await
        .unwrap()
    }
}

#[tokio::test]
async fn without_storage_file_endpoints_answer_503_and_the_rest_works() {
    let c = Ctx::new(false).await;
    let fl = c.floor().await;
    let r = c.upload(&fl.id, &c.admin, b"hello", "text/plain").await;
    problem(&r, 503, "unavailable");
    let r = c.content(&fl.id, &sha(b"hello"), &c.admin).await;
    problem(&r, 503, "unavailable");
    let r = c
        .post(
            "/skills",
            &c.admin,
            json!({"floor_revision_id": fl.rev, "name": "x", "archive_sha256": sha(b"x")}),
        )
        .await;
    field(&r, "/archive_sha256", "invalid_reference");
    assert_eq!(c.app.get("/healthz").await.status, 200);
}

#[tokio::test]
async fn upload_is_content_addressed_and_idempotent() {
    let c = Ctx::new(true).await;
    let fake = c.s3.clone().unwrap();
    let fl = c.floor().await;
    let body = b"# Notes\nhello\n";
    let first = c.ok(
        c.upload(&fl.id, &c.member, body, "Text/Markdown").await,
        201,
    );
    assert_eq!(first["sha256"], sha(body));
    assert_eq!(first["size"], body.len());
    assert_eq!(first["media_type"], "text/markdown");
    assert_eq!(first["kind"], "file");
    let (ct, stored) = fake.object(&format!("sha256/{}", sha(body))).unwrap();
    assert_eq!(
        (ct.as_str(), stored.as_slice()),
        ("text/markdown", &body[..])
    );

    let again = c.ok(c.upload(&fl.id, &c.admin, body, "text/plain").await, 200);
    assert_eq!(again, first);
    assert_eq!(fake.count(), 1);

    let k = c.key();
    let h = [
        ("content-type", "text/plain"),
        ("idempotency-key", k.as_str()),
    ];
    let other = b"other";
    let r1 = c
        .upload_with(&fl.id, &sha(other), &c.member, other, &h)
        .await;
    let r2 = c
        .upload_with(&fl.id, &sha(other), &c.member, other, &h)
        .await;
    assert_eq!((r1.status.as_u16(), r2.status.as_u16()), (201, 201));
    assert_eq!(r2.header("idempotent-replayed"), "true");

    let none = c
        .upload_with(&fl.id, &sha(b"zz"), &c.member, b"zz", &[])
        .await;
    assert_eq!(c.ok(none, 201)["media_type"], "application/octet-stream");

    let wrong = c
        .upload_with(&fl.id, &sha(b"something else"), &c.member, b"tampered", &[])
        .await;
    field(&wrong, "sha256", "invalid_format");
    assert!(
        fake.object(&format!("sha256/{}", sha(b"something else")))
            .is_none()
    );
    let wrong = c
        .upload_with(&fl.id, &sha(body), &c.member, b"# Notes\nhellO\n", &[])
        .await;
    field(&wrong, "sha256", "invalid_format");

    let big = vec![b'a'; MAX as usize + 1];
    problem(
        &c.upload(&fl.id, &c.member, &big, "text/plain").await,
        413,
        "payload_too_large",
    );
    let exact = vec![b'a'; MAX as usize];
    c.ok(c.upload(&fl.id, &c.member, &exact, "text/plain").await, 201);

    let bad_ct = c
        .upload_with(
            &fl.id,
            &sha(b"q"),
            &c.member,
            b"q",
            &[("content-type", "nonsense")],
        )
        .await;
    field(&bad_ct, "Content-Type", "invalid_format");

    let no_key = c
        .app
        .send(
            Request::put(format!("/rest/v1/floors/{}/files/{}", fl.id, sha(b"q")))
                .header("authorization", format!("Bearer {}", c.member))
                .header("content-length", "1")
                .body(Body::from("q"))
                .unwrap(),
        )
        .await;
    problem(&no_key, 400, "idempotency_key_required");
    let no_len = c
        .app
        .send(
            Request::put(format!("/rest/v1/floors/{}/files/{}", fl.id, sha(b"q")))
                .header("authorization", format!("Bearer {}", c.member))
                .header("idempotency-key", "nl")
                .body(Body::from("q"))
                .unwrap(),
        )
        .await;
    field(&no_len, "Content-Length", "required");

    let r = c.upload_with(&fl.id, "ABC", &c.member, b"q", &[]).await;
    problem(&r, 404, "not_found");
    let r = c
        .upload(&Uuid::now_v7().to_string(), &c.member, b"q", "text/plain")
        .await;
    problem(&r, 404, "not_found");
    assert!(fake.refused.lock().unwrap().is_empty());
}

#[tokio::test]
async fn who_may_upload_and_read_files() {
    let c = Ctx::new(true).await;
    let fl = c.floor().await;
    let other_floor = c.floor().await;
    problem(
        &c.upload(&fl.id, &c.viewer, b"v", "text/plain").await,
        403,
        "forbidden",
    );
    let w = c.ok(
        c.upload(&fl.id, &fl.root_w, b"from worker", "text/plain")
            .await,
        201,
    );
    assert_eq!(w["floor_id"], fl.id);
    problem(
        &c.upload(&other_floor.id, &fl.root_w, b"x", "text/plain")
            .await,
        404,
        "not_found",
    );

    let h = sha(b"from worker");
    let got = c.content(&fl.id, &h, &c.admin).await;
    assert_eq!(got.status, 200);
    assert_eq!(got.body, b"from worker");
    assert_eq!(got.header("content-type"), "text/plain");
    assert_eq!(got.header("etag"), format!("\"{h}\""));
    assert_eq!(got.header("x-content-type-options"), "nosniff");
    assert_eq!(got.header("content-disposition"), "attachment");
    let cached = c
        .app
        .request(
            Method::GET,
            &format!("/rest/v1/floors/{}/files/{h}/content", fl.id),
            &[
                ("authorization", &format!("Bearer {}", c.admin)),
                ("if-none-match", &format!("\"{h}\"")),
            ],
            None,
        )
        .await;
    assert_eq!(cached.status, 304);
    c.ok(
        c.get(&format!("/floors/{}/files/{h}", fl.id), &c.admin)
            .await,
        200,
    );

    for t in [&c.viewer, &c.member, &fl.root_w, &fl.other_w] {
        problem(&c.content(&fl.id, &h, t).await, 404, "not_found");
        problem(
            &c.get(&format!("/floors/{}/files/{h}", fl.id), t).await,
            404,
            "not_found",
        );
    }
    problem(
        &c.content(&other_floor.id, &h, &c.admin).await,
        404,
        "not_found",
    );

    let id = insert_user_with(&c.app.db, "admin", "active").await;
    let no_read = mint_token(
        &c.app.db,
        &c.app.state.keys,
        Holder::User(id),
        &[Scope::Work],
        None,
    )
    .await
    .secret;
    problem(&c.content(&fl.id, &h, &no_read).await, 403, "forbidden");
}

#[tokio::test]
async fn skills_freeze_fork_and_are_read_by_their_station_only() {
    let c = Ctx::new(true).await;
    let fl = c.floor().await;
    let review = c
        .skill(
            &fl,
            "review",
            &[
                ("SKILL.md", b"# Review\n"),
                ("scripts/check.sh", b"echo ok\n"),
            ],
        )
        .await;
    let deploy = c.skill(&fl, "deploy", &[("SKILL.md", b"# Deploy\n")]).await;
    assert_eq!(review["kind"], "skill");
    assert_eq!(review["floor_id"], fl.id);
    let review_tgz = tgz(&[
        ("SKILL.md", b"# Review\n"),
        ("scripts/check.sh", b"echo ok\n"),
    ]);
    let review_sha = sha(&review_tgz);
    assert_eq!(review["archive"]["sha256"], review_sha);
    assert_eq!(review["archive"]["size"], review_tgz.len());
    assert_eq!(review["archive"]["media_type"], "application/gzip");
    let deploy_sha = sha(&tgz(&[("SKILL.md", b"# Deploy\n")]));

    let dup = c
        .post(
            "/skills",
            &c.admin,
            json!({"floor_revision_id": fl.rev, "name": "review", "archive_sha256": review_sha}),
        )
        .await;
    problem(&dup, 409, "conflict");
    let no_main = c.archive(&fl, &tgz(&[("a.md", b"# A\n")])).await;
    let r = c
        .post(
            "/skills",
            &c.admin,
            json!({"floor_revision_id": fl.rev, "name": "x", "archive_sha256": no_main}),
        )
        .await;
    field(&r, "/archive_sha256", "required");
    let escaping = c.archive(&fl, &escaping_tgz()).await;
    let r = c
        .post(
            "/skills",
            &c.admin,
            json!({"floor_revision_id": fl.rev, "name": "x", "archive_sha256": escaping}),
        )
        .await;
    field(&r, "/archive_sha256", "invalid_format");
    assert!(r.json().to_string().contains("outside"), "{}", r.json());
    let plain = c.archive(&fl, b"# not an archive\n").await;
    let r = c
        .post(
            "/skills",
            &c.admin,
            json!({"floor_revision_id": fl.rev, "name": "x", "archive_sha256": plain}),
        )
        .await;
    field(&r, "/archive_sha256", "invalid_format");
    let r = c
        .post(
            "/skills",
            &c.admin,
            json!({"floor_revision_id": fl.rev, "name": "x", "archive_sha256": sha(b"never uploaded")}),
        )
        .await;
    field(&r, "/archive_sha256", "invalid_reference");
    let bad = c
        .post(
            "/skills",
            &c.admin,
            json!({"floor_revision_id": fl.rev, "name": "Bad_Name", "archive_sha256": "nope"}),
        )
        .await;
    field(&bad, "/name", "invalid_format");
    field(&bad, "/archive_sha256", "invalid_format");
    let by_member = c
        .post(
            "/skills",
            &c.member,
            json!({"floor_revision_id": fl.rev, "name": "m", "archive_sha256": review_sha}),
        )
        .await;
    problem(&by_member, 403, "forbidden");

    let r = c
        .patch(
            &format!("/stations/{}", fl.root),
            &c.admin,
            json!({"skills": ["review", "nope"]}),
        )
        .await;
    field(&r, "/skills/1", "invalid_reference");
    let r = c
        .patch(
            &format!("/stations/{}", fl.root),
            &c.admin,
            json!({"skills": ["review", "review"]}),
        )
        .await;
    field(&r, "/skills/1", "invalid_format");
    let root = c.ok(
        c.patch(
            &format!("/stations/{}", fl.root),
            &c.admin,
            json!({"skills": ["review"]}),
        )
        .await,
        200,
    );
    assert_eq!(root["skills"], json!(["review"]));
    c.ok(
        c.patch(
            &format!("/stations/{}", fl.other),
            &c.admin,
            json!({"skills": ["deploy"]}),
        )
        .await,
        200,
    );
    let r = c
        .call(
            Method::DELETE,
            &format!("/skills/{}", s(&review["id"])),
            &c.admin,
            None,
        )
        .await;
    problem(&r, 409, "invalid_state");

    let list = c.ok(c.get("/skills", &fl.root_w).await, 200);
    let names: Vec<&str> = list["data"]
        .as_array()
        .unwrap()
        .iter()
        .map(|k| s(&k["name"]))
        .collect();
    assert_eq!(names, ["review"]);
    let all = c.ok(
        c.get(&format!("/skills?floor_revision_id={}", fl.rev), &c.admin)
            .await,
        200,
    );
    assert_eq!(all["data"].as_array().unwrap().len(), 2);
    assert_eq!(all["data"][0]["name"], "deploy");
    c.ok(
        c.get(&format!("/skills/{}", s(&review["id"])), &fl.root_w)
            .await,
        200,
    );
    problem(
        &c.get(&format!("/skills/{}", s(&deploy["id"])), &fl.root_w)
            .await,
        404,
        "not_found",
    );
    problem(&c.get("/skills", &c.viewer).await, 403, "forbidden");
    problem(
        &c.get(&format!("/skills/{}", s(&review["id"])), &c.member)
            .await,
        403,
        "forbidden",
    );
    let st = c.ok(
        c.get(&format!("/stations/{}", fl.root), &fl.other_w).await,
        200,
    );
    assert_eq!(st["skills"], json!(["review"]));

    let got = c.content(&fl.id, &review_sha, &fl.root_w).await;
    assert_eq!(
        (got.status.as_u16(), got.body.as_slice()),
        (200, review_tgz.as_slice())
    );
    let mut unpacked = tar::Archive::new(flate2::read::GzDecoder::new(got.body.as_slice()));
    let modes: Vec<(String, u32)> = unpacked
        .entries()
        .unwrap()
        .map(|e| {
            let e = e.unwrap();
            (
                e.path().unwrap().to_string_lossy().into_owned(),
                e.header().mode().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        modes,
        [
            ("SKILL.md".to_owned(), 0o644),
            ("scripts/check.sh".to_owned(), 0o755)
        ]
    );
    problem(
        &c.content(&fl.id, &review_sha, &fl.other_w).await,
        404,
        "not_found",
    );
    c.ok(
        c.get(
            &format!("/floors/{}/files/{}", fl.id, deploy_sha),
            &fl.other_w,
        )
        .await,
        200,
    );

    c.made(
        "/work_orders",
        &c.member,
        json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "1000"}),
    )
    .await;
    let r = c
        .patch(
            &format!("/skills/{}", s(&review["id"])),
            &c.admin,
            json!({"archive_sha256": deploy_sha}),
        )
        .await;
    problem(&r, 409, "revision_frozen");
    let r = c
        .post(
            "/skills",
            &c.admin,
            json!({"floor_revision_id": fl.rev, "name": "late", "archive_sha256": deploy_sha}),
        )
        .await;
    problem(&r, 409, "revision_frozen");

    let fork = c
        .made(
            "/floor_revisions",
            &c.admin,
            json!({"from_revision_id": fl.rev}),
        )
        .await;
    let fork_id = s(&fork["id"]);
    let copied = c.ok(
        c.get(&format!("/skills?floor_revision_id={fork_id}"), &c.admin)
            .await,
        200,
    );
    let copied = copied["data"].as_array().unwrap();
    assert_eq!(copied.len(), 2);
    let review2 = copied.iter().find(|k| k["name"] == "review").unwrap();
    assert_ne!(review2["id"], review["id"]);
    assert_eq!(review2["archive"], review["archive"]);
    let root2 = fork["stations"]
        .as_array()
        .unwrap()
        .iter()
        .find(|st| st["name"] == "root")
        .unwrap();
    assert_eq!(root2["skills"], json!(["review"]));
    let updated = c.ok(
        c.patch(
            &format!("/skills/{}", s(&review2["id"])),
            &c.admin,
            json!({"archive_sha256": deploy_sha}),
        )
        .await,
        200,
    );
    assert_eq!(updated["archive"]["sha256"], deploy_sha);
    let original = c.ok(
        c.get(&format!("/skills/{}", s(&review["id"])), &c.admin)
            .await,
        200,
    );
    assert_eq!(original["archive"]["sha256"], review_sha);
    assert_eq!(c.s3.as_ref().unwrap().count(), 5);
}

#[tokio::test]
async fn a_skill_archive_is_checked_while_it_uploads() {
    let c = Ctx::new(true).await;
    let fl = c.floor().await;
    let archive = c.archive(&fl, &tgz(&[("SKILL.md", b"# Old\n")])).await;
    sqlx::query(
        "UPDATE files SET skill_check = NULL, skill_refusal_code = NULL, skill_refusal = NULL",
    )
    .execute(&c.app.db.pool)
    .await
    .unwrap();
    let create = || {
        c.post(
            "/skills",
            &c.admin,
            json!({"floor_revision_id": fl.rev, "name": "old", "archive_sha256": archive}),
        )
    };
    let r = create().await;
    field(&r, "/archive_sha256", "invalid_format");
    assert!(
        r.json().to_string().contains("upload it again"),
        "{}",
        r.json()
    );
    c.archive(&fl, &tgz(&[("SKILL.md", b"# Old\n")])).await;
    let made = create().await;
    assert_eq!(made.status, 201, "{}", String::from_utf8_lossy(&made.body));

    let escaping = c.archive(&fl, &escaping_tgz()).await;
    let state: (String, String) =
        sqlx::query_as("SELECT skill_check, skill_refusal FROM files WHERE sha256 = $1")
            .bind(&escaping)
            .fetch_one(&c.app.db.pool)
            .await
            .unwrap();
    assert_eq!(state.0, "refused");
    assert!(state.1.contains("outside"), "{}", state.1);
}

#[tokio::test]
async fn file_attachments_on_return_and_create() {
    let c = Ctx::new(true).await;
    let fl = c.floor().await;
    let other_floor = c.floor().await;
    let wo = c
        .made(
            "/work_orders",
            &c.member,
            json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "1000"}),
        )
        .await;
    c.commit(&wo, &fl.root_w).await;
    let wo_id = s(&wo["id"]).to_owned();
    let report = b"%PDF-1.7 result";
    let up = c.ok(
        c.upload(&fl.id, &fl.root_w, report, "application/pdf")
            .await,
        201,
    );
    c.ok(
        c.upload(&other_floor.id, &c.admin, b"elsewhere", "text/plain")
            .await,
        201,
    );
    problem(
        &c.content(&fl.id, &sha(report), &c.viewer).await,
        404,
        "not_found",
    );

    let brief = b"a brief for the other Station";
    c.ok(c.upload(&fl.id, &fl.root_w, brief, "text/plain").await, 201);
    problem(
        &c.content(&fl.id, &sha(brief), &fl.other_w).await,
        404,
        "not_found",
    );
    let child = c
        .post(
            "/work_items",
            &fl.root_w,
            json!({"parent_id": wo_id, "supplying_station_id": fl.other, "title": "C", "request": "r",
                   "budget_nano": "10", "attachments": [{"label": "Brief", "file_sha256": sha(brief)}]}),
        )
        .await;
    let child = c.ok(child, 201);
    c.commit(&child, &fl.other_w).await;
    let got = c.content(&fl.id, &sha(brief), &fl.other_w).await;
    assert_eq!(
        (got.status.as_u16(), got.body.as_slice()),
        (200, &brief[..])
    );
    let (_, created) = c
        .events(&wo_id)
        .await
        .into_iter()
        .find(|(k, _)| k == "created")
        .unwrap();
    assert_eq!(created["attachments"][0]["file"]["sha256"], sha(brief));
    let r = c
        .post(
            &format!("/work_items/{}/return", s(&child["id"])),
            &fl.other_w,
            json!({"result": "ok"}),
        )
        .await;
    c.ok(r, 200);
    c.ok(
        c.post(
            &format!("/work_items/{}/accept", s(&child["id"])),
            &fl.root_w,
            json!({}),
        )
        .await,
        200,
    );

    let ret = |atts: Value| {
        let c = &c;
        let wo_id = wo_id.clone();
        let t = fl.root_w.clone();
        async move {
            c.post(
                &format!("/work_items/{wo_id}/return"),
                &t,
                json!({"result": "done", "attachments": atts}),
            )
            .await
        }
    };
    field(
        &ret(json!([{"label": "both", "url": "https://x.example", "file_sha256": sha(report)}]))
            .await,
        "/attachments/0",
        "required",
    );
    field(
        &ret(json!([{"label": "neither"}])).await,
        "/attachments/0",
        "required",
    );
    field(
        &ret(json!([{"label": "bad", "file_sha256": "xyz"}])).await,
        "/attachments/0/file_sha256",
        "invalid_format",
    );
    field(
        &ret(json!([{"label": "foreign", "file_sha256": sha(b"elsewhere")}])).await,
        "/attachments/0/file_sha256",
        "invalid_reference",
    );
    let r = ret(json!([
        {"label": "Report", "file_sha256": sha(report)},
        {"label": "Link", "url": "https://example.com/pr/1"}
    ]))
    .await;
    c.ok(r, 200);

    let atts = c.ok(
        c.get(&format!("/attachments?work_item_id={wo_id}"), &c.viewer)
            .await,
        200,
    );
    let atts = atts["data"].as_array().unwrap();
    assert_eq!(atts[0]["url"], Value::Null);
    assert_eq!(
        atts[0]["file"],
        json!({"floor_id": fl.id, "sha256": sha(report), "size": report.len(), "media_type": "application/pdf"})
    );
    assert_eq!(atts[1]["file"], Value::Null);
    assert_eq!(atts[1]["url"], "https://example.com/pr/1");

    let (_, detail) = c
        .events(&wo_id)
        .await
        .into_iter()
        .rev()
        .find(|(k, _)| k == "returned")
        .unwrap();
    assert_eq!(detail["attachment_count"], 2);
    assert_eq!(
        detail["attachments"][0]["file"],
        json!({"sha256": up["sha256"], "size": report.len(), "media_type": "application/pdf"})
    );
    assert_eq!(detail["attachments"][1]["url"], "https://example.com/pr/1");

    for t in [&c.viewer, &c.member, &fl.root_w] {
        let got = c.content(&fl.id, &sha(report), t).await;
        assert_eq!(
            (got.status.as_u16(), got.body.as_slice()),
            (200, &report[..])
        );
    }
    problem(
        &c.content(&fl.id, &sha(report), &fl.other_w).await,
        404,
        "not_found",
    );
}

#[tokio::test]
async fn a_work_order_is_submitted_with_input_attachments() {
    let c = Ctx::new(true).await;
    let fl = c.floor().await;
    let other_floor = c.floor().await;
    let spec = b"# the spec\nbuild the thing\n";
    let data = b"a,b\n1,2\n";
    c.ok(
        c.upload(&fl.id, &c.member, spec, "text/markdown").await,
        201,
    );
    c.ok(c.upload(&fl.id, &c.member, data, "text/csv").await, 201);
    c.ok(
        c.upload(&other_floor.id, &c.admin, b"elsewhere", "text/plain")
            .await,
        201,
    );
    let submit = |atts: Value| {
        let (c, floor) = (&c, fl.id.clone());
        async move {
            c.post(
                "/work_orders",
                &c.member,
                json!({"floor_id": floor, "title": "T", "request": "R", "budget_nano": "1000",
                       "attachments": atts}),
            )
            .await
        }
    };

    // Refusals name the element, as on POST /work_items.
    field(
        &submit(json!([{"label": "both", "url": "https://x.example", "file_sha256": sha(spec)}]))
            .await,
        "/attachments/0",
        "required",
    );
    field(
        &submit(json!([{"label": "neither"}])).await,
        "/attachments/0",
        "required",
    );
    field(
        &submit(json!([{"label": "u", "url": "ftp://x.example"}])).await,
        "/attachments/0/url",
        "invalid_format",
    );
    field(
        &submit(json!([{"label": "ok", "url": "https://x.example"}, {"label": "bad", "file_sha256": "xyz"}]))
            .await,
        "/attachments/1/file_sha256",
        "invalid_format",
    );
    field(
        &submit(json!([{"label": "never uploaded", "file_sha256": sha(b"never uploaded")}])).await,
        "/attachments/0/file_sha256",
        "invalid_reference",
    );
    field(
        &submit(json!([{"label": "foreign", "file_sha256": sha(b"elsewhere")}])).await,
        "/attachments/0/file_sha256",
        "invalid_reference",
    );
    field(
        &submit(json!(vec![
            json!({"label": "l", "url": "https://e.test/x"});
            101
        ]))
        .await,
        "/attachments",
        "out_of_range",
    );
    // Nothing was created by the refusals.
    let none = c.ok(c.get("/work_orders", &c.admin).await, 200);
    assert_eq!(none["data"].as_array().unwrap().len(), 0);

    let wo = c.ok(
        submit(json!([
            {"label": "Spec", "file_sha256": sha(spec)},
            {"label": "Data", "file_sha256": sha(data)},
            {"label": "Reference", "url": "https://example.com/ref"}
        ]))
        .await,
        201,
    );
    let wo_id = s(&wo["id"]).to_owned();

    // The root item carries them, in order, with the File's size and media type.
    let atts = c.ok(
        c.get(&format!("/attachments?work_item_id={wo_id}"), &c.viewer)
            .await,
        200,
    );
    let atts = atts["data"].as_array().unwrap();
    assert_eq!(atts.len(), 3);
    assert_eq!(atts[0]["label"], "Spec");
    assert_eq!(
        atts[0]["file"],
        json!({"floor_id": fl.id, "sha256": sha(spec), "size": spec.len(), "media_type": "text/markdown"})
    );
    assert_eq!(atts[2]["url"], "https://example.com/ref");
    assert_eq!(atts[2]["file"], Value::Null);
    assert!(
        atts.iter()
            .all(|a| a["attached_on"] == "create" && a["attempt"] == 1)
    );

    // The `submitted` event shows them.
    let (_, submitted) = c
        .events(&wo_id)
        .await
        .into_iter()
        .find(|(k, _)| k == "submitted")
        .unwrap();
    assert_eq!(submitted["attachment_count"], 3);
    assert_eq!(
        submitted["attachments"][1]["file"],
        json!({"sha256": sha(data), "size": data.len(), "media_type": "text/csv"})
    );
    assert_eq!(
        submitted["attachments"][2]["url"],
        "https://example.com/ref"
    );

    // Without `attachments` a Work Order has none, as before.
    let plain = c
        .made(
            "/work_orders",
            &c.member,
            json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "1000"}),
        )
        .await;
    let none = c.ok(
        c.get(
            &format!("/attachments?work_item_id={}", s(&plain["id"])),
            &c.admin,
        )
        .await,
        200,
    );
    assert!(none["data"].as_array().unwrap().is_empty());

    // Reading: the Worker of the Station that supplies the root item reads the File; the Worker of a Station
    // that cannot see the item gets 404.
    let got = c.content(&fl.id, &sha(spec), &fl.root_w).await;
    assert_eq!((got.status.as_u16(), got.body.as_slice()), (200, &spec[..]));
    assert_eq!(got.header("content-type"), "text/markdown");
    let got = c.content(&fl.id, &sha(spec), &c.viewer).await;
    assert_eq!(got.status.as_u16(), 200);
    problem(
        &c.content(&fl.id, &sha(spec), &fl.other_w).await,
        404,
        "not_found",
    );
    problem(
        &c.get(
            &format!("/floors/{}/files/{}", fl.id, sha(spec)),
            &fl.other_w,
        )
        .await,
        404,
        "not_found",
    );
    let got = c
        .get(
            &format!("/floors/{}/files/{}", fl.id, sha(spec)),
            &fl.root_w,
        )
        .await;
    assert_eq!(c.ok(got, 200)["size"], spec.len());

    // Further down the tree: a child's supplier does not read the root's inputs just by being given a child; the
    // Station that holds them passes one on by attaching the same File to the child.
    c.commit(&wo, &fl.root_w).await;
    let child = c
        .made(
            "/work_items",
            &fl.root_w,
            json!({"parent_id": wo_id, "supplying_station_id": fl.other, "title": "C", "request": "r",
                   "budget_nano": "10", "attachments": [{"label": "Data", "file_sha256": sha(data)}]}),
        )
        .await;
    problem(
        &c.content(&fl.id, &sha(spec), &fl.other_w).await,
        404,
        "not_found",
    );
    let got = c.content(&fl.id, &sha(data), &fl.other_w).await;
    assert_eq!((got.status.as_u16(), got.body.as_slice()), (200, &data[..]));
    assert_eq!(s(&child["parent_id"]), wo_id);
}
