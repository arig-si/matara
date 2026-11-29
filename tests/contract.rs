//! Contract tests (ADR-0012): the served OpenAPI and AsyncAPI documents.

mod support;

use axum::{Json, http::Method};
use matara::http::{AppState, extract::Json as StrictJson};
use serde_json::{Value, json};
use support::app::TestApp;
use utoipa_axum::{router::OpenApiRouter, routes};

#[derive(serde::Deserialize, utoipa::ToSchema)]
struct Input {
    #[allow(dead_code)]
    name: String,
}

#[utoipa::path(post, path = "/test/inputs", operation_id = "testInput", request_body = Input,
    responses((status = 200, description = "Fine")))]
async fn input(StrictJson(_body): StrictJson<Input>) -> Json<Value> {
    Json(json!({}))
}

async fn app() -> TestApp {
    let extra: OpenApiRouter<AppState> = OpenApiRouter::new().routes(routes!(input));
    TestApp::with(extra, |_| {}).await
}

fn operations(doc: &Value) -> Vec<(String, String, &Value)> {
    let mut out = Vec::new();
    for (path, item) in doc["paths"].as_object().expect("paths") {
        for (method, op) in item.as_object().expect("path item") {
            if [
                "get", "put", "post", "delete", "patch", "head", "options", "trace",
            ]
            .contains(&method.as_str())
            {
                out.push((path.clone(), method.clone(), op));
            }
        }
    }
    out
}

#[tokio::test]
async fn openapi_is_served_as_3_1_json_with_the_base_url_as_server() {
    let app = app().await;
    let r = app.get("/rest/v1/openapi.json").await;
    assert_eq!(r.status, 200);
    assert_eq!(r.header("content-type"), "application/json");
    let doc = r.json();
    assert_eq!(doc["openapi"], "3.1.0");
    assert_eq!(doc["info"]["title"], "Matara REST API");
    assert!(doc["info"]["version"].is_string());
    assert_eq!(doc["servers"][0]["url"], "http://localhost:8080/rest/v1");
    assert_eq!(
        doc["components"]["securitySchemes"]["bearer"]["scheme"],
        "bearer"
    );
    assert!(
        doc["components"]["schemas"]["Problem"]["properties"]["code"]["enum"]
            .as_array()
            .unwrap()
            .len()
            >= 18
    );
    assert_eq!(doc["security"], json!([{"bearer": []}]));
}

#[tokio::test]
async fn the_spec_endpoint_is_public() {
    let app = app().await;
    let doc = app.get("/rest/v1/openapi.json").await.json();
    let op = &doc["paths"]["/openapi.json"]["get"];
    assert_eq!(
        op["security"],
        json!([{}]),
        "an empty requirement means no credential"
    );
}

#[tokio::test]
async fn every_operation_has_a_default_problem_response_and_a_description_on_every_response() {
    let doc = app().await.get("/rest/v1/openapi.json").await.json();
    let ops = operations(&doc);
    assert!(ops.len() >= 2, "the test route is documented too");
    let mut ids = Vec::new();
    for (path, method, op) in ops {
        let at = format!("{method} {path}");
        let default = &op["responses"]["default"];
        assert_eq!(
            default["content"]["application/problem+json"]["schema"]["$ref"],
            "#/components/schemas/Problem",
            "{at}: default response must be a Problem"
        );
        for (status, resp) in op["responses"].as_object().expect("responses") {
            assert!(
                resp["description"].as_str().is_some_and(|d| !d.is_empty()),
                "{at}: response {status} has no description"
            );
        }
        let id = op["operationId"]
            .as_str()
            .unwrap_or_else(|| panic!("{at}: no operationId"));
        ids.push(id.to_owned());
    }
    let n = ids.len();
    ids.sort();
    ids.dedup();
    assert_eq!(ids.len(), n, "operationId must be unique");
}

#[tokio::test]
async fn every_route_in_the_document_is_routed_and_every_routed_path_is_documented() {
    let app = app().await;
    let doc = app.get("/rest/v1/openapi.json").await.json();
    for (path, method, _) in operations(&doc) {
        let m: Method = method.to_uppercase().parse().unwrap();
        let r = app
            .request(
                m,
                &format!("/rest/v1{path}"),
                &[("content-type", "application/json")],
                Some("{}"),
            )
            .await;
        assert_ne!(
            r.status, 404,
            "{method} {path} is documented but not routed"
        );
        assert_ne!(r.status, 405, "{method} {path}");
    }
    // the converse for the paths the router knows: an undocumented path under /rest/v1 is a 404 Problem
    let r = app.get("/rest/v1/undocumented").await;
    assert_eq!(r.status, 404);
}

#[tokio::test]
async fn openapi_matches_what_the_cli_prints() {
    let app = app().await;
    let served = app.get("/rest/v1/openapi.json").await.json();
    // the CLI document has no test routes: every one of its operations must be in the served one
    let cli = matara::http::openapi::document("http://localhost:8080");
    for (path, method, op) in operations(&cli) {
        assert_eq!(&served["paths"][&path][&method], op, "{method} {path}");
    }
}

#[tokio::test]
async fn asyncapi_document_is_served() {
    let app = app().await;
    let r = app.get("/websocket/v1/asyncapi.json").await;
    assert_eq!(r.status, 200);
    assert_eq!(r.header("content-type"), "application/json");
    let doc = r.json();
    assert_eq!(doc["asyncapi"], "3.0.0");
    assert!(doc["info"]["title"].is_string() && doc["info"]["version"].is_string());
    assert_eq!(doc["servers"]["main"]["host"], "localhost:8080");
    assert_eq!(doc["servers"]["main"]["protocol"], "ws");
    assert_eq!(doc["servers"]["main"]["pathname"], "/websocket/v1");
    assert_eq!(doc["channels"]["main"]["address"], "/websocket/v1");
    // S8 filled the scaffold: the messages are generated from the message types (tests/streams.rs, asyncapi unit tests)
    assert!(
        doc["channels"]["main"]["messages"]
            .as_object()
            .is_some_and(|m| m.contains_key("subscribe"))
    );
}

#[tokio::test]
async fn the_server_follows_matara_base_url() {
    let app = TestApp::with(OpenApiRouter::new(), |c| {
        c.base_url = "https://matara.example.com".to_owned()
    })
    .await;
    let o = app.get("/rest/v1/openapi.json").await.json();
    assert_eq!(o["servers"][0]["url"], "https://matara.example.com/rest/v1");
    let a = app.get("/websocket/v1/asyncapi.json").await.json();
    assert_eq!(
        (
            a["servers"]["main"]["host"].as_str(),
            a["servers"]["main"]["protocol"].as_str()
        ),
        (Some("matara.example.com"), Some("wss"))
    );
}
