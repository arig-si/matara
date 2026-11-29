//! Use cases: one function per domain action; owns the transaction, locking, History and idempotency.

pub mod accounts;
pub mod archive_check;
pub mod auth;
pub mod bootstrap;
pub mod files;
pub mod floors;
pub mod grants;
pub mod idempotent;
pub mod jobs;
pub mod oidc;
pub mod outcomes;
pub mod questions;
pub mod repositories;
pub mod responding;
pub mod run;
pub mod sessions;
pub mod skills;
pub mod tokens;
pub mod tx;
pub mod work;
