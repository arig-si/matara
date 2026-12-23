# Writing an Extension

An Extension is an HTTP service that a Station can call through Matara. An Owner
registers the service with an identifier such as `com.example.tickets` and an
HTTP(S) address. Registration returns a 43-character key once. Store that key
securely in the service's configuration. Registering the same identifier again
replaces the key Matara sends on future calls. Matara stores the key encrypted
with `MATARA_SECRETS_KEY`, the same key that encrypts Floor secrets; rotating
`SECRET_KEY_BASE` does not affect it.

## Calling the service

The Station sends its Work Item bearer to the runner-side route
`/work_items/:id/extensions/:identifier`. It can append a path and query. For
example, a setup script can save a session issued by the Extension:

```yaml
- name: clerk
  extensions:
    com.example.tickets:
      queues: [billing, returns]
      may: { read: true, close: false }
  setup: |
    mkdir -p ~/.config/tickets
    curl -fsS -H "Authorization: Bearer $MATARA_TOKEN" \
      "$MATARA_URL/work_items/$MATARA_WORK_ITEM_ID/extensions/com.example.tickets/session" \
      > ~/.config/tickets/session.json
```

Setup can also pass variables to the harness through `MATARA_ENV_FILE`. See
the [setup environment format](runner-api.md#station-setup).

If the registered address is `https://tickets.example/api/`, the bare route
targets `/api/`. With no configured base path, the bare route targets `/`. A
suffix replaces exactly one trailing slash at the join, so appending
`//a%2Fb/?x=%2f&x=2` targets `/api//a%2Fb/?x=%2f&x=2`. Matara preserves
the encoded path bytes, slash sequences, and nonempty query exactly. Exact
`.` and `..` path segments return 400 before dispatch, including when percent
decoding dots or path separators exposes a dot segment. The registered
address supplies the upstream scheme, host, and port.

## Authenticating the call

Verify that exactly one `X-Matara-Extension-Key` header matches the configured
key using your language's constant-time comparison for equal-length strings or
byte arrays. Reject absent, duplicate, or mismatched keys before using the
request data. Use HTTPS when the key would otherwise cross an untrusted network.

| Header | Value |
| --- | --- |
| `X-Matara-Extension-Key` | The registration key as a string. |
| `X-Matara-Context` | Compact UTF-8 JSON object encoded as unpadded base64url. |
| `X-Matara-Station-Data` | The Station's exact declared JSON object encoded the same way. Nested objects, arrays, and scalar JSON values retain their types. |

The context contains a Floor id (`flr_…`) for `floor_id`, a Revision id
(`rev_…`) for `revision_id`, and UUID strings for `station_id`,
`work_order_id`, and `work_item_id`. The `floor_name` and `station_name` are
strings. The `revision_number` is the integer number of the Work Order's pinned
Revision. The `run` is the Work Item's current launch generation, as the Runtime
last recorded it when it minted a token or reported the Run, including before the
runner reports.

Matara replaces caller-provided values for those three headers and strips
`Authorization`, including the Work Item bearer. Size limits on request
headers depend on the Extension's HTTP server.

## HTTP behavior

Matara forwards ordinary HTTP methods, including HEAD and OPTIONS, and opaque
request bodies up to 8,000,000 bytes. It removes hop-by-hop headers and passes
through status, end-to-end headers, and response bytes. A redirect is returned
to the caller. CONNECT and protocol upgrades are unsupported.

Matara makes one connection attempt with a 20-second connect timeout and adds
no receive or overall deadline. A call may have run if the connection fails
after dispatch, even if the caller sees an error. The upstream connection is
released if the Work Item ends or the caller disconnects.
