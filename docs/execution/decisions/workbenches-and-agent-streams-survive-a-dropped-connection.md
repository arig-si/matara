---
status: accepted
title: Workbenches and agent streams survive a dropped connection
summary: Workbenches and agents outlive the connection, and ACP lines are numbered so both sides can resume after a drop.
---

A network blip must not interrupt a running *Turn*. The provider keeps *Workbenches* and agents when the connection drops, and keeps a bounded amount of undelivered output. Neither side knows which of the last lines arrived, so each line is numbered in its direction, and `agent/attach` says the last number each side received.
