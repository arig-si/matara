//! The REST routes under `/rest/v1`, one module per area. Each module exposes `router()`; `http::rest_router` merges
//! them, one line per slice, alphabetical.

pub mod accounts;
pub mod common;
pub mod files;
pub mod floors;
pub mod history;
pub mod me;
pub mod outcomes;
pub mod questions;
pub mod repositories;
pub mod skills;
pub mod work;
