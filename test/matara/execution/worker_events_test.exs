defmodule Matara.Execution.WorkerEventsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.WorkerEvents

  @states ~w(assigning creating awaiting_ready listing preparing setting_up starting_agent attaching stopping attached closing)a

  test "a Workbench that fails closes the worker in every state but closing" do
    for state <- @states -- [:closing],
        do: assert(:close = WorkerEvents.workbench_changed(state, :failed))

    assert :ignore = WorkerEvents.workbench_changed(:closing, :failed)
  end

  test "a Workbench that is ready is taken while it is being created, listed or awaited" do
    for state <- [:creating, :listing, :awaiting_ready],
        do: assert(:ready = WorkerEvents.workbench_changed(state, :ready))

    for state <- [:assigning, :preparing, :attached, :closing],
        do: assert(:ignore = WorkerEvents.workbench_changed(state, :ready))
  end

  test "a Work Item that ended closes the worker in every state but closing" do
    for state <- @states -- [:closing],
        do: assert(:close = WorkerEvents.work_item_ended(state))

    assert :ignore = WorkerEvents.work_item_ended(:closing)
  end

  test "an agent that exited matters only while attaching or attached" do
    for state <- [:attaching, :attached], do: assert(:close = WorkerEvents.agent_exited(state))

    for state <- @states -- [:attaching, :attached],
        do: assert(:ignore = WorkerEvents.agent_exited(state))
  end

  test "a connection that came back is acted on only where nothing is outstanding" do
    for state <- [:creating, :listing, :starting_agent, :attaching, :stopping, :closing] do
      assert :ask_again = WorkerEvents.connected(state, nil)
      assert :ignore = WorkerEvents.connected(state, {make_ref(), :create})
    end

    assert {:next, :listing} = WorkerEvents.connected(:awaiting_ready, nil)
    assert {:next, :attaching} = WorkerEvents.connected(:attached, nil)
    assert :ignore = WorkerEvents.connected(:assigning, nil)
    assert :ignore = WorkerEvents.connected(:preparing, nil)
  end

  test "a connection that came back during Setup starts it over" do
    assert :start_over = WorkerEvents.connected(:setting_up, nil)
    assert :start_over = WorkerEvents.connected(:setting_up, {make_ref(), :prepare})
  end
end
