# Customer MCP

Connect to the Engine at `POST /mcp` on your Matara origin. Authenticate
every request, including discovery and polling, with
`Authorization: Bearer <person-token>`. Use HTTPS for a shared Engine.
Use an existing Person API token from your installation, such as the bearer
issued when you bootstrap your own Engine. This endpoint uses preconfigured
credentials. Runner and Runtime tokens are for their respective APIs.
[Engine setup](../README.md#setup) · [Runner API](runner-api.md#mcp) ·
[Runtime API](runtime-api.md)

## Client compatibility

Use MCP **2026-07-28** Streamable HTTP. `server/discover` advertises that
version, the `tools` capability, and the official
`io.modelcontextprotocol/tasks` extension. `tools/list` returns all ten
definitions with their schemas in one page. Both calls work with empty
client capabilities. Declare the Tasks extension with an object value
on each wait or task request. The nine other tools return inline without
the extension. [MCP 2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28) ·
[Tasks v2](https://github.com/modelcontextprotocol/ext-tasks/blob/v0.2.3/specification/2026-07-28/tasks.md)

The Engine returns JSON on independent POSTs. Send
`Accept: application/json, text/event-stream` and
`Content-Type: application/json`. Each request declares the protocol version
and client capabilities in `params._meta`. Mirror the protocol version and
RPC method in `MCP-Protocol-Version` and `Mcp-Method`, and send `Mcp-Name`
with the tool name or task ID on named calls. If the client sends an Origin,
it must match the Engine's configured public origin. There is no OAuth
discovery, initialize exchange, session ID or server event stream on this
endpoint. Clients using legacy initialize or legacy Tasks calls need a
current binding. Customer Tasks v2 support in interactive Codex and Claude
Code clients has not been verified.

## Connect with Node

This example uses Node 26.13.1, the split TypeScript client for discovery
and listing, and the Tasks package for calls and polling. With these pinned
versions the Tasks adapter needs a raw dispatcher for v2 results. The
adapter fills in the v2 request metadata. The dispatcher adds the HTTP
mirrors and reads the Engine's JSON response.
[Tasks client API](https://github.com/modelcontextprotocol/ext-tasks/blob/v0.2.3/typescript/client/execution.md)

If you administer an existing Engine installation, run this from the
configured release directory with the email of the Person who will connect.
The command writes the token to a new private file. If the client runs on
another machine, place the token there using a secure transfer and keep the
file readable only by its owner.

```sh
(
  umask 077
  set -C
  bin/person-token customer@example.com > "$HOME/.matara-person-token"
)
```

In a scratch directory, install the packages and set the endpoint and path
to a private file containing only your Person token. Keep that file outside
the project with owner-only permissions. The script reads it directly, so
the token stays out of command arguments, shell history and the example's
output. Use `http://127.0.0.1:4000/mcp` for a local Engine.

```sh
npm init -y
npm install --save-exact @modelcontextprotocol/client@2.4.0 \
  @modelcontextprotocol/ext-tasks@0.2.3
export MCP_URL='https://matara.example.com/mcp'
export PERSON_TOKEN_FILE="$HOME/.matara-person-token"
```

Save this as `customer.mjs` in that directory.

```js
import { readFile } from "node:fs/promises";
import { Client, StreamableHTTPClientTransport } from "@modelcontextprotocol/client";
import { createTaskSessionFromClient, resultFromTaskOutcome } from "@modelcontextprotocol/ext-tasks/client";

const endpoint = new URL(process.env.MCP_URL);
if (endpoint.username || endpoint.password || endpoint.search || endpoint.hash ||
    endpoint.pathname !== "/mcp" ||
    (endpoint.protocol !== "https:" &&
      !(endpoint.protocol === "http:" && endpoint.hostname === "127.0.0.1"))) {
  throw new Error("Use the Engine's HTTPS /mcp URL or loopback HTTP for a local Engine");
}
const token = (await readFile(process.env.PERSON_TOKEN_FILE, "utf8")).trim();
if (!token) throw new Error("The Person token file is empty");

const protocolVersion = "2026-07-28";
const extension = "io.modelcontextprotocol/tasks";
const clientInfo = { name: "matara-customer-example", version: "1.0.0" };
const clientCapabilities = { extensions: { [extension]: {} } };
const requestInit = { headers: { Authorization: `Bearer ${token}` }, redirect: "error" };
const client = new Client(clientInfo, {
  capabilities: clientCapabilities,
  versionNegotiation: { mode: { pin: protocolVersion } }
});

let nextId = 0;
async function rawDispatch(request, options) {
  const { method, params } = request;
  // Matara's tool names and task UUIDs are safe ASCII header values.
  const name = method === "tools/call" ? params.name : params.taskId;
  const id = ++nextId;
  const timeout = AbortSignal.timeout(options?.context?.requestTimeoutMs ?? 15000);
  const response = await fetch(endpoint, {
    ...requestInit,
    method: "POST",
    headers: {
      ...options?.context?.headers,
      ...requestInit.headers,
      Accept: "application/json, text/event-stream",
      "Content-Type": "application/json",
      "MCP-Protocol-Version": protocolVersion,
      "Mcp-Method": method,
      "Mcp-Name": name
    },
    body: JSON.stringify({ ...request, jsonrpc: "2.0", id }),
    signal: options?.signal ? AbortSignal.any([options.signal, timeout]) : timeout
  });
  if (!response.headers.get("content-type")?.startsWith("application/json")) {
    throw new Error(`${method}: expected JSON, HTTP ${response.status}`);
  }
  const message = await response.json();
  if (message.jsonrpc !== "2.0" || message.id !== id) {
    throw new Error(`${method}: invalid JSON-RPC response`);
  }
  if (message.error) return { kind: "error", error: message.error };
  if (!response.ok || !Object.hasOwn(message, "result")) {
    throw new Error(`${method}: missing result, HTTP ${response.status}`);
  }
  return { kind: "result", result: message.result };
}

const [command = "--list", argument] = process.argv.slice(2);
const transport = new StreamableHTTPClientTransport(endpoint, { requestInit });

try {
  await client.connect(transport);
  if (client.getProtocolEra() !== "modern" ||
      !client.getServerCapabilities()?.extensions?.[extension]) {
    throw new Error("Expected the 2026-07-28 customer endpoint with Tasks v2");
  }

  if (command === "--list") {
    const { tools } = await client.listTools();
    console.log(JSON.stringify(tools, null, 2));
  } else {
    const session = createTaskSessionFromClient(client, {
      endpointId: endpoint.href,
      rawDispatch,
      v2RequestFraming: { protocolVersion, clientInfo, clientCapabilities }
    });

    try {
      if (command === "--cancel") {
        await session.cancelTask(argument);
      } else {
        const execution = command === "--collect"
          ? await session.resumeTask({
              endpointId: endpoint.href,
              generation: "v2",
              taskId: argument,
              originalOperation: "tools/call"
            })
          : await session.callTool(
              command === "--start" ? "wait_on_work_order" : command,
              JSON.parse(argument ?? "{}")
            );

        if (command === "--start") {
          if (execution.kind === "task") {
            await execution.detach();
            // Let the adapter release the detached execution before closing the session.
            await execution.result();
            const { taskId } = execution.handle;
            if (!/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(taskId)) {
              throw new Error("Expected a wait task UUID");
            }
            console.log(taskId);
          } else {
            const { outcome } = await execution.settle();
            const result = resultFromTaskOutcome(outcome);
            if (!result.isError) throw new Error("Expected a wait task receipt");
            console.error(JSON.stringify(result, null, 2));
            process.exitCode = 1;
          }
        } else {
          const { outcome } = await execution.settle();
          if (outcome.status === "cancelled") {
            console.error("Wait cancelled");
            process.exitCode = 1;
          } else {
            const result = resultFromTaskOutcome(outcome);
            console.log(JSON.stringify(result, null, 2));
            if (result.isError) process.exitCode = 1;
          }
        }
      }
    } finally {
      await session.close();
    }
  }
} finally {
  await client.close();
}
```

List the schemas and choose a Floor whose default Revision has a runnable
root Station. Make sure a Runtime is configured to launch it. Copy the
Floor's `id` into `floor_id` and use the returned
`structuredContent.work_order_id` for subsequent calls. These examples
use shell variables for IDs and `jq` to build arguments.

```sh
node customer.mjs --list
node customer.mjs list_floors
floor_id='REPLACE_WITH_FLOOR_ID'
create_args=$(jq -nc --arg id "$floor_id" \
  '{floor_id:$id,title:"Draft a summary",request:"Summarize the current status of this Floor",budget_nano:1000000000}') &&
create_result=$(node customer.mjs create_work_order "$create_args") &&
order_id=$(printf '%s\n' "$create_result" | jq -er '.structuredContent.work_order_id | strings | select(length > 0)') &&
order_args=$(jq -nc --arg id "$order_id" '{work_order_id:$id}') &&
task_id=$(node customer.mjs --start "$order_args") &&
node customer.mjs --collect "$task_id" &&
node customer.mjs get_work_order "$order_args"
```

`--start` prints only the task ID on success. If admission fails, it reports
the error on stderr and exits unsuccessfully. You can also use
`node customer.mjs wait_on_work_order "$order_args"` to start and collect
in one process. When the Work Order is `in_review` and
`root.returned_attempt` matches `root.attempt`, read the full `root.result`
before accepting it with `node customer.mjs accept_work_order "$order_args"`.
For a Question, use the `question_id` with `answer`, then start another wait.

## Wait, collect and cancel

`wait_on_work_order` accepts `work_order_id`, an optional
`timeout_seconds` (default 300, range 1–3600), and an optional `on` array.
Choose one or more of `needs_you`, `trouble`, and `state_change`; omitting
`on` selects all three. Needs-you includes actionable Questions, approvals
and root actions. Trouble reports current runtime findings on the order's
Work Items. A state-change wait can match the root leaving `in_work` or a
root that has already reached an actionable or final state. When several
selected conditions match, the priority is needs-you, trouble, then state
change. A timeout is a successful tool result with `reason: "timeout"`
and `signal: null`.

- A successfully admitted wait returns a flat `resultType: "task"` receipt
  with `taskId`, even when it completes immediately. An admission failure
  returns an error without creating a task. Save the ID from a receipt to
  collect the wait from a new client using the same Person.
- Poll `tasks/get` with `taskId` at the advertised `pollIntervalMs` (2 seconds)
  while the status is `working`. At `completed`, the snapshot's nested
  `result` is the original tool result, which may report `isError: true`.
  On success, `result.structuredContent` inside the snapshot gives the
  `reason` and `signal`. The example unwraps that nested tool result for you.
  A `failed` snapshot carries an execution error. Matara retains the task
  until 24 hours after its wait deadline, with `ttlMs` measured from creation.
- To stop a pending wait, run `node customer.mjs --cancel "$task_id"` or
  call `tasks/cancel` with the ID. The acknowledgement also succeeds if
  the task was already terminal. Poll again to see whether the final
  status is `cancelled` or completion won the race. The Work Order keeps
  running. To cancel the order and its open descendants, use
  `cancel_work_order`.

Task methods require the creating Person and current access. There are no
`tasks/list` or `tasks/result` methods. A well-formed `tasks/update` is
acknowledged, and its input responses are ignored. Respond to Questions
with `answer`. Decide approvals in the UI, CLI or REST API.

## Tools

Use `tools/list` for the complete input and output schemas. The id from
`list_floors` is a Floor ID. Work Order tools take `work_order_id`, and
`answer` takes `question_id`. Budgets are exact integer nanodollars
(1 USD = 1,000,000,000 nanodollars). Use an integer-preserving JSON client
for values beyond JavaScript's safe-integer range.

| Tool | Action |
| --- | --- |
| `accept_work_order` | Accept the current delivery from `in_review`. |
| `add_budget` | Change the root budget by signed, nonzero `delta_nano`. To resume from a budget pause, raise the budget above current spend. |
| `amend_work_order` | Reply to a root push-back or revise work in progress or paused. Send a `reply` and any changed title, request or acceptance. |
| `answer` | Answer an open Person-addressed Question using its ID. |
| `cancel_work_order` | Cancel a nonfinal Work Order and its open descendants, with an optional reason. |
| `create_work_order` | Submit a Floor ID, title, request and positive `budget_nano`. Omit `revision_id` to use the Floor default. Save the returned `work_order_id`. |
| `get_work_order` | Read the current state, full root commitment and result, customer actions and runtime trouble. Use each collection's own cursor. |
| `list_floors` | Find a Floor and its default Revision. Follow `next_after` with `after` until it is null. |
| `reject_work_order` | Return the delivery from `in_review` for another attempt, giving a reason. |
| `wait_on_work_order` | Wait for selected customer actions, trouble or a root state change, and collect via Tasks v2. |

The tools follow the Person permissions of the REST API. Viewers can read
and wait. Members, Admins and Owners can submit and act on the root where
the existing role and state rules permit, including on another Person's
order. A Person can answer a Question addressed to them, and Owners can
answer other Person-addressed Questions.

To submit on someone else's behalf, pass one of `customer_id` or
`customer_email` to `create_work_order`, as with REST
`POST /rest/v1/orders`. The ID must identify an existing Person. Email
lookup follows REST visibility (self for Members, installation-wide
for Admins and Owners). Root Questions go to the submitter. Approvals go
to the designated customer, or to the submitter if no customer was named,
with the existing Owner access.

Use the web UI, CLI or REST for Floor administration, approval decisions
and other operations outside these tools. Use the CLI or REST to upload
input Files before referencing their digests in an order and to download
delivered Files. Station workers continue to use the Work Item-scoped
Runner API.
[REST OpenAPI document](openapi.json) · [Runner MCP](runner-api.md#mcp)
