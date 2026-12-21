# Matara

> Looking to install and use Matara? Start at the [quickstart](https://arig-si.github.io/getting-started/quickstart/). This repository is one of Matara's components; the `matara` command downloads and runs it for you.

> Found a bug or have an idea for this component? Open an issue in [arig-si/matara-ce](https://github.com/arig-si/matara-ce/issues). This repository does not take issues; report security problems privately through its Security tab.

Integrating with Matara? See [APIs](#apis). Developing Matara? [Use Docker Compose](#run-matara-with-docker-compose) or [run from source](#run-from-source).

Matara coordinates work across agents. You submit a brief and budget, then
follow assignments, Asks, spending, and results in the web interface.
This repository provides Matara's coordination engine, web interface, and APIs.
The Matara CLI can start a Docker stack with Matara and a runtime that launches
workers.

## Concepts

**Floor** is a workspace that defines how work is organized and run.
Each Work Order uses a particular revision of the Floor.

**Station** is a role with instructions, skills, and runner configuration.
A Station supplies Work Items and can delegate to the Stations it is connected to.

**Work Order** is a submitted brief with a budget.
It contains a root Work Item and any Work Items delegated from it.

**Work Item** is a request assigned to a supplying Station.
Its supplier commits to the request and returns a result for the customer to accept or send back.

**Budget** is the amount available to spend on a Work Item.
A supplier can allocate some of it to child Work Items.

**Ask** is a question or a direction sent during a Work Item.
It stays open until answered or until its Work Item is accepted or cancelled.

**Repository** is a Git repository associated with a Work Order.
Stations use it to share code, and the submitter can clone it.

## Setup

### Start the full stack with the Matara CLI

This is the recommended way to run Matara. Follow the [quickstart](https://arig-si.github.io/getting-started/quickstart/) to install the CLI and start the stack.

With the CLI installed, you also need Docker and Docker Compose 2.24 or
newer. Start Docker and run the following commands with your own Floor
directory and brief. The stack uses its configured `matarunner` release image
by default. Set `runtime.docker.image` in the Floor's `floor.yaml` to select a
custom Station image for that Revision. Use Linux on the release image's
architecture with Debian-stable-compatible glibc and its loader, libstdc++
and libgcc, an executable `/bin/sh`, Git on the image's PATH, and writable
`/tmp`. Debian stable slim with Git is a baseline. HTTPS connections that
use the Station image's trust store also need trusted CA roots. Matara
supplies the Runner and its harness adapters from the installed release. A
definitive launch image rejection raises a Blocker on the Work Item with a reason
and a Retry action.

```sh
matara docker up
matara floor load ./my-floor --make-default
matara wo create ./brief.md --floor my-floor --budget 5
```

Use the address and password file printed by `matara docker up` to open the
web interface. If your Station uses the stack's model proxy, sign in with
`matara docker login claude` or `matara docker login codex` before submitting
the brief. The stack publishes Matara on loopback and gives runners
`http://matara:4000` on its Docker network.

### Declare an MCP server for a Station

Add the declaration under the Station in `floor.yaml`.

```yaml
mcp_servers:
  - name: crm
    url: http://host.docker.internal:8787/mcp
    headers:
      Authorization: { secret: crm-token }
      X-Tenant: acme
```

Names are unique within the Station and `matara` is reserved. Use an
absolute HTTP or HTTPS URL without credentials or a fragment. Header
names are case-insensitive. A secret reference supplies the whole header
value. An Owner can set it from a file with
`matara floor secret set FLOOR crm-token --file PATH`. The value must be
single-line ASCII with no surrounding whitespace or trailing newline.
The same rule applies to literal header values.
Use `matara floor secret status FLOOR` to check the Default Revision's
references before submitting a Work Order.

Station declarations support Codex and Claude Code. Floor load rejects
the `mcp_servers` field on a Station with any `remote-acp` Profile.
Codex approvals for external servers use `harness_settings.mcp_approvals`,
keyed by the declared name. The built-in `matara` server stays allowed.
A Codex Profile with `harness_settings.mcp_servers` fails validation, including
when the Profile is already stored. To repair an editable Revision, update the
Station's Profiles with settings that omit that key.
[Runner API](docs/runner-api.md)

### Declare Extensions and setup for a Station

Under the Station in `floor.yaml`, declare the Extensions it uses and an
optional shell script to prepare its workspace.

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

Use a reverse-domain identifier with at least two lowercase ASCII labels.
Digits are allowed and a hyphen may appear inside a label. Labels are 1–63
characters and the complete identifier is at most 253 characters. Each Extension's
value is a JSON-compatible map. Matara preserves its contents in Revision
forks and Floor exports. A Station update that includes `extensions` replaces
the map. Set it to `{}` to clear existing declarations. Set `setup` to `null`
to remove a script. An empty string declares a no-op script.

These declarations are available to Codex and Claude Code. A Station with
any `remote-acp` Profile must omit both fields. An update can clear existing
declarations while switching to a `remote-acp` Profile. The runner runs the
script before starting the local harness. Files created by setup are
available to the harness. To set variables for Codex or Claude Code and their
tool shells, append `NAME=value` lines to the private `MATARA_ENV_FILE` during
setup. See the [setup environment format](docs/runner-api.md#station-setup).

An Owner registers an Extension installation-wide with
`matara extension register com.example.tickets https://tickets.example/api`.
Save the returned key for the Extension service. Each registration replaces
the prior key and is the only time Matara returns the new key.
Use `matara extension list` to see registration metadata and
`matara extension remove com.example.tickets` to remove a registration.

Floors can be loaded without registering their Extensions first. The Floors
page and `matara floor extension status FLOOR` show registered and missing
references for a Revision. The command uses the Default Revision unless you
pass `--revision ID`. A Work Order can be submitted only when every
Extension declared by its selected Revision is registered.

### Run Matara with Docker Compose

Use this setup if you're developing Matara and want to build it from your checkout with Docker Compose.

With Docker Compose v2 and OpenSSL installed, build and start Matara and
PostgreSQL from a checkout of this repository.

```sh
export POSTGRES_PASSWORD="$(openssl rand -hex 32)"
export SECRET_KEY_BASE="$(openssl rand -hex 64)"
export MATARA_SECRETS_KEY="$(openssl rand -hex 32)"
docker compose up --build --wait
docker compose exec matara bin/first-owner owner@example.com
```

For an MCP server on the Docker host, use `host.docker.internal` in the
declaration. Docker Desktop on macOS supplies that name. On native Linux,
include the host-gateway mapping when starting the same project.

```sh
docker compose -f compose.yaml -f compose.linux.yaml up --build --wait
```

The MCP server on native Linux must listen on an address reachable from
the Docker bridge.

The server applies migrations before it starts. Sign in at
[http://localhost:4000/users/log-in](http://localhost:4000/users/log-in)
with the printed password. Use the printed bearer token for API requests.

The `postgres` volume stores database records and the `matara-data` volume stores
Files and Repositories under `/data/matara`. Keep both volumes and the same
secrets across restarts, including `MATARA_SECRETS_KEY`, without which stored Floor secrets cannot be read. Compose can read the secrets from a local `.env` file.

The standalone Compose project starts the web interface and APIs. To connect
a Docker runtime separately, issue a runtime token for the owner and save it
to a private file on the host.

```sh
(
  umask 077
  set -C
  docker compose exec -T matara sh -ec '
    dir=$(mktemp -d)
    trap '\''rm -rf "$dir"'\'' EXIT
    bin/runtime-token "$1" "$dir/token" >&2
    cat "$dir/token"
  ' sh owner@example.com > "$HOME/.matara-runtime-token"
)
```

Set the runtime's `MATARA_TOKEN_FILE` to that file and its `MATARA_URL` to a
Matara URL the runtime can reach.

### Run from source

Use this setup if you're developing Matara with a local Elixir toolchain.

Matara reads shared components and styles through a symbolic link to
`../ducktory-design-system/src`. In [Matara CE](https://github.com/arig-si/matara-ce),
run `task components` from the CE root. For a standalone checkout, run this once
from the Matara root before building assets or running tests.

```sh
git clone --branch main https://github.com/arig-si/ducktory-design-system.git ../ducktory-design-system
```

Local edits take effect in development. Use `task fetch` in CE or
`git -C ../ducktory-design-system pull --ff-only` on a clean standalone `main`.
Docker builds fetch the design system's `main` by default. To build with local edits,
run `docker build --build-context design-system=../ducktory-design-system .`.
CI and release images record the resolved commit in the
`si.arig.ducktory-design-system.revision` label.

Install mise, PostgreSQL 18 or newer, Git, and a C build toolchain. Start
PostgreSQL and ensure your database role can create databases. From the
repository root, install the pinned Erlang/OTP and Elixir versions, build the
assets, and create your owner account.

```sh
mise install
mise exec -- mix deps.get
mise exec -- mix ecto.create
mise exec -- mix ecto.migrate
mise exec -- mix assets.setup
mise exec -- mix assets.build
mise exec -- mix matara.bootstrap owner@example.com
mise exec -- mix phx.server
```

[Volt](https://hex.pm/packages/volt) builds the web interface's bundle without
Node.js, as part of `mix assets.build`. See
[assets/ducktory/AGENTS.md](assets/ducktory/AGENTS.md).

Use the printed password to sign in at
[http://localhost:4000/users/log-in](http://localhost:4000/users/log-in).
Bootstrap requires a database with no owner or admin. On a fresh development
database, you can use `mise exec -- mix setup` to load a sample Work Order and
owner in one step. It prints the sample sign-in credentials.

Development uses the `matara_dev` database and PostgreSQL's Unix socket.
The socket directory defaults to the system temporary directory. Set
`PGHOST` to your PostgreSQL socket directory, and set `PGUSER` or `PGPASSWORD`
as needed. The username falls back to `USER`, then `matarunner`.

## Signing in

A release has email sending off: people sign in with their email and password.
Add a user with `bin/add-user EMAIL [ROLE]`, which prints a generated password
once, or with `POST /rest/v1/users`, which returns it only in the create
response. A signed-in user can change the password in Account Settings.

Development and test have email on, so the log in page also offers a link by
email. In development, read those messages at `/dev/mailbox`.

## Matara settings

For a standalone release, set `DATABASE_URL`, `SECRET_KEY_BASE` and `MATARA_SECRETS_KEY` before
running `bin/server`. The script migrates the database and starts Matara.
Use `bin/first-owner EMAIL` after the database is ready.

| Variable | Setting |
| --- | --- |
| `PHX_HOST` | Hostname or IP used in public links, including File URLs and Git clone URLs shown to users. Defaults to `localhost` in Compose and `example.com` in a standalone release. |
| `PHX_PUBLIC_PORT` | Port used in public links. Defaults to `443` for HTTPS and to `PORT` for HTTP. Set it if your proxy serves a different port. |
| `PHX_SCHEME` | Public URL scheme. Defaults to `http` in Compose and `https` in a standalone release. Use `https` with a TLS-terminating proxy that forwards `X-Forwarded-Proto`. |
| `MATARA_RUNNER_URL` | Matara URL reachable by runners. Used for runner-facing links, including Git clone URLs. When unset or blank, it falls back to the public Matara URL. The Matara CLI Docker stack sets it to `http://matara:4000`. |
| `PORT` | Matara listen port and the published port in the standalone Compose project. Defaults to `4000`. |
| `DATABASE_URL` | Required PostgreSQL connection URL for releases. The standalone Compose project builds it from `POSTGRES_PASSWORD`, which must be URL-safe. |
| `SECRET_KEY_BASE` | Required Phoenix secret for releases. Generate one with `mix phx.gen.secret` or the Compose command above. |
| `MATARA_SECRETS_KEY` | Required key that encrypts Floor secrets, Extension keys and Work Item setup output, at least 32 characters. Matara does not start without it. Generate one with `openssl rand -hex 32`. It is separate from `SECRET_KEY_BASE`, so each can be rotated on its own. |
| `MATARA_SECRETS_KEY_PREVIOUS` | Optional. The key stored values were encrypted with before a rotation. Matara reads with `MATARA_SECRETS_KEY` first, then with this one, and always writes with `MATARA_SECRETS_KEY`. |
| `POOL_SIZE` | Release database connection pool size. Defaults to `10`. |
| `ECTO_IPV6` | Set to `true` or `1` to enable IPv6 database connections in a release. |
| `DNS_CLUSTER_QUERY` | Optional DNS query for release cluster discovery. |
| `MATARA_RUNNER_SILENT_AFTER` | Seconds before a runner is considered silent. Defaults to `60`. |
| `MATARA_DATA_DIR` | Writable storage directory for local Files and Repositories. When unset, it defaults to `matara-data` under the working directory. The Matara image sets it to `/data/matara`. Use a persistent filesystem that supports hard links. |

### Optional storage services

Matara can use either service independently. Set its variables in the
Matara process or pass them into the Matara container.

- For Files, set `MATARA_STORAGE_ENDPOINT`, `MATARA_STORAGE_BUCKET`,
  `MATARA_STORAGE_ACCESS_KEY_ID`, and `MATARA_STORAGE_SECRET_ACCESS_KEY` for a
  path-style S3-compatible bucket. `MATARA_STORAGE_REGION` defaults to
  `us-east-1`. Give each Matara database its own bucket so cleanup can remove
  objects when the last File with that digest is deleted.
- For Repositories, set `WALGIT_URL` and either `WALGIT_TOKEN` or
  `WALGIT_TOKEN_FILE`. The latter names a file containing the bearer token.
  In the CLI Docker stack, set `WALGIT_URL` and `WALGIT_TOKEN` in
  `~/.matara/docker/matara.env` or in `matara.env` in your custom stack directory.

### Rotating MATARA_SECRETS_KEY

Rotating `SECRET_KEY_BASE` only signs users out; stored Floor secrets and
Extension keys stay readable. To change `MATARA_SECRETS_KEY`:

1. Set `MATARA_SECRETS_KEY_PREVIOUS` to the old key and `MATARA_SECRETS_KEY` to a new one (`openssl rand -hex 32`), then restart Matara.
2. Run `bin/matara eval "MataraOps.Release.reencrypt_secrets()"`. It re-encrypts every stored Floor secret and Extension key with the new key in one transaction. If any value can be read with neither key, it changes nothing and says how many. It does not re-encrypt Work Item setup output, which cannot be read after step 3.
3. Remove `MATARA_SECRETS_KEY_PREVIOUS` and restart.

A Floor secret that neither key can read makes the Station's MCP call fail before dispatch, so no request is sent. Matara never logs the value or the keys.

## Tests

Run `mise exec -- mix test` or `mise exec -- mix precommit` with PostgreSQL
running. Mix creates and migrates the test database. The database role needs
permission to create it.

The default suite excludes tests tagged with `@tag :slow` to keep development
velocity high. Do not run slow tests as part of your normal development workflow.

When you need to run slow tests, use `mise exec -- mix test --only slow` to run
just those tests or `mise exec -- mix test --include slow` to run the full suite.

| Variable | Test database setting |
| --- | --- |
| `DATABASE_URL` | When set and non-empty, takes precedence over the `PG*` settings below. |
| `PGHOST` | PostgreSQL hostname or absolute Unix socket directory. Defaults to the system temporary directory for a local socket. |
| `PGPORT` | PostgreSQL port. Defaults to `5432`. |
| `PGUSER` | PostgreSQL username. Defaults to `USER`, then `matarunner` if `USER` is unset. |
| `PGPASSWORD` | Optional PostgreSQL password. |
| `PGDATABASE` | Database name. Defaults to `matara_test`. |
| `MIX_TEST_PARTITION` | Optional suffix appended to `PGDATABASE` or to the database name in `DATABASE_URL`. |

## APIs

- Read the [REST OpenAPI document](docs/openapi.yaml) offline or fetch it from a running Matara at `/rest/v1/openapi.json`.
  It describes the user API under `/rest/v1`.
  Order lists and detail include `blocked`, whether the root Work Item has an open Blocker, alongside its lifecycle `state`.
- Read the [Runtime OpenAPI document](docs/runtime-openapi.yaml) offline or fetch it from a running Matara at `/runtime/v1/openapi.json`.
  It describes the routes under `/runtime/v1`, including the Runner's own routes under `/runtime/v1/runner`.
- Read the [Worker OpenAPI document](docs/worker-openapi.yaml) offline or fetch it from a running Matara at `/worker/v1/openapi.json`.
  It describes the routes under `/worker/v1`, which a Work Item's Worker calls.
  Regenerate these files from the repository root with `mise exec -- mix matara.openapi`; CI runs it with `--check`.

- Connect an MCP client to `/mcp` with a User's bearer token to submit, monitor, and review Work Orders.
- A Workbench Provider connects to `/workbench-provider/v1/socket` with its token, as the [Workbench Provider protocol](docs/workbench-provider-protocol.md) describes.
- Runner launch, REST operations, and MCP tools are described in the [Runner API](docs/runner-api.md).
- [Writing an Extension](docs/writing-an-extension.md) describes calls from a Station to an Extension service.
- Runtime reconciliation and runner token issuance are described in the [Runtime API](docs/runtime-api.md).

List Asks with `GET /rest/v1/orders/{id}/asks`. Use `state` and
`addressed_to=me` to filter results, and `after` and `limit` to paginate.
Answer with `PUT /rest/v1/asks/{id}/answer` and an `answer` string in the
JSON body. The response contains the updated Ask in `data`.

See the [glossary](GLOSSARY.md) for more terms used by Matara and the
[design system guide](assets/ducktory/AGENTS.md) for UI development.
