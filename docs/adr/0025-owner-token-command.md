---
status: accepted
title: The first admin token comes from an engine command run where the engine runs, not from the network
summary: `matara owner-token --name <n> [--replace]`, run with the engine's own environment, makes the Owner's API Token of that name once and prints it as JSON, leaves it alone on later runs, and revokes and replaces it only when asked; every other credential is made over REST with that token.
---

# The Owner's first token is an engine command

A fresh install had no way to its first API Token but the HTML sign-in and token forms, so a tool that sets Matara up (`matara local up`) had to drive a browser flow. `matara owner-token` reads the same configuration as `serve` and connects to the database with it (run it where the engine runs, with its environment, for example as `docker compose exec matara matara owner-token --name matara-cli`), applies the migrations, makes the bootstrap Owner as `serve` would, and then, under a lock on the Owner's row: when the Owner has a usable (unrevoked, unexpired) token of that name it answers `{"status":"exists","id","name"}` and changes nothing; otherwise it makes one with every scope of the Owner's role and no expiry and answers `{"status":"created",...,"token"}`; with `--replace` it revokes those tokens (by the Owner) and answers `"replaced"` with the new token and the `revoked` ids. With no Owner it fails and makes nothing. Only the party that already holds the database and the secret key can run it, which is already enough to write any row, so a deployment that never runs it is exactly as safe as before; no route, page or boot behaviour changed. The token is the Owner's own, made with the existing token code, so it lists, revokes and authenticates like any other; other components get their own identities over REST with it (an admin Service Account `matara-docker` with its own token, ADR-0024 grants), not from this command.

## Considered Options

- A bootstrap token in an environment variable or file the engine reads at boot: the token, or its secret, sits in the deployment's environment for the life of the install, and changing it would silently replace a credential at the next restart.
- The engine writing a token to a file at boot: the server writes secrets to disk on every install that sets the path, and "who may read that file" becomes a new question.
- A one-time setup REST endpoint (open until the first token exists): a network surface on every install, open to whoever reaches it first.
- The command also making `matara-docker`'s Service Account: a second way to make Service Accounts beside REST; the one REST way already does it once there is an admin token.
- An enabling variable for the command: whoever can set it can already run the command or write the rows, so it would add a step and no safety.
