---
status: accepted
title: Gap-free History seq from a locked counter row
summary: History seq comes from a one-row counter locked last in each writing transaction, so seq order equals commit order, and streams read new events from Postgres after a LISTEN wake-up.
---

# Gap-free History seq from a locked counter row

A Postgres sequence assigns numbers at `nextval`, not at commit, so a reader can pass an event that commits late. Each History-writing transaction therefore takes its seq from a one-row counter locked as its last step, which gives no gaps and commit order at the cost of serializing History-writing commits instance-wide, acceptable at Matara's write rate. SSE and WebSocket re-query `seq > cursor` from the database when LISTEN/NOTIFY wakes them (and on a polling fallback), so a lost notification delays an event but never loses or duplicates it.

## Considered Options

- Sequence plus "wait until no older transaction in flight" (xmin/xid tracking): correct but subtle; rejected.
- Delivering events from memory on publish: breaks on restart and multi-process. Rejected.
