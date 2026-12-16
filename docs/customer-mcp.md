# Customer MCP

Connect a remote MCP client to `https://matara.example/mcp` with an existing Matara User bearer token. Send `Authorization: Bearer <USER_TOKEN>` on every request. For example, in Claude Code run:

```sh
claude mcp add --transport http matara https://matara.example/mcp --header "Authorization: Bearer <USER_TOKEN>"
```

Use the deployment's actual URL and keep the token private. The endpoint uses Streamable HTTP and supports protocol revisions `2025-03-26`, `2025-06-18`, `2025-11-25`, and `2026-07-28`. On the 2025 revisions, clients should initialize, send `notifications/initialized`, then send the negotiated protocol version and returned `Mcp-Session-Id` on subsequent calls. POST can return JSON or server-sent events. DELETE closes the session. After expiry, a server restart, or a 404 for an old session, initialize again. A new token for the same User can reuse a live session. `initialize` never negotiates `2026-07-28`.

## Protocol revision 2026-07-28

A `2026-07-28` client skips `initialize`, `notifications/initialized`, and sessions. Every request stands alone:

- POST each request with `MCP-Protocol-Version: 2026-07-28` and `Mcp-Method` set to the JSON-RPC method. A `tools/call` also sends `Mcp-Name` with the tool name. Headers that disagree with the body fail with `-32020` and HTTP 400.
- Put `io.modelcontextprotocol/protocolVersion` and `io.modelcontextprotocol/clientCapabilities` in `params._meta` of every request. Without them the request fails with `-32602`.
- Call `server/discover` to learn the supported revisions and capabilities. An unsupported version fails with `-32022` and lists the supported ones.
- No `Mcp-Session-Id` is returned or read, and there is nothing to DELETE.
- Each request is authorized by its own bearer token and runs as that token's User with that User's current role.

Tools, arguments, results, and errors are the same as on `2025-11-25`. Results also carry `resultType: "complete"` and the server's name and version under `_meta`.

## Work Order workflow

1. Call `list_floors` and use a returned Floor ID as `floor_id` in `create_work_order`. Supply `title`, `request`, and positive `budget_nano`. Omit `revision_id` to use the Floor's default Revision. If assigning a designated customer, supply either their `customer_id` or visible `customer_email`.
2. Keep the receipt's `work_order_id` and call `get_work_order` to inspect the root, its commitment and result, actions under `needs_you`, and recorded trouble. Monitor progress by repeating this call. Consult `root.returned_attempt` and `root.attempt` to tell whether a stored result belongs to the current attempt.
3. To respond to a question or direction, copy its `ask_id` from `needs_you.asks.data` and call `answer` with that ID and your answer. Call `amend_work_order` with a `work_order_id`, a reply, and any revised title, request, or acceptance criteria. Call `add_budget` with a nonzero `delta_nano`. Negative deltas reduce the budget. Increasing the budget above recorded spend can resume a budget-paused order.
4. When the state is `in_review`, inspect `root.result` and call `accept_work_order` or `reject_work_order`. Include a reason when rejecting. Rejection starts the next attempt. Use `cancel_work_order` with an optional reason to cancel an open order and its open descendants.

Use Work Order IDs for root actions and Ask IDs for answers. Any User can browse Floors and inspect Work Orders. Owners, Admins, and Members can submit and take root actions, including on orders submitted by others.

A Viewer can answer an open Ask addressed to them. Owners can answer any open User-addressed Ask. Everyone else can answer only their own. Root Asks go to the submitter. Each entry includes `work_item_id`, `asking_station_id`, `asked_to`, `text`, `wait`, `state`, and any related Ask ID (`regarding_id`). The answer receipt includes `ask_id`, `state`, `answer`, `answered_by`, and `answered_at`. Answered Asks drop out of `needs_you.asks`.

Approval requests go to the designated customer, or to the submitter if there is no designation. Owners can see all waiting approval requests. Handle approval decisions in the web UI, CLI, or [REST API](openapi.yaml). Use CLI or REST to upload and download Files. `create_work_order` can reference existing attachable Files by SHA-256 or add HTTP(S) links.

## Workbench Providers

Owners manage Workbench Providers with `list_workbench_providers`, `get_workbench_provider`, `create_workbench_provider`, `update_workbench_provider` and `delete_workbench_provider`. Set Floor grants as `floor_grants`, a list of `{"floor_id": "..."}` objects, on create or update. On update, the list replaces all grants, `[]` removes them, and omitting it keeps them. `list_workbench_providers` returns every provider in one response.

## Amounts and pages

Send monetary amounts as exact JSON integer tokens in nanodollars. USD 1 equals 1,000,000,000 nanodollars. The resulting budget must be between 1 and 9,223,372,036,854,775,807 inclusive. Use a lossless JSON parser and serializer for integers above 2^53−1 or below −(2^53−1).

Pages have `data` and `next_after`. To continue `list_floors`, pass its `next_after` as `after`. In `get_work_order`, use `asks_after`, `approvals_after`, and `trouble_after` with the corresponding page's `next_after`. Each cursor is exclusive in ascending UUID order. A null `next_after` ends that page sequence. An omitted cursor starts its collection from the beginning. `limit` defaults to 50 and accepts 1–100, independently for each included collection. Each call reads current data, so changes between calls can affect later pages.

## Results and errors

Each call runs inline. Parse the full JSON object in the response's text content block. On every revision after `2025-03-26`, the same object is also in `structuredContent`. This is an example of a successful submit receipt with `isError: false`:

```json
{
  "work_order_id": "019b0000-0000-7000-8000-000000000001",
  "root_item_id": "019b0000-0000-7000-8000-000000000002",
  "state": "in_handoff",
  "attempt": 1,
  "budget_nano": 1000000000,
  "spent_nano": 0
}
```

A recognized tool's argument or domain failure has `isError: true`. For example:

```json
{
  "code": "invalid_input",
  "message": "Invalid input",
  "fields": {"delta_nano": ["must be nonzero"]}
}
```

Domain errors such as `forbidden`, `not_found`, or `rule` have `fields: null`. Read the error message and inspect current Work Order state before retrying a write.
