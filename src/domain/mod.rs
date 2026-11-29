//! Pure domain types and rules. No I/O, no sqlx, no axum (ADR-0002).

pub mod error;
pub mod file;
pub mod floor;
pub mod grant;
pub mod ids;
pub mod nano;
pub mod policy;
pub mod principal;
pub mod question;
pub mod repository;
pub mod responding;
pub mod run;
pub mod skill_archive;
pub mod station;
pub mod text;
pub mod time;
pub mod work;
