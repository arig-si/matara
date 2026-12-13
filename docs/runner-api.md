# Runner API

## What the runner does

1. Read `MATARA_URL` and `MATARA_STATION_ID`. Read the
   bearer from the file named by `MATARUNNER_RUNNER_TOKEN_FILE`.
   Use `MATARA_WORK_ITEM_ID` and `MATARA_RUN` for a fixed launch,
   or take the item ID and run from the listener assignment described below.
2. Use `Authorization: Bearer <runner-token>` on every call to Matara, including
   downloads, wake and MCP. Start the heartbeat and open wake as soon
   as the assignment is known. Use its run for heartbeat and Session reports.
3. Read the Station's setup and download its Skills in order. Validate size,
   SHA-256 and archive contents before unpacking. Read the Work Item, check
   its Station ID, and download attached Files into the runner before passing
   local paths to the agent.
4. Run the assigned Station's script once for this launch after getting the
   assignment and preparing Skills. Then open the transcript and start the
   selected harness. Configure spawned Codex and
   Claude Code for Git and give each the `matara` MCP server and its bearer
   through private harness configuration. Add each declared server using
   its item-bound Matara address. For `remote-acp`, authenticate the
   relay's upstream MCP requests and maintain a session in Matara.
5. Report Session changes and file transcript parts and spend. Report parked
   at idle points. Refresh the Work Item when wake signals work and poll
   while idle as a fallback.
6. On acceptance, refresh the Work Item and exit. On cancellation, stop the
   active turn, file final reports, and exit.

## Launch assignment

The Runtime reads launch details from `GET /runtime/v1/floors/{id}/runs`
and sends `POST /runtime/v1/items/{id}/runner-token` with the assigned
generation in the JSON `run` field for each launch.
The mint returns HTTP 201 with `data.id` and `data.token`. See the
[Runtime API](runtime-api.md).

The Runtime chooses `max(state.run + 1, desired_state.run)`, treating a missing
state as run 0. The first launch uses run 1 when the desired state starts at run 0.
The Runtime reports the Run's state as running before creating the container and
gives that generation to the runner.

The token names the runner of the Work Item, not a generation: the runner sends
its generation in the body or query of the calls that need one. A runner resumed
under a newer generation keeps its token. Minting assigns the runner as the
Worker of the Work Item and records the generation, so calls before any report
already see it. It revokes the item's earlier tokens, which then receive 401.
Minting for a generation below the recorded one returns 409. Extension calls
carry the recorded generation.

Matara accepts heartbeat, Session and state reports at or above the recorded
generation. A lower generation returns 409 without changing the item.
`desired_state.run` requests a replacement. Minting for an accepted or cancelled
item returns 409. Existing item tokens expire one hour after acceptance or
cancellation, leaving time for final reads and reports.

The container receives `MATARA_URL`, `MATARA_STATION_ID`,
`MATARA_WORK_ITEM_ID`, `MATARA_RUN` and
`MATARUNNER_RUNNER_TOKEN_FILE=/run/matara/token`. Copy the token file before
start, owned by UID 1000 with mode 0400. The runner trims surrounding
whitespace from the file.

With `MATARUNNER_LISTEN` and no fixed item, wait for `GET /readyz` to
return 200 after Skills preparation, then send `POST /work_item` with
`{"id":"<item-id>","run":1}` for run 1. The listener takes one assignment.
Use a private listener address and provision the assigned item's bearer at
startup. For a different item, start a new process with its bearer.

For a Substrate actor, `MATARUNNER_WORK_ITEM_FROM` names the file read on
readiness probes. The file contains the same JSON assignment. On resume,
a newer run for the same item updates the next heartbeat and Session report.
The runner refreshes the item from Matara during resume.

## Replacement after a crash

For local Codex and Claude Code harnesses that advertise ACP
`sessionCapabilities.resume`, the runner saves the harness session ID, turn
number and whether the turn finished in the Work Item's home volume. Codex
keeps its native history under `MATARUNNER_HOME/codex/<item-id>`.

