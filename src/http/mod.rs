//! The HTTP layer: the only place that knows axum (ADR-0002).
//!
//! Shared files: slices add one line each, alphabetical, to `rest_router` (routes) and the module list.

pub mod assets;
pub mod asyncapi;
pub mod auth;
pub mod extract;
pub mod health;
pub mod openapi;
pub mod pages;
pub mod problem;
pub mod rest;
pub mod streams;
pub mod ws;

use crate::{
    config::Config,
    crypto::Keys,
    oidc::{OidcCheck, OidcProvider},
};
use axum::{
    Extension, Router,
    extract::{DefaultBodyLimit, Request, State},
    http::{HeaderName, HeaderValue, header},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::get,
};
use health::ReadinessCheck;
use problem::ApiError;
use sqlx::PgPool;
use std::{
    future::Future,
    sync::Arc,
    time::{Duration, Instant},
};
use tower_http::catch_panic::CatchPanicLayer;
use tracing::Instrument;
use utoipa_axum::router::OpenApiRouter;

pub const REQUEST_ID_HEADER: &str = "x-request-id";

#[derive(Clone)]
pub struct AppState {
    pub pool: PgPool,
    pub config: Arc<Config>,
    pub keys: Arc<Keys>,
    pub readiness: Arc<Vec<Arc<dyn ReadinessCheck>>>,
    /// The OIDC adapter, when `MATARA_OIDC_ISSUER` is set.
    pub oidc: Option<Arc<OidcProvider>>,
    pub hub: Arc<streams::Hub>,
    pub storage: Option<Arc<crate::storage::Storage>>,
}

impl AppState {
    pub fn new(pool: PgPool, config: Config) -> Self {
        let oidc = config.oidc.clone().map(OidcProvider::new);
        let readiness = match &oidc {
            Some(p) => Arc::new(vec![
                Arc::new(OidcCheck(p.clone())) as Arc<dyn ReadinessCheck>
            ]),
            None => health::default_checks(),
        };
        let hub = streams::Hub::new(pool.clone());
        let storage = config.storage.clone().and_then(|c| {
            crate::storage::Storage::new(c)
                .map_err(|e| tracing::error!(error = %e, "storage is not usable"))
                .ok()
                .map(Arc::new)
        });
        AppState {
            storage,
            pool,
            keys: Arc::new(Keys::derive(config.secret_key.expose())),
            config: Arc::new(config),
            readiness,
            oidc,
            hub,
        }
    }
}

/// Everything under `/rest/v1`, with its OpenAPI entries. One line per slice, alphabetical.
pub fn rest_router() -> OpenApiRouter<AppState> {
    openapi::base_router()
        .merge(rest::accounts::router())
        .merge(rest::files::router())
        .merge(rest::floors::router())
        .merge(rest::history::router())
        .merge(rest::me::router())
        .merge(rest::outcomes::router())
        .merge(rest::questions::router())
        .merge(rest::repositories::router())
        .merge(rest::skills::router())
        .merge(rest::work::router())
}

/// The whole application.
pub fn router(state: AppState) -> Router {
    router_with(state, OpenApiRouter::new())
}

/// The whole application with extra `/rest/v1` routes (tests add a route that panics, and so on).
pub fn router_with(state: AppState, extra: OpenApiRouter<AppState>) -> Router {
    let cfg = state.config.clone();
    let (rest, doc) = openapi::split(rest_router().merge(extra), &cfg.base_url);
    let openapi_bytes = Arc::new(openapi::to_bytes(&doc));
    let asyncapi_bytes = Arc::new(
        serde_json::to_vec(&asyncapi::document(&cfg.base_url))
            .expect("the AsyncAPI document is plain JSON"),
    );

    let rest = rest
        .layer(Extension(openapi_bytes))
        .layer(middleware::from_fn(rest_accept));
    let app: Router<AppState> = Router::new()
        .route("/websocket/v1", get(ws::upgrade))
        .route("/healthz", get(health::healthz))
        .route("/readyz", get(health::readyz))
        .route(
            "/websocket/v1/asyncapi.json",
            get(asyncapi::asyncapi_json).layer(Extension(asyncapi_bytes)),
        )
        .merge(pages::router(&state))
        .nest("/rest/v1", rest)
        .fallback(problem::not_found);

    app.layer(DefaultBodyLimit::max(cfg.max_body_bytes))
        .layer(CatchPanicLayer::custom(problem::panic_response))
        .layer(middleware::from_fn_with_state(cfg.request_timeout, timeout))
        .layer(middleware::from_fn_with_state(
            state.clone(),
            pages::negotiate,
        ))
        .layer(middleware::from_fn(problem::finish_problems))
        .layer(middleware::from_fn(request_id))
        .with_state(state)
}

