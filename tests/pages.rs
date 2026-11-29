//! Password Sessions and the pages (SPEC §7, ADR-0008), in-process over a test database.

mod support;

use axum::http::Method;
use matara::crypto;
use std::{collections::BTreeMap, time::Duration};
use support::app::{Reply, TestApp};

const BASE: &str = "http://localhost:8080";
const EMAIL: &str = "Pat@Example.test";
const PASSWORD: &str = "a long enough password";

async fn app_with(tweak: impl FnOnce(&mut matara::config::Config)) -> TestApp {
    let app = TestApp::with(utoipa_axum::router::OpenApiRouter::new(), |c| {
        c.base_url = BASE.into();
        tweak(c);
    })
    .await;
    let id = support::fixtures::insert_user(&app.db, "member")
        .await
        .unwrap();
    sqlx::query("UPDATE users SET email = $2 WHERE id = $1")
        .bind(id)
        .bind(EMAIL)
        .execute(&app.db.pool)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO password_credentials (id, user_id, login_email, password_hash, changed_at, created_at, updated_at) \
         VALUES (gen_random_uuid(), $1, lower($2), $3, now(), now(), now())",
    )
    .bind(id)
    .bind(EMAIL)
    .bind(crypto::hash_password(PASSWORD))
    .execute(&app.db.pool)
    .await
    .unwrap();
    app
}

#[derive(Default)]
struct Jar(BTreeMap<String, String>);

impl Jar {
    fn absorb(&mut self, r: &Reply) {
        for line in r.headers.get_all("set-cookie") {
            let line = line.to_str().unwrap();
            let (name, rest) = line.split_once('=').unwrap();
            let value = rest.split(';').next().unwrap();
            if value.is_empty() {
                self.0.remove(name);
            } else {
                self.0.insert(name.to_owned(), value.to_owned());
            }
        }
    }
    fn header(&self) -> String {
        self.0
            .iter()
            .map(|(k, v)| format!("{k}={v}"))
            .collect::<Vec<_>>()
            .join("; ")
    }
}

fn csrf(r: &Reply) -> String {
    let html = String::from_utf8_lossy(&r.body).into_owned();
    let at = html.find("name=\"csrf\" value=\"").expect("a csrf input") + 19;
    html[at..].split('"').next().unwrap().to_owned()
}

async fn browse(
    app: &TestApp,
    jar: &mut Jar,
    method: Method,
    path: &str,
    form: Option<String>,
) -> Reply {
    let cookie = jar.header();
    let mut h = vec![
        ("accept", "text/html"),
        ("origin", BASE),
        ("content-type", "application/x-www-form-urlencoded"),
    ];
    if !cookie.is_empty() {
        h.push(("cookie", &cookie));
    }
    let r = app.request(method, path, &h, form.as_deref()).await;
    jar.absorb(&r);
    r
}

async fn sign_in(app: &TestApp, jar: &mut Jar, password: &str) -> Reply {
    let page = browse(app, jar, Method::GET, "/auth/sign-in", None).await;
    let body = format!(
        "email={}&password={password}&csrf={}",
        EMAIL.replace('@', "%40"),
        csrf(&page)
    );
    browse(app, jar, Method::POST, "/auth/sign-in", Some(body)).await
}

#[tokio::test]
async fn sign_in_sets_hardened_cookies_and_opens_the_account_page() {
    let app = app_with(|_| {}).await;
    let mut jar = Jar::default();
    let r = sign_in(&app, &mut jar, PASSWORD).await;
    assert_eq!(r.status, 303);
    assert_eq!(r.header("location"), "/account");
    for line in r.headers.get_all("set-cookie") {
        let l = line.to_str().unwrap().to_lowercase();
        assert!(
            l.contains("httponly")
                && l.contains("secure")
                && l.contains("samesite=lax")
                && l.contains("path=/"),
            "{l}"
        );
        assert!(l.starts_with("__host-"));
    }
    let account = browse(&app, &mut jar, Method::GET, "/account", None).await;
    assert_eq!(account.status, 200);
    assert!(String::from_utf8_lossy(&account.body).contains(EMAIL));
    assert_eq!(account.header("cache-control"), "no-store");
}

