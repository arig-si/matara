defmodule Matara.Execution.BackoffTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Backoff

  test "the delay doubles up to thirty seconds" do
    assert 40 = Backoff.next(20)
    assert 30_000 = Backoff.next(20_000)
    assert 30_000 = Backoff.next(30_000)
  end
end
