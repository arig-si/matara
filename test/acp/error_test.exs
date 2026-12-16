defmodule ACP.ErrorTest do
  use ExUnit.Case, async: true

  alias ACP.Error

  test "rate limit errors carry only a bounded delay" do
    assert {:limited, 3047} = Error.classify(-32_000, "HTTP 429 resets in 50m47s")
    assert {:limited, 5400} = Error.classify(529, "Retry after 1 hour 30 minutes")
    assert {:limited, 2} = Error.classify(429, "retry-after: 1.25")
    assert {:limited, 1} = Error.classify(-32_603, "Usage limit, try again in 400ms")
    assert {:limited, nil} = Error.classify(429, "reset in 9 days")
    assert {:limited, nil} = Error.classify(429, nil)
    assert :transient = Error.classify(-32_603, "request 14293 abc529d")
    assert :invalid_request = Error.classify(-32_602, "invalid params")
  end
end
