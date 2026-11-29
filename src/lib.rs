//! Matara backend library. Layers (ADR-0002): `domain` → `store` → `app` → `http`; only `http` knows axum.
//! Shared files get one line per slice, in alphabetical order.

pub mod app;
pub mod boot;
pub mod config;
pub mod crypto;
pub mod domain;
pub mod http;
pub mod oidc;
pub mod storage;
pub mod store;
