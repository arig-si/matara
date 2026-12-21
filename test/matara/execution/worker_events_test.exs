defmodule Matara.Execution.WorkerEventsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.WorkerEvents

  @states ~w(assigning creating awaiting_ready listing preparing starting_agent attaching stopping conversing closing)a

  test "a Workbench that fails closes the worker in every state but closing" do
    for state <- @states -- [:closing],
        do: assert(:close = WorkerEvents.workbench_changed(state, :failed))

    assert :ignore = WorkerEvents.workbench_changed(:closing, :failed)
  end

  test "a Workbench that is ready is taken while it is being created, listed or awaited" do
    for state <- [:creating, :listing, :awaiting_ready],
        do: assert(:ready = WorkerEvents.workbench_changed(state, :ready))

    for state <- [:assigning, :preparing, :conversing, :closing],
        do: assert(:ignore = WorkerEvents.workbench_changed(state, :ready))
  end

  test "a Work Item that ended closes the worker in every state but closing" do
    for state <- @states -- [:closing],
        do: assert(:close = WorkerEvents.work_item_ended(state))

    assert :ignore = WorkerEvents.work_item_ended(:closing)
  end

  test "an agent that exited matters only while attaching or conversing" do
    for state <- [:attaching, :conversing], do: assert(:close = WorkerEvents.agent_exited(state))

    for state <- @states -- [:attaching, :conversing],
        do: assert(:ignore = WorkerEvents.agent_exited(state))
  end

  test "a connection that came back is acted on only where nothing is outstanding" do
    for state <- [:creating, :listing, :starting_agent, :attaching, :stopping, :closing] do
      assert :ask_again = WorkerEvents.connected(state, nil)
      assert :ignore = WorkerEvents.connected(state, {make_ref(), :create})
    end

    assert {:next, :listing} = WorkerEvents.connected(:awaiting_ready, nil)
    assert {:next, :attaching} = WorkerEvents.connected(:conversing, nil)
    assert :ignore = WorkerEvents.connected(:assigning, nil)
    assert :ignore = WorkerEvents.connected(:preparing, nil)
  end
end
