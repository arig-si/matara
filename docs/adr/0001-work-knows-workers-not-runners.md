---
status: superseded by ADR-0004
title: Work knows Workers, the Runtime knows Runners
summary: Work hands Work Items to a Worker of any kind, and Runs, Heartbeats, Approval Requests and Transcripts live in a Runtime context that acts through Work like any other Worker.
---

# Work knows *Workers*, the *Runtime* knows *Runners*

Work used to decide what a *Runner* should do, from its own facts mixed with holds and *Run* numbers, so every change to how *Stations* are run touched Work and no other kind of *Worker* could fit. Work now publishes only what it wants of a *Work Item*'s *Worker* and records the *Blockers* that *Worker* raises; the Runtime context listens to Work's events, keeps its *Runs* and everything reported about them, and calls Work as their *Runner*. A *Blocker* the Runtime raises stops it from starting the next *Run*, so clearing it is the retry and the Runtime keeps no hold of its own.
