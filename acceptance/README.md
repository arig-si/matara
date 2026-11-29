# Matara acceptance suite (outside-in)

Black-box tests for the running Matara binary (ADR-0012). They drive only the public interfaces: REST under `/rest/v1`, the SSE
stream, `/websocket/v1`, the server-side pages, `/healthz`, `/readyz`, the served OpenAPI and AsyncAPI documents and the
environment Matara is started with. They never import Rust code and never read Matara's tables: Postgres is only started,
stopped, restarted and handed to Matara as `DATABASE_URL`.

The application does not exist yet, so **every test skips until its slice is switched on**. Tests still collect and run (skip) today.

## Run

```
cd acceptance
uv run pytest                      # collects everything, skips everything not switched on
MATARA_ACCEPTANCE_SLICES=S0 uv run pytest          # S0 only
MATARA_ACCEPTANCE_SLICES=S0-S3 uv run pytest -x    # cumulative: S0, S1, S2, S3
MATARA_ACCEPTANCE_SLICES=all uv run pytest         # the full run (after S14)
uv run python tools/coverage.py --check            # every requirement/section has a test
MATARA_ACCEPTANCE_SELFTEST=1 uv run pytest tests/test_selftest.py   # checks the harness itself (Postgres, OIDC stub)
```

Needs: `uv` (Python 3.13 is fetched by uv), and Postgres binaries (`initdb`, `pg_ctl`, `psql`) found via `PG_BIN`, `PATH`, or
`mise where postgres` (mise pins 18.7). No Docker, no internet.

| Environment variable | Meaning | Default |
|---|---|---|
| `MATARA_BIN` | the Matara binary (run as `matara serve`) | `$CARGO_TARGET_DIR/debug/matara`, `CARGO_TARGET_DIR` default `/floor/order/target` |
| `MATARA_ACCEPTANCE_SLICES` | slices switched on, `S0,S2`, `S0-S4`, `all` | unset: the file `slices.txt` |
| `PG_BIN` | directory holding `initdb`, `pg_ctl`, `psql` | PATH, then mise |
| `MATARA_ACCEPTANCE_SELFTEST` | `1` runs the harness self-tests | unset |

The suite builds nothing: run `cargo build --locked` first (ADR-0012 says the fixtures call it once; the Build station
owns that step and passes `MATARA_BIN`).

## Slice switch

One switch per slice (BUILD-PLAN S0…S8, S9 for Station configuration, profiles and Questions, ADR-0016, S10 for stored Files, Skills and File Attachments, ADR-0019 and ADR-0020, S11 for Work Item cursors and Repositories, S12 for handoff: commit, push back, amend and handoff_rounds, S13 for Floor settings: harness_settings and load_on_start, and S14 for the run record of a Work Item: wanted and actual, ADR-0022): the env var `MATARA_ACCEPTANCE_SLICES`, or, when unset, the list in
`acceptance/slices.txt` (comma/space separated, `#` comments). A slice's PR switches its slice on by adding it to `slices.txt`.
Every test
carries `@case("S<n>", "<requirement>")` (`support/marks.py`), i.e. the pytest markers `slice` and `req`; collection fails
if a test lacks either.

Conventions that follow from "black box":
- **A test's slice is the slice that makes it pass.** REST tests need an API Token, and the only way to get the first one is
  bootstrap Owner → sign-in → account page (BUILD-PLAN S3). Tests are marked with the slice of the feature they check (S2 for the
  accounts API, S5 for Floors…); the fixtures `app.admin` / `app.user()` skip with the reason "needs S3" while S3 is not switched
  on. So a token-using S2 or S5 test runs once both its slice and S3 are on, and skips (never fails for the wrong reason) before.
  Tests that need no token (health, docs, 401s, unknown routes: S0/S1) run from the start.
- Slices are cumulative: switch on every slice up to yours.
- One Matara per test module (fresh database), configured by the module's `APP_ENV` dict and its `OIDC` and `S3`
  flags (`conftest.py`): `test_pages_password` (password only, short Session TTLs), `test_oidc_both` (password + OIDC, role map),
  `test_oidc_only` (OIDC alone, bootstrap Owner by `(iss, sub)`), the rest default config. `boot` boots ad-hoc configurations
  and failures; `{issuer}` in `APP_ENV` values is replaced with the stub's issuer URL.
- Cookies: Matara's cookies are `Secure`, the suite speaks http, so `support.client.Browser` reads `Set-Cookie` and sends
  `Cookie` itself.
- Form field names of the pages are taken from SPEC §7.1 (`email`, `password`, `csrf`, `name`, `scopes`, `expires_at`,
  `return_to`); the CSRF value is read from an `<input name="csrf" value=…>`. The token secret is recognised by its format
  (`mtr_` + 12 base32 + `_` + 43 base64url, ADR-0009).

