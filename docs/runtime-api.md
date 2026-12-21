# What a runtime does

1. Read one installation-wide Runtime token from a file and use it to list Floors.
2. Read the runs for each Floor.
3. Use the desired state and the state to decide which runners to start, keep running,
   replace or stop. Read a Run's Station and its Revision for the Station name and the
   image.
4. Mint a Work Item token bound to the assigned generation for each runner
   you start, and pass it to that runner.
5. Report changes to the Run's state. Each runner sends its own heartbeat.

Run `bin/runtime-token OWNER_EMAIL FILE` from the Matara release with access
to the release database. The email must identify an existing owner. The command
writes the bearer token to a new private file. Send it as
`Authorization: Bearer <runtime-token>` on every call below. Paths use
`/runtime/v1`. Send `Content-Type: application/json` with JSON bodies.
The [Runtime OpenAPI document](runtime-openapi.yaml), also served at
`/runtime/v1/openapi.json`, describes these routes.

These routes serve only a Runtime token: a user or runner token receives
403, and an invalid token 401. A Runtime token receives 403 on the REST API
under `/rest/v1`, on the MCP and Extension routes, on the Git routes and on the
runner's own routes under `/runtime/v1/runner`, which serve only a runner token.
See [Run reports](runner-api.md#run-reports).

Both lists return `{data, next_after}`, ordered by ascending ID. The default
page size is 50. Pass `next_after` as `?after=...` until it is null.

## Launch generations

Use `max(state.run + 1, desired_state.run)`, treating a missing state as run 0.
The first launch uses run 1 when the desired state starts at run 0. Report the state as
running before creating the container, and pass the same generation to the
runner as `MATARA_RUN`.
For ordinary reports, a generation below stored `state.run` returns 409
without changing the item. `desired_state.run` requests a replacement. Image
rejections also observe the desired state's generation floor.

Keep the item's home and work volumes when replacing a runner. Session
recovery belongs to the runner. Matara raises a Blocker on the Work Item for
an image rejection, a give-up, repeated crashes and a Run found not responding
too often, as the runner of the Work Item, and starts no new Run while it
is open. The not-responding detail reports the count and the heartbeat
threshold in seconds.
A member or the customer may clear it through
`POST /rest/v1/items/{id}/retry`, which clears the Runtime's Blocker,
or `POST /rest/v1/items/{id}/blockers/{blocker_id}/clear`.

Provide `MATARA_URL`, `MATARA_RUN`,
`MATARA_STATION_ID`, `MATARA_WORK_ITEM_ID`, and
`MATARUNNER_RUNNER_TOKEN_FILE=/run/matara/token` to the runner container.
Copy its token to that file before start, owned by UID 1000 with mode `0400`.
The runner uses that bearer and its assignment to populate the
[Station setup and harness environment](runner-api.md#station-setup).

## List Floors

```http
GET /runtime/v1/floors HTTP/1.1
Authorization: Bearer <runtime-token>
```

```json
{
  "data": [{
    "id": "019adaa0-0000-7000-8000-000000000001",
    "name": "Build",
    "top_group_name": "build",
    "default_revision_id": "019adaa0-0000-7000-8000-000000000002"
  }],
  "next_after": null
}
```

## List a Floor's runs

The list includes a Work Item until its desired state and state are both stopped.
The state can be null. The desired state follows the Work
Item's state: `running` while it is `in_handoff` or `in_work`, `idle` with
`reason: "customer"` while it is `pushed_back` or `in_review`, `idle` with
`reason: "budget"` while it is `paused`, and `stopped` once it has ended. While the
Runtime's Blocker is open and the Work Item is not stopped, the desired state is `idle`
with `reason: "held_<reason>"`, where the reason is `gave_up`, `crashes`,
`not_responding` or `image_incompatible`, and the Blocker's detail in `detail`.

```http
GET /runtime/v1/floors/019adaa0-0000-7000-8000-000000000001/runs HTTP/1.1
Authorization: Bearer <runtime-token>
```

```json
{
  "data": [{
    "work_item_id": "019adaa0-0000-7000-8000-000000000004",
    "station_id": "019adaa0-0000-7000-8000-000000000003",
    "desired_state": {
      "value": "running", "run": 0, "since": "2026-11-29T14:10:00Z",
      "reason": null, "detail": null
    },
    "state": null
  }],
  "next_after": null
}
```

## Read a Station and a Revision

`GET /runtime/v1/stations/{id}` returns the Station with its MCP servers by name only,
in `mcp_server_names`. `GET /runtime/v1/revisions/{id}` returns the Revision. The image
is `runtime.docker.image` on the Station's Revision, when it is a string. Both are
frozen once a Work Order uses them, so a Runtime may keep them.

## Mint a runner token

Send the positive integer generation assigned as `MATARA_RUN`. The token names
the runner of this Work Item and carries no generation. Minting records the
generation, which Extension calls then carry even before a report. A background
job revokes the item's earlier tokens, including those for the same Run, and
closes waiting approval requests from older Runs. A generation below the recorded one, and a Work Item that is accepted or
cancelled, return 409.

Report the Run as running before minting its token: minting raises
`desired_state.run` to the generation it records.

```http
POST /runtime/v1/items/019adaa0-0000-7000-8000-000000000004/runner-token HTTP/1.1
Authorization: Bearer <runtime-token>
Content-Type: application/json

{"run":1}
```

HTTP 201

```json
{"data":{"id":"019adaa0-0000-7000-8000-000000000005","token":"<runner-token>"}}
```

## Report the Run's state

Ordinary reports use `running`, `waiting`, `suspended`, `stopped`, or
`crashed` for `value`.
Send `waiting_for` only with `waiting`, where it is required. The report
also accepts `reason` and `crashes`. Send `run` explicitly when launching.
If omitted, the report keeps the stored generation, or uses zero for an item
without a state.

```http
PUT /runtime/v1/items/019adaa0-0000-7000-8000-000000000004/run/state HTTP/1.1
Authorization: Bearer <runtime-token>
Content-Type: application/json

{"value":"running","run":1}
```

HTTP 200 (selected response fields)

```json
{
  "data": {
    "id": "019adaa0-0000-7000-8000-000000000004",
    "state": {
      "value": "running", "run": 1, "since": "2026-11-29T14:10:01Z",
      "crashes": 0, "waiting_for": null, "reason": null
    }
  }
}
```

### Report a Station image rejection

Report `image_incompatible` when the Runtime definitively rejects the Station
image for this launch. Use the generation planned for the launch, or the
assigned generation if container start already began. Send the positive
integer `run` explicitly and give a nonblank human-readable `reason` of at most
2,000 characters. Matara trims surrounding whitespace. Omit `waiting_for` and
`crashes`. Matara retains the existing crash count.

```json
{"value":"image_incompatible","run":17,"reason":"The Station image cannot execute /bin/sh."}
```

A new rejection requires the desired state to be `running`. The response immediately
shows the typed state and the runner's `blocker` with reason
`image_incompatible` and the reason in `detail`; the runs list shows the desired state
`idle` with reason `held_image_incompatible` and the same detail. Repeating
the same generation and reason leaves the Blocker and history unchanged.
Reports below either generation floor return 409, as do new rejections while
the desired state is idle or stopped. While the Blocker is open, late launch reports
cannot replace the typed state. Report `stopped` normally for terminal
cleanup.

Clearing any runner Blocker leaves `desired_state.run` above the Run that was
blocked, so heartbeats and reports naming that Run or an older one return 409.
After a rejected image, the next launch checks the image again with a fresh
generation and keeps the item's home and work volumes.
