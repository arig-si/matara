//! The binary boots against an empty Postgres, applies migrations, serves, stops on SIGTERM, and boots again on the
//! same data (SPEC §8 boot order).

mod support;

use std::{
    io::{Read, Write},
    net::{SocketAddr, TcpListener, TcpStream},
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};
use support::pg::TestDb;

const KEY: &str = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";

fn free_addr() -> SocketAddr {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    l.local_addr().unwrap()
}

struct Server {
    child: Child,
    addr: SocketAddr,
}

impl Server {
    fn start(db: &TestDb, extra: &[(&str, &str)]) -> Server {
        let addr = free_addr();
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_matara"));
        cmd.env_clear()
            .env("DATABASE_URL", db.url())
            .env("MATARA_BASE_URL", format!("http://{addr}"))
            .env("MATARA_LISTEN", addr.to_string())
            .env("MATARA_SECRET_KEY", KEY)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        for (k, v) in extra {
            cmd.env(k, v);
        }
        Server {
            child: cmd.spawn().expect("spawn matara"),
            addr,
        }
    }

    fn get(&self, path: &str) -> Option<(u16, String)> {
        let mut s = TcpStream::connect_timeout(&self.addr, Duration::from_millis(300)).ok()?;
        s.set_read_timeout(Some(Duration::from_secs(5))).ok()?;
        write!(
            s,
            "GET {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
        )
        .ok()?;
        let mut raw = String::new();
        s.read_to_string(&mut raw).ok()?;
        let status = raw.split_whitespace().nth(1)?.parse().ok()?;
        let body = raw
            .split_once("\r\n\r\n")
            .map(|(_, b)| b.to_owned())
            .unwrap_or_default();
        Some((status, body))
    }

