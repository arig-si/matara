//! The router in-process (`tower::ServiceExt::oneshot`) over a test database.

use super::pg::TestDb;
use axum::{
    Router,
    body::Body,
    http::{HeaderMap, Method, Request, StatusCode},
};
use http_body_util::BodyExt;
use matara::{config::Config, http};
use serde_json::Value;
use tower::ServiceExt;
use utoipa_axum::router::OpenApiRouter;

pub struct TestApp {
    pub db: TestDb,
    pub state: http::AppState,
    pub router: Router,
}

pub struct Reply {
    pub status: StatusCode,
    pub headers: HeaderMap,
    pub body: Vec<u8>,
}

impl Reply {
    pub fn json(&self) -> Value {
        serde_json::from_slice(&self.body)
            .unwrap_or_else(|e| panic!("not JSON ({e}): {:?}", String::from_utf8_lossy(&self.body)))
    }
    pub fn header(&self, name: &str) -> &str {
        self.headers
            .get(name)
            .and_then(|v| v.to_str().ok())
            .unwrap_or("")
    }
}

impl TestApp {
    pub async fn new() -> TestApp {
        Self::with(OpenApiRouter::new(), |_| {}).await
    }

    /// Extra `/rest/v1` routes and a tweak of the configuration.
    pub async fn with(
        extra: OpenApiRouter<http::AppState>,
        tweak: impl FnOnce(&mut Config),
    ) -> TestApp {
        let db = TestDb::new().await;
        let mut config = Config::for_tests(&db.url());
        tweak(&mut config);
        let state = http::AppState::new(db.pool.clone(), config);
        let router = http::router_with(state.clone(), extra);
        TestApp { db, state, router }
    }

    pub async fn send(&self, req: Request<Body>) -> Reply {
        let resp = self
            .router
            .clone()
            .oneshot(req)
            .await
            .expect("router is infallible");
        let (parts, body) = resp.into_parts();
        let body = body.collect().await.expect("body").to_bytes().to_vec();
        Reply {
            status: parts.status,
            headers: parts.headers,
            body,
        }
    }

    pub async fn get(&self, path: &str) -> Reply {
        self.send(Request::get(path).body(Body::empty()).unwrap())
            .await
    }

    pub async fn request(
        &self,
        method: Method,
        path: &str,
        headers: &[(&str, &str)],
        body: Option<&str>,
    ) -> Reply {
        let mut b = Request::builder().method(method).uri(path);
        for (k, v) in headers {
            b = b.header(*k, *v);
        }
        self.send(
            b.body(body.map_or_else(Body::empty, |s| Body::from(s.to_owned())))
                .unwrap(),
        )
        .await
    }

    pub async fn post_json(&self, path: &str, body: &str) -> Reply {
        self.request(
            Method::POST,
            path,
            &[("content-type", "application/json")],
            Some(body),
        )
        .await
    }
}

impl TestApp {
    /// `GET path` with `Authorization: Bearer <secret>`.
    pub async fn get_as(&self, path: &str, secret: &str) -> Reply {
        let auth = format!("Bearer {secret}");
        self.request(Method::GET, path, &[("authorization", &auth)], None)
            .await
    }
}
