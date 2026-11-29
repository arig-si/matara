---
status: accepted
title: One Rust binary on axum, sqlx and Postgres
summary: Matara is one Rust binary built on axum, tokio and sqlx over Postgres.
---

# One Rust binary on axum, sqlx and Postgres

The work order fixes Rust, and the stack research (`plan/research/stack.md`) spiked every risky part, so we adopt its recommendation: axum on tokio, sqlx over Postgres, utoipa for OpenAPI, schemars for AsyncAPI payloads, and reqwest with jsonwebtoken behind our own OIDC adapter (ADR-0008). Every route is registered through utoipa-axum's `OpenApiRouter`, so a route cannot exist without its OpenAPI entry. Exact versions are pinned in `Cargo.toml`, `rust-toolchain.toml` and `mise.toml`.

## Considered Options

- actix-web, diesel/sea-orm, aide (alpha), minijinja: rejected for the reasons in stack.md §2, §3, §7.
- `asyncapi-rust`: young, and has the same `$defs` pitfall. Rejected; AsyncAPI is assembled in code.
