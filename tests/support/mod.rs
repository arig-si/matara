//! Shared test support (ADR-0012). Each test binary declares `mod support;`.
#![allow(dead_code)]

pub mod app;
pub mod fixtures;
pub mod pg;
pub mod s3;

use matara::domain::{
    ids::new_id,
    principal::{Actor, Credential, Principal, Role},
};

/// A test-only Principal: a User of the given role with a session credential (S1 builds real ones from tokens).
pub fn test_principal(role: Role) -> Principal {
    Principal {
        actor: Actor::User { id: new_id(), role },
        credential: Credential::Session { id: new_id() },
    }
}
