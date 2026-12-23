defmodule Matara.Execution.BlockersTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Blockers

  test "each failure has its reason" do
    assert {:blocker, "harness_unsupported", detail} = Blockers.from_failure(:mcp_unsupported)
    assert detail =~ "agentCapabilities.mcpCapabilities.acp"

    assert {:blocker, "harness_unsupported", "nope"} =
             Blockers.from_failure({:unsupported, "nope"})

    assert {:blocker, "agent_restarted_too_often", _} = Blockers.from_failure(:too_many_stops)

    assert {:blocker, "agent_exited", "The agent exited with code 3."} =
             Blockers.from_failure({:agent_exited, 3})

    assert {:blocker, "agent_start_failed", _} = Blockers.from_failure({:agent_start_failed, :x})

    assert {:blocker, "agent_failed", "The agent session failed: :boom"} =
             Blockers.from_failure(:boom)
  end

  test "an agent that exited without a code" do
    assert {:blocker, "agent_exited", "The agent exited."} = Blockers.agent_exited(nil)
  end

  test "a Workbench that failed without a message" do
    assert {:blocker, "workbench_failed", "The Workbench failed."} =
             Blockers.workbench_failed(nil)

    assert {:blocker, "workbench_failed", "no disk"} = Blockers.workbench_failed("no disk")
  end

  test "a step of Setup that failed" do
    assert {:blocker, "setup_failed", "Setup failed at the Station's setup script: boom"} =
             Blockers.setup_failed("the Station's setup script", "boom")

    assert {:blocker, "setup_failed", "Setup failed at the Station's setup script: " <> _} =
             Blockers.setup_unreadable()
  end

  test "the Turns an agent failed in a row" do
    assert {:blocker, "gave_up", "The agent failed 4 Turns in a row: :boom"} =
             Blockers.gave_up(4, :boom)
  end
end
