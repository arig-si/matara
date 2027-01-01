# Execution

The context that places Work Items and drives their agents.

## Language

**Agent**:
One running instance of a *Harness*, which Matara talks to in ACP.

**Harness**:
The software an agent runs, such as Ducktory, Claude Code or Codex.

**Inference**:
What an *Extension* gives one *Work Item*'s agent to use a model with: the model, where to reach it and the key.

**LLM Worker**:
A *Worker* that does its work through an agent.

**Nudge**:
A prompt Matara sends to an *Agent* whose *Turn* ended while the next move on its *Work Item* is its own and nothing it started is still going.

**Setup**:
What happens to a new *Workbench* between its *Workbench Provider* reporting it ready and its agent starting.

**Turn**:
One prompt to the agent and everything it does until it stops. An agent's *Turns* are counted from 1, and a restarted agent continues the count.

**Workbench**:
The compute environment where an agent works with files and runs commands, supplied by a *Workbench Provider*.

**Workbench Offer**:
A kind of *Workbench* a *Workbench Provider* can supply.
