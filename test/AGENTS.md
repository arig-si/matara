# Instructions for matara tests

This file conforms to BCP 14.

## Where a test goes

A test goes in the innermost place that can state what it checks.

- Domain behavior MUST be tested through its context, without HTTP.
- A controller test covers what one action adds on top of the context. It SHOULD hold at least one valid and one invalid case, as `phx.gen.json` writes them.
- What an API guarantees on every route is tested once, in that API's contract test.
- A flow test is for a journey that needs more than one API.
