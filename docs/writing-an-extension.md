# Writing an Extension

An Extension is a separate program that Matara connects to over a WebSocket and
keeps one connection with. It listens; Matara dials. The messages on the
connection are in the [Extension protocol](extension-protocol.md).

## Registering

An Owner registers the Extension under an identifier such as
`com.example.tickets`, with the title Matara shows for it and the address Matara
connects to:

```sh
curl -fsS -X PUT "$MATARA_URL/rest/v1/extensions/com.example.tickets" \
  -H "Authorization: Bearer $OWNER_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"title":"Tickets","websocket_url":"wss://tickets.example/matara"}'
```

Registration returns a 43-character key once. Store that key securely in the
Extension's configuration. Registering the same identifier again replaces the
key, the title and the address. Matara stores the key encrypted with
`MATARA_SECRETS_KEY`, the same key that encrypts Floor secrets; rotating
`SECRET_KEY_BASE` does not affect it.

## Listening

Accept a WebSocket upgrade at the registered address. Matara sends the key as
`Authorization: Bearer <key>`. Compare it with your language's constant-time
comparison and refuse a wrong key with `401`. Use TLS when the key would
otherwise cross an untrusted network.

Then answer [`initialize`](extension-protocol.md#initialize), answer "Method not
found" to requests you do not know and answer Pings with Pongs, which most
WebSocket libraries do.

While a registered Extension is not connected, no Work Item of the instance
starts, so keep it running, turn it off on the Settings page or delete its
registration.

## Keeping state

An Extension need not keep anything of its own across restarts: Matara holds a
small [storage](extension-protocol.md#storage) for it. Store a value with
`"secret": true` when no user may read it.

## What a Station declares

A Station's `extensions.<identifier>` value is configuration for that Extension:

```yaml
- name: clerk
  extensions:
    com.example.tickets:
      queues: [billing, returns]
      may: { read: true, close: false }
```

An Extension that offers models is named in the settings of the Station's Harness
instead, and answers [`inference/get`](extension-protocol.md#inferenceget).

A Work Order can be submitted only when every Extension declared by its Revision
is registered.
