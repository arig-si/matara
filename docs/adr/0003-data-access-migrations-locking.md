---
status: accepted
title: Runtime sqlx queries and a fixed lock order
summary: Queries are runtime-checked sqlx queries, migrations are embedded and forward-only, and each domain action is one READ COMMITTED transaction that takes row locks in a fixed order.
---

# Runtime sqlx queries and a fixed lock order

`cargo build --locked` MUST work without a database, so the compile-time `query!` macros are out and the integration tests check every store function against a real Postgres instead. Each domain action is one READ COMMITTED transaction that locks rows with `SELECT … FOR UPDATE` in a fixed order (the Floor, its Revisions, Stations, Work Order roots by ascending id, and the History counter last, ADR-0010), and a deadlock or serialization failure retries it whole. An action on a Work Item locks the root of its Work Order and no Station: Matara holds no limit that spans Work Orders, so no such action waits for another Work Order. Station rows are locked only by Floor building, `FOR NO KEY UPDATE`, which lets through the foreign-key check of a Work Item inserted for that Station. The Work Order root's lock is the mutex for its whole tree.

## Considered Options

- SERIALIZABLE everywhere: rejected; the explicit lock order is simpler to reason about and avoids retry storms on the hot History counter.
