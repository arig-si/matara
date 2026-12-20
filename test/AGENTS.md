# Instructions for matara tests

This file conforms to BCP 14.

## The test folders

A test file mirrors the path of the code it tests: `lib/matara/floors/secret.ex` is tested under `test/matara/floors/`.

- `test/matara/<context>/`: the domain rules of one context.
- `test/matara_web/controllers/`: one file per controller, named after the controller's path with a `_test.exs` ending, as Phoenix generates them:
  - `rest/v1/`
  - `runtime_api/v1/`
  - `worker_api/v1/`
- `test/matara_web/live/`: one file per LiveView page.
- `test/matara_web/contracts/`: one file per API.
- `test/matara_web/flows/`: one file per flow.
- `test/support/fixtures/`: the fixtures tests build their records with.

## Where a test goes

A test goes in the innermost place that can state what it checks.

- Domain behavior MUST be tested through its context, without HTTP.
- A controller test covers what one action adds on top of the context. It SHOULD hold at least one valid and one invalid case, as `phx.gen.json` writes them.
- What an API guarantees on every route is tested once, in that API's contract test.
- A flow test covers several API actions that must be tested together. Focused tests SHOULD be preferred over a flow wherever they can state the same thing.
