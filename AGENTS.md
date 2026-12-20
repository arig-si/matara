# Instructions for matara

This file conforms to BCP 14.

- Write US English everywhere: identifiers, comments, UI copy, docs, changelog entries, commit messages and pull request text. The domain term `cancelled` keeps its spelling.
- Write no comments, and no `@moduledoc` or `@doc` that says what the code already says. A moduledoc, where one exists, says what the module is; it does not describe behavior or a change.
- A new migration SHOULD be generated with `mix ecto.gen.migration <name>`, so its file name carries the time it was made. Do not write the timestamp by hand.
- In a linked worktree of this repository, an agent MAY set `MIX_DEPS_PATH` to the `deps` folder of the main worktree, and skip `mix deps.get`. Do not do this on a branch that changes `mix.exs` or `mix.lock`.
- Prefer the simple, idiomatic solution over the exact one. Existing behavior is a guide, not a specification. When matching it exactly needs a SQL fragment, a guard against a race, bookkeeping that takes a paragraph to explain, or work in a command's transaction that could run later, choose the simpler behavior instead and name the difference in the reviewer notes.
- An agent MUST read `test/AGENTS.md` before adding or moving a test.
- An agent SHOULD read `test/AGENTS.md` when it needs to understand the structure of the test suite or to find the tests for the code it is reading.
- Manual testing uses email addresses at `pond.example`, a reserved domain that never delivers mail. The default owner is `quack@pond.example`; give other people in a test their own addresses there.
