# Runner API

## What the runner does

1. Read `MATARUNNER_MATARA_URL` and `MATARUNNER_STATION_ID`. Read the
   bearer from the file named by `MATARUNNER_RUNNER_TOKEN_FILE`.
   Use `MATARUNNER_WORK_ITEM_ID` and `MATARUNNER_RUN` for a fixed launch,
   or take the item ID and run from the listener assignment described below.
2. Use `Authorization: Bearer <runner-token>` on every call to Matara, including
   downloads, wake and MCP. Start the direct heartbeat and open wake as soon
   as the assignment is known. Use its run for heartbeat and Session reports.
3. Read Station setup and download its Skills in setup order. Validate size,
   SHA-256 and archive contents before unpacking. Read the agent view, check
   its Station ID, and download attached Files into the runner before passing
   local paths to the agent.
4. Start the harness selected by the agent view. Configure spawned Codex and
   Claude Code for Git and give each the `matara` MCP server and its bearer
   through private harness configuration. For `remote-acp`, authenticate
   the relay's upstream MCP requests and maintain a session in Matara.
5. Report Session changes and file transcript parts and spend. Report parked
   at idle points. Refresh the agent view when wake signals work and poll
   while idle as a fallback.
6. On acceptance, refresh the agent view and exit. On cancellation, stop the
   active turn, file final reports, and exit.

## Launch assignment

The Runtime reads launch details from `GET /rest/v1/floors/{id}/runs`
and sends an empty `POST /rest/v1/items/{id}/runner-token` for each launch.
The mint returns HTTP 201 with `data.id` and `data.token`. See the
[Runtime API](runtime-api.md).

The Runtime chooses `max(actual.run + 1, wanted.run)`, treating missing
Actual as run 0. The first launch uses run 1 when Wanted starts at run 0.
The Runtime reports Actual as running before creating the container and
gives that generation to the runner. Matara accepts
heartbeat, Session and Actual reports at or above stored `actual.run`. A lower
generation returns 409 without changing the item. `wanted.run` requests a
replacement. Minting for an accepted or cancelled item returns 409. Existing
item tokens expire one hour after acceptance or cancellation, leaving time for
final reads and reports.

The container receives `MATARUNNER_MATARA_URL`, `MATARUNNER_STATION_ID`,
`MATARUNNER_WORK_ITEM_ID`, `MATARUNNER_RUN` and
`MATARUNNER_RUNNER_TOKEN_FILE=/run/matara/token`. Copy the token file before
start, owned by UID 1000 with mode 0400. The runner trims surrounding
whitespace from the file.

With `MATARUNNER_LISTEN` and no fixed item, wait for `GET /readyz` to
return 200 after Station setup, then send `POST /work_item` with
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

## REST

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
| `GET /stations/{sid}/setup` | 200 with `station_id,floor_revision_id,load_on_start[],skills[{name,sha256,size}]`. Intersect `load_on_start` with the assigned Skill names. |
| `GET /revisions/{floor_revision_id}/skills/{name}` | 200 with gzip bytes, length and a quoted digest ETag. |
| `GET /items/{id}/agent` | 200 with the agent view described below. This read preserves the parked mark and inbox cursor. |
| `GET /items/{id}/attachments/{sha256}` | 200 with raw input File bytes, stored media type, length and a quoted digest ETag. |
| `GET /items/{id}` | 200 with the item detail. The item's runner bearer also gets `held_nano` and `unallocated_nano` next to `budget_nano` and `spent_nano`, all as integer nanodollars. These totals use the same allocation calculation as the `budget` tool. Spend includes descendant spend. Held is the sum of positive unspent budgets of open direct children. Unallocated can be negative. The paginated `GET /items/{id}/children` gives the direct-child allocation rows. |
| `POST /items/{id}/inbox` | Empty request. Reads up to 100 entries for the runner's item, oldest first. A budget pause leaves the entries unread. Otherwise the read advances the cursor. 200 with `entries[{seq,text}],pending,text`. The cursor is shared with MCP. `pending` counts the entries left unread. |
| `GET /items/{id}/wake` | Send `Accept: text/event-stream`. Read the response as SSE. |
| `PUT /items/{id}/heartbeat` | Send `{"run":0}` for assignment run 0. 200 with the item and `heard:{at,run}` when active. The first direct heartbeat selects direct silence tracking for the item. |
| `PUT /items/{id}/session` | Send `status,run` and the status-specific fields below. 200 with the updated item. |
| `POST /items/{id}/spend` | Send `amount_nano,input_tokens,output_tokens,cache_read_tokens,cache_write_tokens,estimate,model`. Convert USD to whole nanodollars, rounding half up. 200 with the updated item and `filed,spend_report_id,amount_nano`. Zero yields `filed:false,spend_report_id:null,amount_nano:0` and creates no record. Counts above signed 64-bit max are clamped. A lost reply is ambiguous, so skip automatic retries for spend. |
| `POST /items/{id}/transcript` | Send JSON `{turn,attempt?,file?,from?,jsonl}`, with raw JSONL in the UTF-8 string. Keep complete lines at part boundaries and each part at or below 1 MiB of raw UTF-8. Pair the stable file UUID with its byte offset for retries. 200 with `id,seq,work_item_id,attempt,turn,size,created_at`. A duplicate gives the original receipt. A new part after the item cap gives `seq:0,size:0`. |
| `PUT /items/{id}/parked` | Empty request. 204 with no body. The first call sets `parked_since` for the wanted run. Spend and authenticated MCP activity clear it. |

