//! The WebSocket message types (SPEC §6.2). The AsyncAPI document is generated from these types, so they are the
//! single description of the protocol.

use crate::http::rest::{common::Patch, history::HistoryEventOut};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// A message from the client.
#[derive(Debug, Deserialize, JsonSchema)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum ClientMessage {
    /// Start (or restart) delivery of a Work Order's History Events after `after_seq`.
    Subscribe(Subscribe),
    /// Stop delivery for a Work Order.
    Unsubscribe(Unsubscribe),
    /// Run a Work command with the same authorization, idempotency and errors as REST.
    Command(Box<Command>),
    /// Liveness check, answered with `pong`.
    Ping(Ping),
}

#[derive(Debug, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Subscribe {
    /// Client-chosen id (at most 64 characters), echoed in the answer.
    pub id: String,
    pub work_order_id: String,
    /// Deliver events with a greater `seq`. Default 0.
    #[serde(default)]
    pub after_seq: Option<i64>,
}

#[derive(Debug, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Unsubscribe {
    pub id: Option<String>,
    pub work_order_id: String,
}

#[derive(Debug, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Ping {
    pub id: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Action {
    Accept,
    Reject,
    ChangeBudget,
    ChangeWorkOrder,
    AnswerQuestion,
    Amend,
    Cancel,
}

/// The fields of a Work Order a `change_work_order` command changes; absent = unchanged, `null` = clear (refused with `422 invalid_field` for `customer_id` on a Work Order a Service Account submitted).
#[derive(Debug, Clone, Default, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Changes {
    #[serde(default)]
    #[schemars(with = "Option<String>")]
    pub customer_id: Patch<String>,
    #[serde(default)]
    #[schemars(with = "Option<String>")]
    pub outcome_id: Patch<String>,
    /// `YYYY-MM-DD`.
    #[serde(default)]
    #[schemars(with = "Option<String>")]
    pub due_on: Patch<String>,
}

/// A command. `work_item_id` is for `accept`, `reject`, `change_budget`, `amend` and `cancel`; `work_order_id`
/// for `change_work_order`; `question_id` and `answer` for `answer_question`; `reply`, `title`, `request` and
/// `acceptance` for `amend`; `reason` for `reject` and, optional, for `cancel`.
#[derive(Debug, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Command {
    /// Client-chosen id (at most 64 characters), echoed in the `result` or `error`.
    pub id: String,
    /// Required; at most 255 printable ASCII characters. The same key and request replays the first result.
    pub idempotency_key: Option<String>,
    pub action: Action,
    pub work_item_id: Option<String>,
    pub work_order_id: Option<String>,
    /// For `reject`, and optional for `cancel`.
    pub reason: Option<String>,
    /// For `change_budget`: a digit string (may be negative).
    #[schemars(with = "Option<String>")]
    pub delta_nano: Option<crate::domain::nano::Nano>,
    /// For `change_work_order`.
    pub changes: Option<Changes>,
    /// For `answer_question`.
    pub question_id: Option<String>,
    /// For `answer_question`: at most 20,000 characters.
    pub answer: Option<String>,
    /// For `amend`: the reply, at most 100,000 characters.
    pub reply: Option<String>,
    /// For `amend`: a new title; absent keeps it.
    pub title: Option<String>,
    /// For `amend`: a new request; absent keeps it.
    pub request: Option<String>,
    /// For `amend`: a new acceptance; absent keeps it.
    pub acceptance: Option<String>,
}

/// Why the server closes the connection.
#[derive(Debug, Clone, Copy, Serialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum ClosingReason {
    SessionEnded,
    TokenRevoked,
    ServerShutdown,
}

/// A message from the server.
#[derive(Debug, Serialize, JsonSchema)]
#[serde(tag = "type", rename_all = "snake_case")]
#[allow(clippy::large_enum_variant)] // short-lived, serialized at once
pub enum ServerMessage {
    /// A subscription started; its events follow.
    Subscribed {
        id: String,
        work_order_id: String,
        /// The latest `seq` of the Work Order that the credential may read, at subscribe time.
        last_seq: i64,
    },
    Unsubscribed {
        id: Option<String>,
        work_order_id: String,
    },
    /// One History Event of a subscribed Work Order: once, in `seq` order after the cursor.
    HistoryEvent {
        work_order_id: String,
        event: HistoryEventOut,
    },
    /// The outcome of a command: the Work Item or Work Order as REST returns it.
    Result {
        id: String,
        #[schemars(with = "serde_json::Map<String, Value>")]
        data: Value,
    },
    /// A failed message or command; `error` is the same Problem object REST returns.
    Error {
        id: Option<String>,
        #[schemars(with = "serde_json::Map<String, Value>")]
        error: Value,
    },
    Pong {
        id: Option<String>,
    },
    /// The connection is closing: code 4401 for `session_ended` and `token_revoked`, 1001 for `server_shutdown`.
    Closing {
        reason: ClosingReason,
    },
}

impl ServerMessage {
    pub fn text(&self) -> String {
        serde_json::to_string(self).expect("server messages are plain JSON")
    }
}
