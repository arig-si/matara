---
status: accepted
title: Tests start their own Postgres; acceptance is black-box Python
summary: Integration tests run against a throwaway Postgres the harness starts itself, and the acceptance suite is a separate pytest project that drives only the built binary.
---

# Tests start their own Postgres; acceptance is black-box Python

`cargo test --locked` MUST run on a node without Docker or internet, so the harness starts its own cluster with `initdb`/`pg_ctl` from the mise-pinned Postgres and gives each test a database cloned from a migrated template (`MATARA_TEST_DATABASE_URL` overrides it). The acceptance suite in `acceptance/`, owned by QA design, MUST NOT import Rust code or read the database, so it checks the product only through HTTP, SSE and WebSocket, with its own OIDC stub.
