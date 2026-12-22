defmodule Matara.Execution.MessageNumbersTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.MessageNumbers

  test "numbers lines after the last one sent" do
    assert {%{sent: 5}, [{4, "a"}, {5, "b"}]} = MessageNumbers.number(%{sent: 3}, ["a", "b"])
    assert {%{sent: 3}, []} = MessageNumbers.number(%{sent: 3}, [])
  end

  test "takes the next message, and neither one seen nor one that skips" do
    assert :next = MessageNumbers.accept(%{received: 4}, 5)
    assert :duplicate = MessageNumbers.accept(%{received: 4}, 4)
    assert :duplicate = MessageNumbers.accept(%{received: 4}, 1)
    assert :gap = MessageNumbers.accept(%{received: 4}, 7)
  end
end
