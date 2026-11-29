# Matara

The Matara backend: Work Orders, Floors, Stations, Outcomes and their History, over a REST API
(`/rest/v1`), Server-Sent Events and a WebSocket (`/websocket/v1`), plus the sign-in and account pages. One Rust
binary (axum, tokio, sqlx) on Postgres 18. It covers Work Orders and Work Items with handoff, cancel and a run
record, Station configuration and Questions, stored Files and Skills, and Work Item cursors and Repositories.

Decisions are recorded in [`docs/adr/`](docs/adr/).

## Concepts

- **Work Order**: the root Work Item of a tree of work, submitted by a User or a Service Account against a Floor.
- **Floor**: what Work Orders run on: a set of Stations, kept in Floor Revisions, with the Files and git
  repositories of its work.
- **Station**: a role on a Floor with a title, a job, a prompt and run profiles. A Station supplies Work Items and
  may order child Work Items from other Stations.
- **Station Worker**: the Service Account bound to one Station, through which the agent of that Station reads and
  acts for that Station only.
- **Work Item**: a unit of work with a State (such as `in_handoff`, `in_work`, `in_review`, `accepted`), a customer
  (who asked for it) and a supplier (the Station that does it). A Work Order is the root; Stations create the
  children below it.
- **History**: the append-only record of the Events of a Work Order, ordered by `seq`; also streamed over SSE and
  the WebSocket.
- **Revision** (Floor Revision): a version of a Floor, holding its Stations, Skills and settings. It is frozen when
  a Work Order is submitted on it; a fork copies it into a new, editable one.
- **Service Account**: an identity for software rather than a person. It is bound to a Station (a Station Worker) or
  has a role and may be granted a Floor to run or to serve.
- **API Token**: the secret (`mtr_...`) a User or Service Account sends as `Authorization: Bearer` to the REST API.
  It has scopes within what its holder may do, and may expire.

## Install

