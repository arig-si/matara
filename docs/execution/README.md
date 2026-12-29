# Execution

Execution gets a Workbench for each Work Item that waits for a Worker, runs a Harness in it and assigns the Worker. LLM Workers decides which prompts are sent and when. This folder holds what the code does not say by itself: the problems left open and the decisions made while building it.

- [Workbench Provider protocol](../workbench-provider-protocol.md): the whole protocol, including `initialize`.
- [Execution glossary](../../lib/matara/execution/GLOSSARY.md): the language of Execution.
- [LLM Workers glossary](../../lib/matara/llm_workers/GLOSSARY.md): the language of the context that prompts the sessions.
- [known-problems.md](./known-problems.md): problems left open on purpose, read before reviewing or working on this code.
- [decisions/](./decisions): working decisions that hold until the code settles. They are not ADRs. Once the code settles, it represents them and these files go away. Whether any of them deserves an ADR is decided separately, at the end:
  - [offers-are-pulled-and-announced.md](./decisions/offers-are-pulled-and-announced.md)
  - [offers-do-not-list-harnesses.md](./decisions/offers-do-not-list-harnesses.md)
  - [where-an-agent-runs-is-the-providers-knowledge.md](./decisions/where-an-agent-runs-is-the-providers-knowledge.md)
  - [workbenches-and-agent-streams-survive-a-dropped-connection.md](./decisions/workbenches-and-agent-streams-survive-a-dropped-connection.md)
  - [the-provider-holds-model-credentials.md](./decisions/the-provider-holds-model-credentials.md)
  - [a-station-declares-its-worker.md](./decisions/a-station-declares-its-worker.md)
  - [an-agent-sees-one-mcp-server-over-acp.md](./decisions/an-agent-sees-one-mcp-server-over-acp.md)
  - [execution-places-and-runs-work-items.md](./decisions/execution-places-and-runs-work-items.md)