#[tokio::test]
async fn pages_carry_security_headers() {
    let app = app_with(|_| {}).await;
    let r = app
        .request(
            Method::GET,
            "/auth/sign-in",
            &[("accept", "text/html")],
            None,
        )
        .await;
    assert!(
        r.header("content-security-policy")
            .starts_with("default-src 'self'; frame-ancestors 'none'; form-action 'self'")
    );
    assert_eq!(r.header("x-content-type-options"), "nosniff");
    assert_eq!(r.header("referrer-policy"), "same-origin");
}

#[tokio::test]
async fn forged_csrf_and_foreign_origin_are_refused() {
    let app = app_with(|_| {}).await;
    let mut jar = Jar::default();
    let page = browse(&app, &mut jar, Method::GET, "/auth/sign-in", None).await;
    let form = format!("email=x%40y.z&password={PASSWORD}&csrf=forged");
    assert_eq!(
        browse(&app, &mut jar, Method::POST, "/auth/sign-in", Some(form))
            .await
            .status,
        403
    );
    let good = format!("email=x%40y.z&password={PASSWORD}&csrf={}", csrf(&page));
    let cookie = jar.header();
    let r = app
        .request(
            Method::POST,
            "/auth/sign-in",
            &[
                ("origin", "https://evil.example"),
                ("cookie", &cookie),
                ("accept", "text/html"),
            ],
            Some(&good),
        )
        .await;
    assert_eq!(r.status, 403);
}

#[tokio::test]
async fn wrong_password_and_unknown_email_are_the_same_401_and_the_throttle_answers_429() {
    let app = app_with(|c| c.signin_max_attempts = 2).await;
    let (mut a, mut b) = (Jar::default(), Jar::default());
    let wrong = sign_in(&app, &mut a, "wrong password!!").await;
    assert_eq!(wrong.status, 401);
    let page = browse(&app, &mut b, Method::GET, "/auth/sign-in", None).await;
    let body = format!(
        "email=nobody%40example.test&password=wrong&csrf={}",
        csrf(&page)
    );
    assert_eq!(
        browse(&app, &mut b, Method::POST, "/auth/sign-in", Some(body))
            .await
            .status,
        401
    );
    assert_eq!(sign_in(&app, &mut a, "wrong password!!").await.status, 401);
    assert_eq!(
        sign_in(&app, &mut a, PASSWORD).await.status,
        429,
        "even the right password while throttled"
    );
}

#[tokio::test]
async fn refresh_rotates_the_token_and_a_reused_one_ends_the_session() {
    let app = app_with(|c| c.session_access_ttl = Duration::from_secs(1)).await;
    let mut jar = Jar::default();
    sign_in(&app, &mut jar, PASSWORD).await;
    let first = jar.0.clone();
    tokio::time::sleep(Duration::from_millis(1300)).await;
    assert_eq!(
        browse(&app, &mut jar, Method::GET, "/account", None)
            .await
            .status,
        200
    );
    assert_ne!(
        jar.0["__Host-matara_refresh"], first["__Host-matara_refresh"],
        "rotated on use"
    );
    // the old refresh token (and the expired access cookie) presented again: theft signal
    let mut thief = Jar(first);
    assert_eq!(
        browse(&app, &mut thief, Method::GET, "/account", None)
            .await
            .status,
        303
    );
    assert_eq!(
        browse(&app, &mut jar, Method::GET, "/account", None)
            .await
            .status,
        303,
        "the Session was revoked"
    );
}