`mise.toml` and `rust-toolchain.toml` pin Rust 1.100.0 (rustfmt, clippy), Postgres 18.7, Node 24 and uv. The node
needs [mise](https://mise.jdx.dev); everything else comes from it:

```sh
mise install        # Rust, Postgres 18.7 (initdb, pg_ctl, psql), Node, uv
```

Node is only used by `scripts/` (AsyncAPI validation, `npm install` there) and uv only by the acceptance suite
(`acceptance/`). Running Matara needs just the binary and a Postgres 18 it can reach.

## Run

Start a Postgres (skip this when you have one) and create the database, then start Matara. A copy-paste example
with a throwaway cluster on a unix socket:

```sh
export PGDATA=$PWD/.pgdata PGHOST=$PWD/.pgsock
mkdir -p "$PGHOST"
initdb -D "$PGDATA" -U matara --auth=trust
pg_ctl -D "$PGDATA" -o "-k $PGHOST -c listen_addresses=''" -l "$PGDATA/log" start
createdb -U matara matara

export DATABASE_URL="postgres://matara@localhost/matara?host=$PGHOST"
export MATARA_BASE_URL=http://localhost:8080
export MATARA_SECRET_KEY=$(head -c 32 /dev/urandom | base64)      # keep it: it seals stored data (see Notes)
export MATARA_BOOTSTRAP_ADMIN_EMAIL=owner@example.com             # the first Owner, see below
export MATARA_BOOTSTRAP_ADMIN_PASSWORD='a long password, 12+ chars'
cargo run --locked                  # = `matara serve`; or run target/debug/matara
```

Then open `http://localhost:8080/auth/sign-in`. Stop Postgres with `pg_ctl -D "$PGDATA" stop`. A Postgres over TCP
works the same: `DATABASE_URL=postgres://user:pass@host/matara`.

Boot order: configuration → logging → database pool → migrations (`sqlx::migrate!`, applied before the listener
opens; concurrent boots are safe) → background jobs → listen. SIGTERM and SIGINT stop the server gracefully
(10 s drain). An invalid configuration stops boot with a message that names each bad variable and never prints a
secret.

| Command | What it does |
|---|---|
| `matara` / `matara serve` | Run the server. |
| `matara openapi` | Print the OpenAPI 3.1 document (server URL from `MATARA_BASE_URL`, required and validated like `serve`). |
| `matara asyncapi` | Print the AsyncAPI 3.0 document. |
| `matara owner-token --name <name> [--replace]` | Get the Owner's API Token of that name without a browser (see [First Owner](#first-owner)). |

| Route | Answer |
|---|---|
| `GET /healthz` | `200 {"status":"ok"}` while the process serves; no database access. |
| `GET /readyz` | `200` with `checks` for `database`, `migrations` and `oidc` (`disabled` when OIDC is off, `ok` when its discovery and JWKS are loaded); `503` Problem `unavailable` with the same `checks` otherwise. |
| `GET /rest/v1/openapi.json` | The OpenAPI 3.1 document (public); every REST operation and the SSE stream. |
| `GET /rest/v1/work_orders/{id}/history/stream` | The SSE stream of a Work Order's History (API Token). |
| `/websocket/v1` | The WebSocket (upgrade; see below). |
| `GET /websocket/v1/asyncapi.json` | The AsyncAPI 3.0 document (public; generated from the message types in `http::ws::messages`). |

Every error is an `application/problem+json` Problem (RFC 9457) with a stable `code`, including unknown routes,
malformed bodies, 405, 406, 413, 415 and panics. Every response carries `X-Request-Id`.

## First Owner

The Instance starts without Users. The first Owner is created at boot by one of two settings (only when no Owner
exists yet; once an Owner exists both are ignored):

- `MATARA_BOOTSTRAP_ADMIN_EMAIL` and `MATARA_BOOTSTRAP_ADMIN_PASSWORD` (both or neither; needs
  `MATARA_AUTH_PASSWORD_ENABLED=true`): the Owner is created at boot and signs in with that email and password.
- `MATARA_BOOTSTRAP_ADMIN_ISSUER` and `MATARA_BOOTSTRAP_ADMIN_SUB` (both or neither; needs OIDC): the first sign-in
  through OIDC whose ID token has that `iss` and `sub` becomes the Owner.

To get the Owner's first API Token without a browser (a setup tool such as `matara docker up`), run
`matara owner-token --name <name>` with the engine's own environment, for example
`docker compose exec -T matara matara owner-token --name matara-cli` ([ADR-0025](docs/adr/0025-owner-token-command.md)). It applies the migrations, makes
the bootstrap Owner when it is configured and missing, and prints one JSON object on stdout:

- `{"status":"created","id","name","scopes","token"}`: the Owner had no usable (unrevoked, unexpired) token of that
  name; one was made with every scope of the Owner's role and no expiry. `token` is the secret, shown only here.
- `{"status":"exists","id","name"}`: the Owner has one; nothing was made or changed. Safe to run on every start.
- With `--replace`: `{"status":"replaced",...,"token","revoked":[ids]}` revokes the Owner's usable tokens of that
  name and makes a new one (for a tool that lost its copy); with none to revoke it is `created`.

With no Owner (no bootstrap configured, no OIDC Owner yet) or a bad `--name` it exits 1 and makes nothing; bad
arguments exit 2. It reads the same configuration as `serve` (all of it, validated the same way), so it runs where
the engine runs, with its environment; it needs the database and `MATARA_SECRET_KEY`, so only who runs the engine
can use it. No route changed. Other
components get their own identities over REST with that token, for example an admin Service Account
(`POST /rest/v1/service_accounts {"name":"matara-docker","role":"admin"}`, then its `api_tokens`).

## OIDC

Any standard OpenID Connect provider (authorization code flow with PKCE S256, discovery, signed ID tokens):

1. Register Matara as a confidential client at the provider. The redirect URI is
   `<MATARA_BASE_URL>/auth/oidc/callback` (or `MATARA_OIDC_REDIRECT_URI`, which must be on the same origin).
2. Set `MATARA_OIDC_ISSUER` (the exact issuer, discovery is read from `<issuer>/.well-known/openid-configuration`),
   `MATARA_OIDC_CLIENT_ID` and `MATARA_OIDC_CLIENT_SECRET`. The sign-in page then offers "Sign in with
   `MATARA_OIDC_DISPLAY_NAME`". Set `MATARA_AUTH_PASSWORD_ENABLED=false` for OIDC only.
3. Scopes: `MATARA_OIDC_SCOPES` (default `openid email profile`). Add `offline_access` when the provider needs it to
   issue a refresh token: Matara then ends a Session when the provider refuses the refresh.
4. Roles: new Users get `MATARA_DEFAULT_ROLE`. With `MATARA_OIDC_ROLE_CLAIM` (a claim holding a string or an array
   of strings) and `MATARA_OIDC_ROLE_MAP` (`claim-value=role,...`, roles `admin`, `member`, `viewer`; never
   `owner`) the role follows the claim at each sign-in (the Owner's role is never changed this way).
5. Logout: signing out is RP-initiated when the provider's discovery document has an `end_session_endpoint`
   (Matara sends `id_token_hint` and a `post_logout_redirect_uri`); otherwise it lands on `/auth/signed-out`.

## API Tokens

- **A User**: sign in, open `/account`, "New token" (`/account/tokens/new`), choose a name, scopes and an optional
  expiry. The secret (`mtr_…`) is shown once. Or over REST with an admin-scoped token:
  `POST /rest/v1/me/api_tokens {"name","scopes","expires_at"?}` with an `Idempotency-Key` header. Scopes: `read`,
  `work`, `outcomes:write`, `floors:write`, `admin`; they stay within what the User's role and the creating token
  allow, and an error names the offending element (`/scopes/<index>`, sub-code `scope_exceeds_holder`).
- **A Station Worker**: an admin creates a Service Account bound to a Station,
  `POST /rest/v1/service_accounts {"name","station_id"}`, then
  `POST /rest/v1/service_accounts/{id}/api_tokens {"name","scopes":["read","work"]}`. The Worker sends it as
  `Authorization: Bearer <token>` and acts for that Station only.
- Revoke with `DELETE /rest/v1/me/api_tokens/{id}` or `DELETE /rest/v1/api_tokens/{id}` (admin), or on `/account`.

REST authenticates only by `Authorization: Bearer`; a Session cookie is never accepted there.

## Stations, profiles and Questions

What an agent needs to run as a Station ([ADR-0016](docs/adr/0016-station-profiles-and-prompt-visibility.md)):

- **Station fields**, on the Floor Revision (frozen on submission, copied by a fork): `title` (≤ 200), `job` (≤ 500),
  `prompt` (≤ 10,000) and `profiles`, an ordered list of `{name, harness, harness_settings, model, effort, when,
  cost_hint, recommended}`. `name` is a Key unique within the Station; a non-empty list has exactly one
  `recommended`. Harness, model and effort are opaque strings. Set them with `POST /stations` or
  `PATCH /stations/{id}`.
- **Harness settings**: `harness_settings` is an object of at most 65,536 bytes as JSON, `{}` when not given.
  Matara checks nothing else: the runner's adapter for the profile's `harness` reads it and refuses what it does not
  understand. For `claude_code` it is `{settings_json, subagents, builtin_skills}`: `settings_json` is the Claude
  Code settings.json of the Station's sessions, `subagents` (default `true`) whether they may start subagents, and
  `builtin_skills` which of Claude Code's bundled skills (`loop`, `code-review`, …) they may load. Which built-in
  skills exist is the harness's business, so Matara never lists or checks them.
- **Runtime**: `runtime` on the Floor Revision (default `{}`, frozen on submission, copied by a fork) holds the
  settings of the components that run the Floor, keyed by component name, e.g. `{"docker": {"image": "..."}}`.
  Set it with `PATCH /floor_revisions/{id} {"runtime": {...}}` while unfrozen; a PATCH replaces the whole object. It
  must be an object of at most 65,536 bytes as JSON. Matara stores and returns it and reads nothing inside: the
  component named by a key reads and validates its own. Every identity that can read the Revision sees it: the
  Service Accounts that run or serve the Floor and also the Station Workers of the Floor, that is the agents. So
  `runtime` must never hold secrets such as registry passwords.
- **Skills loaded on start**: `load_on_start` on the Floor Revision (default `[]`, frozen on submission, copied by
  a fork) lists skill names every session of its Stations loads first, in order. Set it with
  `PATCH /floor_revisions/{id} {"load_on_start": [...]}` while unfrozen; each name is a Key, none twice, at most
  25. A name may be a Revision Skill or a harness built-in, and Matara does not check which or whether the Station
  has it. The runner works out each Station's skills (its Revision Skills plus the built-ins its profile enables),
  loads each listed one the Station has, or, where the harness cannot load skills itself, tells the agent in its
  prompt to load them before anything else. It skips a name the Station lacks with a warning. A Revision Skill and a
  built-in of the same name: the runner installs the Revision Skill, logs it at debug level, and the harness
  decides which one the session gets.
- **Work Order of a Worker's item**: a Station Worker reads the Work Order of any Work Item it may read, by id
  (`GET /work_orders/{id}`, `GET /work_items/{id}` of the root), and nothing more of its tree: lists, History,
  Rejections, Questions and the other items keep the normal read rules of a Station Worker.
- **Prompt visibility**: a Station Worker reads the `prompt` of its own Station only; for other Stations the field is
  absent (an unset prompt is `null`). Users and Service Accounts who may read the Floor see every prompt.
- **Profile of a Work Item**: `POST /work_orders` and `POST /work_items` take an optional `profile`, a profile name of
  the supplying Station. Without it the recommended profile is used, or none when the Station has no profiles; an
  unknown name is `422 invalid_reference` at `/profile`. The customer changes it with
  `PATCH /work_items/{id} {"profile": "<name>"}` until the item is accepted. History: `profile` in the `submitted` and
  `created` details, and `profile_changed {old, new}`.
- **Questions**: the supplier of a Work Item asks its customer (a Station, or for a Work Order the `customer` User,
  else the submitter), and the customer Station of a child asks that child's supplier:
  `POST /work_items/{id}/questions {text, wait, regarding_id}`. `GET /work_items/{id}/questions` (filter `state`)
  and `GET /questions/{id}` are readable by whoever reads the item. The Actor asked answers once with
  `PATCH /questions/{id} {"answer": "..."}` or the WebSocket command `answer_question`. Open Questions close
  unanswered when their item is accepted. History: `question_asked`, `question_answered`, `question_closed`.

## Handoff

Before a Station works on a Work Item it reviews it, then commits to it or pushes back:

- **States**: `in_handoff` ⇄ `pushed_back` → `in_work` → `in_review` → `accepted` (and `paused` as before). A new
  item is `in_handoff` at once.
- **Commit**: `POST /work_items/{id}/commit {understanding}` by the supplier's Worker, while `in_handoff`. The item
  is `in_work`. The customer does not acknowledge it. History: `committed`.
- **Push back**: `POST /work_items/{id}/push_back {reasons}` by the supplier's Worker, while `in_handoff` and fewer
  than `handoff_rounds` push backs were made (Floor Revision field, default 5, set with
  `PATCH /floor_revisions/{id}` while unfrozen); after that it must commit. History: `pushed_back {reasons, round,
  rounds}`.
- **Amend**: `POST /work_items/{id}/amend {reply, title?, request?, acceptance?}` (or the WebSocket command `amend`)
  by the customer: the customer Station's Worker, or a member for a Work Order. To a push back it is the reply
  and the item goes back to `in_handoff`; after commit (`in_work`, `paused`) the item goes back to `in_handoff`
  with fresh rounds. History: `amended {reply, changes, rounds_reset}`.
- A Station may create children while its item is `in_handoff`, `pushed_back` or `in_work`. Spend is reported in
  every State, so handoff is charged to the item's Budget.
- **No limits**: Matara does not limit how many items a Station has in handoff or in work, and nothing queues. A
  State says where an item stands in the flow, not whether its Station is working on it now: whoever runs the
  Stations decides what runs when, since it owns the resources that are scarce. A Station's `load`
  and `handoff_load` are counts. Every action on a Work Item locks its Work Order and nothing else of Work, so two
  Work Orders never wait for each other. The History kinds `started` and `handoff_started` are only in History
  written before this.

## Cancel

The customer of a Work Item stops it for good with `POST /work_items/{id}/cancel {reason?}` (or the WebSocket
command `cancel`): the customer Station's Worker for a child, a member or higher for a Work Order. The body may be
absent.

- **State**: `cancelled`, final like `accepted`. Allowed from every other State; `409 invalid_state` on an item that
  is `accepted` or `cancelled`. A cancelled item is at its customer (`current_station_id`), as an accepted one is.
- **Children**: the item and every item below it that is not `accepted` or `cancelled` is cancelled in the same
  transaction. An `accepted` item below stays `accepted`. The parent of the cancelled item is not changed; it
  counts the item in `cancelled_children_count`.
- **Budget**: Budgets and reported spend stay as they are; nothing is given back. `budget_changes` is refused on a
  cancelled item, but its Station may still report the spend it had not reported yet, which is charged up the tree
  as before.
- **After it**: commit, push back, amend, return, accept, reject, a new child, a Question, a Repository and a
  Budget or profile change are `409 invalid_state`. Open Questions of the cancelled items close.
- **History**: `cancelled {reason, cancelled_with}` on each cancelled item, the item of the call first, with
  `from_state`, `to_state: cancelled`, the canceller as actor and the item's supplying Station as
  `target_station_id`. `cancelled_with` is the id of the item the call named, so a Station sees whether its item was
  cancelled itself or with something above it. Then `question_closed {reason: "cancelled"}`.

## Wanted and actual

Each Work Item carries a run record of two fields ([ADR-0022](docs/adr/0022-wanted-and-actual.md)): what Matara wants of the runner of its supplying
Station, and what the component that runs the Floor's Stations (for example [matara-docker](https://github.com/arig-si/matara-docker)) reports actually happens. The State says
where the item stands in the flow; these two say whether an agent is on it, so a Floor's bottleneck can be read from
where items wait and on what. Matara enforces nothing from either.

- **`wanted`** `{value, question_id, reason, detail, since, run}`, worked out by Matara and set by no caller: `running`
  while `in_handoff` or `in_work`; `idle` while `pushed_back`, `in_review` or `paused`, and while `in_handoff` or
  `in_work` when its supplier waits on an open Question it asked about the item (`wait: true`; `question_id` is the
  oldest such) or the item is held (below); `stopped` once `accepted` or `cancelled`. `reason` says why it is `idle`:
  `question`, `customer` (`pushed_back`, `in_review`), `budget` (`paused`), `held_gave_up`, `held_crashes` or
  `held_not_responding`; `detail`
  is, for a held item, why in the words of the runner or of the component that runs the Station; both are `null` otherwise. It is worked out
  again in the transaction of every action that writes History for the item, so a pause of an ancestor, a cancel of a
  subtree, and a Question asked, answered or closed change it at once. The rule is `domain::run::wanted`. `run` is
  the lowest run Matara wants: `0`, and one above `actual.run` once Matara found the runner not responding (below).
- **Responding** ([ADR-0026](docs/adr/0026-matara-judges-whether-runners-respond.md)): each runner beats every 5 s
  to its Floor's floor-services, and floor-services sends Matara one heartbeat every 5 s as the account that serves
  the Floor: `PUT /floors/{id}/heartbeat {runners: [{work_item_id, run?}]}` (`204`, no `Idempotency-Key`), listing the
  runners it heard since its last one. Matara records the Floor heard and each listed item heard; a line it cannot
  read, or an item not of the Floor, finished, or naming a run older than `actual.run`, is ignored. Neither writes History; the item shows
  `heard {at, run}` and the Floor `floor_services {heard_at, up_since, down_since}`. Matara alone judges, on its own
  clock, in one rule (`domain::responding::judge`): an item wanted `running`, reported `running`, not held and with no
  new run asked for is not responding when Matara has not heard its runner for 60 s (`MATARA_RUNNER_SILENT_AFTER`),
  counted from the latest of its last heartbeat, two minutes after its run was reported running, and the time the
  Floor's floor-services was heard again after a gap. While the Floor's floor-services has not been heard for 20 s its
  link is recorded down (`down_since`) and none of its runners is judged. A runner found not responding gets
  `not_responding {since, run, heard_at}` (cleared once a runner of a newer run is heard), a `not_responding {run,
  heard_at, wanted_run, silences}` History Event (actor Matara), and `wanted.run` one above `actual.run`: the component
  that runs the Station replaces the runner because it was asked. 3 in a row since the last explicit act hold the item
  (`held_not_responding`) as crashes do; a run heard for 10 minutes forgets the count.
- **Hold and retry** ([ADR-0023](docs/adr/0023-session-actuals.md)): an item is held when the runner of its supplying Station reports the session
  `gave_up`, the component that runs the Station reports `actual.crashes` 3 or more above what it was at the last explicit act, or Matara
  asked for a new run 3 times in a row because the runner did not respond (ADR-0026). `wanted`
  is then `idle` (`held_gave_up` or `held_crashes`, `detail` the session's reason, or "crashed N times in a row:
  <reason>") while the item is `in_handoff` or `in_work`, so nothing starts it again. The hold is stored
  (`held_kind`, `held_detail`) and stays whatever is reported next, an answered Question, a new message, the Budget
  pausing and resuming the item and time included. Only an explicit act of the customer clears it: `retry`, `amend`,
  `reject` or `cancel`; Matara keeps the time of that act and the crash count then, so the old `gave_up` report and
  the old crashes cannot hold the item again, and it takes a new `gave_up` or 3 more crashes in a row.
  `POST /work_items/{id}/retry {reason?}` (body optional) is for the customer (the Worker of the ordering Station
  for a child, a member or higher for a Work Order, as for cancel) and for Owners; `403` for anyone else, `409
  conflict` when the item is not held, `409 invalid_state` unless it is `in_handoff` or `in_work`. It writes
  `retried {held, held_detail, reason}` and then `wanted_changed`. Amend of a held `in_work` item sends it back to
  `in_handoff`; a held `in_handoff` item has no push back to reply to, so `retry` or `cancel` are what is left.
- **`actual`** `{value, waiting_for, reason, since, crashes, run}` or `null` until reported: what the infrastructure
  does. `running`, `waiting` (it should run and cannot yet; `waiting_for` names what it waits for, such as `worker`),
  `suspended` (kept, not running; called `idle` before [ADR-0023](docs/adr/0023-session-actuals.md), which `PUT` still accepts for one release and stores
  as `suspended`), `stopped` (nothing runs for it) or `crashed` (`reason` says how). `crashes` is the number of crashes
  in a row and `run` the generation of the actor (one more on each start or wake), both `0` until reported and left as
  they were when a report does not carry them. Reported with
  `PUT /work_items/{id}/actual {value, waiting_for?, reason?, crashes?, run?}` by the Service Account granted the
  item's Floor to run it (scope `runs:report`, [ADR-0024](docs/adr/0024-infrastructure-identities.md); History names it), or for one release by a Worker of the
  supplying Station (scope `work`), in every State. `waiting_for` is required with `waiting` and refused
  otherwise (at most 200 characters); `reason` is free text (at most 2,000); `crashes` and `run` are whole numbers of
  at least 0. The same report again is `200` without a change.
- **Infrastructure identities** ([ADR-0024](docs/adr/0024-infrastructure-identities.md)): an admin grants a Service Account with a role a Floor,
  `PUT /service_accounts/{id}/floor_grants/{floor_id} {purpose}` with `runs` (the component that runs the Floor's Stations) or `serves`
  (floor-services); `GET` reads it (admins only, as Service Accounts) and `DELETE` takes it back, at once. The account's tokens may then carry
  `runs:report` or `stations:serve`. `GET /floors/{id}/runs` (viewers and up, not Station Workers) lists every Work
  Item of the Floor, of any Revision, unless its `wanted` is `stopped` and its `actual` is `stopped` or never reported: Work Order, Revision and
  number, supplying Station and name, profile and harness, State, `wanted`, `actual`.
  `POST /stations/{id}/worker_tokens` (no body; scope `stations:serve` of the account that serves the Station's Floor)
  returns a new `read, work` token of the Station Worker that account made for the Station (made on first request),
  expiring after 24 hours (`expires_at`).
- **`session`** `{status, waiting_for, until, reason, retry, retries, turn, run, since}` or `null` until reported
  ([ADR-0023](docs/adr/0023-session-actuals.md)): what the runner of the supplying Station does with the item. Reported with
  `PUT /work_items/{id}/session` by a Worker of the supplying Station only (scope `work`), in every State, and
  recorded without being enforced. `status` is `working` (a turn is in flight; `turn` optional), `idle` (between
  turns; `reason` optional), `waiting` (no turn until `until` or an event: `waiting_for` required, at most 200
  characters, `until` optional, `reason` optional), `retrying` (a turn failed and is sent again at `until`: `until`,
  `retry` and `retries` required, `retries` at least `retry`, `reason` optional) or `gave_up` (`reason` required).
  A field a status does not carry is `422 not_allowed`; `until` is RFC 3339 and a time in the past is taken as given;
  `reason` is at most 2,000 characters; `turn` is at least 1; `run` at least 0. `since` is Matara's clock when it
  stored the report. The same report again changes nothing and keeps `since`. A report whose `run` is lower than
  `actual.run` is a late one from an earlier start of the actor and is refused with `409`; a higher one is taken.
  One without `run` is taken only while no `run` is stored for the session, otherwise `409`. `PUT actual` never
  lowers `run` either: a lower one is `409` and stores nothing, an equal one is fine.
- **History**: `wanted_changed {old, new, question_id, old_reason, reason, reason_text}` (written when `value` or
  `question_id` changes, or a hold starts or ends; `reason_text` is the held `detail`; actor Matara, `target_station_id` the supplying Station),
  right after the events of the action that changed it, `actual_changed {old, new, waiting_for, reason}` (actor
  the reporting Worker; with `crashes` and `run` when the report carried them) and
  `session_changed {old, new, waiting_for, until, reason, retry, retries, turn, run}` (actor the reporting Worker).
  History events written before [ADR-0023](docs/adr/0023-session-actuals.md) keep `idle` in their detail. A new item starts `running` without an event; items that existed before migration `0015`
  got their `wanted` from it, also without one. `GET /work_orders/{id}/history?kind=wanted_changed&kind=actual_changed`
  is the record of a Work Order.

## Cursors and Repositories

- **Cursor**: every Work Item has a `cursor`, the History `seq` up to which its supplying Station has seen what
  concerns it (0 at first). A Worker of the supplying Station (scope `work`) moves it with
  `PUT /work_items/{id}/cursor {from, to}`, a compare-and-set: `409 conflict` when the cursor is not at `from`, `200`
  without a change when it is already at `to`. `to` is not before `from` and at most the latest `seq` of the Work
  Order that the Station may read (`422 out_of_range` at `/to`). Each move writes `cursor_moved {from, to}` on the
  Work Item, so History shows when the Station saw each event.
- **Repositories**: the record of a git Repository of a Work Order; its content lives in the Floor's git service.
  `POST /work_items/{id}/repositories {name, deliverable}` by a Worker of the item's supplying Station (scope `work`),
  until the item is accepted, creates it in that item's Work Order. `name` is letters, digits, `-` and `_`, starting
  with a letter or digit, at most 63, unique in the Work Order (`409 conflict` at `/name`); `deliverable` (default
  `false`) marks it as part of what the Work Order delivers. History: `repository_created {repository_id, name,
  deliverable}` on the creating Work Item. `GET /work_orders/{id}/repositories` (filter `deliverable`, ordered by name)
  is readable by whoever may read the Work Order.

## Transcripts and Spend Report tokens

Migration `0016` adds both.

- **Transcript**: what a Station's agent thought, said and did in the sessions of a Work Item, as JSON lines its
  runner wrote (matarunner's README describes a line). A Worker of the item's supplying Station (scope `work`) adds a
  part with `POST /work_items/{id}/transcript_parts {turn, jsonl}` in any State (`turn` from 0; `jsonl` 1 to 1,048,576
  bytes, whole lines); Matara keeps it as sent and answers `201 {kind: "transcript_part", seq, work_item_id, attempt,
  turn, size, created_at}`. No History Event is written. Query parameters, all optional: `attempt` (the attempt the
  runner runs for; kept as named when it is not above the item's attempt, else the item's), and `file` (a uuid) with
  `from` (the byte offset of the part in that runner file): a part of the same place is kept once and a retry is
  answered 201 with the part kept. A transcript is capped at 64 MB: the part that passes it is kept, then one line
  `{"kind":"cut","reason":"transcript over 64 MB"}`; later parts are answered 201 with `seq` 0 and dropped.
  `GET /work_items/{id}/transcript` (`application/x-ndjson`, streamed) is every part, attempt by attempt in the order
  they came, with a line `{"kind":"attempt","attempt":N}` before each attempt, or only the parts of `?attempt=N`;
  empty when there are none. **Readers**: Users and Service Accounts who may read the Work Item (Viewer and up), and
  the Station Worker of the Work Item's customer Station (the Station that ordered it): no other Station Worker, not
  even the supplier's, a verifier's or an ancestor's, since a transcript holds everything the agent read. Parts are kept in Postgres
  (`transcript_parts`), not in File storage, and the table is not append-only so they can be deleted later; Work
  Items are never deleted, so the foreign key has no `ON DELETE CASCADE`.
- **Spend Report tokens**: `POST /spend_reports` also takes `input_tokens`, `output_tokens`, `cache_read_tokens`,
  `cache_write_tokens` and `model`, all optional. They are kept with the report and shown on it and in
  `GET /spend_reports`; they change no sum. A report is never refused for them: a negative count or an empty model
  is kept as `null`, a model over 200 characters is cut to 200. Reports filed without them, and every report filed
  before migration `0016`, show `null`.

## Files and Skills

Files are kept in an S3-compatible bucket (`MATARA_STORAGE_*`, below) and always pass through Matara ([ADR-0019](docs/adr/0019-content-addressed-files.md),
[ADR-0020](docs/adr/0020-files-through-matara.md)). Without storage configured Matara starts as usual and the File endpoints answer `503 unavailable`.

- **A File** is an immutable blob owned by a Floor and identified by the sha256 of its content, with a `size` and a
  `media_type`. Upload with `PUT /floors/{floor_id}/files/{sha256}`, the raw content as the body, `Content-Length`,
  `Content-Type` (default `application/octet-stream`) and an `Idempotency-Key`. Matara streams it to the bucket at
  `sha256/<hash>` and keeps it only when the content hashes to the path's sha256 (else `422` at `sha256`). The same
  content again answers `200` with the File as first uploaded; a new File is `201`. At most `MATARA_FILE_MAX_BYTES`
  (100 MiB by default; `413` above). Members and higher (scope `work` or `floors:write`) upload to any Floor; a Station
  Worker (scope `work`) to the Floor of its own Revision.
- **Reading** a File (`GET /floors/{floor_id}/files/{sha256}` for its fields, `.../content` for the bytes): an admin
  or the Owner (scope `read`), and whoever may read something that references it: an Attachment of a Work Item they
  may read, or, for a Station Worker, a Skill its own Station uses. Anyone else gets `404`. Downloads carry the media
  type, `ETag` (the quoted sha256), `Content-Disposition: attachment` and `X-Content-Type-Options: nosniff`.
- **Skills** belong to a Floor Revision: `POST /skills {floor_revision_id, name, archive_sha256}`,
  `GET /skills` (filters `floor_revision_id`, `name`), `GET`, `PATCH {archive_sha256}` and `DELETE /skills/{id}`.
  `name` is a Key (`^[a-z][a-z0-9-]*$`, at most 64), unique in the Revision. A Skill is one `.tar.gz` File of the
  Revision's Floor holding the Skill's folder, so file modes and links are kept ([ADR-0021](docs/adr/0021-skill-is-one-archive.md)): upload it first, made
  with `tar -czf skill.tgz -C <folder> .` (an unknown sha256 is `422 invalid_reference`). Matara reads every
  upload as an archive while it streams to the bucket and keeps the result with the File; on create, and on a
  `PATCH` that changes the archive, it answers `422` at `/archive_sha256` unless that result says it is a valid
  tar.gz with a regular file `SKILL.md` at its top, holding only files, directories, symlinks and hard links whose
  paths and targets are relative, stay inside the folder and do not go through a symlink, with no path twice, at
  most 1,000 entries and at most 32 MiB once decompressed (counted as read, not as the headers claim). A File
  uploaded before Matara kept that result is refused until it is uploaded again. A Skill shows `archive {sha256, size, media_type}`; download it as any File. A Station
  lists the Skills it uses by name in `skills` (`POST`/`PATCH /stations`). Skills freeze with the Revision
  (`409 revision_frozen`), a Skill a Station uses cannot be deleted (`409 invalid_state`), and a fork copies every
  Skill as a reference to the same File. Building Skills is `BuildFloors` (admin and `floors:write`). Reading them:
  admins and the Owner (scope `read`) see all; a Station Worker sees only the Skills its own Station uses (another
  is `404`); others are refused (`403`).
- **File Attachments**: an Attachment has exactly one of `url` and `file_sha256` (a File of the Work Order's Floor),
  on `POST /work_orders`, on `POST /work_items` and on return. Attachments show `url` or `file {floor_id, sha256,
  size, media_type}`, and the `submitted`, `created` and `returned` History Events carry `attachments` with
  `label`, `url` and `file {sha256, size, media_type}`.
- **Inputs of a Work Order**: `POST /work_orders` takes `attachments` (at most 100, each `{label, url}` or
  `{label, file_sha256}`, with the rules and the `422` pointers of `POST /work_items`: `/attachments/{i}` is
  `required` unless exactly one of the two is given, `/attachments/{i}/file_sha256` is `invalid_format` for a bad
  hash and `invalid_reference` for a File not uploaded to the Floor). A customer uploads the Files first
  (`PUT /floors/{floor_id}/files/{sha256}`, members and higher), then submits. The Attachments belong to the root
  Work Item, listed by `GET /attachments?work_item_id=<work order id>`, and are read by the same rule as every
  Attachment: the Worker of the Station that supplies the root item (and users and Service Accounts without a
  Station) may read their Files, and a Worker of a Station that cannot read the root item gets `404`. A Station
  further down the tree does not read the root's inputs just by being given a child: the Station that holds
  them attaches the same File to the child (`attachments` of `POST /work_items`), and then the child's supplier
  reads it.

## Streams

- **History**: `GET /rest/v1/work_orders/{id}/history` (paged by `seq`; filters `after_seq`, `before_seq`, `kind`).
  Kinds: `submitted`, `created`, `started`, `returned`, `accepted`, `rejected`, `paused`, `resumed`,
  `budget_changed`, `work_order_changed`, `spend_reported`, `profile_changed`, `question_asked`,
  `question_answered`, `question_closed`, `cursor_moved`, `repository_created`, `handoff_started`, `pushed_back`,
  `committed`, `amended`, `cancelled`, `wanted_changed`, `actual_changed`, `session_changed`, `retried`.
- **SSE**: `GET /rest/v1/work_orders/{id}/history/stream` with `Accept: text/event-stream`. Frames are
  `event: history_event`, `id: <seq>`, one line of JSON; heartbeat comments every
  `MATARA_SSE_HEARTBEAT_INTERVAL`; resume with `Last-Event-ID` or `?after_seq=`. Every event after the cursor is
  delivered exactly once in `seq` order, also after a reconnect ([ADR-0010](docs/adr/0010-history-seq-streaming.md): the database is the source, `LISTEN`
  only wakes the streams, with `MATARA_STREAM_POLL_INTERVAL` as fallback). The stream ends with
  `event: closing` when the token ends.
- **WebSocket**: `/websocket/v1` (messages in the AsyncAPI document). Authenticate the upgrade with
  `Authorization: Bearer <token>`, or the subprotocols `matara.v1, matara.bearer.<token>` (the server echoes
  `matara.v1`), or, for browsers on Matara's own pages, the Session cookie with an `Origin` header equal to the
  origin of `MATARA_BASE_URL` (anything else is `403`). A token that is present but invalid is `401` and never falls
  back to the cookie. Messages: `subscribe`/`unsubscribe` (with `after_seq`), `command` (`accept`, `reject`,
  `change_budget`, `change_work_order`, `answer_question`, each with a client `id` and an `idempotency_key`; same authorization,
  idempotency and Problems as REST), `ping`. The server closes with `closing` and code 4401 when the token or
  Session ends, 1008 for a client that reads too slowly, 1003 for binary frames.
- Documents: `/rest/v1/openapi.json`, `/websocket/v1/asyncapi.json`.

## Configuration

Environment only; there is no config file. A variable that is set but empty counts as unset.

| Variable | Default | Rule |
|---|---|---|
| `MATARA_BASE_URL` | — required | Absolute `http(s)` origin, no path other than `/`. Used for Origin checks, redirects, the OpenAPI `servers` (`<base>/rest/v1`) and the AsyncAPI server. |
| `MATARA_LISTEN` | `127.0.0.1:8080` | Socket address. |
| `DATABASE_URL` | — required | Postgres URL. |
| `MATARA_DB_MAX_CONNECTIONS` | `20` | At least 2 (one is held by the notification listener). |
| `MATARA_SECRET_KEY` | — required | Base64 (standard or url-safe) of at least 32 bytes. |
| `MATARA_AUTH_PASSWORD_ENABLED` | `true` | `true` or `false`. |
| `MATARA_OIDC_ISSUER` | unset (OIDC off) | Exact issuer, at most 2,048 characters. Setting it makes the next two required. |
| `MATARA_OIDC_CLIENT_ID` | — | Required with the issuer. |
| `MATARA_OIDC_CLIENT_SECRET` | — | Required with the issuer. |
| `MATARA_OIDC_REDIRECT_URI` | `<MATARA_BASE_URL>/auth/oidc/callback` | Must be on the origin of `MATARA_BASE_URL`. |
| `MATARA_OIDC_SCOPES` | `openid email profile` | Space-separated; `openid` is added when missing. Add `offline_access` here per provider. |
| `MATARA_OIDC_DISPLAY_NAME` | `single sign-on` | Label of the sign-in button. |
| `MATARA_OIDC_ROLE_CLAIM` | unset | Claim name (string or array of strings). |
| `MATARA_OIDC_ROLE_MAP` | unset | `value=role` pairs, comma-separated; roles `admin`, `member`, `viewer` (never `owner`); needs `MATARA_OIDC_ROLE_CLAIM`. |
| `MATARA_DEFAULT_ROLE` | `viewer` | `admin`, `member` or `viewer`. |
| `MATARA_OIDC_JWKS_MIN_TTL` | `60s` | Duration (`humantime`); at most the max TTL. |
| `MATARA_OIDC_JWKS_MAX_TTL` | `24h` | Duration. |
| `MATARA_OIDC_JWKS_REFETCH_INTERVAL` | `10s` | Duration. |
| `MATARA_OIDC_CLOCK_SKEW` | `60s` | Duration. |
| `MATARA_BOOTSTRAP_ADMIN_ISSUER` | unset | Together with `_SUB`, both or neither. |
| `MATARA_BOOTSTRAP_ADMIN_SUB` | unset | |
| `MATARA_BOOTSTRAP_ADMIN_EMAIL` | unset | Together with `_PASSWORD`, both or neither; needs the password strategy on. |
| `MATARA_BOOTSTRAP_ADMIN_PASSWORD` | unset | |
| `MATARA_SESSION_ACCESS_TTL` | `15m` | Duration. |
| `MATARA_SESSION_ABSOLUTE_TTL` | `12h` | At least the access TTL. |
| `MATARA_PASSWORD_MIN_LENGTH` | `12` | 8 to 1024. |
| `MATARA_SIGNIN_MAX_ATTEMPTS` | `10` | Failures per email per 15 minutes. |
| `MATARA_IDEMPOTENCY_TTL` | `24h` | At least 24 h. |
| `MATARA_MAX_BODY_BYTES` | `2097152` | At least 2 MiB. Larger bodies are `413 payload_too_large`. |
| `MATARA_REQUEST_TIMEOUT` | `30s` | Non-stream requests; a timeout is `503 unavailable`. |
| `MATARA_SSE_HEARTBEAT_INTERVAL` | `15s` | At most 30 s. |
| `MATARA_STREAM_POLL_INTERVAL` | `5s` | History poll fallback. |
| `MATARA_RUNNER_SILENT_AFTER` | `60s` | A runner not heard for this long is not responding (ADR-0026); a new run has twice as long, a Floor's floor-services is down after a third of it. At least 1 s; below 60 s only for tests (floor-services beats every 5 s). |
| `MATARA_WS_AUTH_RECHECK_INTERVAL` | `30s` | How often a WebSocket or SSE stream re-checks its credential (revocations also act at once). |
| `MATARA_WS_MAX_MESSAGE_BYTES` | `2097152` | Larger messages close the connection. |
| `MATARA_WS_MAX_SUBSCRIPTIONS` | `100` | Per connection; one more is `422`. |
| `MATARA_WS_OUTBOUND_QUEUE` | `1024` | Messages queued per connection; a client that falls behind is closed with 1008. |
| `MATARA_STORAGE_ENDPOINT` | unset (storage off) | `http(s)` origin of an S3-compatible store, reached path-style. Setting any of endpoint, bucket and the two key variables makes all four required. |
| `MATARA_STORAGE_REGION` | `us-east-1` | The SigV4 region (`garage` for Garage). |
| `MATARA_STORAGE_BUCKET` | — | Bucket name. |
| `MATARA_STORAGE_ACCESS_KEY_ID` | — | |
| `MATARA_STORAGE_SECRET_ACCESS_KEY` | — | Never printed. |
| `MATARA_FILE_MAX_BYTES` | `104857600` | 1 to 5 GiB. Larger uploads are `413 payload_too_large`. An upload must finish within `MATARA_REQUEST_TIMEOUT`. |
| `MATARA_LOG` | `info` | A `tracing` `EnvFilter`. |
| `MATARA_LOG_FORMAT` | `json` | `json` or `pretty`. Logs go to stdout. |

## Test

```sh
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo build --locked
cargo test --locked
scripts/check.sh        # all of the above plus the OpenAPI and AsyncAPI validators when their tools exist
```

`cargo test` needs no Docker and no internet, and no object store: the File tests start an S3 stand-in of their own
in-process (`tests/support/s3.rs`), which checks each request's SigV4 signature and content hash. Every test binary starts its **own Postgres**: `tests/support/pg.rs`
runs `initdb` and `pg_ctl` into a temporary directory (unix socket only, `fsync=off`), migrates a template
database once, and gives each test a database created from it. The binaries come from `PG_BIN` (a directory) or
else from `PATH` (`mise install` puts Postgres 18.7 there). A watchdog stops the cluster and removes the directory
when the test process ends, even after a panic. To use a server you already run, set
`MATARA_TEST_DATABASE_URL=postgres://user@host/postgres` (a role that may create databases); each test still gets
its own database there.

Building needs no database: queries are runtime-checked (`sqlx::query`, never the `query!` macros) and migrations
are embedded. Do not set `DATABASE_URL` or `SQLX_OFFLINE` for the build.

Shared build output: set `CARGO_TARGET_DIR` to one directory for all worktrees; the profiles in `Cargo.toml` keep
debug info small.

`scripts/check.sh` validates the served OpenAPI document with `uvx openapi-spec-validator` and the AsyncAPI
document with `@asyncapi/parser` (it runs `npm install` in `scripts/` when needed).

The acceptance suite (`acceptance/`, `uv run pytest`) drives a built binary: set `MATARA_BIN` to a copy of it and
`MATARA_ACCEPTANCE_SLICES=all`; see `acceptance/README.md`.

## Notes

- **Service Accounts may submit Work Orders** ([ADR-0015](docs/adr/0015-service-account-submitter.md)). A Service Account without a
  Station acts with the rights of its role. A member or higher one MAY submit Work Orders, change their
  fields, and accept or reject them, so a Work Order's `submitted_by` is a User or a Service Account, exposed as
  `submitted_by {kind, id}`. Station Workers MUST NOT submit. A Service Account MUST name a customer User: `POST /work_orders` without `customer_id` is `422 invalid_field`
  (`required` at `/customer_id`), one naming no User is `422 invalid_field` (`invalid_reference`). Clearing `customer_id`
  (`null`) on a Work Order a Service Account submitted is refused the same way (`required`); naming another User
  changes it. A User submitting is unchanged, and Work Orders submitted before this rule are left as they are. The OpenAPI description of `submitWorkOrder` says the
  same.
- **Customer and supplier**. Each Work Item has a customer, who asked for it, and a supplier, who does it. The
  customer is a Station for a child (`customer_station_id`) and a User for a Work Order (`customer_id`; optional, but required when a Service Account submits).
  Both were called requester before migration `0014` (`requesting_station_id`, `requester_id`); the details of
  History Events written before it keep the key `requester_id`, since History is append-only.
- **Passwords and emails of admins and the Owner**. An admin may set or reset the password
  and change the email (the password sign-in name) only of Users whose role is below `admin`. Only the Owner may do
  either for an admin or for the Owner. Every other attempt is `403 forbidden`, an admin's own account included.
  Otherwise an admin could take over the Owner's account.
- **Idempotent responses are sealed at rest** ([ADR-0006](docs/adr/0006-idempotency.md)). Stored response bodies are encrypted with
  XChaCha20-Poly1305 under an HKDF sub-key of `MATARA_SECRET_KEY`, with the Actor and the Idempotency-Key as
  associated data, and request fingerprints are HMAC-SHA256 under another sub-key. A created API Token's secret is
  therefore not readable in the database, yet a retry gets it. Changing `MATARA_SECRET_KEY` makes a retry of an
  earlier request fail with `500` rather than run again, until the 24 h retention has passed.
- A Default Revision cannot lose the Root Station of a group by deleting its only Station (`409 invalid_state`). A
  new group has no Root Station until its first Station exists, so submission refuses a Revision with
  such a group (`409 invalid_state`).
- Migrations are forward-only: a shipped `migrations/NNNN_name.sql` is never edited (sqlx refuses to boot on a
  checksum mismatch, and `/readyz` reports it).
- Layout ([ADR-0002](docs/adr/0002-module-layout.md)): `domain` (no I/O) → `store` (sqlx) → `app` (use cases, transactions, idempotency) → `http`
  (axum, OpenAPI). Only `http` knows axum.

## Pages and assets

The sign-in, account and token pages are askama templates in `templates/`; the CSS and the copy button are
hand-written in `assets/src/` and embedded from the committed bundle `assets/dist/` (rust-embed), so `cargo build`
never needs Node. After changing `assets/src/`, run `npm ci && npm run build` in `assets/` and commit `dist/`;
`scripts/check.sh` verifies that `dist/` matches when `assets/node_modules` exists.