## Layout

```
acceptance/
  conftest.py            slice switch, fixtures: pg (session), app (per module), boot (ad hoc), floor, member
  slices.txt             the switch list
  s3_stub/s3_stub.py     S3-compatible store for modules with S3 = True: path-style PUT/GET/HEAD in memory, checks SigV4
                         and the content hash, GET /_admin/objects and /_admin/refused
  oidc_stub/oidc_stub.py OIDC provider: discovery, PKCE code flow, JWKS with rotation, other aud/iss/azp/nonce/exp, refresh
                         refusal, no refresh token, end_session_endpoint (can be removed), admin API for tests
  support/               pg.py (initdb/pg_ctl), proc.py (Matara process), client.py (REST, Browser, Problem checks),
                         world.py (Floors, Workers, submit/child builders), streams.py (SSE, WebSocket)
  tests/test_*.py        the tests, one file per area
  tools/coverage.py      builds/checks the coverage table below
```

The OIDC stub (`oidc_stub/oidc_stub.py`, doc string at the top) is started in-process per module that sets `OIDC = True`.
Dials: `rotate` (with `retire_old`, `publish`), `next_token` (claim overrides: `aud`, `iss`, `azp`, `nonce`, `exp`, `iat`,
`null` removes a claim), `claims` (per-subject claims such as `roles`), `config` (`jwks_max_age`, `issue_refresh`,
`refuse_refresh`, `rotate_refresh_token`, `discovery_issuer`, `end_session`), `state` (counters and recorded requests).

The S3 stub (`s3_stub/s3_stub.py`) is started per module that sets `S3 = True`, and Matara gets `MATARA_STORAGE_*` for it.
It verifies each request's SigV4 signature itself and refuses a body that does not hash to `x-amz-content-sha256`; no
Garage is needed.

## Known limits of a black-box suite

