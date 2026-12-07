# Working in matara

- A new migration SHOULD be generated with `mix ecto.gen.migration <name>`, so its file name carries the time it was made. Do not write the timestamp by hand.
- Prefer the simple, idiomatic solution over the exact one. Existing behavior is a guide, not a specification. When matching it exactly needs a SQL fragment, a guard against a race, bookkeeping that takes a paragraph to explain, or work in a command's transaction that could run later, choose the simpler behavior instead and name the difference in the reviewer notes.
