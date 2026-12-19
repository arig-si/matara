# Instructions for lib/matara

This file conforms to BCP 14.

## Reporting failure

1. A non bang-function SHOULD return Elixir's standard `:ok`/`:error` tuple, carrying information that is valuable to the caller. The returned error SHOULD reveal the failure mode.
2. A bang-function SHOULD be introduced and used when it improves call sites that are designed to handle exceptions or that run in processes that should crash (controllers, LiveViews, Oban workers).
3. An unanticipated failure SHOULD crash the process. Crashing the process in Elixir recovers via supervision trees and client retries.
