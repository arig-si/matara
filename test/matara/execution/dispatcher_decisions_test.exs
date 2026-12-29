defmodule Matara.Execution.DispatcherDecisionsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.DispatcherDecisions

  test "a Work Item that waits for an offer but is no longer listed is forgotten" do
    assert ["gone"] = DispatcherDecisions.waiting_to_forget(["still", "gone"], ["still", "other"])
  end

  test "a resync skips a Work Item that has a worker or whose worker closed a moment ago" do
    closed = %{"closed" => 1_000}
    registered? = &(&1 == "busy")

    assert ["free"] =
             DispatcherDecisions.to_prepare(["busy", "closed", "free"], closed, registered?)
  end

  test "only recent closings are remembered" do
    assert %{"new" => 9_000} =
             DispatcherDecisions.recent(%{"old" => 1_000, "new" => 9_000}, 10_000, 5_000)
  end
end
