defmodule Matara.Execution.NumberingTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Numbering

  test "numbers lines after the last one sent" do
    assert {%{sent: 5}, [{4, "a"}, {5, "b"}]} = Numbering.number(%{sent: 3}, ["a", "b"])
    assert {%{sent: 3}, []} = Numbering.number(%{sent: 3}, [])
  end

  test "takes the next message, and neither one seen nor one that skips" do
    assert :next = Numbering.accept(%{received: 4}, 5)
    assert :duplicate = Numbering.accept(%{received: 4}, 4)
    assert :duplicate = Numbering.accept(%{received: 4}, 1)
    assert :gap = Numbering.accept(%{received: 4}, 7)
  end
end
