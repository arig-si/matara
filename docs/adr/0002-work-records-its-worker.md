---
status: accepted
title: Work records who the Worker of a Work Item is
summary: The Runtime assigns a Runner's principal as the Worker of its Work Item on every Run, and Work recognises the Worker by that assignment, not by anything the caller's Scope claims.
---

# Work records who the *Worker* of a *Work Item* is

Work has to tell the *Worker* of a *Work Item* from everyone else without knowing what kind of *Worker* it is. On every *Run* the Runtime assigns that *Run*'s principal as the *Worker* ([Work and the Runtime](../work-and-runtime.md) shows it step by step), Work records the assignment as an event, and a caller is the *Worker* only while its principal is the one assigned. This makes Work, not the authenticating context, the owner of who works on its *Work Items*, refuses calls from a replaced *Run*, and lets the history say who did the work.

## Considered Options

- **The caller's Scope names the Work Item it works on.** Simpler, with no event per *Run*, but Work would trust whichever context authenticated the caller, and a replaced *Run* could still act on the *Work Item*.
