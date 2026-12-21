---
status: accepted
title: Offers are pulled and announced, not pushed
summary: A Workbench Provider tells Matara only that its offers changed, and Matara asks for the list when it is ready for it.
---

A Workbench Provider's offers could be pushed whole each time they change. We follow MCP's lists instead: the provider sends `offers/changed` and Matara asks `offers/list`. With a server between the provider and Matara, the one that needs the list can ask when it is ready, and it asks again after every connect.
