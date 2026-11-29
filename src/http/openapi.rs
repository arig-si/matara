//! OpenAPI 3.1 assembly (utoipa + utoipa-axum). Routes and their documentation are registered together through
//! `OpenApiRouter`, so a route cannot exist without an OpenAPI entry (ADR-0001).
//!
//! Paths in the document are relative to the server URL `<MATARA_BASE_URL>/rest/v1`.

use super::{AppState, problem};
use axum::{Extension, http::header, response::IntoResponse};
use serde_json::{Value, json};
use std::sync::Arc;
use utoipa::{
    Modify, OpenApi,
    openapi::{
        self,
        security::{HttpAuthScheme, HttpBuilder, SecurityScheme},
    },
};
use utoipa_axum::{router::OpenApiRouter, routes};

#[derive(OpenApi)]
#[openapi(
    info(
        title = "Matara REST API",
        description = "Work Orders, Floors, Stations and their History. Every error is a `Problem`. Every collection is \
                       paginated by cursor and has a documented total order. Every writing request carries an \
                       `Idempotency-Key`.",
        version = env!("CARGO_PKG_VERSION"),
    ),
    tags((name = "meta", description = "The API itself")),
)]
struct ApiDoc;

/// Post-processing of the assembled document: server, bearer scheme, `Problem` schema, and a `default` Problem
/// response on every operation that does not have one.
struct Finish;

impl Modify for Finish {
    fn modify(&self, doc: &mut openapi::OpenApi) {
        let comps = doc.components.get_or_insert_with(Default::default);
        comps.security_schemes.insert(
            "bearer".to_owned(),
            openapi::RefOr::T(SecurityScheme::Http(
                HttpBuilder::new()
                    .scheme(HttpAuthScheme::Bearer)
                    .description(Some("An API Token: `Authorization: Bearer <token>`."))
                    .build(),
            )),
        );
        if let Ok(s) = serde_json::from_value(problem::problem_schema()) {
            comps.schemas.insert("Problem".to_owned(), s);
        }
        let default: openapi::RefOr<openapi::Response> = serde_json::from_value(json!({
            "description": "Any error: a Problem (RFC 9457) with a stable `code`.",
            "content": {"application/problem+json": {"schema": {"$ref": "#/components/schemas/Problem"}}}
        }))
        .expect("static response is valid");
        for item in doc.paths.paths.values_mut() {
            for op in operations(item) {
                op.responses
                    .responses
                    .entry("default".to_owned())
                    .or_insert_with(|| default.clone());
            }
        }
        doc.security = Some(vec![openapi::security::SecurityRequirement::new::<
            _,
            _,
            String,
        >("bearer", [])]);
    }
}

fn operations(item: &mut openapi::path::PathItem) -> Vec<&mut openapi::path::Operation> {
    [
        item.get.as_mut(),
        item.put.as_mut(),
        item.post.as_mut(),
        item.delete.as_mut(),
        item.options.as_mut(),
        item.head.as_mut(),
        item.patch.as_mut(),
        item.trace.as_mut(),
    ]
    .into_iter()
    .flatten()
    .collect()
}

/// `GET /rest/v1/openapi.json`: the document, as built at boot.
#[utoipa::path(
    get,
    path = "/openapi.json",
    tag = "meta",
    operation_id = "getOpenApi",
    security(()),
    responses((status = 200, description = "This OpenAPI 3.1 document", content_type = "application/json", body = serde_json::Value))
)]
pub async fn openapi_json(Extension(doc): Extension<Arc<Vec<u8>>>) -> impl IntoResponse {
    (
        [(header::CONTENT_TYPE, "application/json")],
        doc.as_ref().clone(),
    )
}

/// The routes every deployment has, before any slice adds its own (one line per slice, alphabetical).
pub fn base_router() -> OpenApiRouter<AppState> {
    OpenApiRouter::with_openapi(ApiDoc::openapi()).routes(routes!(openapi_json))
}

/// Split the REST router into its axum routes and the finished document, with the server URL set.
pub fn split(
    router: OpenApiRouter<AppState>,
    base_url: &str,
) -> (axum::Router<AppState>, openapi::OpenApi) {
    let (routes, mut doc) = router.split_for_parts();
    // after the routes are merged in: a derive-time modifier would not see them
    Finish.modify(&mut doc);
    doc.servers = Some(vec![
        openapi::ServerBuilder::new()
            .url(format!("{base_url}/rest/v1"))
            .build(),
    ]);
    (routes, doc)
}

pub fn to_bytes(doc: &openapi::OpenApi) -> Vec<u8> {
    serde_json::to_vec(doc).expect("the OpenAPI document is plain JSON")
}

/// The document of the routes of this binary, for `matara openapi`.
pub fn document(base_url: &str) -> Value {
    let (_, doc) = split(super::rest_router(), base_url);
    serde_json::to_value(doc).unwrap_or(Value::Null)
}
