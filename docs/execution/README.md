# Execution

None of this is implemented yet. It is the agreed target for how Matara places Work Items on Workbenches and drives their agents, written down so that a later change to a contract shows up as a diff. When everything is implemented and the old code paths are replaced, each file moves to its proper place.

- [workbench-provider-protocol.md](./workbench-provider-protocol.md): the whole Workbench Provider protocol, including `initialize`.
- [glossary.md](./glossary.md): the language of Execution, a new context. *Workbench* here replaces its definition in the Workbench Providers glossary.
- [known-problems.md](./known-problems.md): problems left open on purpose, read before reviewing or working on this code.
- [decisions/](./decisions): working decisions that hold until the code settles. They are not ADRs. Once the code settles, it represents them and these files go away. Whether any of them deserves an ADR is decided separately, at the end:
  - [offers-are-pulled-and-announced.md](./decisions/offers-are-pulled-and-announced.md)
  - [offers-do-not-list-harnesses.md](./decisions/offers-do-not-list-harnesses.md)
  - [where-an-agent-runs-is-the-providers-knowledge.md](./decisions/where-an-agent-runs-is-the-providers-knowledge.md)
  - [workbenches-and-agent-streams-survive-a-dropped-connection.md](./decisions/workbenches-and-agent-streams-survive-a-dropped-connection.md)
  - [the-running-thing-is-called-an-agent.md](./decisions/the-running-thing-is-called-an-agent.md)
  - [the-provider-holds-model-credentials.md](./decisions/the-provider-holds-model-credentials.md)
  - [a-station-declares-its-worker.md](./decisions/a-station-declares-its-worker.md)
  - [an-agent-sees-one-mcp-server-over-acp.md](./decisions/an-agent-sees-one-mcp-server-over-acp.md)
  - [execution-places-and-runs-work-items.md](./decisions/execution-places-and-runs-work-items.md)
