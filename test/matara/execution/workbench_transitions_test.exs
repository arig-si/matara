defmodule Matara.Execution.WorkbenchTransitionsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.WorkbenchTransitions

  @states ~w(assigning creating awaiting_ready listing preparing setting_up starting_agent attaching stopping attached closing)a

  test "a Workbench that fails closes the worker in every state but closing" do
    for state <- @states -- [:closing],
        do: assert(:close = WorkbenchTransitions.workbench_changed(state, :failed))

    assert :ignore = WorkbenchTransitions.workbench_changed(:closing, :failed)
  end

  test "a Workbench that is ready is taken while it is being created, listed or awaited" do
    for state <- [:creating, :listing, :awaiting_ready],
        do: assert(:ready = WorkbenchTransitions.workbench_changed(state, :ready))

    for state <- [:assigning, :preparing, :attached, :closing],
        do: assert(:ignore = WorkbenchTransitions.workbench_changed(state, :ready))
  end

  test "a Work Item that ended closes the worker in every state but closing" do
    for state <- @states -- [:closing],
        do: assert(:close = WorkbenchTransitions.work_item_ended(state))

    assert :ignore = WorkbenchTransitions.work_item_ended(:closing)
  end

  test "an agent that exited matters only while attaching or attached" do
    for state <- [:attaching, :attached],
        do: assert(:close = WorkbenchTransitions.agent_exited(state))

    for state <- @states -- [:attaching, :attached],
        do: assert(:ignore = WorkbenchTransitions.agent_exited(state))
  end

  test "a connection that came back is acted on only where nothing is outstanding" do
    for state <- [:creating, :listing, :starting_agent, :attaching, :stopping, :closing] do
      assert :ask_again = WorkbenchTransitions.connected(state, nil)
      assert :ignore = WorkbenchTransitions.connected(state, {make_ref(), :create})
    end

    assert {:next, :listing} = WorkbenchTransitions.connected(:awaiting_ready, nil)
    assert {:next, :attaching} = WorkbenchTransitions.connected(:attached, nil)
    assert :ignore = WorkbenchTransitions.connected(:assigning, nil)
    assert :ignore = WorkbenchTransitions.connected(:preparing, nil)
  end

  test "a connection that came back during Setup starts it over" do
    assert :start_over = WorkbenchTransitions.connected(:setting_up, nil)
    assert :start_over = WorkbenchTransitions.connected(:setting_up, {make_ref(), :prepare})
  end
end
