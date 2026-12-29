# Extension protocol, version 1

Matara holds one WebSocket connection to each registered Extension.
This reference says how it is opened, what is sent on it and when it ends,
and how a user's browser reaches the Extension's [HTTP routes](#extension-routes) through Matara.
It is meant to be enough to write an Extension.

The words MUST, SHOULD and MAY say what a conforming implementation does.

## Registration

An Owner registers an Extension with `PUT /rest/v1/extensions/:identifier`:

```json
{"title":"GitHub","websocket_url":"wss://github-extension.internal:4000/matara","enabled":true}
```

`title` is the name Matara shows for the Extension, at most 200 characters.
`handle` is what the names of the Extension's [tools](#tools) and [Media Models](#media-models) start with for agents: 1 to 32 lowercase letters, digits or underscores.
When it is left out, Matara makes it from the `title`: lowercase, with an underscore for every character that is not a letter from `a` to `z` or a digit, cut at 32 characters. `Grok` gives `grok` and `TypeSafe AI` gives `typesafe_ai`.
No two Extensions have the same handle: a registration whose handle another Extension has is refused, and the error says so.
`websocket_url` is the address Matara connects to, `ws://` or `wss://` with a host.
`enabled` is a boolean and `true` when left out.
The response carries a key, returned only this once.
The key is a secret.

Registering the same identifier again replaces the key, the `title`, the `websocket_url` and `enabled`.
It keeps the `handle` the Extension has, also when the `title` changes or another `handle` is given. An Extension that has none gets one then, as on a first registration.
Matara then closes the open connection and connects anew.
Deleting an Extension closes its connection and deletes its [timers](#timers) and [storage](#storage).
Registering it again and disabling it keep both.

### Disabling an Extension

An Owner turns an Extension off and on with its switch on the [Settings page](#settings-page), or with `PATCH /rest/v1/extensions/:identifier`:

```json
{"enabled":false}
```

It changes nothing else: the key, the `title` and the `websocket_url` stay.

While an Extension is disabled:

- Matara does not connect to it, and closes an open connection.
- It does not count for [health](#health).
- Its Extension Hooks are not called and it gets no Extension Events.
- A Station that declares it fails Setup.
- Its [timers](#timers) are kept and not sent. They are sent once it is enabled again, and the hour of resends does not run meanwhile.

An Extension registered before Matara connected to Extensions is disabled and has an empty `websocket_url`.
It cannot be enabled with `PATCH`. Registering it again with its `websocket_url` enables it.

## Opening the connection

Matara opens the connection and the Extension listens.
An Extension does not open connections to Matara.

Matara opens a WebSocket ([RFC 6455](https://www.rfc-editor.org/rfc/rfc6455)) over HTTP/1.1 to the `websocket_url`, with the key as a bearer token:

```http
GET /matara HTTP/1.1
Host: github-extension.internal:4000
Connection: Upgrade
Upgrade: websocket
Sec-WebSocket-Version: 13
Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==
Authorization: Bearer <key>
```

The Extension MUST refuse a wrong key with `401 Unauthorized`.
Use `wss` unless the connection never leaves a trusted network.

Matara connects to every enabled Extension when it starts and when one is registered or enabled.
When a connection is lost or cannot be made, Matara tries again for as long as the Extension is registered: at once, then after 0.5 seconds, doubling each time up to 30 seconds, then every 30 seconds.
The waits start over once a connection has stayed up for 30 seconds after `initialize` was answered.

## Messages

Every message is one [JSON-RPC 2.0](https://www.jsonrpc.org/specification) object.
It is sent in one WebSocket text message of valid UTF-8, at most 8,000,000 bytes.

- A request `id` is a string or an integer.
- `params` is an object, an array, `null` or left out.
- Batches are not supported. A batch is answered with "Invalid Request".

A receiver:

- MUST answer a request with a result or an error that carries its `id`.
- MUST answer a request whose method it does not know with "Method not found".
- MUST ignore a notification whose method it does not know.

Matara may handle requests at the same time, so an Extension waits for the answer before sending a request that depends on it.

Version 1 defines these methods:

| Method | Kind | Sent by |
| --- | --- | --- |
| [`initialize`](#initialize) | request | Matara |
| [`workbench/prepare`](#workbenchprepare) | request, an Extension Hook | Matara |
| [`workbench/exec`](#workbenchexec) | request | Extension |
| [`file/write`](#filewrite) | request | Extension |
| [`file/read`](#fileread) | request | Extension |
| [`file/upload`](#fileupload) | request | Extension |
| [`mediaModel/list`](#mediamodellist) | request | Matara |
| [`mediaModel/get`](#mediamodelget) | request | Matara |
| [`media/generate`](#mediagenerate) | request | Matara |
| [`webProvider/list`](#webproviderlist) | request | Matara |
| [`web/search`](#websearch) | request | Matara |
| [`web/fetch`](#webfetch) | request | Matara |
| [`decisionProvider/list`](#decisionproviderlist) | request | Matara |
| [`decision/decide`](#decisiondecide) | request | Matara |
| [`tool/list`](#toollist) | request | Matara |
| [`tool/call`](#toolcall) | request | Matara |
| [`inference/get`](#inferenceget) | request | Matara |
| [`workItem/get`](#workitemget) | request | Extension |
| [`workbench/destroyed`](#workbenchdestroyed) | notification, an Extension Event | Matara |
| [`timer/create`](#timercreate) | request | Extension |
| [`timer/fired`](#timerfired) | request | Matara |
| [`timer/cancel`](#timercancel) | request | Extension |
| [`storage/set`](#storageset) | request | Extension |
| [`storage/get`](#storageget) | request | Extension |
| [`storage/delete`](#storagedelete) | request | Extension |
| [`storage/list`](#storagelist) | request | Extension |

### `initialize`

| | |
| --- | --- |
| Direction | Matara to Extension, first message on the connection |
| Params | `protocolVersion`: integer; `extension.identifier`: string |
| Result | `protocolVersion`, `hooks`, and optionally `events`, `dependsOn`, `ui`, `routes`, `mediaModels`, `webProviders`, `decisionProviders` and `tools` |
| Errors | "Unsupported protocol version" |

Matara sends `initialize` on every connection.
The Extension says what it wants in its answer:

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{
  "protocolVersion":1,
  "extension":{"identifier":"com.example.clone"}}}
{"jsonrpc":"2.0","id":1,"result":{
  "protocolVersion":1,
  "hooks":["workbench/prepare"],
  "events":["workbench/destroyed"],
  "dependsOn":["si.arig.matara.github"],
  "ui":{"settings":"/settings"}}}
```

| Field | Meaning |
| --- | --- |
| `extension.identifier` | The identifier this Extension is registered under on this instance. |
| `hooks` | The Extension Hooks this Extension wants to be called for. May be empty. |
| `events` | The Extension Events this Extension wants to be told. May be empty or left out. |
| `dependsOn` | Identifiers of Extensions whose answer to an Extension Hook must come before this one is called. May be empty or left out. |
| `routes` | What Matara should know about some of the [Extension Routes](#extension-routes), see [Public routes](#public-routes). May be empty or left out. |
| `mediaModels` | `true` when this Extension offers [Media Models](#media-models) to agents. `false` when left out. |
| `webProviders` | `true` when this Extension offers [Web Providers](#web-providers) to agents. `false` when left out. |
| `tools` | `true` when this Extension brings [tools](#tools) of its own to agents. `false` when left out. |
| `ui.settings` | The [path](#paths) from which Matara fetches the Extension's Settings card. There is no card when left out. |

The Extension Hook Matara knows is [`workbench/prepare`](#workbenchprepare) and the Extension Event is [`workbench/destroyed`](#workbenchdestroyed).

Rules:

- An Extension that does not speak the version answers with an error that lists the versions it speaks:
  `{"code":-32000,"message":"Unsupported protocol version","data":{"supported":[2]}}`.
- An Extension Hook or Extension Event name Matara does not know is a fault of that Extension (see [Health](#health)).
- Matara closes the connection when `initialize` is not answered within 5 seconds, when it is answered with an error, or when the result does not fit the table above.

Rules for `dependsOn`:

- It covers every Extension Hook of the Extension.
- Extensions with no dependency between them are ordered by their identifiers.
- A dependency that is not registered on the instance, one that is disabled, or one that closes a cycle, is a fault. Matara keeps the connection.

#### Media Models

A Media Model makes images, videos, audio or 3D models for agents, and each has an input of its own.
While an Extension with `"mediaModels":true` is connected, every agent has three tools:

| Tool | What Matara asks the Extension |
| --- | --- |
| `list_media_models` | [`mediaModel/list`](#mediamodellist), of every such Extension |
| `get_media_model` | [`mediaModel/get`](#mediamodelget) |
| `generate_media` | [`media/generate`](#mediagenerate) |

Agents name a model by the Extension's `handle`, a slash and the model's name, such as `studio/kling-video/v3/pro`.
The Extension is sent only the name.
The Media Models of an Extension without a `handle` are not offered.

#### Web Providers

A Web Provider searches the web, reads web pages or does both.
Matara asks the Extensions with `"webProviders":true` what they have with [`webProvider/list`](#webproviderlist), and names them to agents in the descriptions of two tools:

| Tool | What Matara asks the Extension |
| --- | --- |
| `web_search` | [`web/search`](#websearch) |
| `web_fetch` | [`web/fetch`](#webfetch) |

Agents name a provider by its plain name, such as `grok`, and never the Extension.
When two Extensions offer a provider of the same name for the same tool, Matara uses the one whose identifier comes first.

When the agent names no provider, Matara asks the first one by name.
If that one fails, Matara asks the next, and `web_search` tells the agent the `message` of each failure.
When the agent names one, no other is asked.

Every agent has both tools, also when no Extension has a provider for them.
A call then tells the agent that none is available on this installation, and that it can report this if it cannot complete its Work Item without one.

#### Decision Providers

A Decision Provider is a decision model: it takes some state and typed questions about it, and answers each question with a typed judgment.
Matara asks the Extensions with `"decisionProviders":true` what they have with [`decisionProvider/list`](#decisionproviderlist), and names them to agents in the description of the tool `decide`, each with what it accepts, such as `jev (images)`.
A call of `decide` becomes one [`decision/decide`](#decisiondecide).

Agents name a provider by its plain name, such as `jev`, and never the Extension.
When two Extensions offer a provider of the same name, Matara uses the one whose identifier comes first.

When the agent names no provider, Matara asks the first one by name.
Matara never asks a second provider: two can judge the same thing differently, so the agent is told the `message` of the failure.

Every agent has the tool, also when no Extension has a provider for it.
A call then tells the agent that none is available on this installation, and that it can report this if it cannot complete its Work Item without one.

#### Tools

An Extension with `"tools":true` brings tools of its own to agents, beside the tools Matara owns.
Matara asks each such Extension what it has with [`tool/list`](#toollist), and offers every agent each tool with the Extension's `description` and `inputSchema` as they are.

The agent sees a tool under the Extension's `handle`, two underscores and the tool's `name`: `x_search` of the Extension `grok` is `grok__x_search`.
The Extension says and receives only `x_search`.

A tool is offered only while its Extension lists it. An Extension that lists none adds nothing.
When the agent calls one, Matara asks the Extension with [`tool/call`](#toolcall).

### `workbench/prepare`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `workbenchId`, `workItemId`, `workOrderId`: string; `floor`: object; `revision`: object; `station`, `harness`: string; `configuration`: object |
| Result | `{}` |
| Errors | Any; its `message` is shown to the user |

Matara asks the Extension to prepare a new Workbench and waits.
The call is part of Setup, what happens to a Workbench between its provider reporting it ready and its agent starting.

```json
{"jsonrpc":"2.0","id":40,"method":"workbench/prepare","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "workItemId":"wi_01mah05gpkee09sd7rv8rt9rg5",
  "workOrderId":"wo_01mah05gpkfdq9ka5tyg1zdbk8",
  "floor":{"id":"flr_01mah05gpkee09sd7rv8rt9rg5","name":"Story Room"},
  "revision":{"id":"rev_01mah05gpkfdq9ka5tyg1zdbk8","number":2},
  "station":"story-writer",
  "harness":"claude-code",
  "configuration":{"repositories":["arig-si/matara"],"permissions":{"contents":"write"}}}}
{"jsonrpc":"2.0","id":40,"result":{}}
```

| Field | Meaning |
| --- | --- |
| `floor` | The Floor's `id` and `name`. |
| `revision` | The Revision's `id` and `number`. |
| `station` | The Station's name. |
| `harness` | The Harness the agent runs. |
| `configuration` | The Station's `extensions.<identifier>` value as written, or `{}` when the Station has none. |

Rules:

- An Extension with nothing to do answers `{}`.
- The Extension MAY send [`workbench/exec`](#workbenchexec) for this Workbench before it answers.
- Extensions are called one at a time, those they depend on first, and before the Station's `setup` script.
- Matara waits up to 60 minutes.
- An error answer, or no answer in time, fails Setup: the Work Item gets a `setup_failed` Blocker, the Workbench is destroyed and no further Extension is called.
- It is called once for a Workbench. After a failed Setup the next call names a new Workbench.
- If Extensions stop being [healthy](#health) during Setup, also because of another Extension or one that already answered, Setup has not failed: Matara destroys the Workbench and starts over on a new one, once Extensions are healthy.
- An Extension whose connection drops while it prepares does not get endless tries. The third time in a row for one Work Item, the Work Item gets a `setup_failed` Blocker instead. Other reasons to start over are not counted, and the count ends when Setup finishes.
- A Station may declare only registered, enabled Extensions. When one it declares is not registered or is disabled as Setup would start, the Work Item gets a `setup_failed` Blocker, and no Extension is called and no command runs. A declared Extension that did not ask for `workbench/prepare` is skipped.

### `workbench/exec`

| | |
| --- | --- |
| Direction | Extension to Matara |
| Params | `workbenchId`: string; `command`: list of strings; `stdin`: string, optional; `env`: object of strings, optional; `timeoutMs`: integer, 1 to 3,600,000, optional, 120,000 when left out |
| Result | `exitCode`: integer; `stdout`, `stderr`: strings; `truncated`: boolean |
| Errors | "Unknown Workbench", "Workbench unavailable", "Command timed out", "Invalid params", "Internal error" |

Runs a command in a Workbench.
Matara passes it to the Workbench's provider, and the params and the result mean what they do in the [Workbench Provider protocol](workbench-provider-protocol.md#workbenchexec).

```json
{"jsonrpc":"2.0","id":12,"method":"workbench/exec","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "command":["sh","-s"],
  "stdin":"set -e\ngh auth setup-git\n",
  "timeoutMs":600000}}
{"jsonrpc":"2.0","id":12,"result":{"exitCode":0,"stdout":"","stderr":"","truncated":false}}
```

Rules:

- It is allowed for any ready Workbench, not only during `workbench/prepare`.
- A Workbench that was destroyed, or never existed, gets "Unknown Workbench". An Extension that comes back to a Workbench later MUST expect this.
- A Workbench that is not ready, or whose provider is not connected, gets "Workbench unavailable".
- A non-zero `exitCode` is a result, not an error.

### `file/write`

| | |
| --- | --- |
| Direction | Extension to Matara |
| Params | `workbenchId`: string; `path`: string; `from`: string, an `https` URL or the `from` of [`file/upload`](#fileupload); `timeoutMs`: integer, 1 to 3,600,000, optional, 120,000 when left out |
| Result | `{}`, once the file is written |
| Errors | "Unknown Workbench", "Workbench unavailable", "Transfer failed", "Invalid params", "Internal error" |

Puts a file into a Workbench.
Matara passes the request to the Workbench's provider, which fetches `from` itself. The params mean what they do in the [Workbench Provider protocol](workbench-provider-protocol.md#filewrite).

```json
{"jsonrpc":"2.0","id":13,"method":"file/write","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "path":"images/cat.png",
  "from":"https://files.example/cat.png?signature=5f2b"}}
{"jsonrpc":"2.0","id":13,"result":{}}
```

Rules:

- `from` must be reachable from the machine the provider runs on.
- The `from` of [`file/upload`](#fileupload) is accepted whatever its scheme. Any other `from` that is not `https` gets "Invalid params".
- The rules of [`workbench/exec`](#workbenchexec) for which Workbenches it is allowed hold here too.
- "Transfer failed" carries a string in `data` that says why.

### `file/read`

| | |
| --- | --- |
| Direction | Extension to Matara |
| Params | `workbenchId`: string; `path`: string |
| Result | `url`: string, a URL; `bytes`: integer |
| Errors | "Unknown Workbench", "Workbench unavailable", "Transfer failed", "Invalid params", "Internal error" |

Reads a file out of a Workbench.
Matara has the Workbench's provider send the file to Matara's object storage, and answers where the Extension fetches it from:

```json
{"jsonrpc":"2.0","id":14,"method":"file/read","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "path":"candidates/a.jpg"}}
{"jsonrpc":"2.0","id":14,"result":{
  "url":"https://storage.example/matara/exchange/wb_01h455vb4pex5vsknk084sn02q/Zm9v?X-Amz-Signature=5f2b",
  "bytes":48213}}
```

| Field | Meaning |
| --- | --- |
| `path` | Absolute, or relative to the folder the agent works in. |
| `url` | Answers a `GET` request with the file, for an hour. |
| `bytes` | The size of the file. |

Rules:

- The rules of [`workbench/exec`](#workbenchexec) for which Workbenches it is allowed hold here too.
- Matara waits up to 2 minutes for the provider.
- "Transfer failed" carries a string in `data` that says why. A Matara without object storage answers it too.
- An Extension MUST NOT log `url`: it is a secret.

### `file/upload`

| | |
| --- | --- |
| Direction | Extension to Matara |
| Params | `workbenchId`: string |
| Result | `to`, `from`: strings, URLs |
| Errors | "Unknown Workbench", "Workbench unavailable", "Transfer failed", "Invalid params" |

Gives an Extension a place in Matara's object storage for a file it has no URL for.
The Extension sends the file in a `PUT` request to `to`, then puts it into the Workbench with [`file/write`](#filewrite) and `from`:

```json
{"jsonrpc":"2.0","id":15,"method":"file/upload","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q"}}
{"jsonrpc":"2.0","id":15,"result":{
  "to":"https://storage.example/matara/exchange/wb_01h455vb4pex5vsknk084sn02q/YmFy?X-Amz-Signature=91c4",
  "from":"https://storage.example/matara/exchange/wb_01h455vb4pex5vsknk084sn02q/YmFy?X-Amz-Signature=0a7e"}}
```

Rules:

- The rules of [`workbench/exec`](#workbenchexec) for which Workbenches it is allowed hold here too.
- `to` and `from` work for an hour. Matara deletes the file after that, or once the Workbench is destroyed.
- A Matara without object storage answers "Transfer failed".
- An Extension MUST NOT log `to` or `from`: they are secrets.

### `mediaModel/list`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `kind`: `image`, `video`, `audio` or `3d`, optional; `query`, `cursor`: string, optional |
| Result | `models`: list of objects; `nextCursor`: string, optional |
| Errors | Any; its `message` is shown to the agent |

An agent looks for a Media Model:

```json
{"jsonrpc":"2.0","id":41,"method":"mediaModel/list","params":{
  "kind":"video","query":"several shots with sound"}}
{"jsonrpc":"2.0","id":41,"result":{
  "models":[
    {"name":"kling-video/v3/pro","kind":"video",
     "description":"Video from a start picture, with several shots and sound."}],
  "nextCursor":"p2"}}
```

| Field | Meaning |
| --- | --- |
| `kind` | Only models that make this. All when left out. |
| `query` | What the agent is looking for, in its own words. The best matches come first, or the best models when left out. |
| `cursor` | The `nextCursor` of the page before. The first page when left out. |
| `models` | Each model's `name`, the `kind` it makes and a `description` of what it is for. The Extension chooses how many are in a page. |
| `nextCursor` | A string of the Extension's own that finds the next page. Left out on the last one. |

The agent sees 25 models at a time, one from each Extension in turn.
Matara asks for the same page again when it has shown only part of it.

Matara waits up to 30 seconds.

### `mediaModel/get`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `model`: string |
| Result | `inputSchema`: object; `returns`: string |
| Errors | Any; its `message` is shown to the agent |

```json
{"jsonrpc":"2.0","id":42,"method":"mediaModel/get","params":{"model":"kling-video/v3/pro"}}
{"jsonrpc":"2.0","id":42,"result":{
  "inputSchema":{
    "type":"object",
    "required":["start_image_url"],
    "additionalProperties":false,
    "properties":{
      "start_image_url":{"type":"string"},
      "prompt":{"type":"string"},
      "generate_audio":{"type":"boolean"}}},
  "returns":"One MP4 file."}}
```

| Field | Meaning |
| --- | --- |
| `inputSchema` | The [JSON Schema](https://json-schema.org) of the model's input, the provider's own where it publishes one. With `"additionalProperties":false`, an agent that misspells a name is told so. |
| `returns` | What the model gives back. |

Matara waits up to 30 seconds.

### `media/generate`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `workbenchId`, `model`, `folder`: string; `input`: object |
| Result | `files`: list of objects; `data`: object |
| Errors | Any; its `message` is shown to the agent |

The Extension runs the model, puts the files into the Workbench with [`file/write`](#filewrite) and answers once they are there:

```json
{"jsonrpc":"2.0","id":43,"method":"media/generate","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "model":"kling-video/v3/pro",
  "input":{"start_image_url":"https://example.com/hero.png","generate_audio":true},
  "folder":"generated/7k2m"}}
{"jsonrpc":"2.0","id":43,"result":{
  "files":[{"path":"generated/7k2m/video.mp4","mediaType":"video/mp4"}],
  "data":{"seed":42}}}
```

| Field | Meaning |
| --- | --- |
| `input` | The input as the agent wrote it. Matara does not check it against the model's `inputSchema`. |
| `folder` | The folder in the Workbench the files go in. |
| `files` | The `path` and `mediaType` of each file. |
| `data` | What else the provider said that is worth keeping, such as an id the agent uses in a later `input`. May be empty. |

Matara waits up to 10 minutes.

### `webProvider/list`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `{}` |
| Result | `providers`: list of objects |
| Errors | Any; its `message` is written to Matara's log |

```json
{"jsonrpc":"2.0","id":44,"method":"webProvider/list","params":{}}
{"jsonrpc":"2.0","id":44,"result":{
  "providers":[{"name":"grok","search":true,"fetch":false}]}}
```

| Field | Meaning |
| --- | --- |
| `name` | The provider's plain name. |
| `search` | Whether it answers [`web/search`](#websearch). |
| `fetch` | Whether it answers [`web/fetch`](#webfetch). |

The Extension lists the providers that can be used now, so it leaves out one that nobody is signed in to.
Matara asks when an agent lists its tools and each time it searches or reads a page.

Matara waits up to 10 seconds, and goes on without the Extension's providers when it gets no list.

### `web/search`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `query`, `provider`: string; `limit`: integer, 1 or more |
| Result | `results`: list of objects; `answer`: string, optional |
| Errors | Any; its `message` is shown to the agent |

```json
{"jsonrpc":"2.0","id":45,"method":"web/search","params":{
  "query":"when do ducks molt","limit":5,"provider":"grok"}}
{"jsonrpc":"2.0","id":45,"result":{
  "results":[
    {"title":"Molting","url":"https://example.com/molting",
     "snippet":"Ducks replace their feathers in late summer."}],
  "answer":"In late summer."}}
```

| Field | Meaning |
| --- | --- |
| `limit` | How many results the agent wants, 5 when it does not say. |
| `provider` | The name of one of this Extension's providers. |
| `answer` | What the provider wrote from the results. Left out by a provider that only finds results. |

Matara waits up to 2 minutes.

### `web/fetch`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `workbenchId`, `url`, `provider`: string |
| Result | `title`: string; and `text` or `path`: string |
| Errors | Any; its `message` is shown to the agent |

```json
{"jsonrpc":"2.0","id":46,"method":"web/fetch","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "url":"https://example.com/molting","provider":"reader"}}
{"jsonrpc":"2.0","id":46,"result":{
  "title":"Molting","text":"Ducks replace their feathers in late summer."}}
```

| Field | Meaning |
| --- | --- |
| `url` | The address as the agent wrote it. Matara does not check it. |
| `text` | The text of the page. |
| `path` | Instead of `text`: the file in the Workbench the Extension wrote the text into. The Extension decides when a page is too long to answer as `text`. |

Matara waits up to 2 minutes.

### `decisionProvider/list`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `{}` |
| Result | `providers`: list of objects |
| Errors | Any; its `message` is written to Matara's log |

```json
{"jsonrpc":"2.0","id":47,"method":"decisionProvider/list","params":{}}
{"jsonrpc":"2.0","id":47,"result":{
  "providers":[{"name":"jev","images":true,"video":false}]}}
```

| Field | Meaning |
| --- | --- |
| `name` | The provider's plain name. |
| `images` | Whether it judges image files. |
| `video` | Whether it judges video files. |

The Extension lists the providers that can be used now, so it leaves out one that has no key.
Matara asks when an agent lists its tools and each time it calls `decide`.

Matara waits up to 10 seconds, and goes on without the Extension's providers when it gets no list.

### `decision/decide`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `workbenchId`, `state`, `provider`: string; `files`: list of strings; `questions`: object of objects |
| Result | `answers`: object of objects |
| Errors | Any; its `message` is shown to the agent |

```json
{"jsonrpc":"2.0","id":48,"method":"decision/decide","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "state":"Reference product photo.",
  "files":["inputs/reference.jpg"],
  "questions":{
    "a_matches":{"type":"noul","instructions":"Is this the same product as the reference?",
      "files":["candidates/a.jpg"]},
    "department":{"type":"choice","instructions":"Who should handle it?",
      "criteria":{"billing":"money matters","support":"product problems"}},
    "anger":{"type":"score","instructions":"How angry is the customer?",
      "criteria":["calm","annoyed","furious"]}},
  "provider":"jev"}}
{"jsonrpc":"2.0","id":48,"result":{
  "answers":{
    "a_matches":{"noul":0.93},
    "department":{"choice":"billing","confidence":0.88,
      "probabilities":{"billing":0.88,"support":0.12}},
    "anger":{"score":"annoyed","confidence":0.71,
      "probabilities":{"calm":0.05,"annoyed":0.71,"furious":0.24}}}}}
```

| Field | Meaning |
| --- | --- |
| `state` | What every question is about, in text. |
| `files` | Paths in the Workbench of the files every question is about. Empty when the agent names none. |
| `questions` | The questions, each under the id the agent chose. |
| `provider` | The name of one of this Extension's providers. |
| `answers` | One answer for each question, under the question's id. |

A question has:

| Field | Meaning |
| --- | --- |
| `type` | `noul`, `choice` or `score`. |
| `instructions` | The question itself. |
| `criteria` | For a `choice`, an object of each option with what it means. For a `score`, the list of its levels from lowest to highest. A `noul` has none. |
| `files` | Paths in the Workbench of the files only this question is about. Optional. |

Its answer is one of:

| Answer | Meaning |
| --- | --- |
| `noul`: number | How likely the answer is yes, from 0 to 1. |
| `choice`: string; `confidence`: number; `probabilities`: object | The option chosen, how sure the provider is, and how likely each option is. |
| `score`: string; `confidence`: number; `probabilities`: object | The level chosen, how sure the provider is, and how likely each level is. |
| `refused`: string | Why the provider gave no answer to this question. |

Matara checks that every question has the `criteria` its `type` needs, and no more.
It does not read `files`: the Extension reads each one from the Workbench with [`workbench/exec`](#workbenchexec), and decides what it does with a path that is missing or of a kind its provider does not accept.

Matara waits up to 2 minutes.

### `tool/list`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `{}` |
| Result | `tools`: list of objects |
| Errors | Any; its `message` is written to Matara's log |

```json
{"jsonrpc":"2.0","id":47,"method":"tool/list","params":{}}
{"jsonrpc":"2.0","id":47,"result":{
  "tools":[{"name":"x_search","description":"Search posts on X.",
    "inputSchema":{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}}]}}
```

| Field | Meaning |
| --- | --- |
| `name` | The tool's name within the Extension: 1 to 64 letters, digits, underscores or hyphens. Matara leaves out a tool with another name. |
| `description` | What the agent reads to decide whether to call the tool. |
| `inputSchema` | The JSON Schema of the tool's arguments, an object. |

The Extension lists the tools that can be used now, so it leaves out one that nobody is signed in for.
Matara asks when an agent lists its tools and each time it calls a tool that is not one of Matara's own.

Matara waits up to 10 seconds, and goes on without the Extension's tools when it gets no list.

### `tool/call`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `workbenchId`, `name`: string; `arguments`: object |
| Result | `result`: any JSON |
| Errors | Any; its `message` is shown to the agent |

```json
{"jsonrpc":"2.0","id":48,"method":"tool/call","params":{
  "workbenchId":"wb_01h455vb4pex5vsknk084sn02q",
  "name":"x_search","arguments":{"query":"duck molting"}}}
{"jsonrpc":"2.0","id":48,"result":{
  "result":{"posts":[{"text":"Our ducks started molting this week."}]}}}
```

| Field | Meaning |
| --- | --- |
| `name` | The tool's name as the Extension listed it, without the handle. |
| `arguments` | The arguments as the agent wrote them. Matara does not check them against the tool's `inputSchema`. |
| `result` | What the agent gets, as it is. |

Matara waits up to 2 minutes.

### `inference/get`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `workItemId`: string; `model`: string or `null` |
| Result | `path`, `api`, `key`: string; `model`: object |
| Errors | Any; its `message` is shown to the user |

An Extension can give agents their model.
A Station names the Extension in its Harness's settings:

```yaml
harness:
  ducktory: { model: gpt-6-luna, inference: com.example.models }
```

Before it starts an agent of that Station, Matara asks the Extension where the agent finds its model:

```json
{"jsonrpc":"2.0","id":42,"method":"inference/get","params":{
  "workItemId":"wi_01mah05gpkee09sd7rv8rt9rg5",
  "model":"gpt-6-luna"}}
{"jsonrpc":"2.0","id":42,"result":{
  "path":"/v1",
  "api":"responses",
  "key":"wi_01mah05gpkee09sd7rv8rt9rg5.5f2b9c",
  "model":{"id":"gpt-6-luna","input":0.1,"output":0.5,"cachedRead":0.01,"cachedWrite":0.125,"contextWindow":272000}}}
```

| Field | Meaning |
| --- | --- |
| `model` in the params | The Station's `model`, or `null` when it names none. The Extension then chooses. |
| `path` | The base [path](#paths) of the model API, starting with `/`. The agent calls below it, such as `/v1/responses`. |
| `api` | The API spoken there, one the [Workbench Provider protocol](workbench-provider-protocol.md#agentstart) names. |
| `key` | What the agent sends as `Authorization: Bearer <key>`. |
| `model.id` | The model the agent asks for. |
| `model.input`, `output`, `cachedRead`, `cachedWrite` | Prices in USD per million tokens. Left out when not known. |
| `model.contextWindow` | The most tokens the model takes. Left out when not known. |

The agent's calls reach the Extension through Matara, as requests to an [Extension Route](#extension-routes) with the key in `Matara-Forwarded-Authorization`.
An agent has no Matara log-in, so the Extension declares the route [public](#public-routes) and MUST check the key itself:

```http
POST /v1/responses HTTP/1.1
Authorization: Bearer <the Extension's key>
Matara-Forwarded-Authorization: Bearer wi_01mah05gpkee09sd7rv8rt9rg5.5f2b9c
```

Rules:

- The key is for this Work Item's agent only, and the Extension MUST refuse it once the Work Item has ended, which [`workItem/get`](#workitemget) tells.
- Matara asks each time it starts an agent, so more than once for a Work Item. An earlier key MUST keep working.
- An error answer gives the Work Item an `agent_start_failed` Blocker with its `message`. So does an Extension that is not registered or is disabled.
- When the Extension is not connected, or does not answer within a minute, Matara asks again.

### `workItem/get`

| | |
| --- | --- |
| Direction | Extension to Matara |
| Params | `workItemId`: string |
| Result | `ended`: boolean, whether the Work Item was accepted or cancelled |
| Errors | "Unknown Work Item", "Invalid params" |

```json
{"jsonrpc":"2.0","id":14,"method":"workItem/get","params":{"workItemId":"wi_01mah05gpkee09sd7rv8rt9rg5"}}
{"jsonrpc":"2.0","id":14,"result":{"ended":false}}
```

### `workbench/destroyed`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `workbenchId`: string |

The Workbench is gone.

```json
{"jsonrpc":"2.0","method":"workbench/destroyed","params":{"workbenchId":"wb_01h455vb4pex5vsknk084sn02q"}}
```

Rules:

- It is a notification: it has no `id` and gets no answer. There is no order between Extensions, and `dependsOn` plays no part.
- It is sent for every Workbench that is destroyed, also one whose Setup failed, to every connected Extension that named it in `events`.
- It is sent once and not kept: an Extension that is not connected at that moment does not get it. It is a hint for cleaning up early, and an Extension MUST still handle "Unknown Workbench".

## UI fragments

An Extension shows something in Matara's UI without a frontend of its own.
It answers a UI fragment, markup built only from the tags below.
Matara checks it and draws it with its own components.

### Settings page

The Settings page of a Matara instance, `/settings`, has a row for each registered Extension, with its `title` and a switch that says whether it is enabled.
Every signed-in user can open the page. Only an Owner can move a switch.
The row of an enabled Extension that Matara cannot reach says `Not connected`.

The row of a connected Extension that declares `ui.settings` opens into its card.
Matara sends `GET <ui.settings path>` to the Extension for the user looking at the page, when the page opens and each time the Extension connects while it is open.

| Answer | What the user sees |
| --- | --- |
| `200` with `Content-Type: application/vnd.matara.ui+xml` and a fragment that fits the rules | The card with the fragment |
| `403` or `404` | The row without a card |
| Anything else, or no answer | The card saying `This Extension's settings could not be shown` |

Matara logs why a card could not be shown, never the fragment's contents.

### Fragment

```xml
<stack>
  <badge tone="success">Connected</badge>
  <facts>
    <fact label="GitHub App">matara2</fact>
    <fact label="Installed on">arig-si</fact>
  </facts>
  <button-link href="/connect">Connect another account</button-link>
</stack>
```

| Tag | Attributes | Holds |
| --- | --- | --- |
| `stack` | none | any tag but `fact` |
| `text` | `tone`, optional: `default`, `muted` | text |
| `badge` | `tone`, optional: `neutral`, `success`, `warning`, `danger` | text |
| `facts` | none | `fact` |
| `fact` | `label`, required | text |
| `button-link` | `href`, required | text |

Rules:

- The fragment is one tag, any but `fact`, and well-formed XML in UTF-8. An XML declaration that names another encoding is refused.
- It is at most 65,536 bytes, and its tags nest at most 8 levels deep.
- `<!DOCTYPE`, `<!ENTITY` and processing instructions are refused. The XML declaration is allowed.
- Namespaces are refused.
- Text is shown as text, never as markup.
- `href` is a path under the Extension, starting with one `/`. Matara turns it into `/ext/<identifier><href>`.
  A URL with a scheme or a host, a `.` or `..` segment, an encoded `/` or `\`, and a space, backslash or control character are refused.
- A fragment that breaks a rule is refused whole.

## Timers

An Extension asks Matara to call it at a time of its choosing.
A timer fires once; an Extension that wants another creates one.

### `timer/create`

| | |
| --- | --- |
| Direction | Extension to Matara |
| Params | `at`: string; `payload`: object |
| Result | `timerId`: string |
| Errors | "Invalid params" |

```json
{"jsonrpc":"2.0","id":7,"method":"timer/create","params":{
  "at":"2026-12-23T15:20:00Z",
  "payload":{"workbenchId":"wb_01kd5qq8nne0rsnr9pnb7d5xq0"}}}
{"jsonrpc":"2.0","id":7,"result":{"timerId":"tmr_01kd5qrfm4f8ksy2ay7x1c9v3h"}}
```

| Field | Meaning |
| --- | --- |
| `at` | The absolute time to fire, [RFC 3339](https://www.rfc-editor.org/rfc/rfc3339) in UTC. |
| `payload` | Given back as it was in `timer/fired`. At most 16,384 bytes as JSON. Matara does not read it and stores it as written, so it MUST NOT hold a secret. |
| `timerId` | Made by Matara. Only `timer/cancel` needs it. |

### `timer/fired`

| | |
| --- | --- |
| Direction | Matara to Extension |
| Params | `timerId`: string; `at`: string; `payload`: object |
| Result | `{}` |

```json
{"jsonrpc":"2.0","id":12,"method":"timer/fired","params":{
  "timerId":"tmr_01kd5qrfm4f8ksy2ay7x1c9v3h",
  "at":"2026-12-23T15:20:00Z",
  "payload":{"workbenchId":"wb_01kd5qq8nne0rsnr9pnb7d5xq0"}}}
{"jsonrpc":"2.0","id":12,"result":{}}
```

Rules:

- Matara sends `timer/fired` at `at` or up to a minute after it, never before. A time already past fires at once.
- It goes only to the Extension that created the timer. It is not an Extension Hook and is not named in `hooks`.
- Matara waits 10 seconds for the answer, so the Extension MAY do its work before it answers. A later answer is ignored.
- A result ends the timer. When there is none, because the Extension is not connected, answers with an error or does not answer in time, Matara sends the timer again: after 5, 10, 20 and 40 seconds, then each minute, for an hour. It then drops the timer and logs that. A timer may therefore arrive late, and may arrive more than once.
- The waits start when a send has failed. An Extension that does not answer adds up to 10 seconds to each, so the last send then comes about an hour and ten minutes after the first.
- Destroying a Workbench cancels no timer. Deleting an Extension drops its timers. One created at the very moment of the deletion may survive until its `at`; Matara then drops it without sending it.

### `timer/cancel`

| | |
| --- | --- |
| Direction | Extension to Matara |
| Params | `timerId`: string |
| Result | `{}` |
| Errors | "Unknown timer" |

A timer that the Extension has not answered yet can be cancelled, also while Matara is sending it or waiting to send it again.
"Unknown timer" answers a timer that was answered, dropped or cancelled, never existed or belongs to another Extension.

## Storage

Matara keeps a small key-value storage for each Extension, so that an Extension needs no storage of its own.
An Extension sees and changes only its own keys.
Every value is encrypted at rest.

An Owner reads the storage with `GET /rest/v1/extensions/:identifier/storage`.
It lists every key with its `secret` flag and `updated_at`, and the `value` of each one that is not a secret.
A secret's value is never given to a user, and no user can write or delete a key.
Matara does not log values, but the report of a crash inside Matara may include one, a secret's too.

| Limit | |
| --- | --- |
| A key | 1 to 256 bytes of UTF-8, without U+0000, and not only whitespace |
| A value | at most 65,536 bytes as JSON, measured on the value as Matara encodes it, not as it was sent |
| Keys of one Extension | at most 1,000; concurrent writes of new keys may exceed it by a few |

Params that do not fit, a request over a limit included, are answered with "Invalid params". `data.errors` then lists what is wrong with each param:

```json
{"jsonrpc":"2.0","id":20,"error":{"code":-32602,"message":"Invalid params",
  "data":{"errors":{"key":["should be at most 256 byte(s)"]}}}}
```

### `storage/set`

| | |
| --- | --- |
| Direction | Extension to Matara |
| Params | `key`: string; `value`: any JSON value; `secret`: boolean, optional, `false` when left out |
| Result | `{}` |
| Errors | "Invalid params", "Internal error" |

```json
{"jsonrpc":"2.0","id":20,"method":"storage/set","params":{
  "key":"app","value":{"slug":"matara2"},"secret":false}}
{"jsonrpc":"2.0","id":20,"result":{}}
```

Setting a key again replaces its value and its `secret` flag. The last write wins.

### `storage/get`

| | |
| --- | --- |
| Direction | Extension to Matara |
| Params | `key`: string |
| Result | `value`: any JSON value; `secret`: boolean. `null` when the key is not set |
| Errors | "Invalid params", "Internal error" |

```json
{"jsonrpc":"2.0","id":21,"method":"storage/get","params":{"key":"app"}}
{"jsonrpc":"2.0","id":21,"result":{"value":{"slug":"matara2"},"secret":false}}
```

The Extension gets every value back, secret or not.
`value` may be `null`: a key set to `null` is set, and only a key that is not set answers with a `null` result.

### `storage/delete`

| | |
| --- | --- |
| Direction | Extension to Matara |
| Params | `key`: string |
| Result | `{}`, also when the key is not set |
| Errors | "Invalid params", "Internal error" |

```json
{"jsonrpc":"2.0","id":22,"method":"storage/delete","params":{"key":"app"}}
{"jsonrpc":"2.0","id":22,"result":{}}
```

### `storage/list`

| | |
| --- | --- |
| Direction | Extension to Matara |
| Params | `prefix`: string, optional, `""` when left out, which lists every key |
| Result | `entries`: list of `key` and `secret`, ordered by the bytes of `key` |
| Errors | "Invalid params", "Internal error" |

```json
{"jsonrpc":"2.0","id":23,"method":"storage/list","params":{"prefix":""}}
{"jsonrpc":"2.0","id":23,"result":{"entries":[{"key":"app","secret":false},{"key":"private_key","secret":true}]}}
```

## Health

Extensions are healthy when every enabled Extension is connected, has answered `initialize`, and has no fault.
It does not matter which Extension Hooks an Extension asked for.

| Fault | Text |
| --- | --- |
| Not connected | `Extension si.arig.matara.github is unavailable` |
| Matara could not read the registrations | `The registered Extensions could not be read` |
| Unknown name | `Extension com.example.clone asks for an unknown Extension Hook: workbench/polish` (or `Extension Event`) |
| Unknown dependency | `Extension com.example.clone depends on si.arig.matara.gitlab, which is not registered` |
| Disabled dependency | `Extension com.example.clone depends on si.arig.matara.gitlab, which is disabled` |
| Dependency cycle | `Dependency cycle: com.example.clone -> si.arig.matara.github -> com.example.clone` |

While Extensions are not healthy:

- No Work Item starts. It waits, without a Blocker, and starts by itself once they are healthy again. Work already running goes on.
- A Workbench in Setup is destroyed, without a Blocker, and its Work Item waits in the same way.
- The top bar of the UI shows a red dot to every signed-in user. Clicking or tapping the dot shows the faults' texts.
- Matara logs each fault once when it appears.

Matara starts and serves its UI and API even when an Extension cannot be reached.

## Extension Routes

An Extension MAY serve HTTP next to its WebSocket, at the host and port of its `websocket_url`.
A signed-in user's browser reaches it through Matara, so the Extension needs no published port of its own.
Only a signed-in user reaches a route, unless the Extension declares it [public](#public-routes).

A `GET`, `HEAD` or `POST` request for `/ext/<identifier>/<rest>` is sent to `<rest>`, and the query string, as a [path](#paths).
A `HEAD` request is sent as `GET`.
Matara passes the body of a `POST` on, and the status, headers and body of the answer back, as they arrive and without reading them.
Neither has a limit on its size or on the time it takes; Matara gives up after 5 minutes without a byte.
It does not follow redirects; the browser gets them as they are.

### Public routes

An Extension declares in `initialize` which of its routes need no sign-in:

```json
"routes":[
  {"path":"/return","public":true},
  {"path":"/hooks/*","public":true}]
```

| Field | Meaning |
| --- | --- |
| `path` | The path after `/ext/<identifier>`, starting with `/`. With a `*` at the end it covers every path that starts with what is before the `*`: `/hooks/*` covers `/hooks/a/b`. |
| `public` | Whether a visitor who is not signed in reaches the route. `false` when left out. |

A route that is not listed is for signed-in users only.

### Paths

A path is resolved against the `websocket_url` by the [URL rules](https://www.rfc-editor.org/rfc/rfc3986#section-5), with `ws` read as `http` and `wss` as `https`.
With `websocket_url` `ws://clone:4000/api/matara`:

| Path | Request |
| --- | --- |
| `/settings` | `http://clone:4000/settings` |
| `settings` | `http://clone:4000/api/settings` |

The `<rest>` of a browser's request is always read as relative, so `/ext/<identifier>/settings` reaches `http://clone:4000/api/settings`.
Matara sends nothing to another scheme, host or port than the `websocket_url`'s.

### Requests

Matara adds these headers:

| Header | Value |
| --- | --- |
| `Authorization` | `Bearer <key>`, the Extension's key |
| `Matara-Forwarded-Authorization` | The `Authorization` header the caller sent. Left out when there was none |
| `Matara-User-Id` | The user's ID. Left out for a visitor who is not signed in |
| `Matara-User-Role` | `owner`, `admin`, `member` or `viewer`. Left out for a visitor who is not signed in |
| `Matara-Base-Url` | The public address of the Extension Routes, such as `https://matara.example.com/ext/com.example.clone/` |

Matara removes the caller's `Cookie`, `Authorization` and `Matara-*` headers, and hop-by-hop headers.

Rules:

- The Extension MUST refuse a request without its key.
- The Extension MUST check `Matara-User-Role` in every route a user may reach.
  On a [public route](#public-routes) a request without it comes from a visitor who is not signed in.
- The Extension MUST NOT read the `Matara-*` headers under other spellings, such as with `_` for `-`.

### Posts from another site

Matara passes a signed-in user's `POST` on only when its `Origin` header names Matara's own address, so that no other site can send one in the user's name.
A form on an Extension's page needs nothing for this, but the page MUST NOT set `Referrer-Policy: no-referrer`, with which a browser hides the origin.
A `POST` from a visitor who is not signed in reaches [public routes](#public-routes) from anywhere; the Extension MUST check itself who sends it.

### Answers

Matara removes `Set-Cookie` and hop-by-hop headers.

Matara answers itself:

| Case | Answer |
| --- | --- |
| The user is not signed in, and the route is not public | Redirect to log-in |
| Any other method than `GET`, `HEAD` and `POST` | `405` |
| A signed-in user's `POST` that does not come from a page of this Matara | `403` |
| No such Extension, or it is disabled | `404` |
| The path has a `.` or `..` segment | `404` |
| The Extension is not connected, or the request to it fails | `502` |
| The Extension sends nothing for 5 minutes before its answer starts | `504` |

## Keeping the connection open

- Matara sends a WebSocket Ping every 30 seconds. The Extension MUST answer each with a Pong.
- Either side closes a connection on which it has received nothing for 90 seconds.

## Broken replies

A reply is a message with `result` or `error` and no `method`.
A reply is broken when:

- `jsonrpc` is not `"2.0"`.
- It has both `result` and `error`.
- `id` is not a string or an integer. An error reply MAY use `null`.
- `error` has no integer `code`.

Matara closes the connection on a broken reply.
It ignores any other reply to a request it did not send.

## Errors

| Code | Message | Cause |
| --- | --- | --- |
| `-32700` | Parse error | The message is not JSON. The `id` is `null`. |
| `-32600` | Invalid Request | The message is not a valid request. The `id` is `null` when the receiver cannot read one. |
| `-32601` | Method not found | The method is unknown. |
| `-32602` | Invalid params | The parameters do not fit the method. |
| `-32603` | Internal error | The receiver failed to handle the request. |
| `-32000` | Unsupported protocol version | See `initialize`. |
| `-32004` | Unknown Workbench | The Workbench was destroyed, or never existed. |
| `-32007` | Command timed out | The command ran longer than its `timeoutMs`. |
| `-32008` | Transfer failed | The file could not be fetched, read or written in time, or Matara has no object storage. `data` says why. |
| `-32012` | Workbench unavailable | The Workbench is not ready, or its provider is not connected. |
| `-32013` | Unknown timer | See `timer/cancel`. |
| `-32014` | Unknown Work Item | The Work Item does not exist. |

## Closing

Matara closes the connection with one of these codes:

| Close code | Cause |
| --- | --- |
| `1000` | The Extension was registered again or deleted, or answers a close. |
| `1002` | A broken reply, a broken WebSocket frame, an `initialize` answer that does not fit, or silence for too long. |
| `1003` | A binary message. |
| `1007` | Text that is not valid UTF-8. |
| `1009` | A message that is too large. |
| `4000` | `initialize` was not answered in time. |
| `4001` | The protocol version is not supported. |

A connection can also end with another code or with none, for example when Matara restarts or when the network fails.