- A User or Service Account cannot be deactivated through any specified interface, so "deactivated holder → 401/403" is not
  testable here (it is covered by Build's integration tests, SPEC §3.1).
- Back-channel logout and the deactivation webhook are "designed for, not built" (domain §7.5); only "not routed" is tested.
- The idempotency-key expiry (≥ 24 h) and the 10-minute purge cannot be observed in time; the TTL floor is tested at boot.
- Timing tests use short TTLs from the environment (a few seconds) and take a while; they are all in `test_pages_password`
  and `test_oidc_both`.
- Where SPEC leaves a detail open the tests assert the weaker, domain.md-level behaviour (e.g. "409 or 422").

## Coverage

Generated by `python tools/coverage.py` (and checked by `--check`): each requirement of the work order and each domain.md
section maps to at least one test; a test names its requirement in its `@case` text (`R-…` tags and `D<section>`).

| Tag | Requirement | Tests | Slices | Files (tests/test_<name>.py) |
|---|---|---|---|---|
| R-ERR | One error format for every error, malformed requests and unknown routes included | 15 | S0, S1, S3, S5, S6, S8 | docs, errors, websocket, work |
| R-PAGE | Every collection cursor-paginated with a total order | 6 | S2, S5, S6 | floors_outcomes, pagination_idempotency |
| R-IDEM | Every write needs an Idempotency Key and takes effect once per key, except a Floor's heartbeat (a fact of now) | 13 | S10, S2, S3, S6, S8, S9 | docs, pagination_idempotency, station_questions, stored_files, websocket, work |
| R-NOCOOKIE | REST refuses cookies/Sessions | 2 | S3, S5 | auth_tokens |
| R-SSE | SSE: every History Event after a cursor exactly once in seq order, also after reconnect | 10 | S12, S7, S9 | handoff, history_sse, station_questions |
| R-WS | WebSocket: same guarantee, also after reconnect; Q-1 upgrade authentication | 15 | S12, S8, S9 | handoff, station_questions, websocket |
| R-PW | Password strategy turned on by configuration alone | 12 | S3, S4 | oidc_only, pages_password |
| R-OIDC | OIDC turned on by configuration alone, alone or together with password | 14 | S3, S4 | oidc_both, oidc_only, pages_password |
| R-KEY | (iss, sub) keying, no email linking | 6 | S4 | oidc_both |
| R-JWKS | Strict iss/aud, JWKS cache with key rotation | 3 | S4 | oidc_both |
| R-REFRESH | Refresh re-validates with the provider | 4 | S4 | oidc_both |
| R-LOGOUT | RP-initiated logout | 3 | S4 | oidc_both |
| R-TOKENS | Scoped, revocable tokens | 12 | S2, S3 | auth_tokens |
| R-OWNER | First Owner from configuration | 4 | S3, S4 | accounts, oidc_only |
| R-AUTHZ | Authorization per §8 incl. Station Workers and System Actor (Q-3 Service Account submitter) | 17 | S10, S12, S5, S6, S9 | authz, handoff, stored_files |
| R-PAGES | Pages: sign-in/out, OIDC, link identity, personal API token, error pages, wrong-place page | 9 | S3 | pages_password |
| R-CONFIG | Config from environment | 7 | S0, S10 | boot_config, stored_files_off |
| R-MIGRATE | Migrations on boot | 2 | S0 | boot_config |
| R-DURABLE | Data survives restart of Matara and of Postgres | 3 | S0, S3 | boot_config |
| R-HEALTH | /healthz and /readyz semantics | 6 | S0, S4 | boot_config, oidc_both |
| R-DOCS | Valid OpenAPI 3.1 and AsyncAPI documents served | 12 | S0, S10, S12, S13, S6, S7, S8, S9 | docs, floor_settings, handoff, station_questions, stored_files |
| R-STATION | Station title, job, prompt and profiles on the Floor Revision; a Station Worker reads only its own prompt | 3 | S9 | station_questions |
| R-PROFILE | A profile on each Work Item: the recommended default, an unknown name refused, changed by the customer | 2 | S9 | station_questions |
| R-QUESTION | Questions asked by a supplier, answered once by the Actor asked, closed unanswered on accept, in History | 6 | S9 | station_questions |
| R-STORAGE | Storage from environment; without it Matara starts and the File endpoints answer 503 | 2 | S10 | stored_files_off |
| R-FILE | Content-addressed Files uploaded and downloaded through Matara, idempotent, size-limited, read only through a reference | 4 | S10 | stored_files |
| R-SKILL | Skills on the Floor Revision: frozen, copied by reference on fork, read by the Station that uses them | 6 | S10 | stored_files |
| R-CURSOR | A Work Item's cursor moved forward by compare-and-set by its supplying Station, each move in History | 1 | S11 | cursor_repositories |
| R-REPOSITORY | Repositories of a Work Order created by a supplying Station, unique by name, read by whoever reads the Work Order | 1 | S11 | cursor_repositories |
| R-FILEATT | An Attachment is a url or a File, on submit, create and on return; the API and History show hash, size and media type | 2 | S10 | stored_files |
| R-HANDOFF | Handoff: the supplier commits to or pushes back on a Work Item before work, within handoff_rounds; the customer amends; nothing queues | 14 | S12 | handoff |
| R-HARNESS | A profile's harness_settings: an object opaque to Matara, read by the runner's adapter for that harness | 3 | S13 | floor_settings |
| R-LOADONSTART | load_on_start on the Floor Revision: skill names each session loads first, not checked against Skills, copied by a fork | 3 | S13 | floor_settings |
| R-RUN | The run record of a Work Item: wanted worked out by Matara, actual reported by the supplying Station, each change in History, neither enforced | 6 | S14 | run_record |
| D1 | domain.md §1 Entities | 27 | S10, S12, S2, S4, S5, S6, S7, S9 | accounts, auth_tokens, docs, floors_outcomes, handoff, oidc_both, station_questions, stored_files, work |
| D2 | domain.md §2 Floors and Revisions | 21 | S10, S12, S13, S5, S9 | floor_settings, floors_outcomes, handoff, station_questions, stored_files |
| D3 | domain.md §3 Work Item state machine | 38 | S10, S12, S14, S2, S3, S6, S8, S9 | authz, handoff, pagination_idempotency, run_record, station_questions, stored_files, websocket, work |
| D4 | domain.md §4 Spent and Budget | 8 | S14, S6 | run_record, work |
| D5 | domain.md §5 Work Order fields | 2 | S6 | work |
| D6 | domain.md §6 History | 18 | S10, S11, S12, S14, S6, S7, S9 | cursor_repositories, handoff, history_sse, run_record, station_questions, stored_files, work |
| D7 | domain.md §7 Identity and authentication | 55 | S0, S1, S2, S3, S4, S5, S7, S8 | accounts, auth_tokens, boot_config, errors, history_sse, oidc_both, oidc_only, pages_password, websocket |
| D8 | domain.md §8 Authorization | 48 | S10, S11, S12, S14, S2, S3, S5, S6, S7, S8, S9 | accounts, auth_tokens, authz, cursor_repositories, floors_outcomes, handoff, history_sse, run_record, station_questions, stored_files, websocket, work |
| D9 | domain.md §9 Streams | 21 | S12, S7, S8, S9 | docs, handoff, history_sse, station_questions, websocket |
| D10 | domain.md §10 Text limits | 9 | S10, S12, S13, S2, S3, S5, S6, S9 | accounts, errors, floor_settings, floors_outcomes, handoff, station_questions, stored_files, work |

240 tests in total.