#[tokio::test]
async fn sign_out_needs_the_csrf_token_and_revokes_at_once() {
    let app = app_with(|_| {}).await;
    let mut jar = Jar::default();
    sign_in(&app, &mut jar, PASSWORD).await;
    let old = Jar(jar.0.clone());
    let page = browse(&app, &mut jar, Method::GET, "/account", None).await;
    assert_eq!(
        browse(
            &app,
            &mut jar,
            Method::POST,
            "/auth/sign-out",
            Some("csrf=forged".into())
        )
        .await
        .status,
        403
    );
    let r = browse(
        &app,
        &mut jar,
        Method::POST,
        "/auth/sign-out",
        Some(format!("csrf={}", csrf(&page))),
    )
    .await;
    assert_eq!(
        (r.status.as_u16(), r.header("location")),
        (303, "/auth/signed-out")
    );
    let mut replay = old;
    assert_eq!(
        browse(&app, &mut replay, Method::GET, "/account", None)
            .await
            .status,
        303
    );
}

#[tokio::test]
async fn personal_token_page_shows_the_secret_once() {
    let app = app_with(|_| {}).await;
    let mut jar = Jar::default();
    sign_in(&app, &mut jar, PASSWORD).await;
    let form = browse(&app, &mut jar, Method::GET, "/account/tokens/new", None).await;
    let body = format!("name=ci&scopes=read&csrf={}", csrf(&form));
    let created = browse(&app, &mut jar, Method::POST, "/account/tokens", Some(body)).await;
    assert_eq!(created.status, 200);
    assert_eq!(created.header("cache-control"), "no-store");
    let html = String::from_utf8_lossy(&created.body).into_owned();
    let at = html.find("mtr_").expect("the secret is shown");
    let secret: String = html[at..]
        .chars()
        .take_while(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-'))
        .collect();
    assert_eq!(app.get_as("/rest/v1/me", &secret).await.status, 200);
    let account = browse(&app, &mut jar, Method::GET, "/account", None).await;
    assert!(!String::from_utf8_lossy(&account.body).contains(&secret));
}

#[tokio::test]
async fn wrong_place_and_html_404_negotiation() {
    let app = app_with(|_| {}).await;
    let html = [("accept", "text/html")];
    let r = app.request(Method::GET, "/", &html, None).await;
    assert_eq!(r.status, 200);
    for link in [
        "/auth/sign-in",
        "/account",
        "/rest/v1/openapi.json",
        "/websocket/v1/asyncapi.json",
    ] {
        assert!(String::from_utf8_lossy(&r.body).contains(link));
    }
    for p in ["/rest/v1", "/rest/v1/", "/no/such/page"] {
        let r = app.request(Method::GET, p, &html, None).await;
        assert_eq!(r.status, 404, "{p}");
        assert!(r.header("content-type").starts_with("text/html"), "{p}");
    }
    let j = app
        .request(
            Method::GET,
            "/rest/v1",
            &[("accept", "application/json")],
            None,
        )
        .await;
    assert!(
        j.header("content-type")
            .starts_with("application/problem+json")
    );
    let j = app
        .request(
            Method::GET,
            "/no/such/page",
            &[("accept", "application/json")],
            None,
        )
        .await;
    assert!(
        j.header("content-type")
            .starts_with("application/problem+json")
    );
}

#[tokio::test]
async fn assets_are_immutable_and_unknown_ones_404() {
    let app = app_with(|_| {}).await;
    let page = app
        .request(
            Method::GET,
            "/auth/sign-in",
            &[("accept", "text/html")],
            None,
        )
        .await;
    let html = String::from_utf8_lossy(&page.body).into_owned();
    let at = html.find("/assets/").expect("a linked asset");
    let url: String = html[at..].chars().take_while(|c| *c != '"').collect();
    let r = app.get(&url).await;
    assert_eq!(r.status, 200);
    assert!(r.header("cache-control").contains("immutable"));
    assert_eq!(app.get("/assets/nope.css").await.status, 404);
    assert_eq!(app.get("/assets/manifest.json").await.status, 404);
}

#[tokio::test]
async fn a_refresh_that_lost_a_race_does_not_end_the_session() {
    let app = app_with(|c| c.session_access_ttl = Duration::from_secs(1)).await;
    let mut jar = Jar::default();
    sign_in(&app, &mut jar, PASSWORD).await;
    let (id, _) =
        matara::app::sessions::parse_access(&app.state.keys, &jar.0["__Host-matara_access"])
            .unwrap();
    let old_hash = app
        .state
        .keys
        .hash_refresh_token(&jar.0["__Host-matara_refresh"]);
    tokio::time::sleep(Duration::from_millis(1200)).await;
    // another request of the same browser holds the Session row: it is rotating the token right now
    let mut other = app.db.pool.begin().await.unwrap();
    sqlx::query("SELECT id FROM sessions WHERE id = $1 FOR UPDATE")
        .bind(id)
        .fetch_one(&mut *other)
        .await
        .unwrap();
    let racer = {
        let (app_router, cookie) = (app.router.clone(), jar.header());
        tokio::spawn(async move {
            use tower::ServiceExt;
            let req = axum::http::Request::get("/account")
                .header("accept", "text/html")
                .header("cookie", cookie)
                .body(axum::body::Body::empty())
                .unwrap();
            app_router.oneshot(req).await.unwrap()
        })
    };
    tokio::time::sleep(Duration::from_millis(300)).await;
    let new_hash = app
        .state
        .keys
        .hash_refresh_token("rotated-by-the-other-request");
    let when = time::OffsetDateTime::now_utc() + time::Duration::seconds(60);
    assert!(
        matara::store::sessions::rotate(
            &mut other,
            id,
            &old_hash,
            &new_hash,
            when,
            None,
            time::OffsetDateTime::now_utc()
        )
        .await
        .unwrap()
    );
    other.commit().await.unwrap();
    let resp = racer.await.unwrap();
    assert_eq!(
        resp.status(),
        200,
        "the loser of the race is served, not signed out"
    );
    assert!(
        resp.headers().get("set-cookie").is_none(),
        "the winner sets the cookies"
    );
    let revoked: Option<time::OffsetDateTime> =
        sqlx::query_scalar("SELECT revoked_at FROM sessions WHERE id = $1")
            .bind(id)
            .fetch_one(&app.db.pool)
            .await
            .unwrap();
    assert!(revoked.is_none());
}

#[tokio::test]
async fn a_token_rotated_out_two_generations_ago_still_ends_the_session() {
    let app = app_with(|c| c.session_access_ttl = Duration::from_secs(1)).await;
    let mut jar = Jar::default();
    sign_in(&app, &mut jar, PASSWORD).await;
    let first = jar.0.clone();
    for _ in 0..2 {
        tokio::time::sleep(Duration::from_millis(1200)).await;
        assert_eq!(
            browse(&app, &mut jar, Method::GET, "/account", None)
                .await
                .status,
            200
        );
    }
    let mut thief = Jar(first);
    assert_eq!(
        browse(&app, &mut thief, Method::GET, "/account", None)
            .await
            .status,
        303
    );
    assert_eq!(
        browse(&app, &mut jar, Method::GET, "/account", None)
            .await
            .status,
        303,
        "revoked"
    );
}

#[tokio::test]
async fn parallel_wrong_guesses_cannot_slip_past_the_throttle() {
    let app = app_with(|c| c.signin_max_attempts = 3).await;
    let mut jar = Jar::default();
    let page = browse(&app, &mut jar, Method::GET, "/auth/sign-in", None).await;
    let (cookie, token) = (jar.header(), csrf(&page));
    let attempts = (0..20).map(|_| {
        let (router, cookie, body) = (
            app.router.clone(),
            cookie.clone(),
            format!(
                "email={}&password=wrong-guess-1&csrf={token}",
                EMAIL.replace('@', "%40")
            ),
        );
        tokio::spawn(async move {
            use tower::ServiceExt;
            let req = axum::http::Request::post("/auth/sign-in")
                .header("origin", BASE)
                .header("cookie", cookie)
                .header("content-type", "application/x-www-form-urlencoded")
                .body(axum::body::Body::from(body))
                .unwrap();
            router.oneshot(req).await.unwrap().status().as_u16()
        })
    });
    let mut codes = Vec::new();
    for a in attempts {
        codes.push(a.await.unwrap());
    }
    assert_eq!(codes.iter().filter(|c| **c == 401).count(), 3, "{codes:?}");
    assert_eq!(codes.iter().filter(|c| **c == 429).count(), 17, "{codes:?}");
}
