# Planning

Keeps a *Worker*'s plan for its *Work Item*, as *Work Parts*.

## Language

**Work Part**:
A step a *Worker* plans toward the result of its *Work Item*. It may depend on other *Work Parts* of that *Work Item*.
It starts in state "planned", and its *Worker* can mark it started, done or cancelled. One neither done nor cancelled is cancelled when its *Work Item* is.
A *Work Item* marks the *Work Part* it contributes to.

**Work Plan**:
The *Work Parts* a *Worker* keeps for its *Work Item*. A *Work Item* has one *Work Plan*.
