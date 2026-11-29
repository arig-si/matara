---
status: accepted
title: One Cargo package with layered modules
summary: The repository is one Cargo package whose modules are layered domain → store → app → http, and only the http layer knows axum.
---

# One Cargo package with layered modules

A workspace of crates would make the layers compile-enforced, but every extra crate multiplies rebuilds in the `CARGO_TARGET_DIR` shared across worktrees, and Matara is one deployable. We use one package (a library plus a thin binary) and enforce the layering by module visibility and review: `domain` has no I/O, `store` holds the sqlx queries, `app` owns each action's transaction, and `http` is the only module that knows axum. Splitting `domain` into its own crate later stays cheap because it already has no I/O dependencies.