A replacement with the same home and work volumes uses `session/resume`,
reapplies the Profile and continues the turn count. After an interrupted turn
it asks the agent to read its Work Item and inbox before continuing. Between
turns it returns to inbox handling. A missing checkpoint or a harness report
that the saved conversation is missing starts a fresh session. Other resume
errors surface to the runner. Commands interrupted by the crash must be
started again when still needed.

## Launch reads

The runner reads what it launches with through the Runtime API. Paths below are
relative to `/runtime/v1`. The runner token names the Work Item, so no path
carries its ID or its Station's. Any other bearer receives 403, and a missing,
invalid or expired one 401.

| Call | Request and success |
| --- | --- |
| `GET /runner/setup` | 200 with `station_id,floor_revision_id,load_on_start[],skills[{name,sha256,size}]`. Intersect `load_on_start` with the assigned Skill names. |
| `GET /runner/skills/{name}` | Send `Accept: */*`. 200 with the gzip bytes of a Skill of the Station, its length and a quoted digest ETag. |
| `GET /runner/work-item` | 200 with the [Work Item view](#work-item-view-and-files). This read preserves the parked mark and inbox cursor. |
| `GET /runner/wake` | Send `Accept: text/event-stream`. Read the response as [SSE](#wake). |

## Run reports

The runner reports on its Run through the Runtime API. Paths below are relative
to `/runtime/v1`. The runner token names the Work Item, so no path carries its
ID. Any other bearer receives 403, and a missing, invalid or expired one 401.
Headers, the `data` wrapper and errors are as under [REST](#rest).
The [Runtime OpenAPI document](runtime-openapi.yaml) describes these routes and
those under [Approval callbacks](#approval-callbacks).

| Call | Request and success |
| --- | --- |
| `PUT /runner/heartbeat` | Send `{"run":1}` for assignment run 1. 200 with the item and `heard:{at,run}` when active. |
| `PUT /runner/session` | Send `status,run` and the status-specific fields below. 200 with the updated item. |
| `POST /runner/transcript` | Send JSON `{turn,attempt?,file?,from?,jsonl}`, with raw JSONL in the UTF-8 string. Keep complete lines at part boundaries and each part at or below 1 MiB of raw UTF-8. Pair the stable file UUID with its byte offset for retries. 200 with `id,seq,work_item_id,attempt,turn,size,created_at`. A duplicate gives the original receipt. A new part after the item cap gives `seq:0,size:0`. |
| `PUT /runner/parked` | Empty request. 204 with no body. The first call sets `parked_since` for the desired run. Spend and authenticated MCP activity clear it. |

## Worker API

The Worker is whoever does the Work Item, today its runner. Paths below are
relative to `/worker/v1`. The token names the Work Item, so no path carries its
ID. Any other bearer receives 403, and a missing, invalid or expired one 401.
Headers, the `data` wrapper and errors are as under [REST](#rest). The
[Worker OpenAPI document](worker-openapi.yaml) describes these routes. The
[MCP server](#mcp) is under the same prefix.

| Call | Request and success |
| --- | --- |
| `GET /attachments/{sha256}` | 200 with raw input File bytes, stored media type, length and a quoted digest ETag. |
| `POST /spend` | Send `amount_nano,input_tokens,output_tokens,cache_read_tokens,cache_write_tokens,estimate,model`. Convert USD to whole nanodollars, rounding half up. 200 with the updated item and `filed,spend_report_id,amount_nano`. Zero yields `filed:false,spend_report_id:null,amount_nano:0` and creates no record. Counts above signed 64-bit max are clamped. A lost reply is ambiguous, so skip automatic retries for spend. |

## REST

The [REST OpenAPI document](openapi.yaml) describes these routes.
Paths below are relative to `/rest/v1`. Send `Accept: application/json`
for JSON responses, `Accept: */*` for raw downloads, and
`Content-Type: application/json` for JSON bodies.
Successful JSON responses wrap the payload under `data`. Errors use
`{"errors":{"detail":"…"}}` or field-message arrays under `errors` (422).
A 401 means the bearer is missing, invalid or expired. A 403 denies the
operation. A 404 covers missing or inaccessible resources. A 409 signals a
conflict. Bad input can return 400 and oversized requests can return 413.

| Call | Request and success |
| --- | --- |
| `GET /items/{id}` | 200 with the item detail. The item's runner bearer also gets `held_nano` and `unallocated_nano` next to `budget_nano` and `spent_nano`, all as integer nanodollars. These totals use the same allocation calculation as the `budget` tool. Spend includes descendant spend. Held is the sum of positive unspent budgets of open direct children. Unallocated can be negative. The paginated `GET /items/{id}/children` gives the direct-child allocation rows. |
| `POST /items/{id}/inbox` | Empty request. Reads up to 100 entries for the runner's item, oldest first. A budget pause leaves the entries unread. Otherwise the read advances the cursor. 200 with `entries[{seq,text}],pending,text`. The cursor is shared with MCP. `pending` counts the entries left unread. |
| `POST /items/{id}/blockers` | Send `reason` (at most 100 characters), `detail?` and `id?` (a `blk_` ID that makes the raise idempotent). 201 with the Blocker `id,item_id,reason,detail,raised_by,raised_at,cleared_at`. Only the Worker of the item may raise one. A child's Blocker goes to the parent's inbox. |
| `POST /items/{id}/blockers/{blocker_id}/clear` | Send `reason?`. 200 with the cleared Blocker. The Worker, the customer and members may clear it. |

### Work Item view and Files

The Work Item view includes `work_item_id,order_id,floor_id,floor_name,revision_id,revision_number,kind,title,request,attempt,
acceptance,state,pending,handoff_rounds,push_back_round,commitment,result,
budget_nano,spent_nano,customer_id,submitted_by,customer_station_name,
attachments,station,profile,stations,run`. The item states are
`in_handoff,pushed_back,in_work,paused,in_review,accepted,cancelled`.
Subtract `push_back_round` from `handoff_rounds` for rounds remaining.
The Floor name is current. The JSON integer `revision_number` comes from the
Work Order's pinned Revision.

- `station` has `id,name,title,job,prompt,mcp_servers`. The server list is
  an array of objects with only `name`, in declaration order, for the
  selected Codex or Claude Code Profile. With no declarations or any
  other selected harness, it is empty. Station topology and setup
  responses omit the list. `station.setup` is a script string or null. The
  runner uses it on initial assignment and keeps it out of model input.
- The selected `profile` is null or has
  `name,harness,model,effort,harness_settings`.
- `stations` lists allowed destinations in position and ID order.
  Each has `name,title,job,load,profiles`. Their profiles have
  `name,harness,model,effort,when,cost_hint,recommended`.
- `run` is null or the current Run: `number,state,session`. Its `state` and
  `session` are null or the stored facts. The state has
  `value,waiting_for,reason,crashes,run,since`. The session has
  `status,waiting_for,until,reason,retry,retries,turn,run,since`.
- `attachments` entries have `label,url,sha256,size,media_type`. For a File,
  require the exact path `/worker/v1/attachments/{sha256}`, then
  request it from the configured Matara origin with the item bearer and
  redirects disabled. Check the exact size and SHA-256 before writing the
  bytes to `<MATARUNNER_HOME>/inputs/<item-id>/<sha256>`. An external link
  has an absolute URL and null digest, size and media type. Pass it through
  without the bearer.

### Station setup

Before opening the transcript, starting ACP or reporting ready for work,
pass the script on standard input to `/bin/sh -s`. It runs as the harness user
with the same home and working directory. Files persist for the harness.
To set values for Codex or Claude Code and their tool shells, append lines to
the fresh private file named by `MATARA_ENV_FILE` during setup. Each line has
a POSIX variable name followed by `=` and a value. The runner splits at the
first `=` and reads the value literally, including any spaces or additional
`=` characters. Empty values are allowed, and the last assignment wins. A
malformed line or an assignment to a name starting with `MATARA_` fails setup
before the harness starts. The file contents stay private.

A warm wake or resume uses the existing setup results. A replacement
container runs the script for its new launch. Keep heartbeat and wake active
during setup.
Cancellation or shutdown stops and reaps the setup process group.

The setup shell and local Codex and Claude Code harnesses and tool shells
receive these values. These values take precedence over Profile environment.

| Variable | Source |
| --- | --- |
| `MATARA_URL` | Runner-side HTTP(S) origin without a trailing slash |
| `MATARA_FLOOR_NAME` | Work Item view `floor_name` |
| `MATARA_FLOOR_ID` | Work Item view `floor_id` |
| `MATARA_REVISION_ID` | Work Item view `revision_id` |
| `MATARA_REVISION` | Work Item view `revision_number` as a decimal string |
| `MATARA_STATION_NAME` | Work Item view `station.name` |
| `MATARA_STATION_ID` | Work Item view `station.id`, checked against launch config |
| `MATARA_WORK_ORDER_ID` | Work Item view `order_id` |
| `MATARA_WORK_ITEM_ID` | Work Item view `work_item_id`, checked against assignment |
| `MATARA_RUN` | Assigned launch generation as decimal |
| `MATARA_TOKEN` | Work Item bearer from the configured token file |

The setup shell also receives `MATARA_ENV_FILE`. For example,
`printf '%s\n' 'TICKETS_QUEUE=billing' >> "$MATARA_ENV_FILE"` gives the
harness and its tool shells `TICKETS_QUEUE=billing`.

A Station can use the script to provision a file through a declared Extension.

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

### Wake

Every connection starts with a `state` event carrying `{"state":"…"}`
followed by an `approval_changed` event carrying `{"revision":n}`.
Start no new turn while the state is `paused`.
An `inbox` event carries `{"pending":n}` if `n > 0`. Use the
initial state as a baseline and wake for a positive initial count.
Later state changes and changes to a positive inbox count wake the runner.
The server tracks zero counts silently. On `accepted` or `cancelled`, the
server sends the state and a matching terminal event then closes the stream.
This also applies when connecting during token grace.

The approval revision is the latest History sequence for an approval answer or
closure on this item, or zero. The server sends it when it increases and on every
reconnect. Use it to trigger the authoritative callback GET independently of
the inbox cursor.

Connections are independent. The server rechecks the bearer on History
notifications and idle keep-alives. Ignore unknown events and keep-alive
comments, which are sent after five seconds without a History notification.
Each event has one JSON data line and ends with a blank line.

```text
event: state
data: {"state":"in_work"}

event: approval_changed
data: {"revision":0}

event: inbox
data: {"pending":1}

: keep-alive

event: state
data: {"state":"cancelled"}

event: cancelled
data: {"state":"cancelled"}

```

Reconnect for a fresh snapshot on interruption or 30 seconds of stream
silence with 250 ms–10 s backoff. Keep a 60-second poll fallback while idle.

### Approval callbacks

Use the item bearer and `Accept: application/json`. JSON writes take a bare
object and use `Content-Type: application/json`. Paths below are relative to
`/runtime/v1` on the configured Matara origin.

| Method and path | Request and response |
| --- | --- |
| `PUT /runner/approval-diagnostics/{request_id}` | Send `run` and `tool_name`. Returns `204` on creation or an identical retry. |
| `POST /runner/approval-requests` | Send `run`, `request_id`, `tool_name`, `title`, `arguments`, `reason` and `offered_actions`. Returns the record under `data`, with `201` on creation or `200` on an identical retry. |
| `GET /runner/approval-requests/{id}?run={run}` | Returns `200` with the record under `data`. |
| `PUT /runner/approval-requests/{id}/close` | Send `run`. Withdraws a lost callback with `200` and the record under `data`. |

`run` is the runner's current generation, which the Runtime recorded when it
reported the Run or minted the token. A generation below the recorded one returns
409 `Approval run ended`. One above it returns 409
`Approval run is not running yet`: retry it.

Generate a fresh session UUID per ACP connection and assigned run. Read the
epoch and claim in the background. Retry “Approval run is not running yet”
while the connection lives. Retry a lost claim response with the original body.
A fenced owner stops approval handling for that connection.
A budget pause or a waited Ask leaves an existing callback and its ownership
live.

Generate one request UUID per callback and keep its raise body stable across
retries. Send `reject` plus `allow_once`, `allow_for_work_item`, or both.
`arguments` can be any JSON value, including null when
unavailable. `reason` can be null. Keep the native ACP option mapping and
responder in memory for the live connection.

When the harness offers no representable allow, decline the callback and PUT
the diagnostic with the callback's request UUID and a nonempty tool name.
Matara records an `approval_untranslatable` history event for the Work Item,
with one event per request UUID and Work Item. Reusing that UUID with a
different tool name conflicts. The diagnostic creates neither an ApprovalRequest
nor an approval wake hint.

Register for approval hints before raising. After the receipt, GET the
returned record ID immediately, on an approval hint or reconnect, and on the
`MATARUNNER_POLL_SECONDS` fallback (60 seconds by default). The record's
`state` is `waiting`, `answered` or `closed`. For `answered`, verify the
record ID and offered action and consume the responder once if its run and
connection are still live. Cancel the callback on `closed`, an ended or
replaced owner, `401`, `403`, or `404` after a receipt. Keep callbacks across
transient disconnects and retry transient HTTP failures with bounded request
timeouts. Withdraw lost callbacks when the ACP connection ends.

Users use a user bearer to list waiting requests at
`GET /rest/v1/approval-requests`, read a record at `GET /rest/v1/approval-requests/{id}`,
or answer it at `PUT /rest/v1/approval-requests/{id}/answer` with `{"action":"reject"}`.
The list accepts `work_order_id`, `limit` and `after`, and returns
`{"data":[…],"next_after":null}` on the last page.

Conflicts return `409` with `errors.detail`. Invalid input returns `422`
with field errors. An already answered request can still be read with the
user GET, including after its Run ends.

### Reports and retries

Session status-specific fields follow. A question mark indicates an optional
field. Deadlines are RFC 3339. For a model-account wait use
`waiting_for: "model_account"`.

| Status | Fields besides `status` and `run` |
| --- | --- |
| `working` | `turn?` |
| `idle` | `reason?` |
| `waiting` for a model account | `waiting_for,until?,reason?,turn?` |
| `waiting` for an approval | `waiting_for: "approval",turn` |
| `retrying` | `until,retry,retries,reason?,turn?` |
| `gave_up` | `reason,turn?,setup_output?` |

When setup fails, report the failure for the assigned run before starting the
harness. Send a plain reason and up to 2,000 Unicode characters from the end
of combined standard output and standard error. The report may use an empty
string. A successful script's output is discarded.

```json
{"status":"gave_up","run":1,"reason":"Station setup failed (exit status 7).","setup_output":"last lines\n"}
```

Use `Station setup failed (signal N).` for a signal and
`Station setup could not run.` with an empty tail for a spawn or pipe failure.
The reason becomes the detail of the Runtime's Blocker and goes to History. The tail is visible
to authorized users in item detail and list. It
stays out of report responses, runner item projections, History, the transcript,
model input and runner logs. Matara clears it when another report omits it or
when the Blocker is cleared.

After a raise receipt, report the approval wait with a positive turn. Report `working` again when the last callback is released
and the turn continues. Keep heartbeats and ACP updates active during the wait.

Keep the five-second heartbeat loop and send a beat on resume. The next
beat replaces a failed one. The runner drops a Session report refused with
409 and keeps the run from its explicit assignment. A 401 ends retries
with that credential. Coalesce Session updates and retry transport errors,
408, 429 and 5xx with 1–30 s exponential backoff.
Retry the same unacknowledged transcript part on those failures. Drop
permanently refused parts (400, 404, 413, 422) and treat 403 as denied.

Use a 10-second connect timeout. Request timeouts in seconds are setup 60,
Skill and File downloads 600, Work Item 60, heartbeat 5, Session 40, spend 60,
transcript 30 and parked 10. Startup read failures end the runner. After a turn, retry the
Work Item read at 1, 2, 4, 8 and 16 seconds.

## MCP

Configure the Streamable HTTP server `matara` at
`<matara-origin>/worker/v1/mcp`. Keep the bearer out of prompts,
arguments and logs. A Codex configuration can reference its environment.

```toml
[mcp_servers.matara]
url = "http://localhost:4000/worker/v1/mcp"
bearer_token_env_var = "MATARA_TOKEN"
```

For Claude Code, the runner uses an HTTP MCP server entry in the private
stdio ACP `session/new` or `session/resume` request. The entry has `name: "matara"`,
`type: "http"`, the URL above and
`headers: [{"name":"Authorization","value":"Bearer <runner-token>"}]`.
The runner supplies the actual bearer in this header and starts the adapter
with `MCP_PROTOCOL_NEGOTIATION=legacy`. This setup is separate from the
session's system prompt.

The server accepts an absent `Origin` or one matching the configured
Matara origin. The bearer names the Work Item. Any bearer that is not a
Worker's receives 403.

For a client that handles MCP directly, initialize with `2025-03-26`,
`2025-06-18` or `2025-11-25`. POST with `Content-Type: application/json`.
Request JSON replies with `Accept: application/json`. Including
`text/event-stream` can yield an SSE reply. Save the initialization
response's opaque `Mcp-Session-Id` and use it with the negotiated
`MCP-Protocol-Version` on later POST and DELETE calls. Use the initial
session ID for the whole session, including when a later SSE response
includes another ID. Reinitialize if the session is gone.

Send `notifications/initialized` (empty HTTP 202), then `tools/list` to
discover 19 tools, including `create_repository` and `repositories`.
The remote-ACP relay opens an authenticated upstream session with
`initialize` at version `2025-11-25`, sends `notifications/initialized`, and
includes the upstream session ID, version and bearer on subsequent calls.
It removes `params._meta["io.modelcontextprotocol/protocolVersion"]` and
`params._meta["io.modelcontextprotocol/clientCapabilities"]` from forwarded
requests because the upstream session has its own negotiation. It preserves
other metadata. On an upstream 404 it discards the cached session and
initializes again on the next request.

Use the input schemas from `tools/list`. Call `tools/call` with `params.name`
and an object in `params.arguments`. Tool input refusals return text with
`result.isError: true` and name the field, for example
“attachments[0].label is required.” A malformed arguments envelope produces a
JSON-RPC invalid-params error. Each attachment needs a label and either a File
SHA-256 or a URL. An Ask carries a question or a direction and stays open
until answered or until its Work Item is accepted or cancelled. When
asking your customer about an earlier Ask addressed to you with `ask`, set
`regarding` to the ID of that Ask. Call `answer` with the `ask_id` and
`answer` fields. Child allocation amounts accept exact USD numbers or strings
with up to two decimal places.

During a budget pause, the runner can read its Work Item, Work Order,
Stations, Repositories, Budget and inbox. Mutating tools return a refusal
explaining how the customer can restore access by adding budget. Inbox reads
then leave the cursor in place. Read the item or inbox before repeating a
stateful call after a lost reply.

Use the [wake](#wake) connection for state and inbox signals. The MCP endpoint
returns 405 for the optional GET stream. Tool responses travel on POST.

### Declared HTTP MCP servers

A Station in the Floor definition can declare `crm` as follows.

```yaml
mcp_servers:
  - name: crm
    url: http://host.docker.internal:8787/mcp
    headers:
      Authorization: { secret: crm-token }
      X-Tenant: acme
```

For a Work Item view with `"mcp_servers":[{"name":"crm"}]`, give the
harness a separate server named `crm` at
`<matara-origin>/work_items/<item-id>/mcp/crm`. Derive the address from
the configured Matara origin, the assigned item ID and the declared name.
Use the same item bearer as for `matara`.

For Claude Code, append an HTTP entry to both `session/new` and
`session/resume` with the item bearer in the private Authorization
header. For Codex, generate a native `[mcp_servers.crm]` table with that
URL and `bearer_token_env_var = "MATARA_TOKEN"`. The following Codex Profile settings apply to the `crm` server.

```json
{
  "mcp_approvals": {
    "crm": {
      "default_tools_approval_mode": "prompt",
      "tools": {
        "lookup": {"approval_mode": "approve"}
      }
    }
  }
}
```

The server-level default and each named tool's approval mode use Codex's
native `auto`, `writes`, `prompt` or `approve` values. The default and
the tools map are optional. Each named tool requires an `approval_mode`.
The built-in `matara` entry retains its `approve` default. Harness
permission requests still use the approval callbacks above. Station
declarations are supported for Codex and Claude Code. A Station with
any `remote-acp` Profile cannot declare external MCP servers.

Matara serves GET, POST and DELETE on the declared server route. The
item bearer selects the Station in the Work Order's frozen Revision.
Matara removes the runner Authorization header, adds the Station's
configured headers and resolves secret references for each request.
Configured header values are single-line ASCII. Matara forwards the
query and buffers up to 8,000,000 bytes of request body before forwarding
it. The upstream connection uses HTTP/1.1 over HTTP or HTTPS, with a
20-second connect timeout per address family. After connecting, Matara
sets no deadline for sending the request, awaiting final headers, or
reading any response body. Matara dispatches each request once. It
forwards MCP messages as opaque bytes, including progress notifications,
cancellation and tasks. Disconnecting the caller or ending the Work Item
(accepted or cancelled) releases the upstream connection. Closing the
connection cannot undo work already received by the server.

Matara relays the upstream status (including redirects and HTTP errors),
end-to-end headers (including MCP session headers) and body. The proxy
drops hop-by-hop headers, trailers and informational responses and
rejects protocol upgrades.

An invalid bearer receives 401. A user bearer, a Runtime bearer and the
runner token of another Work Item receive 403. An undeclared server receives
404. A method outside GET, POST and DELETE receives 405. An upstream path with an exact
`.` or `..` segment, including one exposed by percent decoding, receives 400
before dispatch. A missing Floor secret
receives 409 with the server and secret names. If a secret cannot be read
or upstream setup fails, a 502 reports that no request was sent. If a
request write or upstream response fails before Matara sends final
headers, a 502 reports that the call may have run. A Work Item that ends
before final headers receives 409, with the same distinction between
no dispatch and possible execution.

After final headers go out, HTTP cannot replace the response status.
For an incomplete response Matara resets the HTTP/2 stream or closes
the HTTP/1 connection without completing the advertised length or
sending the final chunk marker. An HTTP/1.0 response delimited only by
connection close cannot signal truncation separately from normal EOF.

## Git

For spawned Codex and Claude Code, pass
`http.<matara-origin>/.extraHeader` with `Authorization: Bearer <runner-token>`
and `http.<matara-origin>/.followRedirects=false` in `GIT_CONFIG_PARAMETERS`.
Keep the bearer out of clone URLs and agent-facing text. The `remote-acp`
relay authenticates MCP calls. Git commands on the remote agent host use
that host's own Git configuration and credentials.

`work_item` labels both the Work Item ID and the Work Order ID.
Use the complete clone URL printed by `create_repository` or `repositories`, of the form
`<matara-origin>/work_orders/<order-id>/git/<name>.git`. The agent uses
ordinary Git commands against them. Runner credentials grant clone, fetch
and push within their Work Order. On root return, deliverable Repositories
with refs are bundled as result Files.
