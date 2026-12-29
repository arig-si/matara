# Workbench Provider protocol, version 1

A Workbench Provider holds one WebSocket connection to a server.
This reference says how to open it, what is sent on it and when it ends.
It is meant to be enough to write a provider.

The words MUST, SHOULD and MAY say what a conforming implementation does.

## Opening the connection

Open a WebSocket ([RFC 6455](https://www.rfc-editor.org/rfc/rfc6455)) over HTTP/1.1 to `/workbench-provider/v1/socket` on the server.
Send the token the server issued to the provider as a bearer token:

```http
GET /workbench-provider/v1/socket HTTP/1.1
Host: server.example
Connection: Upgrade
Upgrade: websocket
Sec-WebSocket-Version: 13
Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==
Authorization: Bearer <token>
```

Use `wss` unless the connection never leaves a trusted network.
The token is a secret.

| Response | Meaning |
| --- | --- |
| `101 Switching Protocols` | The WebSocket is open. |
| `401 Unauthorized` | The token is missing, wrong or revoked, or its Workbench Provider no longer exists. Retrying with the same token does not help. |
| `400 Bad Request` | The token is accepted, but the request is not a valid WebSocket upgrade. |

## Messages

Every message is one [JSON-RPC 2.0](https://www.jsonrpc.org/specification) object.
It is sent in one WebSocket text message of valid UTF-8, at most 8,000,000 bytes.

- A request `id` is a string or an integer.
- `params` is an object, an array, `null` or left out.
- Batches are not supported. A server answers one with "Invalid Request".

A receiver:

- MUST answer a request with a result or an error that carries its `id`.
- MUST answer a request whose method it does not know with "Method not found".
- MUST ignore a notification whose method it does not know.

Version 1 defines these methods:

| Method | Kind | Sent by |
| --- | --- | --- |
| [`initialize`](#initialize) | request | provider |
| [`offers/list`](#offerslist) | request | server |
| [`offers/changed`](#offerschanged) | notification | provider |
| [`workbench/create`](#workbenchcreate) | request | server |
| [`workbench/changed`](#workbenchcreate) | notification | provider |
| [`workbench/list`](#workbenchlist) | request | server |
| [`workbench/destroy`](#workbenchdestroy) | request | server |
| [`workbench/exec`](#workbenchexec) | request | server |
| [`file/write`](#filewrite) | request | server |
| [`file/read`](#fileread) | request | server |
| [`agent/start`](#agentstart) | request | server |
| [`agent/attach`](#agentattach) | request | server |
| [`agent/stop`](#agentstop) | request | server |
| [`agent/message`](#agentmessage-clientmessage) | notification | server |
| [`client/message`](#agentmessage-clientmessage) | notification | provider |
| [`messages/ack`](#messagesack) | notification | both |
| [`agent/exited`](#agentexited) | notification | provider |

### `initialize`

| | |
| --- | --- |
| Direction | provider to server, first message on the connection |
| Params | `protocolVersion`: integer, the version the provider speaks |
| Result | `protocolVersion` and `workbenchProvider` |
| Errors | "Unsupported protocol version", "Invalid params", "Invalid Request" |

The provider sends `initialize` with the protocol version it speaks:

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

Rules:

- The provider is connected once the server has sent this result.
- A provider SHOULD ignore fields of the result that it does not know.
- The server closes a connection that has not initialized within 5 seconds of opening.
- A second `initialize` on a connected connection gets "Invalid Request".
- An `initialize` without an integer `protocolVersion` gets "Invalid params" and leaves the connection open.

A server that does not speak the requested version answers with an error that lists the versions it speaks.
Then it closes the connection:

```json
{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"Unsupported protocol version","data":{"supported":[1]}}}
```

## Offers

An offer is a name, labels and a capacity.

- Labels are strings: keys and values.
- The capacity is the number of Workbenches the provider can hold for that offer at once.
- An offer does not list Harnesses.

### `offers/list`

| | |
| --- | --- |
| Direction | server to provider |
| Params | none |
| Result | `offers`: a list of offers, each with `name`, `labels` and `capacity` |
| Errors | none of its own |

The server asks what the provider offers:

```json
{"jsonrpc":"2.0","id":3,"method":"offers/list"}
{"jsonrpc":"2.0","id":3,"result":{"offers":[
  {"name":"matara-workbench","labels":{"os":"linux"},"capacity":4},
  {"name":"audio","labels":{"os":"linux","gpu":"nvidia"},"capacity":1}
]}}
```

Rules:

- The server asks after `initialize`.
- The server asks after each `offers/changed`.
- The list is not paged.

### `offers/changed`

| | |
| --- | --- |
| Direction | provider to server, notification |
| Params | none |

The provider says when its offers changed.
The server then asks `offers/list`:

```json
{"jsonrpc":"2.0","method":"offers/changed"}
```

## Workbenches

`workbenchId` is chosen by the server.
A provider treats it as an opaque string.

A Workbench has these fields:

| Field | Meaning |
| --- | --- |
| `workbenchId` | The ID the server chose. |
| `offer` | The name of the offer it was created on. |
| `state` | `creating`, `ready` or `failed`. |
| `message` | Carried by a `failed` Workbench. |
| `reference` | One string that the provider formats to name the underlying thing in its own terms. The server stores and shows it and never reads into it. |

### `workbench/create`

| | |
| --- | --- |
| Direction | server to provider |
| Params | `workbenchId`: string; `offer`: string, an offer name; `accessToken`: string |
| Result | `{}`, at once |
| Errors | "Unknown offer", "No capacity" |

The server asks for a Workbench of an offer and names it.
The provider answers at once.
Then it reports the Workbench with `workbench/changed` when it is ready or has failed:

```json
{"jsonrpc":"2.0","id":7,"method":"workbench/create","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "offer":"audio",
  "accessToken":"pq3x…"}}
{"jsonrpc":"2.0","id":7,"result":{}}

{"jsonrpc":"2.0","method":"workbench/changed","params":{"workbench":
  {"workbenchId":"wb_01h455vb4pex5vsknk084sn02q","offer":"audio","state":"ready","reference":"docker:3f2a9c81d0be"}}}
```

Rules:

- `workbench/create` fails for an unknown offer.
- `workbench/create` fails for an offer with no capacity left.
- A repeated `workbench/create` for an ID that exists succeeds and creates nothing.

`accessToken` is what anything working in this Workbench uses to call the server, as its Worker.
It works until the Workbench is destroyed.

- Every process in the Workbench MUST have two environment variables: `MATARA_URL`, the server's HTTP address as the Workbench reaches it, without a path or a trailing slash, and `MATARA_TOKEN`, the `accessToken`.
- A provider MUST NOT log `accessToken`.

`workbench/changed` is a notification from the provider.
Its param `workbench` is the Workbench, with the fields above.

### `workbench/list`

| | |
| --- | --- |
| Direction | server to provider |
| Params | none |
| Result | `workbenches`: a list of Workbenches |
| Errors | none of its own |

The server asks which Workbenches exist:

```json
{"jsonrpc":"2.0","id":4,"method":"workbench/list"}
{"jsonrpc":"2.0","id":4,"result":{"workbenches":[
  {"workbenchId":"wb_01h455vb4pex5vsknk084sn02q","offer":"audio","state":"ready","reference":"docker:3f2a9c81d0be"}
]}}
```

A destroyed Workbench leaves the list.

### `workbench/destroy`

| | |
| --- | --- |
| Direction | server to provider |
| Params | `workbenchId`: string |
| Result | `{}` |
| Errors | none of its own |

```json
{"jsonrpc":"2.0","id":9,"method":"workbench/destroy","params":{"workbenchId":"wb_01h455vb4pex5vsknk084sn02q"}}
{"jsonrpc":"2.0","id":9,"result":{}}
```

`workbench/destroy` succeeds for a Workbench the provider doesn't know.

### `workbench/exec`

| | |
| --- | --- |
| Direction | server to provider |
| Params | `workbenchId`: string; `command`: list of strings; `stdin`: string, optional; `env`: object of strings, optional; `timeoutMs`: integer, 1 to 3,600,000 |
| Result | `exitCode`: integer; `stdout`, `stderr`: strings; `truncated`: boolean |
| Errors | "Unknown Workbench", "Command timed out", "Invalid params", "Internal error" |

The server asks the provider to run a command in a ready Workbench:

```json
{"jsonrpc":"2.0","id":12,"method":"workbench/exec","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "command":["sh","-s"],
  "stdin":"set -e\napt-get install -y ripgrep\n",
  "env":{"DEBIAN_FRONTEND":"noninteractive"},
  "timeoutMs":600000}}
{"jsonrpc":"2.0","id":12,"result":{"exitCode":0,"stdout":"…","stderr":"","truncated":false}}
```

Rules:

- A Workbench that is not ready gets "Internal error".
- The provider answers when the command has ended. A non-zero `exitCode` is a result, not an error.
- The command runs as the same user, with the same home and in the same folder as the agent, so what it leaves on disk is what the agent finds.
- `stdout` and `stderr` each keep their last 1,000,000 bytes; `truncated` says that something was cut.
- A provider replaces bytes that are not UTF-8 with U+FFFD.
- When the answer would exceed the size limit of a message, a provider cuts more from the start of `stdout` and `stderr`, and `truncated` is `true`.
- After `timeoutMs` the provider ends the command and answers "Command timed out".
- If the connection closes before the answer, the answer is lost: the server cannot tell whether the command finished.
- A provider MUST NOT log `stdin` or `env`.

### `file/write`

| | |
| --- | --- |
| Direction | server to provider |
| Params | `workbenchId`: string; `path`: string; `from`: string, an `http` or `https` URL; `timeoutMs`: integer, 1 to 3,600,000 |
| Result | `{}`, once the file is written |
| Errors | "Unknown Workbench", "Transfer failed", "Invalid params", "Internal error" |

The server asks the provider to put a file into a ready Workbench.
The provider sends a `GET` request to `from` itself and writes the body of the answer to `path`:

```json
{"jsonrpc":"2.0","id":13,"method":"file/write","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "path":"images/cat.png",
  "from":"https://files.example/cat.png?signature=5f2b",
  "timeoutMs":600000}}
{"jsonrpc":"2.0","id":13,"result":{}}
```

Rules:

- A Workbench that is not ready gets "Internal error".
- `path` is absolute, or relative to the folder the agent works in. The provider creates missing parent folders and replaces an existing file.
- The file belongs to the user the agent runs as.
- The file appears at `path` whole or not at all.
- When the file cannot be fetched or written, or `timeoutMs` has passed, the provider answers "Transfer failed". Its `data` is a string that says why, without the URL.
- If the connection closes before the answer, the answer is lost. The server MAY send the request again.
- A provider MUST NOT send its token to `from`.
- A provider MUST NOT log `from`: the URL may be a secret.

### `file/read`

| | |
| --- | --- |
| Direction | server to provider |
| Params | `workbenchId`: string; `path`: string; `to`: string, an `http` or `https` URL; `timeoutMs`: integer, 1 to 3,600,000 |
| Result | `bytes`: integer, the size of the file, once it is sent |
| Errors | "Unknown Workbench", "Transfer failed", "Invalid params", "Internal error" |

The server asks the provider for a file of a ready Workbench.
The provider sends the file at `path` in a `PUT` request to `to` itself:

```json
{"jsonrpc":"2.0","id":14,"method":"file/read","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "path":"candidates/a.jpg",
  "to":"https://files.example/a.jpg?signature=91c4",
  "timeoutMs":120000}}
{"jsonrpc":"2.0","id":14,"result":{"bytes":48213}}
```

Rules:

- A Workbench that is not ready gets "Internal error".
- `path` is absolute, or relative to the folder the agent works in.
- The request carries the file's size in `Content-Length`.
- When the file cannot be read or sent, `to` answers anything but success, or `timeoutMs` has passed, the provider answers "Transfer failed". Its `data` is a string that says why, without the URL.
- If the connection closes before the answer, the answer is lost. The server MAY send the request again.
- A provider MUST NOT send its token to `to`.
- A provider MUST NOT log `to`: the URL may be a secret.

## Agents

An agent is one running instance of a Harness.
A Workbench has one agent.

### `agent/start`

| | |
| --- | --- |
| Direction | server to provider |
| Params | `workbenchId`: string; `harness`: string, the Harness's name; `inference`: object, optional |
| Result | `{}` |
| Errors | "Unsupported Harness", "Unknown Workbench", "Invalid params" |

The server asks the provider to provide an agent of a Harness for a Workbench:

```json
{"jsonrpc":"2.0","id":8,"method":"agent/start","params":{"workbenchId":"wb_01h455vb4pex5vsknk084sn02q","harness":"claude-code"}}
{"jsonrpc":"2.0","id":8,"result":{}}
```

With `inference` the server says where the agent finds its model, when an Extension gives it one:

```json
{"jsonrpc":"2.0","id":9,"method":"agent/start","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "harness":"ducktory",
  "inference":{
    "path":"/ext/com.example.models/v1",
    "api":"responses",
    "key":"wi_01mah05gpkee09sd7rv8rt9rg5.5f2b9c",
    "model":{"id":"gpt-6-luna","input":0.1,"output":0.5,"cachedRead":0.01,"cachedWrite":0.125,"contextWindow":272000}}}}
{"jsonrpc":"2.0","id":9,"result":{}}
```

| Field | Meaning |
| --- | --- |
| `path` | The base path of the model API at the server the provider is connected to. |
| `api` | The API spoken there: `responses` or `chat`, for the Responses and the Chat Completions API of OpenAI. |
| `key` | The agent sends it as `Authorization: Bearer <key>`. It is a secret. |
| `model` | The one model the agent uses: its `id`, prices in USD per million tokens (`input`, `output`, `cachedRead`, `cachedWrite`) and `contextWindow` in tokens. All but `id` may be left out. |

Rules:

- Whether the agent is a process inside the Workbench or something the provider runs itself is the provider's business.
- A provider that can't supply the Harness answers with an error.
- `inference` takes the place of a model the provider has configured. A provider that can't give it to the Harness answers "Unsupported Harness".
- A second `agent/start` for a Workbench whose agent is still running succeeds and starts nothing.
- An `agent/start` for a Workbench whose agent has exited starts a new agent.

### `agent/attach`

| | |
| --- | --- |
| Direction | server to provider |
| Params | `workbenchId`: string; `lastReceived`: integer, the last `client/message` the server received |
| Result | `lastReceived`: integer, the last `agent/message` the provider received |
| Errors | "Unknown Workbench", "Unknown agent", "Messages gone", "Invalid params" |

The server opens the agent's ACP stream:

```json
{"jsonrpc":"2.0","id":5,"method":"agent/attach","params":{"workbenchId":"wb_01h455vb4pex5vsknk084sn02q","lastReceived":0}}
{"jsonrpc":"2.0","id":5,"result":{"lastReceived":0}}
```

Rules:

- Nothing flows until the server sends `agent/attach`.
- Each side says the last message number it received.
- Each side then sends from the next number.
- The first attach uses 0.
- `agent/attach` fails when a message the server needs is gone.
- `agent/attach` fails when the agent no longer exists.
- A `lastReceived` greater than the number of messages the provider has sent gets "Invalid params".

### `agent/stop`

| | |
| --- | --- |
| Direction | server to provider |
| Params | `workbenchId`: string |
| Result | `{}`, once the agent has ended |
| Errors | "Unknown Workbench" |

The server asks the provider to end a Workbench's agent:

```json
{"jsonrpc":"2.0","id":11,"method":"agent/stop","params":{"workbenchId":"wb_01h455vb4pex5vsknk084sn02q"}}
{"jsonrpc":"2.0","id":11,"result":{}}
```

Rules:

- The provider answers once the agent has ended.
- `agent/stop` succeeds for a Workbench that has no agent.
- The Workbench and its files stay.
- No `agent/exited` follows.
- Afterwards `agent/attach` fails with "Unknown agent".
- The next `agent/start` starts an agent whose messages are numbered from 1 in both directions.

### `agent/message`, `client/message`

| | `agent/message` | `client/message` |
| --- | --- | --- |
| Direction | server to provider, notification | provider to server, notification |
| For | the agent | the client |
| Params | `workbenchId`, `seq`, `message` | `workbenchId`, `seq`, `message` |

The agent's ACP messages travel as notifications.
They are numbered from 1 in each direction.

- `agent/message` is a message for the agent, sent by the server.
- `client/message` is a message for the client, sent by the provider on the agent's behalf.
- The client is the ACP client: the party that talks to the agent.

```json
{"jsonrpc":"2.0","method":"agent/message","params":{"workbenchId":"wb_…","seq":1,"message":"{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"initialize\",…}"}}
{"jsonrpc":"2.0","method":"client/message","params":{"workbenchId":"wb_…","seq":1,"message":"{\"jsonrpc\":\"2.0\",\"id\":0,\"result\":{…}}"}}
```

Rules:

- `message` is a string the provider doesn't read.
- A provider ignores an `agent/message` for a Workbench that has no agent.
- A provider that receives an `agent/message` whose `seq` is not the next one closes the connection, so that the next `agent/attach` brings both sides back in step.
- A server ignores a `client/message` whose `seq` is not the next one.
- A provider drops a message whose frame would exceed the size limit, and the message takes no number.

### `messages/ack`

| | |
| --- | --- |
| Direction | either side, notification |
| Params | `workbenchId`: string; `lastReceived`: integer, the number of the last message the sender received from the other side for this agent, 0 if none |

An endpoint says which messages it received, so that the other side can drop what it kept.
It means the same as `lastReceived` in `agent/attach`.

```json
{"jsonrpc":"2.0","method":"messages/ack","params":{"workbenchId":"wb_…","lastReceived":7}}
```

Rules:

- The receiver may drop the messages it kept up to `lastReceived`.
- A `lastReceived` higher than the number of messages the receiver sent is ignored.
- An endpoint acknowledges within a few seconds of receiving a message. It need not acknowledge each message.
- An endpoint acknowledges only what it will not ask for again after a restart.

### `agent/exited`

| | |
| --- | --- |
| Direction | provider to server, notification |
| Params | `workbenchId`: string; `exitCode`: integer, present when the agent was a process that had one |

The provider says when the agent ended:

```json
{"jsonrpc":"2.0","method":"agent/exited","params":{"workbenchId":"wb_…","exitCode":0}}
```

## After a dropped connection

Workbenches and agents outlive a dropped connection.
The provider keeps a bounded amount of undelivered messages, and drops the ones the server confirms with `messages/ack`.

After connecting and `initialize` again, the server sends:

- `offers/list`
- `workbench/list`
- `agent/attach` for each agent it keeps

## Not in the protocol

- Harnesses in offers
- Reading a file out of a Workbench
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
| `-32004` | Unknown Workbench | `workbench/exec`, `file/write`, `file/read`, `agent/start`, `agent/stop` or `agent/attach` named a Workbench the provider does not know. |
| `-32005` | Unknown agent | `agent/attach` named a Workbench whose agent no longer exists. |
| `-32006` | Messages gone | `agent/attach` needs a message the provider no longer keeps. |
| `-32007` | Command timed out | The command of a `workbench/exec` ran longer than its `timeoutMs`. |
| `-32008` | Transfer failed | The file of a `file/write` could not be fetched or written in time, or the file of a `file/read` could not be read or sent in time. `data` says why. |

An error does not close the connection, except "Unsupported protocol version".

### Broken replies

A reply is a message with `result` or `error` and no `method`.
A reply is broken when:

- `jsonrpc` is not `"2.0"`.
- It has both `result` and `error`.
- `id` is not a string or an integer. An error reply MAY use `null`.
- `error` has no integer `code`.

A server closes the connection on a broken reply.
It ignores any other reply to a request it did not send.

## Keeping the connection open

- A server closes a connection on which it has received nothing for 90 seconds.
- A provider with nothing to say sends WebSocket Ping frames. Every 30 seconds is enough.
- The server answers each Ping with a Pong.
- A provider MUST also answer the Pings it receives.

## One connection for each provider

A Workbench Provider has one connection.

- When a second connection initializes, the server closes the first.
- A connection that has not initialized replaces nothing.
- It does not matter which of the provider's tokens each connection used.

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

A connection can also end with another code or with none, for example when the server restarts or when the network fails.
A provider SHOULD then connect again, waiting longer after each failed attempt.
