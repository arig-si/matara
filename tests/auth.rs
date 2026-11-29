//! S1: API Token authentication, `GET /me`, token use cases, revocation notify (domain §7.7, SPEC §1.6, §3.2, §5.2).

mod support;

use matara::{
    app::{
        bootstrap::{self, Bootstrap},
        tokens::{self as app_tokens, NewToken},
    },
    config::Config,
    domain::{
        ids::new_id,
        principal::{Actor, Credential, Principal, Role, Scope},
    },
    store::tokens::{self, Holder},
};
use serde_json::Value;
use sqlx::{Row, postgres::PgListener};
use std::time::Duration;
use support::{
    app::{Reply, TestApp},
    fixtures::{Minted, floor_with_station, insert_service_account, insert_user_with, mint_token},
};
use time::OffsetDateTime;

const READ: &[Scope] = &[Scope::Read];

fn assert_401(r: &Reply) {
    assert_eq!(r.status, 401, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(r.header("content-type"), "application/problem+json");
    assert!(r.header("www-authenticate").contains("Bearer"));
    assert_eq!(r.json()["code"], "unauthorized");
}

struct World {
    app: TestApp,
    user: Minted,
    user_id: uuid::Uuid,
    sa: Minted,
    sa_id: uuid::Uuid,
    worker: Minted,
    station: uuid::Uuid,
}

async fn world() -> World {
    let app = TestApp::new().await;
    let keys = app.state.keys.clone();
    let user_id = insert_user_with(&app.db, "member", "active").await;
    let sa_id = insert_service_account(&app.db, None, Some("admin"), "active", user_id).await;
    let (_, _, _, station) = floor_with_station(&app.db).await;
    let worker_id = insert_service_account(&app.db, Some(station), None, "active", user_id).await;
    let user = mint_token(&app.db, &keys, Holder::User(user_id), READ, None).await;
    let sa = mint_token(&app.db, &keys, Holder::ServiceAccount(sa_id), READ, None).await;
    let worker = mint_token(
        &app.db,
        &keys,
        Holder::ServiceAccount(worker_id),
        READ,
        None,
    )
    .await;
    World {
        app,
        user,
        user_id,
        sa,
        sa_id,
        worker,
        station,
    }
}

#[tokio::test]
async fn a_token_of_each_actor_kind_authenticates_on_me() {
    let w = world().await;
    let r = w.app.get_as("/rest/v1/me", &w.user.secret).await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    let me = r.json();
    assert_eq!(me["kind"], "user");
    assert_eq!(me["id"], w.user_id.to_string());
    assert_eq!(me["role"], "member");
    assert_eq!(me["has_password"], false);
    assert_eq!(me["external_identities"], serde_json::json!([]));
    assert!(me["created_at"].as_str().unwrap().ends_with('Z'));

    let me = w.app.get_as("/rest/v1/me", &w.sa.secret).await.json();
    assert_eq!(me["kind"], "service_account");
    assert_eq!(me["id"], w.sa_id.to_string());
    assert_eq!(me["role"], "admin");
    assert_eq!(me["station_id"], Value::Null);

    let me = w.app.get_as("/rest/v1/me", &w.worker.secret).await.json();
    assert_eq!(me["kind"], "service_account");
    assert_eq!(me["station_id"], w.station.to_string());
    assert_eq!(me["role"], Value::Null);
}

#[tokio::test]
async fn missing_malformed_and_unknown_credentials_are_401_problems() {
    let w = world().await;
    assert_401(&w.app.get("/rest/v1/me").await);
    for auth in [
        "Bearer nope",
        "Bearer",
        "Basic Zm9vOmJhcg==",
        "Bearer mtr_aaaaaaaaaaaa_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
    ] {
        let r = w
            .app
            .request(
                axum::http::Method::GET,
                "/rest/v1/me",
                &[("authorization", auth)],
                None,
            )
            .await;
        assert_401(&r);
    }
    // right prefix, wrong secret
    let bad = format!("{}{}", &w.user.secret[..17], "A".repeat(43));
    assert_401(&w.app.get_as("/rest/v1/me", &bad).await);
    // a token of this format that was never issued
    let other = matara::crypto::generate_token();
    assert_401(&w.app.get_as("/rest/v1/me", &other.secret).await);
}

#[tokio::test]
async fn revoked_and_expired_tokens_are_401() {
    let w = world().await;
    let keys = w.app.state.keys.clone();
    assert_eq!(
        w.app.get_as("/rest/v1/me", &w.user.secret).await.status,
        200
    );
    sqlx::query("UPDATE api_tokens SET revoked_at = now(), revoked_by_kind = 'user', revoked_by_id = $2 WHERE id = $1")
        .bind(w.user.id)
        .bind(w.user_id)
        .execute(&w.app.db.pool)
        .await
        .unwrap();
    assert_401(&w.app.get_as("/rest/v1/me", &w.user.secret).await);

    let past = OffsetDateTime::now_utc() - time::Duration::seconds(5);
    let expired = mint_token(&w.app.db, &keys, Holder::User(w.user_id), READ, Some(past)).await;
    assert_401(&w.app.get_as("/rest/v1/me", &expired.secret).await);
    let future = OffsetDateTime::now_utc() + time::Duration::hours(1);
    let live = mint_token(
        &w.app.db,
        &keys,
        Holder::User(w.user_id),
        READ,
        Some(future),
    )
    .await;
    assert_eq!(w.app.get_as("/rest/v1/me", &live.secret).await.status, 200);
}

#[tokio::test]
async fn deactivated_holders_are_401() {
    let w = world().await;
    for (sql, id, secret) in [
        (
            "UPDATE users SET status = 'deactivated' WHERE id = $1",
            w.user_id,
            &w.user.secret,
        ),
        (
            "UPDATE service_accounts SET status = 'deactivated' WHERE id = $1",
            w.sa_id,
            &w.sa.secret,
        ),
    ] {
        assert_eq!(w.app.get_as("/rest/v1/me", secret).await.status, 200);
        sqlx::query(sql)
            .bind(id)
            .execute(&w.app.db.pool)
            .await
            .unwrap();
        assert_401(&w.app.get_as("/rest/v1/me", secret).await);
    }
    // a Station Worker too
    let wid: uuid::Uuid =
        sqlx::query_scalar("SELECT id FROM service_accounts WHERE station_id IS NOT NULL")
            .fetch_one(&w.app.db.pool)
            .await
            .unwrap();
    sqlx::query("UPDATE service_accounts SET status = 'deactivated' WHERE id = $1")
        .bind(wid)
        .execute(&w.app.db.pool)
        .await
        .unwrap();
    assert_401(&w.app.get_as("/rest/v1/me", &w.worker.secret).await);
}

#[tokio::test]
async fn cookies_are_never_a_credential_on_rest() {
    let w = world().await;
    let cookie = "__Host-matara_access=abc.def; __Host-matara_refresh=xyz";
    let r = w
        .app
        .request(
            axum::http::Method::GET,
            "/rest/v1/me",
            &[("cookie", cookie)],
            None,
        )
        .await;
    assert_401(&r);
    // beside a bad token
    let r = w
        .app
        .request(
            axum::http::Method::GET,
            "/rest/v1/me",
            &[("cookie", cookie), ("authorization", "Bearer mtr_bad")],
            None,
        )
        .await;
    assert_401(&r);
    // beside a good token the cookie changes nothing
    let auth = format!("Bearer {}", w.user.secret);
    let r = w
        .app
        .request(
            axum::http::Method::GET,
            "/rest/v1/me",
            &[("cookie", cookie), ("authorization", &auth)],
            None,
        )
        .await;
    assert_eq!(r.status, 200);
    // unknown routes stay 404 (S0), the public document needs no token
    assert_eq!(w.app.get("/rest/v1/nope").await.status, 404);
    assert_eq!(w.app.get("/rest/v1/openapi.json").await.status, 200);
}

#[tokio::test]
async fn me_is_in_the_openapi_document() {
    let w = world().await;
    let doc = w.app.get("/rest/v1/openapi.json").await.json();
    assert_eq!(doc["paths"]["/me"]["get"]["operationId"], "getMe");
}

#[tokio::test]
async fn last_used_at_moves_at_most_once_a_minute() {
    let w = world().await;
    let read = || async {
        sqlx::query_scalar::<_, Option<OffsetDateTime>>(
            "SELECT last_used_at FROM api_tokens WHERE id = $1",
        )
        .bind(w.user.id)
        .fetch_one(&w.app.db.pool)
        .await
        .unwrap()
    };
    assert_eq!(read().await, None);
    w.app.get_as("/rest/v1/me", &w.user.secret).await;
    let first = read().await.expect("set by the first use");
    w.app.get_as("/rest/v1/me", &w.user.secret).await;
    assert_eq!(
        read().await,
        Some(first),
        "a second use within a minute does not write"
    );
    sqlx::query("UPDATE api_tokens SET last_used_at = now() - interval '2 minutes' WHERE id = $1")
        .bind(w.user.id)
        .execute(&w.app.db.pool)
        .await
        .unwrap();
    w.app.get_as("/rest/v1/me", &w.user.secret).await;
    let later = read().await.unwrap();
    assert!(
        later > first - time::Duration::seconds(1)
            && later > OffsetDateTime::now_utc() - time::Duration::seconds(30)
    );
}

#[tokio::test]
async fn token_secrets_are_stored_only_as_hashes() {
    let w = world().await;
    let row = sqlx::query("SELECT prefix, secret_hash, name, scopes FROM api_tokens WHERE id = $1")
        .bind(w.user.id)
        .fetch_one(&w.app.db.pool)
        .await
        .unwrap();
    let hash: Vec<u8> = row.get("secret_hash");
    assert_eq!(hash.len(), 32);
    assert_eq!(hash, w.app.state.keys.hash_token(&w.user.secret));
    assert_eq!(row.get::<String, _>("prefix"), &w.user.secret[..16]);
    // nothing in the table holds the secret part
    let dump: String = sqlx::query_scalar("SELECT string_agg(t::text, ' ') FROM api_tokens t")
        .fetch_one(&w.app.db.pool)
        .await
        .unwrap();
    assert!(!dump.contains(&w.user.secret[17..]));
}

// ---------------------------------------------------------------- app::tokens

fn principal(actor: Actor, scopes: &[Scope]) -> Principal {
    Principal {
        actor,
        credential: Credential::Token {
            id: new_id(),
            scopes: scopes.to_vec(),
        },
    }
}

fn input(scopes: &[Scope]) -> NewToken {
    NewToken {
        name: "t".to_owned(),
        scopes: scopes.to_vec(),
        expires_at: None,
    }
}

#[tokio::test]
async fn created_tokens_authenticate_and_respect_scope_ceilings() {
    let w = world().await;
    let keys = w.app.state.keys.clone();
    let now = OffsetDateTime::now_utc();
    let mut conn = w.app.db.pool.acquire().await.unwrap();
    let member = principal(
        Actor::User {
            id: w.user_id,
            role: Role::Member,
        },
        &Scope::ALL,
    );

    // a member's personal token may carry what a member may do, and not more
    let made = app_tokens::create_own(
        &mut conn,
        &keys,
        &member,
        &input(&[Scope::Work, Scope::Read]),
        now,
    )
    .await
    .unwrap();
    assert_eq!(made.row.scopes, ["read", "work"], "stored sorted");
    assert_eq!(made.row.prefix, made.secret[..16]);
    let me = w.app.get_as("/rest/v1/me", &made.secret).await;
    assert_eq!(me.status, 200);
    let err = app_tokens::create_own(
        &mut conn,
        &keys,
        &member,
        &input(&[Scope::Admin, Scope::FloorsWrite, Scope::Read]),
        now,
    )
    .await
    .unwrap_err();
    assert_eq!(err.status, 422);
    assert_eq!(err.errors[0].code.as_str(), "scope_exceeds_holder");
    assert_eq!(err.errors[0].pointer, "/scopes/0");

    // through a token: also within that token's scopes
    let narrow = principal(
        Actor::User {
            id: w.user_id,
            role: Role::Admin,
        },
        &[Scope::Admin, Scope::Read],
    );
    let err = app_tokens::create_own(&mut conn, &keys, &narrow, &input(&[Scope::Work]), now)
        .await
        .unwrap_err();
    assert_eq!(err.errors[0].code.as_str(), "scope_exceeds_holder");
    app_tokens::create_own(&mut conn, &keys, &narrow, &input(&[Scope::Read]), now)
        .await
        .unwrap();

    // without the admin scope a token cannot mint personal tokens at all; a Session can
    let no_admin = principal(
        Actor::User {
            id: w.user_id,
            role: Role::Admin,
        },
        &[Scope::Read, Scope::Work],
    );
    assert_eq!(
        app_tokens::create_own(&mut conn, &keys, &no_admin, &input(&[Scope::Read]), now)
            .await
            .unwrap_err()
            .status,
        403
    );
    let session = Principal {
        actor: Actor::User {
            id: w.user_id,
            role: Role::Member,
        },
        credential: Credential::Session { id: new_id() },
    };
    app_tokens::create_own(
        &mut conn,
        &keys,
        &session,
        &input(&[Scope::Read, Scope::Work, Scope::OutcomesWrite]),
        now,
    )
    .await
    .unwrap();
    // a Service Account has no personal tokens
    let sa = principal(
        Actor::ServiceAccount {
            id: w.sa_id,
            role: Role::Admin,
        },
        &Scope::ALL,
    );
    assert_eq!(
        app_tokens::create_own(&mut conn, &keys, &sa, &input(&[Scope::Read]), now)
            .await
            .unwrap_err()
            .status,
        403
    );

    // validation
    let past = NewToken {
        expires_at: Some(now - time::Duration::seconds(1)),
        ..input(&[Scope::Read])
    };
    assert_eq!(
        app_tokens::create_own(&mut conn, &keys, &session, &past, now)
            .await
            .unwrap_err()
            .errors[0]
            .pointer,
        "/expires_at"
    );
    assert_eq!(
        app_tokens::create_own(&mut conn, &keys, &session, &input(&[]), now)
            .await
            .unwrap_err()
            .errors[0]
            .pointer,
        "/scopes"
    );
    let unnamed = NewToken {
        name: String::new(),
        ..input(&[Scope::Read])
    };
    assert_eq!(
        app_tokens::create_own(&mut conn, &keys, &session, &unnamed, now)
            .await
            .unwrap_err()
            .errors[0]
            .pointer,
        "/name"
    );
}

#[tokio::test]
async fn service_account_tokens_are_bounded_by_the_account_and_the_creator() {
    let w = world().await;
    let keys = w.app.state.keys.clone();
    let now = OffsetDateTime::now_utc();
    let mut conn = w.app.db.pool.acquire().await.unwrap();
    let admin = principal(
        Actor::User {
            id: w.user_id,
            role: Role::Admin,
        },
        &Scope::ALL,
    );
    let worker_id: uuid::Uuid =
        sqlx::query_scalar("SELECT id FROM service_accounts WHERE station_id IS NOT NULL")
            .fetch_one(&w.app.db.pool)
            .await
            .unwrap();

    // a Station Worker: read and work only
    let ok = app_tokens::create_for_service_account(
        &mut conn,
        &keys,
        &admin,
        worker_id,
        &input(&[Scope::Read, Scope::Work]),
        now,
    )
    .await
    .unwrap();
    assert_eq!(ok.row.holder(), Some(Holder::ServiceAccount(worker_id)));
    assert_eq!(ok.row.created_by().map(|a| a.id()), Some(w.user_id));
    assert_eq!(
        w.app.get_as("/rest/v1/me", &ok.secret).await.json()["station_id"],
        w.station.to_string()
    );
    let err = app_tokens::create_for_service_account(
        &mut conn,
        &keys,
        &admin,
        worker_id,
        &input(&[Scope::OutcomesWrite]),
        now,
    )
    .await
    .unwrap_err();
    assert_eq!(err.errors[0].code.as_str(), "scope_exceeds_holder");
    // an admin-role Service Account may hold `admin`
    app_tokens::create_for_service_account(
        &mut conn,
        &keys,
        &admin,
        w.sa_id,
        &input(&[Scope::Admin]),
        now,
    )
    .await
    .unwrap();
    // not for a creator below admin, nor without the admin scope
    let member = principal(
        Actor::User {
            id: w.user_id,
            role: Role::Member,
        },
        &Scope::ALL,
    );
    assert_eq!(
        app_tokens::create_for_service_account(
            &mut conn,
            &keys,
            &member,
            w.sa_id,
            &input(&[Scope::Read]),
            now
        )
        .await
        .unwrap_err()
        .status,
        403
    );
    let no_admin = principal(
        Actor::User {
            id: w.user_id,
            role: Role::Admin,
        },
        &[Scope::Read],
    );
    assert_eq!(
        app_tokens::create_for_service_account(
            &mut conn,
            &keys,
            &no_admin,
            w.sa_id,
            &input(&[Scope::Read]),
            now
        )
        .await
        .unwrap_err()
        .status,
        403
    );
    // unknown account
    assert_eq!(
        app_tokens::create_for_service_account(
            &mut conn,
            &keys,
            &admin,
            new_id(),
            &input(&[Scope::Read]),
            now
        )
        .await
        .unwrap_err()
        .status,
        404
    );
}

#[tokio::test]
async fn revoking_records_who_as_kind_and_id_and_notifies() {
    let w = world().await;
    let keys = w.app.state.keys.clone();
    let now = OffsetDateTime::now_utc();
    let mut listener = PgListener::connect_with(&w.app.db.pool).await.unwrap();
    listener.listen(tokens::REVOKED_CHANNEL).await.unwrap();
    let mut conn = w.app.db.pool.acquire().await.unwrap();

    // an admin Service Account revokes a User's token
    let admin_sa = principal(
        Actor::ServiceAccount {
            id: w.sa_id,
            role: Role::Admin,
        },
        &Scope::ALL,
    );
    app_tokens::revoke(&mut conn, &admin_sa, w.user.id, now)
        .await
        .unwrap();
    let row = tokens::get(&mut conn, w.user.id).await.unwrap().unwrap();
    assert!(row.revoked_at.is_some());
    assert_eq!(row.revoked_by_kind.as_deref(), Some("service_account"));
    assert_eq!(row.revoked_by_id, Some(w.sa_id));
    assert_eq!(
        row.revoked_by().map(|a| (a.kind(), a.id())),
        Some(("service_account", w.sa_id))
    );
    assert_401(&w.app.get_as("/rest/v1/me", &w.user.secret).await);
    let n = tokio::time::timeout(Duration::from_secs(5), listener.recv())
        .await
        .expect("notified")
        .unwrap();
    assert_eq!(n.channel(), "matara_auth_revoked");
    assert_eq!(n.payload(), format!("token:{}", w.user.id));

    // revoking again changes nothing and sends nothing
    app_tokens::revoke(
        &mut conn,
        &admin_sa,
        w.user.id,
        now + time::Duration::seconds(5),
    )
    .await
    .unwrap();
    let again = tokens::get(&mut conn, w.user.id).await.unwrap().unwrap();
    assert_eq!(again.revoked_at, row.revoked_at);
    assert!(
        tokio::time::timeout(Duration::from_millis(300), listener.recv())
            .await
            .is_err()
    );

    // a User revokes their own token, recorded as a user
    let mine = mint_token(&w.app.db, &keys, Holder::User(w.user_id), READ, None).await;
    let me = principal(
        Actor::User {
            id: w.user_id,
            role: Role::Viewer,
        },
        READ,
    );
    app_tokens::revoke_own(&mut conn, &me, mine.id, now)
        .await
        .unwrap();
    let row = tokens::get(&mut conn, mine.id).await.unwrap().unwrap();
    assert_eq!(
        (row.revoked_by_kind.as_deref(), row.revoked_by_id),
        (Some("user"), Some(w.user_id))
    );

    // another holder's token: not theirs (404) for a non-admin, forbidden without the admin scope
    assert_eq!(
        app_tokens::revoke_own(&mut conn, &me, w.sa.id, now)
            .await
            .unwrap_err()
            .status,
        404
    );
    assert_eq!(
        app_tokens::revoke(&mut conn, &me, w.sa.id, now)
            .await
            .unwrap_err()
            .status,
        404
    );
    let admin_no_scope = principal(
        Actor::User {
            id: w.user_id,
            role: Role::Admin,
        },
        READ,
    );
    assert_eq!(
        app_tokens::revoke(&mut conn, &admin_no_scope, w.sa.id, now)
            .await
            .unwrap_err()
            .status,
        403
    );
    assert_eq!(
        app_tokens::revoke(&mut conn, &admin_sa, new_id(), now)
            .await
            .unwrap_err()
            .status,
        404
    );
}

#[tokio::test]
async fn token_lists_are_newest_first_and_paged() {
    let w = world().await;
    let keys = w.app.state.keys.clone();
    let mut ids = vec![w.user.id];
    for _ in 0..4 {
        ids.push(
            mint_token(&w.app.db, &keys, Holder::User(w.user_id), READ, None)
                .await
                .id,
        );
    }
    let mut conn = w.app.db.pool.acquire().await.unwrap();
    let page = |limit: u32, after: Option<String>| matara::http::extract::Page { limit, after };
    let p1 = tokens::list(&mut conn, Holder::User(w.user_id), &page(2, None))
        .await
        .unwrap();
    assert_eq!(p1.data.len(), 2);
    let p2 = tokens::list(
        &mut conn,
        Holder::User(w.user_id),
        &page(2, p1.next_cursor.clone()),
    )
    .await
    .unwrap();
    let p3 = tokens::list(
        &mut conn,
        Holder::User(w.user_id),
        &page(2, p2.next_cursor.clone()),
    )
    .await
    .unwrap();
    assert!(p3.next_cursor.is_none());
    let got: Vec<_> = [p1, p2, p3]
        .into_iter()
        .flat_map(|p| p.data)
        .map(|r| r.id)
        .collect();
    ids.sort();
    ids.reverse();
    assert_eq!(got, ids, "created_at desc, id desc (ids are time-ordered)");
    // another holder's list is separate, and a cursor from one filter is refused for another
    let other = tokens::list(&mut conn, Holder::ServiceAccount(w.sa_id), &page(10, None))
        .await
        .unwrap();
    assert_eq!(other.data.len(), 1);
    let cursor = tokens::list(&mut conn, Holder::User(w.user_id), &page(1, None))
        .await
        .unwrap()
        .next_cursor;
    assert_eq!(
        tokens::list(&mut conn, Holder::ServiceAccount(w.sa_id), &page(1, cursor))
            .await
            .unwrap_err()
            .status,
        400
    );
}

// ---------------------------------------------------------------- bootstrap Owner (§7.6.2)

fn config_with(url: &str, email: Option<(&str, &str)>) -> Config {
    let url = url.to_owned();
    let email = email.map(|(e, p)| (e.to_owned(), p.to_owned()));
    Config::from_lookup(move |n| match n {
        "MATARA_BASE_URL" => Some("http://localhost:8080".to_owned()),
        "DATABASE_URL" => Some(url.clone()),
        "MATARA_SECRET_KEY" => Some("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8".to_owned()),
        "MATARA_BOOTSTRAP_ADMIN_EMAIL" => email.as_ref().map(|e| e.0.clone()),
        "MATARA_BOOTSTRAP_ADMIN_PASSWORD" => email.as_ref().map(|e| e.1.clone()),
        _ => None,
    })
    .unwrap()
}

#[tokio::test]
async fn bootstrap_creates_exactly_one_owner_and_is_then_ignored() {
    let db = support::pg::TestDb::new().await;
    let none = config_with(&db.url(), None);
    assert_eq!(
        bootstrap::ensure_owner(&db.pool, &none).await.unwrap(),
        Bootstrap::NotConfigured
    );

    let cfg = config_with(
        &db.url(),
        Some(("Root@Example.test", "correct horse battery")),
    );
    assert_eq!(
        bootstrap::ensure_owner(&db.pool, &cfg).await.unwrap(),
        Bootstrap::Created
    );
    let owners: Vec<(uuid::Uuid, String, Option<String>)> =
        sqlx::query_as("SELECT id, role, email FROM users WHERE role = 'owner'")
            .fetch_all(&db.pool)
            .await
            .unwrap();
    assert_eq!(owners.len(), 1);
    assert_eq!(owners[0].2.as_deref(), Some("Root@Example.test"));
    let (login, hash): (String, String) = sqlx::query_as(
        "SELECT login_email, password_hash FROM password_credentials WHERE user_id = $1",
    )
    .bind(owners[0].0)
    .fetch_one(&db.pool)
    .await
    .unwrap();
    assert_eq!(
        login, "root@example.test",
        "login_email is the lower-cased form"
    );
    // sign-in looks the credential up by lower(typed email): any casing finds the Owner
    for typed in [
        "ROOT@EXAMPLE.TEST",
        "Root@Example.test",
        "root@example.test",
    ] {
        let found: Option<uuid::Uuid> = sqlx::query_scalar(
            "SELECT user_id FROM password_credentials WHERE login_email = lower($1)",
        )
        .bind(typed)
        .fetch_optional(&db.pool)
        .await
        .unwrap();
        assert_eq!(found, Some(owners[0].0), "{typed}");
    }
    assert!(hash.starts_with("$argon2id$"));
    assert!(matara::crypto::verify_password(
        Some(&hash),
        "correct horse battery"
    ));
    assert!(!hash.contains("correct horse"));

    // again, and with other values: ignored, never a second Owner
    assert_eq!(
        bootstrap::ensure_owner(&db.pool, &cfg).await.unwrap(),
        Bootstrap::OwnerExists
    );
    let other = config_with(
        &db.url(),
        Some(("two@example.test", "another long password")),
    );
    assert_eq!(
        bootstrap::ensure_owner(&db.pool, &other).await.unwrap(),
        Bootstrap::OwnerExists
    );
    let n: i64 = sqlx::query_scalar("SELECT count(*) FROM users")
        .fetch_one(&db.pool)
        .await
        .unwrap();
    assert_eq!(n, 1);
}

#[tokio::test]
async fn concurrent_bootstraps_make_one_owner() {
    let db = support::pg::TestDb::new().await;
    let cfg = config_with(
        &db.url(),
        Some(("root@example.test", "correct horse battery")),
    );
    let (a, b, c) = tokio::join!(
        bootstrap::ensure_owner(&db.pool, &cfg),
        bootstrap::ensure_owner(&db.pool, &cfg),
        bootstrap::ensure_owner(&db.pool, &cfg)
    );
    let results = [a.unwrap(), b.unwrap(), c.unwrap()];
    assert_eq!(
        results.iter().filter(|r| **r == Bootstrap::Created).count(),
        1,
        "{results:?}"
    );
    let n: i64 = sqlx::query_scalar("SELECT count(*) FROM users WHERE role = 'owner'")
        .fetch_one(&db.pool)
        .await
        .unwrap();
    assert_eq!(n, 1);
}

#[tokio::test]
async fn a_bootstrapped_owner_can_hold_a_token_that_authenticates() {
    let app = TestApp::new().await;
    let cfg = config_with(
        &app.db.url(),
        Some(("root@example.test", "correct horse battery")),
    );
    bootstrap::ensure_owner(&app.db.pool, &cfg).await.unwrap();
    let owner: uuid::Uuid = sqlx::query_scalar("SELECT id FROM users WHERE role = 'owner'")
        .fetch_one(&app.db.pool)
        .await
        .unwrap();
    let t = mint_token(
        &app.db,
        &app.state.keys.clone(),
        Holder::User(owner),
        READ,
        None,
    )
    .await;
    let me = app.get_as("/rest/v1/me", &t.secret).await.json();
    assert_eq!(
        (me["role"].as_str(), me["has_password"].as_bool()),
        (Some("owner"), Some(true))
    );
}

// ---------------------------------------------------------------- schema

#[tokio::test]
async fn revoked_by_is_a_kind_and_id_pair() {
    let w = world().await;
    let cols: Vec<String> = sqlx::query_scalar("SELECT column_name FROM information_schema.columns WHERE table_name = 'api_tokens' AND column_name LIKE 'revoked_by%' ORDER BY 1")
        .fetch_all(&w.app.db.pool).await.unwrap();
    assert_eq!(cols, ["revoked_by_id", "revoked_by_kind"]);
    let bad = sqlx::query("UPDATE api_tokens SET revoked_by_kind = 'user' WHERE id = $1")
        .bind(w.user.id)
        .execute(&w.app.db.pool)
        .await;
    assert!(bad.is_err(), "kind without id is refused");
    let bad = sqlx::query(
        "UPDATE api_tokens SET revoked_by_kind = 'system', revoked_by_id = $2 WHERE id = $1",
    )
    .bind(w.user.id)
    .bind(w.user_id)
    .execute(&w.app.db.pool)
    .await;
    assert!(bad.is_err(), "only users and service accounts");
}
