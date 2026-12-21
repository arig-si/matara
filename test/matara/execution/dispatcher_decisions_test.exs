defmodule Matara.Execution.DispatcherDecisionsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.DispatcherDecisions

  test "a wake-up that came during a read causes another read, and drops that read" do
    assert :read_again = DispatcherDecisions.read_finished(true, {:ok, :need})
    assert {:use, {:ok, :need}} = DispatcherDecisions.read_finished(false, {:ok, :need})
  end

  test "a Work Item that waits for an offer but is no longer listed is forgotten" do
    assert ["gone"] = DispatcherDecisions.waiting_to_forget(["still", "gone"], ["still", "other"])
  end

  test "a resync skips a Work Item that has a worker or whose worker closed a moment ago" do
    closed = %{"closed" => 1_000}
    registered? = &(&1 == "busy")

    assert ["free"] =
             DispatcherDecisions.to_prepare(
               ["busy", "closed", "free"],
               closed,
               3_000,
               5_000,
               registered?
             )

    assert ["closed", "free"] =
             DispatcherDecisions.to_prepare(["closed", "free"], closed, 9_000, 5_000, registered?)
  end

  test "only recent closings are remembered" do
    assert %{"new" => 9_000} =
             DispatcherDecisions.recent(%{"old" => 1_000, "new" => 9_000}, 10_000, 5_000)
  end

  test "a worker that cannot be started is backed off" do
    assert :back_off = DispatcherDecisions.launch_failed(:max_children)
  end
end
