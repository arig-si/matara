# Execution

The context that runs sessions with a *Harness*, each on a *Workbench* of its own, for whoever asks for one. It publishes what happens to them and does not know what they are for.

## Language

**Harness**:
The software a *Session* talks to a model through, such as Ducktory, Claude Code or Codex.

**Inference**:
What an *Extension* gives the *Harness* of one *Session* to use a model with: the model, where to reach it and the key.

**Session**:
A conversation with a *Harness* on a *Workbench* of its own, from the request for it until it is closed.

**Setup**:
What happens to a new *Workbench* between its *Workbench Provider* reporting it ready and its *Harness* starting.

**Workbench**:
The compute environment where a *Harness* works with files and runs commands, supplied by a *Workbench Provider*.

**Workbench Offer**:
A kind of *Workbench* a *Workbench Provider* can supply.
