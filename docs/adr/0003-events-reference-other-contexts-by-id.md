---
status: accepted
title: Events reference other contexts' data by id only
summary: Work's events don't copy other contexts' data such as names; read models resolve it when they are read, or a projection may read it as of when it runs.
---

Work's read models show data owned by other contexts, such as station names and user emails, and those contexts keep it in tables, not events. We don't copy that data into events for a reader's sake: an event records what was decided, and its payload is permanent. Read models store ids and resolve them when they are read; a projection that needs the data while projecting may read it through the owning context's public API, accepting that a rebuild shows today's values.

## Considered Options

- **Names in the events:** replays are exact, but every event carries data for one reader and can never drop it.
