---
status: accepted
title: A Work Item carries what is wanted of its runner and what actually happens
summary: Each Work Item has two fields, wanted (worked out by Matara from its State and the Questions it waits on) and actual (reported by whoever runs the Station), each change written to History, and Matara enforces neither.
---

# Wanted and actual on a Work Item

Partly superseded by ADR-0024: `actual` is reported by the Service Account granted the item's Floor to run it, as itself; the supplying Station's Worker may report it for one release only, so the operator no longer holds or borrows Station Worker identities.

Amended by ADR-0023: `actual` `idle` is now `suspended`, `actual` has `crashes` and `run`, a third fact, `session`, is reported by the runner, and `wanted` has a `reason` and a hold (`idle` after a give-up or 3 crashes in a row until the customer retries, amends, rejects or cancels).

A State says where an item stands in the flow, not whether an agent works on it, and the bottleneck of a Floor is to be found from where items wait and on what, so Matara records both sides, as a Work Order's infrastructure would converge on a desired value and report an observed one. `wanted` (`running`, `idle` or `stopped`, with the Question it waits on) is worked out by Matara alone, in `domain::run::wanted`, and stored, so History keeps what was wanted at the time even when the rule changes; `actual` (`running`, `waiting` with what it waits for, `idle`, `stopped` or `crashed`) is reported by the supplying Station's Worker, which is the identity the operator already holds. Each change writes `wanted_changed` or `actual_changed`, and Matara refuses nothing because of either: a runner still up on a cancelled item is exactly what the record should show.

## Considered Options

- One value `run` reported by the operator (no wanted side): the operator then reads the State itself and Matara's intent stays implicit. Replaced by the two fields at the user's request.
- Working `wanted` out on every read, without a column or an event: no write path to keep in step, but History would hold no record of what was wanted, and a later change of the rule would rewrite the past.
- Counts per Station, queues or limits: not built. The record is the data; deciding what to do with it is left to whoever reads it.

## Consequences

- `wanted` is recomputed for every Work Item an action writes History for (`app::run::append`), so a new action that changes State or Questions gets it by writing its events through that function.
- Changing the rule in `domain::run::wanted` changes stored values only as each item next writes History; a migration that recomputes them is needed if old items must follow at once. Migration `0015` holds a copy of the rule for the items that existed before it.
