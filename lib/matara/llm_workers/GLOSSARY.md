# LLM Workers

The context that decides what an *LLM Worker* is told and when, until its Work Item is done, and keeps what it wrote.

## Language

**Closing Message**:
What an *LLM Worker* writes last, when its *Turn* ends.

**In-Turn Message**:
What an *LLM Worker* writes while it works in a *Turn*.

**LLM Worker**:
A *Worker* played by a model in one session of a *Harness*. It exists from the moment its session starts until the session is lost, and a new session is a new *LLM Worker*.

**Turn**:
A stretch in which an *LLM Worker* works, from when it starts until it stops. A prompt usually starts it.