### Agent view and Files

The agent view includes `work_item_id,order_id,kind,title,request,attempt,
acceptance,state,pending,handoff_rounds,push_back_round,commitment,result,
budget_nano,spent_nano,customer_id,submitted_by,customer_station_name,
attachments,station,profile,stations,actual,session`. The item states are
`in_handoff,pushed_back,in_work,paused,in_review,accepted,cancelled`.
Subtract `push_back_round` from `handoff_rounds` for rounds remaining.

- `station` has `id,name,title,job,prompt`.
- The selected `profile` is null or has
  `name,harness,model,effort,harness_settings`.
- `stations` lists allowed destinations in position and ID order.
  Each has `name,title,job,load,profiles`. Their profiles have
  `name,harness,model,effort,when,cost_hint,recommended`.
- `actual` and `session` are null or the stored item facts. Actual has
  `value,waiting_for,reason,crashes,run,since`. Session has
  `status,waiting_for,until,reason,retry,retries,turn,run,since`.
- `attachments` entries have `label,url,sha256,size,media_type`. For a File,
  require the exact item-relative attachment path from the table, then
  request it from the configured Matara origin with the item bearer and
  redirects disabled. Check the exact size and SHA-256 before writing the
  bytes to `<MATARUNNER_HOME>/inputs/<item-id>/<sha256>`. An external link
  has an absolute URL and null digest, size and media type. Pass it through
  without the bearer.

### Wake

Every connection starts with a `state` event carrying `{"state":"…"}`
followed by an `approval_changed` event carrying `{"revision":n}`.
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
`/rest/v1` on the configured Matara origin.

| Method and path | Request and response |
| --- | --- |
| `GET /items/{item_id}/approval-session` | Query `run`. Returns `200` with `data.epoch`. |
| `PUT /items/{item_id}/approval-session` | Send `run`, `runner_session_id` and `expected_epoch`. Returns `200` with `data` containing `run`, `runner_session_id` and `epoch`. |
| `DELETE /items/{item_id}/approval-session` | Query `run` and `runner_session_id`. Releases ownership and closes waiting callbacks with `204`. |
| `PUT /items/{item_id}/approval-diagnostics/{request_id}` | Send `run`, `runner_session_id` and `tool_name` under the same ownership fence. Returns `204` on creation or an identical retry. |
| `POST /items/{item_id}/approval-requests` | Send `run`, `runner_session_id`, `request_id`, `tool_name`, `title`, `arguments`, `reason` and `offered_actions`. Returns the record under `data`, with `201` on creation or `200` on an identical retry. |
| `GET /items/{item_id}/approval-requests/{id}` | Query `run` and `runner_session_id`. Returns `200` with the record under `data`. |
| `PUT /items/{item_id}/approval-requests/{id}/close` | Send `run` and `runner_session_id`. Withdraws a lost callback with `200` and the record under `data`. |

