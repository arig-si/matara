---
status: accepted
title: Projections may enrich from other contexts as of when they run
summary: A projection may read reference data from other contexts' public APIs at projection time, accepting that a rebuild shows today's values, instead of copying that data into events.
---

Work's projections need data owned by other contexts, such as station names and user emails, and those contexts keep it in tables, not events. A projection may read it through the owning context's public API when it projects, and a rebuild then shows the values as they are at rebuild time. We don't add display data to events for a reader's sake: an event records what was decided, and its payload is permanent.

## Considered Options

- **Names in the events:** replays are exact, but every event carries data for one reader and can never drop it.
- **Resolve names when reading:** also viable, and what the inbox and History do: names are always current, at the cost of a lookup on every read.
