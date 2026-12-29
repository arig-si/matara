# LLM Workers

The context that prompts an *LLM Worker* until its Work Item is done, and stores its *Turns* and messages.

## Language

**Closing Message**:
What an *LLM Worker* writes last, when its *Turn* ends.

**In-Turn Message**:
What an *LLM Worker* writes while it works in a *Turn*.

**LLM Worker**:
A *Worker* played by a model in one session of a *Harness*. It exists from the moment its session starts until the session is lost, and a new session is a new *LLM Worker*.

**Turn**:
A stretch in which an *LLM Worker* works, from when it starts until it stops. A prompt usually starts it.
