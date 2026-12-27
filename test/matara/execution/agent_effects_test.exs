defmodule Matara.Execution.AgentEffectsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.AgentEffects

  test "each effect of an ACP step is a command" do
    assert :agent_ready = AgentEffects.command(:ready)
    assert :start_unprompted_turn = AgentEffects.command(:unprompted_started)
    assert :end_unprompted_turn = AgentEffects.command(:unprompted_ended)
    assert {:start_tool, "0:1", %{}} = AgentEffects.command({:tool_request, "0:1", %{}})
    assert {:report_cost, %{"amount" => 1}} = AgentEffects.command({:cost, %{"amount" => 1}})
    assert {:end_turn, :ok} = AgentEffects.command({:turn_ended, :ok})
    assert :replace = AgentEffects.command({:failed, :workbench_gone})
    assert {:close, {:blocker, "agent_failed", _}} = AgentEffects.command({:failed, :boom})
  end
end
