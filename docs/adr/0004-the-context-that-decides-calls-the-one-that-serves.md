---
status: proposed
title: The context that decides calls the context that serves
summary: LLM Workers decides what an LLM Worker is told and when it is done, and calls Work and Execution; Work and Execution know neither it nor each other, and publish what happened.
---

# The context that decides calls the context that serves

Running a *Harness* and deciding what an *LLM Worker* should do next were one context, so the decisions hid among connections and restarts, and an *LLM Worker* that stopped without returning its result went unnoticed. A context that decides now calls the contexts that serve it, and a serving context never calls back but publishes what happened. LLM Workers decides, and calls Work and Execution. Execution serves sessions to whoever asks and does not know what a *Work Item* is, and Work does not know what kind of *Worker* it has. Every prompt written for a model lives with the decisions, in LLM Workers.

This supersedes [ADR-0001](./0001-work-knows-workers-not-runners.md). It keeps [ADR-0002](./0002-work-records-its-worker.md), with LLM Workers in the place of the Runtime: it assigns the *Worker* once for each *Work Item*, not on every *Run*.

## Consequences

- Between contexts everything is heard at least once and a moment late. A caller may prompt a session only when it has heard everything the session said, and Execution refuses the prompt otherwise.
- A refusal in Work or Planning states the rule. What a model should do about it is said in its prompt.
