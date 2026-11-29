---
status: accepted
title: API Tokens and keys derived from MATARA_SECRET_KEY
summary: API Tokens are `mtr_`-prefixed, found by their public id and checked by HMAC-SHA256 under a key derived from MATARA_SECRET_KEY, which derives every other server key too.
---

# API Tokens and keys derived from MATARA_SECRET_KEY

Tokens are 256-bit random secrets, so a slow password hash buys nothing and costs latency on every request, while an HMAC under a server key means a stolen database alone cannot verify guesses; the `mtr_` prefix lets secret scanners find leaked tokens. The one required MATARA_SECRET_KEY derives the token, cookie, CSRF, refresh-token and encryption keys with distinct HKDF labels. Rotating it invalidates every token, Session and encrypted provider token; rotation with a key list is out of scope.
