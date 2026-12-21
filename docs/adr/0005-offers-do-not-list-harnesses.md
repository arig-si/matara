---
status: accepted
title: Offers do not list Harnesses
summary: A Harness is not used to place work; a Workbench Offer is a name, labels and a capacity, and a missing Harness fails at `agent/start`.
---

How Harnesses get installed is not known yet, so an offer does not promise any. Matara places a *Work Item* by labels and capacity alone, and a provider that cannot supply the requested *Harness* answers `agent/start` with an error.
