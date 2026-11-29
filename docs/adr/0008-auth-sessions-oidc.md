---
status: accepted
title: Server-side Sessions and our own OIDC adapter
summary: A Session is a Postgres row reached through a short-lived signed access cookie and a rotated refresh cookie, and OIDC goes through one provider-agnostic adapter that matches Users by `(iss, sub)` only.
---

# Server-side Sessions and our own OIDC adapter

Every page request loads the Session row, so revocation and User deactivation take effect at once, and a refresh token presented after it was rotated out revokes the Session as a theft signal. The OIDC adapter is one code path with no branches on issuer or provider, and email is never used to link a User, so one provider's email claim cannot take over an account. It is built on reqwest and jsonwebtoken with our own JWKS cache, `alg` allow-list and claim checks, because those are the security-relevant parts.

## Considered Options

- The `openidconnect` crate: we would have bypassed it for the JWKS cache, the `alg` allow-list and every claim check. Rejected.