Generate a fresh session UUID per ACP connection and assigned run. Read the
epoch and claim in the background. Retry “Approval run is not running yet”
while the connection lives. Retry a lost claim response with the original body.
A fenced owner stops approval handling for that connection.
Changes to Wanted alone, such as a budget pause or a waited Question, leave
an existing callback and its ownership live.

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
timeouts. Withdraw lost callbacks and release the session when the ACP
connection ends.

People use a person bearer to list waiting requests at
`GET /approval-requests`, read a record at `GET /approval-requests/{id}`,
or answer it at `PUT /approval-requests/{id}/answer` with `{"action":"reject"}`.
The list accepts `work_order_id`, `limit` and `after`, and returns
`{"data":[…],"next_after":null}` on the last page.

Conflicts return `409` with `errors.detail`. Invalid input returns `422`
with field errors. An already answered request can still be read with the
person GET, including after its runner session ends.

### Reports and retries

Session status-specific fields follow. A question mark indicates an optional
field. Deadlines are RFC 3339. For a model-account wait use
`waiting_for: "model_account"`.

| Status | Fields besides `status` and `run` |
| --- | --- |
| `working` | `turn?` |
| `idle` | `reason?` |
| `waiting` for a model account | `waiting_for,until?,reason?,turn?` |
| `waiting` for an approval | `waiting_for: "approval",turn,runner_session_id` |
| `retrying` | `until,retry,retries,reason?,turn?` |
| `gave_up` | `reason,turn?` |

After a raise receipt, report the approval wait with the owning session UUID
and a positive turn. Report `working` again when the last callback is released
and the turn continues. Keep heartbeats and ACP updates active during the wait.

Keep the five-second heartbeat loop and send a beat on resume. The next
beat replaces a failed one. The runner drops a Session report refused with
409 and keeps the run from its explicit assignment. A 401 ends retries
with that credential. Coalesce Session updates and retry transport errors,
408, 429 and 5xx with 1–30 s exponential backoff.
Retry the same unacknowledged transcript part on those failures. Drop
permanently refused parts (400, 404, 413, 422) and treat 403 as denied.

Use a 10-second connect timeout. Request timeouts in seconds are setup 60,
Skill and File downloads 600, agent 60, heartbeat 5, Session 40, spend 60,
transcript 30 and parked 10. Startup read failures end the runner. After a turn, retry the
agent view at 1, 2, 4, 8 and 16 seconds.

## MCP

Configure the Streamable HTTP server `matara` at
`<matara-origin>/work_items/<item-id>/mcp`. Keep the bearer out of prompts,
arguments and logs. A Codex configuration can reference its environment.

```toml
[mcp_servers.matara]
url = "http://localhost:4000/work_items/<item-id>/mcp"
bearer_token_env_var = "MATARUNNER_RUNNER_TOKEN"
```

For Claude Code, the runner uses an HTTP MCP server entry in the private
stdio ACP `session/new` or `session/resume` request. The entry has `name: "matara"`,
`type: "http"`, the URL above and
`headers: [{"name":"Authorization","value":"Bearer <runner-token>"}]`.
The runner supplies the actual bearer in this header and starts the adapter
with `MCP_PROTOCOL_NEGOTIATION=legacy`. This setup is separate from the
session's system prompt.

The server accepts an absent `Origin` or one matching the configured
Matara origin. The bearer must belong to the item in the URL. A runner
bearer for a different item receives 404 and a person or runtime bearer
receives 403.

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
SHA-256 or a URL. The `regarding` field on `ask` takes an earlier open
Question's ID. Child allocation amounts accept exact USD numbers or strings
with up to two decimal places.

During a budget pause, the runner can read its Work Item, Work Order,
Stations, Repositories, Budget and inbox. Mutating tools return a refusal
explaining how the customer can restore access by adding budget. Inbox reads
then leave the cursor in place. Read the item or inbox before repeating a
stateful call after a lost reply.

Use the REST wake connection for state and inbox signals. The MCP endpoint
returns 405 for the optional GET stream. Tool responses travel on POST.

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
