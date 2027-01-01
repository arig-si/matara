---
status: accepted
title: Matara nudges a Worker only when it is sure
summary: Matara nudges a Worker only when it knows the Worker waits for nothing, and otherwise waits, even if the work then stays stuck.
---

# Matara nudges a *Worker* only when it is sure

An agent can end its *Turn* without making the next move on its *Work Item*, and the work then stays stuck. But it may also have stopped to wait for something Matara cannot see, such as a background task its *Harness* does not report, and prompting it then can start a loop of *Nudges*. Matara nudges a *Worker* only when it knows the *Worker* waits for nothing. When it cannot know, it waits, even if the work then stays stuck.
