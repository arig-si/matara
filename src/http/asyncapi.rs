//! AsyncAPI 3.0 assembled in code (ADR-0001): info, one server derived from `MATARA_BASE_URL`, and an empty
//! channel that S8 fills with message types generated from `schemars` schemas (inline sub-schemas, draft-07:
//! the AsyncAPI parser cannot resolve `#/$defs`).

use super::{
    AppState,
    ws::messages::{ClientMessage, ServerMessage},
};
use axum::{Extension, extract::State, http::header, response::IntoResponse};
use serde_json::{Value, json};
use std::sync::Arc;

pub const PATHNAME: &str = "/websocket/v1";

/// The schema of `T` as draft-07 with every sub-schema inlined (the AsyncAPI parser cannot resolve `#/$defs`).
fn schema_of<T: schemars::JsonSchema>() -> Value {
    let settings =
        schemars::generate::SchemaSettings::draft07().with(|s| s.inline_subschemas = true);
    let mut schema = settings
        .into_generator()
        .into_root_schema_for::<T>()
        .to_value();
    if let Value::Object(m) = &mut schema {
        m.remove("$schema");
        m.remove("title");
    }
    schema
}

/// The messages of a tagged enum schema: one `oneOf` entry per variant, named by its `type` constant.
fn messages_of<T: schemars::JsonSchema>() -> Vec<(String, Value)> {
    let schema = schema_of::<T>();
    let variants = schema["oneOf"].as_array().cloned().unwrap_or_default();
    variants
        .into_iter()
        .filter_map(|v| {
            let name = v["properties"]["type"]["const"].as_str()?.to_owned();
            Some((name, v))
        })
        .collect()
}

pub fn document(base_url: &str) -> Value {
    let (protocol, host) = match base_url.split_once("://") {
        Some(("https", h)) => ("wss", h),
        Some((_, h)) => ("ws", h),
        None => ("ws", base_url),
    };
    let mut messages = serde_json::Map::new();
    let mut client_refs = Vec::new();
    let mut server_refs = Vec::new();
    for (side, list) in [
        ("client", messages_of::<ClientMessage>()),
        ("server", messages_of::<ServerMessage>()),
    ] {
        for (name, payload) in list {
            // `history_event` and `error` exist only on the server side, `command` only on the client side
            let key = name.clone();
            let summary = payload["description"].as_str().map(str::to_owned);
            let mut message =
                json!({"name": name, "contentType": "application/json", "payload": payload});
            if let Some(summary) = summary {
                message["summary"] = json!(summary);
            }
            messages.insert(key.clone(), message);
            let r = json!({"$ref": format!("#/channels/main/messages/{key}")});
            if side == "client" {
                client_refs.push(r);
            } else {
                server_refs.push(r);
            }
        }
    }
    json!({
        "asyncapi": "3.0.0",
        "info": {
            "title": "Matara WebSocket API",
            "version": env!("CARGO_PKG_VERSION"),
            "description": "Live subscriptions to History and Work commands over one WebSocket, `/websocket/v1`. \
                Authenticate the upgrade with `Authorization: Bearer <token>`, or the subprotocols \
                `matara.v1, matara.bearer.<token>`, or (browsers on Matara's own pages) the Session cookie with \
                an `Origin` equal to the server's origin. A subscription delivers every History Event of the \
                Work Order after `after_seq` once and in `seq` order; resubscribe with the last `seq` processed \
                after a reconnect. Text frames carry one JSON message each; binary frames close with 1003; a \
                client that does not read fast enough is closed with 1008; the server closes with 4401 when \
                the credential ends (after `closing`)."
        },
        "servers": {"main": {"host": host, "protocol": protocol, "pathname": PATHNAME}},
        "channels": {"main": {"address": PATHNAME, "messages": messages}},
        "operations": {
            "sendToServer": {
                "action": "receive", "channel": {"$ref": "#/channels/main"},
                "summary": "Messages the client sends", "messages": client_refs
            },
            "receiveFromServer": {
                "action": "send", "channel": {"$ref": "#/channels/main"},
                "summary": "Messages the server sends", "messages": server_refs
            }
        }
    })
}

pub async fn asyncapi_json(
    State(_): State<AppState>,
    Extension(doc): Extension<Arc<Vec<u8>>>,
) -> impl IntoResponse {
    (
        [(header::CONTENT_TYPE, "application/json")],
        doc.as_ref().clone(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn server_comes_from_the_base_url() {
        let d = document("https://matara.example.com");
        assert_eq!(d["servers"]["main"]["host"], "matara.example.com");
        assert_eq!(d["servers"]["main"]["protocol"], "wss");
        assert_eq!(d["servers"]["main"]["pathname"], "/websocket/v1");
        let d = document("http://localhost:8080");
        assert_eq!(d["servers"]["main"]["host"], "localhost:8080");
        assert_eq!(d["servers"]["main"]["protocol"], "ws");
        assert_eq!(d["asyncapi"], "3.0.0");
    }

    #[test]
    fn every_message_type_is_generated_with_inlined_schemas() {
        let d = document("http://localhost:8080");
        let m = d["channels"]["main"]["messages"].as_object().unwrap();
        for name in [
            "subscribe",
            "unsubscribe",
            "command",
            "ping",
            "subscribed",
            "unsubscribed",
            "history_event",
            "result",
            "error",
            "pong",
            "closing",
        ] {
            assert!(m.contains_key(name), "{name}");
        }
        let text = d.to_string();
        assert!(
            !text.contains("$ref\":\"#/$defs") && !text.contains("$defs"),
            "schemas are inlined"
        );
        assert_eq!(
            m["history_event"]["payload"]["properties"]["event"]["properties"]["seq"]["type"],
            "integer"
        );
    }
}
