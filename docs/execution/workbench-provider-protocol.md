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

Version 1 defines `initialize`, which the provider calls, and the methods under [Offers](#offers), [Workbenches](#workbenches) and [Agents](#agents), which the server calls. Notifications go in both directions.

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
| `workbenchProvider.name` | string | Its name when the connection opened. |

The provider is connected once the server has sent this result. A provider SHOULD ignore fields of the result that it does not know.

The server closes a connection that has not initialized within 5 seconds of opening.

A server that does not speak the requested version answers with an error that lists the versions it speaks, then closes the connection:

```json
{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"Unsupported protocol version","data":{"supported":[1]}}}
```

An `initialize` without an integer `protocolVersion` gets "Invalid params" and leaves the connection open. A second `initialize` on a connected connection gets "Invalid Request".

## Offers

An offer is a name, labels and a capacity. Labels are strings, keys and values. The capacity is the number of Workbenches the provider can hold for that offer at once. An offer does not list Harnesses.

### `offers/list`

The server asks what the provider offers:

```json
{"jsonrpc":"2.0","id":3,"method":"offers/list"}
{"jsonrpc":"2.0","id":3,"result":{"offers":[
  {"name":"general","labels":{"os":"linux"},"capacity":4},
  {"name":"audio","labels":{"os":"linux","gpu":"nvidia"},"capacity":1}
]}}
```

The server asks after `initialize` and after each `offers/changed`. The list is not paged.

### `offers/changed`

The provider says when its offers changed. The server then asks `offers/list`:

```json
{"jsonrpc":"2.0","method":"offers/changed"}
```

## Workbenches

`workbenchId` is chosen by the server. A provider treats it as an opaque string.

A Workbench has a `state`: `creating`, `ready` or `failed`. A `failed` Workbench carries a `message`. `reference` is one string that the provider formats to name the underlying thing in its own terms; the server stores and shows it and never reads into it.

### `workbench/create`

The server asks for a Workbench of an offer and names it. The provider answers at once, then reports the Workbench with `workbench/changed` when it is ready or has failed:

```json
{"jsonrpc":"2.0","id":7,"method":"workbench/create","params":{"workbenchId":"wb_01h455vb4pex5vsknk084sn02q","offer":"audio"}}
{"jsonrpc":"2.0","id":7,"result":{}}

{"jsonrpc":"2.0","method":"workbench/changed","params":{"workbench":
  {"workbenchId":"wb_01h455vb4pex5vsknk084sn02q","offer":"audio","state":"ready","reference":"docker:3f2a9c81d0be"}}}
```

`workbench/create` fails for an unknown offer and for an offer with no capacity left. A repeated `workbench/create` for an ID that exists succeeds and creates nothing.

### `workbench/list`

The server asks which Workbenches exist:

```json
{"jsonrpc":"2.0","id":4,"method":"workbench/list"}
{"jsonrpc":"2.0","id":4,"result":{"workbenches":[
  {"workbenchId":"wb_01h455vb4pex5vsknk084sn02q","offer":"audio","state":"ready","reference":"docker:3f2a9c81d0be"}
]}}
```

A destroyed Workbench leaves the list.

### `workbench/destroy`

```json
{"jsonrpc":"2.0","id":9,"method":"workbench/destroy","params":{"workbenchId":"wb_01h455vb4pex5vsknk084sn02q"}}
{"jsonrpc":"2.0","id":9,"result":{}}
```

`workbench/destroy` succeeds for a Workbench the provider doesn't know.

## Agents

An agent is one running instance of a Harness. A Workbench has one agent.

### `agent/start`

The server asks the provider to provide an agent of a Harness for a Workbench:

```json
{"jsonrpc":"2.0","id":8,"method":"agent/start","params":{"workbenchId":"wb_01h455vb4pex5vsknk084sn02q","harness":"claude-code"}}
{"jsonrpc":"2.0","id":8,"result":{}}
```

Whether the agent is a process inside the Workbench or something the provider runs itself is the provider's business. A provider that can't supply the Harness answers with an error. A second `agent/start` for a Workbench whose agent is still running succeeds and starts nothing; for one whose agent has exited it starts a new agent.

### `agent/attach`

The server opens the agent's ACP stream:

```json
{"jsonrpc":"2.0","id":5,"method":"agent/attach","params":{"workbenchId":"wb_01h455vb4pex5vsknk084sn02q","lastReceived":0}}
{"jsonrpc":"2.0","id":5,"result":{"lastReceived":0}}
```

Nothing flows until the server sends `agent/attach`. Each side says the last message number it received: `lastReceived` in the request is the last `client/message` the server received, and in the answer the last `agent/message` the provider received. Each side then sends from the next number. The first attach uses 0.

`agent/attach` fails when a message the server needs is gone or the agent no longer exists. A `lastReceived` greater than the number of messages the provider has sent gets "Invalid params".

### `agent/stop`

The server asks the provider to end a Workbench's agent:

```json
{"jsonrpc":"2.0","id":11,"method":"agent/stop","params":{"workbenchId":"wb_01h455vb4pex5vsknk084sn02q"}}
{"jsonrpc":"2.0","id":11,"result":{}}
```

The provider answers once the agent has ended. `agent/stop` succeeds for a Workbench that has no agent. The Workbench and its files stay, and no `agent/exited` follows. Afterwards `agent/attach` fails with "Unknown agent", and the next `agent/start` starts an agent whose messages are numbered from 1 in both directions.

### `agent/message`, `client/message`

The agent's ACP messages travel as notifications, numbered from 1 in each direction. `agent/message` is a message for the agent, sent by the server. `client/message` is a message for the client, sent by the provider on the agent's behalf. The client is the ACP client: the party that talks to the agent.

```json
{"jsonrpc":"2.0","method":"agent/message","params":{"workbenchId":"wb_…","seq":1,"message":"{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"initialize\",…}"}}
{"jsonrpc":"2.0","method":"client/message","params":{"workbenchId":"wb_…","seq":1,"message":"{\"jsonrpc\":\"2.0\",\"id\":0,\"result\":{…}}"}}
```

`message` is a string the provider doesn't read. A provider ignores an `agent/message` for a Workbench that has no agent. A provider that receives an `agent/message` whose `seq` is not the next one closes the connection, so that the next `agent/attach` brings both sides back in step; a server ignores a `client/message` whose `seq` is not the next one. A provider drops a message whose frame would exceed the size limit, and the message takes no number.

### `agent/exited`

The provider says when the agent ended:

```json
{"jsonrpc":"2.0","method":"agent/exited","params":{"workbenchId":"wb_…","exitCode":0}}
```

`exitCode` is present when the agent was a process that had one.

## After a dropped connection

Workbenches and agents outlive a dropped connection. The provider keeps a bounded amount of undelivered messages. After connecting and `initialize` again, the server sends `offers/list`, `workbench/list`, and `agent/attach` for each agent it keeps.

## Not in the protocol

- Harnesses in offers
- Reading or writing files or running commands in a Workbench
- Model credentials

## Errors

| Code | Message | Cause |
| --- | --- | --- |
| `-32700` | Parse error | The message is not JSON. The `id` is `null`. |
| `-32600` | Invalid Request | The message is not a valid request. The `id` is `null` when the server cannot read one. |
| `-32601` | Method not found | The method is unknown. |
| `-32602` | Invalid params | The parameters do not fit the method. |
| `-32603` | Internal error | The receiver failed to handle the request. |
| `-32000` | Unsupported protocol version | See `initialize`. |
| `-32001` | Unknown offer | `workbench/create` named an offer the provider does not have. |
| `-32002` | No capacity | `workbench/create` named an offer with no capacity left. |
| `-32003` | Unsupported Harness | `agent/start` named a Harness the provider cannot supply. |
| `-32004` | Unknown Workbench | `agent/start`, `agent/stop` or `agent/attach` named a Workbench the provider does not know. |
| `-32005` | Unknown agent | `agent/attach` named a Workbench whose agent no longer exists. |
| `-32006` | Messages gone | `agent/attach` needs a message the provider no longer keeps. |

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
