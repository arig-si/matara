defmodule Matara.Execution.ResumeTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents, only: [watch: 2]
  import Matara.ExecutionFixtures
  import MataraWeb.ScriptedWorkbenchProvider, only: [workbench: 4]

  alias Matara.Ids
  alias MataraWeb.ScriptedAgent

  setup do
    setup_execution()
  end

  defp drop(provider) do
    GenServer.stop(provider)
    assert_receive {:workbench_provider, _, :disconnected}
  end

  test "a provider that connects has its unknown Workbenches destroyed", ctx do
    watch([:workbench_cleanup, :stop], %{provider_id: to_string(ctx.provider.id)})
    session(ctx.provider)
    {old_agent, provider} = start_agent(ctx, [])
    wb = make_ready(provider)
    assert_receive {:prompt, _}
    drop(provider)
    GenServer.stop(old_agent)

    stray = to_string(Ids.new_workbench_id())

    {:ok, agent} = ScriptedAgent.start_link(self(), [])

    connect_agent(ctx, agent,
      script: %{
        "workbench/list" =>
          {:ok,
           %{
             "workbenches" => [
               workbench(wb, "general", "ready", "r"),
               workbench(stray, "general", "ready", "r")
             ]
           }}
      }
    )

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^stray}}
    assert_receive {:telemetry, [:workbench_cleanup, :stop], _, _}, 3_000
    refute_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
  end

  test "after a restart a recorded Workbench gets its agent started again", ctx do
    id = session(ctx.provider)
    wb = record_workbench(id, ctx.provider)

    {:ok, agent} = ScriptedAgent.start_link(self(), [])

    connect_agent(ctx, agent,
      script: %{
        "workbench/list" =>
          {:ok, %{"workbenches" => [workbench(to_string(wb), "general", "ready", "r")]}}
      }
    )

    send(ctx.options.dispatcher, :tick)

    wb = to_string(wb)
    assert_receive {:from_matara, "agent/start", %{"workbenchId" => ^wb}}
    assert_receive {:from_matara, "agent/attach", %{"workbenchId" => ^wb, "lastReceived" => 0}}
    assert_receive {:prompt, _}
    refute_received {:from_matara, "workbench/create", _}
    assert [%{id: _}] = workbenches()
  end

  test "a recorded Workbench the provider no longer has is replaced", ctx do
    id = session(ctx.provider)
    gone = record_workbench(id, ctx.provider)

    {_agent, _provider} =
      start_agent(ctx, script: %{"workbench/list" => {:ok, %{"workbenches" => []}}})

    send(ctx.options.dispatcher, :tick)

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => created}}
    assert created != to_string(gone)
  end
end
