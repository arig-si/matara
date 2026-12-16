defmodule ACP.FailureTest do
  use ExUnit.Case, async: true

  alias ACP.Failure

  test "limits carry only a bounded delay" do
    assert {:limited, 3047} = Failure.classify(-32_000, "HTTP 429 resets in 50m47s")
    assert {:limited, 5400} = Failure.classify(529, "Retry after 1 hour 30 minutes")
    assert {:limited, 2} = Failure.classify(429, "retry-after: 1.25")
    assert {:limited, 1} = Failure.classify(-32_603, "Usage limit, try again in 400ms")
    assert {:limited, nil} = Failure.classify(429, "reset in 9 days")
    assert {:limited, nil} = Failure.classify(429, nil)
    assert :transient = Failure.classify(-32_603, "request 14293 abc529d")
    assert :invalid_request = Failure.classify(-32_602, "invalid params")
  end
end
