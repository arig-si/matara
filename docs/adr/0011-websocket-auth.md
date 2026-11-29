---
status: accepted
title: WebSocket authenticates at the upgrade
summary: /websocket/v1 authenticates before the upgrade, by an API Token in the Authorization header or a subprotocol, or by the Session cookie only when Origin equals MATARA_BASE_URL's origin.
---

# WebSocket authenticates at the upgrade

Requester decision Q-1: browsers cannot set headers on a WebSocket, so a token may travel as the subprotocol `matara.bearer.<token>` (the server echoes only `matara.v1`), and Matara's own pages may use their Session cookie. A cookie is ambient, so the cookie path is open to cross-site WebSocket hijacking and REQUIRES an exact Origin match. Each connection re-checks its credential and closes when it ends.
