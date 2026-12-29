# Execution

The context that gets a *Workbench* for a Work Item, runs a *Harness* in it and assigns the Worker that is reached through it.

## Language

**Harness**:
The software an LLM Worker runs in, such as Ducktory, Claude Code or Codex, running in one *Workbench*. Matara talks to it in ACP.

**Inference**:
What an *Extension* gives the *Harness* of one *Work Item* to use a model with: the model, where to reach it and the key.

**Session**:
One conversation with a model that a *Harness* holds, which remembers what was said in it. It goes on when the *Harness* exits and is started again, and it is lost when the *Harness* cannot resume it or the *Workbench* is gone.

**Setup**:
What happens to a new *Workbench* between its *Workbench Provider* reporting it ready and its *Harness* starting.

**Workbench**:
The compute environment where a *Harness* works with files and runs commands, supplied by a *Workbench Provider*.

**Workbench Offer**:
A kind of *Workbench* a *Workbench Provider* can supply.
