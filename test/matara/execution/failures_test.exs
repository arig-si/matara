defmodule Matara.Execution.FailuresTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Failures

  test "each failure has its reason" do
    assert {:failure, "harness_unsupported", detail} = Failures.from_failure(:mcp_unsupported)
    assert detail =~ "MCP servers over ACP"

    assert {:failure, "harness_unsupported", "nope"} =
             Failures.from_failure({:unsupported, "nope"})

    assert {:failure, "agent_restarted_too_often", _} = Failures.from_failure(:too_many_stops)

    assert {:failure, "agent_exited", "The agent exited with code 3."} =
             Failures.from_failure({:agent_exited, 3})

    assert {:failure, "agent_start_failed", _} = Failures.from_failure({:agent_start_failed, :x})

    assert {:failure, "agent_failed", "The agent session failed: :boom"} =
             Failures.from_failure(:boom)
  end

  test "an agent that exited without a code" do
    assert {:failure, "agent_exited", "The agent exited."} = Failures.agent_exited(nil)
  end

  test "a Workbench that failed without a message" do
    assert {:failure, "workbench_failed", "The Workbench failed."} =
             Failures.workbench_failed(nil)

    assert {:failure, "workbench_failed", "no disk"} = Failures.workbench_failed("no disk")
  end

  test "a step of Setup that failed" do
    assert {:failure, "setup_failed", "Setup failed at the setup script: boom"} =
             Failures.setup_failed("the setup script", "boom")
  end
end