/// `406 not_acceptable` when `Accept` excludes JSON (and problem+json) on the REST API.
async fn rest_accept(req: Request, next: Next) -> Response {
    let accept = req
        .headers()
        .get(header::ACCEPT)
        .and_then(|v| v.to_str().ok());
    let raw = req.method() == axum::http::Method::GET && req.uri().path().ends_with("/content");
    if !raw && !extract::accepts_json(accept, &["text/event-stream"]) {
        return ApiError::new(
            crate::domain::error::Code::NotAcceptable,
            "The REST API answers application/json (errors as application/problem+json).",
        )
        .into_response();
    }
    next.run(req).await
}

/// Covers the time until the response head is ready, not the streaming of a body: SSE and WebSocket responses
/// (S7, S8) return their head at once and are not cut off. A timed-out handler is dropped, which rolls its
/// transaction back (idempotency key included), so the client may retry with the same key.
async fn timeout(State(limit): State<Duration>, req: Request, next: Next) -> Response {
    match tokio::time::timeout(limit, next.run(req)).await {
        Ok(r) => r,
        Err(_) => ApiError::unavailable("The request took too long.").into_response(),
    }
}

/// `X-Request-Id`: echo a valid client value (1 to 64 visible ASCII characters), else generate one; log the request.
async fn request_id(mut req: Request, next: Next) -> Response {
    let name = HeaderName::from_static(REQUEST_ID_HEADER);
    let id = req
        .headers()
        .get(&name)
        .and_then(|v| v.to_str().ok())
        .filter(|s| (1..=64).contains(&s.len()) && s.bytes().all(|b| (0x21..=0x7e).contains(&b)))
        .map_or_else(|| crate::domain::ids::new_id().to_string(), str::to_owned);
    let value = HeaderValue::from_str(&id).unwrap_or_else(|_| HeaderValue::from_static("invalid"));
    req.headers_mut().insert(name.clone(), value.clone());
    let span = tracing::info_span!("request", request_id = %id, method = %req.method(), path = %req.uri().path());
    let started = Instant::now();
    let mut resp = next.run(req).instrument(span.clone()).await;
    resp.headers_mut().insert(name, value);
    span.in_scope(|| {
        tracing::info!(
            status = resp.status().as_u16(),
            elapsed_ms = u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX),
            "request served"
        );
    });
    resp
}

/// Serve until `shutdown` resolves, then drain in-flight requests for at most `drain`.
pub async fn serve(
    listener: tokio::net::TcpListener,
    app: Router,
    shutdown: impl Future<Output = ()> + Send + 'static,
    drain: Duration,
) -> std::io::Result<()> {
    let signalled = Arc::new(tokio::sync::Notify::new());
    let on_signal = signalled.clone();
    let graceful = axum::serve(listener, app).with_graceful_shutdown(async move {
        shutdown.await;
        on_signal.notify_one();
    });
    tokio::select! {
        r = graceful => r,
        () = async { signalled.notified().await; tokio::time::sleep(drain).await } => {
            tracing::warn!("drain period over, closing remaining connections");
            Ok(())
        }
    }
}

/// The response of an idempotent action: the stored status and body, `Idempotent-Replayed: true` on a replay.
pub struct IdempotentReply(pub crate::app::idempotent::Outcome);

impl IntoResponse for IdempotentReply {
    fn into_response(self) -> Response {
        let crate::app::idempotent::Outcome { response, replayed } = self.0;
        let status =
            axum::http::StatusCode::from_u16(response.status).unwrap_or(axum::http::StatusCode::OK);
        let mut resp = match response.body {
            Some(body) => (status, extract::Json(body)).into_response(),
            None => status.into_response(),
        };
        if replayed {
            resp.headers_mut().insert(
                HeaderName::from_static("idempotent-replayed"),
                HeaderValue::from_static("true"),
            );
        }
        resp
    }
}
