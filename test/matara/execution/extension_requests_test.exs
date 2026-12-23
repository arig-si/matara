defmodule Matara.Execution.ExtensionRequestsTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures

  alias Matara.Execution.ExtensionRequests
  alias Matara.Execution.Workbenches
  alias Matara.Ids
  alias MataraWeb.ScriptedWorkbenchProvider

  @unavailable {:error, -32_012, "Workbench unavailable"}
  @unknown {:error, -32_004, "Unknown Workbench"}

  setup do
    setup_execution(dispatcher?: false)
  end

  defp record(ctx, state \\ :ready) do
    wb = Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: Ids.new_work_item_id(),
        provider_id: ctx.provider.id,
        offer: "general",
        state: state
      )

    to_string(wb)
  end

  defp exec(params),
    do: ExtensionRequests.handle_request("com.example.a", "workbench/exec", params)

  defp provider(ctx, reply) do
    {_agent, provider} = start_agent(ctx, [])
    ScriptedWorkbenchProvider.script(provider, "workbench/exec", reply)
  end

  test "runs the command through the Workbench's provider", ctx do
    provider(
      ctx,
      {:ok, %{"exitCode" => 2, "stdout" => "o", "stderr" => "e", "truncated" => false}}
    )

    wb = record(ctx)

    assert {:ok, %{exitCode: 2, stdout: "o", stderr: "e", truncated: false}} =
             exec(%{
               "workbenchId" => wb,
               "command" => ["sh", "-s"],
               "stdin" => "x",
               "env" => %{"A" => "b"},
               "timeoutMs" => 5_000
             })

    assert_receive {:from_matara, "workbench/exec", params}

    assert params == %{
             "workbenchId" => wb,
             "command" => ["sh", "-s"],
             "stdin" => "x",
             "env" => %{"A" => "b"},
             "timeoutMs" => 5_000
           }
  end

  test "passes a timed out command on", ctx do
    provider(ctx, {:error, -32_007, "Command timed out"})

    assert {:error, -32_007, "Command timed out"} =
             exec(%{"workbenchId" => record(ctx), "command" => ["true"]})
  end

  test "does not know a Workbench that was never recorded", _ctx do
    command = ["true"]

    assert exec(%{"workbenchId" => to_string(Ids.new_workbench_id()), "command" => command}) ==
             @unknown

    assert exec(%{"workbenchId" => "nonsense", "command" => command}) == @unknown
  end

  test "cannot use a Workbench that is not ready or whose provider is away", ctx do
    assert exec(%{"workbenchId" => record(ctx, :creating), "command" => ["true"]}) ==
             @unavailable

    assert exec(%{"workbenchId" => record(ctx, :failed), "command" => ["true"]}) ==
             @unavailable

    assert exec(%{"workbenchId" => record(ctx), "command" => ["true"]}) == @unavailable
  end

  test "refuses params that do not fit", _ctx do
    for params <- [
          %{},
          %{"workbenchId" => "wb_1", "command" => "true"},
          %{"workbenchId" => "wb_1", "command" => [1]},
          %{"workbenchId" => "wb_1", "command" => [], "env" => %{"A" => 1}},
          %{"workbenchId" => "wb_1", "command" => [], "stdin" => 1},
          %{"workbenchId" => "wb_1", "command" => [], "timeoutMs" => 0},
          %{"workbenchId" => "wb_1", "command" => [], "timeoutMs" => 3_600_001}
        ] do
      assert {:error, -32_602, "Invalid params"} = exec(params)
    end
  end
end
