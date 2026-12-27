defmodule Matara.Execution.ServerEventsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.ServerEvents

  @states ~w(issuing_token creating awaiting_ready listing preparing setting_up starting_agent attaching stopping attached closing)a

  test "a Workbench that fails closes the session in every state but closing" do
    for state <- @states -- [:closing],
        do: assert(:close = ServerEvents.workbench_changed(state, :failed))

    assert :ignore = ServerEvents.workbench_changed(:closing, :failed)
  end

  test "a Workbench that is ready is taken while it is being created, listed or awaited" do
    for state <- [:creating, :listing, :awaiting_ready],
        do: assert(:ready = ServerEvents.workbench_changed(state, :ready))

    for state <- [:issuing_token, :preparing, :attached, :closing],
        do: assert(:ignore = ServerEvents.workbench_changed(state, :ready))
  end

  test "a request to close closes the session in every state but closing" do
    for state <- @states -- [:closing],
        do: assert(:close = ServerEvents.close_requested(state))

    assert :ignore = ServerEvents.close_requested(:closing)
  end

  test "an agent that exited matters only while attaching or attached" do
    for state <- [:attaching, :attached], do: assert(:close = ServerEvents.agent_exited(state))

    for state <- @states -- [:attaching, :attached],
        do: assert(:ignore = ServerEvents.agent_exited(state))
  end

  test "a connection that came back is acted on only where nothing is outstanding" do
    for state <- [:creating, :listing, :starting_agent, :attaching, :stopping, :closing] do
      assert :ask_again = ServerEvents.connected(state, nil)
      assert :ignore = ServerEvents.connected(state, {make_ref(), :create})
    end

    assert {:next, :listing} = ServerEvents.connected(:awaiting_ready, nil)
    assert {:next, :attaching} = ServerEvents.connected(:attached, nil)
    assert :ignore = ServerEvents.connected(:issuing_token, nil)
    assert :ignore = ServerEvents.connected(:preparing, nil)
  end

  test "a connection that came back during Setup starts it over" do
    assert :start_over = ServerEvents.connected(:setting_up, nil)
    assert :start_over = ServerEvents.connected(:setting_up, {make_ref(), :prepare})
  end
end
