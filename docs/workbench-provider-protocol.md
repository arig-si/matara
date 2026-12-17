# Workbench Provider protocol, version 1

A Workbench Provider holds one WebSocket connection to a server. This reference says how to open it, what is sent on it and when it ends.

The words MUST, SHOULD and MAY say what a conforming implementation does.

## Opening the connection

Open a WebSocket ([RFC 6455](https://www.rfc-editor.org/rfc/rfc6455)) over HTTP/1.1 to `/workbench-provider/v1/socket` on the server, and send the token the server issued to the provider as a bearer token:

```http
GET /workbench-provider/v1/socket HTTP/1.1
Host: server.example
Connection: Upgrade
Upgrade: websocket
Sec-WebSocket-Version: 13
Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==
Authorization: Bearer <token>
```

Use `wss` unless the connection never leaves a trusted network: the token is a secret.

| Response | Meaning |
| --- | --- |
| `101 Switching Protocols` | The WebSocket is open. |
| `401 Unauthorized` | The token is missing, wrong or revoked, or its Workbench Provider no longer exists. Retrying with the same token does not help. |
| `400 Bad Request` | The token is accepted, but the request is not a valid WebSocket upgrade. |

## Messages

Every message is one [JSON-RPC 2.0](https://www.jsonrpc.org/specification) object in one WebSocket text message of valid UTF-8, at most 8,000,000 bytes.

- A request `id` is a string or an integer.
- `params` is an object, an array, `null` or left out.
- Batches are not supported. A server answers one with "Invalid Request".

A receiver of a request MUST answer it with a result or an error that carries its `id`. A receiver MUST ignore a notification whose method it does not know, and MUST answer a request whose method it does not know with "Method not found".

Version 1 defines one method, `initialize`, which the provider calls. A server sends no requests or notifications of its own.

### `initialize`

The provider speaks first. It sends `initialize` with the protocol version it speaks:

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}
```

The server answers with the version and the Workbench Provider that the token belongs to:

```json
{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"workbenchProvider":{"id":"wprv_01h455vb4pex5vsknk084sn02q","name":"home"}}}
```

| Field | Type | Meaning |
| --- | --- | --- |
| `protocolVersion` | integer | `1`. |
| `workbenchProvider.id` | string | Identifies the Workbench Provider: a [TypeID](https://github.com/jetify-com/typeid) with the prefix `wprv`. |
| `workbenchProvider.name` | string | Its name when the connection initialized. |

The provider is connected once the server has sent this result. A provider SHOULD ignore fields of the result that it does not know.

The server closes a connection that has not initialized within 5 seconds of opening.

A server that does not speak the requested version answers with an error that lists the versions it speaks, then closes the connection:

```json
{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"Unsupported protocol version","data":{"supported":[1]}}}
```

An `initialize` without an integer `protocolVersion` gets "Invalid params" and leaves the connection open. A second `initialize` on a connected connection gets "Invalid Request".

## Errors

| Code | Message | Cause |
| --- | --- | --- |
| `-32700` | Parse error | The message is not JSON. The `id` is `null`. |
| `-32600` | Invalid Request | The message is not a valid request. The `id` is `null` when the server cannot read one. |
| `-32601` | Method not found | The method is unknown. |
| `-32602` | Invalid params | The parameters do not fit the method. |
| `-32603` | Internal error | The receiver failed to handle the request. |
| `-32000` | Unsupported protocol version | See `initialize`. |

An error does not close the connection, except "Unsupported protocol version".

A reply is a message with `result` or `error` and no `method`. A reply is broken when `jsonrpc` is not `"2.0"`, when it has both `result` and `error`, when `id` is not a string or an integer (an error reply MAY use `null`), or when `error` has no integer `code`. A server closes the connection on a broken reply, and ignores any other reply to a request it did not send.

## Keeping the connection open

A server closes a connection on which it has received nothing for 90 seconds. A provider with nothing to say sends WebSocket Ping frames; every 30 seconds is enough. The server answers each with a Pong. A provider MUST also answer the Pings it receives.

## One connection for each provider

A Workbench Provider has one connection. When a second connection initializes, the server closes the first. A connection that has not initialized replaces nothing, and it does not matter which of the provider's tokens each one used.

## Closing

The server closes the connection with one of these codes:

| Close code | Cause | What the provider does |
| --- | --- | --- |
| `1002` | It sent a broken reply, broke the WebSocket protocol or was silent for too long. | Connect again, waiting longer after each failed attempt. |
| `1003` | It sent a binary message. | Fix the provider. |
| `1007` | It sent text that is not valid UTF-8. | Fix the provider. |
| `1009` | It sent a message that is too large. | Fix the provider. |
| `4000` | It did not initialize in time. | Connect again. |
| `4001` | The protocol version is not supported. | Speak a supported version. |
| `4002` | A newer connection replaced this one. | Do not connect again at once: two processes are using the same Workbench Provider. |
| `4003` | The token was revoked, or the Workbench Provider was deleted. | Get a new token. |

A connection can also end with another code or with none, for example when the server restarts or when the network fails. A provider SHOULD then connect again, waiting longer after each failed attempt.
