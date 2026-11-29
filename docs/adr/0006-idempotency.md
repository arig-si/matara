---
status: accepted
title: Idempotency keys in the action's own transaction
summary: The Idempotency-Key row is written in the same Postgres transaction as the action, so a repeat replays the first result, refusals included.
---

# Idempotency keys in the action's own transaction

§3.4 requires exactly-once effects per (Actor, key). The key row, with the request fingerprint and the stored response, is inserted first in the action's own transaction, so a concurrent repeat waits on the unique index and a repeat with a different body is `422 idempotency_key_reused`. Domain refusals are stored too (the action runs under a SAVEPOINT that is rolled back while the key row commits), but a 5xx rolls back the key as well, so the client may retry.

## Considered Options

- In-memory or Redis store: lost on restart or a new dependency. Rejected.
- Storing only successes: a retried refused request could later succeed, which breaks "return the first result".
