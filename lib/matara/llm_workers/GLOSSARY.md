# LLM Workers

The context that decides what an LLM Worker is told, when, and when it is done. It stands between Work, which has a *Work Item* that needs a *Worker*, and Execution, which runs the session the LLM Worker works in.

## Language

**Closing Message**:
What an *LLM Worker* says when its *Turn* ends. It goes to the *Customer* of its *Work Item*.

**Commentary**:
What an *LLM Worker* says out loud while it works in a *Turn*.

**LLM Worker**:
A *Worker* that does its work in a session with a *Harness*.

**Turn**:
A stretch in which an *LLM Worker* works, from when it starts until it stops. A prompt usually starts it.