    fn wait_ready(&mut self) {
        let until = Instant::now() + Duration::from_secs(20);
        while Instant::now() < until {
            if let Some(status) = self.child.try_wait().unwrap() {
                panic!("matara exited early: {status} {}", self.output());
            }
            if self.get("/healthz").is_some_and(|(s, _)| s == 200) {
                return;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        panic!("matara did not start: {}", self.output());
    }

    fn output(&mut self) -> String {
        let mut out = String::new();
        if let Some(mut e) = self.child.stderr.take() {
            let _ = e.read_to_string(&mut out);
        }
        out
    }

    /// SIGTERM, then wait: the process must exit by itself and cleanly.
    fn stop(mut self) -> String {
        let pid = self.child.id().to_string();
        assert!(
            Command::new("kill")
                .args(["-TERM", &pid])
                .status()
                .unwrap()
                .success()
        );
        let until = Instant::now() + Duration::from_secs(15);
        loop {
            if let Some(status) = self.child.try_wait().unwrap() {
                assert!(status.success(), "exit status {status}");
                let mut out = String::new();
                if let Some(mut o) = self.child.stdout.take() {
                    let _ = o.read_to_string(&mut out);
                }
                return out;
            }
            assert!(Instant::now() < until, "did not stop on SIGTERM");
            std::thread::sleep(Duration::from_millis(50));
        }
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

#[tokio::test]
async fn boots_on_an_empty_database_applies_migrations_and_boots_again() {
    let db = TestDb::empty().await;
    let tables = || async {
        sqlx::query_scalar::<_, i64>("SELECT count(*) FROM pg_tables WHERE schemaname = 'public'")
            .fetch_one(&db.pool)
            .await
            .unwrap()
    };
    assert_eq!(tables().await, 0);

    let mut first = Server::start(&db, &[]);
    first.wait_ready();
    assert!(tables().await >= 20, "migrations applied at boot");
    assert_eq!(
        first.get("/healthz"),
        Some((200, "{\"status\":\"ok\"}".to_owned()))
    );
    let (status, body) = first.get("/readyz").unwrap();
    assert_eq!(status, 200, "{body}");
    assert!(body.contains(r#""migrations":"ok""#) && body.contains(r#""database":"ok""#));
    let (status, body) = first.get("/rest/v1/openapi.json").unwrap();
    assert_eq!(status, 200);
    assert!(body.contains(r#""openapi":"3.1.0""#));
    assert_eq!(first.get("/websocket/v1/asyncapi.json").unwrap().0, 200);
    let (status, body) = first.get("/rest/v1/does-not-exist").unwrap();
    assert_eq!(status, 404);
    assert!(
        body.contains(r#""code":"not_found""#)
            && body.contains(r#""instance":"/rest/v1/does-not-exist""#)
    );
    let log = first.stop();
    assert!(
        log.contains("\"listening\"") || log.contains("listening"),
        "JSON logs on stdout: {log}"
    );
    assert!(
        log.lines().all(|l| l.starts_with('{')),
        "every log line is JSON: {log}"
    );

    // the same data again
    sqlx::query("INSERT INTO outcomes (id, name, created_by_kind, created_by_id, created_at, updated_at) VALUES (gen_random_uuid(), 'survivor', 'user', gen_random_uuid(), now(), now())")
        .execute(&db.pool)
        .await
        .unwrap();
    let mut second = Server::start(&db, &[]);
    second.wait_ready();
    assert_eq!(second.get("/readyz").unwrap().0, 200);
    let n: i64 = sqlx::query_scalar("SELECT count(*) FROM outcomes")
        .fetch_one(&db.pool)
        .await
        .unwrap();
    assert_eq!(n, 1, "data survives a restart");
    let migrations: i64 = sqlx::query_scalar("SELECT count(*) FROM _sqlx_migrations")
        .fetch_one(&db.pool)
        .await
        .unwrap();
    assert_eq!(
        usize::try_from(migrations).unwrap(),
        matara::store::MIGRATOR.migrations.len(),
        "every embedded migration applied exactly once"
    );
    second.stop();
}

#[tokio::test]
async fn two_instances_booting_at_once_on_an_empty_database_both_come_up() {
    let db = TestDb::empty().await;
    let (mut a, mut b) = (Server::start(&db, &[]), Server::start(&db, &[]));
    a.wait_ready();
    b.wait_ready();
    assert_eq!(a.get("/readyz").unwrap().0, 200);
    assert_eq!(b.get("/readyz").unwrap().0, 200);
}

#[tokio::test]
async fn an_invalid_configuration_stops_boot_naming_the_variable_and_never_the_secret() {
    let db = TestDb::empty().await;
    let mut s = Server::start(
        &db,
        &[
            ("MATARA_DB_MAX_CONNECTIONS", "1"),
            ("MATARA_SECRET_KEY", "hunter2-not-base64!"),
        ],
    );
    let status = s.child.wait().unwrap();
    assert!(!status.success());
    let err = s.output();
    assert!(
        err.contains("MATARA_DB_MAX_CONNECTIONS") && err.contains("MATARA_SECRET_KEY"),
        "{err}"
    );
    assert!(!err.contains("hunter2"), "{err}");
}

#[tokio::test]
async fn a_database_that_cannot_be_reached_stops_boot() {
    let db = TestDb::empty().await;
    let url = db.url().replace("t_", "no_such_database_");
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_matara"));
    let out = cmd
        .env_clear()
        .env("DATABASE_URL", url)
        .env("MATARA_BASE_URL", "http://localhost:1")
        .env("MATARA_SECRET_KEY", KEY)
        .output()
        .unwrap();
    assert!(!out.status.success());
}

#[test]
fn the_cli_prints_both_documents() {
    for (cmd, key, value) in [
        ("openapi", "openapi", "3.1.0"),
        ("asyncapi", "asyncapi", "3.0.0"),
    ] {
        let out = Command::new(env!("CARGO_BIN_EXE_matara"))
            .arg(cmd)
            .env_clear()
            .env("MATARA_BASE_URL", "https://matara.example.com")
            .output()
            .unwrap();
        assert!(out.status.success());
        let doc: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
        assert_eq!(doc[key], value);
        assert!(String::from_utf8_lossy(&out.stdout).contains("matara.example.com"));
    }
    let out = Command::new(env!("CARGO_BIN_EXE_matara"))
        .arg("bogus")
        .output()
        .unwrap();
    assert_eq!(out.status.code(), Some(2));
}

#[test]
fn the_cli_refuses_a_missing_or_invalid_base_url() {
    for value in [None, Some("garbage"), Some("https://x/path")] {
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_matara"));
        cmd.arg("openapi").env_clear();
        if let Some(v) = value {
            cmd.env("MATARA_BASE_URL", v);
        }
        let out = cmd.output().unwrap();
        assert_eq!(out.status.code(), Some(2), "{value:?}");
        assert!(out.stdout.is_empty());
        assert!(String::from_utf8_lossy(&out.stderr).contains("MATARA_BASE_URL"));
    }
}
